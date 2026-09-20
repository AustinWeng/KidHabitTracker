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
         MemberRecordLabel.key(for: code)]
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
                                          memberRecordName: String? = nil) async {
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: generation, decidedAt: Date())
        extras.epoch = epoch
        extras.roster = FamilyRosterPayload(members: [
            FamilyRosterPayload.Member(memberId: me, recordName: memberRecordName ?? memberName,
                                       status: rosterStatus, firstSeenAt: Date())
        ])
        var fields = (try? snapshotFields(of: world)) ?? [:]
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: creator)
    }

    /// 伺服器上已經有的「自己的那一筆」。`activation` 傳 nil＝記錄上還沒有啟用狀態（§6 沒做完）。
    private func seedMyMemberRecord(_ gateway: FakeFamilyCloudGateway,
                                    name: String? = nil,
                                    activation: MemberActivation?) async {
        var record = MemberRecordDTO(recordName: name ?? memberName)
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.activation = activation?.encoded()
        record.modificationDate = Date()
        await gateway.setMemberRecord(record)
    }

    /// 這台已經完成 §6 檢視的 activation。
    private func reviewedActivation(_ service: CloudKitSyncService, generation: Int64 = 1) -> MemberActivation {
        MemberActivation(activatedAt: Date(timeIntervalSince1970: 1),
                         generation: generation,
                         reviewedByDevice: [service.memberDeviceTag])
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
