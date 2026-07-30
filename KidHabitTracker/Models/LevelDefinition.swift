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
