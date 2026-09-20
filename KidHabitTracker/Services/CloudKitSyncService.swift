import CloudKit
import SwiftData
import UIKit
import Observation
import Security

/// Minimal decode used to detect snapshots from newer app versions before
/// attempting (and mis-attributing) a full decode failure.
/// 1.13 (#7)：升為 file-scope，雲端同步、加入代碼與檔案匯入三個入口共用
/// 同一道版本閘門——synthesized Codable 會把不認識的欄位靜默丟掉，v5 匯出檔
/// 用 v4 解會「成功」，再以 v4 格式合併回去就把新欄位弄丟了。
struct SnapshotVersionProbe: Codable {
    let version: Int

    /// 解得出版本欄位的 snapshot 版本；不是 JSON／沒有 version 時為 nil
    /// （交給完整解碼去報格式錯誤，閘門不擋）。
    static func version(of data: Data) -> Int? {
        (try? JSONDecoder.snapshotDecoder.decode(SnapshotVersionProbe.self, from: data))?.version
    }

    /// 由比本 App 更新的版本寫出 → 不能讀也不能覆寫，要請使用者更新 App。
    static func isFromNewerApp(_ data: Data) -> Bool {
        guard let version = version(of: data) else { return false }
        return version > FamilySnapshotData.currentVersion
    }
}

/// Synchronises family state across different Apple-ID accounts via the
/// CloudKit **public** database.  Each family is identified by a short code
/// (10 characters for families created on 1.8+, 6 for older ones — both stay
/// valid); records are stored as `FamilySync` records with id `"family-{code}"`.
///
/// v4 protocol (1.8): every sync is **read-merge-write** —
///   1. fetch the remote snapshot,
///   2. merge it into the local store (SnapshotMergeService; silent, no
///      alert, no logout),
///   3. upload the merged result with a *conditional* save (server change
///      tag). On `serverRecordChanged` the fresher server copy is fetched,
///      re-merged and re-saved (bounded retries) — no more blind overwrite.
/// Stale-clobber problems of the 1.7 last-writer-wins protocol disappear as
/// soon as all family devices run 1.8+. A remaining 1.7 device still
/// overwrites blindly (shipped behaviour we can't change); the next v4 sync
/// on any 1.8 device restores whatever it clobbered, because the local store
/// plus tombstones carry the full state.
///
/// - All stored properties on `@Observable` must be mutated on the main actor.
@Observable @MainActor
final class CloudKitSyncService {

    // MARK: - Singleton

    static let shared = CloudKitSyncService()

    // MARK: - Observable State

    var isSyncing    = false
    var lastSyncTime: Date?
    var syncError:   String?
    /// Set when the cloud record was written by a newer app version
    /// (snapshot version > 4). We must neither apply nor overwrite it —
    /// the UI should tell the user to update the app.
    var syncBlockedNeedsUpgrade = false
    /// 1.17：這台是用家庭代碼加入、和建立者不同 Apple ID 的家長——讀得到、合併得進來，
    /// 但寫回 family-<code> 被公開庫權限擋下（_icloud＝Create）。不是錯誤：設定頁顯示中性
    /// 說明、不顯示紅字（判定見 FamilyUploadRejection）。
    var memberUploadNotAllowed = false
    /// 1.17：最後一次成功讀到並合併 family-<code> 的時間（成員寫回被拒時，設定頁顯示這個）。
    var lastDownloadSyncTime: Date?
    /// 1.17：最近一次要上傳的家庭快照超過 700 KB（CloudKit 單筆上限 1 MB）。不阻擋上傳。
    var familyDataSizeWarning = false
    /// 1.17 §2.2：釘住的建立者和記錄目前的建立者不一致 → 雙向同步暫停（行為回到 1.16）。
    var memberSyncHaltedPinMismatch = false
    /// 1.17 §8：建立家庭的那支手機還不是 1.17（family-<code> 沒有 extEpoch 或沒有名單）。
    /// 這台不寫成員記錄、不記事件，顯示等待說明。
    var memberWaitingForCreatorUpgrade = false
    /// 1.17 §3.1 步驟 4：被建立者移出家庭（名單 status＝removed）。停止寫入、刪自己的記錄。
    var memberRemovedFromFamily = false
    /// 1.17 §6：這台還沒完成「單向期間的舊修改」檢視。在完成之前維持 1.16 的單向行為。
    var memberNeedsActivationReview = false
    /// 1.17 §3.1 步驟 8：成員記錄這一輪的結果（**不從 syncAndWait 的回傳值推斷**）。
    var memberUploadState: MemberUploadState = .idle
    /// 1.17：成員記錄這一輪的診斷代號。**不含家庭代碼、不含 Apple ID**（PR3 的 log 規則）。
    var memberRecordDiagnostic: String?
    /// 上面三個 1.17 狀態屬於哪個家庭代碼：換代碼（離開、清除、加入另一個家庭）時一起重設，
    /// 不讓上一個家庭的說明與時間留在設定頁。
    private var familyStatusCode: String?

    // MARK: - Private

    /// 1.17 第 3 個 PR：所有 CloudKit 讀寫都走這道門（`FamilyCloudGateway`）。
    /// 正式實作 `CloudKitFamilyCloudGateway` 的 init 不碰 CKContainer——沒有 iCloud
    /// 帳號的 iOS 26 模擬器上 `CKContainer(identifier:)` 會在 init 就 trap-assert，
    /// Swift 的 catch 接不住，而 `shared` 是 static let、App 一啟動就建。
    /// `@ObservationIgnored` 讓 Observation 的 init-accessor macro 不去合成儲存屬性。
    @ObservationIgnored
    private let gateway: FamilyCloudGateway
    /// 換 Apple ID 之後清掉 gateway 的 userRecordName 與 CKRecord 快取。
    @ObservationIgnored
    private var accountChangeObserver: NSObjectProtocol?

    /// Serialises sync passes. A sync() arriving while one is in flight sets
    /// `followUpRequested` instead of racing; the in-flight pass reruns once
    /// on completion so the newest mutation still gets pushed.
    private var syncInFlight = false
    private var followUpRequested = false
    /// in-flight 那一輪的 Task（syncAndWait 直接 await 它，不用輪詢）。回傳值＝這輪
    /// 最後一次 performSync 有沒有把 merged 快照上傳成功。
    private var syncTask: Task<Bool, Never>?
    /// When the last sync pass *started* — used by the scene-active throttle.
    private var lastSyncAttempt: Date?
    /// Max conditional-save retries after `serverRecordChanged`.
    private static let maxConflictRetries = 2

    private init() {
        let gateway = CloudKitFamilyCloudGateway()
        self.gateway = gateway
        // 換 Apple ID 時把身分與記錄快取丟掉：釘住的建立者比對、刪除權限預檢與
        // mayCreateFamilyRecord 都以 userRecordName 為準，不能用上一個帳號的答案。
        accountChangeObserver = NotificationCenter.default.addObserver(
            forName: .CKAccountChanged, object: nil, queue: nil
        ) { _ in
            Task { await gateway.invalidateIdentityCache() }
        }
    }

    /// 測試注入（`@testable` 可見）。刻意**不**訂閱 `CKAccountChanged`：
    /// 單元測試不要有背景副作用。
    init(gateway: FamilyCloudGateway) {
        self.gateway = gateway
    }

    /// Stable per-install device identifier, persisted in the Keychain with
    /// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so it does NOT
    /// migrate with device backups (a restored backup on a new device gets a
    /// fresh id). Pre-1.8 installs stored it in UserDefaults; the first read
    /// migrates that value into the Keychain and removes the old copy.
    /// Keychain read/write failures fall back to UserDefaults — diagnostics
    /// must never crash sync.
    /// v4 note: no longer used as an apply-gate (read-merge-write is
    /// idempotent against our own uploads) — written for diagnostics only.
    private var deviceIdentifier: String {
        let key = "syncDeviceId"
        if let fromKeychain = KeychainStore.string(for: key) { return fromKeychain }
        if let legacy = UserDefaults.standard.string(forKey: key) {
            if KeychainStore.set(legacy, for: key) {
                UserDefaults.standard.removeObject(forKey: key)
            }
            return legacy
        }
        let newId = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        if !KeychainStore.set(newId, for: key) {
            // Keychain unavailable — degrade to the pre-1.8 behaviour.
            UserDefaults.standard.set(newId, forKey: key)
        }
        return newId
    }

    // MARK: - Family Code

    /// Number of characters in newly generated family codes. 10 chars over a
    /// 32-symbol alphabet ≈ 50 bits — far beyond online guessing range for a
    /// public-DB record id (6-char legacy codes remain joinable).
    static let familyCodeLength = 10
    /// Codes accepted by the join flows: 6-char legacy through 12.
    static let familyCodeAcceptedLengths = 6...12

    /// Returns a fresh random family code (uppercase letters + digits,
    /// excluding visually ambiguous characters like O/0/I/1).
    func generateFamilyCode() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<Self.familyCodeLength).compactMap { _ in chars.randomElement() })
    }

    // MARK: - Sync (v4 read-merge-write)

    /// Fire-and-forget sync entry point — call after every local mutation,
    /// on cold start, and on scene-activation. Replaces the 1.7 `syncNow`
    /// upload-only path.
    ///
    /// Short-circuits in App-Store-screenshot mode so simulator runs never
    /// surface CloudKit CREATE/permission errors in marketing shots.
    /// 未登入 iCloud 的裝置上，CKContainer(identifier:) 可能在 init 就
    /// trap-assert（gateway 讓 container 維持 lazy 的同一行為，實機也會發生，
    /// Swift catch 接不住）。所以任何要碰 CloudKit 的進入點都必須先過
    /// 這個檢查——ubiquityIdentityToken 不經過 CKContainer，不會 trap。
    /// nonisolated（1.16）：旅行共享引擎（actor）與 gateway 工廠也要在非 MainActor
    /// 的情境守門；FileManager 這個查詢本身執行緒安全。
    nonisolated static var isICloudSignedIn: Bool {
        #if DEBUG
        if let forced = ICloudSignInTestOverride.forced { return forced }
        #endif
        return FileManager.default.ubiquityIdentityToken != nil
    }

    func sync(family: Family, profiles: [UserProfile], context: ModelContext) {
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") {
            syncError = nil
            return
        }
        let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
        guard !code.isEmpty else { return }
        // WP1：「啟用 iCloud 同步」關掉＝資料只存本機，家庭快照也不上傳、不合併（審查
        // destructive A10／mirror A8）；這個代碼停在「這個家庭已被刪除」頁時也不碰雲端。
        guard FamilySyncGate.allows(code: code) else {
            syncError = Self.syncPausedMessage
            return
        }
        guard Self.isICloudSignedIn else {
            syncError = String(localized: "尚未登入 iCloud，資料僅保存在本機")
            return
        }
        guard !syncInFlight else {
            // A pass is already running; make sure this mutation still gets
            // pushed by rerunning once the current pass finishes.
            followUpRequested = true
            return
        }
        startSyncTask(family: family, profiles: profiles, context: context, code: code)
    }

    /// 同一條 read-merge-write，`sync()`（fire-and-forget）與 `syncAndWait` 共用。
    @discardableResult
    private func startSyncTask(family: Family, profiles: [UserProfile], context: ModelContext, code: String, mode: SyncMode = .normal) -> Task<Bool, Never> {
        syncInFlight = true
        lastSyncAttempt = Date()
        let task = Task { () -> Bool in
            defer {
                syncInFlight = false
                syncTask = nil
            }
            var uploaded = false
            var pass = mode
            repeat {
                followUpRequested = false
                uploaded = await performSync(family: family, profiles: profiles, context: context, code: code, mode: pass)
                // 建立者修復只做第一輪；之後掛上的 followUp 走一般閘門。
                pass = .normal
            } while followUpRequested
            return uploaded
        }
        syncTask = task
        return task
    }

    /// Scene-activation variant: skipped entirely when a sync ran less than
    /// `interval` seconds ago (spec: 60s throttle for foreground pokes).
    func syncIfStale(family: Family, profiles: [UserProfile], context: ModelContext, interval: TimeInterval = 60) {
        if let last = lastSyncAttempt, Date().timeIntervalSince(last) < interval { return }
        sync(family: family, profiles: profiles, context: context)
    }

    /// 1.16 旅行共享 owner 選舉用：**同一條** read-merge-write（不另開第二條寫
    /// FamilySync 的路徑），只是把完成點暴露出來——引擎把 URL／generation 寫進
    /// Family 後要等這一輪 conditional save 做完，再讀 Family 看自己有沒有贏。
    /// 有一輪在跑：掛 followUp 讓它重跑一次（帶上剛寫的欄位），並 await 它的 Task。
    /// 守門與 sync() 一致：截圖模式、沒家庭代碼、未登入 iCloud 都直接返回 false。
    /// 回傳 true = 只有條件寫入真的成功（tombstone、需升級、解析失敗、雲端錯誤
    /// 都是 false）——引擎憑它決定要不要宣告自己是 owner。
    func syncAndWait(family: Family, profiles: [UserProfile], context: ModelContext) async -> Bool {
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") { return false }
        let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
        guard !code.isEmpty, Self.isICloudSignedIn else { return false }
        // WP1：同 sync()——開關關掉或停在「已被刪除」頁時不碰雲端。
        guard FamilySyncGate.allows(code: code) else { return false }
        if Task.isCancelled { return false }
        if syncInFlight, let running = syncTask {
            followUpRequested = true
            return await running.value
        }
        let task = startSyncTask(family: family, profiles: profiles, context: context, code: code)
        return await task.value
    }

    /// WP1：一般同步 vs 建立者修復（已驗證這台的 Apple ID＝釘住的建立者；資料記錄被
    /// 不是建立者的人刪掉後，用這台的資料重建，不受刪除標記閘門限制）。
    private enum SyncMode { case normal, creatorRestore }

    /// WP2（稽核 snapshot A13）：await 回來之後、合併之前再確認一次——代碼沒換、Family 還在
    /// store 裡、這一輪沒被取消、同步沒被關掉／停在「已被刪除」頁。
    static func mayStillMerge(family: Family, code: String, defaults: UserDefaults = .standard) -> Bool {
        !Task.isCancelled
            && defaults.string(forKey: "familyCode") == code
            && FamilySyncGate.allows(code: code, defaults: defaults)
            && !family.isDeleted
            && family.modelContext != nil
    }

    /// WP1：同步被開關擋下時，設定頁「雲端共享」卡顯示的說明（nil＝不是開關的關係）。
    /// 第四輪審查：開關是 App 為了清除這台而關的，家庭同步照常，不顯示這句（也不叫使用者去打開）。
    static var syncPausedMessage: String? {
        FamilySyncGate.publicSyncConsented() ? nil : String(localized: "iCloud 同步已關閉，這台不會和其他家人同步。")
    }

    /// 回傳 true = 這一輪把 merged 快照上傳成功（conditional save 過了）。
    @discardableResult
    private func performSync(family: Family, profiles: [UserProfile], context: ModelContext, code: String, mode: SyncMode = .normal) async -> Bool {
        isSyncing = true
        syncError = nil
        defer { isSyncing = false }
        resetFamilyStatusIfCodeChanged(code)

        // WP1：開關或「已被刪除」頁在這一輪開始前才關上時，也不碰雲端。
        guard FamilySyncGate.allows(code: code) else {
            syncError = Self.syncPausedMessage
            return false
        }

        // Deletion tombstone gate — the family is gone from the public DB;
        // never resurrect it with an upload. ContentView's foreground checks
        // show the "family deleted" page (WP1: nothing is wiped automatically).
        // 被忽略的標記（不是建立者寫的、或建立者的刪除還在進行中）不擋同步。
        if mode == .normal {
            let deletionStatus = await remoteDeletionStatus(code: code)
            // 1.17 §3.6：整個家庭被刪掉了——先刪掉自己留在公開庫的成員記錄（建立者刪不掉
            // 別人建的記錄），再照 1.16 顯示「已被刪除」頁。本機一樣不自動清（WP1）。
            await cleanUpMemberRecordAfterFamilyDeletion(code: code, status: deletionStatus)
            if deletionStatus.isDeleted { return false }
        }
        // 1.17 §3.5：離線時離開家庭留下、還沒刪掉的自己的成員記錄。佇列是空的時候
        // 整段只有一次 UserDefaults 讀取——1.16 行為下永遠是空的。
        await drainMemberRecordCleanupQueue()

        do {
            // ---- 1. Fetch ------------------------------------------------
            let recordName = "family-\(code)"
            var serverRecord: FamilyRecordDTO?
            do {
                serverRecord = try await gateway.fetchFamilyRecord(name: recordName)
            } catch let error as FamilyCloudError where error.code == .unknownItem {
                // 資料記錄不在：新代碼第一次上傳、或被刪掉了。能不能建新的見 mayCreateFamilyRecord。
                guard await mayCreateFamilyRecord(code: code, mode: mode) else {
                    syncError = String(localized: "暫時找不到家庭的雲端資料，已暫停上傳。建立家庭的裝置開啟點點任務後就會恢復。")
                    return false
                }
                serverRecord = nil
            }
            // WP1：每次成功讀到 family-<code> 都釘住建立者（還沒釘才寫）。
            if let serverRecord { await pinCreator(of: serverRecord, code: code) }
            // 1.17 第 5 個 PR：算出全家雙向狀態與這台的角色，並**分流**。
            //
            // 「開關關閉時完全不走新路徑」的機器可驗證形式就在這三行：
            // `noteFamilySyncGate` 是同步函式（不多一個 await、不多一段重入窗口），
            // `effectiveOn` 為假時連 `currentUserRecordName()` 都不呼叫，`decide` 的第一行是
            // `guard effectiveOn else { return .legacy }`，所以控制流必然落到 `case .legacy`
            // 的 break，下面那一段 1.16 的 read-merge-write 一行都沒改。
            var gate = noteFamilySyncGate(serverRecord: serverRecord, code: code)
            if gate.effectiveOn {
                gate = await resolveMemberRoute(gate, serverRecord: serverRecord, code: code)
            }
            switch gate.route {
            case .legacy, .waitingForIdentity, .waitingForPin, .haltedPinMismatch:
                noteMemberSyncHalted(gate.route == .haltedPinMismatch)
            case .member:
                return try await performMemberSync(family: family, profiles: profiles, context: context,
                                                   code: code, serverRecord: serverRecord, gate: gate)
            case .creator:
                break   // 建立者路線是第 6a 個 PR；在那之前照走 1.16 的那一段
            }

            var attempt = 0
            while true {
                // ---- 2. Decode + version gate ----------------------------
                if let record = serverRecord {
                    guard let data = record.dataJSON else { throw SyncError.invalidData }
                    if SnapshotVersionProbe.isFromNewerApp(data) {
                        // Written by a newer app — do NOT apply, do NOT upload
                        // (uploading would destroy data fields we can't parse).
                        syncBlockedNeedsUpgrade = true
                        return false
                    }
                    guard let remote = try? JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data) else {
                        // Unparseable/corrupt payload of a version we should
                        // understand: don't apply, and don't overwrite either —
                        // keep it for diagnosis rather than destroy evidence.
                        syncError = String(localized: "雲端資料無法解析，已暫停同步（版本 \(SnapshotVersionProbe.version(of: data) ?? -1)）")
                        return false
                    }
                    // ---- 3. Merge into local store (silent) --------------
                    // WP2（稽核 snapshot A13）：fetch 期間家庭可能已經換了（離開、清除、刪除整個
                    // 家庭會先清代碼）或被刪掉——不要把遠端資料合併進已經不在的 Family。
                    guard Self.mayStillMerge(family: family, code: code) else { return false }
                    try SnapshotMergeService.mergeRemote(remote, into: family, context: context)
                    lastDownloadSyncTime = Date()
                }
                syncBlockedNeedsUpgrade = false

                // ---- 4. Upload merged state (conditional save) -----------
                // Re-export AFTER the merge so the upload carries the union.
                let mergedSnapshot = FamilySnapshotData(from: family, profiles: family.profiles ?? profiles)
                let jsonData = try JSONEncoder.snapshotEncoder.encode(mergedSnapshot)
                // 1.17：家庭資料大小預警（不阻擋，照樣上傳）。只在警告剛出現時印一次；
                // log 不帶家庭代碼（代碼等於加入家庭的憑證）。
                let sizeWarning = FamilySnapshotSizeCheck.shouldWarn(byteCount: jsonData.count)
                if sizeWarning && !familyDataSizeWarning {
                    print("[FamilySync] family snapshot is \(jsonData.count) bytes (\(FamilySnapshotSizeCheck.level(byteCount: jsonData.count))); CloudKit record limit is \(FamilySnapshotSizeCheck.recordLimitBytes) bytes")
                }
                familyDataSizeWarning = sizeWarning

                // Race guard — deleteAllData clears familyCode before tearing
                // down; a late in-flight sync must not resurrect the family.
                guard UserDefaults.standard.string(forKey: "familyCode") == code else { return false }

                let isNewRecord = serverRecord == nil
                // 1.16 的四個 key，一次 save。`base:` 一定要傳這一輪讀回來的那一筆——
                // gateway 靠它把伺服器回來的 CKRecord 原件送回去，這一版不認得的欄位
                // 才不會在條件寫入時被清掉（規格 §2.7）。
                let fields: [String: FamilyFieldValue] = [
                    "familyCode": .string(code),
                    "dataJSON":   .data(jsonData),
                    "updatedAt":  .date(Date()),
                    "deviceName": .string(deviceIdentifier)
                ]

                do {
                    // default policy: fails on stale change tag
                    _ = try await gateway.saveFamilyRecord(base: serverRecord, name: recordName, fields: fields)
                    lastSyncTime = Date()
                    memberUploadNotAllowed = false
                    if isNewRecord {
                        // WP1：這台建立了 family-<code>（新家庭第一次上傳、或建立者修復）——
                        // 釘住自己是建立者（還沒釘才寫）。
                        let me = await currentUserRecordName()
                        FamilyCreatorPin.pinIfAbsent(me, code: code)
                    }
                    return true
                } catch let error as FamilyCloudError where error.code == .serverRecordChanged {
                    // Someone uploaded between our fetch and save. Take their
                    // copy, merge again, save again — bounded retries.
                    attempt += 1
                    guard attempt <= Self.maxConflictRetries, let fresher = error.serverRecord else {
                        throw error
                    }
                    serverRecord = fresher
                    await pinCreator(of: fresher, code: code)
                    continue
                } catch let error as FamilyCloudError {
                    // 1.17：用代碼加入的家長寫回被拒＝預期中的狀態，不是錯誤（下載與合併已經做完）。
                    // 其他錯誤照 1.16 往外丟，由下面的一般錯誤處理接。
                    if await isMemberUploadRejection(error, code: code) {
                        // 問 Apple ID 的 await 期間 MainActor 可重入：家庭可能已經被離開／清除／刪除，
                        // 這時不要再把旗標設回去（和上面的 race guard 同一種檢查）。
                        guard UserDefaults.standard.string(forKey: "familyCode") == code else { return false }
                        memberUploadNotAllowed = true
                        return false
                    }
                    throw error
                }
            }
        } catch let error as FamilyCloudError where error.code == .serverRejectedRequest {
            // CloudKit Production schema not yet deployed — developer action needed.
            syncError = String(localized: "雲端服務設定中，請稍後再試或聯絡開發者")
        } catch {
            syncError = String(localized: "同步失敗：\(error.localizedDescription)")
        }
        return false
    }

    /// 1.17（規格 §2.2、§7.3；SYNC_PR3_DESIGN.md §5.5、SYNC_PR5_DESIGN.md §3.1）：
    /// 把「全家雙向狀態」與「這台的角色」算出來。
    ///
    /// 三個刻意的限制，合起來就是「開關關閉時行為和 1.16 完全相同」的保證：
    /// 1. **同步函式**：只讀本機快取（`AppConfigCache`，UserDefaults），完全不碰 CloudKit、
    ///    不問 Apple ID。開關關閉時一輪同步的呼叫序列仍然是「讀標記 → 讀家庭 → 條件寫入」，
    ///    而且**一個新的 await 都沒有**（每多一個就多一段 `@MainActor` 重入窗口，F15）；
    /// 2. 身分解析留給 `resolveMemberRoute`，只有 `effectiveOn` 為真才會被呼叫；
    /// 3. 開關關閉而且 ext* 沒有異常時，連 log 都不印。
    private func noteFamilySyncGate(serverRecord: FamilyRecordDTO?, code: String) -> FamilySyncGateState {
        guard let serverRecord else { return FamilySyncGateState() }
        let (extras, decodeIssues) = FamilyRecordExtras.decode(from: serverRecord)
        let cache = AppConfigCache.load()
        let effectiveOn = AppConfigSwitch.effectiveOn(
            extSyncState: extras.syncState,
            verifiedConfig: cache?.verifiedConfig,
            isFresh: cache?.isFresh() ?? false,
            lastKnownMinBuild: cache?.lastKnownMinBuild,
            thisBuild: AppConfigSwitch.currentBuild,
            debugOverride: nil
        )
        var state = FamilySyncGateState(route: .legacy, extras: extras, effectiveOn: effectiveOn, me: nil)
        guard effectiveOn || !decodeIssues.isEmpty else { return state }
        state.route = FamilySyncRoute.decide(
            effectiveOn: effectiveOn,
            pinnedCreator: FamilyCreatorPin.pinned(code: code),
            recordCreatorResolved: nil,
            me: nil
        )
        // log 不帶家庭代碼（代碼等於加入家庭的憑證），也不帶任何 Apple ID。
        let issues = decodeIssues.isEmpty ? "" : " issues=[\(decodeIssues.joined(separator: "; "))]"
        print("[FamilySync] effectiveOn=\(effectiveOn) epoch=\(extras.epoch == nil ? "none" : "set")\(issues)")
        return state
    }

    /// 只有 `effectiveOn` 為真才會走到這裡：問一次這台的 userRecordName（唯一多出來的
    /// 網路呼叫），把 PR3 寫死的兩個 nil 真的填進 `FamilySyncRoute.decide`。
    private func resolveMemberRoute(_ gate: FamilySyncGateState,
                                    serverRecord: FamilyRecordDTO?,
                                    code: String) async -> FamilySyncGateState {
        var gate = gate
        gate.me = await currentUserRecordName()
        gate.route = FamilySyncRoute.decide(
            effectiveOn: gate.effectiveOn,
            pinnedCreator: FamilyCreatorPin.pinned(code: code),
            recordCreatorResolved: AppleIDRelation.resolvedName(serverRecord?.creatorUserRecordName,
                                                               currentUserName: gate.me),
            me: gate.me
        )
        print("[FamilySync] route=\(gate.route.diagnosticName)")
        return gate
    }

    /// `@Observable` 的 setter 一律會通知觀察者（就算值沒變），所以**值真的改變才寫**——
    /// 開關關閉時這一行連一次寫入都不會發生。
    private func noteMemberSyncHalted(_ halted: Bool) {
        if halted {
            if !memberSyncHaltedPinMismatch { memberSyncHaltedPinMismatch = true }
        } else if memberSyncHaltedPinMismatch {
            memberSyncHaltedPinMismatch = false
        }
    }

    /// 一輪同步算出來的分流依據。`me` 只有在 `effectiveOn` 為真時才會被填。
    private struct FamilySyncGateState {
        var route: FamilySyncRoute = .legacy
        var extras = FamilyRecordExtras()
        var effectiveOn = false
        var me: String?
    }

    private var memberStore: MemberRecordStore { MemberRecordStore(gateway: gateway) }

    /// §6 的檢視畫面（`MemberActivationView`）要用的協調器。gateway 仍然關在這個類別裡，
    /// 畫面拿到的只是一個已經接好線的值。
    func makeActivationCoordinator(code: String) -> MemberActivationCoordinator {
        MemberActivationCoordinator(code: code, gateway: gateway, deviceTag: memberDeviceTag)
    }

    /// §3.5 的離開／清除流程。
    func makeDeparture(code: String) -> MemberDeparture {
        MemberDeparture(code: code, gateway: gateway)
    }

    /// 這台在成員記錄 `activation.reviewedByDevice` 裡的代號（§6.4）。
    /// internal：§6 的檢視畫面與 `MemberRouteTests` 都要拿它，**不對外暴露 deviceIdentifier 原值**。
    var memberDeviceTag: String { MemberActivation.deviceTag(deviceIdentifier) }

    private static var appVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// 1.17 第 5 個 PR（規格 §3.1；SYNC_PR5_DESIGN.md §3.2）：成員路線。
    ///
    /// **每一條出口都是 `return false`**（§9 F12）：旅行共享的 owner 選舉只看
    /// `syncAndWait` 的回傳值（Services/TravelShare/TravelShareEngine.swift:76），
    /// 成員回 true 就等於把 owner 從建立者手上搶走。這個函式裡不會出現 `saveFamilyRecord`，
    /// 也不會出現 `return true`——`MemberRouteTests` 用原始碼比對把這兩件事釘住。
    private func performMemberSync(family: Family, profiles: [UserProfile], context: ModelContext,
                                   code: String, serverRecord: FamilyRecordDTO?,
                                   gate: FamilySyncGateState) async throws -> Bool {
        guard let record = serverRecord, let me = gate.me, !me.isEmpty else { return false }

        // ② 建立者還不是 1.17（沒有 extEpoch 或沒有名單）：不寫記錄、不記事件、不做 §6。
        guard let epoch = gate.extras.epoch, !epoch.isEmpty, let roster = gate.extras.roster else {
            memberWaitingForCreatorUpgrade = true
            StarEventRecorder.shared.deactivate(code: code)
            return false
        }
        memberWaitingForCreatorUpgrade = false

        // 版本閘門與解碼：語意逐字照 1.16 的那一段。
        guard let data = record.dataJSON else { throw SyncError.invalidData }
        if SnapshotVersionProbe.isFromNewerApp(data) {
            syncBlockedNeedsUpgrade = true
            return false
        }
        guard let remote = try? JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data) else {
            syncError = String(localized: "雲端資料無法解析，已暫停同步（版本 \(SnapshotVersionProbe.version(of: data) ?? -1)）")
            return false
        }

        // ③ 合併 canonical（1.16 原樣）；回傳值就是 hasLocalOnlyContent。
        guard Self.mayStillMerge(family: family, code: code) else { return false }
        let hasLocalOnlyContent = try SnapshotMergeService.mergeRemote(remote, into: family, context: context)
        lastDownloadSyncTime = Date()
        syncBlockedNeedsUpgrade = false

        // ④ 名單狀態。名單上沒有自己＝還在等核准（pending）。
        let mine = roster.members.first { $0.memberId == me }
        let status = mine?.status ?? MemberRosterStatus.pending
        if status == MemberRosterStatus.removed {
            memberRemovedFromFamily = true
            memberUploadState = .idle
            StarEventRecorder.shared.deactivate(code: code)
            await retireMemberRecord(code: code, me: me, reason: .removed)
            return false
        }
        memberRemovedFromFamily = false

        // ⑤ 找自己 Apple ID 的那一筆記錄（§2.4）。
        let store = memberStore
        let location = await store.locateMine(code: code, me: me)
        // F15：await 回來之後再確認一次（代碼沒換、家庭還在、這一輪沒被取消）。
        guard Self.mayStillMerge(family: family, code: code) else { return false }
        let existing: MemberRecordDTO?
        let recordName: String
        switch location {
        case .mine(let dto):
            existing = dto
            recordName = dto.recordName
        case .absent(let preferred):
            existing = nil
            recordName = preferred
        case .undecided(let reason):
            // 查詢失敗／離線：這一輪不寫記錄。**絕不**退回「用亂數後綴建新記錄」。
            memberRecordDiagnostic = reason
            return false
        }
        memberRecordDiagnostic = nil

        // §6：這個 Apple ID 在目前世代還沒有 activation，或這台還沒完成檢視。
        // 檢視畫面（§6.2 的全螢幕、§6.4／§6.5 的簡短版）在後續的 PR；在那之前這台
        // 維持 1.16 的單向行為：不記事件、不寫記錄。
        let discarded = DiscardList.decode(existing?.discardedJSON)
        let generation = gate.extras.syncState?.generation ?? 0
        let deviceTag = MemberActivation.deviceTag(deviceIdentifier)
        let activationOnRecord = MemberActivation.decode(existing?.activation)
        // 「要不要檢視」只有一個判定（`MemberActivationPlanner.mode`，回 nil ＝不用）：
        // 同步這一側和畫面那一側各寫一份的話，只要有一邊多一個條件，就會變成
        // 「同步說要檢視、畫面說沒事」的死結——這台從此不寫記錄也不記事件。
        guard let activation = activationOnRecord,
              MemberActivationPlanner.mode(activation: activationOnRecord,
                                           generation: generation,
                                           deviceTag: deviceTag) == nil else {
            memberNeedsActivationReview = true
            memberUploadState = .waitingForReview
            StarEventRecorder.shared.deactivate(code: code)
            return false
        }
        memberNeedsActivationReview = false

        // ⑥ 已啟用：記事件、匯出內容。
        StarEventRecorder.shared.activate(
            // §6.3：捨棄清單裡的小孩只在這台，他的星星變動不記事件。
            StarEventRecorder.Session(code: code, epoch: epoch, by: me,
                                      excludedChildIds: discarded.profileIds),
            generation: Int(generation),
            role: FamilySyncRoute.member.diagnosticName
        )
        let events = MemberRecordPlanner.mergeEvents(
            recorded: StarEvent.decodeList(existing?.starEventsJSON).events,
            outbox: StarEventRecorder.shared.pendingEvents(),
            applied: gate.extras.applied,
            decided: gate.extras.decided
        )

        let now = Date()
        // ⑥a 星星重算（§3.1 步驟 6a、§4.3 第二段、§4.8）。在 ⑥c 匯出之前做，
        // 送出去的快照才帶著重算後的值。
        recalculateLocalStars(family: family, profiles: profiles, context: context,
                              code: code, record: record, epoch: epoch, events: events,
                              extras: gate.extras, discarded: discarded, now: now)

        // ⑥c 三件事，順序固定：剝旅行四欄 → 濾捨棄清單 → 夾時間戳。
        // `hiddenChildIds` 同時擋掉 PendingChildDeletions 與 §6.3 只在這台的小孩（整棵子樹）。
        let hidden = PendingChildDeletions.ids().union(discarded.profileIds)
        let exported = FamilySnapshotData(from: family, profiles: family.profiles ?? profiles,
                                          hiddenChildIds: hidden)
            .strippingTravelShare()
        let filtered = MemberSnapshotCodec.filtered(exported, discarding: discarded)
        let clamped = MemberSnapshotCodec.clampingTimestamps(filtered, to: now.addingTimeInterval(300))
        let payload = try MemberSnapshotCodec.encodedPayload(clamped)
        // ⑥d 排除星星群組與時間戳後和 canonical 的內容差異。canonical 算不出雜湊時
        // 一律當成「有差異」——誤判成有差異只是多寫一次，誤判成沒差異是資料送不出去。
        let canonicalHash = (try? MemberSnapshotCodec.comparableHash(remote.strippingTravelShare())) ?? ""
        let differsFromCanonical = (try MemberSnapshotCodec.comparableHash(clamped)) != canonicalHash

        // ⑦ 寫入決策（純函式）＋條件寫入。
        let inputs = MemberWriteInputs(
            recordName: recordName, code: code, me: me, existing: existing,
            rosterStatus: status, snapshot: payload, events: events, discarded: discarded,
            activation: activation, epoch: epoch, baseCanonicalAt: record.modificationDate,
            label: MemberRecordLabel.stored(code: code), appVersion: Self.appVersion,
            hasLocalOnlyContent: hasLocalOnlyContent,
            differsFromCanonical: differsFromCanonical,
            absorbedTagMatches: mine?.absorbedTag != nil && mine?.absorbedTag == existing?.recordChangeTag,
            now: now
        )
        let plan = MemberRecordPlanner.plan(inputs)
        let applied = gate.extras.applied
        let decided = gate.extras.decided
        let saved: MemberRecordDTO?
        do {
            saved = try await store.save(plan: plan, code: code, me: me,
                                         maxRetries: Self.maxConflictRetries) { fresher in
                // serverRecordChanged：重讀之後一定要重算——事件與捨棄清單要和記錄上
                // 較新的那一版取聯集（同一個 Apple ID 的別台可能剛寫過，§2.4）。
                var next = inputs
                next.existing = fresher
                next.recordName = fresher?.recordName ?? recordName
                next.events = MemberRecordPlanner.mergeEvents(
                    recorded: StarEvent.decodeList(fresher?.starEventsJSON).events,
                    outbox: events, applied: applied, decided: decided
                )
                next.discarded = DiscardList.decode(fresher?.discardedJSON).merged(with: discarded)
                return MemberRecordPlanner.plan(next)
            }
        } catch let error as FamilyCloudError {
            // §2.10：成員記錄的寫入錯誤不改 1.16 的 syncError 文案（文案在第 7 個 PR），
            // 只記診斷代號。權限被拒＝名字被別的 Apple ID 搶走（F10），下一輪 `locateMine`
            // 會改用查詢找回自己那一筆。
            memberRecordDiagnostic = MemberRecordStore.diagnostic(error)
            return false
        }

        // 和 1.16 的 race guard 同一種檢查：await 期間家庭可能已經被離開／清除／刪除。
        guard UserDefaults.standard.string(forKey: "familyCode") == code else { return false }
        memberUploadNotAllowed = false
        memberUploadState = saved == nil ? .upToDate(at: now) : .submittedWaitingForMerge(at: now)
        // ⑧ F12：成員路線的每一條出口都是 false。
        return false
    }

    /// §3.1 步驟 6a（SYNC_PR5_DESIGN.md:327）：把本機 store 的星星重算成
    /// 「canonical ＋ 這台還沒被套用的事件」，值不同才寫回；§4.8 判定為「無法解釋」的
    /// 小孩跳過不覆蓋，只記下差異與發現時間（確認卡在第 7 個 PR）。
    ///
    /// **沒有這一段，PR6a 上線後必然出現幽靈星星**：建立者把成員的事件判成「等家長確認後
    /// 略過」（`extDecidedStarEvents`）時 canonical 的星星不動，成員本機卻已經加過、
    /// starsUpdatedAt 又比較新，`SnapshotMergeService.swift:678-680` 的最後寫入者勝
    /// 讓本機值一直贏，那幾顆星永遠退不回去。
    ///
    /// 純函式的部分全在 `StarEventLedger`；這裡只負責取值、寫回與持久化 §4.8 的旗標。
    /// 開關關閉時這個函式沒有呼叫點（`performMemberSync` 只在成員路線跑）。
    @discardableResult
    private func recalculateLocalStars(family: Family, profiles: [UserProfile], context: ModelContext,
                                       code: String, record: FamilyRecordDTO, epoch: String,
                                       events: [StarEvent], extras: FamilyRecordExtras,
                                       discarded: DiscardList, now: Date) -> Bool {
        // 基準 B 只能是「伺服器記錄解碼出來、還沒合併」的值（型別層面由 `ServerBaseline`
        // 保證）。解不開就這一輪不動星星——沒有基準就沒有正確答案。
        guard let baseline = ServerBaseline(serverRecord: record) else { return false }

        let hidden = PendingChildDeletions.ids()
        let children = (family.profiles ?? profiles).filter { $0.role == .child }
        // `knownChildIds` 含 PendingChildDeletions（設計 §3.2 ⑥a）：那些小孩的事件要
        // 保留、不套用（§4.4 I5），而不是被當成「小孩不在這台」丟掉。
        let known = Set(children.map(\.id)).union(hidden)
        // 成員端沒有「建立者第一次看到這筆事件」的伺服器時間，用事件自己的記錄時間當年齡
        // 估計，並夾到 now（快錶把 `at` 推到未來時才不會永遠不過期）。建立者套用時會用
        // 真正的伺服器時間重新計齡（§4.5）。
        let candidates = events.map { DatedStarEvent(event: $0, serverSeenAt: min($0.at, now)) }
        // `events` 已經扣掉 A 與已決定（`MemberRecordPlanner.mergeEvents`）；`applied`
        // 與 `decided` 仍然照傳，讓 ledger 自己再擋一次。
        let expected = StarEventLedger.displayValues(
            StarApplyInput(base: baseline, candidates: candidates,
                           applied: extras.applied, decided: extras.decided,
                           register: extras.dailyBonus, epoch: epoch,
                           now: now, knownChildIds: known, clockPolicy: .keepCanonical)
        )

        var diffs = UnexplainedStarStore.load(code: code)
        var compared: Set<UUID> = []
        var changed = false
        for child in children {
            // canonical 沒有的小孩一律不碰：§6.3「只在這台」的小孩與等家長決定刪除的
            // 小孩都沒有基準，拿 0 當基準等於把他的星星清成 0。
            guard let canonicalValue = baseline.values[child.id],
                  !hidden.contains(child.id),
                  !discarded.profileIds.contains(child.id) else { continue }
            compared.insert(child.id)
            let localValue = StarsValue(currentStars: child.currentStars,
                                        totalStarsEarned: child.totalStarsEarned,
                                        starsUpdatedAt: child.starsUpdatedAt)
            let expectedValue = expected[child.id] ?? canonicalValue

            // §4.8：本機時鐘比 canonical 新、而且值對不起來 → 很可能是同一個 Apple ID
            // 上的另一台（1.16 或還沒發布的 1.17）改的。這一輪不覆蓋。
            if StarEventLedger.isUnexplained(local: localValue, canonical: canonicalValue,
                                             expected: expectedValue) {
                if var diff = diffs[child.id] {
                    diff.successfulReadsSince += 1
                    diff.localValue = localValue
                    diff.canonicalPlusPending = expectedValue
                    diffs[child.id] = diff
                } else {
                    diffs[child.id] = UnexplainedStarDiff(childId: child.id, firstSeenAt: now,
                                                          localValue: localValue,
                                                          canonicalPlusPending: expectedValue)
                }
                continue
            }

            // 差異消失（或本來就沒有差異）：清掉旗標。清除條件是「差異消失」，不是
            // 「沒有待套用的事件」（§4.8 明寫不採用後者）。
            diffs[child.id] = nil
            guard localValue.currentStars != expectedValue.currentStars
                    || localValue.totalStarsEarned != expectedValue.totalStarsEarned else { continue }
            child.currentStars = expectedValue.currentStars
            child.totalStarsEarned = expectedValue.totalStarsEarned
            // 寫回的星星時鐘照 canonical（§4.3）：憑空製造比 canonical 新的時鐘，
            // 下一輪就會把自己判成 §4.8 的無法解釋差異。
            child.starsUpdatedAt = expectedValue.starsUpdatedAt
            changed = true
        }
        // 已經不在比對範圍的小孩（刪掉了、或變成只在這台）不留殘留旗標。
        UnexplainedStarStore.save(diffs.filter { compared.contains($0.key) }, code: code)

        guard changed else { return false }
        do {
            try context.save()
        } catch {
            // 和 `SnapshotMergeService.apply` 同一種處理：存檔失敗就把這一輪的星星改動
            // 全部退回，不要讓半套的值留在 context 裡被畫面與下一輪匯出看見。
            context.rollback()
            print("[FamilySync] star recalc save failed")
            return false
        }
        return true
    }

    /// §3.1 步驟 4／§3.5／§3.6：把自己的成員記錄收掉。
    /// 三個入口共用 `MemberRecordStore.retireMine`（離線時進重試佇列，不猜記錄名字）。
    private func retireMemberRecord(code: String, me: String, reason: MemberRecordStore.RetireReason) async {
        await memberStore.retireMine(code: code, me: me, reason: reason)
    }

    /// §3.6：整個家庭被刪除時，每台 1.17 成員裝置要自己刪掉自己的成員記錄。
    ///
    /// `MemberSyncState.<code>` 只有 `StarEventRecorder.activate`／`deactivate` 會寫，
    /// 而它們的唯一呼叫點是成員／建立者路線——**開關關閉時這個 key 從來沒被寫過**，
    /// 所以 1.16 行為下這裡只有一次 UserDefaults 讀取，一個網路呼叫都不多打。
    private func cleanUpMemberRecordAfterFamilyDeletion(code: String, status: RemoteDeletionStatus) async {
        guard status.isDeleted else { return }
        guard MemberSyncState.load(code: code) != nil else { return }
        guard let me = await currentUserRecordName(), !me.isEmpty else { return }
        await retireMemberRecord(code: code, me: me, reason: .leaving)
    }

    /// §3.5 的重試佇列。佇列空的時候只有一次 UserDefaults 讀取。
    /// （回前景與啟動時的呼叫點在第 7 個 PR；同步這一輪順手試一次。）
    private func drainMemberRecordCleanupQueue() async {
        guard !PendingMemberRecordCleanup.entries().isEmpty, Self.isICloudSignedIn else { return }
        await memberStore.drainCleanupQueue()
    }

    // MARK: - Fetch (join flow)

    /// Fetches and decodes the snapshot stored under `code`.
    /// Throws `SyncError.familyDeleted` if a *verified* deletion tombstone is
    /// present (1.16 R5: ignored legacy/unverified tombstones do not block a
    /// join), `SyncError.needsUpgrade` if the record was written by a newer
    /// app, and `FamilyCloudError` with `code == .unknownItem` if no record
    /// exists. Callers map errors through `FamilyJoinFailure` (R6).
    func fetchSnapshot(code: String) async throws -> FamilySnapshotData {
        // 加入是使用者明確要求的雲端動作：不看「啟用 iCloud 同步」開關（加入後的同步才看）。
        if await performRemoteDeletionCheck(code: code).status.isDeleted {
            throw SyncError.familyDeleted
        }
        let record = try await gateway.fetchFamilyRecord(name: "family-\(code)")
        // WP1：加入時釘住建立者（之後判斷刪除標記、刪除權限都以它為準）。
        await pinCreator(of: record, code: code)
        guard let data = record.dataJSON else { throw SyncError.invalidData }
        if SnapshotVersionProbe.isFromNewerApp(data) {
            throw SyncError.needsUpgrade
        }
        return try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
    }

    // MARK: - Delete (family-level tombstone record)

    /// 1.16 家庭刪除修正（R4／R7）：只有「刪除整個家庭」會走這裡，而且只給 creator
    /// 與 unknown 角色（member 在 UI 上沒有入口，見 FamilyDeletionOptions）。
    ///
    /// 順序：
    ///   0. 先讀 `family-<code>`（順便釘住建立者），確認這台登入的 Apple ID 就是**釘住的
    ///      建立者**（WP1：FamilyCreatorPin，不是當下記錄的建立者、也不等 permissionFailure——
    ///      公開庫 _icloud＝Write 時別的 Apple ID 也刪得掉資料記錄，權限錯誤不會出現）。
    ///      不是 → `.notPermitted`、**什麼都不寫**；讀不到（離線）或分不出 → `.failed`、
    ///      什麼都不寫。沒有釘住的建立者、資料記錄也不在 → 照常繼續（沒有家庭資料可保護）。
    ///   1. upsert `family-<code>-tombstone`，dataJSON 帶 v2 標記
    ///      `{"v":2,"issuer":…,"deviceId":…,"issuedAt":…}`（既有 BYTES 欄位，
    ///      不改 Production schema）。
    ///   2. 刪 `family-<code>` 資料記錄（unknownItem＝已經不在，算成功）。
    ///   3. 第 2 步失敗 → **回滾**：先確認資料記錄還在（刪除請求其實成功、只是回應沒
    ///      收到時，撤回標記會讓別台以為家庭還在、重建資料記錄），還在才刪掉第 1 步寫的
    ///      標記。不能留下「標記在、資料也在」讓舊版裝置自己把自己清空（事故就是這樣）。
    ///
    /// 別的 Apple ID 已經建過一筆標記（例如 1.13 的成員寫的）：_icloud＝Write 時第 1 步
    /// 改寫成功（lastModifiedUserRecordID 變成建立者 → 其他裝置判 deletedByCreator）；
    /// _icloud＝Create 時拿到 permissionFailure，照樣做第 2 步——資料記錄不在＋不是建立者
    /// 寫的標記＝其他裝置判 deletedUnverified，一樣顯示「這個家庭已被刪除」頁（不自動清）。
    ///
    /// 不在這裡碰私有 zone 與旅行 zone：呼叫端只有在這一步成功後才繼續（R7）。
    func markRemoteAsDeleted(code: String, issuer: FamilyDeletionMarker.Issuer) async -> RemoteFamilyDeleteResult {
        guard !code.isEmpty else { return .deleted }
        // 未登入 iCloud：不碰 CKContainer（init 會 trap）。什麼都沒寫。
        guard Self.isICloudSignedIn else { return .failed(cloudUncertain: false) }
        isSyncing = true
        syncError = nil
        defer { isSyncing = false }

        // 記錄名（1.16 是 CKRecord.ID）。名稱維持 dataID／tombstoneID：
        // FamilyMembershipTests 斷言 rollbackTombstone 的呼叫字面值。
        let dataID = "family-\(code)"
        let tombstoneID = "family-\(code)-tombstone"

        // ---- 0. 權限預檢（寫任何東西之前；WP1：以釘住的建立者為準）------------------
        let familyRecordExists: Bool
        switch await fetchFamilyRecord(code: code) {   // 讀得到就順便釘住建立者
        case .found:
            familyRecordExists = true
        case .missing:
            familyRecordExists = false
        case .failed(let error):
            syncError = String(localized: "刪除雲端資料失敗：\(error.localizedDescription)")
            return .failed(cloudUncertain: false)
        }
        let me = await currentUserRecordName()
        switch FamilyDeletionPolicy.cloudPermission(
            pinnedCreator: FamilyCreatorPin.pinned(code: code),
            currentUserName: me,
            familyRecordExists: familyRecordExists
        ) {
        case .allowed:
            break
        case .notPermitted:
            return .notPermitted
        case .unverifiable:
            syncError = String(localized: "無法確認這台的 iCloud 帳號是否建立了這個家庭")
            return .failed(cloudUncertain: false)
        }

        // ---- 1. 標記 -------------------------------------------------------
        var wroteTombstone = false
        do {
            try await saveOverwritingTombstone(name: tombstoneID, code: code, issuer: issuer)
            wroteTombstone = true
        } catch let error as FamilyCloudError where error.effectiveCode == .permissionFailure {
            // 另一個 Apple ID 建的標記已經在了（_icloud＝Create：改不動也刪不掉），照樣去刪資料記錄。
        } catch {
            // 寫入的回應沒收到＝可能已經寫進去了。
            syncError = String(localized: "刪除雲端資料失敗：\(error.localizedDescription)")
            return .failed(cloudUncertain: true)
        }

        // ---- 2. 資料記錄 -----------------------------------------------------
        do {
            try await gateway.deleteRecord(name: dataID)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            // already gone
        } catch {
            let permissionDenied = (error as? FamilyCloudError)?.effectiveCode == .permissionFailure
            switch await rollbackTombstone(tombstoneID, wroteTombstone: wroteTombstone, dataID: dataID) {
            case .familyRecordGone:
                // 刪除其實成功了（只是回應沒收到）。
                lastSyncTime = Date()
                return .deleted
            case .rolledBack:
                if permissionDenied { return .notPermitted }
                syncError = String(localized: "刪除雲端資料失敗：\(error.localizedDescription)")
                return .failed(cloudUncertain: false)
            case .unverified:
                syncError = String(localized: "刪除雲端資料失敗：\(error.localizedDescription)")
                return .failed(cloudUncertain: true)
            }
        }

        lastSyncTime = Date()
        return .deleted
    }

    private enum TombstoneRollback { case rolledBack, familyRecordGone, unverified }

    private func rollbackTombstone(_ tombstoneID: String, wroteTombstone: Bool, dataID: String) async -> TombstoneRollback {
        do {
            _ = try await gateway.fetchFamilyRecord(name: dataID)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            return .familyRecordGone
        } catch {
            return .unverified
        }
        guard wroteTombstone else { return .rolledBack }
        do {
            try await gateway.deleteRecord(name: tombstoneID)
            return .rolledBack
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            return .rolledBack
        } catch {
            // 標記留著、資料記錄還在：1.16 裝置忽略它（RemoteDeletionStatus 只在資料記錄
            // 不在時才採信）；進行中紀錄保留，設定頁會再請使用者重試或撤回。
            print("[FamilyDelete] tombstone rollback failed: \(error)")
            return .unverified
        }
    }

    /// 1.16（R7）：撤回沒做完的「刪除整個家庭」。先看資料記錄：
    /// * 還在 → 刪掉這台可能留下的標記（別的 Apple ID 建的刪不掉，那不是這次造成的，
    ///   1.16 裝置本來就忽略它）→ `.restored`。
    /// * 不在、但有釘住的建立者（＝這台）寫的標記 → 這次的刪除已生效，無法撤回 → `.alreadyDeleted`
    ///   （第四輪審查：呼叫端讓使用者選保留或刪除這台的資料，不再自動清本機）。
    /// * 不在、標記卻不是釘住的建立者寫的 → 別的裝置刪的 → `.deletedByOther`（呼叫端還原代碼後走建立者修復）。
    /// * 不在、也沒有標記 → 從沒上傳過，沒有東西被刪 → `.restored`。
    /// * 查不到（含拿不到這台的帳號）→ `.failed`。
    func cancelWholeFamilyDeletion(code: String) async -> WholeFamilyDeletionCancelResult {
        guard !code.isEmpty else { return .restored }
        guard Self.isICloudSignedIn else { return .failed }
        let dataName = "family-\(code)"
        let tombstoneName = "family-\(code)-tombstone"
        do {
            _ = try await gateway.fetchFamilyRecord(name: dataName)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            do {
                let tombstone = try await gateway.fetchFamilyRecord(name: tombstoneName)
                guard let me = await currentUserRecordName() else { return .failed }
                let writers = TombstoneLookup.writers(
                    creator: tombstone.creatorUserRecordName,
                    lastModifier: tombstone.lastModifiedUserRecordName,
                    currentUserName: me
                )
                return WholeFamilyDeletionCancelResult.forMissingFamilyRecord(
                    tombstoneWriters: writers,
                    pinnedCreator: FamilyCreatorPin.pinned(code: code)
                )
            } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
                return .restored
            } catch {
                return .failed
            }
        } catch {
            return .failed
        }
        do {
            try await gateway.deleteRecord(name: tombstoneName)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem || error.effectiveCode == .permissionFailure {
            // 沒有標記，或不是這個 Apple ID 建的。
        } catch {
            return .failed
        }
        return .restored
    }

    /// 1.16（R5）：取代 1.13 的 `isRemotelyDeleted -> Bool`。只要狀態的呼叫點（同步閘門）用這個。
    func remoteDeletionStatus(code: String) async -> RemoteDeletionStatus {
        await remoteDeletionCheck(code: code).status
    }

    /// 冷啟動／回前景／同步閘門：先查標記；有標記才查資料記錄，交給
    /// `RemoteDeletionStatus.classify` 決定（矩陣見 FamilyMembership.swift 與 spec §十四）。
    /// 網路錯誤一律 `.checkFailed`（isDeleted＝false，沿用 fail-safe）。
    /// WP1（審查 destructive A10）：使用者親手關掉「啟用 iCloud 同步」時完全不碰雲端；開關是 App
    /// 為了清除這台而關的（第四輪審查），家庭同步照常，刪除檢查也照常。
    func remoteDeletionCheck(code: String) async -> RemoteDeletionCheck {
        guard FamilySyncGate.publicSyncConsented() else { return .notChecked }
        return await performRemoteDeletionCheck(code: code)
    }

    /// 加入家庭（使用者明確要求）也走這裡，所以本身不看同步開關。
    private func performRemoteDeletionCheck(code: String) async -> RemoteDeletionCheck {
        // 未登入 iCloud：cold start / 回前景都會經過這裡，守門避免
        // 「加入家庭後登出 iCloud」的裝置一開 app 就 trap。沒查＝notChecked（fail-safe）。
        guard Self.isICloudSignedIn else { return .notChecked }
        guard !code.isEmpty else { return .notDeleted }

        let tombstone: FamilyRecordDTO
        do {
            tombstone = try await gateway.fetchFamilyRecord(name: "family-\(code)-tombstone")
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            return .notDeleted
        } catch {
            return RemoteDeletionCheck(status: .checkFailed, currentUserIsPinnedCreator: false)
        }

        let familyRecord: FamilyRecordLookup
        switch await fetchFamilyRecord(code: code) {   // 讀得到就順便釘住建立者
        case .found: familyRecord = .found
        case .missing: familyRecord = .missing
        case .failed: familyRecord = .failed
        }

        // 標記的身分只看伺服器填的欄位（誰建立、誰最後改寫），客戶端偽造不了。
        let me = await currentUserRecordName()
        let writers = TombstoneLookup.writers(
            creator: tombstone.creatorUserRecordName,
            lastModifier: tombstone.lastModifiedUserRecordName,
            currentUserName: me
        )
        // 第四輪審查：拿不到這台的帳號時當成沒查到（evaluate），不會誤存「已被刪除」頁。
        let check = RemoteDeletionCheck.evaluate(
            tombstone: .found(marker: FamilyDeletionMarker.decode(tombstone.dataJSON), writers: writers),
            familyRecord: familyRecord,
            pinnedCreator: FamilyCreatorPin.pinned(code: code),
            currentUserName: me
        )
        if check.status == .ignoredNotByCreator || check.status == .creatorDeletionPending {
            print("[FamilyDelete] tombstone for \(code) ignored: \(check.status)")
        }
        return check
    }

    /// 資料記錄不在時，這台能不能建新的 `family-<code>`（WP1，審查 snapshot A8）：
    /// * 建立者修復（呼叫端已驗證這台的 Apple ID＝釘住的建立者）→ 可以。
    /// * 釘住的建立者是別的 Apple ID → 不行：建新記錄會讓家庭改掛在這台的 Apple ID 名下。
    /// * 其他（新代碼第一次上傳、舊版升上來還沒釘）→ **重新**查一次標記，沒有標記才建。
    ///   建立者刪除時先寫標記再刪資料記錄，所以在「資料記錄不在」之後再查一定看得到標記，
    ///   不會在建立者刪除的空檔以這台的 Apple ID 讓家庭復活。
    private func mayCreateFamilyRecord(code: String, mode: SyncMode) async -> Bool {
        if mode == .creatorRestore { return true }
        if let pinned = FamilyCreatorPin.pinned(code: code) {
            guard let me = await currentUserRecordName(), me == pinned else { return false }
        }
        return await performRemoteDeletionCheck(code: code).status == .none
    }

    /// WP1 item 3：這台的 Apple ID＝釘住的建立者，遇到不是建立者寫的刪除標記（例如 1.13 的
    /// 成員按了「刪除所有家庭資料」）。
    ///   1. 重新讀標記：已經不在 → 略過；是建立者寫的 → `.deletedByCreator`（照一般已刪除處理）。
    ///   2. 資料記錄不在 → **先**用這台的資料重建（建立者修復，不受標記閘門限制；建新記錄只要 Create）。
    ///   3. 再刪掉標記：_icloud＝Write 成功；Create 時只有寫它的帳號刪得掉 → permissionFailure，
    ///      只在這台忽略（1.16 裝置本來就忽略非建立者的標記，資料記錄在就照常同步）。
    /// 第四輪審查（資料安全 nit）：以前先刪標記、再重建，中間有一兩秒「沒標記、也沒記錄」——1.13／1.16.0 (1)
    /// 的同步遇到 unknownItem 會直接建新記錄、還沒釘住建立者的新版成員重查標記也會放行，記錄就改掛在
    /// 那台的 Apple ID 名下（之後權限退回 Create，建立者反而寫不回、也刪不掉）。先重建就沒有這個空檔：
    /// 重建期間其他裝置看到的是「標記在、記錄不在」（照舊不建），重建後是「標記在、記錄在」（新版忽略標記）。
    /// 任何網路錯誤 → `.failed`：什麼都不清，下次回前景再試。
    func repairForeignDeletion(code: String, family: Family, profiles: [UserProfile], context: ModelContext) async -> ForeignDeletionRepair {
        guard FamilySyncGate.allows(code: code), Self.isICloudSignedIn else { return .failed }
        guard let pinned = FamilyCreatorPin.pinned(code: code),
              let me = await currentUserRecordName(), me == pinned else { return .notCreator }

        let tombstoneName = "family-\(code)-tombstone"
        var tombstonePresent = false
        do {
            let tombstone = try await gateway.fetchFamilyRecord(name: tombstoneName)
            let writers = TombstoneLookup.writers(
                creator: tombstone.creatorUserRecordName,
                lastModifier: tombstone.lastModifiedUserRecordName,
                currentUserName: me
            )
            if writers.contains(pinned) { return .deletedByCreator }
            tombstonePresent = true
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            // 標記已經不在
        } catch {
            print("[FamilyDelete] foreign tombstone repair failed: \(error)")
            return .failed
        }

        var familyRestored = false
        switch await fetchFamilyRecord(code: code) {
        case .found:
            break
        case .failed:
            return .failed
        case .missing:
            while syncInFlight, let running = syncTask {
                _ = await running.value
            }
            let task = startSyncTask(family: family, profiles: profiles, context: context, code: code, mode: .creatorRestore)
            guard await task.value else { return .failed }
            familyRestored = true
        }

        guard tombstonePresent else { return .removed(familyRestored: familyRestored) }
        do {
            try await gateway.deleteRecord(name: tombstoneName)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            // 同時被別台刪掉了
        } catch let error as FamilyCloudError where error.effectiveCode == .permissionFailure {
            return .keptAndIgnored(familyRestored: familyRestored)
        } catch {
            // 記錄已經重建（或本來就在），新版裝置照常同步；標記下次回前景再刪。
            print("[FamilyDelete] foreign tombstone delete failed: \(error)")
            return familyRestored ? .keptAndIgnored(familyRestored: true) : .failed
        }
        return .removed(familyRestored: familyRestored)
    }

    /// 1.16（R1／R3）：這台裝置的 iCloud 帳號是不是這個家庭的建立者。WP1：比對**釘住的
    /// 建立者**（還沒釘就先讀一次 `family-<code>` 釘住）。拿不到 → `.unknown`。只用在說明
    /// 文案與角色推定。
    func creatorRelation(code: String) async -> AppleIDRelation {
        guard Self.isICloudSignedIn, !code.isEmpty else { return .unknown }
        if FamilyCreatorPin.pinned(code: code) == nil {
            _ = await fetchFamilyRecord(code: code)
        }
        let me = await currentUserRecordName()
        return AppleIDRelation.classify(pinnedCreator: FamilyCreatorPin.pinned(code: code), currentUserName: me)
    }

    private enum FamilyRecordFetch {
        case found(FamilyRecordDTO)
        case missing
        case failed(Error)
    }

    /// 讀 `family-<code>`；讀得到就釘住建立者（還沒釘才寫）。
    private func fetchFamilyRecord(code: String) async -> FamilyRecordFetch {
        do {
            let record = try await gateway.fetchFamilyRecord(name: "family-\(code)")
            await pinCreator(of: record, code: code)
            return .found(record)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            return .missing
        } catch {
            return .failed(error)
        }
    }

    /// WP1：把記錄的建立者釘成這個代碼的建立者（`__defaultOwner__` 換成這台帳號的實名）。
    private func pinCreator(of record: FamilyRecordDTO, code: String) async {
        guard FamilyCreatorPin.pinned(code: code) == nil else { return }
        let raw = record.creatorUserRecordName
        let me = raw == CKCurrentUserDefaultName ? await currentUserRecordName() : nil
        FamilyCreatorPin.pinIfAbsent(AppleIDRelation.resolvedName(raw, currentUserName: me), code: code)
    }

    /// 1.17：換了家庭代碼（或第一次同步）時，把上一個家庭留下的 1.17 狀態清掉。
    private func resetFamilyStatusIfCodeChanged(_ code: String) {
        guard familyStatusCode != code else { return }
        familyStatusCode = code
        memberUploadNotAllowed = false
        lastDownloadSyncTime = nil
        familyDataSizeWarning = false
        memberSyncHaltedPinMismatch = false
        memberWaitingForCreatorUpgrade = false
        memberRemovedFromFamily = false
        memberNeedsActivationReview = false
        memberUploadState = .idle
        memberRecordDiagnostic = nil
    }

    /// 1.17：寫回 family-<code> 的錯誤是不是「成員沒有寫入權限」（純判定在 FamilyUploadRejection）。
    /// 只有權限類錯誤才去問這台的 Apple ID，其他錯誤不多打一次 CloudKit。
    private func isMemberUploadRejection(_ error: FamilyCloudError, code: String) async -> Bool {
        let effective = error.effectiveCode ?? .internalError
        guard effective == .permissionFailure || effective == .serverRejectedRequest else { return false }
        let me = await currentUserRecordName()
        let relation = AppleIDRelation.classify(pinnedCreator: FamilyCreatorPin.pinned(code: code), currentUserName: me)
        return FamilyUploadRejection.isMemberUploadRejection(code: effective, relation: relation)
    }

    /// gateway 內也有同一道 `isICloudSignedIn` 守門；兩邊都留著，注入 Fake 的測試才
    /// 模擬得出「這台沒登入 iCloud」。
    private func currentUserRecordName() async -> String? {
        guard Self.isICloudSignedIn else { return nil }
        return await gateway.currentUserRecordName()
    }

    /// 單筆操作的錯誤有時包在 partialFailure 裡。
    /// internal（非 private）：FamilyUploadStatusTests 驗「先拆 partialFailure 再判斷」。
    /// `nonisolated`：gateway（actor）也用同一份邏輯算 `FamilyCloudError.effectiveCode`。
    nonisolated static func effectiveCode(_ error: CKError) -> CKError.Code {
        if error.code == .partialFailure,
           let inner = error.partialErrorsByItemID?.values.first as? CKError {
            return inner.code
        }
        return error.code
    }

    // MARK: - Private Zone Wipe (deleteAllData)

    /// Removes the SwiftData/NSPersistentCloudKitContainer private zone so
    /// that cross-device image data, PIN hashes, and other personal info
    /// mirrored to CloudKit are actually deleted — not just removed locally.
    /// Must run AFTER `markRemoteAsDeleted` succeeded so the public tombstone
    /// is in place (1.16 R7: the delete-whole-family flow stops before this
    /// when the public deletion fails). Never used by "leave / clear only this
    /// device" — that zone is shared by every device on this Apple ID.
    ///
    /// Called unconditionally by the delete-all flow (even when no family
    /// code was ever shared) — `zoneNotFound` counts as success. Returns
    /// `false` on real failures so the UI can offer retry (S2.1.3).
    @discardableResult
    func wipePrivateZone() async -> Bool {
        guard Self.isICloudSignedIn else { return false }
        do {
            // zoneNotFound 在 gateway 內視為成功（already gone — fine）。
            try await gateway.deletePrivateMirrorZone()
            return true
        } catch {
            syncError = String(localized: "清除雲端私有區失敗：\(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Private Helpers

    /// Force-overwrite save — ONLY for the family-deletion sentinel record,
    /// where clobbering is exactly the intent. Snapshot data uploads go
    /// through the conditional-save path in `performSync` instead.
    private func saveOverwritingTombstone(name: String, code: String, issuer: FamilyDeletionMarker.Issuer) async throws {
        try await gateway.saveOverwritingFamilyRecord(name: name, fields: [
            "familyCode": .string(code),
            "updatedAt":  .date(Date()),
            "deviceName": .string(deviceIdentifier),
            "dataJSON":   .data(FamilyDeletionMarker(issuer: issuer, deviceId: deviceIdentifier).encoded())
        ])
    }

    /// Kept as a nested name for existing call sites; the type itself is
    /// file-scope so nonisolated code (FamilyJoinFailure) can match on it.
    typealias SyncError = FamilySyncError
}

enum FamilySyncError: Error, Sendable {
    case invalidData
    case familyDeleted
    case needsUpgrade
}

#if DEBUG
/// 1.17 第 3 個 PR：`CloudKitSyncService.isICloudSignedIn` 的測試覆寫。
///
/// 測試機（模擬器）永遠沒有登入 iCloud——`FileManager.ubiquityIdentityToken` 恆為 nil，
/// 所以 `sync()`／`syncAndWait`／`performRemoteDeletionCheck` 的第一道守門就返回，
/// 注入 Fake gateway 也跑不到任何一行同步邏輯。規格 §12 第 3 列要的「以 Fake 跑的
/// 第一批行為測試」需要這個縫。
///
/// - 預設 `nil`＝**完全沿用 1.16 的判斷**，正式流程一個字都沒變。
/// - 整個型別包在 `#if DEBUG` 裡，Release 建置根本不存在（`isICloudSignedIn` 的
///   函式本體在 Release 下就是原本那一行）。
/// - `nonisolated(unsafe)`：Swift 6 嚴格併發下可變 static 的唯一寫法。只有測試會寫，
///   而且在 `setUp`／`tearDown` 的 MainActor 上寫，不會和同步流程並行改動。
enum ICloudSignInTestOverride {
    nonisolated(unsafe) static var forced: Bool?
}
#endif

/// `markRemoteAsDeleted` 的結果（1.16 R4）。
enum RemoteFamilyDeleteResult: Equatable, Sendable {
    /// 標記在、資料記錄已刪。
    case deleted
    /// 這個 Apple ID 不是資料記錄的建立者：什麼都沒留下（預檢就擋下，或自己寫的標記已撤回）。
    case notPermitted
    /// 網路／CloudKit 錯誤。`cloudUncertain` false＝確定雲端沒有變動（沒寫東西，或標記
    /// 已確認撤回）；true＝可能留下了標記（寫入或撤回的回應沒收到），要重試或撤回才確定。
    case failed(cloudUncertain: Bool)
}

// MARK: - Keychain helper (device-scoped strings)

/// Minimal generic-password store for small identifier strings. Every item
/// is written with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, so it
/// is readable during background sync after the first unlock but never
/// migrates to another device via backup/restore (S2.2.2).
/// All methods fail soft (nil / false) — callers keep a UserDefaults
/// fallback so a broken Keychain can't take sync down.
enum KeychainStore {
    private static let service = "com.austinweng.KidHabitTracker"

    private static func baseQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }

    static func string(for key: String) -> String? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Upserts `value` under `key`. Returns `false` when the Keychain
    /// rejects both the add and the update path.
    @discardableResult
    static func set(_ value: String, for key: String) -> Bool {
        let data = Data(value.utf8)
        var addQuery = baseQuery(for: key)
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess { return true }
        guard addStatus == errSecDuplicateItem else { return false }
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        return SecItemUpdate(baseQuery(for: key) as CFDictionary, update as CFDictionary) == errSecSuccess
    }
}
