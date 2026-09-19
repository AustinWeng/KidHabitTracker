import XCTest
import SwiftData
@testable import KidHabitTracker

/// Regression tests for the bookworm badge after 1.10 localization:
/// new en/ja families seed the reading template with a localized title
/// (no "閱讀" substring), so the badge must unlock via builtinKey.
@MainActor
final class AchievementServiceTests: XCTestCase {

    private func makeInMemoryContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self,
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    /// Seeds a family + child with one template and `approvedCount` approved
    /// instances of it, then runs the achievement check.
    private func runCheck(
        templateTitle: String,
        builtinKey: String?,
        category: TaskCategory = .academics,
        approvedCount: Int,
        in context: ModelContext
    ) -> UserProfile {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "小孩", role: .child, avatarName: "figure.child")
        context.insert(child)
        let template = TaskTemplate(
            family: family, title: templateTitle, iconName: "book.fill",
            category: category, difficulty: .medium, builtinKey: builtinKey
        )
        context.insert(template)
        let assignment = TaskAssignment(template: template, assignedTo: child, recurrenceRule: .daily)
        context.insert(assignment)
        for dayOffset in 0..<approvedCount {
            let date = Calendar.current.date(byAdding: .day, value: -dayOffset, to: Date()) ?? Date()
            let instance = TaskInstance(assignment: assignment, date: date)
            instance.status = .approved
            context.insert(instance)
        }
        try? context.save()
        AchievementService.checkAchievements(for: child, in: context)
        return child
    }

    private func earnedBadgeIds(_ child: UserProfile) -> Set<String> {
        Set((child.achievements ?? []).map { $0.badgeId })
    }

    /// The seeder's reading entry must keep the key AchievementService
    /// hardcodes — if this fails, the two drifted and en/ja families
    /// silently lose the badge again.
    func testSeederReadingKeyMatchesAchievementCheck() throws {
        let entry = try XCTUnwrap(
            DataSeeder.defaultTemplates.first { $0.title == "閱讀 30 分鐘" },
            "seeder catalog no longer contains the built-in reading template"
        )
        XCTAssertEqual(entry.key, "read_30min")
    }

    /// Core 1.10 regression: an English-titled built-in reading template
    /// (as seeded on an en device) unlocks bookworm via builtinKey.
    func testBookwormUnlocksViaBuiltinKeyWithEnglishTitle() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let child = runCheck(
            templateTitle: "Read for 30 minutes",
            builtinKey: "read_30min",
            approvedCount: 20,
            in: context
        )
        XCTAssertTrue(earnedBadgeIds(child).contains("bookworm"))
    }

    /// Pre-1.10 compatibility: a parent-created zh template whose title
    /// mentions 閱讀 (no builtinKey) still counts — dropping the substring
    /// fallback would roll back those children's progress on upgrade.
    func testBookwormUnlocksViaZhTitleFallbackWithoutKey() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let child = runCheck(
            templateTitle: "親子閱讀",
            builtinKey: nil,
            approvedCount: 20,
            in: context
        )
        XCTAssertTrue(earnedBadgeIds(child).contains("bookworm"))
    }

    /// Negative control: an unrelated custom template never counts toward
    /// bookworm, regardless of count.
    func testBookwormNotUnlockedForUnrelatedTemplate() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let child = runCheck(
            templateTitle: "Practice piano",
            builtinKey: nil,
            approvedCount: 20,
            in: context
        )
        XCTAssertFalse(earnedBadgeIds(child).contains("bookworm"))
    }

    /// Below-threshold control: 19 approved reading tasks do not unlock.
    func testBookwormRequiresTwentyApprovals() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let child = runCheck(
            templateTitle: "Read for 30 minutes",
            builtinKey: "read_30min",
            approvedCount: 19,
            in: context
        )
        XCTAssertFalse(earnedBadgeIds(child).contains("bookworm"))
    }
}
