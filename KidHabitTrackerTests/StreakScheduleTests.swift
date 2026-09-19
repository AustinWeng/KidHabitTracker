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
}
