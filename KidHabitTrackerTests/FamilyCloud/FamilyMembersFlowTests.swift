import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 7 個 PR：「家庭成員」與成員端狀態的接線測試（規格 §3.4、§3.5；SYNC_PR7_DESIGN.md §1.1、§1.2、§1.3）。
///
/// | 驗收項 | 這裡的測試 |
/// |---|---|
/// | 開關關閉時入口全部不顯示（`creatorRoster`／`memberRosterStatus` 是唯一守門） | `testSwitchOffLeavesEveryUIEntryGateNil` |
/// | 建立者一輪成功發布後，設定頁入口拿得到名單與數字 | `testCreatorRoundExposesTheRosterForTheSettingsEntry` |
/// | 允許（PIN 憑證）→ 佇列 → 下一輪發布 → 伺服器名單 active、佇列出清 | `testEnqueuedAllowDecisionIsPublishedAndConsumed` |
/// | 寫入失敗時決定留在佇列（列上顯示「還沒送出」），下一輪補送 | `testDecisionSurvivesAFailedWriteAndIsRetried` |
/// | 移除：active → removed，成員端下一輪看到已被移出 | `testRemoveDecisionRemovesTheMemberOnTheServer` |
/// | 「家庭成員」頁 onAppear 的發現查詢不受 10 分鐘節流、用過即清 | `testMemberScreenTriggerBypassesTheDiscoveryThrottleOnce` |
/// | 成員端狀態卡：pending＝等待允許、active＝已送出／已一致 | `testMemberRouteExposesTheRosterStatusForTheStatusCard` |
/// | 被移出頁的已讀旗標生命週期（含 clearLocalSyncState） | `testRemovedNoticeAcknowledgementLifecycle` |
/// | PIN 閘門：錯的 PIN 鑄不出憑證，enqueue 在型別層面就做不出來 | `testRosterDecisionsRequireAParentPINProof` |
@MainActor
final class FamilyMembersFlowTests: XCTestCase {

    private let code = "TESTCODE01"
    private let me = "_creator_A"
    private let member = "_member_B"
    private let epoch = "ep-1"
    private var familyName: String { "family-\(code)" }
    private var memberName: String { "family-\(code)-m-\(member)" }
    private let canonicalClock = Date(timeIntervalSince1970: 1_700_000_000)

    private var directory: URL!
    private var outbox: StarEventOutbox!
    private var store: CreatorSyncStore!
    private var savedDefaults: [String: Any?] = [:]
    private var touchedKeys: [String] {
        ["familyCode",
         FamilyCreatorPin.key(for: code),
         TravelShareSettings.iCloudSyncKey,
         AppConfigCache.defaultsKey,
         DebugSwitchOverride.defaultsKey,
         PendingChildDeletions.key,
         PendingMemberRecordCleanup.key,
         MemberSyncState.key(code: code),
         UnexplainedStarStore.key(code: code),
         // PR7 §4.8 出處與［加進家庭］安全閘：每輪重算都會寫，別讓同代碼的其他測試類別讀到。
         SelfWrittenStars.key(code: code),
         StarSiblingWriters.key(code: code),
         // PR7 驗收 UI 接線：成員狀態卡的兩個一次性提示（被略過、過期）。
         SkippedStarEventsNotice.key(code: code),
         SeenExpiredStarEvents.key(code: code),
         MemberDiscoveryThrottle.key(code: code),
         MemberRecordLabel.key(for: code),
         LegacyOverwriteStore.key(code: code),
         RemovedNoticeAcknowledged.key(code: code)]
    }

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = Dictionary(uniqueKeysWithValues: touchedKeys.map { ($0, defaults.object(forKey: $0)) })
        for key in touchedKeys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        ICloudSignInTestOverride.forced = true
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyMembersFlowTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: directory)
        store = CreatorSyncStore(directory: directory)
        StarEventRecorder.shared.configure(outbox: outbox)
        StarEventRecorder.shared.deactivate(code: code)
    }

    override func tearDown() async throws {
        ICloudSignInTestOverride.forced = nil
        StarEventRecorder.shared.deactivate(code: code)
        StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard)
        let defaults = UserDefaults.standard
        for (key, value) in savedDefaults {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        savedDefaults = [:]
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - 1. 開關關閉：入口的守門永遠是初始值

    /// 鐵則 1 的機器可驗證形式：1.16 家庭（記錄上沒有 extSyncState）跑一輪同步之後，
    /// 設定頁三個新入口的守門（`creatorRoster`／`memberRosterStatus`／`memberRemovedFromFamily`）
    /// 全部還是初始值；連 `requestMemberDiscovery` 都不會讓 1.16 的呼叫序列多一次查詢。
    func testSwitchOffLeavesEveryUIEntryGateNil() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(me, code: code)
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: me)

        let service = makeService(gateway)
        // 開關關閉時 UI 到不了「家庭成員」頁；就算有人手滑叫了它，也不能多打任何一次 CloudKit。
        service.requestMemberDiscovery(.memberScreen)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "saveFamilyRecord"],
                       "1.16 的序列一次都不能多（連身分都不問、更不查成員）")
        XCTAssertNil(service.creatorRoster, "設定頁「家庭成員」入口的守門")
        XCTAssertNil(service.memberRosterStatus, "成員狀態卡的守門")
        XCTAssertFalse(service.memberRemovedFromFamily, "已被移出頁的守門")
        XCTAssertTrue(service.pendingRosterDecisions.isEmpty)
        let queries = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(queries, 0, "memberScreen 觸發在開關關閉時永遠不會被消化")
    }

    // MARK: - 2. 建立者：名單暴露、決定佇列、發現觸發

    /// 一輪成功發布之後，`creatorRoster` 就是這一輪寫出去的 `extRosterJSON`——
    /// 設定頁入口的數字（active＋pending）從這裡算。
    func testCreatorRoundExposesTheRosterForTheSettingsEntry() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(me, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [
            rosterMember(member, status: MemberRosterStatus.active, label: "媽媽的 iPhone"),
            rosterMember("_member_C", status: MemberRosterStatus.pending, label: "阿嬤的 iPad"),
        ])
        MemberDiscoveryThrottle.save(MemberDiscoveryThrottle.State(lastQueryAt: Date()), code: code)

        let service = makeService(gateway)
        XCTAssertNil(service.creatorRoster, "同步前入口不顯示")
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let roster = FamilyRoster(try XCTUnwrap(service.creatorRoster))
        XCTAssertEqual(roster.status(memberId: member), MemberRosterStatus.active)
        XCTAssertEqual(roster.status(memberId: "_member_C"), MemberRosterStatus.pending)
        XCTAssertEqual(roster.member(memberId: member)?.label, "媽媽的 iPhone")
        // 設定頁副標：1 位 active、1 位等待允許。
        XCTAssertEqual(SettingsView.familyMembersSubtitle(active: 1, pending: 1),
                       String(localized: "成員 1 位・等待允許 1 位"))
    }

    /// 家長按［允許］（PIN 憑證）→ 佇列 → 立刻一輪同步 → 伺服器名單 pending→active、
    /// `absorbedTag` 規則不變（決定由 planner 的 `FamilyRoster.apply` 套用）→ 佇列出清。
    func testEnqueuedAllowDecisionIsPublishedAndConsumed() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(me, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [
            rosterMember(member, status: MemberRosterStatus.pending, label: "媽媽的 iPhone"),
        ])
        MemberDiscoveryThrottle.save(MemberDiscoveryThrottle.State(lastQueryAt: Date()), code: code)

        let service = makeService(gateway)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        service.enqueueRosterDecision(.allow, memberId: member, proof: proof)
        XCTAssertTrue(service.hasPendingRosterDecision(memberId: member), "送出前列上顯示「還沒送出」")

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let serverSide = try await serverRoster(gateway)
        XCTAssertEqual(serverSide.status(memberId: member), MemberRosterStatus.active, "決定寫進 extRosterJSON")
        XCTAssertFalse(service.hasPendingRosterDecision(memberId: member), "寫入成功佇列出清")
        XCTAssertTrue(service.pendingRosterDecisions.isEmpty)
        let exposed = FamilyRoster(try XCTUnwrap(service.creatorRoster))
        XCTAssertEqual(exposed.status(memberId: member), MemberRosterStatus.active, "UI 讀的名單同步更新")
    }

    /// 條件寫入失敗：決定**留在佇列**（R3：不持久化，但也不能在失敗時弄丟），
    /// 下一輪成功後才出清。
    func testDecisionSurvivesAFailedWriteAndIsRetried() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(me, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [
            rosterMember(member, status: MemberRosterStatus.pending),
        ])
        MemberDiscoveryThrottle.save(MemberDiscoveryThrottle.State(lastQueryAt: Date()), code: code)
        await gateway.setErrorOnce("saveFamilyRecord", FamilyCloudError(code: .networkUnavailable, message: "offline"))

        let service = makeService(gateway)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        service.enqueueRosterDecision(.allow, memberId: member, proof: proof)

        let first = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertFalse(first, "寫入失敗")
        XCTAssertTrue(service.hasPendingRosterDecision(memberId: member), "失敗保留，列上顯示「還沒送出」")
        let rosterAfterFailure = try await serverRoster(gateway)
        XCTAssertEqual(rosterAfterFailure.status(memberId: member), MemberRosterStatus.pending)

        let second = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(second)
        XCTAssertFalse(service.hasPendingRosterDecision(memberId: member), "補送成功後出清")
        let rosterAfterRetry = try await serverRoster(gateway)
        XCTAssertEqual(rosterAfterRetry.status(memberId: member), MemberRosterStatus.active)
    }

    /// 移除：active → removed 寫上伺服器；`absorbedTag` 清掉（`FamilyRoster.apply` 的既有規則，
    /// 這裡驗的是「UI 佇列 → planner」整條線接通）。
    func testRemoveDecisionRemovesTheMemberOnTheServer() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(me, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        var active = rosterMember(member, status: MemberRosterStatus.active, label: "媽媽的 iPhone")
        active.absorbedTag = "tag-9"
        await seedCreatorFamily(gateway, world: world, roster: [active])
        MemberDiscoveryThrottle.save(MemberDiscoveryThrottle.State(lastQueryAt: Date()), code: code)

        let service = makeService(gateway)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        service.enqueueRosterDecision(.remove, memberId: member, proof: proof)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let serverSide = try await serverRoster(gateway)
        XCTAssertEqual(serverSide.status(memberId: member), MemberRosterStatus.removed)
        XCTAssertNil(serverSide.member(memberId: member)?.absorbedTag,
                     "移除要清 absorbedTag（重新核准時從頭合併）")
        XCTAssertTrue(service.pendingRosterDecisions.isEmpty)
    }

    /// 交接項 (1)：「家庭成員」頁 onAppear 排入 `.memberScreen` → 這一輪一定查（不受 10 分鐘節流）；
    /// 消化後清掉 → 下一輪回到 `.syncRound` 的節流行為。
    /// 1.17.1 第二輪 L3：被移除的成員記錄已經刪掉，重新允許之後那台會重做 §6 第一次加入的檢視——
    /// 確認頁（PIN 的說明）與移除卡片都要講；一般的「允許」不多這一句。
    func testReallowConfirmationSaysTheDeviceRedoesTheFirstTimeReview() {
        let reallow = FamilyMembersView.pinSubtitle(for: .reallow, label: "媽媽的 iPhone")
        XCTAssertTrue(reallow.contains(FamilyMembersView.reallowRedoesFirstReview))
        XCTAssertTrue(reallow.hasPrefix(FamilyMembersView.pinSubtitle(for: .allow, label: "媽媽的 iPhone")))
        XCTAssertFalse(FamilyMembersView.pinSubtitle(for: .allow, label: "媽媽的 iPhone")
            .contains(FamilyMembersView.reallowRedoesFirstReview))
        XCTAssertEqual(FamilyMembersView.reallowRedoesFirstReview,
                       String(localized: "那台裝置之後要再做一次第一次加入時的檢視，重新確認那台裝置上的星星。"))
    }

    func testMemberScreenTriggerBypassesTheDiscoveryThrottleOnce() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(me, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world)
        // 節流窗口內：syncRound 不會查。
        MemberDiscoveryThrottle.save(MemberDiscoveryThrottle.State(lastQueryAt: Date()), code: code)

        let service = makeService(gateway)
        let baseline = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(baseline)
        let queriesBefore = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(queriesBefore, 0, "前提：節流窗口內 syncRound 不查")

        service.requestMemberDiscovery(.memberScreen)
        let second = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(second)
        let queriesAfterTrigger = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(queriesAfterTrigger, 1, "memberScreen 一定查（§3.4）")

        let third = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(third)
        let queriesAfterConsumed = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(queriesAfterConsumed, 1, "觸發用過即清，下一輪回到節流")
    }

    /// 交接項 (1) 的另一半（PR7 第三階段接線）：設定頁「手動同步」排入 `.manualSync`
    /// → 一定查（§3.4「手動同步一定查」，不受 10 分鐘節流）；同樣用過即清。
    func testManualSyncTriggerBypassesTheDiscoveryThrottleOnce() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(me, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world)
        // 節流窗口內：syncRound 不會查。
        MemberDiscoveryThrottle.save(MemberDiscoveryThrottle.State(lastQueryAt: Date()), code: code)

        let service = makeService(gateway)
        let baseline = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(baseline)
        let queriesBefore = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(queriesBefore, 0, "前提：節流窗口內 syncRound 不查")

        // runSyncCheck 的接線：creatorRoster != nil 才 requestMemberDiscovery(.manualSync)。
        XCTAssertNotNil(service.creatorRoster, "前提：一輪成功發布後入口守門已開")
        service.requestMemberDiscovery(.manualSync)
        let second = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(second)
        let queriesAfterTrigger = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(queriesAfterTrigger, 1, "manualSync 一定查（§3.4），不受 10 分鐘節流")

        let third = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(third)
        let queriesAfterConsumed = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(queriesAfterConsumed, 1, "觸發用過即清，下一輪回到節流")
    }

    // MARK: - 3. 成員端：狀態卡的資料

    /// 成員路線 ④：名單上自己是 pending → `memberRosterStatus == pending`（狀態卡第 4 態
    /// 「等建立家庭的手機上的家長允許」）；active → 狀態卡走 `memberUploadState`（已送出／已一致）。
    func testMemberRouteExposesTheRosterStatusForTheStatusCard() async throws {
        let creator = "_creator_X"
        _ = FamilyCreatorPin.pinIfAbsent(creator, code: code)
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)   // 這台是成員（記錄的建立者是別人）
        let service = makeService(gateway)
        await seedFamilyForMemberRoute(gateway, world: world, creator: creator,
                                       rosterStatus: MemberRosterStatus.pending,
                                       reviewedBy: service.memberDeviceTag)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded, "F12：成員路線每一條出口都是 false")
        XCTAssertEqual(service.memberRosterStatus, MemberRosterStatus.pending, "狀態卡第 4 態的資料")
        XCTAssertFalse(service.memberRemovedFromFamily)
        if case .idle = service.memberUploadState {
            XCTFail("pending 的成員照常寫自己的記錄（§3.4），uploadState 不該是 idle")
        }
    }

    // MARK: - 4. 已被移出頁：已讀旗標

    /// ［保留離線副本］記在 `RemovedNoticeAcknowledged.<code>`；換家庭／清除這台時
    /// 隨 `clearLocalSyncState` 一起清（`LegacyOverwriteStore` 同一批）。
    func testRemovedNoticeAcknowledgementLifecycle() {
        XCTAssertFalse(RemovedNoticeAcknowledged.isAcknowledged(code: code))
        RemovedNoticeAcknowledged.acknowledge(code: code)
        XCTAssertTrue(RemovedNoticeAcknowledged.isAcknowledged(code: code))

        LegacyOverwriteStore.record(
            CreatorLegacyOverwrite(deviceName: "舊 iPad", writtenAt: Date(), children: []),
            code: code)
        XCTAssertTrue(LegacyOverwriteStore.hasRecentDetection(code: code))

        MemberDeparture.clearLocalSyncState(code: code, outbox: outbox,
                                            creatorStore: store,
                                            deletionStore: CreatorDeletionStore(directory: directory))
        XCTAssertFalse(RemovedNoticeAcknowledged.isAcknowledged(code: code), "離開／清除要一起清")
        XCTAssertFalse(LegacyOverwriteStore.hasRecentDetection(code: code))

        XCTAssertFalse(RemovedNoticeAcknowledged.isAcknowledged(code: ""), "空代碼永遠 false")
    }

    // MARK: - 4b. PR7 驗收必修 6：最近 30 天寫過這個家庭的舊版裝置（§4.7 最後一條）

    /// 每一台舊版寫入者各一列（同一台以記錄上的 `deviceName` 原值區分）、最後寫入的排前面；
    /// 30 天沒再偵測到就從清單拿掉；PR7 之前存下、沒有 `writers` 的紀錄照樣解得開、補成一台。
    func testRecentLegacyWritersListEachOldDeviceForThirtyDays() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        LegacyOverwriteStore.record(CreatorLegacyOverwrite(deviceName: "iPad (2018)",
                                                           writtenAt: t0.addingTimeInterval(-3_600), children: []),
                                    code: code, now: t0.addingTimeInterval(-86_400))
        LegacyOverwriteStore.record(CreatorLegacyOverwrite(deviceName: "3F2504E0-4F89-11D3-9A0C-0305E82C3301",
                                                           writtenAt: t0.addingTimeInterval(-60), children: []),
                                    code: code, now: t0)
        let writers = LegacyOverwriteStore.recentWriters(code: code, now: t0)
        XCTAssertEqual(writers.map(\.deviceName), ["3F2504E0-4F89-11D3-9A0C-0305E82C3301", "iPad (2018)"],
                       "兩台各一列，最後寫入的排前面")
        XCTAssertEqual(writers.map(LegacyWritersCard.name(of:)),
                       [String(localized: "舊版裝置"), "iPad (2018)"], "識別碼（UUID 形狀）不給人看")

        XCTAssertTrue(LegacyOverwriteStore.recentWriters(code: code, now: t0.addingTimeInterval(31 * 86_400)).isEmpty,
                      "30 天沒再偵測到就拿掉")

        // PR7 之前的格式：JSON 裡根本沒有 writers 這一欄。
        let old = LegacyOverwriteStore.State(lastDetectedAt: t0, lastDeviceName: "舊 iPad", lastWrittenAt: t0)
        let data = try JSONEncoder().encode(old)
        XCTAssertFalse(try XCTUnwrap(String(data: data, encoding: .utf8)).contains("writers"), "前置：舊格式")
        UserDefaults.standard.set(data, forKey: LegacyOverwriteStore.key(code: code))
        XCTAssertEqual(LegacyOverwriteStore.recentWriters(code: code, now: t0).map(\.deviceName), ["舊 iPad"],
                       "舊紀錄解得開、補成一台")
    }

    // MARK: - 5. PIN 閘門

    /// 憑證只有 `ParentPINProof.verify` 通過才鑄造得出來（private init）；
    /// enqueue 的參數型別就是憑證——「忘了驗 PIN」在型別層面做不出來。
    func testRosterDecisionsRequireAParentPINProof() throws {
        let world = try makeWorld()
        XCTAssertNil(ParentPINProof.verify(pin: "9999", family: world.family), "錯的 PIN 鑄不出憑證")
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))

        let gateway = FakeFamilyCloudGateway()
        let service = makeService(gateway)
        service.enqueueRosterDecision(.deny, memberId: member, proof: proof)
        XCTAssertTrue(service.hasPendingRosterDecision(memberId: member))
        XCTAssertEqual(service.pendingRosterDecisions.first?.decision, .deny)
    }

    // MARK: - 測試世界（和 CreatorRouteTests 同一套）

    private struct World {
        let container: ModelContainer
        let context: ModelContext
        let family: Family
        let profiles: [UserProfile]
    }

    private func makeWorld() throws -> World {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        context.insert(child)
        try context.save()
        return World(container: container, context: context, family: family, profiles: [child])
    }

    private func makeService(_ gateway: FakeFamilyCloudGateway) -> CloudKitSyncService {
        CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
    }

    private func snapshotFields(of world: World) throws -> [String: FamilyFieldValue] {
        let snapshot = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        return [
            "familyCode": .string(code),
            "dataJSON": .data(try JSONEncoder.snapshotEncoder.encode(snapshot)),
            "updatedAt": .date(canonicalClock),
            "deviceName": .string("_seeded_device")
        ]
    }

    /// 建立者路線的完整前提（同 CreatorRouteTests.seedCreatorFamily）。
    private func seedCreatorFamily(_ gateway: FakeFamilyCloudGateway,
                                   world: World,
                                   roster members: [FamilyRosterPayload.Member] = [],
                                   generation: Int64 = 1) async {
        var fields = (try? snapshotFields(of: world)) ?? [:]
        let data = fields["dataJSON"]?.dataValue ?? Data()
        let exported = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: generation, decidedAt: canonicalClock)
        extras.epoch = epoch
        extras.roster = FamilyRosterPayload(members: members)
        extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: data)
        extras.starsWritten = CreatorPublishPlanner.starsWritten(of: exported)
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: me)
    }

    /// 成員路線的完整前提（同 MemberRouteTests.seedFamilyForMemberRoute＋這台已完成 §6 檢視）。
    private func seedFamilyForMemberRoute(_ gateway: FakeFamilyCloudGateway,
                                          world: World,
                                          creator: String,
                                          rosterStatus: String,
                                          reviewedBy deviceTag: String) async {
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: 1, decidedAt: Date())
        extras.epoch = epoch
        extras.roster = FamilyRosterPayload(members: [
            FamilyRosterPayload.Member(memberId: me, recordName: "family-\(code)-m-\(me)",
                                       status: rosterStatus, firstSeenAt: Date())
        ])
        var fields = (try? snapshotFields(of: world)) ?? [:]
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: creator)

        // 伺服器上已有自己的記錄、而且這台已完成 §6 檢視（activation）。
        var record = MemberRecordDTO(recordName: "family-\(code)-m-\(me)")
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.schemaV = MemberRecordPlanner.schemaVersion
        record.activation = MemberActivation(activatedAt: Date(timeIntervalSince1970: 1),
                                             generation: 1,
                                             reviewedByDevice: [deviceTag]).encoded()
        record.modificationDate = Date()
        await gateway.setMemberRecord(record)
    }

    private func rosterMember(_ memberId: String, status: String, label: String? = nil) -> FamilyRosterPayload.Member {
        FamilyRosterPayload.Member(memberId: memberId, recordName: "family-\(code)-m-\(memberId)",
                                   label: label, status: status, firstSeenAt: canonicalClock)
    }

    private func saveTrustedConfig(on: Bool, generation: Int64, heldHours: Int64? = 24) {
        AppConfigCache(
            config: AppConfigDTO(memberSyncEnabled: on, generation: generation, minBuild: 0,
                                 heldChildDeletionHours: heldHours, note: nil, updatedAt: Date(),
                                 creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                                 lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName),
            verdict: AppConfigSwitch.Verdict.trusted.storageValue, fetchedAt: Date(),
            lastKnownMinBuild: 0, lastKnownGeneration: generation
        ).save(to: .standard)
    }

    private func serverRoster(_ gateway: FakeFamilyCloudGateway) async throws -> FamilyRoster {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields[FamilyRecordExtras.Key.roster]?.dataValue)
        return FamilyRoster(try JSONDecoder.snapshotDecoder.decode(FamilyRosterPayload.self, from: data))
    }
}
