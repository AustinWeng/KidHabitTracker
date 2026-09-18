import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.13：徽章定義與判定一致——「早起鳥」補上授予邏輯（連續 5 個排程日在
/// 08:00 前提交且通過）、「愛乾淨」改為連續 14 個衛生類排程日（描述一直是
/// 連續，實作原本是累計）。
@MainActor
final class BadgeConsistencyTests: XCTestCase {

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

    private func day(_ offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: today)!
    }

    private func at(_ hour: Int, on date: Date) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: date)!
    }

    private func seed(
        in context: ModelContext,
        category: TaskCategory,
        rule: RecurrenceRule = .daily,
        startDate: Date? = nil
    ) throws -> (UserProfile, TaskAssignment) {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "小孩", role: .child, avatarName: "figure.child")
        context.insert(child)
        let streak = StreakRecord(child: child)
        context.insert(streak)
        let template = TaskTemplate(
            family: family, title: category == .hygiene ? "刷牙" : "寫作業",
            iconName: "star.fill", category: category, difficulty: .easy
        )
        context.insert(template)
        let assignment = TaskAssignment(
            template: template, assignedTo: child, recurrenceRule: rule,
            startDate: startDate ?? day(-60)
        )
        context.insert(assignment)
        try context.save()
        return (child, assignment)
    }

    @discardableResult
    private func addInstance(
        _ assignment: TaskAssignment, on date: Date, status: TaskStatus = .approved,
        submittedHour: Int = 18, in context: ModelContext
    ) -> TaskInstance {
        let instance = TaskInstance(assignment: assignment, date: date)
        instance.status = status
        if status != .pending {
            instance.submittedAt = at(submittedHour, on: date)
        }
        if status == .approved || status == .partial { instance.reviewedAt = Date() }
        context.insert(instance)
        return instance
    }

    private func badges(_ child: UserProfile) -> Set<String> {
        Set((child.achievements ?? []).map { $0.badgeId })
    }

    // MARK: early_bird

    func testEarlyBirdAwardedAfterFiveConsecutiveEarlyDays() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (child, assignment) = try seed(in: context, category: .academics)
        for offset in -4...0 {
            addInstance(assignment, on: day(offset), submittedHour: 7, in: context)
        }
        try context.save()
        AchievementService.checkAchievements(for: child, in: context)
        XCTAssertTrue(badges(child).contains("early_bird"), "修復前 early_bird 沒有任何授予邏輯")
    }

    func testEarlyBirdNotAwardedWhenALateDayBreaksTheRun() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (child, assignment) = try seed(in: context, category: .academics)
        for offset in -5...0 {
            // 第三天 09:00 才交 → 前後各只湊到 2 和 3 天。
            addInstance(assignment, on: day(offset), submittedHour: offset == -2 ? 9 : 7, in: context)
        }
        try context.save()
        AchievementService.checkAchievements(for: child, in: context)
        XCTAssertFalse(badges(child).contains("early_bird"))
    }

    func testEarlyBirdRequiresApproval() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (child, assignment) = try seed(in: context, category: .academics)
        for offset in -4...0 {
            addInstance(assignment, on: day(offset), status: .submitted, submittedHour: 7, in: context)
        }
        try context.save()
        AchievementService.checkAchievements(for: child, in: context)
        XCTAssertFalse(badges(child).contains("early_bird"), "只交了還沒通過不算完成")
    }

    /// 沒排任務的日子中性：5 個早起日中間隔著 2 個沒排任務的日子仍算連續。
    func testEarlyBirdSkipsUnscheduledDays() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let earlyOffsets = [-6, -5, -2, -1, 0]
        let scheduledWeekdays = earlyOffsets.map { day($0).weekday }
        let (child, assignment) = try seed(in: context, category: .academics, rule: .custom(scheduledWeekdays))
        for offset in earlyOffsets {
            addInstance(assignment, on: day(offset), submittedHour: 6, in: context)
        }
        try context.save()
        AchievementService.checkAchievements(for: child, in: context)
        XCTAssertTrue(badges(child).contains("early_bird"))
    }

    // MARK: clean_star

    /// 體檢重現：14 個衛生類 approved 每隔 3 天一個（明顯非連續）→ 不該授予。
    func testCleanStarNotAwardedForScatteredHygieneApprovals() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (child, assignment) = try seed(in: context, category: .hygiene)
        for i in 0..<14 {
            addInstance(assignment, on: day(-3 * i), in: context)
        }
        try context.save()
        AchievementService.checkAchievements(for: child, in: context)
        XCTAssertFalse(badges(child).contains("clean_star"), "修復前只數累計 14 次就授予")
    }

    func testCleanStarAwardedForFourteenConsecutiveHygieneDays() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (child, assignment) = try seed(in: context, category: .hygiene)
        for offset in -13...0 {
            addInstance(assignment, on: day(offset), in: context)
        }
        try context.save()
        AchievementService.checkAchievements(for: child, in: context)
        XCTAssertTrue(badges(child).contains("clean_star"))
    }

    func testCleanStarBreaksOnMissedHygieneDay() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (child, assignment) = try seed(in: context, category: .hygiene)
        for offset in -14...0 {
            addInstance(assignment, on: day(offset), status: offset == -7 ? .pending : .approved, in: context)
        }
        try context.save()
        AchievementService.checkAchievements(for: child, in: context)
        XCTAssertFalse(badges(child).contains("clean_star"), "中間漏一天，前後各 7 天都不到 14")
    }

    /// 非衛生類的任務不影響「愛乾淨」的序列（只看衛生類排程日）。
    func testCleanStarIgnoresOtherCategories() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (child, hygiene) = try seed(in: context, category: .hygiene)
        let family = try XCTUnwrap(child.family)
        let chores = TaskTemplate(family: family, title: "收玩具", iconName: "house.fill",
                                  category: .chores, difficulty: .easy)
        context.insert(chores)
        let choresAssignment = TaskAssignment(template: chores, assignedTo: child, recurrenceRule: .daily,
                                              startDate: day(-60))
        context.insert(choresAssignment)
        for offset in -13...0 {
            addInstance(hygiene, on: day(offset), in: context)
            addInstance(choresAssignment, on: day(offset), status: .pending, in: context)   // 家事都沒做
        }
        try context.save()
        AchievementService.checkAchievements(for: child, in: context)
        XCTAssertTrue(badges(child).contains("clean_star"))
    }

    // MARK: longestRun helper

    func testLongestRunSkipsOpenToday() {
        let days = (-3...0).map { day($0) }
        // 今天還沒達標：不斷、也不算，前三天的 3 連仍成立。
        let run = AchievementService.longestRun(over: days, today: today) { !$0.isSameDay(as: today) }
        XCTAssertEqual(run, 3)
        // 昨天沒達標就斷了。
        let broken = AchievementService.longestRun(over: days, today: today) { !$0.isSameDay(as: day(-1)) }
        XCTAssertEqual(broken, 2)
    }
}
