import Foundation
import SwiftData

/// Parent-configurable growth tiers (小種子, 小幼苗, …). Stored per-family
/// so different households can customise names and thresholds without
/// stepping on each other, and so the values sync via CloudKit like the
/// rest of the schema.
@Model
final class LevelDefinition {
    var id: UUID = UUID()
    var family: Family?
    /// 0-based tier index. The lowest tier (order 0) must have
    /// `requiredStars == 0` so brand-new kids still land somewhere.
    var order: Int = 0
    var name: String = ""
    var requiredStars: Int = 0
    var iconName: String = "leaf"
    /// Stable English identity key for the default ladder tiers (e.g.
    /// "seed_1"). nil = parent-created tier. See TaskTemplate.builtinKey —
    /// same contract: optional + default keeps the CloudKit mirror happy.
    var builtinKey: String? = nil
    /// Last local mutation time — merge arbiter (newer wins).
    var updatedAt: Date = Date()

    init(family: Family, order: Int, name: String, requiredStars: Int, iconName: String, builtinKey: String? = nil) {
        self.id = UUID()
        self.family = family
        self.order = order
        self.name = name
        self.requiredStars = requiredStars
        self.iconName = iconName
        self.builtinKey = builtinKey
    }

    /// Default ladder used on first-run seeding and as a fallback when a
    /// family has no levels yet (e.g. installs from before this feature).
    /// `key` is the stable builtinKey. `name` MUST stay the raw zh-Hant
    /// constant: it doubles as the String Catalog key (seed/display paths
    /// localize on use) AND as the exact-match needle for
    /// DataSeeder.backfillBuiltinKeys — never localize it here.
    static let defaults: [(key: String, order: Int, name: String, required: Int, icon: String)] = [
        ("seed_1", 0, "小種子", 0, "leaf"),
        ("sprout_2", 1, "小幼苗", 50, "leaf.fill"),
        ("tree_3", 2, "小樹", 150, "tree"),
        ("big_tree_4", 3, "大樹", 400, "tree.fill"),
        ("forest_5", 4, "大森林", 1000, "tree.circle.fill"),
    ]
}

// MARK: - 門檻驗證（1.13 #1）

/// 成長等級的門檻必須依 order 嚴格遞增。以前 EditLevelView 只做 max(1, n)，
/// 家長可以把階梯存成 0/50/40/400/1000——UserProfile.currentLevelIndex 取
/// 「最高 order 且門檻已達」的那一階，於是 45★ 直接跳過小幼苗變小樹、
/// 30★ 的進度條卻還說往小幼苗 50。這裡的純函式給編輯頁當場驗證，也給測試用。
extension LevelDefinition {
    /// 這一階可以填的門檻範圍（含兩端）。
    struct ThresholdBounds: Equatable {
        let minimum: Int
        /// 最高階沒有上限時為 nil。
        let maximum: Int?

        /// 前後兩階本身已倒置（例如上一階 100、下一階 100）時為 false。
        var isSatisfiable: Bool {
            guard let maximum else { return true }
            return maximum >= minimum
        }
    }

    enum ThresholdError: Equatable {
        /// order 0 固定 0 星（新小孩要有地方落腳）。
        case baseMustBeZero
        /// 沒有嚴格大於上一階（附上一階門檻）。
        case notAbovePrevious(previous: Int)
        /// 沒有嚴格小於下一階（附下一階門檻）。
        case notBelowNext(next: Int)
        /// 上一階與下一階之間塞不下任何整數——得先修相鄰的等級。
        case neighboursInverted(previous: Int, next: Int)
    }

    /// 把家庭的階梯壓成輕量 tuple（排除正在編輯的那一階）。
    static func ladder(excluding level: LevelDefinition, in levels: [LevelDefinition]) -> [(order: Int, requiredStars: Int)] {
        levels.filter { $0.id != level.id }.map { ($0.order, $0.requiredStars) }
    }

    private static func neighbours(ofOrder order: Int, in ladder: [(order: Int, requiredStars: Int)]) -> (previous: Int?, next: Int?) {
        let previous = ladder.filter { $0.order < order }.max { $0.order < $1.order }?.requiredStars
        let next = ladder.filter { $0.order > order }.min { $0.order < $1.order }?.requiredStars
        return (previous, next)
    }

    /// 嚴格大於 order 較小的最近一階、嚴格小於 order 較大的最近一階。
    static func thresholdBounds(forOrder order: Int, ladder: [(order: Int, requiredStars: Int)]) -> ThresholdBounds {
        guard order > 0 else { return ThresholdBounds(minimum: 0, maximum: 0) }
        let (previous, next) = neighbours(ofOrder: order, in: ladder)
        return ThresholdBounds(minimum: (previous ?? 0) + 1, maximum: next.map { $0 - 1 })
    }

    /// nil = 合法。
    static func thresholdError(for stars: Int, order: Int, ladder: [(order: Int, requiredStars: Int)]) -> ThresholdError? {
        guard order > 0 else { return stars == 0 ? nil : .baseMustBeZero }
        let (previous, next) = neighbours(ofOrder: order, in: ladder)
        if let previous, let next, next - previous < 2 {
            return .neighboursInverted(previous: previous, next: next)
        }
        let floor = previous ?? 0
        if stars <= floor { return .notAbovePrevious(previous: floor) }
        if let next, stars >= next { return .notBelowNext(next: next) }
        return nil
    }
}
