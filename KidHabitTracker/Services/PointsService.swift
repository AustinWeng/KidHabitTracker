import Foundation
import SwiftData

struct PointsService {

    /// Child IDs that currently have an in-flight redemption on this device.
    /// Prevents a double-tap from deducting stars twice before the first save completes.
    /// All callers run on the main actor (SwiftUI views), so access is safe.
    nonisolated(unsafe) private static var activeRedemptionChildIDs: Set<UUID> = []

    /// Calculate bonus stars from streak.
    static func streakBonus(for streak: Int) -> Int {
        if streak >= 30 { return 3 }
        if streak >= 7 { return 2 }
        if streak >= 3 { return 1 }
        return 0
    }

    /// Award points for an approved task.
    static func awardPoints(
        for instance: TaskInstance,
        child: UserProfile,
        partial: Bool = false
    ) {
        let basePoints = instance.maxPoints
        let streak = child.streakRecord?.currentStreak ?? 0
        let bonus = streakBonus(for: streak)

        let total: Int
        if partial {
            total = max(1, basePoints / 2) // 50% for partial, minimum 1
        } else {
            total = basePoints + bonus
        }

        instance.pointsAwarded = total
        child.currentStars += total
        child.totalStarsEarned += total
    }

    /// Deduct points for reward redemption.
    /// Returns nil if the child has insufficient balance or if a redemption for
    /// this child is already in progress (prevents double-tap race condition).
    static func redeemReward(
        _ reward: Reward,
        for child: UserProfile,
        in context: ModelContext
    ) -> RewardRedemption? {
        guard child.currentStars >= reward.cost else { return nil }
        guard !activeRedemptionChildIDs.contains(child.id) else { return nil }

        activeRedemptionChildIDs.insert(child.id)
        defer { activeRedemptionChildIDs.remove(child.id) }

        let redemption = RewardRedemption(reward: reward, redeemedBy: child)
        child.currentStars -= reward.cost
        context.insert(redemption)
        return redemption
    }

    /// Check and award daily completion bonus.
    static func checkDailyBonus(for child: UserProfile) -> Int {
        guard TaskSchedulerService.allTasksCompletedToday(for: child) else { return 0 }

        let bonus = 2 // Daily completion bonus
        child.currentStars += bonus
        child.totalStarsEarned += bonus
        return bonus
    }

    /// Update streak after all daily tasks are approved.
    static func updateStreak(for child: UserProfile) {
        guard let streak = child.streakRecord else { return }
        let today = Date().startOfDay

        if let lastDate = streak.lastCompletedDate {
            let daysDiff = today.daysFrom(lastDate)
            if daysDiff == 1 {
                // Consecutive day
                streak.currentStreak += 1
            } else if daysDiff > 1 {
                // Streak broken
                streak.currentStreak = 1
            }
            // daysDiff == 0: same day, no change
        } else {
            // First completion ever
            streak.currentStreak = 1
        }

        streak.lastCompletedDate = today
        streak.longestStreak = max(streak.longestStreak, streak.currentStreak)
    }
}
