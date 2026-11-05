import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.5 第二段：已經按過 1.17.4 合併的家庭（輸家變空殼、合併卡不再出現），主家庭裡躺著同標題不同 id 的範本／
/// 獎勵各兩份、同一個小孩同一個範本兩筆指派。整理卡用和 `runPhaseOne` 同一套三層規則在主家庭內去重。
@MainActor
final class DuplicateCatalogTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private let base = Date().addingTimeInterval(-86_400 * 3)
    private var dir: URL!

    override func setUp() async throws {
        container = try ModelContainer(
            for: Schema([Family.self, UserProfile.self, TaskTemplate.self, TaskAssignment.self, TaskInstance.self,
                         Reward.self, RewardRedemption.self, StreakRecord.self, Achievement.self,
                         LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self, DiaryEntry.self,
                         TravelTrip.self, TravelPlace.self, TravelPhoto.self]),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dup-catalog-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
        container = nil
    }

    // MARK: - fixture

    private func home() throws -> (Family, UserProfile) {
        let f = Family(name: "家", parentPIN: "0000")
        f.createdAt = base
        context.insert(f)
        let c = UserProfile(family: f, name: "哥哥", role: .child, avatarName: "figure.child")
        c.createdAt = base
        context.insert(c)
        try context.save()
        return (f, c)
    }

    @discardableResult
    private func template(_ family: Family, _ title: String, id: UUID = UUID(), key: String? = nil,
                          created: TimeInterval = 0, active: Bool = true) -> TaskTemplate {
        let t = TaskTemplate(family: family, title: title, iconName: "circle", category: .chores, difficulty: .easy,
                             builtinKey: key)
        t.id = id
        t.createdAt = base.addingTimeInterval(created)
        t.updatedAt = base.addingTimeInterval(created)
        t.isActive = active
        context.insert(t)
        return t
    }

    @discardableResult
    private func reward(_ family: Family, _ title: String, id: UUID = UUID(), created: TimeInterval = 0) -> Reward {
        let r = Reward(family: family, title: title, iconName: "gift.fill", cost: 5, tier: .small)
        r.id = id
        r.createdAt = base.addingTimeInterval(created)
        r.updatedAt = base.addingTimeInterval(created)
        context.insert(r)
        return r
    }

    @discardableResult
    private func assign(_ template: TaskTemplate, to child: UserProfile, created: TimeInterval = 0,
                        rule: RecurrenceRule = .daily) -> TaskAssignment {
        let a = TaskAssignment(template: template, assignedTo: child, recurrenceRule: rule,
                               startDate: base.addingTimeInterval(-86_400))
        a.createdAt = base.addingTimeInterval(created)
        a.updatedAt = base.addingTimeInterval(created)
        context.insert(a)
        return a
    }

    private func tombstoneIds(_ family: Family, kind: Tombstone.Kind) -> Set<UUID> {
        Set(family.tombstones.filter { $0.kind == kind.rawValue }.map(\.id))
    }

    // MARK: - 1. 偵測

    func testDetectSameTitleDifferentId() throws {
        let (f, _) = try home()
        template(f, "字體端正")
        template(f, " 字體端正 ", created: 600)
        template(f, "練琴")
        try context.save()
        let scan = DuplicateCatalogDetector.scan(family: f)
        XCTAssertEqual(scan.templateGroups.count, 1)
        XCTAssertEqual(scan.templateGroups.first?.count, 2)
        XCTAssertEqual(scan.templateGroups.first?.title, "字體端正", "組的標題取容器（最早建立）")
        XCTAssertTrue(scan.needsTidy)
        XCTAssertFalse(context.hasChanges, "偵測沒有副作用")
    }

    func testDetectSameBuiltinKeyDifferentTitle() throws {
        let (f, _) = try home()
        template(f, "刷牙", key: "brush")
        template(f, "Brush teeth", key: "brush", created: 600)
        try context.save()
        let scan = DuplicateCatalogDetector.scan(family: f)
        XCTAssertEqual(scan.templateGroups.map(\.count), [2])
        XCTAssertFalse(context.hasChanges)
    }

    func testDetectIgnoresDifferentActiveAndSingles() throws {
        let (f, _) = try home()
        template(f, "刷牙")
        template(f, "刷牙", created: 600, active: false)
        template(f, "練琴")
        reward(f, "貼紙")
        try context.save()
        let scan = DuplicateCatalogDetector.scan(family: f)
        XCTAssertTrue(scan.templateGroups.isEmpty, "封存的與有效的同標題不成組；單一範本不成組")
        XCTAssertTrue(scan.rewardGroups.isEmpty)
        XCTAssertFalse(scan.needsTidy)
        XCTAssertFalse(context.hasChanges)
    }

    func testDetectRewardsAndAssignments() throws {
        let (f, c) = try home()
        reward(f, "貼紙")
        reward(f, "貼紙", created: 600)
        let t1 = template(f, "字體端正")
        let t2 = template(f, "字體端正", created: 600)
        assign(t1, to: c)
        assign(t2, to: c, created: 600)
        try context.save()
        let scan = DuplicateCatalogDetector.scan(family: f)
        XCTAssertEqual(scan.rewardGroups.map(\.count), [2])
        XCTAssertEqual(scan.templateGroups.map(\.count), [2])
        XCTAssertEqual(scan.assignmentGroups.count, 1, "兩份同組範本的指派算同一個範本")
        XCTAssertEqual(scan.duplicateAssignmentCount, 1)
        XCTAssertFalse(context.hasChanges)
    }
}

// MARK: - 2～6. 執行

extension DuplicateCatalogTests {

    private func tidy(_ family: Family) throws -> DuplicateCatalogMerge.Outcome {
        try context.save()
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: family))
        return try DuplicateCatalogMerge.run(family: family, proof: proof, context: context, journalDirectory: dir)
    }

    func testRunMergesTemplatesAndCollapsesAssignments() throws {
        let (f, c) = try home()
        let keep = template(f, "字體端正")
        let extra = template(f, "字體端正", created: 600)
        let ka = assign(keep, to: c)
        let la = assign(extra, to: c, created: 600)
        let today = Date().startOfDay
        context.insert(TaskInstance(assignment: ka, date: today))
        context.insert(TaskInstance(assignment: la, date: today))
        let past = TaskInstance(assignment: la, date: today.addingTimeInterval(-86_400))
        past.status = .approved
        context.insert(past)
        let outcome = try tidy(f)

        XCTAssertEqual(outcome, .init(templatesMerged: 1, rewardsMerged: 0, assignmentsRetired: 1))
        let live = (f.taskTemplates ?? []).filter { !$0.isDeleted && $0.title == "字體端正" }
        XCTAssertEqual(live.count, 1, "家庭裡只剩一份")
        XCTAssertTrue(live.first === keep, "留最早建立的")
        XCTAssertNil(extra.family, "另一份脫離家庭")
        XCTAssertFalse(extra.isDeleted, "只脫離、不刪")
        XCTAssertTrue(ka.template === keep && la.template === keep, "兩筆指派都改指容器")
        let active = (c.assignments ?? []).filter { $0.isActive && !$0.isDeleted }
        XCTAssertEqual(active.count, 1, "收成一筆 isActive")
        XCTAssertTrue(active.first === ka)
        XCTAssertTrue(past.assignment === ka, "已核准的紀錄搬到留下的指派")
        XCTAssertTrue(tombstoneIds(f, kind: .template).isEmpty, "沒有範本墓碑")
        XCTAssertTrue(tombstoneIds(f, kind: .assignment).contains(la.id), "多餘指派有墓碑")
        XCTAssertFalse(tombstoneIds(f, kind: .assignment).contains(ka.id))
        let journal = try XCTUnwrap(DuplicateMergeJournal.load(directory: dir))
        XCTAssertTrue(journal.entries.contains { $0.kind == .template && $0.entityId == extra.id })
        XCTAssertTrue(journal.entries.contains { $0.kind == .assignment && $0.entityId == la.id })

        TaskSchedulerService.generateTodaysTasks(in: context, for: f)
        try context.save()
        let todays = (c.assignments ?? []).flatMap { $0.instances ?? [] }
            .filter { !$0.isDeleted && $0.date.isSameDay(as: Date()) }
        XCTAssertEqual(todays.count, 1, "今天只有一張卡")
    }

    func testRunMergesRewardsAndMovesRedemptions() throws {
        let (f, c) = try home()
        let keep = reward(f, "貼紙")
        let extra = reward(f, "貼紙", created: 600)
        let r = RewardRedemption(reward: extra, redeemedBy: c)
        context.insert(r)
        let outcome = try tidy(f)
        XCTAssertEqual(outcome.rewardsMerged, 1)
        XCTAssertEqual((f.rewards ?? []).filter { !$0.isDeleted && $0.title == "貼紙" }.count, 1)
        XCTAssertNil(extra.family)
        XCTAssertTrue(r.reward === keep, "兌換改指容器")
        XCTAssertTrue(tombstoneIds(f, kind: .reward).isEmpty, "沒有獎勵墓碑")
        let journal = try XCTUnwrap(DuplicateMergeJournal.load(directory: dir))
        XCTAssertTrue(journal.entries.contains { $0.kind == .reward && $0.entityId == extra.id })
    }

    func testRunKeepsNonOverlappingAssignments() throws {
        let (f, c) = try home()
        let t1 = template(f, "刷牙")
        let t2 = template(f, "刷牙", created: 600)
        let weekdays = assign(t1, to: c, rule: .weekdays)
        let weekends = assign(t2, to: c, created: 600, rule: .weekends)
        let outcome = try tidy(f)
        XCTAssertEqual(outcome.templatesMerged, 1)
        XCTAssertEqual(outcome.assignmentsRetired, 0)
        XCTAssertTrue(weekends.template === t1)
        XCTAssertTrue(weekdays.isActive && weekends.isActive, "排程不重疊：兩筆都留")
        XCTAssertTrue(tombstoneIds(f, kind: .assignment).isEmpty)
    }

    func testScanIsCleanAfterRun() throws {
        let (f, c) = try home()
        let t1 = template(f, "字體端正")
        let t2 = template(f, "字體端正", created: 600)
        template(f, "刷牙", key: "brush")
        template(f, "Brush", key: "brush", created: 600)
        reward(f, "貼紙")
        reward(f, "貼紙", created: 600)
        assign(t1, to: c)
        assign(t2, to: c, created: 600)
        try context.save()
        XCTAssertTrue(DuplicateCatalogDetector.scan(family: f).needsTidy)
        _ = try tidy(f)
        XCTAssertFalse(DuplicateCatalogDetector.scan(family: f).needsTidy, "整理完不再出卡")
    }

    func testPhaseTwoDeletesDetachedTemplate() throws {
        let suite = "DuplicateCatalogTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: DuplicateMergePhaseTwo.enabledKey)
        let (f, _) = try home()
        template(f, "字體端正")
        let extra = template(f, "字體端正", created: 600)
        _ = try tidy(f)
        XCTAssertNil(extra.family)
        let result = DuplicateMergePhaseTwo.runIfDue(context: context, mirroringActive: false,
                                                     defaults: defaults, directory: dir)
        XCTAssertTrue(result.ran)
        XCTAssertTrue(extra.isDeleted || extra.modelContext == nil, "日誌裡脫離家庭的範本被刪")
    }
}
