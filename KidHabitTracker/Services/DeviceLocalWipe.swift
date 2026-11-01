import Foundation

// MARK: - 1.16 家庭刪除修正 R3：只清這台裝置、又不讓刪除經 iCloud 鏡射傳到別台
//
// 問題：主 store 以 `.automatic` 鏡射到使用者的 iCloud 私有庫。同一個 Apple ID 的兩台
// 裝置共用同一個私有庫——在這台用 modelContext.delete + save 清資料，
// NSPersistentCloudKitContainer 會從 persistent history 把這些刪除匯出，另一台（可能
// 正是建立家庭的那台）跟著被清空。先把 iCloud 同步關掉再刪也不行：刪除仍記在這個
// store 的 persistent history，之後重新開啟同步時鏡射會從上次匯出的位置接著匯出。
//
// 做法（比照 LegacyTravelMigration 在容器工廠前的偵測）：
//
//   設定頁確認「離開／只清除這台」且 Apple ID 關係＝同一個或無法確認
//     │  arm()：iCloudSyncEnabled=false、清家庭代碼與角色、記 pending 旗標
//     │        ——這次 process **不刪任何一列**，ContentView 換成「請重新開啟」畫面，
//     │          擋掉回前景產生任務／同步／旅行引擎等所有寫入
//     ▼
//   下次啟動：KidHabitTrackerApp 容器工廠第一步 performIfPending()
//     │  在任何 NSPersistentStoreCoordinator 打開檔案之前，用 FileManager 刪掉
//     │  KidHabitTracker.store(-wal／-shm／.KidHabitTracker_SUPPORT)、Travel.store 同組、
//     │  ckAssetFiles —— persistent history 與 ANSCK* 鏡射 metadata 一起消失
//     ▼
//   工廠讀到 iCloudSyncEnabled=false → 主 store 以 `.none` 開一個全新的空檔 → Onboarding
//
// 為什麼不會匯出刪除：鏡射只匯出「store 裡 persistent history 記到的變更」。檔案在沒有
// 任何 coordinator 載入時被移除，沒有 NSManagedObjectContext 刪除、沒有 history
// transaction；新 store 以 .none 開、沒有鏡射 delegate。之後就算使用者再打開 iCloud
// 同步，新 store 的鏡射只會做初次匯入／匯出現有物件，舊資料的刪除不在它的 history 裡。
// 這次 process 裡原本開著的鏡射容器在 arm 之後沒有任何本機刪除可匯出。
//
// 限制（spec §R3 已記錄）：arm 之後、重新開啟之前，正在跑的一輪家庭同步仍可能把雲端
// 快照 merge 進本機（新增／更新，外加雲端 tombstone 帶來、其他裝置本來就會套用的
// 刪除）；它不會上傳（sync 的 race guard 比對家庭代碼），也不會產生這台自己的刪除。
enum DeviceLocalWipe {

    /// 已確認清除、等下次啟動在容器建立前刪檔。
    static let pendingKey = "deviceLocalWipePending"
    /// 上次刪檔失敗的原因（重新開啟畫面顯示；成功後清掉）。
    static let lastErrorKey = "deviceLocalWipeLastError"
    /// 因為離開家庭而關掉 iCloud 同步：設定頁 iCloud 區塊顯示原因；使用者自己重新
    /// 打開同步時清掉。
    static let iCloudOffNoticeKey = "iCloudSyncOffAfterLeavingFamily"

    private static let familyCodeKey = "familyCode"

    enum Outcome: Equatable, Sendable {
        case notPending
        /// 刪掉的檔案／資料夾數（0＝本來就沒有檔案，例如從沒建立過 store）。
        case wiped(removedItems: Int)
        /// 有檔案刪不掉：旗標保留，下次啟動再試。
        case failed(String)
    }

    static func isPending(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: pendingKey)
    }

    static func lastError(in defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: lastErrorKey)
    }

    /// App 啟動要不要檢查：單元測試（測試自己用暫存目錄與獨立 UserDefaults 跑）與
    /// `-initializeCloudKitSchema` 鉤子不跑。
    static var isEnabledForThisProcess: Bool {
        if ProcessInfo.processInfo.arguments.contains("-initializeCloudKitSchema") { return false }
        return !TravelShareEnvironment.isRunningUnitTests
    }

    /// 同 Apple ID（或無法確認）的「離開／只清除這台」：只改 UserDefaults，不碰 store。
    /// 呼叫端另外處理通知、PIN 鎖定狀態、快取與旅行引擎 state（都不是 store 內的資料）。
    static func arm(in defaults: UserDefaults = .standard) {
        // 先關同步：就算 app 在這幾行之間被殺，下次啟動也不會再以 .automatic 開舊檔。
        defaults.set(false, forKey: TravelShareSettings.iCloudSyncKey)
        defaults.set(true, forKey: iCloudOffNoticeKey)
        // 清代碼：這次 process 裡在跑的家庭同步在上傳前比對代碼，不會再寫雲端。
        defaults.removeObject(forKey: familyCodeKey)
        FamilyRoleStore.clear(in: defaults)
        defaults.removeObject(forKey: FamilyRoleStore.needsPINSetupAfterJoinKey)
        // WP1：「這個家庭已被刪除」頁選了清除——頁面狀態跟著家庭一起作廢。
        FamilyDeletedNotice.clear(in: defaults)
        // WP2：等決定的小孩跟著這台的資料一起清掉。
        defaults.removeObject(forKey: PendingChildDeletions.key)
        // WP3：旅行共享的本機刪除清單屬於這台的舊資料。
        defaults.removeObject(forKey: TravelShareSettings.localDeletionsKey)
        defaults.removeObject(forKey: lastErrorKey)
        defaults.set(true, forKey: pendingKey)
    }

    /// 設定頁（離開／只清這台／雲端刪除失敗後只清這台）與「這個家庭已被刪除」頁共用：
    /// 先清掉不在 store 裡的本機狀態（通知排程、PIN 冷卻、縮圖與地圖快取、旅行引擎 state、
    /// 說明卡旗標），再 arm。**不刪任何一列、不碰任何雲端記錄或 zone**（旅行共享就算這台是
    /// owner 也只作廢本機 state，spec §R3 限制）。呼叫端自己 logout。
    @MainActor
    static func armClearingLocalState() {
        NotificationService.cancelAllNotifications()
        PINLockoutPolicy.clearPersistedState()
        TravelLocalCaches.removeAll()
        TravelShareIntro.hasShown = false
        Task { await TravelShareEngine.shared.resetState() }
        // 1.17 §3.5／§3.6：這台在這個代碼上的同步狀態（outbox、<code>.creator.json、
        // MemberSyncState、recorder session）住在 Application Support/SyncOutbox，不在 store 裡，
        // performIfPending 刪 store 檔清不到；要在 arm() 清掉代碼之前另外清。
        // 開關從沒開過的家庭沒有這些檔案，這裡是空操作。
        if let code = UserDefaults.standard.string(forKey: familyCodeKey), !code.isEmpty {
            MemberDeparture.clearLocalSyncState(code: code)
        }
        // 1.17.4 審查 P3-2：同 Apple ID 加入的等待停在 notRelated 時這台沒有代碼，上面那段不會執行。
        MemberDeparture.clearDuplicateGuardState()
        arm()
    }

    /// 一個 SQLite store 在磁碟上的全部成員：主檔、WAL、SHM、external storage 資料夾
    /// （`.<名稱>_SUPPORT`，日記音檔／照片、頭像、旅行照片的 blob 在這裡）。
    static func storeArtifacts(for storeURL: URL) -> [URL] {
        let directory = storeURL.deletingLastPathComponent()
        let name = storeURL.deletingPathExtension().lastPathComponent
        return [
            // WAL／SHM 先刪：主檔刪不掉時，至少不會留下一個指向已刪主檔的 WAL。
            URL(fileURLWithPath: storeURL.path + "-wal"),
            URL(fileURLWithPath: storeURL.path + "-shm"),
            storeURL,
            directory.appendingPathComponent(".\(name)_SUPPORT", isDirectory: true),
        ]
    }

    /// NSPersistentCloudKitContainer 放 CKAsset 暫存檔的資料夾（與主 store 同目錄）。
    /// 只有暫存檔，刪掉不會少任何資料；不存在就略過。
    static func mirrorAssetDirectory(besidePrimary primaryURL: URL) -> URL {
        primaryURL.deletingLastPathComponent().appendingPathComponent("ckAssetFiles", isDirectory: true)
    }

    /// 容器工廠第一步（在讀 iCloud 開關、偵測舊旅行列、建立 ModelContainer 之前）。
    ///
    /// WP3（稽核 travel A1 修法 (4)）：`travelShareStateDirectory`（Application Support/TravelShare，
    /// 旅行共享引擎的 state 檔：pushedStamps、zone token）跟著 Travel.store 一起刪。以前只靠
    /// arm 當下那個非同步的 resetState Task；App 若在它跑完前被殺，重開後 Travel.store 是全新的
    /// 空檔、state 檔卻還記著推過的每一筆——同一個家庭代碼重新加入時，引擎會把「本機空了」
    /// 當成使用者刪了整本相簿。
    ///
    /// 1.17.1 第二輪（M13）：`preActivationBackupDirectory`（`Application Support/PreActivationBackup`，
    /// §6 啟用前的完整家庭資料備份，明文 JSON）也跟著刪——以前清除／離開之後還留著，加入新家庭時
    /// 「雙向同步前的備份」還會列出舊家庭的檔案。清除確認頁有寫（`DeviceClearPlan`）。
    @discardableResult
    static func performIfPending(
        primaryURL: URL,
        travelURL: URL,
        travelShareStateDirectory: URL? = nil,
        preActivationBackupDirectory: URL? = nil,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> Outcome {
        guard isPending(in: defaults) else { return .notPending }
        // 保險：arm 已寫過；再寫一次，確保接下來工廠讀到的是 .none，也確保清完之後
        // 不會帶著舊家庭代碼回到 Onboarding（重新建立家庭後會同步進舊代碼的雲端記錄）。
        defaults.set(false, forKey: TravelShareSettings.iCloudSyncKey)
        defaults.removeObject(forKey: familyCodeKey)
        FamilyRoleStore.clear(in: defaults)
        defaults.removeObject(forKey: FamilyRoleStore.needsPINSetupAfterJoinKey)
        FamilyDeletedNotice.clear(in: defaults)
        defaults.removeObject(forKey: TravelShareSettings.localDeletionsKey)

        let targets = storeArtifacts(for: primaryURL)
            + storeArtifacts(for: travelURL)
            + [mirrorAssetDirectory(besidePrimary: primaryURL)]
            + (travelShareStateDirectory.map { [$0] } ?? [])
            + (preActivationBackupDirectory.map { [$0] } ?? [])
        var removed = 0
        var failures: [String] = []
        for url in targets where fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.removeItem(at: url)
                removed += 1
            } catch {
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }

        if failures.isEmpty {
            defaults.removeObject(forKey: pendingKey)
            defaults.removeObject(forKey: lastErrorKey)
            return .wiped(removedItems: removed)
        }
        let message = failures.joined(separator: "；")
        defaults.set(message, forKey: lastErrorKey)
        return .failed(message)
    }
}
