import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 6b 個 PR：§5.4 刪小孩的發布延遲 ＋ §5.3 vault，**接成一條線**跑真的建立者路線
/// （規格 §5.3、§5.4、§5.5；SYNC_PR6B_DESIGN.md §5、§6、§9.1）。
///
/// | 鐵則 | 這裡的測試 |
/// |---|---|
/// | 延遲期間的標記**不進 `Family.tombstones`、不進 canonical 的 dataJSON**，只在 `extHeldTombstonesJSON`（防 1.13 硬刪，§5.5）；衝突重試也一樣；第二台建立者裝置讀到也一樣 | `testHeldTombstoneNeverReachesFamilyTombstonesOrCanonical` |
/// | 到期：合成標記（重蓋時間戳）→ park → 卡片；之後［刪除］的決定覆蓋原本那一筆摘要、vault 重寫、暫存留 30 天 | `testExpiredHoldParksTheChildAndConfirmDeleteRewritesTheVault` |
/// | 撤銷：清單移除、updatedAt 晚於標記、decisions；成員再送同一筆（含爬升）不再偵測、不 park | `testRevokeKeepsTheChildAliveAndIgnoresTheMembersTombstoneAfterwards` |
/// | 時數 0 ＝ 立即（6a 行為）；缺欄位 ＝ 24；收到時標記早就超過 24 小時 ＝ 照樣延遲（1.17.1 第二輪 M5：從偵測時間起算） | `testZeroHoursPublishesImmediately`、`testMissingConfigFieldMeansTwentyFourHours`、`testTombstoneOlderThanTheHoldIsStillHeldFromDetection` |
/// | 兩台建立者裝置：A 延遲、B 讀到後撤銷、A 下一輪收斂（小孩活著、A 補進 decided、不 park） | `testRevokeOnOneDeviceBeforeExpiryOnTheOtherEndsWithTheChildAlive` |
/// | vault：偵測那一輪每筆一個檔、摘要帶 vaultRef 指向這台、31 天後修剪 | `testMemberDeletionWritesAVaultFileAndTheLogCarriesItsRef` |
/// | 原始碼比對：剝除在合併之前、合併吃剝過的鏈、回合開頭修剪 vault | `testCreatorSyncBodyKeepsTheHeldDeletionGuarantees` |
@MainActor
final class HeldChildDeletionTests: XCTestCase {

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
    private var deletionStore: CreatorDeletionStore!
    private var vault: DeletionVault!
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
         MemberRecordLabel.key(for: code)]
    }

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = Dictionary(uniqueKeysWithValues: touchedKeys.map { ($0, defaults.object(forKey: $0)) })
        for key in touchedKeys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        _ = FamilyCreatorPin.pinIfAbsent(me, code: code)
        ICloudSignInTestOverride.forced = true
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HeldChildDeletionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: directory)
        store = CreatorSyncStore(directory: directory)
        deletionStore = CreatorDeletionStore(directory: directory)
        vault = DeletionVault.sibling(of: directory)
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

    // MARK: - 1. 延遲期間標記不進 Family.tombstones／canonical（防 1.13 硬刪的關鍵）

    /// 成員刪了小孩（預設 24 小時）；條件寫入衝突 2 次（`build` 跑 3 次）。三次之後：這台的 `Family.tombstones`
    /// 沒有那筆 profile 標記、寫出去的 dataJSON 沒有標記而且還有小孩、只有 `extHeldTombstonesJSON` 有；
    /// 小孩沒被 park、本機照常顯示；摘要一筆（decision nil、vaultRef 指向這台）；vault 有他。
    /// 第二台建立者裝置（同 Apple ID）讀同一筆記錄：本機延遲清單接到他、照樣剝除、`Family.tombstones` 也沒有。
    func testHeldTombstoneNeverReachesFamilyTombstonesOrCanonical() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
        kid.currentStars = 20
        kid.totalStarsEarned = 30
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, label: "媽媽的 iPhone")])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, context2 in
            let clone = try XCTUnwrap((family2.profiles ?? []).first { $0.id == kid.id })
            family2.appendTombstone(id: clone.id, kind: .profile)
            context2.delete(clone)
        }
        let tombstoneAt = try XCTUnwrap(memberSnapshot.tombstones?.first { $0.id == kid.id }?.deletedAt)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        await gateway.setConflicts(2)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let afterSync = Date()

        XCTAssertTrue(uploaded)
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 3, "兩次衝突 ＋ 一次成功：三次 build 都剝過")
        XCTAssertFalse(world.family.tombstones.contains { $0.id == kid.id }, "延遲中的標記不進 Family.tombstones（§5.5）")
        XCTAssertTrue((world.family.profiles ?? []).contains { $0.id == kid.id }, "本機小孩照常在")
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty, "沒有 park、沒有卡片")
        let published = try await serverSnapshot(gateway)
        XCTAssertFalse(published.tombstones?.contains { $0.id == kid.id } ?? false, "canonical 的 dataJSON 沒有標記")
        XCTAssertTrue(published.children.contains { $0.id == kid.id }, "小孩照常匯出")
        let held = try await serverHeld(gateway)
        XCTAssertEqual(held.count, 1)
        XCTAssertEqual(held.first?.childId, kid.id)
        XCTAssertEqual(held.first?.tombstoneAt, DeletionKey.wholeSecond(tombstoneAt))
        // 1.17.1 第二輪（M5）：預設 24 小時，從**建立者偵測到的時間**起算（這裡標記與偵測差不到幾秒，
        // 所以落在「標記＋24h」與「同步結束＋24h」之間）。這一行原本釘的是「從標記時間起算」。
        let heldUntil = try XCTUnwrap(held.first?.heldUntil)
        XCTAssertGreaterThanOrEqual(heldUntil, DeletionKey.wholeSecond(tombstoneAt).addingTimeInterval(24 * 3_600))
        XCTAssertLessThanOrEqual(heldUntil, DeletionKey.wholeSecond(afterSync).addingTimeInterval(24 * 3_600))
        XCTAssertEqual(held.first?.byMemberId, member)
        XCTAssertEqual(held.first?.byLabel, "媽媽的 iPhone")
        XCTAssertEqual(deletionStore.held(code: code), held, "本機副本＝記錄上的")
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1)
        XCTAssertEqual(log.first?.kind, "profile")
        XCTAssertNil(log.first?.decision)
        let ref = try XCTUnwrap(log.first?.vaultRef)
        XCTAssertEqual(DeletionVault.parse(ref: ref)?.device, CloudKitSyncService.localDeviceIdentifier, "vaultRef 指向這台")
        XCTAssertNotNil(vault.load(ref: ref, code: code, device: CloudKitSyncService.localDeviceIdentifier), "vault 檔真的在")
        XCTAssertEqual(vault.childIds(code: code, now: Date()), [kid.id])
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty, "journal 寫成功後清空")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=1"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("delayed=1"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("due=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorHeldDeletions.map(\.childId), [kid.id])
        XCTAssertEqual(service.creatorDeletionLog.count, 1)
        let stash = try await serverStarsWritten(gateway)
        XCTAssertEqual(stash[kid.id]?.currentStars, 20, "小孩還在快照裡，星星照快照寫")

        // 第二輪（同一台）：成員記錄沒變 → 沒有候選；延遲清單照舊、不重記、仍然不進標記。
        let again = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(again)
        XCTAssertFalse(world.family.tombstones.contains { $0.id == kid.id })
        let heldAgain = try await serverHeld(gateway)
        XCTAssertEqual(heldAgain.map(\.childId), [kid.id])
        let logAgain = try await serverDeletionLog(gateway)
        XCTAssertEqual(logAgain.count, 1)

        // 第二台建立者裝置（同 Apple ID）：本機從 canonical 拿到小孩；讀到 ext held → 本機清單接到他、剝除。
        let worldB = try makeWorld(withChild: false)
        let directoryB = directory.appendingPathComponent("deviceB", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryB, withIntermediateDirectories: true)
        let storeB = CreatorDeletionStore(directory: directoryB)
        let serviceB = CloudKitSyncService(gateway: gateway, outbox: StarEventOutbox(directory: directoryB),
                                           creatorStore: CreatorSyncStore(directory: directoryB), deletionStore: storeB)
        let uploadedB = await serviceB.syncAndWait(family: worldB.family, profiles: worldB.profiles, context: worldB.context)
        XCTAssertTrue(uploadedB)
        XCTAssertTrue((worldB.family.profiles ?? []).contains { $0.id == kid.id }, "B 台從 canonical 拿到小孩")
        XCTAssertFalse(worldB.family.tombstones.contains { $0.id == kid.id }, "B 台的 Family.tombstones 也沒有")
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty, "B 台也不 park")
        XCTAssertEqual(storeB.held(code: code).map(\.childId), [kid.id], "B 台的本機延遲清單接到記錄上的那一筆")
        let heldAfterB = try await serverHeld(gateway)
        XCTAssertEqual(heldAfterB.map(\.childId), [kid.id], "B 台寫回去的 ext held 仍有他")
        let logAfterB = try await serverDeletionLog(gateway)
        XCTAssertEqual(logAfterB.count, 1, "B 台不重記")
        XCTAssertEqual(serviceB.creatorRoundDiagnostic?.contains("deletions=0"), true, serviceB.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(serviceB.creatorRoundDiagnostic?.contains("delayed=1"), true, serviceB.creatorRoundDiagnostic ?? "nil")
        let publishedB = try await serverSnapshot(gateway)
        XCTAssertFalse(publishedB.tombstones?.contains { $0.id == kid.id } ?? false)
        XCTAssertTrue(publishedB.children.contains { $0.id == kid.id })
    }

    // MARK: - 1b. 1.17.1 第二輪 M14：本機 store 空的建立者第一輪只讀不發布

    /// 建立者裝置清除後重裝、同 Apple ID 用代碼重加（本機 store 空、outbox／AppliedMirror／journal 都是新的），
    /// 這時成員剛刪了小孩、標記還沒被任何一台偵測過。第一輪只把 canonical 合併進本機（不讀成員記錄、不寫）；
    /// 補的那一輪 (h) 才看得到小孩 → 照常進 24 小時延遲、切 vault、記摘要，刪除不會直接發布。
    func testEmptyStoreCreatorFirstRoundReadsOnlyThenDetectsTheMembersDeletion() async throws {
        // 原本那台的 world 要活到最後（放掉的話 container 一釋放，`kid` 就不能再讀）。
        let (world, kid, gateway, _) = try await heldScenario()
        let kidId = kid.id
        let fresh = try makeWorld(withChild: false)
        let directoryB = directory.appendingPathComponent("reinstalled", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryB, withIntermediateDirectories: true)
        let storeB = CreatorDeletionStore(directory: directoryB)
        let serviceB = CloudKitSyncService(gateway: gateway, outbox: StarEventOutbox(directory: directoryB),
                                           creatorStore: CreatorSyncStore(directory: directoryB), deletionStore: storeB)

        let uploaded = await serviceB.syncAndWait(family: fresh.family, profiles: fresh.profiles, context: fresh.context)

        XCTAssertTrue(uploaded, "補的那一輪照常發布")
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 1, "只讀的那一輪不寫")
        let memberFetches = await gateway.callCount("fetchMemberRecords")
        XCTAssertEqual(memberFetches, 1, "只讀的那一輪也不讀成員記錄")
        XCTAssertTrue((fresh.family.profiles ?? []).contains { $0.id == kidId }, "本機從 canonical 拿到小孩，延遲中不被殺")
        XCTAssertFalse(fresh.family.tombstones.contains { $0.id == kidId })
        let published = try await serverSnapshot(gateway)
        XCTAssertTrue(published.children.contains { $0.id == kidId }, "刪除沒有直接發布")
        let held = try await serverHeld(gateway)
        XCTAssertEqual(held.map(\.childId), [kidId], "照常進 24 小時延遲")
        XCTAssertEqual(storeB.held(code: code).map(\.childId), [kidId])
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1)
        XCTAssertNotNil(log.first?.vaultRef, "也切了 vault")
        withExtendedLifetime(world) {}
    }

    // MARK: - 2. 到期 → park → ［刪除］

    /// 延遲中 → 把本機清單的到期時間撥到過去（模擬 24 小時過去）→ 下一輪：合成標記（時間戳重蓋成這一輪）
    /// 併入合併 → 小孩 park、卡片、`Family.tombstones` 與 canonical 現在才有標記、ext held 清空、摘要仍一筆。
    /// 家長按［刪除］：vault 重寫（同檔名、canonicalStars＝鏡像暫存）、決定覆蓋**原本那一筆**摘要（不多一筆）、
    /// 暫存因為 vault 還在（30 天）繼續留在 extStarsWritten（P2）。
    func testExpiredHoldParksTheChildAndConfirmDeleteRewritesTheVault() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
        kid.currentStars = 20
        kid.totalStarsEarned = 30
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, context2 in
            let clone = try XCTUnwrap((family2.profiles ?? []).first { $0.id == kid.id })
            family2.appendTombstone(id: clone.id, kind: .profile)
            context2.delete(clone)
        }
        let tombstoneAt = try XCTUnwrap(memberSnapshot.tombstones?.first { $0.id == kid.id }?.deletedAt)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let service = makeService(gateway)

        let round1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round1)
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty)
        let firstFile = try XCTUnwrap(vault.entries(code: code).first)
        let firstVault = try XCTUnwrap(vault.load(fileName: firstFile.fileName, code: code))
        XCTAssertEqual(firstVault.canonicalStars?.currentStars, 20, "偵測那一輪：canonicalStars ＝ B[X]")

        // 延遲期間小孩照常用 App（活動時鐘前推到標記之後）：沿用原始時間戳的話，到期那一刻規則 2 會把
        // 刪除靜默作廢；重蓋成到期那一輪的 now 才殺得掉（設計 §6.4）。
        kid.updatedAt = Date()
        try world.context.save()
        let activityAt = kid.updatedAt
        XCTAssertGreaterThan(activityAt, tombstoneAt)
        // 模擬 24 小時過去：本機副本的到期時間撥到過去（記錄上仍是未來；重建取較早的）。
        let held = try XCTUnwrap(deletionStore.held(code: code).first)
        var expired = held
        expired.heldUntil = Date().addingTimeInterval(-60)
        XCTAssertTrue(deletionStore.record([], replacingHeld: [expired], code: code))
        let beforeRound2 = Date()

        let round2 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round2)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kid.id), "到期：park、出卡片（就算延遲期間有活動）")
        // `Family.tombstones` 走 ISO8601（整秒），比較都取整秒。
        let local = try XCTUnwrap(world.family.tombstones.first { $0.id == kid.id && $0.kind == "profile" })
        XCTAssertGreaterThanOrEqual(local.deletedAt, DeletionKey.wholeSecond(beforeRound2), "時間戳重蓋成這一輪（延遲不是試用期）")
        XCTAssertGreaterThanOrEqual(local.deletedAt, DeletionKey.wholeSecond(activityAt), "比延遲期間的活動新")
        XCTAssertGreaterThanOrEqual(local.deletedAt, DeletionKey.wholeSecond(tombstoneAt))
        let published = try await serverSnapshot(gateway)
        XCTAssertTrue(published.tombstones?.contains { $0.id == kid.id } ?? false, "現在才進 canonical")
        XCTAssertFalse(published.children.contains { $0.id == kid.id }, "parked 的小孩不匯出")
        let heldAfter = try await serverHeld(gateway)
        XCTAssertTrue(heldAfter.isEmpty, "ext held 清空")
        XCTAssertTrue(deletionStore.held(code: code).isEmpty)
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1, "到期不多一筆摘要")
        XCTAssertNil(log.first?.decision)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("due=1"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("delayed=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=0"), true, service.creatorRoundDiagnostic ?? "nil")
        let stash = try await serverStarsWritten(gateway)
        XCTAssertEqual(stash[kid.id]?.currentStars, 20, "park：暫存在")

        // 第三輪：成員的原始標記每輪仍是候選，但記錄上已有同鍵摘要 → 不是新刪除、不再延遲。
        let round3 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round3)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kid.id), "仍然 parked、等家長")
        let heldRound3 = try await serverHeld(gateway)
        XCTAssertTrue(heldRound3.isEmpty)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=0"), true, service.creatorRoundDiagnostic ?? "nil")

        // 延遲期間新產生的資料（一筆成長紀錄）：偵測那一輪的 vault 沒有它，按［刪除］重寫後才有。
        XCTAssertTrue(firstVault.payload.children.first?.growthRecords?.isEmpty ?? true)
        world.context.insert(GrowthRecord(child: kid, date: Date(), heightCm: 121))
        try world.context.save()

        // 家長按［刪除］（走產品碼）：vault 重寫（cascade 之前，從 live store 切）、決定記下。
        try PendingChildDeletionDecision.confirmDelete(kid, family: world.family, context: world.context,
                                                       deletionStore: deletionStore)
        XCTAssertFalse((world.family.profiles ?? []).contains { $0.id == kid.id })
        XCTAssertEqual(vault.entries(code: code).map(\.fileName), [firstFile.fileName], "同一個檔（vaultRef 不變）")
        let rewritten = try XCTUnwrap(vault.load(fileName: firstFile.fileName, code: code))
        XCTAssertEqual(rewritten.payload.children.first?.growthRecords?.count, 1, "重寫過：含延遲期間新產生的成長紀錄")
        XCTAssertGreaterThanOrEqual(rewritten.savedAt, firstVault.savedAt)
        XCTAssertEqual(rewritten.canonicalStars, store.loadMirror(code: code)?.starsWritten[kid.id], "canonicalStars ＝ 鏡像的暫存")
        XCTAssertEqual(rewritten.payload.children.first?.id, kid.id)
        XCTAssertEqual(deletionStore.decided(code: code).first?.decision, .deleted)
        XCTAssertEqual(deletionStore.entries(code: code).count, 1, "journal 帶一筆決定更新（鍵是重蓋後的標記）")

        let round4 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round4)
        let logAfterDelete = try await serverDeletionLog(gateway)
        XCTAssertEqual(logAfterDelete.count, 1, "決定覆蓋原本那一筆，不因為時間戳重蓋而多一筆")
        XCTAssertEqual(logAfterDelete.first?.decision, "deleted")
        XCTAssertEqual(logAfterDelete.first?.deletedAt, DeletionKey.wholeSecond(tombstoneAt), "鍵仍是成員原始的時間")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty, "決定更新算已發布 → 清掉")
        let stashAfterDelete = try await serverStarsWritten(gateway)
        XCTAssertEqual(stashAfterDelete[kid.id]?.currentStars, 20, "vault 還在 30 天內 → 暫存繼續留（P2）")
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty)

        // vault 過期（31 天）之後：暫存這一輪就停掉。1.17.2 6b：丟的前提是「這台持有 vault」——記錄上這個小孩的
        // 刪除紀錄 vaultRef 指向這台（偵測時寫的就是這台的識別碼）；指向別台或沒有 vaultRef 的才照「不認得」續帶。
        XCTAssertEqual(vault.prune(code: code, now: Date().addingTimeInterval(31 * 86_400)), 1)
        let round5 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round5)
        let stashAfterExpiry = try await serverStarsWritten(gateway)
        XCTAssertNil(stashAfterExpiry[kid.id], "vault 過期、不 parked、這台認得他 → 丟")
    }

    // MARK: - 3. 撤銷

    func testRevokeKeepsTheChildAliveAndIgnoresTheMembersTombstoneAfterwards() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, context2 in
            let clone = try XCTUnwrap((family2.profiles ?? []).first { $0.id == kid.id })
            family2.appendTombstone(id: clone.id, kind: .profile)
            context2.delete(clone)
        }
        let tombstoneAt = try XCTUnwrap(memberSnapshot.tombstones?.first { $0.id == kid.id }?.deletedAt)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let service = makeService(gateway)
        XCTAssertFalse(try HeldChildDeletionDecision.revoke(childId: kid.id, family: world.family, context: world.context,
                                                            deletionStore: deletionStore), "還沒有延遲中的：false")

        let round1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round1)
        XCTAssertEqual(deletionStore.held(code: code).map(\.childId), [kid.id])

        let revoked = try HeldChildDeletionDecision.revoke(childId: kid.id, family: world.family, context: world.context,
                                                           deletionStore: deletionStore)
        XCTAssertTrue(revoked)
        XCTAssertGreaterThan(kid.updatedAt, tombstoneAt, "updatedAt 晚於標記（規則 2 復活）")
        XCTAssertTrue(deletionStore.held(code: code).isEmpty, "從清單移除")
        XCTAssertEqual(deletionStore.decided(code: code).first?.decision, .revoked)
        XCTAssertEqual(deletionStore.decided(code: code).first?.deletedAt, DeletionKey.wholeSecond(tombstoneAt))
        XCTAssertEqual(deletionStore.entries(code: code).first?.decision, "revoked", "journal 帶決定更新")
        XCTAssertFalse(try HeldChildDeletionDecision.revoke(childId: kid.id, family: world.family, context: world.context,
                                                            deletionStore: deletionStore), "撤銷過的再按：false")

        let round2 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round2)
        let held = try await serverHeld(gateway)
        XCTAssertTrue(held.isEmpty, "ext held 不含他")
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1)
        XCTAssertEqual(log.first?.decision, "revoked")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty)
        let published = try await serverSnapshot(gateway)
        XCTAssertTrue(published.children.contains { $0.id == kid.id }, "小孩照常發布")
        XCTAssertFalse(published.tombstones?.contains { $0.id == kid.id } ?? false)
        XCTAssertFalse(world.family.tombstones.contains { $0.id == kid.id })
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("delayed=0"), true, service.creatorRoundDiagnostic ?? "nil")

        // 成員重寫記錄、還帶著同一筆標記，甚至爬升 2 分鐘（快錶）：已決定 → 剝除、不偵測、不 park。
        let climbed = FamilySnapshotData.TombstoneSnap(id: kid.id, kind: "profile", deletedAt: tombstoneAt.addingTimeInterval(120))
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot.replacingTombstones([climbed]), tag: "tag-3"))
        let round3 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round3)
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty, "撤銷後同一筆標記不再 park")
        XCTAssertTrue((world.family.profiles ?? []).contains { $0.id == kid.id })
        XCTAssertFalse(world.family.tombstones.contains { $0.id == kid.id })
        let logAfter = try await serverDeletionLog(gateway)
        XCTAssertEqual(logAfter.count, 1, "不再記")
        let heldAfter = try await serverHeld(gateway)
        XCTAssertTrue(heldAfter.isEmpty)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=0"), true, service.creatorRoundDiagnostic ?? "nil")

        // 成員 10 分鐘後又刪一次（超出容許窗）：這是新的刪除 → 再延遲一次。成員記錄的 modificationDate
        // 也往後撥，(e) 的夾限（modificationDate ＋ 5 分鐘）才不會把標記夾回容許窗內。
        let later = FamilySnapshotData.TombstoneSnap(id: kid.id, kind: "profile", deletedAt: tombstoneAt.addingTimeInterval(600))
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot.replacingTombstones([later]), tag: "tag-4",
                                                   modificationDate: Date().addingTimeInterval(700)))
        let round4 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round4)
        let heldLater = try await serverHeld(gateway)
        XCTAssertEqual(heldLater.map(\.childId), [kid.id], "新的一筆 → 延遲")
        let logLater = try await serverDeletionLog(gateway)
        XCTAssertEqual(logLater.count, 2)
        XCTAssertFalse(world.family.tombstones.contains { $0.id == kid.id })
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty)
    }

    // MARK: - 4. 時數的來源

    /// AppConfig 明確設 0：立即發布，行為和 6a 一樣（park、Family.tombstones 有標記、ext held 空）。
    func testZeroHoursPublishesImmediately() async throws {
        saveTrustedConfig(heldHours: 0)
        let (world, kid, gateway, service) = try await heldScenario()
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kid.id), "時數 0：立即 park")
        XCTAssertTrue(world.family.tombstones.contains { $0.id == kid.id })
        let held = try await serverHeld(gateway)
        XCTAssertTrue(held.isEmpty)
        let published = try await serverSnapshot(gateway)
        XCTAssertTrue(published.tombstones?.contains { $0.id == kid.id } ?? false)
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1, "立即路徑也記摘要")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("delayed=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=1"), true, service.creatorRoundDiagnostic ?? "nil")
    }

    /// 驗證通過的 AppConfig 上沒有這個欄位（nil）：預設 24，不是 0（P5）。
    func testMissingConfigFieldMeansTwentyFourHours() async throws {
        saveTrustedConfig(heldHours: nil)
        let (world, kid, gateway, service) = try await heldScenario()
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let afterSync = Date()
        XCTAssertTrue(uploaded)
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty, "缺欄位 ＝ 24 小時 → 延遲")
        XCTAssertFalse(world.family.tombstones.contains { $0.id == kid.id })
        let held = try await serverHeld(gateway)
        XCTAssertEqual(held.count, 1)
        // 1.17.1 第二輪（M5）：從偵測時間起算（標記與偵測差不到幾秒）。
        let entry = try XCTUnwrap(held.first)
        XCTAssertGreaterThanOrEqual(entry.heldUntil, entry.tombstoneAt.addingTimeInterval(24 * 3_600))
        XCTAssertLessThanOrEqual(entry.heldUntil, DeletionKey.wholeSecond(afterSync).addingTimeInterval(24 * 3_600))
    }

    /// 成員離線很久才上傳的刪除：標記已經比延遲期限舊。1.17.1 第二輪（M5）以前「收到時就過期 → 立即 park」，
    /// T1 的 iPad 幾週後才開時延遲形同失效；現在**從建立者偵測到的時間起算**，照樣延遲 24 小時、不 park，
    /// 家長有完整的撤銷時間。（這支原本叫 `testTombstoneOlderThanTheHoldIsMergedImmediately`，釘的是舊規則。）
    func testTombstoneOlderThanTheHoldIsStillHeldFromDetection() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, context2 in
            let clone = try XCTUnwrap((family2.profiles ?? []).first { $0.id == kid.id })
            context2.delete(clone)
        }
        let old = FamilySnapshotData.TombstoneSnap(id: kid.id, kind: "profile", deletedAt: Date().addingTimeInterval(-25 * 3_600))
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot.replacingTombstones([old]), tag: "tag-1"))
        let service = makeService(gateway)
        let beforeSync = Date()
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded)
        XCTAssertFalse(PendingChildDeletions.ids().contains(kid.id), "25 小時前的刪除：照樣延遲，不直接 park")
        XCTAssertFalse(world.family.tombstones.contains { $0.id == kid.id }, "延遲中的標記不進 Family.tombstones")
        let held = try await serverHeld(gateway)
        XCTAssertEqual(held.count, 1)
        XCTAssertEqual(held.first?.tombstoneAt, DeletionKey.wholeSecond(old.deletedAt), "摘要的鍵仍是成員原始標記")
        let heldUntil = try XCTUnwrap(held.first?.heldUntil)
        XCTAssertGreaterThanOrEqual(heldUntil, DeletionKey.wholeSecond(beforeSync).addingTimeInterval(24 * 3_600),
                                    "從偵測時間起算")
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("delayed=1"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("due=0"), true, service.creatorRoundDiagnostic ?? "nil")
    }

    // MARK: - 5. 兩台建立者裝置的一致性（§6.3；§9.1 第 2 列）

    /// A 台延遲並發布；B 台讀到（本機清單接到他）→ B 台撤銷並發布（小孩 updatedAt 晚於標記、ext held 空、
    /// 摘要 revoked）→ A 台下一輪：本機清單丟掉他、補進 decided、小孩活著、不 park、`Family.tombstones` 沒有。
    /// 之後就算 A 台本機的到期時間早就到了，也沒有東西可合成。
    func testRevokeOnOneDeviceBeforeExpiryOnTheOtherEndsWithTheChildAlive() async throws {
        let (world, kid, gateway, serviceA) = try await heldScenario()
        let roundA1 = await serviceA.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(roundA1)
        XCTAssertEqual(deletionStore.held(code: code).map(\.childId), [kid.id])

        // B 台。
        let worldB = try makeWorld(withChild: false)
        let directoryB = directory.appendingPathComponent("deviceB", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryB, withIntermediateDirectories: true)
        let storeB = CreatorDeletionStore(directory: directoryB)
        let serviceB = CloudKitSyncService(gateway: gateway, outbox: StarEventOutbox(directory: directoryB),
                                           creatorStore: CreatorSyncStore(directory: directoryB), deletionStore: storeB)
        let roundB1 = await serviceB.syncAndWait(family: worldB.family, profiles: worldB.profiles, context: worldB.context)
        XCTAssertTrue(roundB1)
        XCTAssertEqual(storeB.held(code: code).map(\.childId), [kid.id], "B 台接到延遲中的小孩")
        let kidOnB = try XCTUnwrap((worldB.family.profiles ?? []).first { $0.id == kid.id })
        XCTAssertTrue(try HeldChildDeletionDecision.revoke(childId: kid.id, family: worldB.family, context: worldB.context,
                                                           deletionStore: storeB))
        let roundB2 = await serviceB.syncAndWait(family: worldB.family, profiles: worldB.profiles, context: worldB.context)
        XCTAssertTrue(roundB2)
        let heldAfterB = try await serverHeld(gateway)
        XCTAssertTrue(heldAfterB.isEmpty)
        let logAfterB = try await serverDeletionLog(gateway)
        XCTAssertEqual(logAfterB.first?.decision, "revoked")
        let publishedB = try await serverSnapshot(gateway)
        XCTAssertEqual(publishedB.children.first { $0.id == kid.id }?.updatedAt.map(DeletionKey.wholeSecond),
                       DeletionKey.wholeSecond(kidOnB.updatedAt), "撤銷後的 updatedAt 發布上去了")

        // 回到 A 台：把本機的到期時間撥到過去（就算到期了也不該合成——記錄說已撤銷）。
        var expired = try XCTUnwrap(deletionStore.held(code: code).first)
        expired.heldUntil = Date().addingTimeInterval(-60)
        XCTAssertTrue(deletionStore.record([], replacingHeld: [expired], code: code))
        let roundA2 = await serviceA.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(roundA2)
        XCTAssertTrue(deletionStore.held(code: code).isEmpty, "A 台丟掉本機那一筆")
        XCTAssertEqual(deletionStore.decided(code: code).map(\.decision), [.revoked], "從記錄上的紀錄補進 decided")
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty, "不 park、不合成")
        XCTAssertTrue((world.family.profiles ?? []).contains { $0.id == kid.id })
        XCTAssertFalse(world.family.tombstones.contains { $0.id == kid.id })
        XCTAssertEqual(serviceA.creatorRoundDiagnostic?.contains("due=0"), true, serviceA.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(serviceA.creatorRoundDiagnostic?.contains("deletions=0"), true, serviceA.creatorRoundDiagnostic ?? "nil")
        let heldFinal = try await serverHeld(gateway)
        XCTAssertTrue(heldFinal.isEmpty)
        let publishedA = try await serverSnapshot(gateway)
        XCTAssertTrue(publishedA.children.contains { $0.id == kid.id })
        XCTAssertFalse(publishedA.tombstones?.contains { $0.id == kid.id } ?? false)
    }

    // MARK: - 6. vault（非小孩的那一條）

    func testMemberDeletionWritesAVaultFileAndTheLogCarriesItsRef() async throws {
        let world = try makeWorld()
        let template = TaskTemplate(family: world.family, title: "刷牙", iconName: "tooth", category: .hygiene, difficulty: .easy)
        template.updatedAt = canonicalClock
        world.context.insert(template)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, label: "媽媽的 iPhone")])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .template)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded)
        let log = try await serverDeletionLog(gateway)
        let entry = try XCTUnwrap(log.first)
        let ref = try XCTUnwrap(entry.vaultRef)
        let parsed = try XCTUnwrap(DeletionVault.parse(ref: ref))
        XCTAssertEqual(parsed.device, CloudKitSyncService.localDeviceIdentifier)
        XCTAssertEqual(parsed.fileName, DeletionVault.fileName(kind: "template", entityId: template.id.uuidString, deletedAt: entry.deletedAt))
        let file = try XCTUnwrap(vault.load(ref: ref, code: code, device: parsed.device))
        XCTAssertEqual(file.title, "刷牙")
        XCTAssertEqual(file.byLabel, "媽媽的 iPhone")
        XCTAssertEqual(file.payload.taskTemplates.map(\.id), [template.id], "只含那一筆模板")
        XCTAssertTrue(file.payload.children.isEmpty)
        XCTAssertNil(file.canonicalStars)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("vaulted=1"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertFalse(template.isActive, "刪除照舊生效")

        // 31 天後的回合開頭：修剪掉，摘要不受影響（摘要由 planner 的 30 天收）。
        XCTAssertEqual(vault.prune(code: code, now: Date().addingTimeInterval(31 * 86_400)), 1)
        XCTAssertNil(vault.load(ref: ref, code: code, device: parsed.device))
    }

    // MARK: - 7. 原始碼比對

    /// 設計 §0 第三、四條鐵則在 `performCreatorSync` 裡的對應物。
    func testCreatorSyncBodyKeepsTheHeldDeletionGuarantees() throws {
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        let body = try section(from: "private func performCreatorSync(", in: sync)
        for required in ["vault.prune(", "AppConfigSwitch.heldChildDeletionHours(", "HeldTombstoneFilter.reconcile(",
                         "HeldDeletionPolicy.split(", "HeldTombstoneFilter.strip(", "vault.save(",
                         "FamilySnapshotData.tombstonesOnly(", "HeldTombstoneFilter.restamped(",
                         "mergeRemoteChain(chain, into: family", "replacingHeld: heldState.remaining",
                         "heldTombstones: heldNow", "vault.childIds(code: code, now: now)"] {
            XCTAssertTrue(body.contains(required), "建立者路線要接上 \(required)")
        }
        XCTAssertFalse(body.contains("mergeRemoteChain(plan.chain"), "合併只能吃剝過的鏈")
        let reconcileAt = try XCTUnwrap(body.range(of: "HeldTombstoneFilter.reconcile(")).lowerBound
        let detectAt = try XCTUnwrap(body.range(of: "deletionDetector.newDeletions(")).lowerBound
        let recordAt = try XCTUnwrap(body.range(of: "deletionStore.record(")).lowerBound
        let stripAt = try XCTUnwrap(body.range(of: "HeldTombstoneFilter.strip(")).lowerBound
        let mergeAt = try XCTUnwrap(body.range(of: "mergeRemoteChain(")).lowerBound
        XCTAssertLessThan(reconcileAt, detectAt, "先以記錄重建延遲清單，再偵測")
        XCTAssertLessThan(detectAt, recordAt, "先算再寫日誌")
        XCTAssertLessThan(recordAt, stripAt, "日誌寫成功才剝")
        XCTAssertLessThan(stripAt, mergeAt, "剝除在合併之前（延遲中的標記進不了 Family.tombstones）")
        let pruneAt = try XCTUnwrap(body.range(of: "vault.prune(")).lowerBound
        let buildAt = try XCTUnwrap(body.range(of: ".publish(serverRecord: record")).lowerBound
        XCTAssertLessThan(pruneAt, buildAt, "vault 在回合開頭修剪")
        // 偵測器仍是純函式：程式碼（註解除外）沒有 MergeResolution、沒有 ModelContext。
        let detector = try source("KidHabitTracker/Services/FamilyCloud/CreatorDeletionDetector.swift")
        let detectorCode = detector.split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        XCTAssertFalse(detectorCode.contains("MergeResolution"))
        XCTAssertFalse(detectorCode.contains("ModelContext"))
        XCTAssertFalse(detectorCode.contains("import SwiftData"))
        // 兩段式卡片的兩個掛鉤仍以檔案存在性守門。
        let pending = try source("KidHabitTracker/Services/PendingChildDeletion.swift")
        XCTAssertEqual(pending.components(separatedBy: "store.exists(code: code)").count - 1, 2)
        XCTAssertTrue(pending.contains("deletionStore.exists(code: code)"))
        let confirm = try section(from: "static func confirmDelete(", in: pending)
        let vaultAt = try XCTUnwrap(confirm.range(of: "vaultChildBeforeConfirmedDelete(")).lowerBound
        let deleteAt = try XCTUnwrap(confirm.range(of: "context.delete(child)")).lowerBound
        XCTAssertLessThan(vaultAt, deleteAt, "vault 在 cascade 之前重寫")
    }

    // MARK: - 測試世界

    private struct World {
        let container: ModelContainer
        let context: ModelContext
        let family: Family
        let profiles: [UserProfile]
    }

    private func makeWorld(withChild: Bool = true) throws -> World {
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
        var profiles: [UserProfile] = []
        if withChild {
            let child = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
            context.insert(child)
            profiles = [child]
        }
        try context.save()
        return World(container: container, context: context, family: family, profiles: profiles)
    }

    private func makeService(_ gateway: FakeFamilyCloudGateway) -> CloudKitSyncService {
        CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store, deletionStore: deletionStore)
    }

    /// 共同前置：小孩時鐘在過去、成員剛刪了他（標記＝現在）。
    private func heldScenario() async throws -> (World, UserProfile, FakeFamilyCloudGateway, CloudKitSyncService) {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, context2 in
            let clone = try XCTUnwrap((family2.profiles ?? []).first { $0.id == kid.id })
            family2.appendTombstone(id: clone.id, kind: .profile)
            context2.delete(clone)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        return (world, kid, gateway, makeService(gateway))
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

    private func seedCreatorFamily(_ gateway: FakeFamilyCloudGateway,
                                   world: World,
                                   roster members: [FamilyRosterPayload.Member] = []) async {
        var fields = (try? snapshotFields(of: world)) ?? [:]
        let data = fields["dataJSON"]?.dataValue ?? Data()
        let exported = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: 1, decidedAt: canonicalClock)
        extras.epoch = epoch
        extras.roster = FamilyRosterPayload(members: members)
        extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: data)
        extras.starsWritten = CreatorPublishPlanner.starsWritten(of: exported)
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: me)
    }

    private func rosterMember(_ memberId: String, label: String? = nil) -> FamilyRosterPayload.Member {
        FamilyRosterPayload.Member(memberId: memberId, recordName: "family-\(code)-m-\(memberId)", label: label,
                                   status: MemberRosterStatus.active, firstSeenAt: canonicalClock)
    }

    private func memberRecord(snapshot: FamilySnapshotData? = nil, tag: String = "tag-1",
                              modificationDate: Date? = nil) -> MemberRecordDTO {
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = member
        record.memberId = member
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.schemaV = MemberRecordPlanner.schemaVersion
        record.dataJSON = snapshot.flatMap { try? MemberSnapshotCodec.payload($0) }
        record.recordChangeTag = tag
        record.modificationDate = modificationDate ?? Date()
        record.updatedAt = modificationDate ?? Date()
        return record
    }

    private func memberWorldSnapshot(cloning world: World,
                                     mutate: (Family, ModelContext) throws -> Void) throws -> FamilySnapshotData {
        let world2 = try makeWorld(withChild: false)
        let creatorSnapshot = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        try SnapshotMergeService.mergeRemote(creatorSnapshot, into: world2.family, context: world2.context)
        try mutate(world2.family, world2.context)
        try world2.context.save()
        return FamilySnapshotData(from: world2.family, profiles: world2.family.profiles ?? [], hiddenChildIds: [])
            .strippingTravelShare()
    }

    /// 驗證通過、新鮮、和記錄上的 extSyncState 一致（on、generation 1）的 AppConfig，只換延遲時數。
    private func saveTrustedConfig(heldHours: Int64?) {
        AppConfigCache(
            config: AppConfigDTO(memberSyncEnabled: true, generation: 1, minBuild: 0,
                                 heldChildDeletionHours: heldHours, note: nil, updatedAt: Date(),
                                 creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                                 lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName),
            verdict: AppConfigSwitch.Verdict.trusted.storageValue, fetchedAt: Date(),
            lastKnownMinBuild: 0, lastKnownGeneration: 1
        ).save(to: .standard)
    }

    // MARK: - 讀伺服器上的結果

    private func serverSnapshot(_ gateway: FakeFamilyCloudGateway) async throws -> FamilySnapshotData {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        return try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
    }

    private func serverDeletionLog(_ gateway: FakeFamilyCloudGateway) async throws -> [DeletionLogEntry] {
        let fields = await gateway.fields(of: familyName)
        guard let data = fields[FamilyRecordExtras.Key.deletionLog]?.dataValue else { return [] }
        return try JSONDecoder.snapshotDecoder.decode([DeletionLogEntry].self, from: data)
    }

    private func serverHeld(_ gateway: FakeFamilyCloudGateway) async throws -> [HeldTombstone] {
        let fields = await gateway.fields(of: familyName)
        guard let data = fields[FamilyRecordExtras.Key.heldTombstones]?.dataValue else { return [] }
        return try JSONDecoder.snapshotDecoder.decode([HeldTombstone].self, from: data)
    }

    private func serverStarsWritten(_ gateway: FakeFamilyCloudGateway) async throws -> [UUID: StarsWrittenEntry] {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields[FamilyRecordExtras.Key.starsWritten]?.dataValue)
        let byString = try JSONDecoder.snapshotDecoder.decode([String: StarsWrittenEntry].self, from: data)
        return Dictionary(uniqueKeysWithValues: byString.compactMap { key, entry in UUID(uuidString: key).map { ($0, entry) } })
    }

    // MARK: - 原始碼比對輔助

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
                    "\n    private static func ", "\n    @MainActor\n", "\n    // MARK: ", "\n    #if DEBUG\n"]
            .compactMap { rest.range(of: $0)?.lowerBound }
        return String(rest[..<(ends.min() ?? rest.endIndex)])
    }
}
