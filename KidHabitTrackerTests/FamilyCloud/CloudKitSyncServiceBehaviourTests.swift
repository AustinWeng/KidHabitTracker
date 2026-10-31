import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 3 個 PR：**第一批真的跑得動的行為測試**（規格 §12 第 3 列的驗收項目）。
///
/// 1.16 的 `CloudKitSyncService` 直接持有 `private lazy` 的 container／publicDB，
/// 所有同步相關測試只能比對原始碼文字（規格 M9／IM-8）。gateway 抽象之後，這個檔案
/// 第一次用 `CloudKitSyncService(gateway:)` 把**真的那條 read-merge-write** 跑完，
/// 斷言的是對外行為（呼叫序列、寫上去的欄位、旗標、使用者看到的文案），不是原始碼長相。
///
/// 兩個前提：
/// 1. 測試機沒有登入 iCloud，所以 `ICloudSignInTestOverride.forced = true`
///    （DEBUG-only 的縫，預設 nil＝沿用 1.16 判斷）。不覆寫的話 `syncAndWait` 的
///    第一道守門就返回，一行同步邏輯都跑不到。
/// 2. `FakeFamilyCloudGateway` 模擬「只疊加傳進來的 key」與 change tag 條件寫入，
///    這樣「舊版寫回不會清掉新欄位」才測得出來（SYNC_PR3_DESIGN.md §2.2、§7.1 第一名）。
@MainActor
final class CloudKitSyncServiceBehaviourTests: XCTestCase {

    private let code = "TESTCODE01"
    private var familyName: String { "family-\(code)" }
    private var tombstoneName: String { "family-\(code)-tombstone" }

    /// 這幾個 key 是全域的（UserDefaults.standard），每支測試前後都要復原，
    /// 否則會污染同一個模擬器上的其他測試。
    private var savedDefaults: [String: Any?] = [:]
    private var touchedKeys: [String] {
        ["familyCode",
         FamilyCreatorPin.key(for: code),
         FamilyDeletedNotice.key,
         TravelShareSettings.iCloudSyncKey,
         DeviceLocalWipe.iCloudOffNoticeKey,
         AppConfigCache.defaultsKey,
         DebugSwitchOverride.defaultsKey,
         // 1.17 §3.5：跨家庭保留的清理佇列。這裡清掉只是避免別支測試留下的項目
         // 讓 performSync 多打一次 deleteRecord（正式路徑上它本來就幾乎永遠是空的）。
         PendingMemberRecordCleanup.key,
         // PR7 §4.8 出處與［加進家庭］安全閘（同代碼的其他測試類別會寫）。
         SelfWrittenStars.key(code: code),
         StarSiblingWriters.key(code: code),
         // PR7 驗收 UI 接線：成員狀態卡的兩個一次性提示（被略過、過期）。
         SkippedStarEventsNotice.key(code: code),
         SeenExpiredStarEvents.key(code: code)]
    }

    /// `@MainActor` 的測試類別要用 async 版的 setUp／tearDown：同步版在 XCTestCase 上是
    /// nonisolated，Swift 6 下碰 `savedDefaults`／`touchedKeys` 會出 actor 隔離警告。
    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = Dictionary(uniqueKeysWithValues: touchedKeys.map { ($0, defaults.object(forKey: $0)) })
        for key in touchedKeys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        ICloudSignInTestOverride.forced = true
    }

    override func tearDown() async throws {
        ICloudSignInTestOverride.forced = nil
        let defaults = UserDefaults.standard
        for (key, value) in savedDefaults {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        savedDefaults = [:]
    }

    // MARK: - 1. 呼叫序列與「只寫四個欄位」

    /// 1.16 的一輪同步是：讀刪除標記 → 讀 family-<code> → 條件寫入。
    /// 寫上去的 key 必須剛好是 1.16 的那四個，而且 `base` 一定是這一輪讀回來的那一筆。
    func testSyncReadsTombstoneThenFamilyThenSavesExactlyTheFourKeys() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world))
        let readBack = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.reset()

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "saveFamilyRecord"],
                       "1.16 的序列：刪除標記 → 家庭記錄 → 條件寫入")
        let fetched = await gateway.fetchedNames
        XCTAssertEqual(fetched, [tombstoneName, familyName])

        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertFalse(write.overwrite, "快照上傳絕不能走強制覆寫")
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName"])
        XCTAssertEqual(write.fields["familyCode"], .string(code))

        // token 每次 fetch 都不一樣（正式 gateway 與 Fake 一致），所以比對的是
        // 「這個 token 指向哪一版」——必須是同步這一輪讀到的那一版。
        let bases = await gateway.saveBaseTokens
        XCTAssertEqual(bases.count, 1)
        let baseTag = await gateway.changeTag(forToken: try XCTUnwrap(bases[0]))
        XCTAssertEqual(baseTag, readBack.recordChangeTag,
                       "條件寫入必須帶這一輪讀回來的那一筆（§7.1 第一名：不然新欄位會被清掉）")
        XCTAssertNil(service.syncError)
        XCTAssertNotNil(service.lastSyncTime)
    }

    /// §7.1 第一名，**直接對著服務驗**：伺服器上有這一版不認得的欄位（1.17 的 ext*），
    /// 一輪同步之後那些欄位必須原封不動還在。條件寫入若改成「用 DTO 重建記錄再存」，
    /// 這支測試是唯一會紅的。
    func testSyncKeepsServerFieldsThisVersionDoesNotKnow() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        var seeded = try snapshotFields(of: world)
        seeded["extEpoch"] = .string("epoch-from-a-newer-app")
        seeded["extSyncState"] = .int64(2)
        await gateway.seedFamilyRecord(name: familyName, fields: seeded)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let after = await gateway.fields(of: familyName)
        XCTAssertEqual(after["extEpoch"], .string("epoch-from-a-newer-app"))
        XCTAssertEqual(after["extSyncState"], .int64(2))
    }

    // MARK: - 2. 條件寫入的衝突重試（maxConflictRetries == 2）

    func testTwoConflictsStillUpload() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let fields = try snapshotFields(of: world)
        await gateway.seedFamilyRecord(name: familyName, fields: fields)
        await gateway.setConflicts(2, serverFields: fields)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded, "衝突兩次還在重試上限內")
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 3, "兩次衝突 ＋ 一次成功")
        XCTAssertNil(service.syncError)
    }

    func testThirdConflictGivesUpAndReportsTheError() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let fields = try snapshotFields(of: world)
        await gateway.seedFamilyRecord(name: familyName, fields: fields)
        await gateway.setConflicts(3, serverFields: fields)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 3, "上限 2 次重試：第 3 次衝突就往外丟，不再打第 4 次")
        XCTAssertEqual(service.syncError?.hasPrefix("同步失敗："), true, service.syncError ?? "nil")
    }

    // MARK: - 3. 成員寫回被拒＝狀態，不是錯誤（1.17 第 2 個 PR 的行為，不可以退化）

    func testMemberUploadRejectionIsAStateNotAnError() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world))
        await gateway.setMe("_member_A")
        FamilyCreatorPin.pinIfAbsent("_creator_A", code: code)   // 這台不是建立者
        await gateway.rejectWrites(with: .permissionFailure)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertTrue(service.memberUploadNotAllowed, "設定頁要顯示中性說明")
        XCTAssertNil(service.syncError, "不可以出現紅字（3d55e5b 剛修好的行為）")
        XCTAssertNotNil(service.lastDownloadSyncTime, "下載與合併已經做完了")
    }

    /// §7.1 第二名：CloudKit 把單筆錯誤包在 partialFailure 裡時，`effectiveCode`
    /// 才是該用的那個 code。gateway 把兩個 code 都帶出來，所以包不包結果一樣。
    func testMemberUploadRejectionSurvivesPartialFailureWrapping() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world))
        await gateway.setMe("_member_A")
        FamilyCreatorPin.pinIfAbsent("_creator_A", code: code)
        await gateway.rejectWrites(with: .permissionFailure, wrappedInPartialFailure: true)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertTrue(service.memberUploadNotAllowed, "partialFailure 包起來也要判得出來")
        XCTAssertNil(service.syncError)
    }

    /// 反面：同一個 Apple ID（＝釘住的建立者）拿到 serverRejectedRequest 不是成員被拒，
    /// 要走 1.16 的「雲端服務設定中」文案。
    func testCreatorSeesTheSchemaNotDeployedMessage() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world))
        await gateway.setMe("_creator_A")
        FamilyCreatorPin.pinIfAbsent("_creator_A", code: code)   // 這台就是建立者
        await gateway.rejectWrites(with: .serverRejectedRequest)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertFalse(service.memberUploadNotAllowed)
        XCTAssertEqual(service.syncError, "雲端服務設定中，請稍後再試或聯絡開發者")
    }

    // MARK: - 4. unknownItem：可以重建與不可以重建

    func testMissingRecordIsCreatedAndPinsThisDeviceAsCreator() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()   // 什麼都沒種：family 與 tombstone 都不在
        await gateway.setMe("_this_device")

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let bases = await gateway.saveBaseTokens
        XCTAssertEqual(bases, [nil], "記錄不在＝新建，base 必須是 nil")
        XCTAssertEqual(FamilyCreatorPin.pinned(code: code), "_this_device",
                       "這台建立了 family-<code>，要釘住自己")
        let exists = await gateway.exists(familyName)
        XCTAssertTrue(exists)
    }

    /// 別人建的家庭，記錄暫時讀不到（被刪掉／CloudKit 還沒一致）：**什麼都不能寫**，
    /// 否則這台會用自己的資料重建別人的家庭（9/19 事故的形狀）。
    func testMissingRecordIsNotRecreatedByANonCreatorDevice() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe("_member_A")
        FamilyCreatorPin.pinIfAbsent("_creator_A", code: code)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        let writes = await gateway.savedFields
        XCTAssertTrue(writes.isEmpty, "一個位元組都不可以寫上去")
        XCTAssertEqual(service.syncError,
                       "暫時找不到家庭的雲端資料，已暫停上傳。建立家庭的裝置開啟點點任務後就會恢復。")
    }

    // MARK: - 5. 錯誤原文原封不動傳到設定頁

    /// `FamilyCloudError` 是 `LocalizedError`，`localizedDescription` 就是原始錯誤的原文，
    /// 所以 `catch { syncError = "同步失敗：\(error.localizedDescription)" }` 的文案和 1.16 一致。
    func testCloudErrorTextReachesTheSettingsScreenUnchanged() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.goOffline(message: "The Internet connection appears to be offline.")

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertEqual(service.syncError, "同步失敗：The Internet connection appears to be offline.")
    }

    // MARK: - 6. 版本閘門與 @MainActor 重入（F15）

    /// 比本版新的快照：不套用、也不覆寫（覆寫會毀掉這版看不懂的欄位）。
    func testNewerSnapshotBlocksTheUploadEntirely() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let fromTheFuture = Data(#"{"version":99,"familyName":"未來"}"#.utf8)
        await gateway.seedFamilyRecord(name: familyName, fields: ["dataJSON": .data(fromTheFuture)])

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertTrue(service.syncBlockedNeedsUpgrade)
        let writes = await gateway.savedFields
        XCTAssertTrue(writes.isEmpty, "不可以用舊格式覆寫新版寫的資料")
        let stored = await gateway.fields(of: familyName)
        XCTAssertEqual(stored["dataJSON"], .data(fromTheFuture))
    }

    /// F15：`performSync` 的每個 await 期間 MainActor 都可能重入——離開家庭／清除這台
    /// 會先清掉 familyCode。讀回來之後才發現代碼換了，就**不可以**再寫上去。
    func testFamilyCodeClearedMidRoundNeverUploads() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world))
        await gateway.setDelay(.milliseconds(300))   // 第一次寫入最早也要 600 ms 之後

        let service = CloudKitSyncService(gateway: gateway)
        let running = Task { @MainActor in
            await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        }
        try await Task.sleep(for: .milliseconds(100))
        UserDefaults.standard.removeObject(forKey: "familyCode")   // ← 離開家庭／清除這台
        let uploaded = await running.value

        XCTAssertFalse(uploaded)
        let writes = await gateway.savedFields
        XCTAssertTrue(writes.isEmpty, "代碼已經換掉，這一輪不可以再上傳")
        let fetched = await gateway.fetchedNames
        XCTAssertFalse(fetched.isEmpty, "前提：真的已經進到同步流程（不是第一道守門就返回）")
    }

    // MARK: - 8. 開關關閉時和 1.16 等價（1.17 第 3 個 PR 的鐵則）

    /// 雲端已經說「開」了：family-<code> 上有 `extSyncState.on = true`，公開庫上也有一筆
    /// `memberSyncEnabled = 1` 的 AppConfig。
    ///
    /// **第 5 個 PR 改了這支測試的斷言，語意如下**（第 3 個 PR 的版本斷言「一字不差走 1.16」，
    /// 因為那時候刻意不分流）：開關真的開了之後，這台走成員路線——**不再寫 family-<code>**。
    /// 這裡的建立者還沒寫名單（沒有 extRosterJSON），所以連成員記錄都不寫（§3.1 步驟 2）。
    /// 原本那三個真正的保證一條都沒放掉：同步路徑不多讀一次 AppConfig、寫入序列不多一次寫、
    /// 伺服器上的 ext* 原封不動。
    func testCloudSayingOnMovesThisDeviceOntoTheMemberRoute() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        var seeded = try snapshotFields(of: world)
        let state = ExtSyncState(on: true, generation: 1, decidedAt: Date(timeIntervalSince1970: 1_700_000_000))
        seeded[FamilyRecordExtras.Key.syncState] = .data(try JSONEncoder.snapshotEncoder.encode(state))
        seeded[FamilyRecordExtras.Key.epoch] = .string("EPOCH-FROM-THE-CREATOR")
        await gateway.seedFamilyRecord(name: familyName, fields: seeded)
        await gateway.setAppConfig(AppConfigDTO(
            memberSyncEnabled: true, generation: 1, minBuild: 0, heldChildDeletionHours: 24,
            note: nil, updatedAt: Date(),
            creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
            lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName
        ))
        // 1.17.1 第二輪 F14：本機一次都沒讀完過 AppConfig 時，同步路徑會在閘門前補讀一次（MemberRouteTests 的 F14 兩支）。
        // 這裡照冷啟動已經讀過（快取在）的常態：同步路徑本身仍然不讀。
        AppConfigCache(config: nil, verdict: AppConfigSwitch.Verdict.unverifiable.storageValue,
                       fetchedAt: Date()).save(to: .standard)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded, "F12：成員路線一律回 false")
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "currentUserRecordName"],
                       "同步路徑仍然不多讀一次 AppConfig；只多問一次這台的 Apple ID")
        let writes = await gateway.savedFields
        XCTAssertTrue(writes.isEmpty, "成員不寫 family-<code>")
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 0, "建立者還沒寫名單，連成員記錄都不寫（§3.1 步驟 2）")
        XCTAssertTrue(service.memberWaitingForCreatorUpgrade)
        let after = await gateway.fields(of: familyName)
        XCTAssertEqual(after[FamilyRecordExtras.Key.epoch], .string("EPOCH-FROM-THE-CREATOR"),
                       "別人的 ext* 原封不動")
        XCTAssertEqual(after[FamilyRecordExtras.Key.syncState], seeded[FamilyRecordExtras.Key.syncState])
        XCTAssertNil(service.syncError)
        XCTAssertFalse(service.memberUploadNotAllowed)
    }

    /// 本機快取裡有一份「驗證通過而且新鮮」的 AppConfig，`effectiveOn` 因此為真。
    ///
    /// **第 5 個 PR 改了這支測試的斷言**（第 3 個 PR 斷言「讀寫序列一個字都不變」）：
    /// 現在會分流，但真正要釘住的那一條沒變——`effectiveOn` 為真**不會讓同步路徑多讀一次
    /// AppConfig**（開關值只從本機快取讀，§5.5）。多出來的唯一一個呼叫是身分解析。
    func testAVerifiedFreshSwitchAddsNoCloudReadBeyondIdentity() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        var seeded = try snapshotFields(of: world)
        let state = ExtSyncState(on: true, generation: 1, decidedAt: Date(timeIntervalSince1970: 1_700_000_000))
        seeded[FamilyRecordExtras.Key.syncState] = .data(try JSONEncoder.snapshotEncoder.encode(state))
        await gateway.seedFamilyRecord(name: familyName, fields: seeded)
        AppConfigCache(
            config: AppConfigDTO(memberSyncEnabled: true, generation: 1, minBuild: 0,
                                 heldChildDeletionHours: 24, note: nil, updatedAt: Date(),
                                 creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                                 lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName),
            verdict: "trusted", fetchedAt: Date(), lastKnownMinBuild: 0, lastKnownGeneration: 1
        ).save(to: .standard)

        let service = CloudKitSyncService(gateway: gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "currentUserRecordName"])
        let configReads = await gateway.callCount("fetchAppConfig")
        XCTAssertEqual(configReads, 0, "開關值只從本機快取讀，同步路徑不碰 AppConfig")
        let writes = await gateway.savedFields
        XCTAssertTrue(writes.isEmpty)
    }

    /// 開關關閉時完全不走新路徑：不寫成員記錄、不查詢成員、不碰 AppConfig、不碰私有庫，
    /// 本機也不留建立者路線的檔案（`<code>.creator.json`、`<code>.deletions.json`）。
    func testSwitchOffNeverTouchesAnyOfTheNewRecordTypes() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BehaviourTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let service = CloudKitSyncService(gateway: gateway, outbox: StarEventOutbox(directory: directory))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        for method in ["fetchAppConfig", "saveMemberRecord", "fetchMemberRecords",
                       "queryMemberRecords", "deletePrivateMirrorZone", "saveOverwritingFamilyRecord",
                       "deleteRecord", "currentUserRecordName"] {
            let count = await gateway.callCount(method)
            XCTAssertEqual(count, 0, "開關關閉時不該呼叫 \(method)")
        }
        XCTAssertFalse(CreatorDeletionStore(directory: directory).exists(code: code),
                       "開關關閉跑完一輪：<code>.deletions.json 不存在（6b 鐵則）")
        XCTAssertFalse(FileManager.default.fileExists(atPath: DeletionVault.sibling(of: directory).directory.path),
                       "開關關閉跑完一輪：DeletionVault/ 連目錄都不存在（6b 鐵則）")
        XCTAssertFalse(FileManager.default.fileExists(atPath: CreatorSyncStore(directory: directory).fileURL(code: code).path),
                       "開關關閉跑完一輪：<code>.creator.json 不存在")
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

    /// 伺服器上那一筆 `family-<code>` 該長的樣子：dataJSON 必須是真的解得開的快照，
    /// 否則 `performSync` 會停在「雲端資料無法解析」而不是走完 merge → save。
    private func snapshotFields(of world: World) throws -> [String: FamilyFieldValue] {
        let snapshot = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        return [
            "familyCode": .string(code),
            "dataJSON": .data(try JSONEncoder.snapshotEncoder.encode(snapshot)),
            "updatedAt": .date(Date(timeIntervalSince1970: 1_700_000_000)),
            "deviceName": .string("_seeded_device")
        ]
    }
}
