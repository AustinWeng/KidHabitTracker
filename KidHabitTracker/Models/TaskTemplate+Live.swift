import Foundation

// MARK: - 1.17.5 D：清單只列還在家庭裡的範本／獎勵
//
// 合併工具第一階段把輸家範本／獎勵拿出家庭（`family = nil`，不刪、不改 `isActive`），第二階段才刪（本機開關預設
// 關閉，可能一直留著）。`@Query` 不看家庭，所以列範本／獎勵的畫面一律在用到陣列的地方套 `.live`（`@Query` 本身
// 不改：`#Predicate` 對關係為 nil 的判斷不穩）。小孩的同一件事見 `UserProfile+Live.swift`。
extension Array where Element == TaskTemplate {
    var live: [TaskTemplate] { filter { $0.family != nil && !$0.isDeleted } }
}

extension Array where Element == Reward {
    var live: [Reward] { filter { $0.family != nil && !$0.isDeleted } }
}
