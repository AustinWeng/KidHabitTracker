import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.13：部分通過（partial）算「已結案」——不再卡在「還剩 N 個」，當天其餘
/// 全過時照樣達成全完成、更新連續天數、發每日獎勵。
@MainActor
final class PartialCompletionTests: XCTestCase {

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

    private func seed(in context: ModelContext) throws -> (Family, UserProfile, StreakRecord, TaskAssignment) {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "沛沛", role: .child, avatarName: "figure.child")
        context.insert(child)
        let streak = StreakRecord(child: child)
        context.insert(streak)
        let template = TaskTemplate(
            family: family, title: "收玩具", iconName: "house.fill",
            category: .chores, difficulty: .medium
        )
        context.insert(template)
        let assignment = TaskAssignment(template: template, assignedTo: child, recurrenceRule: .daily)
        context.insert(assignment)
        try context.save()
        return (family, child, streak, assignment)
    }

    @discardableResult
    private func addToday(_ assignment: TaskAssignment, status: TaskStatus, in context: ModelContext) throws -> TaskInstance {
        let instance = TaskInstance(assignment: assignment, date: Date())
        instance.status = status
        context.insert(instance)
        try context.save()
        return instance
    }

    func testIsCompletedTreatsPartialAsClosed() {
        XCTAssertTrue(TaskSchedulerService.isCompleted(.approved))
        XCTAssertTrue(TaskSchedulerService.isCompleted(.partial))
        XCTAssertFalse(TaskSchedulerService.isCompleted(.submitted))
        XCTAssertFalse(TaskSchedulerService.isCompleted(.pending))
        XCTAssertFalse(TaskSchedulerService.isCompleted(.rejected))
        XCTAssertFalse(TaskSchedulerService.isCompleted(.expired))
    }

    func testPartialCountsAsCompletedToday() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (_, child, _, assignment) = try seed(in: context)
        try addToday(assignment, status: .approved, in: context)
        try addToday(assignment, status: .partial, in: context)

        XCTAssertEqual(TaskSchedulerService.todaysCompletedCount(for: child), 2)
        XCTAssertEqual(TaskSchedulerService.todaysTotalCount(for: child), 2)
        XCTAssertTrue(TaskSchedulerService.allTasksCompletedToday(for: child),
                      "修復前一個 partial 就永遠到不了全完成")

        // 還有一個沒做 → 「還剩 1 個」，不是全完成。
        try addToday(assignment, status: .pending, in: context)
        XCTAssertEqual(TaskSchedulerService.todaysCompletedCount(for: child), 2)
        XCTAssertEqual(TaskSchedulerService.todaysTotalCount(for: child) - TaskSchedulerService.todaysCompletedCount(for: child), 1)
        XCTAssertFalse(TaskSchedulerService.allTasksCompletedToday(for: child))
    }

    func testDailyBonusAndStreakWhenRestIsPartial() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (family, child, streak, assignment) = try seed(in: context)
        family.dailyCompletionBonusEnabled = true
        family.dailyCompletionBonusStars = 2
        try addToday(assignment, status: .approved, in: context)
        try addToday(assignment, status: .partial, in: context)

        PointsService.updateStreak(for: child)
        XCTAssertEqual(streak.currentStreak, 1)
        XCTAssertEqual(streak.lastCompletedDate, Date().startOfDay)

        let before = child.currentStars
        let bonus = PointsService.checkDailyBonus(for: child, family: family)
        XCTAssertEqual(bonus, 2, "修復前 partial 讓 checkDailyBonus 永遠回 0")
        XCTAssertEqual(child.currentStars - before, 2)
        // 同一天不重複發。
        XCTAssertEqual(PointsService.checkDailyBonus(for: child, family: family), 0)
    }

    /// partial 的星數仍是 50%（最低 1）——結案語意沒有改變給星規則。
    func testPartialStillAwardsHalfPoints() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (_, child, _, assignment) = try seed(in: context)
        let instance = try addToday(assignment, status: .submitted, in: context)
        instance.status = .partial
        PointsService.awardPoints(for: instance, child: child, partial: true)
        XCTAssertEqual(instance.maxPoints, 2)
        XCTAssertEqual(instance.pointsAwarded, 1)
        XCTAssertEqual(child.currentStars, 1)
    }
}
