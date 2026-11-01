import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.4 D1：決定性的主家庭（`Sequence<Family>.primary`）。
@MainActor
final class FamilyPrimaryTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }

    override func setUp() async throws {
        container = try ModelContainer(
            for: Schema([Family.self, UserProfile.self, TaskTemplate.self, TaskAssignment.self, TaskInstance.self,
                         Reward.self, RewardRedemption.self, StreakRecord.self, Achievement.self,
                         LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self, DiaryEntry.self]),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
    }

    override func tearDown() async throws { container = nil }

    private func family(created: TimeInterval, kids: Int = 0, id: UUID = UUID()) -> Family {
        let f = Family(name: "測試家庭", parentPIN: "0000")
        f.id = id
        f.createdAt = Date(timeIntervalSince1970: created)
        context.insert(f)
        for i in 0..<kids {
            context.insert(UserProfile(family: f, name: "小孩\(i)", role: .child, avatarName: "figure.child"))
        }
        return f
    }

    func testEmptyIsNil() {
        XCTAssertNil([Family]().primary)
    }

    func testShellIsNeverChosenOverFamilyWithProfiles() throws {
        let shell = family(created: 100)
        let joined = family(created: 900, kids: 1)
        try context.save()
        XCTAssertTrue([shell, joined].primary === joined, "空殼（沒有任何列）就算建立得早也不選")
        XCTAssertTrue([joined, shell].primary === joined)
    }

    func testEarliestCreatedAmongNonEmpty() throws {
        let original = family(created: 100, kids: 1)
        let joined = family(created: 900, kids: 1)
        try context.save()
        XCTAssertTrue([joined, original].primary === original, "都有列時取 createdAt 最早")
        XCTAssertTrue([original, joined].primary === original, "不看列順序")
    }

    func testParentOnlyCountsAsNonEmpty() throws {
        let shell = family(created: 100)
        let withParent = family(created: 900)
        context.insert(UserProfile(family: withParent, name: "家長", role: .parent, avatarName: "person.fill"))
        try context.save()
        XCTAssertTrue([shell, withParent].primary === withParent)
    }

    func testTieBreaksOnIdString() throws {
        let low = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let high = UUID(uuidString: "FFFFFFFF-0000-0000-0000-000000000001")!
        let a = family(created: 100, kids: 1, id: high)
        let b = family(created: 100, kids: 1, id: low)
        try context.save()
        XCTAssertTrue([a, b].primary === b, "createdAt 相同比 id 字串")
        XCTAssertTrue([b, a].primary === b)
    }

    func testAllShellsPicksEarliest() throws {
        let late = family(created: 900)
        let early = family(created: 100)
        try context.save()
        XCTAssertTrue([late, early].primary === early, "全是空殼時仍有答案（有 Family 就不是 nil）")
    }

    func testFetchResultsUseSameRule() throws {
        _ = family(created: 100)
        let joined = family(created: 900, kids: 2)
        try context.save()
        let fetched = try context.fetch(FetchDescriptor<Family>())
        XCTAssertTrue(fetched.primary === joined)
    }
}
