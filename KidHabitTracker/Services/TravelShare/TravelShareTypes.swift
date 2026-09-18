import Foundation
import Observation

// MARK: - 旅行回憶家庭共享（1.16 PR2）：兩人共用契約
//
// 這個檔案是引擎（E）與 UI（U）之間的契約：enum／struct／狀態物件／設定 key
// 一字不差照 PR2 分工說明。UI 只透過 `TravelShareStatus.shared` 讀狀態、
// 透過 `TravelShareEngine.shared` 觸發動作；引擎只透過 `TravelShareStatus`
// 回報。所有型別都是值型別或 @MainActor 物件，跨 actor 傳遞安全。

/// 第二個 iCloud 容器（TRAVEL_SHARE_1.16_SPEC 決策 1）。1.16 起已列在 entitlements
///（project.yml → KidHabitTracker.entitlements）並以 TRAVEL_SHARE_CONTAINER_READY
/// 旗標讓引擎建 CKContainer；Developer Portal 的容器與 App ID 掛載由協調者處理。
/// 程式碼一律經這個常數引用，entitlements 的字串必須與它一字不差。
enum TravelShareContainer {
    static let identifier = "iCloud.com.austinweng.KidHabitTracker.travel"

    /// 共享 zone 的名稱：一個家庭代碼一個 zone（owner 私有庫），participant 端
    /// 的 zoneID 同名、ownerName 為 owner 的 user record name。
    static func zoneName(familyCode: String) -> String {
        "TravelShare-\(familyCode)"
    }
}

/// CKRecord 上 `schemaVersion` 欄位的目前版本。讀到更高版本的記錄→忽略、不刪
/// 本機、不回推（決策二「schemaVersion 閘門」）。Production 一旦部署，欄位型別
/// 不能改，只能加欄位並 bump 這裡。
enum TravelShareSchema {
    static let version = 1
}

// MARK: - 角色／階段／錯誤

enum TravelShareRole: String, Codable, Sendable {
    case none
    case owner
    case participant
}

enum TravelSharePhase: Sendable, Equatable {
    /// 開關關閉、未登入 iCloud、沒有家庭代碼、或在模擬器／單元測試中。
    case disabled
    case idle
    /// participant 已看到分享 URL 但還無法加入（owner 的 zone 尚未建好／
    /// share 尚未接受成功／自己才剛被加進去）；下一輪再試。
    case waitingForOwner
    case syncing(progress: Double?)
    case error(TravelShareError)
}

enum TravelShareError: Error, Sendable, Equatable {
    case notSignedIn
    case network
    /// 照片存在建立共享那位家長的 iCloud；他的空間滿了，我這邊也存不進去。
    case ownerQuotaExceeded
    /// 我就是 owner，我的 iCloud 空間滿了。
    case myQuotaExceeded
    case permissionDenied
    /// 另一台裝置跑的是更新的 App 版本，寫出的記錄這一版看不懂。
    case schemaNewer
    /// 共享區域不存在（owner 刪除了所有資料，或 zone 還沒建好）。
    case zoneMissing
    /// 建立共享的家長把我移出了共享（zone 從共享庫消失、share 本身還在）：
    /// 不再自動重新加入，直到使用者重新輸入家庭代碼。
    case removedByOwner
    case unknown(String)

    /// 標題（狀態列／設定頁診斷用）。key comment 前綴「旅行共享：」。
    var localizedTitle: String {
        switch self {
        case .notSignedIn:        return String(localized: "尚未登入 iCloud")
        case .network:            return String(localized: "網路連線不穩")
        case .ownerQuotaExceeded: return String(localized: "對方的 iCloud 空間不足")
        case .myQuotaExceeded:    return String(localized: "你的 iCloud 空間不足")
        case .permissionDenied:   return String(localized: "沒有共享權限")
        case .schemaNewer:        return String(localized: "需要更新 App")
        case .zoneMissing:        return String(localized: "共享區域不存在")
        case .removedByOwner:     return String(localized: "已被移出共享")
        case .unknown:            return String(localized: "旅行共享同步失敗")
        }
    }

    /// 提示（怎麼辦）。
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
        case .removedByOwner:
            return String(localized: "建立共享的家長已將你移出共享；重新輸入家庭代碼可以再加入。")
        case .unknown(let detail):
            return String(localized: "同步失敗：\(detail)")
        }
    }
}

// MARK: - 參與者

struct TravelShareParticipant: Identifiable, Sendable, Equatable {
    /// participant 的 user record name（CKShare.Participant.userIdentity.userRecordID）。
    let id: String
    let isOwner: Bool
    let isMe: Bool
    /// CKShare.Participant.AcceptanceStatus 的字串（pending／accepted／removed／unknown）。
    let acceptanceStatus: String
    /// CKShare.Participant.Permission 的字串（none／readOnly／readWrite／unknown）。
    let permission: String
}

// MARK: - 狀態（UI 唯一讀取點）

/// 引擎回報、UI 觀察。所有欄位只在 MainActor 上改（引擎 hop 過來寫）。
@MainActor
@Observable
final class TravelShareStatus {
    static let shared = TravelShareStatus()

    var role: TravelShareRole = .none
    var phase: TravelSharePhase = .disabled
    var participantCount: Int = 0
    var lastSyncAt: Date?
    var pendingUploadCount: Int = 0
    var pendingDownloadCount: Int = 0
    /// 行動網路政策擋下了照片上傳／下載（不算同步失敗）：狀態列提示「等待 Wi-Fi」。
    var isWaitingForWiFi: Bool = false
    /// 引擎套用遠端刪除時刪掉的旅行／地點／照片 id（累積）。開著旅程詳情／地點卡
    /// 的畫面用它判斷「我正在看的東西已被另一位家長刪了」，避免再碰失效的 model。
    var remoteDeletedIDs: Set<UUID> = []

    init() {}
}

// MARK: - 設定（UserDefaults）

enum TravelShareSettings {
    /// 旅行回憶家庭共享開關；預設開。
    static let enabledKey = "travelShareEnabled"
    /// 照片可用行動網路下載／上傳；預設只走 Wi-Fi（上傳與下載同一個政策）。
    static let allowsCellularKey = "travelShareAllowsCellular"
    /// 設定頁「啟用 iCloud 同步」主開關（KidHabitTrackerApp 用它決定主 store 是否
    /// 鏡射）。旅行共享是它的子功能：主開關關 → 引擎不碰雲端。預設開。
    static let iCloudSyncKey = "iCloudSyncEnabled"
    /// 首次啟用說明卡（「旅行回憶會存在建立共享那位家長的 iCloud…」）已確認。
    /// 引擎在確認前**不得**跑任何雲端動作（決策 (a)）；Views 層的 TravelShareIntro
    /// 只是這個 key 的門面。
    static let introShownKey = "travelShareIntroShown"

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var allowsCellular: Bool {
        get { UserDefaults.standard.object(forKey: allowsCellularKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: allowsCellularKey) }
    }

    static var isICloudSyncEnabled: Bool {
        get { UserDefaults.standard.object(forKey: iCloudSyncKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: iCloudSyncKey) }
    }

    static var hasConfirmedIntro: Bool {
        get { UserDefaults.standard.bool(forKey: introShownKey) }
        set { UserDefaults.standard.set(newValue, forKey: introShownKey) }
    }

    /// 引擎可以碰雲端的三個 UserDefaults 條件：主開關開、子開關開、說明卡已確認。
    static var isFeatureArmed: Bool {
        isICloudSyncEnabled && isEnabled && hasConfirmedIntro
    }

    // MARK: 待清除的共享 zone

    /// 遠端刪除（tombstone）時 owner 的共享 zone 沒刪成（離線／CloudKit 錯誤）：本機資料
    /// 與 state 檔都已經清掉，只剩這張待清單，引擎每次回前景重試一次、成功才移除
    ///（TravelShareEngine.retryPendingZoneWipes）。SettingsView 的「刪除所有資料」失敗會
    /// 阻止本機刪除讓使用者重試，**不**排進這裡——家庭可能還在用，不能之後偷偷把 zone 刪掉。
    /// JSON 陣列存 UserDefaults（不放 state 目錄：resetState 會整個目錄刪掉）。
    static let pendingZoneWipesKey = "travelSharePendingZoneWipes"

    static var pendingZoneWipes: [TravelSharePendingZoneWipe] {
        get {
            guard let data = UserDefaults.standard.data(forKey: pendingZoneWipesKey) else { return [] }
            return (try? JSONDecoder().decode([TravelSharePendingZoneWipe].self, from: data)) ?? []
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: pendingZoneWipesKey)
            } else if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: pendingZoneWipesKey)
            }
        }
    }

    /// 同一個家庭代碼只留最新一筆。
    static func enqueuePendingZoneWipe(_ wipe: TravelSharePendingZoneWipe) {
        var list = pendingZoneWipes.filter { $0.familyCode != wipe.familyCode }
        list.append(wipe)
        pendingZoneWipes = list
    }

    static func removePendingZoneWipe(familyCode: String) {
        pendingZoneWipes = pendingZoneWipes.filter { $0.familyCode != familyCode }
    }
}

/// 待清除的共享 zone（見 TravelShareSettings.pendingZoneWipes）：zoneID 直接帶著，
/// 重試時不需要 state 檔。
struct TravelSharePendingZoneWipe: Codable, Equatable, Sendable {
    var familyCode: String
    var zoneID: TravelShareZoneID

    init(familyCode: String, zoneID: TravelShareZoneID) {
        self.familyCode = familyCode
        self.zoneID = zoneID
    }
}

// MARK: - 同步觸發原因

enum TravelShareSyncReason: String, Sendable, CaseIterable {
    case appForeground
    case travelPageOpened
    case localChange
    case settingsChanged
    case manual
}
