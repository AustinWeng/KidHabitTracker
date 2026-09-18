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
    /// WP3（稽核 travel A1／mirror A1）：這次啟動 Travel.store 開不起來、退到記憶體模式
    ///（容器工廠 Fallback）。本機旅行看起來是空的——引擎整個停手（不拉、不推、不刪
    /// zone），免得把「本機空了」推成雲端整批刪除。
    case travelStoreUnavailable
    /// WP3（稽核 travel A9）：使用者在「設定」App 的 iCloud 儲存空間管理刪了這個 App 的
    /// 資料（CloudKit userDeletedZone／purged）。不自動重建、不自動重新上傳；使用者按
    /// 「重新同步」或重新打開共享開關才重建。
    case zoneDeletedByUser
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
        case .travelStoreUnavailable: return String(localized: "旅行資料暫時無法開啟")
        case .zoneDeletedByUser:  return String(localized: "iCloud 裡的旅行共享資料已刪除")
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
        case .travelStoreUnavailable:
            return String(localized: "這次開啟 App 時，這台裝置的旅行資料沒有順利載入。為了保護全家的旅行照片，旅行共享先暫停，不會上傳或刪除任何東西。重新開啟 App 通常就會恢復；如果一直出現，請確認裝置的儲存空間是否足夠。")
        case .zoneDeletedByUser:
            return String(localized: "這個 Apple ID 已在「設定」App 刪除點點任務的 iCloud 資料，旅行共享已暫停，不會自動重新上傳。這台裝置的旅行回憶都還在；要重新開始共享，請按「重新同步」。")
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
///
/// WP3（稽核 travel A2／mirror A5）：zone 名稱由家庭代碼決定、ownerName 固定
/// `__defaultOwner__`，同一個 Apple ID 用同一個代碼重建出來的 zoneID 完全相同——只憑
/// zoneID 重試會刪掉「重新加入後正在用」的新 zone。所以另外記下排入當時的 share URL
/// 與 Apple ID（travel 容器的 user record name）：重試前讀一次這個 zone 目前的 share，
/// URL 相同、帳號也相同才刪；zone 已換新（URL 不同）或不在就直接移出清單。
/// 1.16.0 (1) 排進來的舊項目沒有這兩欄（Codable 的 Optional 缺欄解成 nil），
/// 只靠「代碼＝目前代碼就不刪」與「重新加入時移出」兩道防線。
struct TravelSharePendingZoneWipe: Codable, Equatable, Sendable {
    var familyCode: String
    var zoneID: TravelShareZoneID
    var shareURL: String?
    var userRecordName: String?

    init(familyCode: String, zoneID: TravelShareZoneID, shareURL: String? = nil, userRecordName: String? = nil) {
        self.familyCode = familyCode
        self.zoneID = zoneID
        self.shareURL = shareURL
        self.userRecordName = userRecordName
    }
}

// MARK: - 本機刪除清單（WP3）

/// 使用者在這台明確刪掉的旅行／地點／照片（稽核 travel A1(3)、A13、mirror A1(3)）。
///
/// 以前 push 用「stamps 有、本機沒有」推論刪除：只要本機快照少了東西——Travel.store
/// 退到記憶體模式、重開後是全新的空檔而 state 檔還在、孤兒地點／照片——就會把雲端
/// 共享區域的記錄整批刪掉，另一位家長下一輪 pull 也跟著刪（刪除永遠贏）。現在只有這份
/// 清單裡的 id 會推刪除；「本機沒有、清單也沒有」的一律視為本機遺失，改從雲端重新拉回。
///
/// 放在 UserDefaults（不放 state 檔）：UI 在 MainActor 寫、引擎在自己的 actor 讀寫，
/// state 檔是引擎整份載入再整份落盤，放在裡面會被正在跑的那一輪蓋掉。換 zone
///（resetForNewZone）不清——離線刪除後剛好換 zone，也要推進新的 zone（稽核 A13）；
/// resetState（換家庭／清除這台）才清。
struct TravelShareLocalDeletion: Codable, Equatable, Sendable {
    var recordType: String
    var deletedAt: Date
}

extension TravelShareSettings {
    static let localDeletionsKey = "travelShareLocalDeletions"
    /// 超過這麼久還沒推成的項目丟掉（共享一直沒開的裝置不會無限累積）。
    static let localDeletionRetention: TimeInterval = 90 * 86_400
    private static let localDeletionsLock = NSLock()

    static var localDeletions: [String: TravelShareLocalDeletion] {
        localDeletionsLock.withLock { readLocalDeletions() }
    }

    /// 刪除存檔成功後記下（旅程要連同底下的地點與照片一起記：雲端的 deleteSelf 參照會
    /// 連帶刪，但舊版裝置與伺服器時序不保證，明確推每一筆最穩）。
    static func recordLocalDeletions(_ deletions: [TravelShareDeletion], at now: Date = Date()) {
        guard !deletions.isEmpty else { return }
        localDeletionsLock.withLock {
            var map = readLocalDeletions().filter { now.timeIntervalSince($0.value.deletedAt) < localDeletionRetention }
            for deletion in deletions {
                map[deletion.id] = TravelShareLocalDeletion(recordType: deletion.recordType, deletedAt: now)
            }
            writeLocalDeletions(map)
        }
    }

    static func removeLocalDeletions<C: Collection>(ids: C) where C.Element == String {
        guard !ids.isEmpty else { return }
        localDeletionsLock.withLock {
            var map = readLocalDeletions()
            var changed = false
            for id in ids where map.removeValue(forKey: id) != nil { changed = true }
            if changed { writeLocalDeletions(map) }
        }
    }

    static func clearLocalDeletions() {
        localDeletionsLock.withLock { UserDefaults.standard.removeObject(forKey: localDeletionsKey) }
    }

    private static func readLocalDeletions() -> [String: TravelShareLocalDeletion] {
        guard let data = UserDefaults.standard.data(forKey: localDeletionsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: TravelShareLocalDeletion].self, from: data)) ?? [:]
    }

    private static func writeLocalDeletions(_ map: [String: TravelShareLocalDeletion]) {
        if map.isEmpty {
            UserDefaults.standard.removeObject(forKey: localDeletionsKey)
        } else if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: localDeletionsKey)
        }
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
