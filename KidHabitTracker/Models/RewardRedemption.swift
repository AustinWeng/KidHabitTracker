import Foundation
import SwiftData

@Model
final class RewardRedemption {
    var id: UUID = UUID()
    var reward: Reward?
    var redeemedBy: UserProfile?
    var status: RedemptionStatus = RedemptionStatus.requested
    var pointsSpent: Int = 0
    var requestedAt: Date = Date()
    var resolvedAt: Date?

    init(reward: Reward, redeemedBy: UserProfile) {
        self.id = UUID()
        self.reward = reward
        self.redeemedBy = redeemedBy
        self.status = .requested
        self.pointsSpent = reward.cost
        self.requestedAt = Date()
    }

    var rewardTitle: String {
        reward?.title ?? "未知獎勵"
    }

    var rewardIcon: String {
        reward?.iconName ?? "gift"
    }

    var childName: String {
        redeemedBy?.name ?? "未知"
    }
}
