import Foundation

/// 決定「什麼時候該請求 App Store 評分」的計數邏輯（1.12 成長機制）。
///
/// 觸發時機選在家長按下「通過」的瞬間：評論是家長寫的，這是唯一同時
/// 命中「正向情緒＋操作者是家長本人」的時刻。孩子端的煙火慶祝不掛
/// 評分請求——操作者是小孩，且會打斷慶祝動畫。
///
/// 規則：
/// - 只計「完整通過」（部分通過代表家長對成果有保留，情緒時機不對）
/// - 累積核准第 5 / 25 / 60 次時提示
/// - 同一個 app 版本最多提示一次（Apple 本身另有一年 3 次的系統上限，
///   實際是否彈窗由 StoreKit 決定，這裡只負責「值不值得開口」）
struct ReviewPromptService {

    static let milestones: Set<Int> = [5, 25, 60]

    static let approvalCountKey = "reviewPromptApprovalCount"
    static let lastPromptVersionKey = "reviewPromptLastVersion"

    /// 記一次核准；回傳 true 表示這次剛好跨過里程碑、且這個版本還沒
    /// 提示過，呼叫端應該接著請求評分。
    /// `defaults` 與 `currentVersion` 可注入以便測試。
    static func recordApprovalAndShouldPrompt(
        defaults: UserDefaults = .standard,
        currentVersion: String = Bundle.main
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    ) -> Bool {
        let count = defaults.integer(forKey: approvalCountKey) + 1
        defaults.set(count, forKey: approvalCountKey)
        guard milestones.contains(count) else { return false }
        guard defaults.string(forKey: lastPromptVersionKey) != currentVersion else { return false }
        defaults.set(currentVersion, forKey: lastPromptVersionKey)
        return true
    }
}
