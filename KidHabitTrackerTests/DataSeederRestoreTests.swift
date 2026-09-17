import XCTest
import SwiftData
@testable import KidHabitTracker

/// S4 unit tests for `DataSeeder.restoreDefaultTemplatesAndRewards` — the
/// three branches (active → skip, inactive → reactivate, missing → create)
/// and idempotency, on an in-memory SwiftData store.
@MainActor
final class DataSeederRestoreTests: XCTestCase {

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

    private func makeFamily(in context: ModelContext) -> Family {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        return family
    }

    // MARK: Branch “missing → create” + idempotency

    func testRestoreCreatesAllOnEmptyFamilyAndSecondRunIsNoOp() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let family = makeFamily(in: context)

        // Empty family → every built-in is missing → all created.
        let first = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        try context.save()
        XCTAssertGreaterThan(first.templates, 0)
        XCTAssertGreaterThan(first.rewards, 0)
        let templateCount = (family.taskTemplates ?? []).count
        let rewardCount = (family.rewards ?? []).count
        XCTAssertEqual(templateCount, first.templates)
        XCTAssertEqual(rewardCount, first.rewards)

        // Branch “active → skip”: running again restores nothing and the
        // store is byte-for-byte the same size (idempotent).
        let second = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        try context.save()
        XCTAssertEqual(second.templates, 0)
        XCTAssertEqual(second.rewards, 0)
        XCTAssertEqual((family.taskTemplates ?? []).count, templateCount)
        XCTAssertEqual((family.rewards ?? []).count, rewardCount)
    }

    // MARK: Branch “inactive → reactivate” (keeps id, refreshes updatedAt)

    func testRestoreReactivatesInactiveItemKeepingItsId() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let family = makeFamily(in: context)
        _ = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        try context.save()

        // Soft-delete one built-in template and one built-in reward.
        // Built-ins are identified by builtinKey (1.10) — titles are data.
        let template = try XCTUnwrap((family.taskTemplates ?? []).first { $0.builtinKey == "brush_teeth" })
        let reward = try XCTUnwrap((family.rewards ?? []).first { $0.builtinKey == "small_toy" })
        template.isActive = false
        reward.isActive = false
        let templateId = template.id
        let rewardId = reward.id
        let staleDate = Date(timeIntervalSinceNow: -86_400)
        template.updatedAt = staleDate
        reward.updatedAt = staleDate
        try context.save()

        let countBefore = (family.taskTemplates ?? []).count
        let restored = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        try context.save()

        XCTAssertEqual(restored.templates, 1)
        XCTAssertEqual(restored.rewards, 1)
        // Reactivated in place: same identity, no duplicate row.
        XCTAssertEqual((family.taskTemplates ?? []).count, countBefore)
        let revived = try XCTUnwrap((family.taskTemplates ?? []).first { $0.builtinKey == "brush_teeth" })
        XCTAssertEqual(revived.id, templateId)
        XCTAssertTrue(revived.isActive)
        // updatedAt is refreshed so the revival beats any deletion tombstone
        // in the cross-device merge.
        XCTAssertGreaterThan(revived.updatedAt, staleDate)
        let revivedReward = try XCTUnwrap((family.rewards ?? []).first { $0.builtinKey == "small_toy" })
        XCTAssertEqual(revivedReward.id, rewardId)
        XCTAssertTrue(revivedReward.isActive)
    }

    // MARK: Branch “missing → create” after a hard delete

    func testRestoreRecreatesHardDeletedTemplateWithNewIdAppendedAfterMaxSortOrder() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let family = makeFamily(in: context)
        _ = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        try context.save()

        let victim = try XCTUnwrap((family.taskTemplates ?? []).first { $0.builtinKey == "wash_dishes" })
        let oldId = victim.id
        context.delete(victim)
        try context.save()
        let maxOrderAfterDelete = (family.taskTemplates ?? []).map(\.sortOrder).max() ?? 0

        let restored = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        try context.save()

        XCTAssertEqual(restored.templates, 1)
        XCTAssertEqual(restored.rewards, 0)
        let recreated = try XCTUnwrap((family.taskTemplates ?? []).first { $0.builtinKey == "wash_dishes" })
        XCTAssertNotEqual(recreated.id, oldId, "hard-deleted item is recreated as a new entity")
        XCTAssertTrue(recreated.isActive)
        XCTAssertGreaterThan(recreated.sortOrder, maxOrderAfterDelete,
                             "recreated item is appended after the current max sortOrder")

        // Run once more — back to a full catalog, nothing to restore.
        let again = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        XCTAssertEqual(again.templates, 0)
        XCTAssertEqual(again.rewards, 0)
    }
}
