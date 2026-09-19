import CloudKit
import SwiftData

@MainActor
final class CloudKitSharingService {
    static let shared = CloudKitSharingService()

    /// Lazy＋前置守門（1.12.1）：未登入 iCloud 的裝置上 CKContainer(identifier:)
    /// 可能在 init 直接 trap-assert，所以永遠先過 isICloudSignedIn 再碰它。
    private lazy var ckContainer: CKContainer =
        CKContainer(identifier: KidHabitTrackerApp.iCloudContainerID)

    private init() {}

    // MARK: - Check iCloud Status

    func checkAccountStatus() async -> Bool {
        guard CloudKitSyncService.isICloudSignedIn else { return false }
        do {
            let status = try await ckContainer.accountStatus()
            return status == .available
        } catch {
            return false
        }
    }

    /// Snapshot of iCloud connectivity for diagnostics on the settings page.
    struct SyncDiagnostics {
        var accountStatusText: String
        var isAccountAvailable: Bool
        var zoneExists: Bool
        var summary: String
        var hint: String?
    }

    func fetchSyncDiagnostics() async -> SyncDiagnostics {
        // 0. 未登入 iCloud：不碰 CKContainer（init 會 trap），直接回報狀態。
        guard CloudKitSyncService.isICloudSignedIn else {
            return SyncDiagnostics(
                accountStatusText: String(localized: "未登入"),
                isAccountAvailable: false,
                zoneExists: false,
                summary: String(localized: "尚未登入 iCloud，資料僅保存在本機"),
                hint: String(localized: "請到「設定」最上方登入 Apple 帳號並啟用 iCloud，即可跨裝置同步。")
            )
        }
        // 1. Account status
        let accountStatusText: String
        let isAvailable: Bool
        do {
            let status = try await ckContainer.accountStatus()
            isAvailable = status == .available
            accountStatusText = Self.accountStatusDescription(status)
        } catch {
            return SyncDiagnostics(
                accountStatusText: String(localized: "讀取失敗"),
                isAccountAvailable: false,
                zoneExists: false,
                summary: String(localized: "無法聯繫 iCloud：\(error.localizedDescription)"),
                hint: String(localized: "請檢查網路連線，並確認 iCloud 已在系統設定中登入。")
            )
        }

        guard isAvailable else {
            return SyncDiagnostics(
                accountStatusText: accountStatusText,
                isAccountAvailable: false,
                zoneExists: false,
                summary: String(localized: "iCloud 帳號未就緒"),
                hint: String(localized: "請到「系統設定 → Apple ID → iCloud」確認已登入並啟用此 App。")
            )
        }

        // 2. Zone status — SwiftData uses "com.apple.coredata.cloudkit.zone"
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
                summary: String(localized: "無法讀取 iCloud 資料庫：\(error.localizedDescription)"),
                hint: String(localized: "可能是首次同步還在進行中，請等 1–2 分鐘後再試。")
            )
        }

        if !zoneExists {
            return SyncDiagnostics(
                accountStatusText: accountStatusText,
                isAccountAvailable: true,
                zoneExists: false,
                summary: String(localized: "iCloud 尚未建立同步區域"),
                hint: String(localized: """
                可能原因：
                1. 這是 TestFlight/App Store 版本，但 CloudKit Schema 尚未部署到 Production 環境
                2. 或是初次同步還在進行中，請稍候 1–2 分鐘再檢查
                3. 確認上一步「啟用 iCloud 同步」已開啟並重開 App
                """)
            )
        }

        return SyncDiagnostics(
            accountStatusText: accountStatusText,
            isAccountAvailable: true,
            zoneExists: true,
            summary: String(localized: "iCloud 已連線，同步區域已建立"),
            hint: String(localized: "本機已儲存的資料會在數秒到數分鐘內推送到其他裝置。")
        )
    }

    private static func accountStatusDescription(_ status: CKAccountStatus) -> String {
        switch status {
        case .available: return String(localized: "已登入")
        case .noAccount: return String(localized: "未登入")
        case .restricted: return String(localized: "受限制")
        case .couldNotDetermine: return String(localized: "無法判斷")
        case .temporarilyUnavailable: return String(localized: "暫時無法使用")
        @unknown default: return String(localized: "未知 (\(status.rawValue))")
        }
    }

    // MARK: - Local-store diagnostics text (1.13 #2)

    /// ModelContainer 工廠寫入「本機儲存」診斷字串用。以工廠「實際要求」的模式
    /// 為準，不再對 String(describing: cloudKitMode) 做子字串比對——.none 的
    /// 描述是「CloudKitDatabase(_automatic: false, _none: true, …)」，也含
    /// "automatic"，舊法把 .none（模擬器、關閉 iCloud 同步的實機）永遠報成
    /// 「CloudKit 已啟用 (.automatic)」，排查同步問題時會誤導。
    nonisolated static func cloudKitStatusText(isAutomatic: Bool, skippedReason: String?) -> String {
        if isAutomatic {
            return String(localized: "CloudKit 已啟用 (.automatic)")
        }
        return String(localized: "CloudKit 未啟用: \(skippedReason ?? String(localized: "未知原因"))")
    }
}
