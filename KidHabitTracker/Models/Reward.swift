import Foundation
import SwiftData

@Model
final class Reward {
    var id: UUID = UUID()
    var family: Family?
    var title: String = ""
    var rewardDescription: String?
    var iconName: String = "gift.fill"
    var cost: Int = 10
    var tier: RewardTier = RewardTier.small
    var isActive: Bool = true
    var createdAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \RewardRedemption.reward)
    var redemptions: [RewardRedemption]? = nil

    init(
        family: Family,
        title: String,
        rewardDescription: String? = nil,
        iconName: String,
        cost: Int,
        tier: RewardTier
    ) {
        self.id = UUID()
        self.family = family
        self.title = title
        self.rewardDescription = rewardDescription
        self.iconName = iconName
        self.cost = cost
        self.tier = tier
        self.isActive = true
        self.createdAt = Date()
    }
}
