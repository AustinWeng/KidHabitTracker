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
    /// Last local mutation time — merge tiebreak when both sides decided.
    var updatedAt: Date = Date()
    /// Display fallback carried in from a synced snapshot: when this
    /// redemption arrived from another device and the reward itself isn't
    /// resolvable locally (deleted / never synced), history rows still show
    /// the original title instead of "未知獎勵".
    var rewardTitleSnapshot: String?

    init(reward: Reward, redeemedBy: UserProfile) {
        self.id = UUID()
        self.reward = reward
        self.redeemedBy = redeemedBy
        self.status = .requested
        self.pointsSpent = reward.cost
        self.requestedAt = Date()
        self.rewardTitleSnapshot = reward.title
    }

    /// Merge-import path: the redemption arrived from another device but the
    /// referenced reward isn't resolvable locally (retired there before this
    /// device ever synced it). History still deserves a row — the snapshot
    /// title stands in for the missing reward.
    init(redeemedBy: UserProfile, rewardTitleSnapshot: String?) {
        self.id = UUID()
        self.reward = nil
        self.redeemedBy = redeemedBy
        self.status = .requested
        self.pointsSpent = 0
        self.requestedAt = Date()
        self.rewardTitleSnapshot = rewardTitleSnapshot
    }

    var rewardTitle: String {
        reward?.title ?? rewardTitleSnapshot ?? String(localized: "未知獎勵")
    }

    var rewardIcon: String {
        reward?.iconName ?? "gift"
    }

    var childName: String {
        redeemedBy?.name ?? String(localized: "未知")
    }
}
