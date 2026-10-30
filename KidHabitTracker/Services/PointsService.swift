import Foundation
import SwiftData

/// 1.17 第 4 個 PR：整個型別標成 `@MainActor`（規格 §4.2「Swift 6 隔離」）。
/// 呼叫端全部是 SwiftUI 的 View（本來就在主執行緒）與五個 `@MainActor` 測試檔，
/// `StarEventRecorder` 也是 `@MainActor`，所以「記事件 → 改星星」整段不會被切開。
@MainActor
struct PointsService {

    /// Child IDs that currently have an in-flight redemption on this device.
    /// Prevents a double-tap from deducting stars twice before the first save completes.
    /// 1.17：型別本身是 `@MainActor`，不再需要 `nonisolated(unsafe)`。
    private static var activeRedemptionChildIDs: Set<UUID> = []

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
    ///
    /// 1.17（§4.2）：`asg:<assignmentId>:<yyyyMMdd>:award`。用「指派＋日期」而不是
    /// instanceId——每台裝置各自產生今日實例，用 instanceId 會讓兩台核准同一天同一個
    /// 指派各套用一次。回傳 false ＝ outbox 寫入失敗，**星星沒有改**，呼叫端要回捲。
    @discardableResult
    static func awardPoints(
        for instance: TaskInstance,
        child: UserProfile,
        partial: Bool = false
    ) -> Bool {
        guard instance.pointsAwarded == 0 else { return true }   // 已發過＝視為成功

        let basePoints = instance.maxPoints
        let streak = child.streakRecord?.effectiveStreak ?? 0
        let bonus = streakBonus(for: streak)

        let total: Int
        if partial {
            total = max(1, basePoints / 2) // 50% for partial, minimum 1
        } else {
            total = basePoints + bonus
        }

        guard StarEventRecorder.shared.record(writing: child, { session in
            // `assignment` 是 optional（TaskInstance.swift:7）。拿不到時退到
            // `asgx:<instanceId>:award`：冪等性退化成「以 instanceId 為準」，但比起
            // 空 id 讓不同指派共用同一個事件 id（星星整批遺失）安全太多。
            let src = instance.assignment.map {
                StarEventSource.taskAward(assignmentId: $0.id, day: StarEventLedger.dayKey(instance.date))
            } ?? StarEventSource.taskAwardWithoutAssignment(instanceId: instance.id)
            return StarEvent.general(src: src, child: child.id, dCur: total, dTot: total,
                                     ep: session.epoch, by: session.by)
        }) != .failed else { return false }

        instance.pointsAwarded = total
        instance.updatedAt = Date()
        child.currentStars += total
        child.totalStarsEarned += total
        child.updatedAt = Date()
        child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
        return true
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

        // 1.17（§4.2）：先決定 redemption 的 id，事件的 src 才能和實體 id 一致。
        // 寫入失敗一樣回 nil，呼叫端用 `StarEventRecorder.shared.lastFailure` 分辨
        // 「星星不夠」和「紀錄寫不進去」。
        let redemptionId = UUID()
        guard StarEventRecorder.shared.record(writing: child, { session in
            StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemptionId),
                              child: child.id, dCur: -reward.cost, dTot: 0,
                              ep: session.epoch, by: session.by)
        }) != .failed else { return nil }

        let redemption = RewardRedemption(reward: reward, redeemedBy: child)
        redemption.id = redemptionId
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

        // 1.17（§4.2）：全勤走暫存器事件，`amount` 是「這次操作之後，這個小孩當天的
        // 全勤金額」。上面的 `lastDailyBonusDate` 去重保證走到這裡時當天金額是 0，
        // 所以操作後就是 `bonus`。寫入失敗回 0（＝沒有發獎勵），星星不動。
        guard StarEventRecorder.shared.record(writing: child, { session in
            StarEvent.bonusSet(child: child.id, dayKey: StarEventLedger.dayKey(today),
                               amount: bonus, ep: session.epoch, by: session.by)
        }) != .failed else { return 0 }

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
    ///
    /// 1.17（§4.2）：兩個分支各記一筆 `bonusset`——關閉是 `amount = 0`、調整是
    /// `amount = newAmount`。**送的是「當天最終金額」，不是 δ**，所以下面四處
    /// `max(0, …)` 的 clamp 不影響事件，建立者端自己算差額。
    /// 回傳 false ＝ outbox 寫入失敗、星星沒有改，呼叫端要回捲並且不要存檔。
    @discardableResult
    static func revokeOrAdjustTodayBonus(for child: UserProfile, family: Family) -> Bool {
        guard let streak = child.streakRecord else { return true }

        // Only act if the bonus was awarded today.
        let today = Calendar.current.startOfDay(for: Date())
        guard let lastDate = streak.lastDailyBonusDate,
              Calendar.current.isDate(lastDate, inSameDayAs: today) else { return true }

        // Recover the original amount; fall back to the current family setting
        // for bonuses awarded before lastDailyBonusAmount was tracked.
        let oldAmount = streak.lastDailyBonusAmount > 0
            ? streak.lastDailyBonusAmount
            : max(1, family.dailyCompletionBonusStars)

        if !family.dailyCompletionBonusEnabled {
            // Feature turned off — revoke the bonus entirely.
            guard StarEventRecorder.shared.record(writing: child, { session in
                StarEvent.bonusSet(child: child.id, dayKey: StarEventLedger.dayKey(today),
                                   amount: 0, ep: session.epoch, by: session.by)
            }) != .failed else { return false }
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
            guard newAmount != oldAmount else { return true }
            let diff = newAmount - oldAmount
            guard StarEventRecorder.shared.record(writing: child, { session in
                StarEvent.bonusSet(child: child.id, dayKey: StarEventLedger.dayKey(today),
                                   amount: newAmount, ep: session.epoch, by: session.by)
            }) != .failed else { return false }
            child.currentStars = max(0, child.currentStars + diff)
            child.totalStarsEarned = max(0, child.totalStarsEarned + diff)
            child.updatedAt = Date()
            child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
            streak.lastDailyBonusAmount = newAmount
            streak.updateBonusAward(to: newAmount, on: today)
            streak.updatedAt = Date()
        }
        return true
    }

    // MARK: - 1.17.1 家長校正星星

    /// 1.17.1：家長直接校正小孩的星星（「編輯小孩 → 星星校正」、「雙向同步前的備份 → 還原星星」）。
    /// 以前 App 沒有這個入口，家長只能靠「每日完成獎勵 → 額外獎勵星數」（`Stepper 1...5`）補星，
    /// 才會有「最多只能加 5 點」的回報。
    ///
    /// 寫法比照 `applyPenalty`：先記事件、成功才改值。src 沿用確認卡的 `adj:`（每次一個新 id、
    /// **沒有冪等性**——呼叫端套用中要停用按鈕防連點，`record` 失敗絕不自動重試）。
    /// 成員裝置已啟用雙向同步時是一筆待套用事件（建立者合併時套用）；建立者路線記成自己的事件；
    /// 1.16 路線（`.notRecording`）照常直接改值。
    ///
    /// - Parameters:
    ///   - dCur: 目前星星的差額。夾到「改完 ≥ 0」，事件記**夾過的實際差額**（同 `applyPenalty`：
    ///     記名目值會讓建立者端扣得比本機多）。
    ///   - dTot: 累積星星的差額。nil（預設）＝和目前星星對稱（＝夾過的 dCur，可負）；夾法見
    ///     `correctedDeltas`（1.17.1 第二輪 F5：以前只收 ≥ 0，誤按 +100 再 −100 會讓等級永久跳升）。
    ///   - src: 事件來源。預設每次一個新的 `adj:`（沒有冪等性）；還原備份傳可重現的 id（F6）。
    /// - Returns: false ＝ outbox 寫入失敗、星星沒有改，呼叫端要 `discard()`／回捲、不要存檔。
    ///   兩個差額都是 0 時什麼都不做、回 true。
    @discardableResult
    static func adjustStars(child: UserProfile, dCur: Int, dTot: Int? = nil,
                            src: String = StarEventSource.adjustment()) -> Bool {
        guard dCur != 0 || (dTot ?? 0) != 0 else { return true }
        let (actualCur, actualTot) = correctedDeltas(currentStars: child.currentStars,
                                                     totalStarsEarned: child.totalStarsEarned,
                                                     dCur: dCur, dTot: dTot)
        guard actualCur != 0 || actualTot != 0 else { return true }
        guard StarEventRecorder.shared.record(writing: child, { session in
            StarEvent.general(src: src,
                              child: child.id, dCur: actualCur, dTot: actualTot,
                              ep: session.epoch, by: session.by)
        }) != .failed else { return false }
        child.currentStars = max(0, child.currentStars + actualCur)
        child.totalStarsEarned = max(0, child.totalStarsEarned + actualTot)
        child.updatedAt = Date()
        child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
        return true
    }

    /// 1.17.1 第二輪（F5）：校正實際要記的兩個差額（純函式，畫面預覽與 `adjustStars` 共用）。
    ///
    /// * 目前星星：夾到「改完 ≥ 0」。
    /// * 累積星星：預設＝夾過的目前星星差額（對稱：+100 再 −100 累積回到原值，等級不會永久跳升）；
    ///   套用後必須維持 `累積 ≥ 目前`（等級看累積星星，累積少於目前沒有意義），所以下限＝
    ///   `改完的目前 − 原本的累積`——下修時 dTot ≥ −(累積 − 改完的目前)。也不會低於 0。
    static func correctedDeltas(currentStars: Int, totalStarsEarned: Int,
                                dCur: Int, dTot: Int? = nil) -> (cur: Int, tot: Int) {
        let actualCur = max(dCur, -max(0, currentStars))
        let newCurrent = max(0, currentStars + actualCur)
        let wanted = dTot ?? actualCur
        let actualTot = max(wanted, newCurrent - totalStarsEarned, -max(0, totalStarsEarned))
        return (actualCur, actualTot)
    }

    // MARK: - 1.9 Agreement (約定) — penalty / redeem / revoke

    /// Deducts stars for an agreement record. Floor is 0 — stars never go
    /// negative (protective design: no "反正都沒了" giving-up spiral), and
    /// `totalStarsEarned` is untouched so the level never regresses.
    /// Returns the number of stars ACTUALLY deducted (may be less than
    /// `stars` when the balance hits the floor).
    ///
    /// 1.17（§4.2）：`pen:<recordId>:apply`，δ 用**函式內 clamp 過的 `actual`**，不是
    /// 呼叫端傳進來的 `stars`——記名目值會讓建立者端扣得比本機多，小孩直接少星。
    /// `recordId` 要和呼叫端接著建立的 `PenaltyRecord.id` 一致（AgreementSheetView 先
    /// 產生 id 再傳進來）。寫入失敗回 0 並設 `StarEventRecorder.shared.transactionFailed`，
    /// 星星不動，呼叫端不要建立記錄。
    @discardableResult
    static func applyPenalty(child: UserProfile, stars: Int, recordId: UUID = UUID()) -> Int {
        guard stars > 0 else { return 0 }
        let actual = min(stars, max(0, child.currentStars))
        guard actual > 0 else { return 0 }
        guard StarEventRecorder.shared.record(writing: child, { session in
            StarEvent.general(src: StarEventSource.penaltyApply(penaltyId: recordId),
                              child: child.id, dCur: -actual, dTot: 0,
                              ep: session.epoch, by: session.by)
        }) != .failed else { return 0 }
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
            // 1.17（§4.2）：補救任務**不走 awardPoints**，src 一定是 `pen:<id>:makeup`。
            // 寫入失敗就整個不動（記錄狀態也不改），呼叫端看 transactionFailed 回捲。
            guard StarEventRecorder.shared.record(writing: child, { session in
                StarEvent.general(src: StarEventSource.penaltyMakeup(penaltyId: record.id),
                                  child: child.id, dCur: giveBack, dTot: 0,
                                  ep: session.epoch, by: session.by)
            }) != .failed else { return 0 }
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
            // 1.17（§4.2）：`pen:<id>:revoke`，δ ＝ 淨值 `remainingStars`。
            guard StarEventRecorder.shared.record(writing: child, { session in
                StarEvent.general(src: StarEventSource.penaltyRevoke(penaltyId: record.id),
                                  child: child.id, dCur: refund, dTot: 0,
                                  ep: session.epoch, by: session.by)
            }) != .failed else { return 0 }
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
