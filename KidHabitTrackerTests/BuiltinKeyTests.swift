import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.10 batch-0 tests: the builtinKey upgrade backfill (idempotent claim of
/// pre-1.10 rows), the key-based restore semantics, and the String Catalog
/// pipeline smoke checks (Localizable.xcstrings / InfoPlist.xcstrings
/// compiled into the app bundle).
@MainActor
final class BuiltinKeyTests: XCTestCase {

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

    /// Simulates a pre-1.10 install: built-in rows seeded with their zh-Hant
    /// titles but NO builtinKey (the column didn't exist), plus one
    /// parent-created row of each kind.
    private func seedLegacyRows(family: Family, in context: ModelContext) {
        for (title, icon, category, difficulty) in [
            ("刷牙", "mouth.fill", TaskCategory.hygiene, Difficulty.easy),
            ("閱讀 30 分鐘", "book.fill", .academics, .medium),
        ] {
            context.insert(TaskTemplate(
                family: family, title: title, iconName: icon,
                category: category, difficulty: difficulty
            ))
        }
        // Parent-created task (must NEVER be claimed).
        context.insert(TaskTemplate(
            family: family, title: "陪狗散步", iconName: "pawprint.fill",
            category: .character, difficulty: .easy
        ))
        context.insert(Reward(
            family: family, title: "小玩具", iconName: "teddybear.fill",
            cost: 50, tier: .medium
        ))
        context.insert(Reward(
            family: family, title: "去阿嬤家", iconName: "house.fill",
            cost: 80, tier: .medium
        ))
        context.insert(LevelDefinition(
            family: family, order: 0, name: "小種子", requiredStars: 0, iconName: "leaf"
        ))
        // Parent-renamed tier (must stay nil — cannot be claimed by name).
        context.insert(LevelDefinition(
            family: family, order: 1, name: "超級小樹苗", requiredStars: 50, iconName: "leaf.fill"
        ))
    }

    // MARK: Backfill claims by exact original title, leaves the rest nil

    func testBackfillClaimsBuiltinsAndLeavesCustomRowsNil() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let family = makeFamily(in: context)
        seedLegacyRows(family: family, in: context)
        try context.save()

        DataSeeder.backfillBuiltinKeys(for: family, in: context)
        try context.save()

        let templates = family.taskTemplates ?? []
        XCTAssertEqual(templates.first { $0.title == "刷牙" }?.builtinKey, "brush_teeth")
        XCTAssertEqual(templates.first { $0.title == "閱讀 30 分鐘" }?.builtinKey, "read_30min")
        let custom = try XCTUnwrap(templates.first { $0.title == "陪狗散步" })
        XCTAssertNil(custom.builtinKey, "parent-created task must never be claimed")

        let rewards = family.rewards ?? []
        XCTAssertEqual(rewards.first { $0.title == "小玩具" }?.builtinKey, "small_toy")
        let customReward = try XCTUnwrap(rewards.first { $0.title == "去阿嬤家" })
        XCTAssertNil(customReward.builtinKey)

        let levels = family.levelDefinitions ?? []
        XCTAssertEqual(levels.first { $0.name == "小種子" }?.builtinKey, "seed_1")
        let renamedTier = try XCTUnwrap(levels.first { $0.name == "超級小樹苗" })
        XCTAssertNil(renamedTier.builtinKey, "renamed tier cannot be claimed by name")
    }

    // MARK: Backfill is idempotent and never bumps the merge clock

    func testBackfillIsIdempotentAndNeverTouchesUpdatedAt() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let family = makeFamily(in: context)
        seedLegacyRows(family: family, in: context)
        try context.save()

        // Full (key, merge-clock) state per entity id.
        func state() -> [UUID: (key: String?, clock: Date)] {
            var out: [UUID: (String?, Date)] = [:]
            for t in family.taskTemplates ?? [] { out[t.id] = (t.builtinKey, t.updatedAt) }
            for r in family.rewards ?? [] { out[r.id] = (r.builtinKey, r.updatedAt) }
            for l in family.levelDefinitions ?? [] { out[l.id] = (l.builtinKey, l.updatedAt) }
            return out
        }
        let beforeBackfill = state()

        DataSeeder.backfillBuiltinKeys(for: family, in: context)
        try context.save()
        let afterFirst = state()

        // The FIRST run claims keys but must not move any merge clock: a
        // bumped clock would let this no-op metadata pass steal merge
        // arbitration from real edits made on another device.
        XCTAssertEqual(beforeBackfill.count, afterFirst.count)
        for (id, before) in beforeBackfill {
            let after = try XCTUnwrap(afterFirst[id])
            XCTAssertEqual(before.clock, after.clock, "backfill must never touch updatedAt")
        }

        // Second run: byte-for-byte identical outcome (idempotent).
        DataSeeder.backfillBuiltinKeys(for: family, in: context)
        try context.save()
        let afterSecond = state()

        XCTAssertEqual(afterFirst.count, afterSecond.count)
        for (id, first) in afterFirst {
            let second = try XCTUnwrap(afterSecond[id])
            XCTAssertEqual(first.key, second.key, "builtinKey changed on second run")
            XCTAssertEqual(first.clock, second.clock, "updatedAt must never move")
        }
    }

    // MARK: Restore recognizes renamed built-ins by key (no duplicates)

    func testRestoreDoesNotDuplicateRenamedBuiltin() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let family = makeFamily(in: context)
        _ = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        try context.save()

        // Parent renames the built-in (key survives the rename).
        let brushTeeth = try XCTUnwrap((family.taskTemplates ?? []).first { $0.builtinKey == "brush_teeth" })
        brushTeeth.title = "早晚刷牙兩次"
        let smallToy = try XCTUnwrap((family.rewards ?? []).first { $0.builtinKey == "small_toy" })
        smallToy.title = "換一個小禮物"
        try context.save()
        let templateCount = (family.taskTemplates ?? []).count
        let rewardCount = (family.rewards ?? []).count

        // Pre-1.10, restore matched by title and would have re-inserted
        // 刷牙/小玩具 next to the renamed rows. By key they count as present.
        let restored = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        try context.save()

        XCTAssertEqual(restored.templates, 0)
        XCTAssertEqual(restored.rewards, 0)
        XCTAssertEqual((family.taskTemplates ?? []).count, templateCount)
        XCTAssertEqual((family.rewards ?? []).count, rewardCount)
    }

    // MARK: Upgrade chain: legacy rows → backfill → restore is a no-op

    func testRestoreAfterBackfillTreatsLegacyRowsAsPresent() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let family = makeFamily(in: context)
        seedLegacyRows(family: family, in: context)
        try context.save()

        DataSeeder.backfillBuiltinKeys(for: family, in: context)
        try context.save()

        let restored = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        try context.save()

        // 刷牙 and 閱讀/小玩具 were claimed, so restore only adds the
        // built-ins that really are missing — never a second copy of the
        // claimed ones.
        let templates = family.taskTemplates ?? []
        XCTAssertEqual(templates.filter { $0.builtinKey == "brush_teeth" }.count, 1)
        XCTAssertEqual(templates.filter { $0.builtinKey == "read_30min" }.count, 1)
        let rewards = family.rewards ?? []
        XCTAssertEqual(rewards.filter { $0.builtinKey == "small_toy" }.count, 1)
        XCTAssertEqual(restored.templates, DataSeeder.defaultTemplates.count - 2)
        XCTAssertEqual(restored.rewards, DataSeeder.defaultRewards.count - 1)
    }

    // MARK: Seeding writes keys from day one

    func testFreshSeedCarriesBuiltinKeys() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let family = makeFamily(in: context)
        _ = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: context)
        DataSeeder.ensureLevelDefinitions(for: family, in: context)
        try context.save()

        XCTAssertTrue((family.taskTemplates ?? []).allSatisfy { $0.builtinKey != nil })
        XCTAssertTrue((family.rewards ?? []).allSatisfy { $0.builtinKey != nil })
        XCTAssertTrue((family.levelDefinitions ?? []).allSatisfy { $0.builtinKey != nil })
        // Keys are unique within each catalog.
        let templateKeys = (family.taskTemplates ?? []).compactMap(\.builtinKey)
        XCTAssertEqual(Set(templateKeys).count, templateKeys.count)
    }

    // MARK: String Catalog pipeline smoke checks (batch 0 infrastructure)

    /// Localizable.xcstrings must compile into en/ja .lproj tables in the
    /// app bundle, with the zh-Hant source string as the key.
    func testLocalizableCatalogCompilesIntoBundle() throws {
        for (lproj, today, yesterday) in [
            ("en", "Today", "Yesterday"),
            ("ja", "きょう", "きのう"),
            ("zh-Hant", "今天", "昨天"),
        ] {
            let path = try XCTUnwrap(
                Bundle.main.path(forResource: lproj, ofType: "lproj"),
                "\(lproj).lproj missing from app bundle — String Catalog not compiled?"
            )
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(
                bundle.localizedString(forKey: "今天", value: "MISSING", table: nil),
                today, "今天 not localized for \(lproj)"
            )
            XCTAssertEqual(
                bundle.localizedString(forKey: "昨天", value: "MISSING", table: nil),
                yesterday, "昨天 not localized for \(lproj)"
            )
        }
    }

    /// InfoPlist.xcstrings must provide the localized display name in all
    /// three languages (the raw Info.plist deliberately has no
    /// CFBundleDisplayName anymore).
    func testInfoPlistCatalogProvidesLocalizedDisplayName() throws {
        for (lproj, expected) in [
            ("en", "DotDot Tasks"),
            ("ja", "ポチポチクエスト"),
            ("zh-Hant", "點點任務"),
        ] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(
                bundle.localizedString(forKey: "CFBundleDisplayName", value: "MISSING", table: "InfoPlist"),
                expected, "CFBundleDisplayName not localized for \(lproj)"
            )
        }
    }
}
