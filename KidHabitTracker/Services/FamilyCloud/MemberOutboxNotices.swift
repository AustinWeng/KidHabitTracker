import Foundation

// MARK: - 成員 outbox 的結局與兩個一次性提示（SYNC_1.17_SPEC.md §4.4 I3／I5、§4.6；PR7 驗收必修 6）
//
// 規格 I5：「成員只在看到 id 出現在 A 或 extDecidedStarEvents 之後才移除事件」，而且事件的結局只有四種：
// 被套用、家長決定略過（有提示）、超過 90 天過期（有提示）、還在等確認（有卡片）。PR5／PR6a 的成員路線
// 只在「寫成員記錄」時把已有結局的事件濾掉，outbox 本身從來沒有移除過——結果是：
//   * 已經套用過的事件放到 90 天後被移進 `expired`，會被當成「沒能傳回」提示（假警報）；
//   * 「家長略過了 N 筆」沒有任何地方算得出來（設計 §1.2 定義它發生在「成員移除 outbox 時」）。
// 這一層只有純函式與 UserDefaults 讀寫；呼叫點在 `CloudKitSyncService.performMemberSync` 的回合開頭
// （**只有成員路線**——開關關閉時一行都不會跑，outbox 與 UserDefaults 都不會被碰）。

/// 成員 outbox 裡「已經有結局」的事件：在 A（已套用）或 extDecidedStarEvents（家長決定過）。
enum MemberOutboxResolution {

    struct Result: Sendable, Equatable {
        /// 可以從 outbox 移除的 id（套用過或決定過）。
        var resolvedIds: Set<UUID> = []
        /// 其中被家長決定**略過**的 id（§4.6「家長略過了 N 筆」只算這一種）。
        var skippedIds: Set<UUID> = []
    }

    /// 只看 **committed** 的事件：pending 的還在交易裡（`StarEventRecorder` 的兩階段提交），
    /// 不歸這裡管。
    static func resolve(committed: [StarEvent],
                        applied: AppliedStarEventSet,
                        decided: DecidedStarEventSet) -> Result {
        var result = Result()
        for event in committed {
            if let decision = decided.decision(for: event.id) {
                result.resolvedIds.insert(event.id)
                if decision == .skipped, !applied.contains(event.id) {
                    result.skippedIds.insert(event.id)
                }
            } else if applied.contains(event.id) {
                result.resolvedIds.insert(event.id)
            }
        }
        return result
    }

    /// 還沒有結局的事件（開關關閉時「有 N 筆暫停傳回」也只算這一種）。
    static func unresolved(_ events: [StarEvent],
                           applied: AppliedStarEventSet,
                           decided: DecidedStarEventSet) -> [StarEvent] {
        events.filter { !applied.contains($0.id) && decided.decision(for: $0.id) == nil }
    }
}

/// §4.6「家長略過了 N 筆星星變動，這些星星不會加進家庭資料。」——成員這台移除 outbox 時看到的
/// skipped 筆數，**累計到家長按［知道了］為止**（跨 App 重啟：事件只會被移除一次，
/// 記在記憶體裡的話 App 被殺掉就再也提示不了）。key 是家庭代碼。
enum SkippedStarEventsNotice {

    static func key(code: String) -> String { "SkippedStarEventsNotice.\(code)" }

    static func count(code: String, in defaults: UserDefaults = .standard) -> Int {
        guard !code.isEmpty else { return 0 }
        return max(0, defaults.integer(forKey: key(code: code)))
    }

    static func add(_ count: Int, code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty, count > 0 else { return }
        defaults.set(Self.count(code: code, in: defaults) + count, forKey: key(code: code))
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }
}

/// §4.4 I3／I5「有 N 筆星星變動超過 90 天沒能傳回，已不再嘗試。」——已經提示過（家長按過
/// ［知道了］）的過期事件 id。過期清單本身在 outbox 檔裡（`StarEventOutbox.expiredEvents`）。
enum SeenExpiredStarEvents {

    static func key(code: String) -> String { "SeenExpiredStarEvents.\(code)" }

    static func ids(code: String, in defaults: UserDefaults = .standard) -> Set<UUID> {
        guard !code.isEmpty else { return [] }
        let raw = defaults.stringArray(forKey: key(code: code)) ?? []
        return Set(raw.compactMap(UUID.init(uuidString:)))
    }

    static func add(_ ids: Set<UUID>, code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty, !ids.isEmpty else { return }
        let merged = Self.ids(code: code, in: defaults).union(ids)
        defaults.set(merged.map(\.uuidString).sorted(), forKey: key(code: code))
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }

    /// 要提示的過期事件：還沒提示過、而且**真的沒有結局**（防禦：萬一過期之後才被套用或決定，
    /// 就不是「沒能傳回」）。
    static func unseen(expired: [StarEvent], seen: Set<UUID>,
                       applied: AppliedStarEventSet,
                       decided: DecidedStarEventSet) -> [StarEvent] {
        MemberOutboxResolution.unresolved(expired, applied: applied, decided: decided)
            .filter { !seen.contains($0.id) }
    }
}

/// §3.1「遇到 `limitExceeded` 時…顯示『資料太大，無法傳回』的診斷」「遇到 `quotaExceeded` 時，
/// 設定頁顯示『雲端暫時無法接收，已保留在這台』」——成員記錄寫入錯誤的**使用者看得懂的那一句**。
/// 輸入是 `CloudKitSyncService.memberRecordDiagnostic`（診斷代號，不含家庭代碼與 Apple ID）；
/// 其他代號（離線、忙碌、權限——下一輪會自己重試或改用查詢找回記錄）不打擾家長，回 nil。
enum MemberRecordProblem {

    static let tooLargeCode = "too-large"
    static let quotaCode = "quota"

    static func message(for diagnostic: String?) -> String? {
        switch diagnostic {
        case tooLargeCode?:
            return String(localized: "資料太大，無法傳回。這台的修改仍保留在這台裝置。")
        case quotaCode?:
            return String(localized: "雲端暫時無法接收，已保留在這台，之後會再試。")
        default:
            return nil
        }
    }
}

/// 1.17.1 第二輪（D）：「建立家庭的裝置已超過 N 天沒同步，這台的 M 顆星星要等它打開 App 才會進家庭資料」。
///
/// 成員端事件不再因為 90 天就從顯示值拿掉（F2）：建立者久未開啟時星星照樣顯示，改由這一句說明「為什麼家庭資料還沒有」。
/// N 由 family 記錄的伺服器時間（建立者最後一次發布）算，M 是這台還在等合併的星星顆數。
struct MemberCreatorQuiet: Equatable, Sendable {
    /// 總覽出橫幅的門檻（設定頁同步卡只要 N ≥ 1 就寫）。
    static let bannerDays = 7

    let days: Int
    let stars: Int

    /// N ≥ 1 而且 M > 0 才有值；記錄沒有伺服器時間、或時間在未來（時鐘不準）一律 nil。
    static func make(lastPublishedAt: Date?, now: Date, pendingStars: Int) -> MemberCreatorQuiet? {
        guard let lastPublishedAt, pendingStars > 0 else { return nil }
        let days = Int(now.timeIntervalSince(lastPublishedAt) / 86_400)
        guard days >= 1 else { return nil }
        return MemberCreatorQuiet(days: days, stars: pendingStars)
    }

    var showsBanner: Bool { days >= Self.bannerDays }
}
