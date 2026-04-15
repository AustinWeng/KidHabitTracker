import CloudKit
import SwiftData

// MARK: - CKError friendly messages

extension CKError {
    /// Returns a user-facing Chinese description for common CloudKit error codes.
    var chineseFriendlyMessage: String {
        switch code {
        case .notAuthenticated:
            return "請先在設定中登入 iCloud 帳號，才能使用共享功能。"
        case .networkUnavailable, .networkFailure:
            return "網路連線失敗，請確認網路狀態後重試。"
        case .quotaExceeded:
            return "iCloud 儲存空間不足，請前往「設定 > iCloud > 管理儲存空間」釋放空間後重試。"
        case .userDeletedZone:
            return "iCloud 同步區域已被刪除，請刪除並重新安裝 App 以重設資料。"
        case .permissionFailure:
            return "沒有 iCloud 共享權限，請確認 App 的 iCloud 設定。"
        case .serverRejectedRequest:
            // Usually schema not deployed or first-run without synced data.
            return "iCloud 還沒準備好共享。請確認已開啟 iCloud 同步，並先完成一次任務以觸發初次同步後再試。"
        case .serviceUnavailable:
            return "iCloud 服務目前不可用，請稍後再試。"
        case .zoneNotFound:
            return "iCloud 資料尚未同步完成，請稍後 1–2 分鐘再試。"
        default:
            return "共享設定失敗（錯誤碼 \(code.rawValue)），請稍後再試。"
        }
    }
}

enum CloudKitSharingError: LocalizedError {
    case zoneNotFound
    case shareCreationFailed
    case notAuthenticated

    var errorDescription: String? {
        switch self {
        case .zoneNotFound:
            return "iCloud 還沒完成初次同步。請先在「設定」中啟用 iCloud 同步，完成一個任務後稍等 1–2 分鐘再試。"
        case .shareCreationFailed: return "建立分享失敗，請稍後再試。"
        case .notAuthenticated: return "請先登入 iCloud 帳號。"
        }
    }
}

@MainActor
final class CloudKitSharingService {
    static let shared = CloudKitSharingService()

    private let ckContainer: CKContainer

    private init() {
        ckContainer = CKContainer(identifier: KidHabitTrackerApp.iCloudContainerID)
    }

    // MARK: - Check iCloud Status

    func checkAccountStatus() async -> Bool {
        do {
            let status = try await ckContainer.accountStatus()
            return status == .available
        } catch {
            return false
        }
    }

    /// Snapshot of iCloud connectivity for diagnostics on the settings page.
    /// Lets the user tell the difference between "not signed in" vs
    /// "SwiftData zone not created yet" vs "schema not deployed to Production"
    /// — otherwise all three symptoms look identical.
    struct SyncDiagnostics {
        /// Raw CKAccountStatus converted to a human string.
        var accountStatusText: String
        /// Whether CKAccountStatus == .available.
        var isAccountAvailable: Bool
        /// Whether the SwiftData/CloudKit zone exists in the user's Private DB.
        /// `false` usually means SwiftData hasn't finished its first CloudKit
        /// push yet, OR iCloud sync is locally disabled.
        var zoneExists: Bool
        /// One line summary suitable for showing in the UI.
        var summary: String
        /// Longer hint for the user to act on (e.g. "deploy schema").
        var hint: String?
    }

    func fetchSyncDiagnostics() async -> SyncDiagnostics {
        // 1. Account status
        let accountStatusText: String
        let isAvailable: Bool
        do {
            let status = try await ckContainer.accountStatus()
            isAvailable = status == .available
            accountStatusText = Self.accountStatusDescription(status)
        } catch {
            return SyncDiagnostics(
                accountStatusText: "讀取失敗",
                isAccountAvailable: false,
                zoneExists: false,
                summary: "無法聯繫 iCloud：\(error.localizedDescription)",
                hint: "請檢查網路連線，並確認 iCloud 已在系統設定中登入。"
            )
        }

        guard isAvailable else {
            return SyncDiagnostics(
                accountStatusText: accountStatusText,
                isAccountAvailable: false,
                zoneExists: false,
                summary: "iCloud 帳號未就緒",
                hint: "請到「系統設定 → Apple ID → iCloud」確認已登入並啟用此 App。"
            )
        }

        // 2. Zone status — SwiftData/NSPersistentCloudKitContainer 使用的 zone
        // 名稱固定是 "com.apple.coredata.cloudkit.zone"。
        var zoneExists = false
        do {
            let zones = try await ckContainer.privateCloudDatabase.allRecordZones()
            zoneExists = zones.contains {
                $0.zoneID.zoneName == "com.apple.coredata.cloudkit.zone"
            }
        } catch {
            return SyncDiagnostics(
                accountStatusText: accountStatusText,
                isAccountAvailable: true,
                zoneExists: false,
                summary: "無法讀取 iCloud 資料庫：\(error.localizedDescription)",
                hint: "可能是首次同步還在進行中，請等 1–2 分鐘後再試。"
            )
        }

        if !zoneExists {
            return SyncDiagnostics(
                accountStatusText: accountStatusText,
                isAccountAvailable: true,
                zoneExists: false,
                summary: "iCloud 尚未建立同步區域",
                hint: """
                可能原因：
                1. 這是 TestFlight/App Store 版本，但 CloudKit Schema 尚未部署到 Production 環境
                2. 或是初次同步還在進行中，請稍候 1–2 分鐘再檢查
                3. 確認上一步「啟用 iCloud 同步」已開啟並重開 App
                """
            )
        }

        return SyncDiagnostics(
            accountStatusText: accountStatusText,
            isAccountAvailable: true,
            zoneExists: true,
            summary: "iCloud 已連線，同步區域已建立",
            hint: "本機已儲存的資料會在數秒到數分鐘內推送到其他裝置。"
        )
    }

    private static func accountStatusDescription(_ status: CKAccountStatus) -> String {
        switch status {
        case .available: return "已登入"
        case .noAccount: return "未登入"
        case .restricted: return "受限制"
        case .couldNotDetermine: return "無法判斷"
        case .temporarilyUnavailable: return "暫時無法使用"
        @unknown default: return "未知 (\(status.rawValue))"
        }
    }

    // MARK: - Create or Fetch Share

    func getOrCreateShare() async throws -> CKShare {
        let privateDB = ckContainer.privateCloudDatabase

        // Find the SwiftData/CoreData zone. If it isn't there yet, SwiftData
        // hasn't finished its initial CloudKit push — surface a clear error
        // rather than letting CloudKit reject a save into a missing zone
        // (which comes back as the opaque `serverRejectedRequest`).
        let zones = try await privateDB.allRecordZones()
        guard let cdZone = zones.first(where: {
            $0.zoneID.zoneName == "com.apple.coredata.cloudkit.zone"
        }) else {
            throw CloudKitSharingError.zoneNotFound
        }

        // Check if a share already exists for this zone
        if let existing = try await fetchExistingShare(in: cdZone.zoneID, database: privateDB) {
            return existing
        }

        // Create a zone-wide share
        let share = CKShare(recordZoneID: cdZone.zoneID)
        share[CKShare.SystemFieldKey.title] = "點點任務" as CKRecordValue
        share[CKShare.SystemFieldKey.shareType] = "com.austinweng.KidHabitTracker.family" as CKRecordValue

        let result = try await privateDB.modifyRecords(saving: [share], deleting: [])
        for (_, saveResult) in result.saveResults {
            let saved = try saveResult.get()
            if let savedShare = saved as? CKShare {
                return savedShare
            }
        }

        throw CloudKitSharingError.shareCreationFailed
    }

    // MARK: - Fetch Existing Share

    private func fetchExistingShare(
        in zoneID: CKRecordZone.ID,
        database: CKDatabase
    ) async throws -> CKShare? {
        let predicate = NSPredicate(value: true)
        let query = CKQuery(recordType: "cloudkit.share", predicate: predicate)

        do {
            let (results, _) = try await database.records(
                matching: query,
                inZoneWith: zoneID,
                resultsLimit: 1
            )
            for (_, result) in results {
                if let record = try? result.get(), let share = record as? CKShare {
                    return share
                }
            }
        } catch {
            // No existing share found
        }
        return nil
    }

    // MARK: - Remove Share (Stop Sharing)

    func removeShare() async throws {
        let privateDB = ckContainer.privateCloudDatabase
        let zones = try await privateDB.allRecordZones()
        guard let cdZone = zones.first(where: {
            $0.zoneID.zoneName == "com.apple.coredata.cloudkit.zone"
        }) else { return }

        if let share = try await fetchExistingShare(in: cdZone.zoneID, database: privateDB) {
            _ = try await privateDB.modifyRecords(saving: [], deleting: [share.recordID])
        }
    }

    // MARK: - Share Participants

    func getShareParticipants() async -> [CKShare.Participant] {
        let privateDB = ckContainer.privateCloudDatabase
        do {
            let zones = try await privateDB.allRecordZones()
            guard let cdZone = zones.first(where: {
                $0.zoneID.zoneName == "com.apple.coredata.cloudkit.zone"
            }) else { return [] }

            if let share = try await fetchExistingShare(in: cdZone.zoneID, database: privateDB) {
                return share.participants
            }
        } catch {}
        return []
    }

    // MARK: - Accept Incoming Share

    func acceptShare(metadata: CKShare.Metadata) async throws {
        try await ckContainer.accept(metadata)
    }

    // MARK: - CKContainer accessor for UICloudSharingController

    var container: CKContainer { ckContainer }
}
