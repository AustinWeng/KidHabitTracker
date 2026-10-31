import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 6b 個 PR：建立者路線的刪除偵測、`PendingPublishJournal` 與 `DecidedDeletions` **接成一條線**
/// （規格 §3.2 步驟 4(h)、§5.1–§5.3、§9 F3；SYNC_PR6B_DESIGN.md §3、§4、§9.2、§9.3）。
///
/// 和 `CreatorRouteTests` 同一種切法：用 `CloudKitSyncService(gateway:outbox:creatorStore:deletionStore:)` 把真的
/// 那一條路跑完，斷言對外行為（寫上去的 `extDeletionLogJSON`、本機 store、journal 檔、診斷、呼叫次數）。
///
/// | 鐵則 | 這裡的測試 |
/// |---|---|
/// | 成員的刪除照舊生效（不擋），摘要同一次寫進記錄、journal 寫成功後才清 | `testMemberDeletingATemplateIsJournaledAndPublishedInTheSameWrite` |
/// | 衝突重試不漏記、不重複（F3） | `testConflictRetryRecordsEachDeletionExactlyOnce` |
/// | 日誌先於本機改動：寫檔失敗 → 不合併、不發布 | `testJournalWriteFailureSkipsTheMergeAndTheSave` |
/// | 合併成功、條件寫入失敗 → journal 留著，下一輪照樣發布、不重記 | `testSaveFailureAfterTheMergeKeepsTheJournalUntilTheNextSuccessfulRound` |
/// | 兩台建立者裝置各記了同一筆 → 記錄上只有一筆（鍵去重，P8） | `testTheSameDeletionJournaledOnTwoCreatorDevicesEndsUpAsOneLogEntry` |
/// | ［保留］後不重複提示（DecidedDeletions，含 5 分鐘容許窗） | `testKeptChildIsNotRecordedAgainWhenTheMemberResendsTheTombstone` |
/// | ［刪除］的決定跟著下一輪發布 | `testConfirmDeleteRecordsTheDecisionAndTheNextRoundPublishesIt` |
/// | 實測前必修 B：摘要與 vault 檔的 `vaultDeviceName` 只寫建立者自己取的名字（沒取＝不寫），不寫真實裝置名 | `testVaultDeviceNameIsOnlyTheNameThisDeviceWasGiven` |
/// | 實測前必修 B：［刪除］掛鉤新建的 vault／摘要帶這台現在的名字；重寫沿用原本的名字 | `testConfirmDeleteVaultCarriesThisDevicesChosenName` |
@MainActor
final class CreatorDeletionRouteTests: XCTestCase {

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
         // 實測前必修 B：這台裝置的名稱（寫進 vaultDeviceName）。
         CreatorDeviceLabel.key(for: code)]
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
            .appendingPathComponent("CreatorDeletionRouteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: directory)
        store = CreatorSyncStore(directory: directory)
        deletionStore = CreatorDeletionStore(directory: directory)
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

    // MARK: - 1. 成員刪任務：摘要與本機生效在同一輪

    /// 成員刪了任務「刷牙」：這一輪本機的模板照舊停用（不擋），`extDeletionLogJSON` 同一次寫入帶著摘要
    /// （kind／id／整秒 deletedAt／標題／成員／名單暱稱／publishedAt），journal 在寫成功之後清空、檔案留著
    /// （`exists`＝建立者路線跑過）。之後成員記錄沒變（只解事件）或重寫（模板已不在 preRound）都不再記。
    func testMemberDeletingATemplateIsJournaledAndPublishedInTheSameWrite() async throws {
        let world = try makeWorld()
        let template = addTemplate(to: world, title: "刷牙")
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
        XCTAssertTrue(memberSnapshot.tombstones?.contains { $0.id == template.id } ?? false)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertFalse(template.isActive, "刪除照舊生效：這台的模板停用（Austin 決定 2）")
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1)
        let entry = try XCTUnwrap(log.first)
        XCTAssertEqual(entry.kind, "template")
        XCTAssertEqual(entry.entityId, template.id.uuidString)
        XCTAssertEqual(entry.title, "刷牙")
        XCTAssertEqual(entry.byMemberId, member)
        XCTAssertEqual(entry.byLabel, "媽媽的 iPhone")
        XCTAssertNotNil(entry.publishedAt)
        XCTAssertNil(entry.decision)
        XCTAssertEqual(entry.deletedAt, DeletionKey.wholeSecond(entry.deletedAt), "鍵是整秒")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty, "寫成功之後 journal 清空")
        XCTAssertTrue(deletionStore.exists(code: code), "檔案留著（建立者路線跑過）")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=1"), true, service.creatorRoundDiagnostic ?? "nil")
        let published = try await serverSnapshot(gateway)
        XCTAssertTrue(published.tombstones?.contains { $0.id == template.id } ?? false, "標記併進 canonical")
        XCTAssertFalse(published.taskTemplates.contains { $0.id == template.id })

        // 第二輪：成員記錄沒變（tag 相同）→ 只解事件 → 沒有候選；記錄上仍是一筆。
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let logCount1 = try await serverDeletionLog(gateway).count
        XCTAssertEqual(logCount1, 1)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=0"), true, service.creatorRoundDiagnostic ?? "nil")
        // 第三輪：成員重寫記錄、還帶著同一個標記 → canonical 已有它（不是候選）；就算是，模板也不在 preRound。
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-3"))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let logCount2 = try await serverDeletionLog(gateway).count
        XCTAssertEqual(logCount2, 1, "同一筆刪除只記一次")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty)
    }

    // MARK: - 2. 衝突重試不漏記、不重複（F3）

    /// 成員刪了任務、獎勵、等級各一；條件寫入連續衝突 2 次（`build` 跑 3 次）→ 記錄上剛好 3 筆、journal 清空、
    /// 本機三個實體各自停用／刪除、保存 3 次。第二、三次嘗試的候選以較新的 canonical 重算，
    /// `known.journal` 已含第一次寫下的 3 筆 ⇒ 不重複；`preRound` 不重取 ⇒ 不漏記。
    func testConflictRetryRecordsEachDeletionExactlyOnce() async throws {
        let world = try makeWorld()
        let template = addTemplate(to: world, title: "刷牙")
        let reward = addReward(to: world, title: "看卡通")
        let level = addLevel(to: world, name: "小種子")
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, context2 in
            let template2 = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            template2.isActive = false
            template2.updatedAt = Date()
            family2.appendTombstone(id: template2.id, kind: .template)
            let reward2 = try XCTUnwrap(family2.rewards?.first { $0.id == reward.id })
            reward2.isActive = false
            reward2.updatedAt = Date()
            family2.appendTombstone(id: reward2.id, kind: .reward)
            let level2 = try XCTUnwrap(family2.levelDefinitions?.first { $0.id == level.id })
            family2.appendTombstone(id: level2.id, kind: .level)
            context2.delete(level2)
        }
        XCTAssertEqual(memberSnapshot.tombstones?.count, 3)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        await gateway.setConflicts(2)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 3, "兩次衝突 ＋ 一次成功")
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 3, "三筆刪除各記一次，不多不少")
        XCTAssertEqual(Set(log.map(\.kind)), ["template", "reward", "level"])
        XCTAssertEqual(Set(log.map(\.entityId)), [template.id.uuidString, reward.id.uuidString, level.id.uuidString])
        XCTAssertEqual(Set(log.map(\.title)), ["刷牙", "看卡通", "小種子"])
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty, "寫成功後只清一次、清乾淨")
        XCTAssertFalse(template.isActive)
        XCTAssertFalse(reward.isActive)
        XCTAssertFalse((world.family.levelDefinitions ?? []).contains { $0.id == level.id }, "等級硬刪")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=3"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("attempts=3"), true, service.creatorRoundDiagnostic ?? "nil")
    }

    // MARK: - 3. 日誌先於本機改動

    /// journal 寫不進去（目錄的位置被一個檔案佔住）→ 這一輪**不合併、不發布**：模板還活著、一次都沒 save、
    /// 診斷是 `deletion-journal-write-failed`。沒有這一條，「先寫日誌再動本機」只是註解。
    func testJournalWriteFailureSkipsTheMergeAndTheSave() async throws {
        let world = try makeWorld()
        let template = addTemplate(to: world, title: "刷牙")
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .template)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        // 1.17.1 第二輪 L4：vault 先寫、寫不進去也會中止（見下一支）。這裡只讓日誌檔的位置被一個目錄佔住
        // （換名寫入會失敗），vault 目錄照常可寫，測的仍是「日誌寫不進去」這一條。
        let blockedJournal = deletionStore.fileURL(code: code)
        try FileManager.default.createDirectory(at: blockedJournal, withIntermediateDirectories: true)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertTrue(template.isActive, "日誌寫不進去就不合併：模板沒被停用")
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 0, "不發布")
        XCTAssertEqual(service.creatorRoundDiagnostic, "deletion-journal-write-failed")
        XCTAssertEqual(service.syncError, CloudKitSyncService.deletionSafetyWriteFailedMessage, "提示家長")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty)
        let published = try await serverSnapshot(gateway)
        XCTAssertTrue(published.taskTemplates.contains { $0.id == template.id }, "伺服器也沒動")
    }

    /// 1.17.1 第二輪 L4：vault 寫不進去（vault 目錄的位置被一個檔案佔住）→ 和日誌寫不進去同一種處理：
    /// 這一輪不合併、不發布、不記日誌，並提示家長；位置空出來之後下一輪照常偵測、切 vault、發布。
    func testVaultWriteFailureSkipsTheMergeAndTheSaveLikeTheJournal() async throws {
        let world = try makeWorld()
        let template = addTemplate(to: world, title: "刷牙")
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .template)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let vaultSpot = DeletionVault.sibling(of: directory).directory
        try Data("not a directory".utf8).write(to: vaultSpot)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertTrue(template.isActive, "vault 寫不進去就不合併：模板沒被停用")
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 0, "不發布")
        XCTAssertEqual(service.creatorRoundDiagnostic, "deletion-vault-write-failed")
        XCTAssertEqual(service.syncError, CloudKitSyncService.deletionSafetyWriteFailedMessage, "提示家長")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty, "日誌也沒寫（下一輪才會重新偵測）")

        try FileManager.default.removeItem(at: vaultSpot)
        let retried = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(retried)
        XCTAssertNil(service.syncError)
        XCTAssertFalse(template.isActive, "這一輪照常合併")
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1)
        XCTAssertNotNil(log.first?.vaultRef, "vault 補切了")
    }

    /// 合併成功、條件寫入失敗（離線）：本機已經改過（模板停用），journal 還留在檔案裡；下一輪 canonical
    /// 沒有這筆標記 → 候選仍在，但模板已不在 preRound → 不重記；journal 那一筆照樣發布 → 記錄上剛好一筆。
    func testSaveFailureAfterTheMergeKeepsTheJournalUntilTheNextSuccessfulRound() async throws {
        let world = try makeWorld()
        let template = addTemplate(to: world, title: "刷牙")
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .template)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        await gateway.setErrorOnce("saveFamilyRecord", FamilyCloudError(code: .networkUnavailable, message: "offline"))
        let service = makeService(gateway)

        let first = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertFalse(first)
        XCTAssertFalse(template.isActive, "合併已經做了")
        let journal = deletionStore.entries(code: code)
        XCTAssertEqual(journal.count, 1, "寫入失敗：journal 留著（持久檔案）")
        XCTAssertEqual(journal.first?.entityId, template.id.uuidString)
        let logEmpty3 = try await serverDeletionLog(gateway).isEmpty
        XCTAssertTrue(logEmpty3, "伺服器上還沒有")

        let second = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(second)
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1, "journal 的那一筆發布了，而且沒有再記一次")
        XCTAssertEqual(log.first?.entityId, template.id.uuidString)
        XCTAssertEqual(log.first?.title, "刷牙")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=0"), true, service.creatorRoundDiagnostic ?? "nil")
    }

    // MARK: - 4. 兩台建立者裝置

    /// A 台偵測並發布了摘要；B 台（同一個 Apple ID 的另一台）在自己的 journal 裡也有同一筆（例如它的第一次
    /// 嘗試寫檔成功但條件寫入失敗）。B 台的下一輪：記錄上已有同鍵 → planner 以鍵去重 → 記錄仍是一筆、
    /// B 台的 journal 也清掉（它算「已發布」）。P8 的 commit 中斷（clear 之前被殺）走的是同一條路。
    func testTheSameDeletionJournaledOnTwoCreatorDevicesEndsUpAsOneLogEntry() async throws {
        let world = try makeWorld()
        let template = addTemplate(to: world, title: "刷牙")
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .template)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let serviceA = makeService(gateway)
        let uploaded4 = await serviceA.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded4)
        let logA = try await serverDeletionLog(gateway)
        let publishedByA = try XCTUnwrap(logA.first)

        // B 台：自己的目錄、本機也有這個模板（同 Apple ID 鏡射過來的），journal 裡已經有同一筆（別的標題）。
        let worldB = try makeWorld()
        let templateB = addTemplate(to: worldB, title: "刷牙", id: template.id)
        try worldB.context.save()
        let directoryB = directory.appendingPathComponent("deviceB", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryB, withIntermediateDirectories: true)
        let storeB = CreatorDeletionStore(directory: directoryB)
        var duplicate = publishedByA
        duplicate.title = "B 台看到的標題"
        duplicate.publishedAt = nil
        XCTAssertTrue(storeB.record([duplicate], code: code))
        let serviceB = CloudKitSyncService(gateway: gateway, outbox: StarEventOutbox(directory: directoryB),
                                           creatorStore: CreatorSyncStore(directory: directoryB), deletionStore: storeB)

        let uploaded5 = await serviceB.syncAndWait(family: worldB.family, profiles: worldB.profiles, context: worldB.context)
        XCTAssertTrue(uploaded5)

        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1, "同鍵只有一筆")
        XCTAssertEqual(log.first?.title, "刷牙", "記錄上既有的為底")
        XCTAssertEqual(log.first?.publishedAt, publishedByA.publishedAt)
        XCTAssertTrue(storeB.entries(code: code).isEmpty, "B 台的那一筆算已發布 → 清掉")
        XCTAssertFalse(templateB.isActive, "canonical 的標記照樣讓 B 台的模板停用")
        XCTAssertEqual(serviceB.creatorRoundDiagnostic?.contains("deletions=0"), true, serviceB.creatorRoundDiagnostic ?? "nil")
    }

    // MARK: - 5. DecidedDeletions：保留後不重複提示

    /// 成員的標記把小孩 park（記錄上一筆 profile 摘要）→ 家長按［保留］（決定進 decisions、journal 帶決定更新）
    /// → 下一輪發布：摘要的 `decision`＝kept、小孩回到快照 → 成員之後重寫記錄、還帶著同一個標記 →
    /// 不是新刪除（小孩比標記新）→ 成員 2 分鐘後又送一筆較新的標記 → 仍在 5 分鐘容許窗內、視為同一筆決定過的
    /// （P3 快錶情境）→ 記錄上始終只有一筆、沒有新的提示。
    func testKeptChildIsNotRecordedAgainWhenTheMemberResendsTheTombstone() async throws {
        saveTrustedConfig(heldHours: 0)   // 6b：這裡測 park 之後的決定，把 §5.4 的延遲關掉（延遲本身在 HeldChildDeletionTests）
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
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
        let service = makeService(gateway)

        // 第一輪：park ＋ 一筆摘要。
        let uploaded6 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded6)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kid.id))
        var log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1)
        XCTAssertEqual(log.first?.kind, "profile")
        XCTAssertEqual(log.first?.title, "小倢")
        XCTAssertEqual(log.first?.byLabel, "媽媽的 iPhone")
        XCTAssertNil(log.first?.decision)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=1"), true, service.creatorRoundDiagnostic ?? "nil")

        // 家長按［保留］：走產品碼那一條（掛鉤看到檔案存在 → 記決定）。
        try PendingChildDeletionDecision.keep(kid, family: world.family, context: world.context, deletionStore: deletionStore)
        XCTAssertFalse(PendingChildDeletions.ids().contains(kid.id))
        let decided = deletionStore.decided(code: code)
        XCTAssertEqual(decided.count, 1)
        XCTAssertEqual(decided.first?.decision, .kept)
        XCTAssertEqual(decided.first?.entityId, kid.id.uuidString)
        XCTAssertEqual(decided.first?.deletedAt, DeletionKey.wholeSecond(tombstoneAt), "決定時的標記＝成員那一筆")
        XCTAssertEqual(deletionStore.entries(code: code).first?.decision, "kept", "journal 帶著決定更新")

        // 第二輪：成員記錄沒變 → 只解事件；小孩回到快照、標記從 canonical 消失、摘要的 decision 變成 kept。
        let uploaded7 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded7)
        log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1, "決定更新覆蓋既有那一筆，不多一筆")
        XCTAssertEqual(log.first?.decision, "kept")
        XCTAssertEqual(log.first?.title, "小倢")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty)
        let published = try await serverSnapshot(gateway)
        XCTAssertTrue(published.children.contains { $0.id == kid.id }, "保留後小孩重新上傳")
        XCTAssertFalse(published.tombstones?.contains { $0.id == kid.id } ?? false, "標記被丟掉")

        // 第三輪：成員重寫記錄、還帶著同一個（舊的）標記 → 候選，但小孩比標記新 → 不是新刪除、不 park。
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-3"))
        let uploaded8 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded8)
        let logCount9 = try await serverDeletionLog(gateway).count
        XCTAssertEqual(logCount9, 1)
        XCTAssertFalse(PendingChildDeletions.ids().contains(kid.id), "舊標記救不回刪除：小孩活著")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=0"), true, service.creatorRoundDiagnostic ?? "nil")

        // 第四輪：成員送來同一筆標記、時間往上爬了 2 分鐘（快錶重寫，或保留後 5 分鐘內又刪一次）→
        // 照 1.16 語意會再殺掉小孩，但它是決定過的那一筆（5 分鐘容許窗）：偵測器不記、不提示（記錄仍是一筆），
        // 而且 6b 的剝除（`HeldTombstoneFilter.strip`）把它從成員快照拿掉 → 不再 park、小孩活著（P3）。
        let climbed = FamilySnapshotData.TombstoneSnap(id: kid.id, kind: "profile", deletedAt: tombstoneAt.addingTimeInterval(120))
        await gateway.setMemberRecord(memberRecord(snapshot: replacingTombstones(memberSnapshot, with: [climbed]), tag: "tag-4"))
        let uploaded10 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded10)
        log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1, "5 分鐘內的同一筆標記：決定過的，不再記")
        XCTAssertEqual(log.first?.decision, "kept")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertFalse(PendingChildDeletions.ids().contains(kid.id), "已決定的標記被剝除：不再 park（P3）")
        XCTAssertTrue((world.family.profiles ?? []).contains { $0.id == kid.id })
        XCTAssertFalse(world.family.tombstones.contains { $0.id == kid.id })
    }

    /// 家長按［刪除］：決定＝deleted 進 decisions，下一輪摘要的 `decision`＝deleted、小孩已不在 store。
    func testConfirmDeleteRecordsTheDecisionAndTheNextRoundPublishesIt() async throws {
        saveTrustedConfig(heldHours: 0)   // 6b：延遲關掉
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
        let service = makeService(gateway)
        let uploaded11 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded11)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kid.id))

        try PendingChildDeletionDecision.confirmDelete(kid, family: world.family, context: world.context,
                                                       deletionStore: deletionStore)

        XCTAssertFalse(PendingChildDeletions.ids().contains(kid.id))
        XCTAssertFalse((world.family.profiles ?? []).contains { $0.id == kid.id })
        XCTAssertEqual(deletionStore.decided(code: code).first?.decision, .deleted)
        let uploaded12 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded12)
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1)
        XCTAssertEqual(log.first?.decision, "deleted")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty)
        let published = try await serverSnapshot(gateway)
        XCTAssertFalse(published.children.contains { $0.id == kid.id })
        XCTAssertTrue(published.tombstones?.contains { $0.id == kid.id } ?? false)
    }

    // MARK: - 1.17.1 第二輪（H2）：建立者自刪小孩 → 成員［保留］→ 建立者合併

    /// 建立者在自己的裝置刪掉 42 顆的小孩（設定頁 → `PendingChildDeletionDecision.confirmDelete`）→ 成員的兩段式卡片
    /// 按［保留］把他寫回成員記錄 → 建立者合併：小孩復活，**canonical 與本機都是 42 顆**（以前不經 vault／journal，
    /// `extStarsWritten` 不續帶、(g) 中和成 0 → 全家看到 0 顆）。
    func testChildTheCreatorDeletedComesBackWithItsStarsWhenAMemberKeepsIt() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 42
        kid.totalStarsEarned = 50
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let service = makeService(gateway)

        // 第一輪：建立者路線跑起來（`<code>.deletions.json` 從此存在、鏡像記下發布的 42 顆）。
        let first = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(first)
        XCTAssertTrue(deletionStore.exists(code: code))

        // 成員手上那一份（刪除之前），家長在成員裝置按［保留］＝小孩的 updatedAt 晚於建立者的標記。
        let kept = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap((family2.profiles ?? []).first { $0.id == kid.id })
            clone.updatedAt = Date().addingTimeInterval(120)
        }

        // 建立者在設定頁刪小孩：產品碼那一條（SettingsView.deleteChild 呼叫的就是它）。
        try PendingChildDeletionDecision.confirmDelete(kid, family: world.family, context: world.context,
                                                       deletionStore: deletionStore)
        let vault = DeletionVault.sibling(of: directory)
        XCTAssertTrue(vault.childIds(code: code, now: Date()).contains(kid.id), "自刪也切一份 vault")
        XCTAssertEqual(vault.canonicalStars(childIds: [kid.id], code: code)[kid.id]?.currentStars, 42,
                       "vault 記的是這台最近一次發布的 canonical 值")
        XCTAssertEqual(deletionStore.decided(code: code).first?.decision, .deleted, "journal／決定＝deleted")

        // 第二輪：刪除發布出去；`extStarsWritten` 仍帶著他的 42 顆（vault 內 30 天算 parked）。
        let second = await service.syncAndWait(family: world.family, profiles: world.family.profiles ?? [],
                                               context: world.context)
        XCTAssertTrue(second)
        let afterDelete = try await serverSnapshot(gateway)
        XCTAssertFalse(afterDelete.children.contains { $0.id == kid.id })
        let carried = try await serverStarsWritten(gateway)
        XCTAssertEqual(carried[kid.id]?.currentStars, 42, "基準暫存續帶")
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.first?.decision, "deleted")

        // 成員按［保留］寫回 → 第三輪：小孩復活、42 顆。
        await gateway.setMemberRecord(memberRecord(snapshot: kept, tag: "tag-kept"))
        let third = await service.syncAndWait(family: world.family, profiles: world.family.profiles ?? [],
                                              context: world.context)
        XCTAssertTrue(third)
        let published = try await serverSnapshot(gateway)
        let back = try XCTUnwrap(published.children.first { $0.id == kid.id }, "成員保留 → 小孩復活")
        XCTAssertEqual(back.currentStars, 42, "不是 0")
        XCTAssertEqual(back.totalStarsEarned, 50)
        let local = try XCTUnwrap((world.family.profiles ?? []).first { $0.id == kid.id })
        XCTAssertEqual(local.currentStars, 42, "建立者本機也是 42")
        XCTAssertEqual(local.totalStarsEarned, 50)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("unexplained=0"), true, service.creatorRoundDiagnostic ?? "nil")
    }

    /// 接線：設定頁刪小孩走 `confirmDelete`（vault＋journal），不再自己 tombstone＋硬刪。
    func testSettingsDeleteChildGoesThroughTheVaultAndJournal() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let settings = try String(contentsOf: root.appendingPathComponent("KidHabitTracker/Views/Parent/SettingsView.swift"),
                                  encoding: .utf8)
        let start = try XCTUnwrap(settings.range(of: "private func deleteChild(_ child: UserProfile) {"))
        let end = try XCTUnwrap(settings.range(of: "\n    }\n", range: start.upperBound..<settings.endIndex))
        let body = String(settings[start.upperBound..<end.lowerBound])
        XCTAssertTrue(body.contains("PendingChildDeletionDecision.confirmDelete(child, family: family, context: modelContext)"))
        XCTAssertFalse(body.contains("modelContext.delete(child)"), "不再自己硬刪（繞過 vault／journal）")
    }

    // MARK: - 實測前必修 B：vault 那台的名字

    /// 刪除摘要（`_world` 可讀）與 vault 檔的 `vaultDeviceName` 只寫建立者在「這台裝置的名稱」自己取的名字：
    /// 沒取＝不寫（nil，讀的那台顯示「另一台家長裝置」）——**不再寫 `UIDevice.name`**（iOS 16 起沒有 entitlement
    /// 只回「iPhone」）。取了之後，之後偵測到的刪除帶這個名字（前後空白修掉）；之前那一筆不變（名字在偵測那一刻
    /// 寫進摘要，設定頁的說明照實寫「之後的刪除紀錄」）。
    func testVaultDeviceNameIsOnlyTheNameThisDeviceWasGiven() async throws {
        let world = try makeWorld()
        let template = addTemplate(to: world, title: "刷牙")
        let reward = addReward(to: world, title: "看卡通")
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let vault = DeletionVault.sibling(of: directory)
        let service = makeService(gateway)

        // 第一輪：這台沒取名，成員刪了任務。
        XCTAssertNil(CreatorDeviceLabel.stored(code: code))
        let deletesTemplate = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .template)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: deletesTemplate, tag: "tag-1"))
        let round1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round1)
        let log1 = try await serverDeletionLog(gateway)
        let first = try XCTUnwrap(log1.first { $0.entityId == template.id.uuidString })
        XCTAssertNotNil(first.vaultRef, "vault 照樣存在這台")
        XCTAssertNil(first.vaultDeviceName, "沒取名＝不寫任何名字（不寫真實裝置名）")
        let firstFile = try XCTUnwrap(vault.latestEntry(kind: "template", entityId: template.id.uuidString, code: code))
        let firstVault = try XCTUnwrap(vault.load(fileName: firstFile.fileName, code: code))
        XCTAssertNil(firstVault.vaultDeviceName, "vault 檔也不寫")

        // 取名之後，成員又刪了獎勵：新的那一筆帶名字（修掉空白），之前那一筆不變。
        CreatorDeviceLabel.set("  爸爸的 iPad  ", code: code)
        let deletesReward = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.rewards?.first { $0.id == reward.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .reward)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: deletesReward, tag: "tag-2"))
        let round2 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round2)
        let log2 = try await serverDeletionLog(gateway)
        XCTAssertEqual(log2.count, 2)
        let second = try XCTUnwrap(log2.first { $0.entityId == reward.id.uuidString })
        XCTAssertNotNil(second.vaultRef)
        XCTAssertEqual(second.vaultDeviceName, "爸爸的 iPad", "之後偵測到的刪除帶這台取的名字")
        let secondFile = try XCTUnwrap(vault.latestEntry(kind: "reward", entityId: reward.id.uuidString, code: code))
        XCTAssertEqual(vault.load(fileName: secondFile.fileName, code: code)?.vaultDeviceName, "爸爸的 iPad")
        XCTAssertNil(log2.first { $0.entityId == template.id.uuidString }?.vaultDeviceName,
                     "之前那一筆不變（名字在偵測那一刻寫進摘要）")

        // 別台（同 Apple ID）看到的：有名字講名字、沒名字講「另一台家長裝置」，一律不顯示識別碼。
        let rows = RecentDeletionRows.build(RecentDeletionRows.Input(published: log2, device: "ANOTHER-DEVICE",
                                                                     now: Date()))
        XCTAssertEqual(rows.first { $0.entry.entityId == reward.id.uuidString }?.state,
                       .onAnotherDevice(name: "爸爸的 iPad"))
        XCTAssertEqual(rows.first { $0.entry.entityId == template.id.uuidString }?.state,
                       .onAnotherDevice(name: nil))
    }

    /// 兩段式卡片的［刪除］掛鉤替這台**新建** vault 檔（park 來自別台、這台沒偵測過）：檔案與補的那一筆摘要都帶
    /// 這台現在的名字；之後改名再按（重寫同一個檔）沿用檔案原本的名字（和記錄上那一筆摘要一致）；沒取名的新建檔
    /// 與摘要都不帶名字。三種情況都不寫真實裝置名。
    func testConfirmDeleteVaultCarriesThisDevicesChosenName() throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let sibling = UserProfile(family: world.family, name: "沛沛", role: .child, avatarName: "figure.child")
        world.context.insert(sibling)
        try world.context.save()
        let vault = DeletionVault.sibling(of: directory)
        XCTAssertTrue(deletionStore.record([], code: code), "建立者路線跑過（檔案存在）才會動")
        let tombstoneAt = Date().addingTimeInterval(-600)

        CreatorDeviceLabel.set("爸爸的 iPad", code: code)
        CreatorDeletionHooks.vaultChildBeforeConfirmedDelete(kid, family: world.family, tombstoneAt: tombstoneAt,
                                                            store: deletionStore)
        let file = try XCTUnwrap(vault.latestEntry(kind: "profile", entityId: kid.id.uuidString, code: code))
        XCTAssertEqual(vault.load(fileName: file.fileName, code: code)?.vaultDeviceName, "爸爸的 iPad")
        let journal = try XCTUnwrap(deletionStore.entries(code: code).first { $0.entityId == kid.id.uuidString })
        XCTAssertEqual(journal.vaultRef, DeletionVault.ref(device: CloudKitSyncService.localDeviceIdentifier,
                                                           fileName: file.fileName))
        XCTAssertEqual(journal.vaultDeviceName, "爸爸的 iPad", "補的那一筆摘要也帶名字")

        // 改名之後再按一次（重寫同一個檔）：沿用檔案原本的名字，不多補摘要。
        CreatorDeviceLabel.set("客廳的 iPad", code: code)
        CreatorDeletionHooks.vaultChildBeforeConfirmedDelete(kid, family: world.family, tombstoneAt: tombstoneAt,
                                                            store: deletionStore)
        XCTAssertEqual(vault.entries(code: code).filter { $0.entityId == kid.id.uuidString }.map(\.fileName),
                       [file.fileName], "同一個檔（vaultRef 不變）")
        XCTAssertEqual(vault.load(fileName: file.fileName, code: code)?.vaultDeviceName, "爸爸的 iPad",
                       "重寫沿用原本的名字（和記錄上那一筆一致）")
        XCTAssertEqual(deletionStore.entries(code: code).filter { $0.entityId == kid.id.uuidString }.count, 1)

        // 沒取名：新建的檔與摘要都不帶名字。
        CreatorDeviceLabel.set(nil, code: code)
        CreatorDeletionHooks.vaultChildBeforeConfirmedDelete(sibling, family: world.family, tombstoneAt: tombstoneAt,
                                                            store: deletionStore)
        let unnamed = try XCTUnwrap(vault.latestEntry(kind: "profile", entityId: sibling.id.uuidString, code: code))
        XCTAssertNil(vault.load(fileName: unnamed.fileName, code: code)?.vaultDeviceName)
        let unnamedJournal = try XCTUnwrap(deletionStore.entries(code: code).first { $0.entityId == sibling.id.uuidString })
        XCTAssertNotNil(unnamedJournal.vaultRef)
        XCTAssertNil(unnamedJournal.vaultDeviceName, "沒取名＝不寫（不寫真實裝置名）")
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

    /// 時鐘固定在過去：成員「現在」寫的標記一定比它新 → 合併判死、偵測器也記。
    @discardableResult
    private func addTemplate(to world: World, title: String, id: UUID? = nil) -> TaskTemplate {
        let template = TaskTemplate(family: world.family, title: title, iconName: "tooth",
                                    category: .hygiene, difficulty: .easy)
        if let id { template.id = id }
        template.updatedAt = canonicalClock
        world.context.insert(template)
        return template
    }

    @discardableResult
    private func addReward(to world: World, title: String) -> Reward {
        let reward = Reward(family: world.family, title: title, iconName: "tv", cost: 5, tier: .small)
        reward.updatedAt = canonicalClock
        world.context.insert(reward)
        return reward
    }

    @discardableResult
    private func addLevel(to world: World, name: String) -> LevelDefinition {
        let level = LevelDefinition(family: world.family, order: 1, name: name, requiredStars: 0, iconName: "leaf")
        level.updatedAt = canonicalClock
        world.context.insert(level)
        return level
    }

    private func makeService(_ gateway: FakeFamilyCloudGateway) -> CloudKitSyncService {
        CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store, deletionStore: deletionStore)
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

    /// 建立者路線的完整前提（同 `CreatorRouteTests.seedCreatorFamily`）。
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

    /// 驗證通過、新鮮、和記錄上的 extSyncState 一致（on、generation 1）的 AppConfig，只換 §5.4 的延遲時數。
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

    private func memberRecord(snapshot: FamilySnapshotData? = nil, tag: String = "tag-1") -> MemberRecordDTO {
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = member
        record.memberId = member
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.schemaV = MemberRecordPlanner.schemaVersion
        record.dataJSON = snapshot.flatMap { try? MemberSnapshotCodec.payload($0) }
        record.recordChangeTag = tag
        record.modificationDate = Date()
        record.updatedAt = Date()
        return record
    }

    /// 成員手上那份家庭資料：把建立者的快照合併進第二個 store（id 相同），再依 `mutate` 改動，匯出成成員記錄的 dataJSON。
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

    /// 同一份成員快照、只換標記（`FamilySnapshotData` 的欄位是 `let`，只能重建）。
    private func replacingTombstones(_ snapshot: FamilySnapshotData,
                                     with tombstones: [FamilySnapshotData.TombstoneSnap]) -> FamilySnapshotData {
        FamilySnapshotData(
            version: snapshot.version, exportedAt: snapshot.exportedAt, familyName: snapshot.familyName,
            levelDefinitions: snapshot.levelDefinitions, taskTemplates: snapshot.taskTemplates,
            rewards: snapshot.rewards, children: snapshot.children,
            tombstones: tombstones, instances: snapshot.instances, redemptions: snapshot.redemptions,
            achievements: snapshot.achievements, penalties: snapshot.penalties,
            penaltyCapEnabled: snapshot.penaltyCapEnabled, penaltyCap: snapshot.penaltyCap,
            penaltySettingsUpdatedAt: snapshot.penaltySettingsUpdatedAt,
            travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil, travelOwnerRecordName: nil)
    }

    // MARK: - 讀伺服器上的結果

    private func serverSnapshot(_ gateway: FakeFamilyCloudGateway) async throws -> FamilySnapshotData {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        return try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
    }

    /// 記錄上的 `extStarsWritten`（基準暫存）。
    private func serverStarsWritten(_ gateway: FakeFamilyCloudGateway) async throws -> [UUID: StarsWrittenEntry] {
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        return FamilyRecordExtras.decode(from: record).extras.starsWritten
    }

    /// 記錄上的 `extDeletionLogJSON`。
    private func serverDeletionLog(_ gateway: FakeFamilyCloudGateway) async throws -> [DeletionLogEntry] {
        let fields = await gateway.fields(of: familyName)
        guard let data = fields[FamilyRecordExtras.Key.deletionLog]?.dataValue else { return [] }
        return try JSONDecoder.snapshotDecoder.decode([DeletionLogEntry].self, from: data)
    }
}
