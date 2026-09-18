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

    // MARK: - Private

    /// Lazy to avoid the crash path on iOS 26 simulators without an iCloud
    /// account — `CKContainer(identifier:)` trap-asserts at init there. In
    /// production this is accessed on first sync, identical to the previous
    /// eager init timing-wise. `@ObservationIgnored` keeps Observation's
    /// init-accessor macro from trying to synthesize a stored `_publicDB`.
    @ObservationIgnored
    private lazy var container: CKContainer = {
        CKContainer(identifier: "iCloud.com.austinweng.KidHabitTracker")
    }()
    @ObservationIgnored
    private lazy var publicDB: CKDatabase = container.publicCloudDatabase
    private let recordType = "FamilySync"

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

    private init() {}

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
    /// trap-assert（publicDB 的 lazy 註解記載的同一行為，實機也會發生，
    /// Swift catch 接不住）。所以任何要碰 CloudKit 的進入點都必須先過
    /// 這個檢查——ubiquityIdentityToken 不經過 CKContainer，不會 trap。
    /// nonisolated（1.16）：旅行共享引擎（actor）與 gateway 工廠也要在非 MainActor
    /// 的情境守門；FileManager 這個查詢本身執行緒安全。
    nonisolated static var isICloudSignedIn: Bool {
        FileManager.default.ubiquityIdentityToken != nil
    }

    func sync(family: Family, profiles: [UserProfile], context: ModelContext) {
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") {
            syncError = nil
            return
        }
        let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
        guard !code.isEmpty else { return }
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
    private func startSyncTask(family: Family, profiles: [UserProfile], context: ModelContext, code: String) -> Task<Bool, Never> {
        syncInFlight = true
        lastSyncAttempt = Date()
        let task = Task { () -> Bool in
            defer {
                syncInFlight = false
                syncTask = nil
            }
            var uploaded = false
            repeat {
                followUpRequested = false
                uploaded = await performSync(family: family, profiles: profiles, context: context, code: code)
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
    /// 回傳 true = 只有 publicDB.save 真的成功（tombstone、需升級、解析失敗、CKError
    /// 都是 false）——引擎憑它決定要不要宣告自己是 owner。
    func syncAndWait(family: Family, profiles: [UserProfile], context: ModelContext) async -> Bool {
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") { return false }
        let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
        guard !code.isEmpty, Self.isICloudSignedIn else { return false }
        if Task.isCancelled { return false }
        if syncInFlight, let running = syncTask {
            followUpRequested = true
            return await running.value
        }
        let task = startSyncTask(family: family, profiles: profiles, context: context, code: code)
        return await task.value
    }

    /// 回傳 true = 這一輪把 merged 快照上傳成功（conditional save 過了）。
    @discardableResult
    private func performSync(family: Family, profiles: [UserProfile], context: ModelContext, code: String) async -> Bool {
        isSyncing = true
        syncError = nil
        defer { isSyncing = false }

        // Deletion tombstone gate — the family was deleted by its creator;
        // never resurrect it with an upload. ContentView's foreground checks
        // drive the actual local wipe + alert. 1.16 家庭刪除修正（R5）：只有
        // 驗證過的標記才算；被忽略的舊版／對不上建立者的標記不擋同步。
        let deletionStatus = await remoteDeletionStatus(code: code)
        if deletionStatus.isDeleted { return false }

        do {
            // ---- 1. Fetch ------------------------------------------------
            let recordID = CKRecord.ID(recordName: "family-\(code)")
            var serverRecord: CKRecord?
            do {
                serverRecord = try await publicDB.record(for: recordID)
            } catch let ckError as CKError where ckError.code == .unknownItem {
                // brand-new family code — first upload below. 1.16：只有確認「沒有刪除
                // 標記」才建新記錄。有標記（被忽略的、或剛才查不到狀態的）而資料記錄不見，
                // 可能是建立者正好刪掉了——建新記錄會以這台的 Apple ID 復活家庭。
                guard deletionStatus == .none else { return false }
                serverRecord = nil
            }

            var attempt = 0
            while true {
                // ---- 2. Decode + version gate ----------------------------
                if let record = serverRecord {
                    guard let data = record["dataJSON"] as? Data else { throw SyncError.invalidData }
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
                    try SnapshotMergeService.mergeRemote(remote, into: family, context: context)
                }
                syncBlockedNeedsUpgrade = false

                // ---- 4. Upload merged state (conditional save) -----------
                // Re-export AFTER the merge so the upload carries the union.
                let mergedSnapshot = FamilySnapshotData(from: family, profiles: family.profiles ?? profiles)
                let jsonData = try JSONEncoder.snapshotEncoder.encode(mergedSnapshot)

                // Race guard — deleteAllData clears familyCode before tearing
                // down; a late in-flight sync must not resurrect the family.
                guard UserDefaults.standard.string(forKey: "familyCode") == code else { return false }

                let record = serverRecord ?? CKRecord(recordType: recordType, recordID: recordID)
                record["familyCode"] = code as NSString
                record["dataJSON"]   = jsonData as NSData
                record["updatedAt"]  = Date() as NSDate
                record["deviceName"] = deviceIdentifier as NSString

                do {
                    _ = try await publicDB.save(record)   // default policy: fails on stale change tag
                    lastSyncTime = Date()
                    return true
                } catch let ckError as CKError where ckError.code == .serverRecordChanged {
                    // Someone uploaded between our fetch and save. Take their
                    // copy, merge again, save again — bounded retries.
                    attempt += 1
                    guard attempt <= Self.maxConflictRetries, let fresher = ckError.serverRecord else {
                        throw ckError
                    }
                    serverRecord = fresher
                    continue
                }
            }
        } catch let ckError as CKError where ckError.code == .serverRejectedRequest {
            // CloudKit Production schema not yet deployed — developer action needed.
            syncError = String(localized: "雲端服務設定中，請稍後再試或聯絡開發者")
        } catch {
            syncError = String(localized: "同步失敗：\(error.localizedDescription)")
        }
        return false
    }

    // MARK: - Fetch (join flow)

    /// Fetches and decodes the snapshot stored under `code`.
    /// Throws `SyncError.familyDeleted` if a *verified* deletion tombstone is
    /// present (1.16 R5: ignored legacy/unverified tombstones do not block a
    /// join), `SyncError.needsUpgrade` if the record was written by a newer
    /// app, and `CKError.unknownItem` if no record exists. Callers map errors
    /// through `FamilyJoinFailure` (R6).
    func fetchSnapshot(code: String) async throws -> FamilySnapshotData {
        if await remoteDeletionStatus(code: code).isDeleted {
            throw SyncError.familyDeleted
        }
        let recordID = CKRecord.ID(recordName: "family-\(code)")
        let record   = try await publicDB.record(for: recordID)
        guard let data = record["dataJSON"] as? Data else { throw SyncError.invalidData }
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
    ///   1. upsert `family-<code>-tombstone`，dataJSON 帶 v2 標記
    ///      `{"v":2,"issuer":…,"deviceId":…,"issuedAt":…}`（既有 BYTES 欄位，
    ///      不改 Production schema）。
    ///   2. 刪 `family-<code>` 資料記錄（unknownItem＝已經不在，算成功）。
    ///   3. 第 2 步失敗 → **回滾**：刪掉第 1 步剛寫的標記再回報失敗——不能留下「標記
    ///      在、資料也在」讓其他裝置自己把自己清空（事故就是這樣）。
    ///
    /// 公開庫權限是 _icloud＝Create、_creator＝Write：
    /// * 別的 Apple ID 已經建過一筆標記（例如 1.13 的成員寫的）→ 第 1 步改寫會拿到
    ///   permissionFailure；照樣做第 2 步——建立者刪得掉資料記錄，那筆舊標記＋資料記錄
    ///   不在＝其他裝置視為已刪除（RemoteDeletionStatus.deletedLegacy）。這時沒有自己
    ///   寫的標記可回滾。
    /// * 第 2 步 permissionFailure＝這個 Apple ID 不是資料記錄的建立者 → `.notPermitted`，
    ///   UI 引導改用「離開家庭並清除這台裝置」。
    ///
    /// 不在這裡碰私有 zone 與旅行 zone：呼叫端只有在這一步成功後才繼續（R7）。
    func markRemoteAsDeleted(code: String, issuer: FamilyDeletionMarker.Issuer) async -> RemoteFamilyDeleteResult {
        guard !code.isEmpty else { return .deleted }
        // 未登入 iCloud：不碰 CKContainer（init 會 trap）。回 failed 讓呼叫端的
        // 「雲端刪除失敗 → 重試／仍要刪除本機」既有流程接手。
        guard Self.isICloudSignedIn else { return .failed }
        isSyncing = true
        syncError = nil
        defer { isSyncing = false }

        let tombstoneID = CKRecord.ID(recordName: "family-\(code)-tombstone")
        var wroteTombstone = false
        do {
            let tombstone = CKRecord(recordType: recordType, recordID: tombstoneID)
            tombstone["familyCode"] = code as NSString
            tombstone["updatedAt"]  = Date() as NSDate
            tombstone["deviceName"] = deviceIdentifier as NSString
            tombstone["dataJSON"]   = FamilyDeletionMarker(issuer: issuer, deviceId: deviceIdentifier).encoded() as NSData
            try await saveOverwriting(tombstone)
            wroteTombstone = true
        } catch let ckError as CKError where Self.effectiveCode(ckError) == .permissionFailure {
            // 另一個 Apple ID 建的標記已經在了：改不動也刪不掉，照樣去刪資料記錄。
        } catch {
            syncError = String(localized: "刪除雲端資料失敗：\(error.localizedDescription)")
            return .failed
        }

        let dataID = CKRecord.ID(recordName: "family-\(code)")
        do {
            _ = try await publicDB.deleteRecord(withID: dataID)
        } catch let ckError as CKError where Self.effectiveCode(ckError) == .unknownItem {
            // already gone
        } catch {
            if wroteTombstone {
                do {
                    _ = try await publicDB.deleteRecord(withID: tombstoneID)
                } catch {
                    // 回滾失敗：標記留著，但資料記錄還在——其他 1.16 裝置只在標記與資料
                    // 記錄出自同一個 Apple ID 時才採信（RemoteDeletionStatus）。重試會再
                    // 走一次完整流程。
                    print("[FamilyDelete] tombstone rollback failed: \(error)")
                }
            }
            if let ckError = error as? CKError, Self.effectiveCode(ckError) == .permissionFailure {
                return .notPermitted
            }
            syncError = String(localized: "刪除雲端資料失敗：\(error.localizedDescription)")
            return .failed
        }

        lastSyncTime = Date()
        return .deleted
    }

    /// 1.16（R5）：取代 1.13 的 `isRemotelyDeleted -> Bool`。先查標記；有標記才查資料
    /// 記錄，交給 `RemoteDeletionStatus.classify` 決定（矩陣見 FamilyMembership.swift
    /// 與 spec）。網路錯誤一律 `.checkFailed`（isDeleted＝false，沿用 fail-safe）。
    func remoteDeletionStatus(code: String) async -> RemoteDeletionStatus {
        // 未登入 iCloud：cold start / 回前景都會經過這裡，守門避免
        // 「加入家庭後登出 iCloud」的裝置一開 app 就 trap。
        guard Self.isICloudSignedIn else { return .none }
        guard !code.isEmpty else { return .none }

        let tombstone: TombstoneLookup
        do {
            let record = try await publicDB.record(for: CKRecord.ID(recordName: "family-\(code)-tombstone"))
            tombstone = .found(
                marker: FamilyDeletionMarker.decode(record["dataJSON"] as? Data),
                creatorName: record.creatorUserRecordID?.recordName
            )
        } catch let ckError as CKError where Self.effectiveCode(ckError) == .unknownItem {
            return .none
        } catch {
            return .checkFailed
        }

        let familyRecord: FamilyRecordLookup
        do {
            let record = try await publicDB.record(for: CKRecord.ID(recordName: "family-\(code)"))
            familyRecord = .found(creatorName: record.creatorUserRecordID?.recordName)
        } catch let ckError as CKError where Self.effectiveCode(ckError) == .unknownItem {
            familyRecord = .missing
        } catch {
            familyRecord = .failed
        }

        let status = RemoteDeletionStatus.classify(tombstone: tombstone, familyRecord: familyRecord)
        if status == .ignoredLegacy || status == .ignoredUnverified {
            print("[FamilyDelete] tombstone for \(code) ignored: \(status)")
        }
        return status
    }

    /// 1.16（R1／R3）：這台裝置的 iCloud 帳號是不是 `family-<code>` 資料記錄的建立者。
    /// 拿不到（未登入、離線、記錄不存在）→ `.unknown`，呼叫端一律比照同 Apple ID。
    func creatorRelation(code: String) async -> AppleIDRelation {
        guard Self.isICloudSignedIn, !code.isEmpty else { return .unknown }
        let creatorName: String?
        do {
            let record = try await publicDB.record(for: CKRecord.ID(recordName: "family-\(code)"))
            creatorName = record.creatorUserRecordID?.recordName
        } catch {
            return .unknown
        }
        if creatorName == CKCurrentUserDefaultName { return .sameAsCreator }
        let currentUserName = try? await container.userRecordID().recordName
        return AppleIDRelation.classify(recordCreatorName: creatorName, currentUserName: currentUserName)
    }

    /// 單筆操作的錯誤有時包在 partialFailure 裡。
    private static func effectiveCode(_ error: CKError) -> CKError.Code {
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
    /// when the public deletion fails). Also used, best-effort, by the
    /// different-Apple-ID "leave and clear this device" path — never by the
    /// same-Apple-ID path (that zone is shared with the creator's device).
    ///
    /// Called unconditionally by the delete-all flow (even when no family
    /// code was ever shared) — `zoneNotFound` counts as success. Returns
    /// `false` on real failures so the UI can offer retry (S2.1.3).
    @discardableResult
    func wipePrivateZone() async -> Bool {
        guard Self.isICloudSignedIn else { return false }
        let privateDB = CKContainer(identifier: "iCloud.com.austinweng.KidHabitTracker")
            .privateCloudDatabase
        let zoneID = CKRecordZone.ID(zoneName: "com.apple.coredata.cloudkit.zone")
        do {
            _ = try await privateDB.deleteRecordZone(withID: zoneID)
            return true
        } catch let ckError as CKError where ckError.code == .zoneNotFound {
            return true   // already gone — fine
        } catch {
            syncError = String(localized: "清除雲端私有區失敗：\(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Private Helpers

    /// Force-overwrite save — ONLY for the family-deletion sentinel record,
    /// where clobbering is exactly the intent. Snapshot data uploads go
    /// through the conditional-save path in `performSync` instead.
    private func saveOverwriting(_ record: CKRecord) async throws {
        do {
            _ = try await publicDB.save(record)
        } catch let ckError as CKError where ckError.code == .serverRecordChanged {
            guard let server = ckError.serverRecord else { throw ckError }
            for key in record.allKeys() {
                server[key] = record[key]
            }
            _ = try await publicDB.save(server)
        }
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

/// `markRemoteAsDeleted` 的結果（1.16 R4）。
enum RemoteFamilyDeleteResult: Equatable, Sendable {
    /// 標記在、資料記錄已刪。
    case deleted
    /// 這個 Apple ID 不是資料記錄的建立者（刪除被拒）；自己寫的標記已回滾。
    case notPermitted
    /// 網路／CloudKit 錯誤；自己寫的標記已嘗試回滾。
    case failed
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
