// STUB — 合併時以 E 的版本為準
//
// 1.16 PR2-U：旅行回憶家庭共享的契約型別（TRAVEL_SHARE_1.16_SPEC 決策 9）。
// 這份是 UI 端的 STUB，只保證與 E（同步引擎）約定的型別、名稱與簽名一致，
// 讓設定頁／旅行頁的 UI 能獨立編譯與截圖；合併時整檔以 E 的版本覆蓋。
// UI 只透過 TravelShareStatus.shared 讀狀態、透過 TravelShareEngine.shared
// 觸發動作，不直接碰 CloudKit。
import Foundation
import Observation

// MARK: - 角色／階段／錯誤

/// 這台裝置在家庭共享區域裡的角色。
enum TravelShareRole: String, Codable, Sendable {
    /// 尚未啟用（沒有家庭代碼、未登入 iCloud，或還沒跑過第一輪）。
    case none
    /// 我是建立共享的那位家長（zone 在我的私有庫，照片佔我的 iCloud 空間）。
    case owner
    /// 我已加入另一位家長建立的共享。
    case participant
}

/// 同步引擎目前的階段（UI 狀態列與設定頁共用）。
enum TravelSharePhase: Sendable, Equatable {
    /// 功能已關閉（設定開關或 iCloud 同步關閉）。
    case disabled
    /// 沒事做／上一輪已完成。
    case idle
    /// 快照裡還沒有分享 URL：等 owner 候選裝置開 App 建好共享。
    case waitingForOwner
    /// 同步中；progress 是 0…1 的整體進度（nil = 還不知道總量）。
    case syncing(progress: Double?)
    /// 上一輪失敗，停在這裡等使用者處理或下次觸發。
    case error(TravelShareError)
}

/// 對使用者有意義的錯誤分類（引擎把 CKError 對照到這裡）。
enum TravelShareError: Error, Sendable, Equatable {
    case notSignedIn
    case network
    /// 建立共享的家長 iCloud 空間不足（participant 存不進 owner 的 zone）。
    case ownerQuotaExceeded
    /// 我自己的 iCloud 空間不足（owner 自己上傳失敗）。
    case myQuotaExceeded
    case permissionDenied
    /// 讀到更新版本的紀錄（schemaVersion 閘門）。
    case schemaNewer
    /// 共享區域不存在（owner 刪了 zone）。
    case zoneMissing
    case unknown(String)
}

extension TravelShareError {
    // 文案 key 與 E 的版本逐字對齊（E 的 add_travel_share_strings.py，共用 scratchpad），
    // 讓合併時 Localizable.xcstrings 的 16 個錯誤字串完全相同、不留孤兒 key。

    /// 一句話標題（狀態列、設定頁錯誤卡）。
    var localizedTitle: String {
        switch self {
        case .notSignedIn: return String(localized: "尚未登入 iCloud")
        case .network: return String(localized: "網路連線不穩")
        case .ownerQuotaExceeded: return String(localized: "對方的 iCloud 空間不足")
        case .myQuotaExceeded: return String(localized: "你的 iCloud 空間不足")
        case .permissionDenied: return String(localized: "沒有共享權限")
        case .schemaNewer: return String(localized: "需要更新 App")
        case .zoneMissing: return String(localized: "共享區域不存在")
        case .unknown: return String(localized: "旅行共享同步失敗")
        }
    }

    /// 該怎麼辦（設定頁錯誤卡的說明行）。
    var localizedHint: String {
        switch self {
        case .notSignedIn:
            return String(localized: "請到「設定」最上方登入 Apple 帳號並啟用 iCloud，旅行回憶才能全家共享。")
        case .network:
            return String(localized: "請檢查網路連線，稍後會自動重試。")
        case .ownerQuotaExceeded:
            return String(localized: "旅行照片存在建立共享那位家長的 iCloud。請他清理空間或升級方案後，再重新同步。")
        case .myQuotaExceeded:
            return String(localized: "旅行照片存在你的 iCloud。請清理空間或升級方案後，再重新同步。")
        case .permissionDenied:
            return String(localized: "這個家庭的共享區域不接受你的寫入，請確認家庭代碼正確，或請建立共享的家長重新開啟共享。")
        case .schemaNewer:
            return String(localized: "另一位家長的 App 比較新，請到 App Store 更新後再同步。")
        case .zoneMissing:
            return String(localized: "建立共享的家長可能已刪除資料；下一次同步會嘗試重新建立共享區域。")
        case .unknown(let message):
            return String(localized: "同步失敗：\(message)")
        }
    }
}

// MARK: - 參與者

/// CKShare 參與者的值型別投影（跨 actor 只傳這個，不傳 CKShare.Participant）。
struct TravelShareParticipant: Identifiable, Sendable, Equatable {
    /// participant 的使用者記錄名（CKRecord.ID.recordName）。
    let id: String
    let isOwner: Bool
    let isMe: Bool
    /// "pending" / "accepted" / "removed" / "unknown"（CKShare.ParticipantAcceptanceStatus 的字串）。
    let acceptanceStatus: String
    /// "readWrite" / "readOnly" / "none" / "unknown"（CKShare.ParticipantPermission 的字串）。
    let permission: String
}

// MARK: - 狀態（主執行緒單例，UI 唯一的讀取來源）

@MainActor
@Observable
final class TravelShareStatus {
    static let shared = TravelShareStatus()

    var role: TravelShareRole = .none
    var phase: TravelSharePhase = .idle
    var participantCount: Int = 0
    var lastSyncAt: Date?
    var pendingUploadCount: Int = 0
    var pendingDownloadCount: Int = 0

    init() {}
}

// MARK: - 設定（UserDefaults）

enum TravelShareSettings {
    /// 「旅行回憶家庭共享」開關；缺值＝true。
    static let enabledKey = "travelShareEnabled"
    /// 「使用行動網路下載照片」；缺值＝false（預設只走 Wi-Fi）。
    static let allowsCellularKey = "travelShareAllowsCellular"

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var allowsCellular: Bool {
        get { UserDefaults.standard.object(forKey: allowsCellularKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: allowsCellularKey) }
    }
}

// MARK: - 觸發原因

enum TravelShareSyncReason: Sendable {
    case appForeground
    case travelPageOpened
    case localChange
    case settingsChanged
    case manual
}
