import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.13：同一範本重複指派給同一小孩——建立前偵測撞日的既有指派，
/// generateTodaysTasks 也從 per assignment 去重升級為 per template，
/// 同一天永遠只有一張卡、一份星星。
@MainActor
final class DuplicateAssignmentTests: XCTestCase {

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

    private func day(_ offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: Date().startOfDay)!
    }

    private func seed(in context: ModelContext) throws -> (Family, UserProfile, TaskTemplate) {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "figure.child")
        context.insert(child)
        let template = TaskTemplate(
            family: family, title: "寫作業", iconName: "pencil",
            category: .academics, difficulty: .medium
        )
        context.insert(template)
        try context.save()
        return (family, child, template)
    }

    private func todaysInstances(of child: UserProfile) -> [TaskInstance] {
        (child.assignments ?? [])
            .flatMap { $0.instances ?? [] }
            .filter { $0.date.isSameDay(as: Date()) }
    }

    // MARK: schedulesOverlap

    func testSchedulesOverlap() {
        XCTAssertTrue(TaskSchedulerService.schedulesOverlap(.daily, .custom([2])))
        XCTAssertTrue(TaskSchedulerService.schedulesOverlap(.custom([2, 3]), .custom([3, 4])))
        XCTAssertFalse(TaskSchedulerService.schedulesOverlap(.custom([2, 3]), .custom([4])))
        XCTAssertTrue(TaskSchedulerService.schedulesOverlap(.once(day(0)), .once(day(0))))
        XCTAssertFalse(TaskSchedulerService.schedulesOverlap(.once(day(0)), .once(day(1))),
                       "同範本兩個不同日期的單次任務是合理用法，不算重複")
        XCTAssertTrue(TaskSchedulerService.schedulesOverlap(.once(day(0)), .custom([day(0).weekday])))
        XCTAssertFalse(TaskSchedulerService.schedulesOverlap(.once(day(0)), .custom([day(1).weekday])))
        XCTAssertTrue(TaskSchedulerService.schedulesOverlap(.weekdays, .custom([6])))
        XCTAssertFalse(TaskSchedulerService.schedulesOverlap(.weekdays, .weekends))
    }

    // MARK: conflictingAssignment

    func testConflictingAssignmentDetection() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (family, child, template) = try seed(in: context)
        let existing = TaskAssignment(template: template, assignedTo: child, recurrenceRule: .daily)
        context.insert(existing)
        let other = TaskTemplate(family: family, title: "刷牙", iconName: "sparkles",
                                 category: .hygiene, difficulty: .easy)
        context.insert(other)
        try context.save()

        XCTAssertNotNil(TaskSchedulerService.conflictingAssignment(for: child, template: template, rule: .daily))
        XCTAssertNotNil(TaskSchedulerService.conflictingAssignment(for: child, template: template, rule: .custom([2])))
        XCTAssertNil(TaskSchedulerService.conflictingAssignment(for: child, template: other, rule: .daily),
                     "別的範本不算重複")
        XCTAssertNil(TaskSchedulerService.conflictingAssignment(
            for: child, template: template, rule: .daily, excluding: existing.id
        ), "編輯自己時要略過自己")

        existing.isActive = false
        XCTAssertNil(TaskSchedulerService.conflictingAssignment(for: child, template: template, rule: .daily),
                     "已停用的指派不算")
    }

    // MARK: generateTodaysTasks — per template, not per assignment

    func testGenerateTodaysTasksMakesOneInstancePerTemplate() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (family, child, template) = try seed(in: context)
        context.insert(TaskAssignment(template: template, assignedTo: child, recurrenceRule: .daily))
        context.insert(TaskAssignment(template: template, assignedTo: child, recurrenceRule: .daily))
        try context.save()

        TaskSchedulerService.generateTodaysTasks(in: context, for: family)
        XCTAssertEqual(todaysInstances(of: child).count, 1, "修復前會產生兩張相同任務卡")

        // 再跑一次（每次啟動都會跑）仍然只有一張。
        TaskSchedulerService.generateTodaysTasks(in: context, for: family)
        XCTAssertEqual(todaysInstances(of: child).count, 1)
        XCTAssertEqual(TaskSchedulerService.todaysTasks(for: child).count, 1)
    }

    func testGenerateTodaysTasksDropsPendingDuplicateButKeepsReviewedOne() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (family, child, template) = try seed(in: context)
        let first = TaskAssignment(template: template, assignedTo: child, recurrenceRule: .daily)
        let second = TaskAssignment(template: template, assignedTo: child, recurrenceRule: .daily)
        context.insert(first)
        context.insert(second)
        // 1.13 前留下的重複：兩個指派各有一張今天的待做卡。
        context.insert(TaskInstance(assignment: first, date: Date()))
        context.insert(TaskInstance(assignment: second, date: Date()))
        try context.save()

        TaskSchedulerService.generateTodaysTasks(in: context, for: family)
        XCTAssertEqual(todaysInstances(of: child).count, 1, "多出來的待做卡要收掉")

        // 已核可的卡（星星已經發出去）出現後：它是唯一保留者，剩下的
        // 待做重複卡一併收掉——小孩今天已經做過這個任務了。
        let reviewed = TaskInstance(assignment: second, date: Date())
        reviewed.status = .approved
        reviewed.pointsAwarded = 2
        context.insert(reviewed)
        try context.save()
        TaskSchedulerService.generateTodaysTasks(in: context, for: family)
        var remaining = todaysInstances(of: child)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.id, reviewed.id)

        // 另一個指派上「已提交」的重複卡不是待做，保留為歷史（不刪、也不再生新卡）。
        let submitted = TaskInstance(assignment: first, date: Date())
        submitted.status = .submitted
        submitted.submittedAt = Date()
        context.insert(submitted)
        try context.save()
        TaskSchedulerService.generateTodaysTasks(in: context, for: family)
        remaining = todaysInstances(of: child)
        XCTAssertEqual(remaining.count, 2)
        XCTAssertTrue(remaining.contains { $0.id == reviewed.id })
        XCTAssertTrue(remaining.contains { $0.id == submitted.id })
    }

    /// 同範本、兩個不同日期的單次任務：不撞日，兩個都要照常產生。
    func testDifferentOnceDatesStillGenerateIndependently() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let (family, child, template) = try seed(in: context)
        context.insert(TaskAssignment(template: template, assignedTo: child, recurrenceRule: .once(day(0))))
        context.insert(TaskAssignment(template: template, assignedTo: child, recurrenceRule: .once(day(3))))
        try context.save()

        TaskSchedulerService.generateTodaysTasks(in: context, for: family)
        XCTAssertEqual(todaysInstances(of: child).count, 1)
        XCTAssertNil(TaskSchedulerService.conflictingAssignment(
            for: child, template: template, rule: .once(day(5))
        ))
    }
}
