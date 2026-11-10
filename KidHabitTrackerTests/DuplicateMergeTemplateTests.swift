import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.5：合併工具的範本／獎勵／指派去重。同事案例：1.7 手機的快照不帶範本 id，iPad 用代碼加入時照標題新建
/// 範本，按「合併」之後每個範本出現兩次。第一階段改成跨來源家庭三層配對（id → builtinKey → 標題），輸家列脫離
/// 家庭；同一個小孩掛著兩份同範本的指派收成一筆。
@MainActor
final class DuplicateMergeTemplateTests: XCTestCase {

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
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dup-template-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
        container = nil
    }

    // MARK: - fixture

    /// 兩個 Family（保留＝較早建立）、同 id 的小孩各一列（保留列較早建立）。
    private struct Pair {
        let keeperFamily: Family
        let loserFamily: Family
        let keeperChild: UserProfile
        let loserChild: UserProfile
    }

    private func pair() throws -> Pair {
        let fk = Family(name: "家", parentPIN: "0000")
        fk.createdAt = base
        context.insert(fk)
        let fl = Family(name: "家", parentPIN: "0000")
        fl.createdAt = base.addingTimeInterval(600)
        context.insert(fl)
        let kid = UUID()
        let ck = UserProfile(family: fk, name: "哥哥", role: .child, avatarName: "figure.child")
        ck.id = kid
        ck.createdAt = base
        context.insert(ck)
        let cl = UserProfile(family: fl, name: "哥哥", role: .child, avatarName: "figure.child")
        cl.id = kid
        cl.createdAt = base.addingTimeInterval(600)
        context.insert(cl)
        try context.save()
        return Pair(keeperFamily: fk, loserFamily: fl, keeperChild: ck, loserChild: cl)
    }

    @discardableResult
    private func template(_ family: Family, _ title: String, id: UUID = UUID(), key: String? = nil,
                          created: TimeInterval = 0, updated: TimeInterval = 0) -> TaskTemplate {
        let t = TaskTemplate(family: family, title: title, iconName: "circle", category: .chores, difficulty: .easy,
                             builtinKey: key)
        t.id = id
        t.createdAt = base.addingTimeInterval(created)
        t.updatedAt = base.addingTimeInterval(updated)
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

    @discardableResult
    private func merge(_ p: Pair) throws -> DuplicateMergeOutcome {
        try context.save()
        let plan = try XCTUnwrap(DuplicateMergePlan.make(scan: DuplicateFamilyDetector.scan(
            families: [p.keeperFamily, p.loserFamily])))
        XCTAssertTrue(plan.keeperFamily === p.keeperFamily, "保留 Family 是較早建立的那個")
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: plan.keeperFamily))
        return try DuplicateFamilyMerge.runPhaseOne(plan, proof: proof, code: "TEST", context: context,
                                                    backupDirectory: dir, journalDirectory: dir)
    }

    private func liveTemplates(_ family: Family, titled title: String? = nil) -> [TaskTemplate] {
        (family.taskTemplates ?? []).filter { !$0.isDeleted && (title == nil || $0.title == title) }
    }

    private func tombstoneIds(_ family: Family, kind: Tombstone.Kind) -> Set<UUID> {
        Set(family.tombstones.filter { $0.kind == kind.rawValue }.map(\.id))
    }

    // MARK: - 1. 同標題不同 id

    func testSameTitleDifferentIdMergesAcrossFamilies() throws {
        let p = try pair()
        let kBrush = template(p.keeperFamily, "刷牙", key: nil)
        let kPiano = template(p.keeperFamily, "練琴")
        let lBrush = template(p.loserFamily, "刷牙", created: 600)
        let lPiano = template(p.loserFamily, " 練琴 ", created: 600)   // 標題去頭尾空白後比
        let la = assign(lBrush, to: p.loserChild, created: 600)
        let lp = assign(lPiano, to: p.loserChild, created: 600)
        try merge(p)

        XCTAssertEqual(liveTemplates(p.keeperFamily, titled: "刷牙").count, 1, "保留家庭每個標題只剩一筆")
        XCTAssertEqual(liveTemplates(p.keeperFamily).filter { $0.title.contains("練琴") }.count, 1)
        XCTAssertNil(lBrush.family, "輸家範本脫離家庭")
        XCTAssertNil(lPiano.family)
        XCTAssertFalse(lBrush.isDeleted, "第一階段只脫離、不刪")
        XCTAssertTrue(la.template === kBrush, "輸家的指派改指容器")
        XCTAssertTrue(lp.template === kPiano)
        // 1.17.5 整理卡審查補修 P1（指揮官決定）：id 不同的輸家加墓碑（否則雲端舊快照會把它長回來）；容器沒有。
        // 快照合併時墓碑只殺自己的 id、不順著標題配對殺活著的列（`SnapshotMergeService` 範本／獎勵段的守門）。
        XCTAssertEqual(tombstoneIds(p.keeperFamily, kind: .template), [lBrush.id, lPiano.id], "輸家 id 有墓碑")
        XCTAssertTrue(tombstoneIds(p.keeperFamily, kind: .template).isDisjoint(with: [kBrush.id, kPiano.id]), "容器沒有")
        let journal = try XCTUnwrap(DuplicateMergeJournal.load(directory: dir))
        XCTAssertEqual(Set(journal.entries.filter { $0.kind == .template }.map(\.entityId)), [lBrush.id, lPiano.id])
    }

    // MARK: - 2. 同 builtinKey 不同標題

    func testSameBuiltinKeyDifferentTitleMerges() throws {
        let p = try pair()
        let zh = template(p.keeperFamily, "刷牙", key: "brush_teeth")
        let en = template(p.loserFamily, "Brush teeth", key: "brush_teeth", created: 600)
        try merge(p)
        let rows = liveTemplates(p.keeperFamily).filter { $0.builtinKey == "brush_teeth" }
        XCTAssertEqual(rows.count, 1, "zh／en 種子合成一筆")
        XCTAssertTrue(rows.first === zh, "容器＝createdAt 最早")
        XCTAssertNotNil(rows.first?.builtinKey)
        XCTAssertNil(en.family)
    }

    func testNilBuiltinKeyAdoptsLoserKey() throws {
        let p = try pair()
        let old = template(p.keeperFamily, "刷牙", key: nil)                      // 1.10 以前的種子
        template(p.loserFamily, "刷牙", key: "brush_teeth", created: 600)
        try merge(p)
        XCTAssertEqual(liveTemplates(p.keeperFamily, titled: "刷牙").count, 1)
        XCTAssertEqual(old.builtinKey, "brush_teeth", "builtinKey 非 nil 勝")
    }

    // MARK: - 3. 同一個來源家庭裡的同標題不互相合併

    func testSameTitleWithinOneSourceFamilyIsKept() throws {
        let p = try pair()
        let k1 = template(p.keeperFamily, "練琴")
        let k2 = template(p.keeperFamily, "練琴", created: 1)
        let l1 = template(p.loserFamily, "跳繩", created: 600)
        let l2 = template(p.loserFamily, "跳繩", created: 601)
        try merge(p)
        XCTAssertEqual(liveTemplates(p.keeperFamily, titled: "練琴").count, 2, "保留家庭自己的兩筆同名都留")
        XCTAssertTrue(k1.family === p.keeperFamily && k2.family === p.keeperFamily)
        XCTAssertEqual(liveTemplates(p.keeperFamily, titled: "跳繩").count, 2, "輸家家庭自己的兩筆同名也不互相合併")
        XCTAssertTrue(l1.family === p.keeperFamily && l2.family === p.keeperFamily)
        XCTAssertTrue(tombstoneIds(p.keeperFamily, kind: .template).isDisjoint(with: [k1.id, k2.id, l1.id, l2.id]))
    }

    func testOneKeeperRowAbsorbsOnlyOneRowPerLoserFamily() throws {
        let p = try pair()
        let k = template(p.keeperFamily, "練琴")
        let l1 = template(p.loserFamily, "練琴", created: 600)
        let l2 = template(p.loserFamily, "練琴", created: 601)
        try merge(p)
        XCTAssertEqual(liveTemplates(p.keeperFamily, titled: "練琴").count, 2, "一對一：保留列只配走輸家的一筆")
        XCTAssertTrue(k.family === p.keeperFamily)
        XCTAssertNil(l1.family, "依建立順序先配到的那筆被併掉")
        XCTAssertTrue(l2.family === p.keeperFamily)
    }

    /// 補修 3：標題層只配 isActive 相同的兩列——封存的「刷牙」不吃掉另一個家庭有效的「刷牙」。
    func testArchivedAndActiveSameTitleAreNotMerged() throws {
        let p = try pair()
        let archived = template(p.keeperFamily, "刷牙")
        archived.isActive = false
        let active = template(p.loserFamily, "刷牙", created: 600, updated: 900)
        try merge(p)
        XCTAssertEqual(liveTemplates(p.keeperFamily, titled: "刷牙").count, 2, "兩筆都留在保留家庭")
        XCTAssertTrue(archived.family === p.keeperFamily && active.family === p.keeperFamily)
        XCTAssertFalse(archived.isActive, "封存的還是封存")
        XCTAssertTrue(active.isActive, "有效的還是有效")
    }

    // MARK: - 4. 同 id 兩份（1.17.4 原情境）

    func testSameIdMergesWithoutTombstone() throws {
        let p = try pair()
        let shared = UUID()
        let k = template(p.keeperFamily, "刷牙", id: shared)
        let l = template(p.loserFamily, "刷牙", id: shared, created: 600, updated: 900)
        l.pointValue = 3
        let la = assign(l, to: p.loserChild, created: 600)
        try merge(p)
        XCTAssertEqual(liveTemplates(p.keeperFamily, titled: "刷牙").count, 1, "同 id 合成一筆")
        XCTAssertTrue(k.family === p.keeperFamily)
        XCTAssertNil(l.family, "同 id 的輸家也脫離家庭")
        XCTAssertEqual(k.pointValue, 3, "欄位取 updatedAt 新者")
        XCTAssertTrue(la.template === k)
        XCTAssertTrue(tombstoneIds(p.keeperFamily, kind: .template).isEmpty, "沒有任何範本墓碑")
    }

    /// 補修 4：保留 1.17.4 的行為——同一個家庭內同 id 兩列（鏡射情境）先收成一列，再跨家庭配對。
    func testSameIdWithinOneFamilyCollapses() throws {
        let p = try pair()
        let shared = UUID()
        let first = template(p.keeperFamily, "刷牙", id: shared)
        let mirrored = template(p.keeperFamily, "刷牙", id: shared, created: 60, updated: 120)
        mirrored.pointValue = 4
        let a = assign(mirrored, to: p.keeperChild, created: 60)
        let sharedReward = UUID()
        reward(p.loserFamily, "貼紙", id: sharedReward, created: 600)
        let lr2 = reward(p.loserFamily, "貼紙", id: sharedReward, created: 660)
        try merge(p)
        XCTAssertEqual(liveTemplates(p.keeperFamily, titled: "刷牙").count, 1, "同一家庭內同 id 收成一列")
        XCTAssertTrue(first.family === p.keeperFamily, "容器＝createdAt 最早")
        XCTAssertNil(mirrored.family, "收斂掉的列脫離家庭")
        XCTAssertEqual(first.pointValue, 4, "欄位取 updatedAt 新者")
        XCTAssertTrue(a.template === first, "指派改指容器")
        XCTAssertEqual((p.keeperFamily.rewards ?? []).filter { !$0.isDeleted && $0.title == "貼紙" }.count, 1,
                       "輸家家庭內同 id 的獎勵也先收成一列")
        XCTAssertNil(lr2.family)
        XCTAssertTrue(tombstoneIds(p.keeperFamily, kind: .template).isEmpty, "不加墓碑")
        XCTAssertTrue(tombstoneIds(p.keeperFamily, kind: .reward).isEmpty)
        let journal = try XCTUnwrap(DuplicateMergeJournal.load(directory: dir))
        XCTAssertTrue(journal.entries.contains { $0.kind == .template && $0.model == mirrored.persistentModelID }, "記日誌")
    }

    // MARK: - 5. 獎勵

    func testRewardsMergeByTitleAndId() throws {
        let p = try pair()
        let shared = UUID()
        let kSticker = reward(p.keeperFamily, "貼紙")
        let kPark = reward(p.keeperFamily, "去公園", id: shared)
        let lSticker = reward(p.loserFamily, "貼紙", created: 600)
        let lPark = reward(p.loserFamily, "去公園", id: shared, created: 600)
        let r1 = RewardRedemption(reward: lSticker, redeemedBy: p.loserChild)
        context.insert(r1)
        let r2 = RewardRedemption(reward: lPark, redeemedBy: p.loserChild)
        context.insert(r2)
        try merge(p)
        let live = (p.keeperFamily.rewards ?? []).filter { !$0.isDeleted }
        XCTAssertEqual(live.filter { $0.title == "貼紙" }.count, 1)
        XCTAssertEqual(live.filter { $0.title == "去公園" }.count, 1)
        XCTAssertNil(lSticker.family)
        XCTAssertNil(lPark.family)
        XCTAssertTrue(r1.reward === kSticker, "兌換改指容器")
        XCTAssertTrue(r2.reward === kPark)
        XCTAssertEqual(tombstoneIds(p.keeperFamily, kind: .reward), [lSticker.id], "id 不同的輸家有墓碑；同 id 的絕不加")
        XCTAssertTrue(tombstoneIds(p.keeperFamily, kind: .reward).isDisjoint(with: [kSticker.id, kPark.id]), "容器沒有")
    }

    // MARK: - 6. 同小孩同範本的重複指派（B）

    func testDuplicateAssignmentsCollapseAfterTemplateMerge() throws {
        let p = try pair()
        let kBrush = template(p.keeperFamily, "刷牙")
        let lBrush = template(p.loserFamily, "刷牙", created: 600)
        let ka = assign(kBrush, to: p.keeperChild)
        let la = assign(lBrush, to: p.loserChild, created: 600)
        let today = Date().startOfDay
        let kToday = TaskInstance(assignment: ka, date: today)
        context.insert(kToday)
        let lToday = TaskInstance(assignment: la, date: today)
        context.insert(lToday)
        let lPast = TaskInstance(assignment: la, date: today.addingTimeInterval(-86_400))
        lPast.status = .approved
        context.insert(lPast)
        try merge(p)

        let active = (p.keeperChild.assignments ?? []).filter { $0.isActive && !$0.isDeleted && $0.template === kBrush }
        XCTAssertEqual(active.count, 1, "同一個範本只留一筆 isActive 的指派")
        XCTAssertTrue(active.first === ka, "留 createdAt 最早的")
        XCTAssertTrue(lPast.assignment === ka, "實例搬到留下的那筆")
        XCTAssertFalse(la.isActive, "多出來的指派停用、留著當歷史")
        XCTAssertTrue(la.assignedTo === p.keeperChild, "assignedTo 不動")
        let tombs = tombstoneIds(p.keeperFamily, kind: .assignment)
        XCTAssertTrue(tombs.contains(la.id), "多出的指派有墓碑")
        XCTAssertFalse(tombs.contains(ka.id), "留下的那筆沒有")
        let journal = try XCTUnwrap(DuplicateMergeJournal.load(directory: dir))
        XCTAssertTrue(journal.entries.contains { $0.kind == .assignment && $0.entityId == la.id }, "記進日誌")

        TaskSchedulerService.generateTodaysTasks(in: context, for: p.keeperFamily)
        try context.save()
        let todays = (p.keeperChild.assignments ?? []).flatMap { $0.instances ?? [] }
            .filter { !$0.isDeleted && $0.date.isSameDay(as: Date()) }
        XCTAssertEqual(todays.count, 1, "今天只有一張卡")
    }

    /// 補修 2：排程不重疊的同範本指派（平日＋週末，1.13 起 UI 允許）兩筆都留。
    func testNonOverlappingAssignmentsAreBothKept() throws {
        let p = try pair()
        let kBrush = template(p.keeperFamily, "刷牙")
        let lBrush = template(p.loserFamily, "刷牙", created: 600)
        let weekdays = assign(kBrush, to: p.keeperChild, rule: .weekdays)
        let weekends = assign(lBrush, to: p.loserChild, created: 600, rule: .weekends)
        try merge(p)
        XCTAssertTrue(weekends.template === kBrush, "範本照樣合併")
        XCTAssertTrue(weekdays.isActive && weekends.isActive, "排程不重疊：兩筆都還是 isActive")
        XCTAssertTrue(tombstoneIds(p.keeperFamily, kind: .assignment).isEmpty)
    }

    /// Codex P1-1：保留小孩本來就掛著兩筆同 id 的指派（鏡射的同 id 不同物件）→ 收成一筆、不寫該 id 的墓碑。
    func testSameIdAssignmentsOnKeeperCollapseWithoutTombstone() throws {
        let p = try pair()
        let t = template(p.keeperFamily, "刷牙")
        let a1 = assign(t, to: p.keeperChild)
        let a2 = assign(t, to: p.keeperChild, created: 30)
        a2.id = a1.id
        let past = TaskInstance(assignment: a2, date: Date().startOfDay.addingTimeInterval(-86_400))
        past.status = .approved
        context.insert(past)
        try merge(p)
        let active = (p.keeperChild.assignments ?? []).filter { $0.isActive && !$0.isDeleted && $0.template === t }
        XCTAssertEqual(active.count, 1, "同 id 的兩筆收成一筆 isActive")
        XCTAssertFalse(tombstoneIds(p.keeperFamily, kind: .assignment).contains(a1.id), "同 id 絕不寫墓碑")
        XCTAssertTrue(past.assignment === active.first, "實例搬到留下的那筆")
        let journal = try XCTUnwrap(DuplicateMergeJournal.load(directory: dir))
        let emptied: TaskAssignment? = [a1, a2].first { $0 !== active.first }
        XCTAssertNil(emptied?.assignedTo, "多出的同 id 指派從小孩拿掉（比照 moveRelations）")
        XCTAssertTrue(journal.entries.contains { $0.kind == .assignment && $0.model == emptied?.persistentModelID },
                      "記日誌")
    }

    /// Codex P1-2：只收排程完全相等的（規則、開始日、結束日）。平日（早建）＋每天（晚建）會重疊但不相等 → 兩筆都留，
    /// 否則週末的任務會消失。
    func testOverlappingButDifferentSchedulesAreBothKept() throws {
        let p = try pair()
        let kBrush = template(p.keeperFamily, "刷牙")
        let lBrush = template(p.loserFamily, "刷牙", created: 600)
        let weekdays = assign(kBrush, to: p.keeperChild, rule: .weekdays)
        let daily = assign(lBrush, to: p.loserChild, created: 600, rule: .daily)
        try merge(p)
        XCTAssertTrue(weekdays.isActive && daily.isActive, "重疊但不相等：兩筆都還是 isActive")
    }

    func testDifferentStartDateIsBothKept() throws {
        let p = try pair()
        let kBrush = template(p.keeperFamily, "刷牙")
        let lBrush = template(p.loserFamily, "刷牙", created: 600)
        let old = assign(kBrush, to: p.keeperChild)
        let newer = assign(lBrush, to: p.loserChild, created: 600)
        newer.startDate = Date().startOfDay
        try merge(p)
        XCTAssertTrue(old.isActive && newer.isActive, "開始日不同：兩筆都留")
    }

    func testIdenticalSchedulesCollapse() throws {
        let p = try pair()
        let kBrush = template(p.keeperFamily, "刷牙")
        let lBrush = template(p.loserFamily, "刷牙", created: 600)
        let a1 = assign(kBrush, to: p.keeperChild, rule: .weekdays)
        let a2 = assign(lBrush, to: p.loserChild, created: 600, rule: .weekdays)
        a2.startDate = a1.startDate.addingTimeInterval(3_600)   // 同一天、不同時刻
        try merge(p)
        XCTAssertTrue(a1.isActive, "完全相同的兩筆：留早建的")
        XCTAssertFalse(a2.isActive, "收成一筆")
    }

    /// Codex P1-3：兩筆指派各有今天 approved 的實例 → 兩筆各留原位（一筆在留下的、一筆在停用的指派上）；排程器跑完
    /// 兩筆都還在、今天不再新生 pending（同一指派同日兩筆時，排程器會不分狀態刪非 canonical）。
    func testBothApprovedTodayStayInPlace() throws {
        let p = try pair()
        let kBrush = template(p.keeperFamily, "刷牙")
        let lBrush = template(p.loserFamily, "刷牙", created: 600)
        let ka = assign(kBrush, to: p.keeperChild)
        let la = assign(lBrush, to: p.loserChild, created: 600)
        let today = Date().startOfDay
        let kDone = TaskInstance(assignment: ka, date: today)
        kDone.status = .approved
        context.insert(kDone)
        let lDone = TaskInstance(assignment: la, date: today)
        lDone.status = .approved
        context.insert(lDone)
        try merge(p)
        XCTAssertFalse(la.isActive)
        XCTAssertTrue(kDone.assignment === ka, "留下的那筆的 approved 在原位")
        XCTAssertTrue(lDone.assignment === la, "多餘那筆的 approved 留在停用的指派上")

        TaskSchedulerService.generateTodaysTasks(in: context, for: p.keeperFamily)
        try context.save()
        XCTAssertFalse(kDone.isDeleted || kDone.modelContext == nil, "排程器跑完兩筆 approved 都在")
        XCTAssertFalse(lDone.isDeleted || lDone.modelContext == nil)
        let todays = TaskSchedulerService.todaysTasks(for: p.keeperChild)
        XCTAssertFalse(todays.contains { $0.status == .pending }, "今天不再新生 pending")
    }

    /// 多餘那筆 approved、留下的 pending → 刪留下的 pending，approved 搬到留下的指派（當天只剩它一筆）；排程器跑完
    /// 今天只有那一張 approved、不新生 pending。
    func testApprovedExtraReplacesKeeperPending() throws {
        let p = try pair()
        let kBrush = template(p.keeperFamily, "刷牙")
        let lBrush = template(p.loserFamily, "刷牙", created: 600)
        let ka = assign(kBrush, to: p.keeperChild)
        let la = assign(lBrush, to: p.loserChild, created: 600)
        let today = Date().startOfDay
        let kPending = TaskInstance(assignment: ka, date: today)
        context.insert(kPending)
        let lDone = TaskInstance(assignment: la, date: today)
        lDone.status = .approved
        context.insert(lDone)
        try merge(p)
        XCTAssertTrue(kPending.isDeleted || kPending.modelContext == nil, "留下的 pending 被刪")
        XCTAssertFalse(la.isActive)
        TaskSchedulerService.generateTodaysTasks(in: context, for: p.keeperFamily)
        try context.save()
        XCTAssertTrue(lDone.assignment === ka, "approved 掛在留下的指派上")
        XCTAssertFalse(lDone.isDeleted || lDone.modelContext == nil)
        let todays = TaskSchedulerService.todaysTasks(for: p.keeperChild)
        XCTAssertEqual(todays.map(\.id), [lDone.id], "今天只有那一張 approved、沒有新生 pending")
    }

    func testAssignmentWithoutTemplateIsUntouched() throws {
        let p = try pair()
        let t = template(p.keeperFamily, "刷牙")
        let a1 = assign(t, to: p.keeperChild)
        let a2 = assign(t, to: p.loserChild, created: 600)
        a1.template = nil
        a2.template = nil
        try merge(p)
        XCTAssertTrue(a1.isActive && a2.isActive, "template == nil 的指派不碰")
    }

    // MARK: - 7. 第二階段（C）

    func testPhaseTwoDeletesDetachedEmptyTemplatesAndReattachesBusyOnes() throws {
        let suite = "DuplicateMergeTemplateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: DuplicateMergePhaseTwo.enabledKey)

        let p = try pair()
        let shared = UUID()
        template(p.keeperFamily, "刷牙")
        let lBrush = template(p.loserFamily, "刷牙", created: 600)        // id 不同、沒有指派 → 刪
        template(p.keeperFamily, "練琴")
        let lPiano = template(p.loserFamily, "練琴", created: 600)        // id 不同、之後被掛上指派 → 接回
        template(p.keeperFamily, "跳繩", id: shared)
        let lRope = template(p.loserFamily, "跳繩", id: shared, created: 600)  // 同 id → 刪
        let kSticker = reward(p.keeperFamily, "貼紙")
        let lSticker = reward(p.loserFamily, "貼紙", created: 600)
        _ = kSticker
        try merge(p)
        XCTAssertNil(lPiano.family)

        // 第一階段之後、第二階段之前：另一台還沒匯入搬移，在輸家範本上又掛了一筆指派。
        let late = assign(lPiano, to: p.keeperChild, created: 900)
        try context.save()

        let result = DuplicateMergePhaseTwo.runIfDue(context: context, mirroringActive: false,
                                                     defaults: defaults, directory: dir)
        XCTAssertTrue(result.ran)
        XCTAssertTrue(lBrush.isDeleted || lBrush.modelContext == nil, "脫離家庭、沒有指派的範本被刪")
        XCTAssertTrue(lRope.isDeleted || lRope.modelContext == nil, "同 id 的照舊刪")
        XCTAssertTrue(lSticker.isDeleted || lSticker.modelContext == nil, "脫離家庭、沒有兌換的獎勵被刪")
        XCTAssertFalse(lPiano.isDeleted, "還掛著指派的不刪")
        XCTAssertTrue(lPiano.family === p.keeperFamily, "接回主家庭")
        XCTAssertTrue(late.template === lPiano)
        XCTAssertGreaterThanOrEqual(result.kept, 1)
    }

    // MARK: - 8. 清單只列還在家庭裡的範本／獎勵（D，原始碼掃描）

    private func source(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relative)")
        }
        return text
    }

    func testListsUseLiveFilter() throws {
        let files: [(String, Int)] = [("KidHabitTracker/Views/Parent/TaskManagementView.swift", 2),
                                      ("KidHabitTracker/Views/Parent/RewardManagementView.swift", 1),
                                      ("KidHabitTracker/Views/Child/RewardShopView.swift", 1),
                                      ("KidHabitTracker/Views/Parent/ArchivedItemsView.swift", 2)]
        let pattern = try NSRegularExpression(pattern: #"\.live\b"#)
        for (path, count) in files {
            let text = try source(path)
            let hits = pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
            XCTAssertGreaterThanOrEqual(hits, count, "\(path) 的範本／獎勵清單套 .live（\(hits) 處）")
        }
        let archived = try source("KidHabitTracker/Views/Parent/ArchivedItemsView.swift")
        XCTAssertTrue(archived.contains("guard template.family != nil"), "還原範本只對還在家庭裡的列生效")
        XCTAssertTrue(archived.contains("guard reward.family != nil"), "還原獎勵只對還在家庭裡的列生效")
        let ext = try source("KidHabitTracker/Models/TaskTemplate+Live.swift")
        XCTAssertTrue(ext.contains("Element == TaskTemplate") && ext.contains("Element == Reward"))
    }
}

// MARK: - 1.17.6 C-P1-1：builtinKey 層只配封存狀態相同的兩列

extension DuplicateMergeTemplateTests {

    /// 配對規則本身（合併預覽＝`pairAcrossSources`）：同 builtinKey、一封存一有效不成對；兩列都有效仍成對。
    func testBuiltinKeyPairingRequiresSameActiveState() throws {
        let p = try pair()
        let archived = template(p.keeperFamily, "刷牙", key: "brush_teeth")
        archived.isActive = false
        let active = template(p.loserFamily, "Brush teeth", key: "brush_teeth", created: 600)
        var merged = 0
        DuplicateFamilyMerge.pairAcrossSources(
            [[archived], [active]], order: DuplicateFamilyMerge.templateOrder,
            id: \.id, builtinKey: \.builtinKey, title: \.title, isActive: \.isActive
        ) { a, _ in merged += 1; return a }
        XCTAssertEqual(merged, 0, "同 builtinKey、一封存一有效不成對")

        archived.isActive = true
        DuplicateFamilyMerge.pairAcrossSources(
            [[archived], [active]], order: DuplicateFamilyMerge.templateOrder,
            id: \.id, builtinKey: \.builtinKey, title: \.title, isActive: \.isActive
        ) { a, _ in merged += 1; return a }
        XCTAssertEqual(merged, 1, "兩列都有效仍按 builtinKey 成對")
    }

    /// 情況甲：保留家庭的封存「刷牙」較早建立、較晚封存；輸家家庭的有效「刷牙」掛著小孩的指派。
    /// 合併後跑 `reconcileAssignments`，指派仍有效、有效範本沒被併進封存容器。
    func testArchivedKeeperDoesNotSwallowActiveBuiltinTemplate() throws {
        let p = try pair()
        let archived = template(p.keeperFamily, "刷牙", key: "brush_teeth", updated: 1_200)
        archived.isActive = false
        let active = template(p.loserFamily, "刷牙", key: "brush_teeth", created: 600, updated: 600)
        let a = assign(active, to: p.loserChild, created: 600)
        try merge(p)
        TaskSchedulerService.reconcileAssignments(in: context, for: p.keeperFamily)

        XCTAssertTrue(active.family === p.keeperFamily, "有效範本留在保留家庭（沒被當輸家）")
        XCTAssertTrue(active.isActive)
        XCTAssertFalse(archived.isActive, "封存的還是封存")
        XCTAssertTrue(a.template === active, "指派仍指有效範本")
        XCTAssertTrue(a.assignedTo?.family === p.keeperFamily, "指派在保留家庭的小孩身上（reconcile 有掃到）")
        XCTAssertTrue(a.isActive, "reconcile 之後指派仍有效")
        XCTAssertFalse(tombstoneIds(p.keeperFamily, kind: .template).contains(active.id), "有效範本沒有墓碑")
    }

    /// 情況乙：輸家家庭的封存「刷牙」較新，保留家庭的有效「刷牙」掛著指派——容器不得被改成封存。
    func testNewerArchivedLoserDoesNotArchiveActiveBuiltinContainer() throws {
        let p = try pair()
        let active = template(p.keeperFamily, "刷牙", key: "brush_teeth")
        let a = assign(active, to: p.keeperChild)
        let archived = template(p.loserFamily, "刷牙", key: "brush_teeth", created: 600, updated: 1_200)
        archived.isActive = false
        try merge(p)
        TaskSchedulerService.reconcileAssignments(in: context, for: p.keeperFamily)

        XCTAssertTrue(active.isActive, "有效容器沒被封存輸家的欄位蓋掉")
        XCTAssertTrue(a.template === active)
        XCTAssertTrue(a.isActive, "reconcile 之後指派仍有效")
        XCTAssertFalse(archived.isActive)
    }

    /// 獎勵走同一段配對：封存與有效的同 builtinKey 獎勵不併，兌換紀錄不改指封存獎勵。
    func testArchivedAndActiveSameBuiltinKeyRewardsAreNotMerged() throws {
        let p = try pair()
        let archived = Reward(family: p.keeperFamily, title: "貼紙", iconName: "gift.fill", cost: 5, tier: .small,
                              builtinKey: "sticker")
        archived.createdAt = base
        archived.updatedAt = base.addingTimeInterval(1_200)
        archived.isActive = false
        context.insert(archived)
        let active = Reward(family: p.loserFamily, title: "貼紙", iconName: "gift.fill", cost: 5, tier: .small,
                            builtinKey: "sticker")
        active.createdAt = base.addingTimeInterval(600)
        active.updatedAt = base.addingTimeInterval(600)
        context.insert(active)
        let r = RewardRedemption(reward: active, redeemedBy: p.loserChild)
        context.insert(r)
        try merge(p)
        XCTAssertTrue(active.family === p.keeperFamily, "有效獎勵留在保留家庭")
        XCTAssertTrue(active.isActive)
        XCTAssertTrue(r.reward === active, "兌換紀錄仍指有效獎勵")
        XCTAssertFalse(tombstoneIds(p.keeperFamily, kind: .reward).contains(active.id))
    }

    /// 回歸：同 builtinKey、兩列都有效仍會併（指派改指容器、reconcile 後仍有效）。
    func testSameBuiltinKeyBothActiveStillMerge() throws {
        let p = try pair()
        let keep = template(p.keeperFamily, "刷牙", key: "brush_teeth")
        let extra = template(p.loserFamily, "Brush teeth", key: "brush_teeth", created: 600)
        let a = assign(extra, to: p.loserChild, created: 600)
        try merge(p)
        TaskSchedulerService.reconcileAssignments(in: context, for: p.keeperFamily)
        XCTAssertNil(extra.family, "輸家脫離家庭")
        XCTAssertTrue(a.template === keep, "指派改指容器")
        XCTAssertTrue(a.isActive)
    }
}
