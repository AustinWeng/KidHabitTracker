import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.13：連續達成改以「排程日」計算——完成記在任務自己的日子（昨天交、今天
/// 核可仍算昨天）、沒排任務的日子中性（不斷也不加）、漏掉有排任務的日子
/// 才斷；亂序核可（先核今天再補核昨天）會自我修復。
@MainActor
final class StreakScheduleTests: XCTestCase {

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        return try ModelContainer(for: schema,
                                  configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }

    private let today = Date().startOfDay

    private func day(_ offset: Int, from base: Date? = nil) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: base ?? today)!
    }

    private struct Fixture {
        let family: Family
        let child: UserProfile
        let streak: StreakRecord
        let assignment: TaskAssignment
    }

    /// Family + child + streak record + one template assigned with `rule`
    /// starting `startDaysAgo` days ago (insert 完先 save，關係才可靠)。
    private func seed(
        in context: ModelContext,
        rule: RecurrenceRule = .daily,
        startDate: Date? = nil
    ) throws -> Fixture {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "小孩", role: .child, avatarName: "figure.child")
        context.insert(child)
        let streak = StreakRecord(child: child)
        context.insert(streak)
        let template = TaskTemplate(
            family: family, title: "寫作業", iconName: "pencil",
            category: .academics, difficulty: .easy
        )
        context.insert(template)
        let assignment = TaskAssignment(
            template: template, assignedTo: child, recurrenceRule: rule,
            startDate: startDate ?? day(-30)
        )
        context.insert(assignment)
        try context.save()
        return Fixture(family: family, child: child, streak: streak, assignment: assignment)
    }

    @discardableResult
    private func addInstance(
        _ assignment: TaskAssignment, on date: Date, status: TaskStatus, in context: ModelContext
    ) throws -> TaskInstance {
        let instance = TaskInstance(assignment: assignment, date: date)
        instance.status = status
        if status != .pending { instance.submittedAt = date }
        if status == .approved || status == .partial { instance.reviewedAt = Date() }
        context.insert(instance)
        try context.save()
        return instance
    }

    // MARK: (a) 昨天提交、今天核可 → 記在昨天，不斷連續

    func testLateApprovalOfYesterdayCountsForYesterday() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let f = try seed(in: context)
        f.streak.currentStreak = 3
        f.streak.lastCompletedDate = day(-2)
        try addInstance(f.assignment, on: day(-2), status: .approved, in: context)

        // 昨天的任務今天早上才核可；今天的還沒做。
        try addInstance(f.assignment, on: day(-1), status: .approved, in: context)
        let todayTask = try addInstance(f.assignment, on: today, status: .pending, in: context)
        PointsService.updateStreak(for: f.child)
        XCTAssertEqual(f.streak.currentStreak, 4, "昨天補核可後應記為第 4 天")
        XCTAssertEqual(f.streak.lastCompletedDate, day(-1))
        XCTAssertEqual(f.streak.effectiveStreak, 4, "今天還沒做完是進行中，不算斷")

        // 今天全過 → 第 5 天（修復前：daysDiff=2 → 重置為 1）。
        todayTask.status = .approved
        todayTask.reviewedAt = Date()
        try context.save()
        PointsService.updateStreak(for: f.child)
        XCTAssertEqual(f.streak.currentStreak, 5)
        XCTAssertEqual(f.streak.lastCompletedDate, today)
        XCTAssertEqual(f.streak.longestStreak, 5)
    }

    // MARK: (b) 平日限定排程：週末沒任務＝中性，週一接著算

    func testWeekdayOnlyScheduleSkipsWeekend() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        // 以最近一個（含今天的）週一當「今天」；週五＝週一減 3。
        let offsetToMonday = (today.weekday - 2 + 7) % 7
        let monday = day(-offsetToMonday)
        let friday = day(-3, from: monday)
        let f = try seed(in: context, rule: .custom([2, 3, 4, 5, 6]), startDate: day(-14, from: monday))
        f.streak.currentStreak = 5
        f.streak.lastCompletedDate = friday
        try addInstance(f.assignment, on: friday, status: .approved, in: context)
        try addInstance(f.assignment, on: monday, status: .approved, in: context)

        PointsService.updateStreak(for: f.child, today: monday)
        XCTAssertEqual(f.streak.currentStreak, 6, "週六日沒排任務不該打斷連續（修復前重置為 1）")
        XCTAssertEqual(f.streak.lastCompletedDate, monday)
        XCTAssertFalse(TaskSchedulerService.isScheduled(for: f.child, on: day(-1, from: monday), today: monday))
        XCTAssertFalse(TaskSchedulerService.isScheduled(for: f.child, on: day(-2, from: monday), today: monday))
    }

    // MARK: 有排任務卻沒做的日子才會斷

    func testMissedScheduledDayResetsRun() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let f = try seed(in: context)
        f.streak.currentStreak = 3
        f.streak.longestStreak = 3
        f.streak.lastCompletedDate = day(-2)
        try addInstance(f.assignment, on: day(-2), status: .approved, in: context)
        try addInstance(f.assignment, on: day(-1), status: .pending, in: context)   // 漏做
        try addInstance(f.assignment, on: today, status: .approved, in: context)

        PointsService.updateStreak(for: f.child)
        XCTAssertEqual(f.streak.currentStreak, 1)
        XCTAssertEqual(f.streak.lastCompletedDate, today)
        XCTAssertEqual(f.streak.longestStreak, 3, "最長紀錄不因重置而變")
    }

    /// 每天的指派、卻連實例都沒有（家裡幾天沒開 app）＝漏做，和 1.13 前一樣會斷。
    func testDaysWithoutInstancesOnDailyRuleCountAsMissed() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let f = try seed(in: context)
        f.streak.currentStreak = 6
        f.streak.lastCompletedDate = day(-4)
        try addInstance(f.assignment, on: day(-4), status: .approved, in: context)
        XCTAssertEqual(f.streak.effectiveStreak, 0, "中間三天有排任務卻沒有任何實例＝漏做")

        try addInstance(f.assignment, on: today, status: .approved, in: context)
        PointsService.updateStreak(for: f.child)
        XCTAssertEqual(f.streak.currentStreak, 1)
    }

    // MARK: 沒有任何指派的空檔＝中性

    func testGapWithoutAssignmentsIsNeutral() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        // 指派從今天才開始：前面 5 天沒排任務。
        let f = try seed(in: context, startDate: today)
        f.streak.currentStreak = 4
        f.streak.lastCompletedDate = day(-5)
        XCTAssertEqual(f.streak.effectiveStreak, 4, "空檔不該讓顯示歸零")

        try addInstance(f.assignment, on: today, status: .approved, in: context)
        PointsService.updateStreak(for: f.child)
        XCTAssertEqual(f.streak.currentStreak, 5)
        XCTAssertEqual(f.streak.lastCompletedDate, today)
    }

    // MARK: 亂序核可自我修復

    func testOutOfOrderApprovalRepairsRun() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let f = try seed(in: context)
        for offset in [-4, -3, -2] {
            try addInstance(f.assignment, on: day(offset), status: .approved, in: context)
        }
        f.streak.currentStreak = 3
        f.streak.lastCompletedDate = day(-2)
        let yesterday = try addInstance(f.assignment, on: day(-1), status: .submitted, in: context)
        try addInstance(f.assignment, on: today, status: .approved, in: context)

        // 家長先核了今天的——此刻昨天還沒審，連續暫時視為斷。
        PointsService.updateStreak(for: f.child)
        XCTAssertEqual(f.streak.currentStreak, 1)
        XCTAssertEqual(f.streak.lastCompletedDate, today)

        // 再補核昨天的 → 從資料重新推回 5 天。
        yesterday.status = .approved
        yesterday.reviewedAt = Date()
        try context.save()
        PointsService.updateStreak(for: f.child)
        XCTAssertEqual(f.streak.currentStreak, 5)
        XCTAssertEqual(f.streak.lastCompletedDate, today)
        XCTAssertEqual(f.streak.longestStreak, 5)
    }

    /// 重複呼叫不會重複加（冪等）。
    func testUpdateStreakIsIdempotent() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let f = try seed(in: context)
        try addInstance(f.assignment, on: day(-1), status: .approved, in: context)
        try addInstance(f.assignment, on: today, status: .approved, in: context)
        PointsService.updateStreak(for: f.child)
        PointsService.updateStreak(for: f.child)
        PointsService.updateStreak(for: f.child)
        XCTAssertEqual(f.streak.currentStreak, 2)
        XCTAssertEqual(f.streak.lastCompletedDate, today)
    }

    // MARK: effectiveStreak（顯示／加成用）與排程日語意一致

    func testEffectiveStreakNeutralOverUnscheduledGapButZeroAfterMiss() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        // 只排「3 天前的星期幾」和「今天的星期幾」：中間兩天沒任務。
        let f = try seed(in: context, rule: .custom([day(-3).weekday, today.weekday]))
        f.streak.currentStreak = 4
        f.streak.lastCompletedDate = day(-3)
        try addInstance(f.assignment, on: day(-3), status: .approved, in: context)
        XCTAssertEqual(f.streak.effectiveStreak, 4, "沒排任務的兩天是中性的")

        // 昨天硬是出現一張沒做的任務（實例存在＝當天有排）→ 漏做 → 歸零。
        try addInstance(f.assignment, on: day(-1), status: .pending, in: context)
        XCTAssertEqual(f.streak.effectiveStreak, 0)
    }

    func testEffectiveStreakStaysWhenGapDaysWereCompletedLate() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let f = try seed(in: context)
        f.streak.currentStreak = 3
        f.streak.lastCompletedDate = day(-3)
        // 前天、昨天都做完了（家長晚了才核可，還沒記進 currentStreak）。
        try addInstance(f.assignment, on: day(-2), status: .approved, in: context)
        try addInstance(f.assignment, on: day(-1), status: .partial, in: context)
        XCTAssertEqual(f.streak.effectiveStreak, 3, "中間的日子都有做完就不算斷")
    }

    // MARK: 1.17.6 E-P1-1：撤銷約定後，那一天的補救任務（.expired）不算「有排任務沒做完」

    /// 照 `AgreementHistoryView.revoke` 的順序：退星、補救任務改 `.expired`、刪記錄。
    @discardableResult
    private func addRevokedMakeup(for child: UserProfile, on date: Date, in context: ModelContext) throws -> TaskInstance {
        child.currentStars = max(child.currentStars, 3)
        let actual = PointsService.applyPenalty(child: child, stars: 2)
        let record = PenaltyRecord(child: child, reason: "說謊", stars: actual)
        let makeup = TaskInstance(makeupFor: child, title: "幫忙做家事", pointValue: actual, date: date)
        record.makeupInstanceId = makeup.id
        context.insert(makeup)
        context.insert(record)
        try context.save()
        _ = PointsService.revokePenalty(record: record, child: child)
        makeup.status = .expired
        makeup.updatedAt = Date()
        context.delete(record)
        try context.save()
        return makeup
    }

    /// 週六（平日限定排程的中性日）記約定＋補救、之後撤銷；週一正常完成 → 連勝接著算。
    func testRevokedMakeupDoesNotPoisonNeutralWeekend() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let offsetToMonday = (today.weekday - 2 + 7) % 7
        let monday = day(-offsetToMonday)
        let friday = day(-3, from: monday)
        let saturday = day(-2, from: monday)
        let f = try seed(in: context, rule: .custom([2, 3, 4, 5, 6]), startDate: day(-14, from: monday))
        f.streak.currentStreak = 5
        f.streak.longestStreak = 5
        f.streak.lastCompletedDate = friday
        try addInstance(f.assignment, on: friday, status: .approved, in: context)
        try addRevokedMakeup(for: f.child, on: saturday, in: context)
        try addInstance(f.assignment, on: monday, status: .approved, in: context)

        XCTAssertFalse(TaskSchedulerService.isScheduled(for: f.child, on: saturday, today: monday),
                       "撤銷後的補救任務不該讓週六變成「有排任務」")
        XCTAssertFalse(TaskSchedulerService.hasMissedScheduledDay(for: f.child, after: friday, before: monday, today: monday),
                       "撤銷約定不該讓週六被判漏做")
        PointsService.updateStreak(for: f.child, today: monday)
        XCTAssertEqual(f.streak.currentStreak, 6, "撤銷約定後連勝不該被重置（修正前重置為 1）")
        XCTAssertEqual(f.streak.lastCompletedDate, monday)
    }

    /// 平日：某天正常任務都做完、補救任務撤銷 → 那天照樣算完成，連勝與 effectiveStreak 不歸零。
    func testRevokedMakeupOnWeekdayKeepsDayComplete() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let f = try seed(in: context)
        f.streak.currentStreak = 1
        f.streak.longestStreak = 1
        f.streak.lastCompletedDate = day(-3)
        try addInstance(f.assignment, on: day(-3), status: .approved, in: context)
        try addInstance(f.assignment, on: day(-2), status: .approved, in: context)
        try addRevokedMakeup(for: f.child, on: day(-2), in: context)
        try addInstance(f.assignment, on: day(-1), status: .approved, in: context)

        XCTAssertTrue(TaskSchedulerService.isDayComplete(for: f.child, on: day(-2)),
                      "正常任務都做完、補救已撤銷的那天要算完成")
        XCTAssertEqual(f.streak.effectiveStreak, 1, "updateStreak 前顯示用的連勝不該因撤銷歸零")
        PointsService.updateStreak(for: f.child)
        XCTAssertEqual(f.streak.currentStreak, 3, "撤銷約定後連勝不該被重置")
        XCTAssertEqual(f.streak.lastCompletedDate, day(-1))
        XCTAssertEqual(PointsService.derivedRun(for: f.child, endingAt: day(-1)), 3)
    }

    /// 回歸：沒撤銷的補救任務照舊進排程日索引——待做／已退回＝那天有排沒做完；已完成＝那天算完成。
    func testUnrevokedMakeupStillCountsInScheduleIndex() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let offsetToMonday = (today.weekday - 2 + 7) % 7
        let monday = day(-offsetToMonday)
        let saturday = day(-2, from: monday)
        let sunday = day(-1, from: monday)
        let f = try seed(in: context, rule: .custom([2, 3, 4, 5, 6]), startDate: day(-14, from: monday))

        let pending = TaskInstance(makeupFor: f.child, title: "幫忙做家事", pointValue: 1, date: saturday)
        context.insert(pending)
        let approved = TaskInstance(makeupFor: f.child, title: "整理書桌", pointValue: 1, date: sunday)
        approved.status = .approved
        approved.reviewedAt = sunday
        context.insert(approved)
        try context.save()

        XCTAssertTrue(TaskSchedulerService.isScheduled(for: f.child, on: saturday, today: monday))
        XCTAssertFalse(TaskSchedulerService.isDayComplete(for: f.child, on: saturday, today: monday))
        XCTAssertTrue(TaskSchedulerService.isScheduled(for: f.child, on: sunday, today: monday))
        XCTAssertTrue(TaskSchedulerService.isDayComplete(for: f.child, on: sunday, today: monday))

        pending.status = .rejected
        try context.save()
        XCTAssertTrue(TaskSchedulerService.isScheduled(for: f.child, on: saturday, today: monday),
                      "已退回的補救任務仍是未結案，照舊算有排")
        XCTAssertFalse(TaskSchedulerService.isDayComplete(for: f.child, on: saturday, today: monday))
    }

    // MARK: 1.17.6 E-P1-1 補修：當天退回、同一天撤銷——今天的清單不留過期的補救，全勤照發

    /// 今天記約定＋補救 → 小孩當天提交 → 家長當天退回（`reviewedAt`＝今天）。
    /// 退回照 `ApprovalQueueView.rejectTask` 的寫法（status、reviewedAt、updatedAt）。
    private func addRejectedTodayMakeup(for child: UserProfile, in context: ModelContext) throws -> (TaskInstance, PenaltyRecord) {
        child.currentStars = max(child.currentStars, 3)
        let actual = PointsService.applyPenalty(child: child, stars: 2)
        let record = PenaltyRecord(child: child, reason: "說謊", stars: actual)
        let makeup = TaskInstance(makeupFor: child, title: "幫忙做家事", pointValue: actual, date: Date())
        record.makeupInstanceId = makeup.id
        context.insert(makeup)
        context.insert(record)
        try context.save()
        makeup.status = .submitted
        makeup.submittedAt = Date()
        try context.save()
        makeup.status = .rejected
        makeup.reviewedAt = Date()
        makeup.updatedAt = Date()
        try context.save()
        return (makeup, record)
    }

    /// 當天退回、同一天撤銷：小孩把今天其他任務都做完 → 今天的清單不含那筆補救、今天算完成、全勤星星有發。
    func testSameDayRejectedThenRevokedMakeupDoesNotBlockToday() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let f = try seed(in: context)
        f.family.dailyCompletionBonusEnabled = true
        f.family.dailyCompletionBonusStars = 2
        let (makeup, record) = try addRejectedTodayMakeup(for: f.child, in: context)

        // 同一天撤銷：照 `AgreementHistoryView.revoke`（AgreementSheetView.swift:785 退星、
        // :797-802 把未完成的補救改 `.expired`、只更新 `updatedAt`（不清 `reviewedAt`）、:803 刪記錄）。
        _ = PointsService.revokePenalty(record: record, child: f.child)
        makeup.status = .expired
        makeup.updatedAt = Date()
        context.delete(record)
        try context.save()
        XCTAssertTrue(makeup.reviewedAt?.isSameDay(as: today) ?? false, "前提：退回時間是今天")

        // 小孩把今天其他任務都做完。
        try addInstance(f.assignment, on: today, status: .approved, in: context)

        let todays = TaskSchedulerService.todaysTasks(for: f.child)
        XCTAssertFalse(todays.contains { $0.id == makeup.id }, "撤銷後的補救不該留在今天的清單（修正前因 reviewedAt 是今天而留下）")
        XCTAssertEqual(todays.count, 1)
        XCTAssertTrue(TaskSchedulerService.isDayComplete(for: f.child, on: today, today: today),
                      "正常任務都做完、補救已撤銷的今天要算完成")
        XCTAssertTrue(TaskSchedulerService.allTasksCompletedToday(for: f.child))

        let before = f.child.currentStars
        XCTAssertEqual(PointsService.checkDailyBonus(for: f.child, family: f.family), 2,
                       "撤銷約定後，其他任務都做完要發全勤星星")
        XCTAssertEqual(f.child.currentStars - before, 2)
    }

    /// 對照：當天退回、約定沒撤銷（`.rejected`）→ 仍留在今天的清單，今天不算完成、不發全勤。
    func testSameDayRejectedUnrevokedMakeupStaysInToday() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let f = try seed(in: context)
        f.family.dailyCompletionBonusEnabled = true
        f.family.dailyCompletionBonusStars = 2
        let (makeup, _) = try addRejectedTodayMakeup(for: f.child, in: context)
        try addInstance(f.assignment, on: today, status: .approved, in: context)

        let todays = TaskSchedulerService.todaysTasks(for: f.child)
        XCTAssertTrue(todays.contains { $0.id == makeup.id }, "退回但沒撤銷的補救仍要留在今天的清單讓小孩重做")
        XCTAssertEqual(todays.count, 2)
        XCTAssertFalse(TaskSchedulerService.isDayComplete(for: f.child, on: today, today: today))
        XCTAssertFalse(TaskSchedulerService.allTasksCompletedToday(for: f.child))
        XCTAssertEqual(PointsService.checkDailyBonus(for: f.child, family: f.family), 0)
    }
}
