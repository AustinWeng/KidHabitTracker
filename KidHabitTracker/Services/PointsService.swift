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
    ///
    /// Defense in depth: even though the ApprovalQueueView paths gate on
    /// `task.status == .submitted`, a future "re-judge" action or a flaky
    /// dup-instance sync could call this twice. The `pointsAwarded > 0`
    /// guard makes double-award impossible regardless of caller state.
    static func awardPoints(
        for instance: TaskInstance,
        child: UserProfile,
        partial: Bool = false
    ) {
        guard instance.pointsAwarded == 0 else { return }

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
        instance.updatedAt = Date()
        child.currentStars += total
        child.totalStarsEarned += total
        child.updatedAt = Date()
        child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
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
        child.updatedAt = Date()
        child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
        context.insert(redemption)
        return redemption
    }

    /// Check and award daily completion bonus.
    /// Returns the bonus amount awarded (0 if conditions not met, feature is
    /// disabled on the family, or already awarded today — prevents
    /// double-awarding when a task is rejected and re-approved on the same day).
    static func checkDailyBonus(for child: UserProfile, family: Family?) -> Int {
        guard let family, family.dailyCompletionBonusEnabled else { return 0 }
        guard TaskSchedulerService.allTasksCompletedToday(for: child) else { return 0 }
        guard let streak = child.streakRecord else { return 0 }

        // Deduplicate: only award once per calendar day.
        let today = Calendar.current.startOfDay(for: Date())
        if let lastBonus = streak.lastDailyBonusDate,
           Calendar.current.isDate(lastBonus, inSameDayAs: today) {
            return 0
        }

        let bonus = max(1, family.dailyCompletionBonusStars)
        child.currentStars += bonus
        child.totalStarsEarned += bonus
        child.updatedAt = Date()
        child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
        streak.lastDailyBonusDate = today
        streak.lastDailyBonusAmount = bonus
        streak.appendBonusAward(amount: bonus, on: today)
        streak.updatedAt = Date()
        return bonus
    }

    /// Revoke or adjust today's already-awarded daily bonus when the family
    /// setting is toggled or the star amount is changed.
    ///
    /// - If bonus is now **disabled**: deduct the stars that were added today.
    /// - If bonus is still **enabled** but the amount changed: add or remove
    ///   the difference so `currentStars` reflects the new setting.
    /// - No-op if today's bonus was never issued.
    static func revokeOrAdjustTodayBonus(for child: UserProfile, family: Family) {
        guard let streak = child.streakRecord else { return }

        // Only act if the bonus was awarded today.
        let today = Calendar.current.startOfDay(for: Date())
        guard let lastDate = streak.lastDailyBonusDate,
              Calendar.current.isDate(lastDate, inSameDayAs: today) else { return }

        // Recover the original amount; fall back to the current family setting
        // for bonuses awarded before lastDailyBonusAmount was tracked.
        let oldAmount = streak.lastDailyBonusAmount > 0
            ? streak.lastDailyBonusAmount
            : max(1, family.dailyCompletionBonusStars)

        if !family.dailyCompletionBonusEnabled {
            // Feature turned off — revoke the bonus entirely.
            child.currentStars = max(0, child.currentStars - oldAmount)
            child.totalStarsEarned = max(0, child.totalStarsEarned - oldAmount)
            child.updatedAt = Date()
            child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
            streak.lastDailyBonusDate = nil
            streak.lastDailyBonusAmount = 0
            streak.removeBonusAward(on: today)
            streak.updatedAt = Date()
        } else {
            // Feature still on — adjust for the new star amount.
            let newAmount = max(1, family.dailyCompletionBonusStars)
            guard newAmount != oldAmount else { return }
            let diff = newAmount - oldAmount
            child.currentStars = max(0, child.currentStars + diff)
            child.totalStarsEarned = max(0, child.totalStarsEarned + diff)
            child.updatedAt = Date()
            child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
            streak.lastDailyBonusAmount = newAmount
            streak.updateBonusAward(to: newAmount, on: today)
            streak.updatedAt = Date()
        }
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
        streak.updatedAt = Date()
    }
}
