import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.12.2：漏做的日子後，過期的連續天數不能再拿來加成或顯示。
@MainActor
final class StreakExpiryTests: XCTestCase {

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

    private func daysAgo(_ n: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: -n, to: Date().startOfDay)!
    }

    /// 與 AchievementServiceTests.runCheck 相同的建模順序：insert 完先 save，
    /// 關係才可靠。
    private func seed(in context: ModelContext) throws -> (Family, UserProfile, StreakRecord) {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "小孩", role: .child, avatarName: "figure.child")
        context.insert(child)
        let streak = StreakRecord(child: child)
        context.insert(streak)
        try context.save()
        return (family, child, streak)
    }

    func testEffectiveStreakKeepsYesterdayAndToday() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (_, _, record) = try seed(in: context)
        record.currentStreak = 6
        record.lastCompletedDate = daysAgo(1)
        XCTAssertEqual(record.effectiveStreak, 6)
        record.lastCompletedDate = daysAgo(0)
        XCTAssertEqual(record.effectiveStreak, 6)
    }

    /// 1.13 排程日語意：昨天有排任務（每天的指派）卻沒有任何實例＝漏做，
    /// 連續失效；沒排任務的日子則是中性的（見 StreakScheduleTests）。
    func testEffectiveStreakIsZeroAfterMissedDay() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (family, child, record) = try seed(in: context)
        let template = TaskTemplate(
            family: family, title: "刷牙", iconName: "star.fill",
            category: .hygiene, difficulty: .easy
        )
        context.insert(template)
        let assignment = TaskAssignment(
            template: template, assignedTo: child, recurrenceRule: .daily, startDate: daysAgo(10)
        )
        context.insert(assignment)
        try context.save()

        record.currentStreak = 10
        record.lastCompletedDate = daysAgo(2)
        XCTAssertEqual(record.effectiveStreak, 0)
        record.lastCompletedDate = nil
        XCTAssertEqual(record.effectiveStreak, 0)
    }

    /// 漏了 5 天（每天都有排任務、都沒做）後隔天核可的任務，不能再按舊的
    /// 10 天連續加成。
    func testAwardPointsIgnoresExpiredStreak() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (family, child, record) = try seed(in: context)
        record.currentStreak = 10
        record.lastCompletedDate = daysAgo(5)

        let template = TaskTemplate(
            family: family, title: "刷牙", iconName: "star.fill",
            category: .academics, difficulty: .easy
        )
        context.insert(template)
        let assignment = TaskAssignment(
            template: template, assignedTo: child, recurrenceRule: .daily, startDate: daysAgo(6)
        )
        context.insert(assignment)
        let instance = TaskInstance(assignment: assignment, date: Date())
        instance.status = .submitted
        context.insert(instance)
        try context.save()

        let starsBefore = child.currentStars
        PointsService.awardPoints(for: instance, child: child)
        // 只有基礎星數、沒有連續加成；修復前會多拿 streakBonus(10) = 2。
        XCTAssertEqual(instance.pointsAwarded, instance.maxPoints)
        XCTAssertEqual(child.currentStars - starsBefore, instance.maxPoints)
        XCTAssertGreaterThan(instance.maxPoints, 0)
    }
}
