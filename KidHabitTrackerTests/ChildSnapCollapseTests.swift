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
        // 1.17.6 A-P1-2：只有一筆有 starsUpdatedAt → 它贏，不拿另一筆的 updatedAt 跟它比（舊規則這裡是 10）。
        XCTAssertEqual(out.first?.currentStars, 7, "只有一筆有 starsUpdatedAt → 有的那筆勝")
        let bothNil = ChildSnapCollapse.collapse([
            child(k, stars: 10, updatedAt: t1),
            child(k, stars: 7, updatedAt: t0),
        ])
        XCTAssertEqual(bothNil.first?.currentStars, 10, "兩筆都沒有 starsUpdatedAt 才看 updatedAt")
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

// MARK: - 1.17.6 A-P1-2：星星時鐘缺值的規則（三處共用 `ChildStarsClock`）

extension ChildSnapCollapseTests {

    private func rowsContainer() throws -> ModelContainer {
        try ModelContainer(
            for: Schema([Family.self, UserProfile.self, TaskTemplate.self, TaskAssignment.self, TaskInstance.self,
                         Reward.self, RewardRedemption.self, StreakRecord.self, Achievement.self,
                         LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self, DiaryEntry.self]),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
    }

    func testStarsClockKeyIsTotalOrder() {
        let nilOld = ChildStarsClock(starsUpdatedAt: nil, updatedAt: t0)
        let nilNew = ChildStarsClock(starsUpdatedAt: nil, updatedAt: t1)
        let nilNone = ChildStarsClock(starsUpdatedAt: nil, updatedAt: nil)
        let clockOld = ChildStarsClock(starsUpdatedAt: t0, updatedAt: nil)
        let clockNew = ChildStarsClock(starsUpdatedAt: t1, updatedAt: t0)
        let sorted = [clockNew, nilNew, clockOld, nilNone, nilOld].sorted()
        XCTAssertEqual(sorted, [nilNone, nilOld, nilNew, clockOld, clockNew], "沒有時鐘的一律排在有時鐘的前面")
        XCTAssertGreaterThan(clockOld, nilNew, "只有一側有 starsUpdatedAt → 有的那側贏，不看 updatedAt")
        XCTAssertEqual(ChildStarsClock(starsUpdatedAt: t1, updatedAt: t0), ChildStarsClock(starsUpdatedAt: t1, updatedAt: t1),
                       "有時鐘時不看 updatedAt（平手交給呼叫端）")
    }

    /// 快照版：同 id 兩筆，一筆 nil＋profile 較新＋0 顆、一筆有時鐘＋3 顆 → 留有時鐘那筆（不論位置）。
    func testCollapseKeepsExplicitStarsClockOverNewerProfile() {
        let k = UUID()
        let noClock = child(k, stars: 0, updatedAt: t1)
        let withClock = child(k, stars: 3, updatedAt: t0, starsUpdatedAt: t0)
        XCTAssertEqual(ChildSnapCollapse.collapse([noClock, withClock]).first?.currentStars, 3)
        XCTAssertEqual(ChildSnapCollapse.collapse([withClock, noClock]).first?.currentStars, 3)
    }

    /// 本機列版：同上，`preferredRow` 留有時鐘那列。
    func testPreferredRowKeepsExplicitStarsClockOverNewerProfile() throws {
        let container = try rowsContainer()
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let k = UUID()
        let noClock = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        noClock.id = k
        noClock.currentStars = 0
        noClock.starsUpdatedAt = nil
        noClock.updatedAt = t1
        let withClock = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        withClock.id = k
        withClock.currentStars = 3
        withClock.starsUpdatedAt = t0
        withClock.updatedAt = t0
        context.insert(noClock)
        context.insert(withClock)
        try context.save()
        XCTAssertTrue(ChildSnapCollapse.preferredRow([noClock, withClock]) === withClock)
        XCTAssertTrue(ChildSnapCollapse.preferredRow([withClock, noClock]) === withClock)
        let exported = FamilySnapshotData(from: family, profiles: family.profiles ?? [], hiddenChildIds: [])
        XCTAssertEqual(exported.children.first?.currentStars, 3, "匯出取同一列")
    }

    /// `DuplicateFamilyDetector.defaultStarsRow`（重複家庭合併卡的預設星星列）同一條規則。
    func testDuplicateMergeDefaultStarsRowKeepsExplicitStarsClock() throws {
        let container = try rowsContainer()
        let context = container.mainContext
        let f1 = Family(name: "家", parentPIN: "0000")
        let f2 = Family(name: "家", parentPIN: "0000")
        context.insert(f1)
        context.insert(f2)
        let k = UUID()
        let noClock = UserProfile(family: f1, name: "小倢", role: .child, avatarName: "figure.child")
        noClock.id = k
        noClock.currentStars = 0
        noClock.starsUpdatedAt = nil
        noClock.updatedAt = t1
        let withClock = UserProfile(family: f2, name: "小倢", role: .child, avatarName: "figure.child")
        withClock.id = k
        withClock.currentStars = 3
        withClock.starsUpdatedAt = t0
        withClock.updatedAt = t0
        context.insert(noClock)
        context.insert(withClock)
        try context.save()
        XCTAssertTrue(DuplicateFamilyDetector.defaultStarsRow([noClock, withClock]) === withClock)
        XCTAssertTrue(DuplicateFamilyDetector.defaultStarsRow([withClock, noClock]) === withClock)
        // 兩列都沒有時鐘：仍比 updatedAt（不變）。
        withClock.starsUpdatedAt = nil
        XCTAssertTrue(DuplicateFamilyDetector.defaultStarsRow([noClock, withClock]) === noClock)
    }
}

// MARK: - 1.17.6 A-P1-2 補修：`.distantPast` 哨兵視同沒有時鐘

extension ChildSnapCollapseTests {

    /// 排序鍵等價性：對所有代表值的有序對 (l, r)，`ChildStarsClock(r) > ChildStarsClock(l)` 必須等於修正前
    /// （main 0c535d7）的舊公式 `(r.s ?? r.u ?? .distantPast) > (l.s ?? l.u ?? .distantPast)`；
    /// 唯一例外是 A-P1-2 要改的那一格：恰好一邊真時鐘、另一邊 nil 時鐘 → 一律真時鐘贏。
    /// 哨兵（`starsUpdatedAt == .distantPast`）永遠不准贏過本機。
    func testStarsClockMatchesLegacyFormulaExceptRealVersusNilClock() {
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        let new = Date(timeIntervalSince1970: 1_700_000_000)
        enum Kind { case sentinel, nilClock, real }
        struct Sample { let label: String; let kind: Kind; let s: Date?; let u: Date? }
        let samples: [Sample] = [
            Sample(label: "哨兵＋u nil", kind: .sentinel, s: .distantPast, u: nil),
            Sample(label: "哨兵＋u 舊", kind: .sentinel, s: .distantPast, u: old),
            Sample(label: "哨兵＋u 新", kind: .sentinel, s: .distantPast, u: new),
            Sample(label: "nil 時鐘＋u nil", kind: .nilClock, s: nil, u: nil),
            Sample(label: "nil 時鐘＋u 舊", kind: .nilClock, s: nil, u: old),
            Sample(label: "nil 時鐘＋u 新", kind: .nilClock, s: nil, u: new),
            Sample(label: "真時鐘舊", kind: .real, s: old, u: new),
            Sample(label: "真時鐘新", kind: .real, s: new, u: old),
        ]
        for l in samples {
            for r in samples {
                let remoteWins = ChildStarsClock(starsUpdatedAt: r.s, updatedAt: r.u)
                    > ChildStarsClock(starsUpdatedAt: l.s, updatedAt: l.u)
                let expected: Bool
                switch (l.kind, r.kind) {
                case (.nilClock, .real): expected = true
                case (.real, .nilClock): expected = false
                default:
                    expected = (r.s ?? r.u ?? .distantPast) > (l.s ?? l.u ?? .distantPast)
                }
                XCTAssertEqual(remoteWins, expected, "l=\(l.label) r=\(r.label)")
                if r.kind == .sentinel {
                    XCTAssertFalse(remoteWins, "哨兵不准贏過本機：l=\(l.label) r=\(r.label)")
                }
            }
        }
    }
}
