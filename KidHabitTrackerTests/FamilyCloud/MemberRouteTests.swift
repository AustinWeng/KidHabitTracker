import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 5 個 PR：成員路線的**行為**測試（規格 §3.1、§9 的 F12／F14；§12 第 5 列的驗收項）。
///
/// 用 `CloudKitSyncService(gateway:)` 把真的那一條路跑完，斷言的是對外行為
/// （gateway 呼叫序列、寫上去的欄位、旗標、回傳值），不是原始碼長相——只有第 6 節的
/// 三條「結構保證」是刻意做成原始碼比對的（沿用 `SyncSafetyReviewTests` 的風格）。
@MainActor
final class MemberRouteTests: XCTestCase {

    private let code = "TESTCODE01"
    private let creator = "_creator_A"
    /// `FakeFamilyCloudGateway.me` 的預設值。
    private let me = "_member_A"
    private var familyName: String { "family-\(code)" }
    private var tombstoneName: String { "family-\(code)-tombstone" }
    private var memberName: String { "family-\(code)-m-\(me)" }
    private let epoch = "epoch-1"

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
         MemberRecordLabel.key(for: code),
         SelfWrittenStars.key(code: code),
         StarSiblingWriters.key(code: code),
         // PR7 驗收 UI 接線：成員狀態卡的兩個一次性提示（被略過、過期）。
         SkippedStarEventsNotice.key(code: code),
         SeenExpiredStarEvents.key(code: code),
         // 實測前必修 F：「這個家庭已被刪除」頁。
         FamilyDeletedNotice.key]
    }

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = Dictionary(uniqueKeysWithValues: touchedKeys.map { ($0, defaults.object(forKey: $0)) })
        for key in touchedKeys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        // 成員路線的前提：釘住的建立者是別人。
        _ = FamilyCreatorPin.pinIfAbsent(creator, code: code)
        ICloudSignInTestOverride.forced = true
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
    }

    // MARK: - 1. 開關關閉：完全不走新路徑

    /// 鐵則的機器可驗證形式：伺服器上沒有 `extSyncState`（＝全家雙向還沒打開）時，
    /// 一輪同步的 gateway 呼叫序列必須和 1.16 **逐字相同**——尤其是連
    /// `currentUserRecordName` 都不能多問一次（每多一個 await 就多一段重入窗口，F15）。
    func testSwitchOffKeepsTheExact116CallSequence() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: creator)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded, "開關關閉時成員照 1.16 寫回 family-<code>（這個 Fake 不擋權限）")
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "saveFamilyRecord"],
                       "1.16 的序列：刪除標記 → 家庭記錄 → 條件寫入，一個呼叫都不多")
        XCTAssertFalse(service.memberSyncHaltedPinMismatch)
        XCTAssertEqual(service.memberUploadState, .idle)
        XCTAssertNil(service.memberRecordDiagnostic)
    }

    // MARK: - 2. 成員路線：F12（一律回 false、絕不碰 family-<code>）

    func testMemberRouteWritesOnlyItsOwnRecordAndAlwaysReturnsFalse() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded, "F12：成員回 true 會讓他搶走旅行共享的 owner")
        let familyWrites = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(familyWrites, 0, "成員絕不寫 family-<code>")
        let overwrites = await gateway.callCount("saveOverwritingFamilyRecord")
        XCTAssertEqual(overwrites, 0)
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 1)

        let stored = await gateway.memberRecords[memberName]
        let saved = try XCTUnwrap(stored)
        XCTAssertEqual(saved.memberId, me)
        XCTAssertEqual(saved.familyCode, code)
        XCTAssertEqual(saved.state, MemberRecordState.active)
        XCTAssertEqual(saved.epoch, epoch)
        XCTAssertNotNil(saved.dataJSON)
        XCTAssertEqual(saved.contentHash?.count, 64)
        if case .submittedWaitingForMerge = service.memberUploadState {} else {
            XCTFail("步驟 8：要設成「已送出，等合併」，而不是從回傳值推斷")
        }
        XCTAssertNil(service.syncError)
    }

    /// F12 的另一半：寫進成員記錄的快照絕不能帶旅行四欄。
    /// `travelShareURL` 是 CKShare 的邀請連結，`_icloud` 讀得到的公開庫 ＝ 交給任何知道代碼的人。
    func testMemberRecordNeverCarriesTravelFields() async throws {
        let world = try makeWorld()
        world.family.travelShareURL = "https://www.icloud.com/share/FAKE"
        world.family.travelShareUpdatedAt = Date()
        world.family.travelShareGeneration = 7
        world.family.travelOwnerRecordName = creator
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let stored = await gateway.memberRecords[memberName]
        let saved = try XCTUnwrap(stored)
        let payload = try XCTUnwrap(saved.dataJSON)
        let decoded = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: payload)
        XCTAssertNil(decoded.travelShareURL)
        XCTAssertNil(decoded.travelShareUpdatedAt)
        XCTAssertNil(decoded.travelShareGeneration)
        XCTAssertNil(decoded.travelOwnerRecordName)
    }

    /// 同一份內容再同步一次 → 不重寫（§3.1 步驟 7 的節流）。
    /// `contentHash` 若沒有先正規化排序，這一條會紅。
    func testSecondRoundWithNoChangesDoesNotRewriteTheRecord() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 1, "內容沒變就不該再寫一次")
        if case .upToDate = service.memberUploadState {} else {
            XCTFail("第二輪應該是「已經是最新的」")
        }
    }

    /// 1.17.1 第二輪（審查 P2-4）：天天開 App、只是沒有修改的成員——自己的記錄修改時間超過 30 天，開 App 跑一輪
    /// 就原樣重寫一次：修改時間更新、內容（dataJSON／contentHash／事件）一個位元都不變。29 天不重寫。
    func testMemberRewritesAnUntouchedRecordAfterThirtyDays() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let written = await gateway.memberRecords[memberName]
        var record = try XCTUnwrap(written)
        let writesBefore = await gateway.callCount("saveMemberRecord")

        // 29 天：不重寫。
        record.modificationDate = Date().addingTimeInterval(-29 * 86_400)
        record.updatedAt = record.modificationDate
        await gateway.setMemberRecord(record)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let writes29 = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(writes29, writesBefore, "29 天、內容沒變：不重寫")

        // 31 天：原樣重寫一次。
        record.modificationDate = Date().addingTimeInterval(-31 * 86_400)
        record.updatedAt = record.modificationDate
        await gateway.setMemberRecord(record)
        let before = Date()
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let writes31 = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(writes31, writesBefore + 1, "31 天沒更新：開 App 一輪就重寫一次")
        let rewrittenRecord = await gateway.memberRecords[memberName]
        let rewritten = try XCTUnwrap(rewrittenRecord)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(rewritten.modificationDate), before, "修改時間更新")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(rewritten.updatedAt), before)
        XCTAssertEqual(rewritten.dataJSON, record.dataJSON, "內容一個位元都不變")
        XCTAssertEqual(rewritten.contentHash, record.contentHash)
        XCTAssertEqual(rewritten.starEventsJSON, record.starEventsJSON)
        XCTAssertEqual(rewritten.state, record.state)

        // 剛重寫過：下一輪不再寫。
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let writesAfter = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(writesAfter, writes31)
    }

    // MARK: - 3. 被移除之後不再寫入（§3.1 步驟 4）

    func testRemovedMemberStopsWritingAndDeletesItsRecord() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world, rosterStatus: MemberRosterStatus.removed)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertTrue(service.memberRemovedFromFamily)
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 0, "「停止寫入」是字面意思：一個欄位都不再寫")
        let deleted = await gateway.deletedNames
        XCTAssertEqual(deleted, [memberName])
        let exists = await gateway.memberRecords[memberName]
        XCTAssertNil(exists)
    }

    /// 1.17.1 第二輪（M3）：被移出的那一輪起就不再合併 canonical。以前先 `mergeRemote` 再判 removed，
    /// 被移出的成員每一輪仍單向吸收 canonical——星星以 LWW 被蓋（記錄器已停、沒有重算保護），
    /// 和「已被移出」頁寫的「之後不再和這個家庭同步」不符。
    func testRemovedMemberNoLongerMergesCanonical() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        // canonical：50 顆、時鐘比本機新（照 LWW 會蓋掉本機）。
        kid.currentStars = 50
        kid.totalStarsEarned = 50
        kid.starsUpdatedAt = Date().addingTimeInterval(3_600)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world, rosterStatus: MemberRosterStatus.removed)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        // 本機：10 顆、時鐘較舊。
        kid.currentStars = 10
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_600_000_000)
        try world.context.save()

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(service.memberRemovedFromFamily)
        XCTAssertEqual(kid.currentStars, 10, "被移出之後不再吸收 canonical 的星星")
        XCTAssertEqual(kid.totalStarsEarned, 10)
        XCTAssertNil(service.lastDownloadSyncTime, "這一輪沒有合併 canonical")
    }

    // MARK: - 4. 權限被拒（§2.10、F10）

    /// `_creator`＝Write：名字被別的 Apple ID 搶走之後寫入會被拒。
    /// 這**不是** 1.16 的「同步失敗」，只記診斷代號，下一輪 `locateMine` 會改用查詢。
    func testPermissionFailureBecomesADiagnosticNotAnError() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        await gateway.setErrorAlways("saveMemberRecord",
                                     FamilyCloudError(code: .permissionFailure, message: "not the creator"))

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertEqual(service.memberRecordDiagnostic, "permission")
        XCTAssertNil(service.syncError, "成員記錄寫不進去不改 1.16 的紅字文案")
        let familyWrites = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(familyWrites, 0)
    }

    /// 名字被搶（F10）：預設名字上是別人的記錄 → 改用查詢找回自己那一筆（亂數後綴），
    /// 而且**寫進去的是自己那一筆**，不是被搶走的那一筆。
    func testNameSquattedFallsBackToItsOwnSuffixedRecord() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        let suffixed = MemberRecordName.suffixed(code: code, me: me, suffix: "ABC23456")
        await seedFamilyForMemberRoute(gateway, world: world, memberRecordName: suffixed)
        await seedMyMemberRecord(gateway, name: suffixed, activation: reviewedActivation(service))
        var squatted = MemberRecordDTO(recordName: memberName)
        squatted.creatorUserRecordName = "_squatter"
        squatted.memberId = "_squatter"
        squatted.familyCode = code
        squatted.state = MemberRecordState.active
        await gateway.setMemberRecord(squatted)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let writes = await gateway.memberSaves
        XCTAssertEqual(writes.map(\.recordName), [suffixed], "只寫自己那一筆")
        let squattedAfter = await gateway.memberRecords[memberName]
        let stolen = try XCTUnwrap(squattedAfter)
        XCTAssertEqual(stolen.memberId, "_squatter", "別人的記錄一個欄位都沒被動到")
    }

    // MARK: - 5. 還沒做 §6 檢視／建立者還不是 1.17

    func testCreatorNotOn117YetStopsBeforeWritingAnything() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        var fields = try snapshotFields(of: world)
        // 有 extSyncState（開關開），但沒有 extEpoch、沒有名單＝建立者還是 1.16。
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: 1, decidedAt: Date())
        for (key, value) in extras.encodedFields() where key == FamilyRecordExtras.Key.syncState {
            fields[key] = value
        }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: creator)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertTrue(service.memberWaitingForCreatorUpgrade)
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 0)
        let familyWrites = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(familyWrites, 0, "成員路線就算什麼都不做，也不回頭寫 family-<code>")
        XCTAssertFalse(StarEventRecorder.shared.isRecording, "沒啟用就不記事件")
    }

    /// §8「1.16 建立者＋1.17 成員、開關開」：AppConfig 已經是新鮮而且驗證過的 1，家庭記錄上卻還沒有 extSyncState
    /// （建立家庭的那支手機還是 1.16，或更新之後還沒同步過）。成員不因自己讀到 1 就開（§7.3），照 1.16 路線同步、
    /// 寫回被拒——設定頁要講「建立家庭的那支手機更新到最新版後…」，不是 1.16 的中性說明。
    ///
    /// 旗標要撐過整輪（1.16 路線每一輪都會經過 `clearTwoWayRouteStatus`），第二輪也還在；
    /// 不多任何雲端呼叫（身分本來就是為了 state-only 的判斷問的）。
    ///
    /// 負向對照（驗收時手動跑）：把 `noteTwoWaySyncRoute` 裡設旗標的那一行移到 `clearTwoWayRouteStatus` 之前、
    /// 清的那一步也不跳過這個旗標 → 這一支必翻紅。
    func testSwitchOnButCreatorHasNotWrittenItYetShowsTheWaitingTextOnTheLegacyRoute() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: creator)
        await gateway.rejectWrites(with: .permissionFailure)   // 正式 CloudKit：成員寫不進 family-<code>
        saveTrustedConfig(on: true, generation: 1)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertNil(service.twoWaySyncRoute, "仍是 1.16 路線")
        XCTAssertTrue(service.memberWaitingForCreatorUpgrade, "設定頁講「建立家庭的那支手機更新到最新版後…」")
        XCTAssertTrue(service.memberUploadNotAllowed, "寫回照 1.16 被拒（狀態卡的等待說明優先顯示）")
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "currentUserRecordName",
                               "saveFamilyRecord", "currentUserRecordName"],
                       "身分是 state-only 判斷本來就問的；提示不多任何呼叫")
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 0, "開關還沒生效：不寫成員記錄")
        XCTAssertFalse(StarEventRecorder.shared.isRecording, "不記事件")
        XCTAssertNil(MemberSyncState.load(code: code))
        let after = await gateway.fields(of: familyName)
        XCTAssertNil(after[FamilyRecordExtras.Key.syncState], "成員不替建立者寫開關")

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(service.memberWaitingForCreatorUpgrade, "第二輪仍在（不會被 1.16 路線的收尾清掉）")

        // 建立家庭的那支手機更新並同步了：記錄上有開關、epoch 與（空的）名單 → 這台改走成員路線，
        // 等待說明收掉、換成 §6 檢視。
        await seedFamilyForMemberRoute(gateway, world: world, rosterStatus: MemberRosterStatus.pending)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.twoWaySyncRoute, .member)
        XCTAssertFalse(service.memberWaitingForCreatorUpgrade)
        XCTAssertTrue(service.memberNeedsActivationReview)
    }

    /// 同一個情境的反面：開關是關（或從沒讀成功過）、這台自己低於 minBuild——都不提示，而且呼叫序列和 1.16
    /// 逐字相同（連身分都不問）。低於 minBuild 時要更新的是這台，講「更新建立家庭的那支手機」是錯的。
    func testNoWaitingTextWhenTheSwitchIsOffOrThisBuildIsBelowMinBuild() async throws {
        for scenario in 0..<3 {
            let label: String
            switch scenario {
            case 0:
                label = "AppConfig 是關"
                saveTrustedConfig(on: false, generation: 0)
            case 1:
                label = "從沒讀成功過"
                AppConfigCache.clear(in: .standard)
            default:
                label = "這台低於 minBuild"
                saveTrustedConfig(on: true, generation: 1, minBuild: 999_999)
            }
            let world = try makeWorld()
            let gateway = FakeFamilyCloudGateway()
            await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: creator)
            await gateway.rejectWrites(with: .permissionFailure)

            let service = CloudKitSyncService(gateway: gateway)
            _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

            XCTAssertFalse(service.memberWaitingForCreatorUpgrade, label)
            XCTAssertTrue(service.memberUploadNotAllowed, label)
            let calls = await gateway.calls
            XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "saveFamilyRecord", "currentUserRecordName"],
                           "\(label)：1.16 的序列（最後一個身分查詢是 1.16 就有的「寫回被拒」判斷）")
        }
    }

    // MARK: - 1.17.1 第二輪 F14：從沒讀完過 AppConfig 時先讀一次再決定路線

    /// 重裝／快取被清的裝置，記錄上開關是開：進閘門前先讀一次 AppConfig；這台低於 minBuild → 這一輪就走 1.16 路線，
    /// 不會用 `?? 0` 先以雙向路線跑一輪。
    func testF14NeverReadAppConfigReadsOnceAndHonoursMinBuildOnTheFirstRound() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setAppConfig(trustedConfigDTO(on: true, generation: 1, minBuild: 999_999))
        await seedFamilyForMemberRoute(gateway, world: world)
        XCTAssertNil(AppConfigCache.load())

        let service = CloudKitSyncService(gateway: gateway)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let fetches = await gateway.callCount("fetchAppConfig")
        XCTAssertEqual(fetches, 1, "進閘門前讀一次")
        XCTAssertEqual(AppConfigCache.load()?.lastKnownMinBuild, 999_999)
        XCTAssertNil(service.twoWaySyncRoute, "低於 minBuild：第一輪就不走雙向路線")
        XCTAssertFalse(service.memberNeedsActivationReview)

        // 第二輪：已經有快取，不再多讀。
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let fetchesAfter = await gateway.callCount("fetchAppConfig")
        XCTAssertEqual(fetchesAfter, 1)
    }

    /// 同一情境但讀不到（離線）：當關閉，走 1.16 路線；之後讀得到、build 也夠新才走成員路線。
    func testF14NeverReadAppConfigAndTheReadFailsIsTreatedAsOff() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setAppConfig(trustedConfigDTO(on: true, generation: 1, minBuild: 0))
        await gateway.setErrorOnce("fetchAppConfig", FamilyCloudError(code: .networkUnavailable, message: "offline"))
        await seedFamilyForMemberRoute(gateway, world: world)

        let service = CloudKitSyncService(gateway: gateway)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertNil(AppConfigCache.load(), "讀取失敗不動快取")
        XCTAssertNil(service.twoWaySyncRoute, "讀不到當關閉")
        XCTAssertFalse(service.memberNeedsActivationReview)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.twoWaySyncRoute, .member, "讀到了、build 夠新：照常走成員路線")
        XCTAssertTrue(service.memberNeedsActivationReview)
    }

    /// 1.17.1 第二輪 L5：名單還在等待允許時，建立者不合併這台（`MemberMergeGate.evaluate` 的 pending），這台的刪除
    /// 只在這台生效 → 同步卡講出筆數；允許之後（active）筆數收掉。
    func testPendingMemberSeesHowManyDeletionsAreNotSyncedYet() async throws {
        let world = try makeWorld()
        let template = TaskTemplate(family: world.family, title: "刷牙", iconName: "tooth", category: .hygiene, difficulty: .easy)
        world.context.insert(template)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world, rosterStatus: MemberRosterStatus.pending)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        // 這台（成員）刪了範本：canonical 還沒有這筆標記。
        template.isActive = false
        template.updatedAt = Date()
        world.family.appendTombstone(id: template.id, kind: .template)
        try world.context.save()

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.memberRosterStatus, MemberRosterStatus.pending)
        XCTAssertEqual(service.memberPendingDeletions, 1)
        XCTAssertTrue(TwoWaySyncNoticesView.hasAny(service), "同步卡會顯示")
        XCTAssertEqual(TwoWaySyncNoticeText.pendingDeletions(1),
                       String(localized: "這台刪除的 1 筆資料要等家長允許這台之後才會同步，在那之前其他裝置仍看得到。"))

        // 家長允許了（active）：建立者會合併，提示收掉。
        await seedFamilyForMemberRoute(gateway, world: world, rosterStatus: MemberRosterStatus.active)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.memberPendingDeletions, 0)
    }

    /// §6：沒有 activation（第一次）就停在檢視，維持 1.16 的單向行為。
    func testActivationReviewBlocksTheWriteUntilItIsDone() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: nil)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertTrue(service.memberNeedsActivationReview)
        XCTAssertEqual(service.memberUploadState, .waitingForReview)
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 0, "完成檢視之前不寫記錄、不記事件")
        XCTAssertFalse(StarEventRecorder.shared.isRecording)
    }

    /// 1.17.1 第二輪（C）：§6 已經走過 ③ 對齊、記錄器以目前世代啟用，只是 ④ 寫記錄失敗（記錄上還沒有 activation）——
    /// 成員路線照樣判定「還要檢視」，但**不停**記錄器：重試之前新賺的星星要是事件。換世代之後舊的記錄器照舊停。
    func testRecorderKeepsRecordingWhileTheActivationIsStillMissingFromTheRecord() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: nil)
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: me),
                                          generation: 1, role: FamilySyncRoute.member.diagnosticName)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(service.memberNeedsActivationReview)
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "③ 已經對齊、只差 ④：繼續記")
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 0, "記錄照舊等 §6 完成才寫")

        await seedFamilyForMemberRoute(gateway, world: world, generation: 2)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertFalse(StarEventRecorder.shared.isRecording, "換世代：舊世代的記錄器照舊停")
    }

    /// §6.4：同一個 Apple ID 的第二台——記錄上有 activation，但這台不在 `reviewedByDevice` 裡。
    func testSecondDeviceOfTheSameAppleIDStillNeedsItsOwnReview() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: MemberActivation(activatedAt: Date(), generation: 1,
                                                                       reviewedByDevice: ["00000000"]))

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(service.memberNeedsActivationReview)
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 0)
    }

    /// §6.5：換世代（記錄上的 activation.generation 比目前舊）→ 重跑簡短版檢視。
    func testGenerationChangeRequiresAFreshReview() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world, generation: 2)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service, generation: 1))

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(service.memberNeedsActivationReview)
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 0)
    }

    // MARK: - 5b. ⑥a 星星重算（§3.1 步驟 6a、§4.3 第二段、§4.8）

    /// §4.3「所有已啟用的 1.17 裝置顯示與本機 store ＝ canonical ＋ 自己的待套用事件」。
    /// 建立者還沒套用這一筆時，本機要自己把它加上去。
    func testStarsAreRecalculatedAsCanonicalPlusPendingEvents() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        // canonical 和本機現在一模一樣（3／10）。
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service),
                                 events: [pendingEvent(child: kid.id, dCur: 3, dTot: 3)])

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(kid.currentStars, 6, "canonical 3 ＋ 待套用事件 3")
        XCTAssertEqual(kid.totalStarsEarned, 13)
        XCTAssertEqual(kid.starsUpdatedAt, Date(timeIntervalSince1970: 1_000),
                       "§4.3：寫回的星星時鐘照 canonical，不要憑空製造比 canonical 新的時鐘")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty, "這是解釋得了的差異")
    }

    /// §4.4 I3／I5、§4.5：成員端 outbox 超過 90 天（以本機記錄時間 `at` 為準）的事件。
    /// 1.17.1 第二輪（D）：這台自己還沒有結局的事件不管多老，**留在 outbox**（不移進 `expired`，不是「沒能傳回」）、
    /// 照樣送去成員記錄、照樣算進顯示值（年齡由建立者以成員記錄的伺服器時間判）。修正前這一支釘的是「過期的移進 expired、
    /// 不送、顯示值不算」：建立者 90 天沒開，成員的星星（含保留事件 K）先從顯示值掉下去，建立者一開又回來（F2）。
    func testOwnEventsOlderThan90DaysStillReachTheRecordAndTheDisplay() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemberRouteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outbox = StarEventOutbox(directory: directory)
        // 記錄器和服務共用同一個暫存 outbox（正式路徑兩邊都是 `.default()`）。
        StarEventRecorder.shared.configure(outbox: outbox)

        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        let now = Date()
        let stale = StarEvent.general(src: "adj:stale", child: kid.id, dCur: 100, dTot: 100, ep: epoch, by: me,
                                      at: now.addingTimeInterval(-91 * 86_400), now: now)
        let fresh = pendingEvent(child: kid.id, dCur: 3, dTot: 3)
        for event in [stale, fresh] { try outbox.appendPending(event, code: code, epoch: epoch) }
        try outbox.commit(ids: [stale.id, fresh.id], code: code)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let records = await gateway.memberRecords
        let saved = try XCTUnwrap(records[memberName])
        XCTAssertEqual(Set(StarEvent.decodeList(saved.starEventsJSON).events.map(\.id)), [stale.id, fresh.id],
                       "第 91 天的那一筆照樣送（記錄上帶著，建立者照伺服器時間計齡）")
        XCTAssertTrue(outbox.expiredEvents(code: code).isEmpty, "還沒有結局：不移進 expired")
        XCTAssertEqual(Set(outbox.allEvents(code: code).map(\.event.id)), [stale.id, fresh.id])
        XCTAssertEqual(kid.currentStars, 103, "本機顯示值 ＝ canonical 0 ＋ 3 ＋ 第 91 天的 100（不套 90 天窗口）")
    }

    /// 1.17.1 第二輪（D）：建立家庭的裝置 10 天沒發布（family 記錄的伺服器時間），這台還有 3 顆星星在等它——
    /// 設定頁同步卡與總覽（≥ 7 天）都寫「建立家庭的裝置已超過 10 天沒同步，這台的 3 顆星星要等它打開 App 才會進家庭資料」。
    func testQuietCreatorNoticeNamesTheDaysAndTheWaitingStars() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertNil(service.memberCreatorQuiet, "沒有在等的星星：不提示")
        try ownStarChange(kid, dCur: 3, dTot: 3, world: world)
        let fields = await gateway.fields(of: familyName)
        await gateway.setRecord(familyName, FakeFamilyCloudGateway.FakeRecord(
            fields: fields, creator: creator, lastModifier: creator,
            modificationDate: Date().addingTimeInterval(-10 * 86_400 - 3_600)))

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(service.memberCreatorQuiet, MemberCreatorQuiet(days: 10, stars: 3))
        XCTAssertEqual(service.memberCreatorQuiet?.showsBanner, true)
        XCTAssertTrue(TwoWaySyncNoticesView.hasAny(service))
        let text = TwoWaySyncNoticeText.creatorQuiet(days: 10, stars: 3)
        XCTAssertEqual(text, String(localized: "建立家庭的裝置已超過 \(10) 天沒同步，這台的 \(3) 顆星星要等它打開 App 才會進家庭資料。"))
        XCTAssertTrue(text.contains("10"), "提示文字含天數：\(text)")
        XCTAssertEqual(kid.currentStars, 3, "星星照樣顯示")
    }

    /// PR6a 上線後必然出現的情境：建立者把成員的事件判成「等家長確認後略過」
    /// （寫進 `extDecidedStarEvents`），canonical 的星星維持 B，成員本機卻已經是 B＋5
    /// 而且 `starsUpdatedAt` 比較新。沒有 ⑥a 的話，`SnapshotMergeService.swift:678-680`
    /// 的最後寫入者勝會讓本機值永遠贏，那 5 顆幽靈星星退不回去也沒有人知道。
    /// §4.8 的規則是「先不覆蓋、記下差異」，寬限期後由第 7 個 PR 的確認卡收尾。
    func testDecidedEventLeavesTheLocalDifferenceFlaggedInsteadOfSilent() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        let event = pendingEvent(child: kid.id, dCur: 5, dTot: 5)
        // canonical 維持 3／10，而且已經把這筆事件判成略過。
        await seedFamilyForMemberRoute(gateway, world: world, decided: [event.id])
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service), events: [event])
        // 成員本機已經加過這 5 顆（PointsService 會把時鐘設成現在）。
        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = Date()
        try world.context.save()

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(kid.currentStars, 8, "§4.8：無法解釋的差異這一輪不覆蓋")
        let diff = try XCTUnwrap(UnexplainedStarStore.load(code: code)[kid.id],
                                 "差異要被記下來，第 7 個 PR 的確認卡才有東西可以問")
        XCTAssertEqual(diff.currentDelta, 5, "本機比「canonical ＋ 待套用」多 5 顆")
        XCTAssertEqual(diff.successfulReadsSince, 1)
    }

    /// §4.8 的寬限期是「30 分鐘**而且**至少 2 輪成功讀取」，所以旗標必須跨輪活著
    /// （`UnexplainedStars.<code>`，UserDefaults）。每一輪都從 1 開始的話，
    /// `StarEventLedger.needsConfirmation` 永遠回 false，第 7 個 PR 的確認卡不會出現，
    /// 那幾顆對不起來的星星就真的沒有人會問了。
    func testUnexplainedDiffKeepsCountingAcrossRounds() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        let event = pendingEvent(child: kid.id, dCur: 5, dTot: 5)
        await seedFamilyForMemberRoute(gateway, world: world, decided: [event.id])
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service), events: [event])
        // 同一個 Apple ID 上的另一台（1.16）加過這 5 顆：本機時鐘比 canonical 新。
        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = Date()
        try world.context.save()

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let first = try XCTUnwrap(UnexplainedStarStore.load(code: code)[kid.id])
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let second = try XCTUnwrap(UnexplainedStarStore.load(code: code)[kid.id])

        XCTAssertEqual(first.successfulReadsSince, 1)
        XCTAssertEqual(second.successfulReadsSince, 2, "第二輪要在第一輪的基礎上加，不是重新算")
        XCTAssertEqual(second.firstSeenAt, first.firstSeenAt, "發現時間是第一次那一刻，寬限期才算得準")
        XCTAssertEqual(kid.currentStars, 8, "兩輪都不覆蓋")
    }

    /// 安全網：canonical 沒有的小孩（§6.3「只在這台」、或等家長決定刪除的）沒有基準，
    /// 拿 0 當基準會把他的星星清成 0。這一條就是那個誤刪的回歸鎖。
    func testAChildMissingFromCanonicalKeepsHisStars() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))

        // canonical 拍完快照之後才新增的小孩：伺服器那邊還沒有他。
        let onlyHere = UserProfile(family: world.family, name: "小寶", role: .child,
                                   avatarName: "figure.child")
        world.context.insert(onlyHere)
        onlyHere.currentStars = 7
        onlyHere.totalStarsEarned = 7
        onlyHere.starsUpdatedAt = Date()
        try world.context.save()

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles,
                                      context: world.context)

        XCTAssertEqual(onlyHere.currentStars, 7, "沒有基準就不碰他的星星")
        XCTAssertEqual(onlyHere.totalStarsEarned, 7)
        XCTAssertNil(UnexplainedStarStore.load(code: code)[onlyHere.id], "也不該留旗標")
    }

    /// §4.8 的另一半，也是「幽靈星星」真正退得回去的那一格：本機多出來的 5 顆
    /// **解釋得了**——它就是那一筆被建立者判成「略過」的事件，而且本機時鐘照 §4.3
    /// 停在 canonical 的那一刻（成員端寫回星星一律用 canonical 的時鐘）。
    /// 這種差異不進 §4.8 的旗標，⑥a 當場把顯示值退回 canonical。
    ///
    /// **沒有 ⑥a 的話**：③ 的標準合併在星星時鐘相同時保留本機
    /// （`SnapshotMergeService.swift:944` 的 `rStarsClock > lStarsClock ? r : l`），
    /// 本機就停在 8／15，那 5 顆永遠留在畫面上，而且下一輪還會被匯出去。
    func testDecidedEventRollsBackGhostStarsAndExportsTheRecalculatedValue() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let canonicalClock = Date(timeIntervalSince1970: 1_000)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        let event = pendingEvent(child: kid.id, dCur: 5, dTot: 5)
        // canonical 維持 3／10（事件已被判成略過，星星不會因為它而變動）。
        await seedFamilyForMemberRoute(gateway, world: world, decided: [event.id])
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service), events: [event])

        // 成員端當初照 §4.3 把這 5 顆加在本機顯示值上，時鐘留在 canonical 的那一刻。
        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(kid.currentStars, 3, "建立者判成略過 → 那 5 顆退回 canonical，不留幽靈星星")
        XCTAssertEqual(kid.totalStarsEarned, 10)
        XCTAssertEqual(kid.starsUpdatedAt, canonicalClock, "§4.3：時鐘照 canonical")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty,
                      "解釋得了的差異不留 §4.8 旗標（旗標是要拿去問家長的）")

        // ⑥a 在 ⑥c 匯出之前跑：送上去的快照帶的是重算後的值，不是那 8 顆。
        let stored = await gateway.memberRecords[memberName]
        let saved = try XCTUnwrap(stored)
        let payload = try XCTUnwrap(saved.dataJSON)
        let decoded = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: payload)
        XCTAssertEqual(decoded.children.first { $0.id == kid.id }?.currentStars, 3,
                       "匯出的是重算後的值（⑥a 排在 ⑥c 之前）")
    }

    // MARK: - 5c. PR7 驗收修正：§4.8 旗標自己翻回來（必修 1）
    //
    // 負向對照（驗收時手動跑，不進版）：
    //   * 把 `recalculateLocalStars` 裡「值相同也記出處」那一段拿掉 → 驗收員情境必翻紅；
    //   * 把 `PointsService` 的 `record(writing: child, …)` 改回 `record({ … })` → 上傳之後再扣星的
    //     那一支必翻紅；
    //   * 把出處的累加改成「直接蓋成寫入後的值」（規格最字面的讀法）→ 鏡射混進來的那一支必翻紅
    //     （F18 的星星被靜默採用 canonical 蓋掉）；
    //   * 把［加進家庭］的金額改回旗標上的「本機 −（canonical＋待套用）」→ 金額那一支必翻紅（＋5≠＋2）；
    //   * 把判定改成「沒有待套用事件就清旗標」→ F18 釘點必翻紅（ConfirmationCardsTests 的
    //     `testMirroredSiblingValueStillRaisesTheCardF18`、這裡的 `testDecidedEventLeaves…`／
    //     `testUnexplainedDiffKeepsCounting…`）。

    /// **驗收員情境**（PR7_VERDICT 必修 1，規格 §4.8「已知殘留」＋§12 第 7 列驗收）：
    /// 這台自己加 3 顆（PointsService 同款：記事件 → 改值、時鐘設 now → 存檔 → commit），
    /// 送上成員記錄；建立者那一輪同時套用這筆 +3 與另一筆 −3（淨變動 0）→ canonical 值與
    /// 星星時鐘都不變、兩筆 id 進 A。本機 8 顆仍然比 canonical 新、沒有待套用事件——
    /// 旗標要自己翻回來（採用 canonical、不出卡），不能留到 30 分鐘後讓［加進家庭］把已套用的 +3 再加一次。
    ///
    /// 這一支刻意用**不帶小孩**的 `record`（驗收員原稿）：釘住的是重算時的出處（寫入點 (a)：
    /// 值相同也記），不靠 PointsService 的累加。
    func testVerifierNetZeroRoundOwnActionResidualSelfHeals() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let canonicalClock = Date(timeIntervalSince1970: 1_000)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let canonicalFields = try snapshotFields(of: world)   // canonical 5/10@1000

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))

        // 第 1 輪：啟用（記錄器開始記）。
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "前置：成員已啟用、記錄器在記")

        // 這台自己的動作（和 PointsService 同一個順序）。
        var ownEventId: UUID?
        let outcome = StarEventRecorder.shared.record { session in
            let event = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id,
                                          dCur: 3, dTot: 3, ep: session.epoch, by: session.by)
            ownEventId = event.id
            return event
        }
        XCTAssertEqual(outcome, .recorded)
        kid.currentStars += 3
        kid.totalStarsEarned += 3
        kid.starsUpdatedAt = Date()
        try world.context.save()
        StarEventRecorder.shared.commit()
        let eventId = try XCTUnwrap(ownEventId)

        // 第 2 輪：送上成員記錄；本機 8/13 ＝ canonical 5 ＋ 待套用 3，解釋得了。
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(kid.currentStars, 8)
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty, "前置：第 2 輪沒有旗標")

        // 建立者那一輪：+3（這台）與 −3（別人）同輪套用，淨變動 0 → canonical 5/10@1000 不動，A 收兩筆。
        await seedCreatorRound(gateway, canonical: canonicalFields, applied: [eventId, UUID()])

        // 第 3、4 輪。
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let flag = UnexplainedStarStore.load(code: code)[kid.id]
        XCTAssertNil(flag, "§4.8／§12-7：這台自己寫的殘留要自己翻回來，不能留旗標、不能出卡")
        XCTAssertEqual(kid.currentStars, 5, "採用 canonical")
        XCTAssertEqual(kid.totalStarsEarned, 10)
        XCTAssertEqual(kid.starsUpdatedAt, canonicalClock, "時鐘照 canonical（§4.3）")
        XCTAssertTrue(UnexplainedStarCard.visibleDiffs(UnexplainedStarStore.load(code: code),
                                                       now: Date().addingTimeInterval(3_600)).isEmpty,
                      "一小時後也不會出卡（［加進家庭］沒有機會把已套用的 +3 再加一次）")
    }

    /// 上傳那一輪之後、建立者淨變動 0 的那一輪之前，家長**又**在這台扣了一次星（真的走
    /// `PointsService.applyPenalty`）：第一筆已套用、第二筆還在路上。出處靠寫入點 (d) 的累加
    /// 跟上第二筆，下一輪照樣自己翻回來，值＝canonical ＋ 還在路上的那一筆。
    func testOwnStarChangesAfterTheUploadRoundStillSelfHealAfterANetZeroRound() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let canonicalClock = Date(timeIntervalSince1970: 1_000)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let canonicalFields = try snapshotFields(of: world)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        // 第一筆：扣 2 顆（pen:<id>:apply），第 2 輪送出去。
        let firstPenalty = UUID()
        XCTAssertEqual(PointsService.applyPenalty(child: kid, stars: 2, recordId: firstPenalty), 2)
        try world.context.save()
        StarEventRecorder.shared.commit()
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(kid.currentStars, 3)

        // 第二筆：再扣 1 顆（還沒送出去）。
        XCTAssertEqual(PointsService.applyPenalty(child: kid, stars: 1, recordId: UUID()), 1)
        try world.context.save()
        StarEventRecorder.shared.commit()
        XCTAssertEqual(kid.currentStars, 2)

        // 建立者把第一筆（−2）和別人的 +2 同輪套用：淨變動 0，canonical 5/10@1000 不動。
        let firstId = StarEventLedger.eventId(src: StarEventSource.penaltyApply(penaltyId: firstPenalty))
        await seedCreatorRound(gateway, canonical: canonicalFields, applied: [firstId, UUID()])

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertNil(UnexplainedStarStore.load(code: code)[kid.id], "自己的兩筆都交代得出來：不留旗標")
        XCTAssertEqual(kid.currentStars, 4, "canonical 5 − 還在路上的 1")
        XCTAssertEqual(kid.totalStarsEarned, 10)
        XCTAssertEqual(kid.starsUpdatedAt, canonicalClock)
    }

    /// F18 釘點（出處累加的方向）：同 Apple ID 的 1.16 先經鏡射加了 2 顆，**之後**家長在這台
    /// 扣 1 顆。出處只累加自己那一筆（−1），所以本機值 ≠ 出處 → 照舊記旗標、不覆蓋；
    /// 把累加改成「直接蓋成寫入後的值」就會把 1.16 的 2 顆當成自己的、靜默採用 canonical。
    func testMirroredStarsMixedWithOwnChangesAreNeverAdoptedSilently() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        try mirroredStarChange(kid, dCur: 2, dTot: 2, world: world)          // 1.16 兄弟裝置 +2
        XCTAssertEqual(PointsService.applyPenalty(child: kid, stars: 1, recordId: UUID()), 1)
        try world.context.save()
        StarEventRecorder.shared.commit()
        XCTAssertEqual(kid.currentStars, 6)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(kid.currentStars, 6, "§4.8：鏡射來的 2 顆這一輪不覆蓋")
        let diff = try XCTUnwrap(UnexplainedStarStore.load(code: code)[kid.id], "差異記下來，寬限期後出卡")
        XCTAssertEqual(diff.currentDelta, 2, "本機 6 −（canonical 5 − 待套用 1）")
        let addable = try XCTUnwrap(UnexplainedStarCard.addableDelta(
            local: StarsValue(of: kid), recorded: SelfWrittenStars.load(code: code)[kid.id],
            siblingWriterKnown: StarSiblingWriters.isKnown(code: code)))
        XCTAssertEqual(addable.cur, 2, "［加進家庭］只加 1.16 的那 2 顆")
        XCTAssertEqual(addable.tot, 2)
    }

    /// ［加進家庭］的安全語意（PR7 驗收必修 1「按鈕本身」）：本機同時掛著「自己已被套用的 +3 殘留」
    /// 和「1.16 鏡射來的 +2」。旗標上的差額是 +5，但按下去只能記 +2——記 +5 就是把 A 裡的 +3 再加一次。
    /// 按完之後下一輪自己收斂：本機＝canonical ＋ 這筆 adj。
    func testAddToFamilyAddsOnlyTheMirroredPartNeverTheAlreadyAppliedResidual() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let canonicalClock = Date(timeIntervalSince1970: 1_000)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let canonicalFields = try snapshotFields(of: world)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let ownId = try ownStarChange(kid, dCur: 3, dTot: 3, world: world)   // 自己 +3
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        try mirroredStarChange(kid, dCur: 2, dTot: 2, world: world)          // 1.16 兄弟裝置 +2
        await seedCreatorRound(gateway, canonical: canonicalFields, applied: [ownId, UUID()])   // +3 −3 淨 0
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let diff = try XCTUnwrap(UnexplainedStarStore.load(code: code)[kid.id])
        XCTAssertEqual(diff.currentDelta, 5, "前置：旗標上的差額含已套用的 +3 殘留")
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertTrue(service.addUnexplainedDiffToFamily(childId: kid.id, code: code,
                                                         profiles: world.profiles, proof: proof))
        let adjustments = outbox.committedEvents(code: code).filter { $0.src.hasPrefix("adj:") && $0.id != ownId }
        XCTAssertEqual(adjustments.count, 1)
        XCTAssertEqual(adjustments.first?.dCur, 2, "只加 1.16 的那 2 顆，已在 A 的 +3 不再加")
        XCTAssertEqual(adjustments.first?.dTot, 2)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertNil(UnexplainedStarStore.load(code: code)[kid.id], "按完下一輪就收斂")
        XCTAssertEqual(kid.currentStars, 7, "canonical 5 ＋ adj 2（不是 10）")
        XCTAssertEqual(kid.totalStarsEarned, 12)
    }

    /// ［加進家庭］的安全閘：同一個 Apple ID 上還有另一台完成檢視的 1.17（記錄上的
    /// `reviewedByDevice` 不只這台）——鏡射進來的星星可能是它的事件，這台分辨不出來，
    /// 卡片只給［以家庭資料為準］，按鈕的服務層入口也什麼都不記。
    func testAddToFamilyIsWithheldWhenAnotherDeviceOnThisAppleIDSendsStarEvents() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: MemberActivation(
            activatedAt: Date(timeIntervalSince1970: 1), generation: 1,
            reviewedByDevice: [service.memberDeviceTag, "sibling-device-tag"].sorted()))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(StarSiblingWriters.isKnown(code: code), "記錄上還有另一台檢視過的 1.17")

        try mirroredStarChange(kid, dCur: 3, dTot: 3, world: world)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertNotNil(UnexplainedStarStore.load(code: code)[kid.id], "前置：差異照樣記下（不靜默）")

        XCTAssertNil(UnexplainedStarCard.addableDelta(
            local: StarsValue(of: kid), recorded: SelfWrittenStars.load(code: code)[kid.id],
            siblingWriterKnown: StarSiblingWriters.isKnown(code: code)))
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertFalse(service.addUnexplainedDiffToFamily(childId: kid.id, code: code,
                                                          profiles: world.profiles, proof: proof))
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "一筆 adj 都不記")
    }

    // MARK: - 5d. PR7 驗收修正：§7.3「開啟變成關閉」（必修 6 的 S12）
    //
    // 負向對照（驗收時手動跑，不進版）：把 performSync 裡的 `restoreMemberStarsAfterSwitchOff` 呼叫
    // 拿掉 → 前兩支必翻紅（本機停在含待套用事件的 8 顆）；把 `memberPausedStarEvents` 的設定拿掉
    // → 第一支必翻紅。

    /// 開關從開變關：顯示「雙向同步暫停中」，**不刪任何東西**（成員記錄、outbox、ext* 都留著）。
    /// 1.17.1 第二輪（B）：這台自己記的、還沒有結局的 +3 **不退**（以前退回 canonical 5，重開換世代之後那 3 顆就消失了，F8）；
    /// 設定頁寫「這台還沒傳回的 3 顆星星留在這台；…重新開啟時以家庭資料為準」（審查 P2-2：不承諾一定補回）。
    /// 之後關閉期間照 1.16 在本機加減的星星照常。
    func testSwitchOffKeepsOwnUnresolvedStarsShowsTheNoticeAndDeletesNothing() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let canonicalClock = Date(timeIntervalSince1970: 1_000)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let canonicalFields = try snapshotFields(of: world)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let ownId = try ownStarChange(kid, dCur: 3, dTot: 3, world: world)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(kid.currentStars, 8, "前置：開關開著時顯示 canonical ＋ 待套用")
        XCTAssertNil(service.memberPausedStarEvents)

        // Austin 關掉開關：建立者把 extSyncState.on 寫成 false（這筆 +3 還沒被套用）。
        await seedCreatorRound(gateway, canonical: canonicalFields, applied: [], syncOn: false)
        await gateway.rejectWrites(with: .permissionFailure)   // 成員照 1.16 寫不進 family-<code>
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(kid.currentStars, 8, "B：自己還沒有結局的 +3 留在本機（canonical 5 ＋ 3）")
        XCTAssertEqual(kid.totalStarsEarned, 13)
        XCTAssertEqual(kid.starsUpdatedAt, canonicalClock, "時鐘照 canonical")
        XCTAssertEqual(service.memberPausedStarEvents, 1, "「有 1 筆星星變動暫停傳回」")
        XCTAssertEqual(service.memberPausedKeptStars, 3, "「這台還沒傳回的 3 顆星星留在這台」")
        XCTAssertFalse(StarEventRecorder.shared.isRecording, "停止記錄事件")
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [ownId], "outbox 不刪")
        let records = await gateway.memberRecords
        let mine = try XCTUnwrap(records[memberName], "成員記錄不刪")
        XCTAssertEqual(StarEvent.decodeList(mine.starEventsJSON).events.map(\.id), [ownId])
        let familyFields = await gateway.fields(of: familyName)
        XCTAssertNotNil(familyFields[FamilyRecordExtras.Key.epoch], "ext* 一個都沒被拿掉")
        XCTAssertNotNil(familyFields[FamilyRecordExtras.Key.roster])
        XCTAssertEqual(MemberSyncState.load(code: code)?.activated, false)

        // 關閉期間照 1.16 在本機扣星（記錄器沒在記 → 直接改值），下一輪不會再被還原。
        XCTAssertEqual(PointsService.applyPenalty(child: kid, stars: 1, recordId: UUID()), 1)
        try world.context.save()
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(kid.currentStars, 7, "還原只在「開 → 關」那一輪做一次：關閉期間的 −1 照 1.16 留著")
        XCTAssertEqual(service.memberPausedStarEvents, 1)
    }

    /// B 測試 (2)：kill switch 關 → 開。關閉那一輪 +3 留在本機（不退）；Austin 加 generation 重開之後，§6.5 檢視
    /// 把這筆舊世代事件丟掉、淨差額折進一筆新的保留事件（+3），顯示值一路都是 8，不會「關一次就少 3 顆」。
    func testKillSwitchOffThenOnFoldsTheUnresolvedStarsIntoOneKeepEvent() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()
        let canonicalFields = try snapshotFields(of: world)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let ownId = try ownStarChange(kid, dCur: 3, dTot: 3, world: world)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(kid.currentStars, 8, "前置")

        // 關：建立者寫 off（+3 沒被套用）。成員照 1.16 寫不進 family-<code>（成員記錄照常寫得進去）。
        await seedCreatorRound(gateway, canonical: canonicalFields, applied: [], syncOn: false)
        await gateway.setErrorAlways("saveFamilyRecord",
                                     FamilyCloudError(code: .permissionFailure, message: "Fake write rejected"))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(kid.currentStars, 8, "關閉那一輪不退")

        // 開：generation 加 1、換新 epoch。成員路線停在 §6.5 檢視。
        await seedCreatorRound(gateway, canonical: canonicalFields, applied: [], syncOn: true,
                               generation: 2, epochValue: "epoch-2")
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(service.memberNeedsActivationReview, "前置：§6.5 換世代要檢視")
        XCTAssertEqual(kid.currentStars, 8, "檢視之前也不變")

        let backup = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemberRouteTests-backup-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: backup) }
        let coordinator = MemberActivationCoordinator(code: code, gateway: gateway,
                                                      deviceTag: service.memberDeviceTag, outbox: outbox,
                                                      defaults: .standard, backupDirectory: backup,
                                                      appVersion: "1.17.1")
        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.mode, .generationChanged)
        XCTAssertTrue(coordinator.offersKeepLocalStars)
        XCTAssertEqual(coordinator.report.starDiffs.first?.keepCurrentDelta, 3)
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.phase, .activated)

        let records = await gateway.memberRecords
        let events = StarEvent.decodeList(records[memberName]?.starEventsJSON).events
        XCTAssertFalse(events.contains { $0.id == ownId }, "舊世代那一筆照 §6.5 丟掉")
        XCTAssertEqual(events.map(\.dCur), [3], "由一筆新世代的保留事件折回")
        XCTAssertEqual(events.first?.ep, "epoch-2")
        XCTAssertEqual(kid.currentStars, 8, "顯示值不變")
        XCTAssertEqual(kid.totalStarsEarned, 13)
    }

    /// 還原只拿掉**這台自己造成**的虛的星星：同 Apple ID 的 1.16 鏡射來的 2 顆（F18，交代不出來的
    /// 那一部分）照樣留著——還原成 canonical 會經私有庫鏡射回那台舊裝置，等於靜默刪掉。
    func testSwitchOffKeepsStarsMirroredFromAnOldDeviceOnTheSameAppleID() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()
        let canonicalFields = try snapshotFields(of: world)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        try ownStarChange(kid, dCur: 3, dTot: 3, world: world)               // 自己 +3（待套用）
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        try mirroredStarChange(kid, dCur: 2, dTot: 2, world: world)          // 1.16 兄弟裝置 +2
        let mirroredClock = kid.starsUpdatedAt

        await seedCreatorRound(gateway, canonical: canonicalFields, applied: [], syncOn: false)
        await gateway.rejectWrites(with: .permissionFailure)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(kid.currentStars, 10, "canonical 5 ＋ 自己還沒有結局的 3（第二輪 B 起不退）＋ 1.16 的 2")
        XCTAssertEqual(kid.totalStarsEarned, 15)
        XCTAssertEqual(kid.starsUpdatedAt, mirroredClock, "時鐘留著，1.16 的合併才不會把那 2 顆蓋掉")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty, "關閉期間不跑 §4.8，旗標清掉")
    }

    /// 鐵則 1：開關從沒開過的家庭（記錄上沒有 extSyncState、這台沒有 MemberSyncState），
    /// 一輪 1.16 同步不還原星星、不出暫停提示。
    func testFamilyThatNeverTurnedTheSwitchOnGetsNoRestoreAndNoNotice() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: creator)
        await gateway.rejectWrites(with: .permissionFailure)
        kid.currentStars = 8                                                  // 1.16：本機加的星
        kid.totalStarsEarned = 13
        kid.starsUpdatedAt = Date()
        try world.context.save()

        let service = CloudKitSyncService(gateway: gateway)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(kid.currentStars, 8, "1.16：本機較新的星星照留")
        XCTAssertNil(service.memberPausedStarEvents)
        XCTAssertNil(MemberSyncState.load(code: code))
        XCTAssertNil(SelfWrittenStars.load(code: code)[kid.id])
    }

    // MARK: - 5e. PR7 驗收修正：成員記錄清理佇列不靠家庭代碼（必修 2）

    /// 成員離線時離開家庭：記錄沒刪掉、進了佇列，本機家庭代碼已經清掉。舊的唯一重試點在
    /// `performSync` 裡——沒有代碼時同步根本不跑，明文家庭資料永遠留在公開庫（F14）。
    /// App 冷啟動／回前景呼叫的 `retryPendingMemberRecordCleanup` 不看代碼，照樣刪得掉。
    ///
    /// 負向對照（驗收時手動跑）：把 `retryPendingMemberRecordCleanup` 改成先檢查家庭代碼
    /// （和同步那一輪同一個前提）→ 這一支必翻紅。
    func testCleanupQueueIsRetriedEvenWithoutAFamilyCode() async throws {
        let gateway = FakeFamilyCloudGateway()
        await seedMyMemberRecord(gateway, activation: nil)       // 還帶著內容、沒刪掉的那一筆
        PendingMemberRecordCleanup.enqueue(memberName)
        UserDefaults.standard.removeObject(forKey: "familyCode")   // 離開了：代碼已清
        let service = CloudKitSyncService(gateway: gateway)

        // 舊路：同步那一輪一開頭就 return，佇列動不到。
        let world = try makeWorld()
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let before = await gateway.memberRecords
        XCTAssertNotNil(before[memberName], "前置：沒有代碼時同步不跑，記錄還在")

        await service.retryPendingMemberRecordCleanup()

        let after = await gateway.memberRecords
        XCTAssertNil(after[memberName], "明文家庭資料不留在公開庫（F14）")
        XCTAssertTrue(PendingMemberRecordCleanup.entries().isEmpty, "刪掉了就出佇列")
    }

    /// 1.17.3（審查 P2-A）：⑦ 寫入遇到 `serverRecordChanged`（同一個 Apple ID 的另一台剛寫過）、重讀之後的 activation 照較新的
    /// 那一版：(a) B2 剛「只清除這台」摘掉自己的代號 → 寫上去的也沒有 B2（以前沿用這一輪讀到的舊清單，把 B2 寫回去，之後最後一台
    /// 離開只摘自己、留下孤兒記錄）；(b) B3 剛完成 §6.4 加進來 → 寫上去的保留 B3（以前把它拿掉，B3 下一輪被迫重檢視）；
    /// (c) 較新的那一版已經沒有這台的代號 → 這一輪不寫（下一輪照記錄重判 §6），不把舊清單寫回去。
    func testConflictRetryRecomputesTheActivationFromTheFresherRecord() async throws {
        // (說明, 讀到時記錄上的別台代號, 重讀時記錄上的別台代號, 重讀時還有沒有這台, 寫入次數（含第一次的衝突）)
        let cases: [(label: String, before: [String], fresher: [String], fresherHasMe: Bool, writes: Int)] = [
            ("兄弟剛離開", ["tag-b2"], [], true, 2),
            ("兄弟剛加入", [], ["tag-b3"], true, 2),
            ("這台的代號不在了", [], ["tag-b3"], false, 1),
        ]
        for testCase in cases {
            let world = try makeWorld()
            let base = FakeFamilyCloudGateway()
            let gateway = HookedFamilyCloudGateway(base: base)
            let service = CloudKitSyncService(gateway: gateway)
            let myTag = service.memberDeviceTag
            await seedFamilyForMemberRoute(base, world: world)
            await seedMyMemberRecord(base, activation: MemberActivation(
                activatedAt: Date(timeIntervalSince1970: 1), generation: 1,
                reviewedByDevice: (testCase.before + [myTag]).sorted()))
            // 第一次寫入當成衝突；重讀（第二次讀自己的記錄）之前，另一台改了記錄上的代號清單。
            await base.setErrorOnce("saveMemberRecord", FamilyCloudError(code: .serverRecordChanged, message: "stale"))
            let fresherTags = (testCase.fresher + (testCase.fresherHasMe ? [myTag] : [])).sorted()
            let counter = FetchCounter()
            let name = memberName
            await gateway.setMemberFetchHook { names in
                guard names == [name] else { return }
                counter.count += 1
                guard counter.count == 2, var record = await base.memberRecords[name] else { return }
                record.activation = MemberActivation(activatedAt: Date(timeIntervalSince1970: 1), generation: 1,
                                                     reviewedByDevice: fresherTags).encoded()
                record.recordChangeTag = "sibling-wrote"
                await base.setMemberRecord(record)
            }

            _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

            XCTAssertGreaterThanOrEqual(counter.count, 2, "前置（\(testCase.label)）：真的重讀了")
            let stored = await base.memberRecords[memberName]
            let tags = MemberActivation.decode(stored?.activation)?.reviewedByDevice ?? []
            XCTAssertEqual(tags, fresherTags, "P2-A（\(testCase.label)）：記錄上的代號照重讀到的那一版，不寫回舊清單")
            let writes = await base.callCount("saveMemberRecord")
            XCTAssertEqual(writes, testCase.writes, "P2-A（\(testCase.label)）：寫入次數（含第一次的衝突）")
        }
    }

    /// 1.17.3（P2-1 D5）：成員路線 ⑦ 寫入（或 noChange 而記錄就是自己的）之後，佇列裡同名的項目都撤掉——這台又在用
    /// 這筆記錄了（同一台離開後又用同一個代碼加回來）。摘代號的項目在回合開頭的清理本來就跳過（屬於目前的家庭代碼）；
    /// 舊的刪除項目在回合開頭刪不掉（離線）時同樣撤掉，下次開 App 才不會把這台正在用的記錄刪掉。
    func testMemberWriteCancelsQueuedCleanupsOfTheRecordItIsUsing() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        PendingMemberRecordCleanup.enqueue(memberName, mode: PendingMemberRecordCleanup.Mode.detach)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let first = await gateway.memberRecords[memberName]
        XCTAssertNotNil(first, "摘代號的項目屬於目前家庭：清理時跳過")
        let writes = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(writes, 1, "前置：⑦ 寫了")
        XCTAssertTrue(PendingMemberRecordCleanup.entries().isEmpty, "⑦ 寫入之後撤掉")

        PendingMemberRecordCleanup.enqueue(memberName)   // 舊項目（刪除）
        await gateway.setErrorOnce("deleteRecord", FamilyCloudError(code: .networkUnavailable, message: "offline"))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let second = await gateway.memberRecords[memberName]
        XCTAssertNotNil(second, "前置：回合開頭刪不掉")
        let deleteAttempts = await gateway.callCount("deleteRecord")
        XCTAssertEqual(deleteAttempts, 1, "前置：回合開頭試過一次")
        let writesAfter = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(writesAfter, 1, "前置：這一輪 noChange")
        XCTAssertTrue(PendingMemberRecordCleanup.entries().isEmpty, "noChange 而記錄是自己的：同樣撤掉")
    }

    // MARK: - 5f. PR7 驗收 UI 接線：outbox 的結局、成員狀態卡的提示與暱稱（必修 3／5／6）

    /// §4.4 I5：自己的事件出現在 A 或 extDecidedStarEvents 之後才從 outbox 移除（成員端的移除點，
    /// PR5／PR6a 只在寫記錄時濾掉、outbox 從來沒清過）；被略過的累計成「家長略過了 N 筆」（§4.6），
    /// 只提示一次——按［知道了］之後那一筆已經不在 outbox，不會再被算進來。
    ///
    /// 負向對照（驗收時手動跑）：拿掉 `performMemberSync` 開頭的 `pruneResolvedMemberOutbox` →
    /// 這一支必翻紅（outbox 還留著套用過的兩筆、沒有任何提示）。
    func testResolvedOutboxEventsArePrunedAndSkippedOnesRaiseTheNoticeOnce() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let appliedEvent = pendingEvent(child: kid.id, dCur: 2, dTot: 2)
        let skippedEvent = pendingEvent(child: kid.id, dCur: 5, dTot: 5)
        let unresolved = pendingEvent(child: kid.id, dCur: 1, dTot: 1)
        for event in [appliedEvent, skippedEvent, unresolved] {
            try outbox.appendPending(event, code: code, epoch: epoch)
        }
        try outbox.commit(ids: [appliedEvent.id, skippedEvent.id, unresolved.id], code: code)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world, decided: [skippedEvent.id], applied: [appliedEvent.id])
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [unresolved.id],
                       "套用過與決定過的從 outbox 移除，還沒有結局的留著（I5）")
        XCTAssertEqual(service.memberSkippedStarEvents, 1, "「家長略過了 1 筆」——套用過的那一筆不算")
        XCTAssertEqual(SkippedStarEventsNotice.count(code: code), 1, "持久：App 被殺掉也提示得到")
        XCTAssertTrue(TwoWaySyncNoticesView.hasAny(service))
        XCTAssertEqual(TwoWaySyncNoticeText.skipped(service.memberSkippedStarEvents),
                       String(localized: "家長略過了 1 筆星星變動，這些星星不會加進家庭資料。"))
        let records = await gateway.memberRecords
        XCTAssertEqual(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.map(\.id), [unresolved.id],
                       "成員記錄也只帶還沒有結局的")

        service.acknowledgeSkippedStarEvents()
        XCTAssertEqual(service.memberSkippedStarEvents, 0)
        XCTAssertEqual(SkippedStarEventsNotice.count(code: code), 0)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.memberSkippedStarEvents, 0, "只提示一次")
        XCTAssertFalse(TwoWaySyncNoticesView.hasAny(service))
    }

    /// 1.17.3（H4-4 3c）接線：指向本機已經不在的小孩、被建立者以略過結案的事件照樣從 outbox 移除，但不算進
    /// 「家長略過了 N 筆」；還在的小孩被略過的照舊算。
    func testSkippedEventsOfAChildNoLongerHereAreRemovedWithoutTheNotice() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let skippedHere = pendingEvent(child: kid.id, dCur: 5, dTot: 5)
        let skippedGone = pendingEvent(child: UUID(), dCur: 3, dTot: 3)
        for event in [skippedHere, skippedGone] {
            try outbox.appendPending(event, code: code, epoch: epoch)
        }
        try outbox.commit(ids: [skippedHere.id, skippedGone.id], code: code)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world, decided: [skippedHere.id, skippedGone.id])
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "兩筆都有結局：都從 outbox 移除")
        XCTAssertEqual(service.memberSkippedStarEvents, 1, "只算還在這台的小孩那一筆")
        XCTAssertEqual(SkippedStarEventsNotice.count(code: code), 1)
    }

    /// 實測前必修 C（成員這一側）：扣星（舊世代，家長在建立者手機上略過了）之後，家長在這台按「拒絕」——
    /// 1. 退回照樣記事件、送去成員記錄（結局由建立者決定）；
    /// 2. 這台的星星**不把它算進去**（§4.3 顯示值和建立者同一套配對規則），不會出現可以拿去兌換的虛的星星；
    /// 3. 建立者跟著把退回記成略過之後，這台從 outbox 移除它，提示「家長略過了 1 筆」（§4.4 I5）。
    func testRefundAfterASkippedSpendIsNeverShownAndIsDroppedOnceTheCreatorFollows() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 10
        kid.totalStarsEarned = 20
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()
        let redemption = UUID()
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world, decided: [spendId])
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(kid.currentStars, 10, "前置：和家庭資料一致")

        // 家長在這台按「拒絕」：和 RewardManagementView 同一個順序（記事件 → 改星星 → 存檔 → commit）。
        var refundId: UUID?
        XCTAssertEqual(StarEventRecorder.shared.record(writing: kid, { session in
            let event = StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: redemption), child: kid.id,
                                          dCur: 4, dTot: 0, ep: session.epoch, by: session.by)
            refundId = event.id
            return event
        }), .recorded)
        kid.currentStars += 4
        kid.starsUpdatedAt = Date()
        try world.context.save()
        StarEventRecorder.shared.commit()
        let refund = try XCTUnwrap(refundId)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(kid.currentStars, 10, "扣星被略過：退回不算進這台的星星")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty, "是自己寫的，不出 §4.8 卡片")
        var records = await gateway.memberRecords
        XCTAssertEqual(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.map(\.id), [refund],
                       "退回照樣送出，結局由建立者決定")

        // 建立者跟著略過（衍生的決定寫進已決定清單）。
        await seedFamilyForMemberRoute(gateway, world: world, decided: [spendId, refund])
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "有了結局就從 outbox 移除")
        XCTAssertEqual(service.memberSkippedStarEvents, 1, "「家長略過了 1 筆星星變動」")
        XCTAssertEqual(kid.currentStars, 10)
        records = await gateway.memberRecords
        XCTAssertTrue(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.isEmpty, "不再送出（不重送）")
    }

    /// 實測前必修 D：移除已經套用的事件**不會遺失、不會重送**——重算的基準是 canonical，而 canonical 早就含了
    /// 那一筆（§4.4 I2：V 與 A 同一次寫入）。移除之後本機星星＝canonical（一顆不少、不多加一次），
    /// 成員記錄不再帶它（建立者不會再讀到），之後每一輪都穩定。
    ///
    /// 負向對照（驗收時手動跑）：拿掉 `performMemberSync` 開頭的 `pruneResolvedMemberOutbox` →
    /// 這一支的 outbox 斷言翻紅（套用過的那一筆一直留著）。
    func testPruningAnAppliedEventNeitherLosesNorResendsIt() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        // 這台加 3 顆：事件送去成員記錄，本機 8。
        let eventId = try ownStarChange(kid, dCur: 3, dTot: 3, world: world)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(kid.currentStars, 8)
        var records = await gateway.memberRecords
        XCTAssertEqual(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.map(\.id), [eventId])

        // 建立者套用了：canonical 8／13、A 有它（同一次寫入）。
        await seedCreatorRound(gateway, canonical: try snapshotFields(of: world), applied: [eventId])
        for _ in 0 ..< 2 {
            _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
            XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "看到 A 就從 outbox 移除")
            XCTAssertEqual(kid.currentStars, 8, "canonical 已含這一筆：不少一顆")
            XCTAssertEqual(kid.totalStarsEarned, 13, "也不多加一次")
            records = await gateway.memberRecords
            XCTAssertTrue(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.isEmpty,
                          "成員記錄不再帶它：不重送")
        }
        XCTAssertEqual(service.memberSkippedStarEvents, 0, "套用過的不算「被略過」")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)
    }

    /// 審查 P3-1：舊版留下的 `expired` 裡有一筆已經進 A 的事件——這一輪一起清掉，之後（A 修剪了）不會再出現在成員記錄上。
    func testResolvedEventsLeftInTheExpiredBucketArePrunedAndNeverResent() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let now = Date()
        let old = StarEvent.general(src: "adj:old-expired", child: kid.id, dCur: 4, dTot: 4, ep: epoch, by: me,
                                    at: now.addingTimeInterval(-95 * 86_400), now: now)
        try outbox.appendPending(old, code: code, epoch: epoch)
        try outbox.commit(ids: [old.id], code: code)
        _ = try outbox.expire(now: now, code: code)          // 舊版（f0ecfb0 之前）會這樣移進 expired
        XCTAssertEqual(outbox.expiredEvents(code: code).map(\.id), [old.id], "前置")

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world, applied: [old.id])
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(outbox.expiredEvents(code: code).isEmpty, "有了結局：expired 裡也清掉")

        // 建立者那邊 A 修剪掉這個 id 之後，成員再跑一輪：它不在 outbox 任何一區，不會被送回記錄上。
        await seedFamilyForMemberRoute(gateway, world: world)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let records = await gateway.memberRecords
        XCTAssertFalse(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.contains { $0.id == old.id },
                       "A 修剪之後也不重送")
    }

    /// 1.17.2 X1（C2）：成員記錄寫入成功的同一輪，記錄上真的有的 outbox 事件記下**第一次**上傳的時間
    /// （寫入成功時伺服器回的 modificationDate）；之後的重寫不蓋掉它。
    func testUploadedOutboxEventsRememberTheirFirstUploadTime() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let first = pendingEvent(child: kid.id, dCur: 1, dTot: 1)
        try outbox.appendPending(first, code: code, epoch: epoch)
        try outbox.commit(ids: [first.id], code: code)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let savedRaw = await gateway.memberRecords[memberName]
        let saved = try XCTUnwrap(savedRaw)
        XCTAssertTrue(StarEvent.decodeList(saved.starEventsJSON).events.contains { $0.id == first.id }, "前置：送上記錄")
        let firstUpload = try XCTUnwrap(saved.modificationDate)
        // outbox 檔是 ISO8601（整秒），所以比到秒。
        let firstUpAt = try XCTUnwrap(outbox.allEvents(code: code).first { $0.event.id == first.id }?.upAt)
        XCTAssertEqual(firstUpAt.timeIntervalSince(firstUpload), 0, accuracy: 1,
                       "C2：upAt＝寫入成功時伺服器回的修改時間")

        // 再加一筆、再寫一次：第一筆的 upAt 不被蓋掉，第二筆記下這一次的時間。
        let second = pendingEvent(child: kid.id, dCur: 2, dTot: 2)
        try outbox.appendPending(second, code: code, epoch: epoch)
        try outbox.commit(ids: [second.id], code: code)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let resavedRaw = await gateway.memberRecords[memberName]
        let resaved = try XCTUnwrap(resavedRaw)
        let byId = Dictionary(uniqueKeysWithValues: outbox.allEvents(code: code).map { ($0.event.id, $0.upAt) })
        XCTAssertEqual(byId[first.id] ?? nil, firstUpAt, "C2：第一次上傳的時間不被重寫蓋掉")
        let secondUpAt = try XCTUnwrap(byId[second.id] ?? nil)
        XCTAssertEqual(secondUpAt.timeIntervalSince(try XCTUnwrap(resaved.modificationDate)), 0, accuracy: 1,
                       "C2：第二筆記這一次的時間")
    }

    /// 1.17.2 X1（C2）：上傳超過 90 天、記錄上已經沒有、A／已決定也沒有的自己事件（同一個 Apple ID 的另一台
    /// 看過它的結局、A 又修剪了）——從 outbox 移除、不再送回記錄、不算進顯示值。上傳才 89 天的照常送。
    func testOutboxEventUploadedLongAgoAndGoneFromTheRecordIsNotResent() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 10
        kid.totalStarsEarned = 10
        try world.context.save()
        let now = Date()
        let handled = pendingEvent(child: kid.id, dCur: 3, dTot: 3)
        let recent = pendingEvent(child: kid.id, dCur: 1, dTot: 1)
        try outbox.appendPending(handled, code: code, epoch: epoch)
        try outbox.appendPending(recent, code: code, epoch: epoch)
        try outbox.commit(ids: [handled.id, recent.id], code: code)
        try outbox.markUploaded(ids: [handled.id], at: now.addingTimeInterval(-91 * 86_400), code: code)
        try outbox.markUploaded(ids: [recent.id], at: now.addingTimeInterval(-89 * 86_400), code: code)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(outbox.allEvents(code: code).contains { $0.event.id == handled.id },
                       "C2：兄弟裝置處理過的從 outbox 移除")
        XCTAssertTrue(outbox.allEvents(code: code).contains { $0.event.id == recent.id }, "C2：89 天的留著")
        let records = await gateway.memberRecords
        let onRecord = Set(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.map(\.id))
        XCTAssertFalse(onRecord.contains(handled.id), "C2：不送回記錄")
        XCTAssertTrue(onRecord.contains(recent.id), "C2：89 天的照常送")
    }

    /// 1.17.2 審查 P1-1：同一個 Apple ID 的另一台「離開／只清除這台」只寫了告別（state＝left、事件清掉、activation 還在）、
    /// 刪除失敗留在伺服器上。這台下一輪 §6 閘門照樣過，但記錄上沒有事件**不代表有結局**：上傳超過 90 天、還沒套用的
    /// 事件要留在 outbox，照常重新送上記錄。修正前 upAt 規則把它們全部丟掉（建立者久未開時＝星星遺失）。
    func testSiblingRuleIsNotAppliedToALeftRecord() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let pending = pendingEvent(child: kid.id, dCur: 3, dTot: 3)
        try outbox.appendPending(pending, code: code, epoch: epoch)
        try outbox.commit(ids: [pending.id], code: code)
        try outbox.markUploaded(ids: [pending.id], at: Date().addingTimeInterval(-120 * 86_400), code: code)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        guard var record = await gateway.memberRecords[memberName] else { return XCTFail("前置") }
        record.state = MemberRecordState.left        // 兄弟裝置的告別寫入：事件清掉、activation 還在
        record.starEventsJSON = nil
        await gateway.setMemberRecord(record)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(outbox.allEvents(code: code).contains { $0.event.id == pending.id },
                      "P1-1：記錄是 left 時不套 upAt 規則，還沒有結局的事件留在 outbox")
        let records = await gateway.memberRecords
        XCTAssertTrue(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.contains { $0.id == pending.id },
                      "P1-1：照常重新送上記錄")
    }

    /// 1.17.2 審查 P3-5：被上傳視窗延後、沒送上記錄的事件**不可以**記到 upAt（upAt 是「90 天後可以丟」的開關）。
    /// outbox 塞超過一窗的事件：寫入之後只有記錄上的那幾筆有 upAt，延後的那些都是 nil。
    func testEventsHeldBackByTheUploadWindowGetNoUploadTime() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let now = Date()
        let count = 2_600
        var file = StarEventOutboxFile(code: code, epoch: epoch)
        file.events = (0..<count).map { index in
            let at = now.addingTimeInterval(-Double(count - index) * 60)
            return StoredStarEvent(event: StarEvent.general(src: StarEventSource.adjustment(), child: kid.id,
                                                            dCur: 1, dTot: 1, ep: epoch, by: me, at: at, now: now),
                                   st: .committed)
        }
        try FileManager.default.createDirectory(at: outbox.directory, withIntermediateDirectories: true)
        try StarEventOutbox.writeAtomicallyWithFsync(try StarEventOutbox.encoder.encode(file),
                                                     to: outbox.fileURL(code: code))

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let records = await gateway.memberRecords
        let onRecord = Set(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.map(\.id))
        XCTAssertFalse(onRecord.isEmpty, "前置：送出了第一窗")
        XCTAssertLessThan(onRecord.count, count, "前置：一窗送不完，有事件被延後")
        let stored = outbox.allEvents(code: code)
        XCTAssertEqual(stored.count, count, "前置：outbox 一筆都沒少")
        for item in stored {
            if onRecord.contains(item.event.id) {
                XCTAssertNotNil(item.upAt, "記錄上的事件記下第一次上傳時間")
            } else {
                XCTAssertNil(item.upAt, "P3-5：被視窗延後、沒送上記錄的事件不可以有 upAt")
            }
        }
    }

    /// 1.17.3（審查 P3-6）接線：outbox 超過一窗，第一輪寫了一窗、之後視窗滿而 noChange。每一輪的上傳狀態都要講出
    /// 「還有 N 筆在排隊」（N＝outbox 裡不在記錄上的筆數），不可以是「已是最新」。修正前 noChange 那一輪是 `.upToDate`。
    /// 1.17.3（H4-4 3b）改：視窗滿之後新事件還有一份保留預算，每一輪再多送最多 32 KB、直到整筆 900 KB 才 noChange——
    /// 以前第二輪就 noChange。outbox 改成 5,000 筆（超過整筆預算）、一輪一輪跑到 noChange 為止（有上限），每一輪都斷言
    /// 排隊筆數；noChange 那一輪仍是排隊中（P3-6 原本要釘的）。
    func testUploadStateKeepsCountingEventsHeldBackByAFullWindow() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let now = Date()
        let count = 5_000
        var file = StarEventOutboxFile(code: code, epoch: epoch)
        file.events = (0..<count).map { index in
            let at = now.addingTimeInterval(-Double(count - index) * 60)
            return StoredStarEvent(event: StarEvent.general(src: StarEventSource.adjustment(), child: kid.id,
                                                            dCur: 1, dTot: 1, ep: epoch, by: me, at: at, now: now),
                                   st: .committed)
        }
        try FileManager.default.createDirectory(at: outbox.directory, withIntermediateDirectories: true)
        try StarEventOutbox.writeAtomicallyWithFsync(try StarEventOutbox.encoder.encode(file),
                                                     to: outbox.fileURL(code: code))

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let firstRaw = await gateway.memberRecords[memberName]
        let onRecord = Set(StarEvent.decodeList(firstRaw?.starEventsJSON).events.map(\.id))
        XCTAssertFalse(onRecord.isEmpty, "前置：送出了第一窗")
        XCTAssertLessThan(onRecord.count, count, "前置：一窗送不完")
        let waiting = count - onRecord.count
        guard case .submittedWithBacklog(_, let firstWaiting) = service.memberUploadState else {
            return XCTFail("第一輪：寫了一窗、還有剩（實際：\(service.memberUploadState)）")
        }
        XCTAssertEqual(firstWaiting, waiting)

        var writes = await gateway.callCount("saveMemberRecord")
        var reachedNoChange = false
        for _ in 0..<20 {
            _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
            let after = await gateway.callCount("saveMemberRecord")
            let raw = await gateway.memberRecords[memberName]
            let onRecordNow = Set(StarEvent.decodeList(raw?.starEventsJSON).events.map(\.id))
            guard case .submittedWithBacklog(_, let roundWaiting) = service.memberUploadState else {
                return XCTFail("P3-6：視窗延後的還在排隊，不可以說「已是最新」（實際：\(service.memberUploadState)）")
            }
            XCTAssertEqual(roundWaiting, count - onRecordNow.count, "P3-6：講出還在這台排隊的筆數")
            if after == writes {
                reachedNoChange = true
                break
            }
            writes = after
        }
        XCTAssertTrue(reachedNoChange, "前置：整筆到 900 KB 之後 noChange（3b 的成長有上限）")
    }

    /// 1.17.3（審查 P3-9）接線：1.17.1 第一輪留下的 outbox 檔（單檔、`expired` 沒有 upAt）。升級後第一輪：目前世代的
    /// `expired` 搬回 committed；記錄上那一版已經有的，upAt＝那一版的伺服器時間（不是這一輪寫入的時間）；不在記錄上的
    /// 照常送上去、由寫入那一輪補記；其他世代的留在 `expired`、不送。修正前它們一直留在 `expired`、永遠沒有 upAt。
    func testLegacyExpiredEventsOfTheCurrentEpochMoveBackWithTheRecordsUploadTime() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let old = Date().addingTimeInterval(-150 * 86_400)
        let onRecord = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 2, dTot: 2,
                                         ep: epoch, by: me, at: old, now: Date())
        let notOnRecord = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 3, dTot: 3,
                                            ep: epoch, by: me, at: old, now: Date())
        let otherEpoch = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 4, dTot: 4,
                                           ep: "epoch-0", by: me, at: old, now: Date())
        var legacy = StarEventOutboxFile(code: code, epoch: epoch)
        legacy.expired = [onRecord, notOnRecord, otherEpoch]
        try FileManager.default.createDirectory(at: outbox.directory, withIntermediateDirectories: true)
        try StarEventOutbox.writeAtomicallyWithFsync(try StarEventOutbox.encoder.encode(legacy),
                                                     to: outbox.fileURL(code: code))

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service), events: [onRecord])
        let recordedAt = Date().addingTimeInterval(-10 * 86_400)
        guard var record = await gateway.memberRecords[memberName] else { return XCTFail("前置") }
        record.modificationDate = recordedAt
        await gateway.setMemberRecord(record)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let byId = Dictionary(uniqueKeysWithValues: outbox.allEvents(code: code).map { ($0.event.id, $0) })
        XCTAssertEqual(byId[onRecord.id]?.st, .committed, "P3-9：目前世代的搬回 committed")
        let stamped = try XCTUnwrap(byId[onRecord.id]?.upAt, "P3-9：記錄上已經有的補記 upAt")
        XCTAssertEqual(stamped.timeIntervalSince(recordedAt), 0, accuracy: 1, "upAt＝記錄上那一版的伺服器時間")
        let savedRaw = await gateway.memberRecords[memberName]
        let saved = try XCTUnwrap(savedRaw)
        let sent = Set(StarEvent.decodeList(saved.starEventsJSON).events.map(\.id))
        XCTAssertTrue(sent.isSuperset(of: [onRecord.id, notOnRecord.id]), "目前世代的照常送")
        XCTAssertFalse(sent.contains(otherEpoch.id), "其他世代的不送")
        let sentAt = try XCTUnwrap(byId[notOnRecord.id]?.upAt, "不在記錄上的：寫上去的那一輪補記")
        XCTAssertEqual(sentAt.timeIntervalSince(try XCTUnwrap(saved.modificationDate)), 0, accuracy: 1)
        XCTAssertEqual(outbox.expiredEvents(code: code).map(\.id), [otherEpoch.id], "其他世代的留在 expired")
    }

    /// 1.17.3（審查 P3-9）：X1-b 對舊版 `expired` 事件也成立了。舊版留下的 e 搬回時以記錄那一版（100 天前）的時間補記 upAt；
    /// 之後同一個 Apple ID 的另一台看到 e 有了結局、把它從記錄上拿掉（A 又修剪了）→ 這台下一輪判定為兄弟裝置處理過，
    /// 不再送回記錄。修正前 e 留在 `expired`、沒有 upAt，每一輪都從 `expired` 送回記錄，建立者再套用一次。
    func testLegacyExpiredEventHandledBySiblingIsNotResentAfterRevival() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let old = Date().addingTimeInterval(-200 * 86_400)
        let handled = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 3, dTot: 3,
                                        ep: epoch, by: me, at: old, now: Date())
        var legacy = StarEventOutboxFile(code: code, epoch: epoch)
        legacy.expired = [handled]
        try FileManager.default.createDirectory(at: outbox.directory, withIntermediateDirectories: true)
        try StarEventOutbox.writeAtomicallyWithFsync(try StarEventOutbox.encoder.encode(legacy),
                                                     to: outbox.fileURL(code: code))

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service), events: [handled])
        guard var record = await gateway.memberRecords[memberName] else { return XCTFail("前置") }
        record.modificationDate = Date().addingTimeInterval(-100 * 86_400)
        await gateway.setMemberRecord(record)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let upAt = try XCTUnwrap(outbox.allEvents(code: code).first { $0.event.id == handled.id }?.upAt,
                                 "前置：搬回時補記 upAt（記錄那一版的時間）")
        XCTAssertGreaterThan(Date().timeIntervalSince(upAt), 90 * 86_400, "前置：upAt 超過 90 天")

        // 同一個 Apple ID 的另一台看到 e 在 A，把它從記錄上拿掉；之後 A 修剪掉 e（這裡的 family 記錄本來就沒有 e）。
        guard var afterSibling = await gateway.memberRecords[memberName] else { return XCTFail("前置") }
        XCTAssertTrue(StarEvent.decodeList(afterSibling.starEventsJSON).events.contains { $0.id == handled.id },
                      "前置：第一輪 e 還在記錄上")
        afterSibling.starEventsJSON = nil
        afterSibling.recordChangeTag = nil
        await gateway.setMemberRecord(afterSibling)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(outbox.allEvents(code: code).contains { $0.event.id == handled.id },
                       "P3-9：搬回的事件受 upAt 規則保護，判定為兄弟裝置處理過")
        XCTAssertFalse(outbox.expiredEvents(code: code).contains { $0.id == handled.id })
        let records = await gateway.memberRecords
        XCTAssertFalse(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.contains { $0.id == handled.id },
                       "P3-9：不再送回記錄")
    }

    /// 記錄上的事件解不開時，不知道「記錄上已經沒有」是不是真的——這一輪不套 C2 規則（寧可多送）。
    func testSiblingRuleSkipsTheRoundWhenTheRecordedEventsCannotBeDecoded() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let handled = pendingEvent(child: kid.id, dCur: 3, dTot: 3)
        try outbox.appendPending(handled, code: code, epoch: epoch)
        try outbox.commit(ids: [handled.id], code: code)
        try outbox.markUploaded(ids: [handled.id], at: Date().addingTimeInterval(-120 * 86_400), code: code)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        guard var record = await gateway.memberRecords[memberName] else { return XCTFail("前置") }
        record.starEventsJSON = Data(#"[{"id":"not-a-uuid"}]"#.utf8)
        await gateway.setMemberRecord(record)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(outbox.allEvents(code: code).contains { $0.event.id == handled.id },
                      "記錄上有解不開的事件：這一輪不移除")
    }

    /// §4.4 I3／I5：已經套用過的事件放到 90 天，照樣從 outbox 移除。1.17.1 第二輪（D）：沒有結局的那一筆**不再**變成
    /// 「沒能傳回」——它留在 outbox、照樣送出（建立者照伺服器時間計齡）；修正前這一支釘的是「移進 expired、提示一次」。
    /// 提示改成「建立家庭的裝置已超過 N 天沒同步」（`memberCreatorQuiet`）。
    func testStaleOwnEventsAreNotReportedAsLost() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let now = Date()
        let staleApplied = StarEvent.general(src: "adj:stale-applied", child: kid.id, dCur: 4, dTot: 4, ep: epoch, by: me,
                                             at: now.addingTimeInterval(-91 * 86_400), now: now)
        let staleLost = StarEvent.general(src: "adj:stale-lost", child: kid.id, dCur: 6, dTot: 6, ep: epoch, by: me,
                                          at: now.addingTimeInterval(-95 * 86_400), now: now)
        for event in [staleApplied, staleLost] { try outbox.appendPending(event, code: code, epoch: epoch) }
        try outbox.commit(ids: [staleApplied.id, staleLost.id], code: code)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world, applied: [staleApplied.id])
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(outbox.allEvents(code: code).map(\.event.id), [staleLost.id], "套用過的那一筆移除，沒結局的留著")
        XCTAssertTrue(outbox.expiredEvents(code: code).isEmpty, "不移進 expired")
        XCTAssertEqual(service.memberExpiredStarEvents, 0, "不出「沒能傳回」")
        let records = await gateway.memberRecords
        XCTAssertTrue(StarEvent.decodeList(records[memberName]?.starEventsJSON).events.contains { $0.id == staleLost.id },
                      "照樣送去成員記錄")
        XCTAssertEqual(kid.currentStars, 6, "照樣算進顯示值（canonical 0 ＋ 6）")
    }

    /// PR7 驗收必修 5 的安全閘：開關關閉（回到 1.16 路線）時，只屬於雙向路線的畫面狀態一起收掉——
    /// 否則 ParentTabView 會拿上一輪殘留的 `memberNeedsActivationReview` 在關閉之後自動跳出 §6 檢視，
    /// 讓家長在開關關閉時「開始雙向同步」（寫成員記錄）。
    ///
    /// 負向對照（驗收時手動跑）：拿掉 `noteTwoWaySyncRoute` 裡 `.legacy` 那一支的
    /// `clearTwoWayRouteStatus()` → 這一支必翻紅。
    func testSwitchOffClearsEveryTwoWayScreenState() async throws {
        let world = try makeWorld()
        let canonicalFields = try snapshotFields(of: world)
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: nil)            // 還沒做 §6 檢視
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(service.memberNeedsActivationReview, "前置：開關開著時需要檢視")
        XCTAssertEqual(service.twoWaySyncRoute, .member)
        XCTAssertEqual(service.memberRosterStatus, MemberRosterStatus.active)

        await seedCreatorRound(gateway, canonical: canonicalFields, applied: [], syncOn: false)
        await gateway.rejectWrites(with: .permissionFailure)          // 成員照 1.16 寫不進 family-<code>
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertNil(service.twoWaySyncRoute)
        XCTAssertFalse(service.memberNeedsActivationReview, "關閉之後沒有任何入口能開始雙向同步")
        XCTAssertNil(service.memberRosterStatus)
        XCTAssertEqual(service.memberUploadState, .idle)
        XCTAssertFalse(service.memberWaitingForCreatorUpgrade)
        XCTAssertFalse(service.memberRemovedFromFamily)
        XCTAssertNil(service.memberPausedStarEvents, "從沒啟用過（沒有 MemberSyncState）：不是 S12 的暫停")
        XCTAssertEqual(SettingsView.parentSectionFooter(twoWaySyncActive: service.twoWaySyncRoute != nil),
                       String(localized: "將「家庭代碼」傳給另一位家長，對方在 App 中輸入代碼即可加入。建立家庭的裝置所做的變更會自動同步給其他家長；用代碼加入的家長所做的修改，目前只保存在自己的裝置。"),
                       "關閉時 footer 回到 1.16 的原句")
    }

    /// §7.3 S12「有 N 筆星星變動暫停傳回」只算**還沒有結局**的：關閉前最後一輪建立者已經套用的那一筆
    /// （在 A）不是「暫停傳回」。outbox 本身照樣一筆都不刪（關閉時不動任何東西）。
    ///
    /// 負向對照（驗收時手動跑）：把 S12 的筆數改回 `starOutbox.committedEvents(code:).count` → 這一支必翻紅。
    func testSwitchOffPausedCountOnlyCountsEventsWithoutAnOutcome() async throws {
        let outbox = try makeTemporaryOutbox()
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 5
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try world.context.save()
        let canonicalFields = try snapshotFields(of: world)

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let appliedId = try ownStarChange(kid, dCur: 2, dTot: 2, world: world)
        let pendingId = try ownStarChange(kid, dCur: 3, dTot: 3, world: world)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        // 建立者套用了第一筆（進 A）之後，Austin 關掉開關。
        await seedCreatorRound(gateway, canonical: canonicalFields, applied: [appliedId], syncOn: false)
        await gateway.rejectWrites(with: .permissionFailure)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(service.memberPausedStarEvents, 1, "只有還沒套用的那一筆算「暫停傳回」")
        XCTAssertEqual(Set(outbox.committedEvents(code: code).map(\.id)), [appliedId, pendingId],
                       "關閉時 outbox 一筆都不刪（§7.3）")
    }

    /// 被移出之後不會再走到 ⑤，§6 檢視旗標要一起收掉——否則家長按了［保留離線副本］回到家長分頁，
    /// ParentTabView 會用殘留的旗標自動跳出檢視畫面。
    func testRemovalClearsTheActivationReviewFlag() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: nil)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(service.memberNeedsActivationReview, "前置")

        await seedFamilyForMemberRoute(gateway, world: world, rosterStatus: MemberRosterStatus.removed)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(service.memberRemovedFromFamily)
        XCTAssertFalse(service.memberNeedsActivationReview)
    }

    /// §3.1：成員記錄寫入錯誤只記診斷代號（不改 1.16 的 syncError），設定頁把 too-large／quota
    /// 翻成家長看得懂的兩句；其他代號（離線、忙碌、權限）下一輪會自己重試或改用查詢找回，不打擾家長。
    func testMemberRecordWriteErrorsBecomeTheSection31Notices() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        await gateway.setErrorAlways("saveMemberRecord", FamilyCloudError(code: .limitExceeded, message: "too large"))

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(service.memberRecordDiagnostic, MemberRecordProblem.tooLargeCode)
        XCTAssertEqual(MemberRecordProblem.message(for: service.memberRecordDiagnostic),
                       String(localized: "資料太大，無法傳回。這台的修改仍保留在這台裝置。"))
        XCTAssertNil(service.syncError, "1.16 的紅字不動")
        XCTAssertTrue(TwoWaySyncNoticesView.hasAny(service))

        await gateway.setErrorAlways("saveMemberRecord", FamilyCloudError(code: .quotaExceeded, message: "quota"))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(MemberRecordProblem.message(for: service.memberRecordDiagnostic),
                       String(localized: "雲端暫時無法接收，已保留在這台，之後會再試。"))

        for quiet in ["offline", "busy", "permission", "no-index", "error-7"] {
            XCTAssertNil(MemberRecordProblem.message(for: quiet), quiet)
        }
        XCTAssertNil(MemberRecordProblem.message(for: nil))
    }

    /// 必修 3（§2.4）：暱稱改了 → 下一輪成員同步只為了它也重寫一次記錄（planner 有比 label）；
    /// 清空 → 伺服器上的舊暱稱真的清掉，之後不會每一輪都重寫。沒取過就是 nil——
    /// 不自動帶入裝置名稱或 Apple ID 名稱。
    func testNicknameChangesAreWrittenAndClearedOnTheMemberRecord() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        await seedFamilyForMemberRoute(gateway, world: world)
        await seedMyMemberRecord(gateway, activation: reviewedActivation(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let first = await gateway.memberRecords[memberName]
        XCTAssertNil(first?.label, "沒取暱稱就是 nil")
        let baseline = await gateway.callCount("saveMemberRecord")
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let idleRound = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(idleRound, baseline, "前置：什麼都沒變的一輪不寫")

        MemberRecordLabel.set("  媽媽的 iPhone  ", code: code)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let named = await gateway.memberRecords[memberName]
        XCTAssertEqual(named?.label, "媽媽的 iPhone", "修剪空白後寫上去")
        let afterName = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(afterName, idleRound + 1, "只為了暱稱也要重寫一次")

        MemberRecordLabel.set(nil, code: code)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let cleared = await gateway.memberRecords[memberName]
        XCTAssertNil(cleared?.label, "清空的暱稱在伺服器上也清掉")
        let afterClear = await gateway.callCount("saveMemberRecord")
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let settled = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(settled, afterClear, "清空之後不會每一輪都重寫（nil ＝ nil）")
    }

    /// 暱稱的長度上限（進公開庫、顯示在核准卡上）與修剪規則。
    func testNicknameIsTrimmedAndCapped() {
        MemberRecordLabel.set(String(repeating: "長", count: 60), code: code)
        XCTAssertEqual(MemberRecordLabel.stored(code: code)?.count, MemberRecordLabel.maxLength)
        MemberRecordLabel.set("   ", code: code)
        XCTAssertNil(MemberRecordLabel.stored(code: code), "空白＝清掉")
    }

    // MARK: - 5g. 實測前必修 F：家庭被刪之後，成員記錄一定清得掉（§3.6、F14）

    /// **重現 F 的那一條路**：冷啟動先查到家庭已被建立者刪除 → 存下「已被刪除」頁 → 之後每一輪同步都被
    /// `FamilySyncGate` 擋在門外。清理以前只在 `performSync` 閘門之後，這條路永遠走不到——這台的成員記錄
    /// （可能帶著 200–300 KB 明文家庭資料）就一直留在公開庫。
    ///
    /// 修好之後：判定「已刪除」的那一刻（`remoteDeletionCheck`）就開始清，不必等同步；「已被刪除」頁照舊存下、
    /// 照舊擋同步（頁面的既有行為一格都不變）。
    ///
    /// 負向對照（驗收時手動跑）：拿掉 `remoteDeletionCheck` 裡的 `startMemberRecordCleanupAfterFamilyDeletion` →
    /// 這一支必翻紅（記錄留著）。
    func testMemberRecordIsCleanedUpEvenWhenTheDeletedPageBlocksEverySync() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        try await seedFamilyDeletedByTheCreator(gateway, service: service)

        // 冷啟動（KidHabitTrackerApp）：先查刪除 → handleRemoteDeletion 存下「已被刪除」頁、不同步。
        let check = await service.remoteDeletionCheck(code: code)
        XCTAssertEqual(check.status, .deletedByCreator)
        XCTAssertEqual(RemoteDeletionReaction.decide(status: check.status,
                                                     currentUserIsPinnedCreator: check.currentUserIsPinnedCreator),
                       .showDeletedPage, "頁面的既有行為：顯示「已被刪除」頁")
        guard case .show(let source) = FamilyDeletedPageUpdate.after(check) else {
            return XCTFail("應該存下「已被刪除」頁")
        }
        XCTAssertEqual(source, .creator)
        FamilyDeletedNotice(code: code, source: source).save()

        // 之後的每一輪同步（回前景、手動）都被頁面擋掉。
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertFalse(uploaded)
        XCTAssertTrue(FamilyDeletedNotice.isBlocking(code: code), "頁面照舊擋著")

        try await waitUntilMemberRecordIsGone(gateway)
        let records = await gateway.memberRecords
        XCTAssertNil(records[memberName], "F14：家庭被刪之後，這台自己的成員記錄一定要清掉")
        let deleted = await gateway.deletedNames
        XCTAssertEqual(deleted, [memberName], "只刪自己的那一筆")
        XCTAssertTrue(PendingMemberRecordCleanup.entries().isEmpty, "刪成功就不留在重試佇列")
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 0, "不碰 family-<code>（不讓家庭復活）")
        XCTAssertTrue(FamilyDeletedNotice.isBlocking(code: code), "清理不拿掉頁面、不清本機（WP1）")
        XCTAssertFalse(world.family.isDeleted)
    }

    /// 回前景那一條（`checkForRemoteDeletion`）也一樣：頁面已經在了，每次查到「已刪除」就再試一次清理。
    /// 第一次刪不掉（離線）時內容先清空（F14）、名字進重試佇列；下一次回前景補刪、佇列清掉。
    func testDeletionCheckRetriesTheCleanupWhileThePageIsUp() async throws {
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        try await seedFamilyDeletedByTheCreator(gateway, service: service)
        FamilyDeletedNotice(code: code, source: .creator).save()
        await gateway.setErrorOnce("deleteRecord", FamilyCloudError(code: .networkUnavailable, message: "offline"))

        _ = await service.remoteDeletionCheck(code: code)
        for _ in 0 ..< 200 {
            if await gateway.callCount("deleteRecord") > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(20))
        var records = await gateway.memberRecords
        let left = try XCTUnwrap(records[memberName], "前置：這一次刪不掉")
        XCTAssertEqual(left.state, MemberRecordState.left, "刪不掉也先把內容清空（F14）")
        XCTAssertNil(left.dataJSON)
        XCTAssertEqual(PendingMemberRecordCleanup.entries().map(\.recordName), [memberName], "名字進重試佇列")

        _ = await service.remoteDeletionCheck(code: code)
        try await waitUntilMemberRecordIsGone(gateway)
        records = await gateway.memberRecords
        XCTAssertNil(records[memberName], "下一次查到已刪除就補上")
        XCTAssertTrue(PendingMemberRecordCleanup.entries().isEmpty)
    }

    /// 回前景那一輪由同步閘門先查到「已刪除」（頁面還沒存）：`syncAndWait` 回來的時候記錄已經清掉——
    /// 同步那一條等清理做完才回 false（1.17 第 5 個 PR 的語意），不會回來了還在清。
    func testSyncThatDiscoversTheDeletionWaitsForTheCleanup() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        try await seedFamilyDeletedByTheCreator(gateway, service: service)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        let records = await gateway.memberRecords
        XCTAssertNil(records[memberName], "syncAndWait 回來時已經清掉")
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 0, "已刪除的家庭不上傳（不讓它復活）")
    }

    /// 開關從沒開過的家庭（沒有 `MemberSyncState`）：刪除檢查和 1.16 逐字相同，一個網路呼叫都不多打。
    func testDeletionCheckOnANeverOpenedFamilyMakesNoExtraCalls() async throws {
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        try await seedFamilyDeletedByTheCreator(gateway, service: service, memberState: false)

        let check = await service.remoteDeletionCheck(code: code)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(check.status, .deletedByCreator)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "currentUserRecordName"],
                       "標記、資料記錄、這台的帳號——和 1.16 相同")
        let records = await gateway.memberRecords
        XCTAssertNotNil(records[memberName], "不是 1.17 成員：不碰任何成員記錄")
    }

    /// 刪除檢查的結果沒有被清理改變（「已被刪除」頁的既有行為）：家庭還在時什麼都不清。
    func testDeletionCheckDoesNothingWhenTheFamilyIsStillThere() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway)
        try await seedFamilyDeletedByTheCreator(gateway, service: service)
        await seedFamilyForMemberRoute(gateway, world: world)   // 資料記錄還在 → 刪除進行中，忽略

        let check = await service.remoteDeletionCheck(code: code)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(check.status, .creatorDeletionPending)
        let records = await gateway.memberRecords
        XCTAssertNotNil(records[memberName])
        let deleted = await gateway.deletedNames
        XCTAssertTrue(deleted.isEmpty)
    }

    // MARK: - 6. 結構保證（原始碼比對）

    /// 擋得住「以後有人在成員分支裡加一條 happy path 回 true」或「順手寫一次 family-<code>」。
    func testMemberSyncBodyCanNeverWriteTheFamilyRecordOrReturnTrue() throws {
        let body = try section(from: "private func performMemberSync(",
                               in: source("KidHabitTracker/Services/CloudKitSyncService.swift"))
        XCTAssertFalse(body.contains("saveFamilyRecord"), "F12：成員路線不碰 family-<code>")
        XCTAssertFalse(body.contains("saveOverwritingFamilyRecord"))
        XCTAssertFalse(body.contains("return true"), "F12：每一條出口都是 false")
        XCTAssertTrue(body.contains("strippingTravelShare()"),
                      "成員寫入路徑上一定要剝掉旅行四欄（SnapshotSchema.swift:331）")
        XCTAssertTrue(body.contains("mayStillMerge"), "F15：await 回來之後要再確認一次")
    }

    /// 開關關閉時連身分都不問：`noteFamilySyncGate` 必須是同步函式，
    /// `currentUserRecordName` 只在 `effectiveOn` 為真的那一支裡出現。
    func testIdentityIsOnlyAskedWhenTheSwitchIsOn() throws {
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        let gate = try section(from: "private func noteFamilySyncGate(", in: sync)
        XCTAssertFalse(gate.contains("await"), "開關關閉的那條路徑上一個 await 都不能多（F15）")
        XCTAssertFalse(gate.contains("currentUserRecordName"))
        let resolve = try section(from: "private func resolveMemberRoute(", in: sync)
        XCTAssertTrue(resolve.contains("currentUserRecordName"))
        XCTAssertTrue(try section(from: "private func performSync(", in: sync)
            .contains("if gate.effectiveOn {"), "只有開關開才解析身分")
    }

    // MARK: - 測試世界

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

    private func snapshotFields(of world: World) throws -> [String: FamilyFieldValue] {
        let snapshot = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        return [
            "familyCode": .string(code),
            "dataJSON": .data(try JSONEncoder.snapshotEncoder.encode(snapshot)),
            "updatedAt": .date(Date(timeIntervalSince1970: 1_700_000_000)),
            "deviceName": .string("_seeded_device")
        ]
    }

    /// 成員路線的完整前提：開關開（extSyncState.on）、有 extEpoch、名單上有自己、
    /// 記錄的建立者是別人（釘住的建立者也是別人）。
    private func seedFamilyForMemberRoute(_ gateway: FakeFamilyCloudGateway,
                                          world: World,
                                          rosterStatus: String = MemberRosterStatus.active,
                                          generation: Int64 = 1,
                                          memberRecordName: String? = nil,
                                          decided: [UUID] = [],
                                          applied: [UUID] = []) async {
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: generation, decidedAt: Date())
        extras.epoch = epoch
        if !applied.isEmpty {
            // 建立者已經套用（進了 A）的事件。
            let today = ExtDay.day(for: Date())
            extras.applied = AppliedStarEventSet(entries: Dictionary(uniqueKeysWithValues: applied.map { ($0, today) }))
        }
        if !decided.isEmpty {
            // 建立者判成「略過」的事件（§4.6）：canonical 的星星不會因為它而變動。
            let day = ExtDay.day(for: Date())
            extras.decided = DecidedStarEventSet(entries: Dictionary(
                uniqueKeysWithValues: decided.map {
                    ($0, DecidedStarEventSet.Entry(decision: .skipped, day: day))
                }
            ))
        }
        extras.roster = FamilyRosterPayload(members: [
            FamilyRosterPayload.Member(memberId: me, recordName: memberRecordName ?? memberName,
                                       status: rosterStatus, firstSeenAt: Date())
        ])
        var fields = (try? snapshotFields(of: world)) ?? [:]
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: creator)
    }

    /// 伺服器上那一筆 AppConfig（建立者、最後修改者都是寫死的擁有者）。
    private func trustedConfigDTO(on: Bool, generation: Int64, minBuild: Int64) -> AppConfigDTO {
        AppConfigDTO(memberSyncEnabled: on, generation: generation, minBuild: minBuild,
                     heldChildDeletionHours: 24, note: nil, updatedAt: Date(),
                     creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                     lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName)
    }

    /// 本機快取一份新鮮、驗證通過的 AppConfig（同步路徑只讀這份快取，§7.3）。
    private func saveTrustedConfig(on: Bool, generation: Int64, minBuild: Int64 = 0) {
        AppConfigCache(
            config: AppConfigDTO(memberSyncEnabled: on, generation: generation, minBuild: minBuild,
                                 heldChildDeletionHours: 24, note: nil, updatedAt: Date(),
                                 creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                                 lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName),
            verdict: AppConfigSwitch.Verdict.trusted.storageValue, fetchedAt: Date(),
            lastKnownMinBuild: minBuild, lastKnownGeneration: generation
        ).save(to: .standard)
    }

    /// 伺服器上已經有的「自己的那一筆」。`activation` 傳 nil＝記錄上還沒有啟用狀態（§6 沒做完）。
    private func seedMyMemberRecord(_ gateway: FakeFamilyCloudGateway,
                                    name: String? = nil,
                                    activation: MemberActivation?,
                                    events: [StarEvent] = []) async {
        var record = MemberRecordDTO(recordName: name ?? memberName)
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.activation = activation?.encoded()
        record.starEventsJSON = events.isEmpty ? nil : StarEvent.encodeList(events)
        record.modificationDate = Date()
        await gateway.setMemberRecord(record)
    }

    /// 記錄上已經有、但建立者還沒套用的一筆一般事件。
    private func pendingEvent(child: UUID, dCur: Int, dTot: Int) -> StarEvent {
        StarEvent.general(src: StarEventSource.adjustment(), child: child,
                          dCur: dCur, dTot: dTot, ep: epoch, by: me)
    }

    /// 這台已經完成 §6 檢視的 activation。
    private func reviewedActivation(_ service: CloudKitSyncService, generation: Int64 = 1) -> MemberActivation {
        MemberActivation(activatedAt: Date(timeIntervalSince1970: 1),
                         generation: generation,
                         reviewedByDevice: [service.memberDeviceTag])
    }

    /// 實測前必修 F 的世界：建立者寫了刪除標記、資料記錄已經不在（＝ deletedByCreator），這台是啟用過的
    /// 1.17 成員（`memberState: false`＝開關從沒開過的 1.16 行為裝置），公開庫上還有這台自己的成員記錄。
    private func seedFamilyDeletedByTheCreator(_ gateway: FakeFamilyCloudGateway,
                                               service: CloudKitSyncService,
                                               memberState: Bool = true) async throws {
        await gateway.seedFamilyRecord(
            name: tombstoneName,
            fields: ["dataJSON": .data(FamilyDeletionMarker(issuer: .creator, deviceId: "_creator_device").encoded())],
            creator: creator)
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.activation = reviewedActivation(service).encoded()
        // 公開庫上那筆記錄帶著明文家庭資料——F14 要清掉的就是它。
        record.dataJSON = Data(#"{"familyName":"測試家庭"}"#.utf8)
        record.contentHash = "hash-1"
        record.modificationDate = Date()
        await gateway.setMemberRecord(record)
        if memberState {
            MemberSyncState(epoch: epoch, generation: 1, by: me,
                            role: FamilySyncRoute.member.diagnosticName, activated: true).save(code: code)
        }
    }

    /// 清理在背景跑（不擋「已被刪除」頁出現的時機）：等到記錄不見，最多 2 秒。
    private func waitUntilMemberRecordIsGone(_ gateway: FakeFamilyCloudGateway) async throws {
        for _ in 0 ..< 200 {
            if await gateway.memberRecords[memberName] == nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// 記錄器與服務共用的暫存 outbox（正式路徑兩邊都是 `.default()`）。tearDown 會把記錄器
    /// 換回 `.default()`，目錄在測試結束時刪掉。
    private func makeTemporaryOutbox() throws -> StarEventOutbox {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemberRouteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let outbox = StarEventOutbox(directory: directory)
        StarEventRecorder.shared.configure(outbox: outbox)
        return outbox
    }

    /// 這台自己加扣星，和 `PointsService` 同一個順序：記事件（帶小孩，出處寫入點 (d)）→
    /// 改值、時鐘設 now → 存檔 → commit。回傳事件 id。
    @discardableResult
    private func ownStarChange(_ kid: UserProfile, dCur: Int, dTot: Int, world: World) throws -> UUID {
        var eventId: UUID?
        let outcome = StarEventRecorder.shared.record(writing: kid, { session in
            let event = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id,
                                          dCur: dCur, dTot: dTot, ep: session.epoch, by: session.by)
            eventId = event.id
            return event
        })
        XCTAssertEqual(outcome, .recorded, "前置：記錄器在記")
        kid.currentStars += dCur
        kid.totalStarsEarned += dTot
        kid.starsUpdatedAt = Date()
        try world.context.save()
        StarEventRecorder.shared.commit()
        return try XCTUnwrap(eventId)
    }

    /// 同一個 Apple ID 上的 1.16 裝置改的星星，經私有庫鏡射寫進本機 store（不經記錄器、時鐘是那台的）。
    private func mirroredStarChange(_ kid: UserProfile, dCur: Int, dTot: Int, world: World) throws {
        kid.currentStars += dCur
        kid.totalStarsEarned += dTot
        kid.starsUpdatedAt = Date()
        try world.context.save()
    }

    /// 建立者的一輪發布：canonical 的 dataJSON 原樣（`canonical`，例如淨變動 0 的那一輪），
    /// `applied` 進 A；`syncOn` 是 extSyncState.on（false＝Austin 把開關關了）。
    private func seedCreatorRound(_ gateway: FakeFamilyCloudGateway,
                                  canonical: [String: FamilyFieldValue],
                                  applied: [UUID],
                                  syncOn: Bool = true,
                                  generation: Int64 = 1,
                                  epochValue: String? = nil) async {
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: syncOn, generation: generation, decidedAt: Date())
        extras.epoch = epochValue ?? epoch
        extras.roster = FamilyRosterPayload(members: [
            FamilyRosterPayload.Member(memberId: me, recordName: memberName,
                                       status: MemberRosterStatus.active, firstSeenAt: Date())
        ])
        let today = ExtDay.day(for: Date())
        extras.applied = AppliedStarEventSet(entries: Dictionary(uniqueKeysWithValues: applied.map { ($0, today) }))
        var fields = canonical
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: creator)
    }

    // MARK: - 原始碼比對輔助（和 SyncSafetyReviewTests 同一套）

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    private func section(from marker: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: marker), marker)
        let rest = text[start.upperBound...]
        let ends = ["\n    private func ", "\n    static func ", "\n    func ", "\n    private enum ",
                    "\n    private var ", "\n    private struct ", "\n    private static var ",
                    "\n    @MainActor\n", "\n    // MARK: ", "\n    #if DEBUG\n"]
            .compactMap { rest.range(of: $0)?.lowerBound }
        return String(rest[..<(ends.min() ?? rest.endIndex)])
    }
}

/// 1.17.3（審查 P2-A）測試用：數這一輪讀了幾次自己的記錄（`HookedFamilyCloudGateway` 的觀察點在 MainActor 上跑）。
@MainActor
private final class FetchCounter {
    var count = 0
}
