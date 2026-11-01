import Foundation

// MARK: - 1.17.4 審查補修（P1-1／P2-2）：解析「目前的那一列」
//
// 重複資料合併的第一階段把輸家小孩列拿出家庭（`family = nil`、八種關係全空），第二階段才刪（本機開關預設關閉，
// 可能一直留著）。輸家列和保留列 id 相同，`@Query` 沒有排序，`allProfiles.first { $0.id == id }` 可能拿到孤兒列：
// 小孩的今天頁空白、新寫的日記／兌換掛到孤兒列上。合併前同一個 id 也可能有多列。
//
// 所有「拿 id 找那一列」與「列出小孩」的地方一律走這兩個 helper：
//   * 只看屬於某個家庭、還沒刪的列；
//   * 同 id 多列時用 `ChildSnapCollapse.preferredRow`（和匯出取同一列）。
extension Sequence where Element == UserProfile {
    /// 依 id 找目前的那一列（小孩模式畫面用 `appState.currentProfile?.id` 再查一次時用）。
    func liveRow(id: UUID) -> UserProfile? {
        ChildSnapCollapse.preferredRow(filter { $0.id == id && $0.family != nil && !$0.isDeleted })
    }

    /// 清單用的小孩：屬於某個家庭、還沒刪、同 id 只留一列（順序＝第一次出現的位置，呼叫端再排序）。
    var liveChildren: [UserProfile] {
        ChildSnapCollapse.collapseRows(filter { $0.role == .child && $0.family != nil && !$0.isDeleted })
    }
}

/// P2-6：同一個 Apple ID 的另一台刪掉（鏡射進來）目前身分那一列時，`appState.currentProfile` 會指向已刪除的
/// model。`ContentView` 在 `allProfiles` 變動時用這個判斷，成立就登出回選人頁。
enum CurrentProfileGuard {
    static func isStale(_ current: UserProfile?, in all: [UserProfile]) -> Bool {
        guard let current else { return false }
        if current.isDeleted || current.modelContext == nil { return true }
        return !all.contains { $0 === current }
    }
}
