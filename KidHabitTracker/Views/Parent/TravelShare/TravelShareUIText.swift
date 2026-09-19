import Foundation
import SwiftData

// MARK: - 旅行回憶家庭共享：UI 文案 helper（1.16 PR2-U）
//
// 設定頁「共享狀態」列、同步診斷卡、旅行頁狀態列、共享詳情頁共用的
// 角色／階段／參與者文案，全部只讀 TravelShareStatus.shared（契約），
// 不碰引擎內部。三語字串在 Localizable.xcstrings（comment 前綴「旅行共享：」）。

enum TravelShareUIText {

    /// 「尚未啟用」「我是建立者」「已加入」。
    static func roleText(_ role: TravelShareRole) -> String {
        switch role {
        case .none: return String(localized: "尚未啟用")
        case .owner: return String(localized: "我是建立者")
        case .participant: return String(localized: "已加入")
        }
    }

    /// 「參與者 N 位」。
    static func participantCountText(_ count: Int) -> String {
        String(localized: "參與者 \(count) 位")
    }

    /// 「最後同步 9/18 下午 3:20」／「尚未同步」。
    static func lastSyncText(_ date: Date?) -> String {
        guard let date else { return String(localized: "尚未同步") }
        return String(localized: "最後同步 \(date.formatted(date: .abbreviated, time: .shortened))")
    }

    /// 詳情頁「最後同步」行的值（標籤已在左側，只放日期）／「尚未同步」。
    static func lastSyncValueText(_ date: Date?) -> String {
        guard let date else { return String(localized: "尚未同步") }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// 詳情頁「參與者」行的值（標籤已在左側）：「2 位」。
    static func participantCountValueText(_ count: Int) -> String {
        String(localized: "\(count) 位")
    }

    /// 說明卡尚未確認時的狀態文案（設定頁「共享狀態」列副標、詳情頁狀態行）。
    static var waitingForIntroText: String {
        String(localized: "等待你確認共享說明")
    }

    /// 行動網路政策擋下照片上傳／下載（idle 且 isWaitingForWiFi）。
    static var waitingForWiFiText: String {
        String(localized: "等待 Wi-Fi 再繼續傳照片")
    }

    /// 階段的一句話（狀態列、詳情頁）。syncing 有可數的進度時回「第 k／n 張」
    /// （不用百分比——產品鐵則），沒有就「同步中…」。
    /// - Parameter progressCounter: 由呼叫端維護的「第 k／n 張」計數（見
    ///   `TravelShareProgressCounter`）；nil = 不顯示張數。
    static func phaseText(_ phase: TravelSharePhase, counter: TravelShareProgressCounter? = nil) -> String {
        switch phase {
        case .disabled: return String(localized: "同步已停用")
        case .idle: return String(localized: "已是最新")
        // 第四輪審查（體驗 should）：WP3 起只有建立家庭的 Apple ID 建共享區域，只是開 App 不會解決，
        // 要說清楚誰去哪裡按什麼。
        case .waitingForOwner: return String(localized: "等待建立家庭的家長在「旅行回憶」按「開始共享」")
        case .syncing:
            if let counter, counter.total > 0 {
                return String(localized: "第 \(counter.current)／\(counter.total) 張")
            }
            return String(localized: "同步中…")
        case .error(let error): return error.localizedTitle
        }
    }

    /// 診斷卡用的階段短字（idle 不寫「已是最新」，改寫最後一輪時間）。
    static func diagnosticsPhaseText(_ phase: TravelSharePhase) -> String {
        switch phase {
        case .disabled: return String(localized: "已停用")
        case .idle: return String(localized: "閒置")
        case .waitingForOwner: return String(localized: "等待建立者")
        case .syncing: return String(localized: "同步中…")
        case .error(let error): return error.localizedTitle
        }
    }

    /// 診斷卡「共享區域」：owner／participant 看得出 zone 在誰的 iCloud。
    /// zone 名稱規則 `TravelShare-<家庭代碼>`（TRAVEL_SHARE_1.16_SPEC 二）。
    static func zoneText(role: TravelShareRole, familyCode: String) -> String {
        let code = familyCode.isEmpty ? "—" : familyCode
        switch role {
        case .none: return String(localized: "尚未建立")
        case .owner: return String(localized: "TravelShare-\(code)（我的 iCloud）")
        case .participant: return String(localized: "TravelShare-\(code)（建立者的 iCloud）")
        }
    }

    /// 參與者列的名稱：不露 record name，改用身分描述。
    static func participantName(_ participant: TravelShareParticipant) -> String {
        if participant.isMe { return String(localized: "我") }
        if participant.isOwner { return String(localized: "建立共享的家長") }
        return String(localized: "另一位家長")
    }

    /// CKShare 接受狀態字串 → 文案；未知 raw 值原樣顯示。
    static func acceptanceText(_ raw: String) -> String {
        switch raw {
        case "accepted": return String(localized: "已加入")
        case "pending": return String(localized: "等待接受")
        case "removed": return String(localized: "已移除")
        default: return raw
        }
    }

    /// CKShare 權限字串 → 文案；未知 raw 值原樣顯示。
    static func permissionText(_ raw: String) -> String {
        switch raw {
        case "readWrite": return String(localized: "可編輯")
        case "readOnly": return String(localized: "唯讀")
        default: return raw
        }
    }

    /// 「約 12 MB」的整數 MB（不足 1 MB 但有資料時進位到 1）。
    static func megabytes(fromBytes bytes: Int) -> Int {
        guard bytes > 0 else { return 0 }
        return max(1, Int((Double(bytes) / 1_048_576).rounded()))
    }
}

// MARK: - 「第 k／n 張」計數

/// 契約只給 `syncing(progress:)`＋待上傳／待下載張數，沒有「總張數」；
/// 這個小值型別由 UI 端維護：進入 syncing 時記下待處理總數當 n，之後每次
/// 待處理數下降就是完成了幾張（k＝n－剩餘＋1，最後一張顯示 n／n）。中途發現
/// 更多工作（剩餘反而變多）就把 n 抬高。離開 syncing 時歸零。
struct TravelShareProgressCounter: Equatable {
    private(set) var total: Int = 0
    private(set) var remaining: Int = 0

    /// 目前正在處理的是第幾張（1 起）。
    var current: Int {
        guard total > 0 else { return 0 }
        return min(total, max(1, total - remaining + 1))
    }

    mutating func update(phase: TravelSharePhase, pendingUpload: Int, pendingDownload: Int) {
        guard case .syncing = phase else {
            total = 0
            remaining = 0
            return
        }
        let pending = max(0, pendingUpload + pendingDownload)
        remaining = pending
        if pending > total { total = pending }
    }
}

// MARK: - 首次啟用說明卡（一次性）

/// 「旅行回憶會存在建立共享那位家長的 iCloud…」說明卡只出現一次；
/// 換家庭代碼／刪除所有資料後重置，下一個家庭再看一次（規格三 5）。
/// key 與旗標本體在 Services 層的 TravelShareSettings（引擎也要讀它守門），
/// 這裡只是 Views 層的門面。
enum TravelShareIntro {
    static var shownKey: String { TravelShareSettings.introShownKey }

    static var hasShown: Bool {
        get { TravelShareSettings.hasConfirmedIntro }
        set { TravelShareSettings.hasConfirmedIntro = newValue }
    }

    /// 本機旅行照片的張數與總位元組（「首次啟用會上傳 N 張照片（約 X MB）」）。
    /// 鐵則：主 context 不讀 imageData——這裡在背景用臨時 ModelContext、每批 25
    /// 張換一個 context，讀完就丟，記憶體不會堆到整個相簿。張數用 fetchCount
    /// （精確），位元組是估算（「約」）。
    static func localPhotoStats(container: ModelContainer) async -> (count: Int, bytes: Int) {
        await Task.detached(priority: .utility) { () -> (Int, Int) in
            let batchSize = 25
            var offset = 0
            var bytes = 0
            var count = 0
            do {
                let counter = ModelContext(container)
                counter.autosaveEnabled = false
                count = try counter.fetchCount(FetchDescriptor<TravelPhoto>())
            } catch {
                return (0, 0)
            }
            while offset < count {
                let context = ModelContext(container)
                context.autosaveEnabled = false
                var descriptor = FetchDescriptor<TravelPhoto>(
                    sortBy: [SortDescriptor(\TravelPhoto.createdAt), SortDescriptor(\TravelPhoto.sortOrder)]
                )
                descriptor.fetchOffset = offset
                descriptor.fetchLimit = batchSize
                guard let batch = try? context.fetch(descriptor), !batch.isEmpty else { break }
                for photo in batch {
                    bytes += photo.imageData?.count ?? 0
                }
                offset += batch.count
            }
            return (count, bytes)
        }.value
    }
}

// MARK: - 截圖鉤子（DEBUG）

#if DEBUG
/// `-screenshotTravelShare=waiting|syncing|error|errorStore|errorDeletedZone|intro`（配 -screenshotMode）：
/// errorStore／errorDeletedZone 是 WP3 的兩種停手說明（Travel.store 退到記憶體模式、使用者在
/// 「設定」App 刪了 iCloud 資料）。
/// simctl 能截圖不能點，直接把 TravelShareStatus.shared 撥到對應狀態，讓設定頁
/// 「共享狀態」列、診斷卡與旅行頁狀態列有東西可拍。`intro` 由旅行頁自己讀
/// （強制顯示首次啟用說明卡）。只改契約公開的欄位，合併後照樣可用。
enum TravelShareScreenshotHook {
    static var requestedMode: String? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-screenshotMode"),
              let raw = args.first(where: { $0.hasPrefix("-screenshotTravelShare=") }) else { return nil }
        return String(raw.dropFirst("-screenshotTravelShare=".count))
    }

    @MainActor
    static func applyIfRequested() {
        guard let mode = requestedMode else { return }
        let status = TravelShareStatus.shared
        // 撥狀態的三種模式都代表「已啟用中」：順手把說明卡旗標設為已確認，不然全新安裝下
        // 設定頁「共享狀態」列與詳情頁會依決策 (a) 顯示「等待你確認共享說明」。
        if ["waiting", "syncing", "error", "errorStore", "errorDeletedZone"].contains(mode) {
            TravelShareSettings.hasConfirmedIntro = true
        }
        switch mode {
        case "waiting":
            status.role = .participant
            status.participantCount = 1
            status.phase = .waitingForOwner
        case "syncing":
            status.role = .owner
            status.participantCount = 2
            status.pendingUploadCount = 4
            status.pendingDownloadCount = 3
            status.lastSyncAt = Date().addingTimeInterval(-3600)
            status.phase = .syncing(progress: 0.4)
        case "error":
            status.role = .participant
            status.participantCount = 2
            status.lastSyncAt = Date().addingTimeInterval(-86_400)
            status.phase = .error(.ownerQuotaExceeded)
        case "errorStore":
            status.role = .owner
            status.participantCount = 2
            status.lastSyncAt = Date().addingTimeInterval(-86_400)
            status.phase = .error(.travelStoreUnavailable)
        case "errorDeletedZone":
            status.role = .none
            status.participantCount = 0
            status.lastSyncAt = Date().addingTimeInterval(-86_400)
            status.phase = .error(.zoneDeletedByUser)
        default:
            break
        }
    }
}
#endif
