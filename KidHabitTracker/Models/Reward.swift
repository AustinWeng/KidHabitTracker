import Foundation
import SwiftData

@Model
final class Reward {
    var id: UUID = UUID()
    var family: Family?
    var title: String = ""
    /// Stable English identity key for built-in rewards (e.g. "small_toy").
    /// nil = parent-created. See TaskTemplate.builtinKey — same contract:
    /// optional + default keeps the CloudKit schema mirror happy.
    var builtinKey: String? = nil
    var rewardDescription: String?
    var iconName: String = "gift.fill"
    var cost: Int = 10
    var tier: RewardTier = RewardTier.small
    var isActive: Bool = true
    /// Manual display order set by the parent (drag to reorder). Existing
    /// records default to 0, so consumers sort by (sortOrder, cost) to stay
    /// stable before the user ever reorders anything.
    var sortOrder: Int = 0
    var createdAt: Date = Date()
    /// Last local mutation time — merge arbiter (newer wins). See
    /// SnapshotMergeService. Every write path must bump this.
    var updatedAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \RewardRedemption.reward)
    var redemptions: [RewardRedemption]? = nil

    init(
        family: Family,
        title: String,
        rewardDescription: String? = nil,
        iconName: String,
        cost: Int,
        tier: RewardTier,
        sortOrder: Int = 0,
        builtinKey: String? = nil
    ) {
        self.id = UUID()
        self.family = family
        self.title = title
        self.builtinKey = builtinKey
        self.rewardDescription = rewardDescription
        self.iconName = iconName
        self.cost = cost
        self.tier = tier
        self.isActive = true
        self.sortOrder = sortOrder
        self.createdAt = Date()
    }
}
