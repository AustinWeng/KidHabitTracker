import Foundation

// MARK: - 1.17.4 D1：決定性的主家庭
//
// 同一個家庭在 store 裡出現多個 Family 列是常態（同一個 Apple ID 的裝置用代碼加入時新建一個、私有庫鏡射再把
// 另一台的那一個帶來；`FamilyMembership.swift` 的 `hasUnrelatedFamilies` 註解）。`@Query private var families`
// 沒有排序，以前 App 與畫面一律拿 `families.first`／`families[0]`——選到哪一個看資料庫的列順序，鏡射途中
// 還會選到「Family 先到、小孩還沒接上」的空殼，同步把 canonical 合併進空殼就多長出一份小孩（設計第 1 節 M3）。
//
// 規則只看列內容，各台算出同一個答案：
//   1. 有任何成員列（profiles 非空）的優先——空殼（鏡射途中、或合併後清空的）永遠不會被選到
//   2. `createdAt` 最早（同一列在每台的 createdAt 相同；加入時新建的比原列晚）
//   3. `id.uuidString` 最小
extension Sequence where Element == Family {
    /// 「目前的家庭」。沒有任何 Family 時是 nil；有 Family 時一定不是 nil。
    var primary: Family? {
        var best: Family?
        for family in self {
            guard let current = best else {
                best = family
                continue
            }
            if Family.primaryOrder(family, before: current) { best = family }
        }
        return best
    }
}

extension Family {
    /// `primary` 的排序：`a` 是否排在 `b` 前面。
    static func primaryOrder(_ a: Family, before b: Family) -> Bool {
        let aHas = !(a.profiles ?? []).isEmpty
        let bHas = !(b.profiles ?? []).isEmpty
        if aHas != bHas { return aHas }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        return a.id.uuidString < b.id.uuidString
    }
}
