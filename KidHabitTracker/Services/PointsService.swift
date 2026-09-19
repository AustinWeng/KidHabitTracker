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
        let streak = child.streakRecord?.effectiveStreak ?? 0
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

    // MARK: - 1.9 Agreement (約定) — penalty / redeem / revoke

    /// Deducts stars for an agreement record. Floor is 0 — stars never go
    /// negative (protective design: no "反正都沒了" giving-up spiral), and
    /// `totalStarsEarned` is untouched so the level never regresses.
    /// Returns the number of stars ACTUALLY deducted (may be less than
    /// `stars` when the balance hits the floor).
    @discardableResult
    static func applyPenalty(child: UserProfile, stars: Int) -> Int {
        guard stars > 0 else { return 0 }
        let actual = min(stars, max(0, child.currentStars))
        guard actual > 0 else { return 0 }
        child.currentStars -= actual
        child.updatedAt = Date()
        child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
        return actual
    }

    /// Earns back the stars of a completed+approved makeup task. Adds back
    /// at most the record's remaining (un-redeemed) deduction — a makeup
    /// task can never mint more stars than the agreement removed.
    /// `totalStarsEarned` stays untouched (the give-back restores balance,
    /// it is not new earning). Idempotent: an already-redeemed record
    /// returns 0. Returns the stars actually given back.
    @discardableResult
    static func redeemPenalty(record: PenaltyRecord, child: UserProfile, makeupPointValue: Int) -> Int {
        guard record.statusEnum == .active else { return 0 }
        let giveBack = min(record.remainingStars, max(0, makeupPointValue))
        if giveBack > 0 {
            child.currentStars += giveBack
            child.updatedAt = Date()
            child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
        }
        record.redeemedStars += giveBack
        record.statusEnum = .redeemed
        record.updatedAt = Date()
        return giveBack
    }

    /// Revokes (撤銷) an agreement record: refunds the NET deduction that is
    /// still outstanding (actually-deducted stars minus anything already
    /// earned back), so a revoke after redemption doesn't double-refund.
    /// The caller is responsible for tombstoning + deleting the record and
    /// removing its makeup instance. Returns the stars refunded.
    @discardableResult
    static func revokePenalty(record: PenaltyRecord, child: UserProfile) -> Int {
        let refund = record.remainingStars
        if refund > 0 {
            child.currentStars += refund
            child.updatedAt = Date()
            child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
        }
        record.statusEnum = .revoked
        record.updatedAt = Date()
        return refund
    }

    /// Sum of stars deducted today across the WHOLE family — the value the
    /// daily cap compares against. Counts what was actually deducted
    /// (`stars`), including records later redeemed; revoked records are
    /// deleted so they naturally drop out.
    static func todaysPenaltyTotal(for family: Family) -> Int {
        let today = Calendar.current.startOfDay(for: Date())
        return (family.profiles ?? [])
            .flatMap { $0.penaltyRecords ?? [] }
            .filter { Calendar.current.isDate($0.createdAt, inSameDayAs: today) }
            .reduce(0) { $0 + $1.stars }
    }

    /// Stars still deductible today under the family's cap.
    /// Returns Int.max when the cap is disabled.
    static func remainingPenaltyAllowanceToday(for family: Family) -> Int {
        guard family.dailyPenaltyCapEnabled else { return .max }
        return max(0, family.dailyPenaltyCap - todaysPenaltyTotal(for: family))
    }

    /// Advance the streak from the task data (1.13 rewrite).
    ///
    /// The streak counts consecutive *scheduled* days — days the child had
    /// tasks (see TaskSchedulerService's scheduled-day note) — on which every
    /// task was closed (approved / partial).
    /// - Completion is credited to the task's own day, so yesterday's
    ///   submission approved this morning still counts for yesterday.
    /// - Days with nothing scheduled (weekends on a 平日 schedule) are
    ///   neutral: they neither break nor extend the run.
    /// - Today, while still open, is "in progress" and never breaks the run.
    ///
    /// Safe to call at any time and idempotent: it credits every complete
    /// scheduled day after `lastCompletedDate`, then re-derives the run
    /// length backwards from the data so an out-of-order approval (today
    /// approved before yesterday's late submission) repairs itself.
    /// `today` is injectable for tests.
    static func updateStreak(for child: UserProfile, today: Date = Date().startOfDay) {
        guard let streak = child.streakRecord else { return }
        let today = today.startOfDay
        let previousLast = streak.lastCompletedDate?.startOfDay

        // 1. Forward catch-up: credit every complete scheduled day after the
        //    last credited one; a missed past day resets the run.
        var current = streak.currentStreak
        var last = previousLast
        var broken = false
        for entry in TaskSchedulerService.scheduledDays(for: child, after: previousLast, through: today, today: today) {
            if entry.isComplete {
                current = (last == nil || broken) ? 1 : current + 1
                last = entry.day
                broken = false
            } else if !entry.day.isSameDay(as: today) {
                broken = true
            }
        }
        guard let credited = last else { return }   // never completed a day yet

        // 2. Backward re-derivation: the run ending at `credited`, read
        //    straight from the data (a lower bound when history is longer
        //    than the lookback). The stored value never falls below it.
        current = max(current, derivedRun(for: child, endingAt: credited, today: today))

        guard credited != previousLast || current != streak.currentStreak else { return }
        streak.currentStreak = current
        streak.lastCompletedDate = credited
        streak.longestStreak = max(streak.longestStreak, current)
        streak.updatedAt = Date()
    }

    /// Length of the run of consecutive complete scheduled days ending at
    /// `end`, looking back at most `lookbackDays`. Stops at the first
    /// incomplete scheduled day (unscheduled days are skipped).
    static func derivedRun(
        for child: UserProfile,
        endingAt end: Date,
        today: Date = Date().startOfDay,
        lookbackDays: Int = 60
    ) -> Int {
        let end = end.startOfDay
        let start = Calendar.current.date(byAdding: .day, value: -lookbackDays, to: end) ?? end
        let days = TaskSchedulerService.scheduledDays(for: child, after: start, through: end, today: today)
        var run = 0
        for entry in days.reversed() {
            guard entry.isComplete else { break }
            run += 1
        }
        return run
    }
}
