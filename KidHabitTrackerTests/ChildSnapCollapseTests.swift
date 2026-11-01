import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.4 D0：同一個小孩 id 在快照裡只准出現一筆（`ChildSnapCollapse`）。
@MainActor
final class ChildSnapCollapseTests: XCTestCase {

    private let t0 = Date().addingTimeInterval(-7200)
    private let t1 = Date().addingTimeInterval(-3600)

    private func child(_ id: UUID?, _ name: String = "小倢", stars: Int, total: Int? = nil,
                       updatedAt: Date? = nil, starsUpdatedAt: Date? = nil,
                       assignments: Int = 0) -> FamilySnapshotData.ChildSnap {
        let snaps = (0..<assignments).map { _ in
            FamilySnapshotData.AssignmentSnap(id: UUID(), templateId: UUID(), templateTitle: "刷牙",
                                              recurrenceRule: "daily", isActive: true, updatedAt: nil)
        }
        return .init(id: id, name: name, avatarName: "figure.child", currentStars: stars,
                     totalStarsEarned: total ?? stars, currentStreak: 0, longestStreak: 0,
                     assignments: snaps, updatedAt: updatedAt, streakUpdatedAt: nil,
                     starsUpdatedAt: starsUpdatedAt, lastCompletedDate: nil, lastDailyBonusDate: nil,
                     lastDailyBonusAmount: nil, bonusHistory: nil, birthDate: nil, gender: nil,
                     growthRecords: nil)
    }

    private func snapshot(_ children: [FamilySnapshotData.ChildSnap]) -> FamilySnapshotData {
        FamilySnapshotData(
            version: 4, exportedAt: Date(), familyName: "測試家庭",
            levelDefinitions: [], taskTemplates: [], rewards: [], children: children,
            tombstones: nil, instances: nil, redemptions: nil, achievements: nil, penalties: nil,
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil, travelOwnerRecordName: nil
        )
    }

    // MARK: - 規則

    func testSingleEntriesAreIdentity() {
        let a = UUID(), b = UUID()
        let input = [child(a, stars: 1), child(b, "沛沛", stars: 2)]
        let out = ChildSnapCollapse.collapse(input)
        XCTAssertEqual(out.map(\.id), [a, b])
        XCTAssertEqual(out.map(\.currentStars), [1, 2])
    }

    func testNewestStarsClockWins() {
        let k = UUID()
        let out = ChildSnapCollapse.collapse([
            child(k, stars: 10, starsUpdatedAt: t0),
            child(k, stars: 7, starsUpdatedAt: t1),
        ])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.currentStars, 7, "星星時鐘新的那筆勝，不論位置")
    }

    func testStarsClockFallsBackToUpdatedAt() {
        let k = UUID()
        let out = ChildSnapCollapse.collapse([
            child(k, stars: 10, updatedAt: t1),
            child(k, stars: 7, starsUpdatedAt: t0),
        ])
        XCTAssertEqual(out.first?.currentStars, 10, "starsUpdatedAt 沒有就看 updatedAt")
    }

    func testTotalBreaksClockTie() {
        let k = UUID()
        let out = ChildSnapCollapse.collapse([
            child(k, stars: 3, total: 7),
            child(k, stars: 5, total: 12),
        ])
        XCTAssertEqual(out.first?.totalStarsEarned, 12, "沒有時鐘時累積較大的勝")
    }

    func testAssignmentCountBreaksTie() {
        let k = UUID()
        let out = ChildSnapCollapse.collapse([
            child(k, stars: 5, assignments: 1),
            child(k, stars: 5, assignments: 3),
        ])
        XCTAssertEqual(out.first?.assignments.count, 3)
    }

    func testFullTieKeepsFirst() {
        let k = UUID()
        let out = ChildSnapCollapse.collapse([child(k, "甲", stars: 5), child(k, "乙", stars: 5)])
        XCTAssertEqual(out.map(\.name), ["甲"])
    }

    func testEntriesWithoutIdAreUntouched() {
        let out = ChildSnapCollapse.collapse([child(nil, stars: 1), child(nil, stars: 2)])
        XCTAssertEqual(out.map(\.currentStars), [1, 2], "沒有 id 的（v2）不動")
    }

    func testKeptEntrySitsAtFirstOccurrence() {
        let k = UUID(), other = UUID()
        let out = ChildSnapCollapse.collapse([
            child(k, stars: 1, starsUpdatedAt: t0),
            child(other, "沛沛", stars: 9),
            child(k, stars: 2, starsUpdatedAt: t1),
        ])
        XCTAssertEqual(out.map(\.id), [k, other])
        XCTAssertEqual(out.first?.currentStars, 2)
    }

    func testOrderIndependent() {
        let k = UUID()
        let a = child(k, stars: 10, starsUpdatedAt: t1)
        let b = child(k, stars: 7, starsUpdatedAt: t0)
        XCTAssertEqual(ChildSnapCollapse.collapse([a, b]).first?.currentStars,
                       ChildSnapCollapse.collapse([b, a]).first?.currentStars, "不看列順序")
    }

    // MARK: - 套用點

    func testStandardMergeWithDuplicateRemoteYieldsOneChild() {
        let k = UUID()
        let local = snapshot([child(k, stars: 10, total: 10)])
        let remote = snapshot([child(k, stars: 10, total: 10), child(k, stars: 7, total: 7)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertEqual(res.merged.children.filter { $0.id == k }.count, 1, "同 id 第二筆不再以 remoteOnly 進 merged")
        XCTAssertEqual(res.merged.children.first?.currentStars, 10)
    }

    func testCollapsingSnapshotKeepsOtherFields() {
        let k = UUID()
        let s = snapshot([child(k, stars: 1), child(k, stars: 2)])
        let c = s.collapsingDuplicateChildren()
        XCTAssertEqual(c.children.count, 1)
        XCTAssertEqual(c.familyName, s.familyName)
        XCTAssertEqual(c.version, s.version)
    }

    func testExportEmitsOneRowPerId() throws {
        let container = try ModelContainer(
            for: Schema([Family.self, UserProfile.self, TaskTemplate.self, TaskAssignment.self, TaskInstance.self,
                         Reward.self, RewardRedemption.self, StreakRecord.self, Achievement.self,
                         LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self, DiaryEntry.self]),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let k = UUID()
        let stale = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        stale.id = k
        stale.currentStars = 7
        stale.starsUpdatedAt = t0
        let fresh = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        fresh.id = k
        fresh.currentStars = 10
        fresh.starsUpdatedAt = t1
        context.insert(stale)
        context.insert(fresh)
        try context.save()
        let exported = FamilySnapshotData(from: family, profiles: family.profiles ?? [], hiddenChildIds: [])
        XCTAssertEqual(exported.children.count, 1)
        XCTAssertEqual(exported.children.first?.currentStars, 10, "匯出取星星時鐘新的那一列")
        XCTAssertTrue(ChildSnapCollapse.preferredRow([stale, fresh]) === fresh)
        XCTAssertTrue(ChildSnapCollapse.preferredRow([fresh, stale]) === fresh)
    }

    func testApplyDuplicateSnapDoesNotOverwriteClaimedRow() throws {
        let container = try ModelContainer(
            for: Schema([Family.self, UserProfile.self, TaskTemplate.self, TaskAssignment.self, TaskInstance.self,
                         Reward.self, RewardRedemption.self, StreakRecord.self, Achievement.self,
                         LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self, DiaryEntry.self]),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let k = UUID()
        let row = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        row.id = k
        context.insert(row)
        try context.save()
        // resolution 直接給同 id 兩筆（繞過 merge 的 collapse）：apply 只認領第一筆。
        var resolution = SnapshotMergeService.merge(local: snapshot([]), remote: snapshot([]))
        resolution.merged = snapshot([child(k, stars: 10), child(k, stars: 7)])
        try SnapshotMergeService.apply(resolution, to: family, context: context, hiddenChildIds: [])
        let rows = (try context.fetch(FetchDescriptor<UserProfile>())).filter { $0.id == k }
        XCTAssertEqual(rows.count, 1, "第二筆同 id 不新建列")
        XCTAssertEqual(rows.first?.currentStars, 10, "第二筆同 id 不覆寫已認領的列")
    }
}
