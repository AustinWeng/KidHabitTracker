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
        XCTAssertEqual(tombstoneIds(f, kind: .template), [extra.id], "id 不同的輸家有墓碑、容器沒有")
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
        XCTAssertEqual(tombstoneIds(f, kind: .reward), [extra.id], "id 不同的輸家有墓碑、容器沒有")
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

// MARK: - 7. 原始碼掃描＋字串

extension DuplicateCatalogTests {

    private func source(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relative)")
        }
        return text
    }

    private func occurrences(_ needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    func testCardIsMountedAndGatedByPIN() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertTrue(settings.contains("DuplicateCatalogCard()"), "設定 → 小孩管理掛了整理卡")
        let dashboard = try source("KidHabitTracker/Views/Parent/DashboardView.swift")
        XCTAssertTrue(dashboard.contains("DuplicateCatalogBanner()"), "總覽掛了整理橫幅")
        let card = try source("KidHabitTracker/Views/Parent/DuplicateCatalogCard.swift")
        XCTAssertEqual(occurrences("DuplicateCatalogMerge.run(", in: card), 1, "卡裡只有一處呼叫 run")
        XCTAssertEqual(occurrences("runTidy(proof:", in: card), 2, "runTidy 只有定義＋一處呼叫")
        XCTAssertTrue(card.contains("onVerifiedProof: { proof in runTidy(proof: proof) }"),
                      "唯一的呼叫在 ParentPINGateSheet 的回呼內")
        let engine = try source("KidHabitTracker/Services/DuplicateCatalogMerge.swift")
        XCTAssertFalse(engine.contains("ParentPINProof.verify("), "憑證只在 PIN 閘門鑄造")
    }

    func testNewStringsHaveEnglishAndJapanese() throws {
        func table(_ lang: String) throws -> [String: String] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"))
            let url = try XCTUnwrap(Bundle(path: path)?.url(forResource: "Localizable", withExtension: "strings"))
            return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
        }
        let ja = try table("ja"), en = try table("en")
        for key in DuplicateCatalogCopy.newKeys {
            XCTAssertNotNil(en[key], "en 有：\(key)")
            XCTAssertNotNil(ja[key], "ja 有：\(key)")
            XCTAssertFalse(ja[key]?.contains("星") ?? false, "ja 用「ほし」：\(key)")
        }
        XCTAssertEqual(en[DuplicateCatalogCopy.titleKey], "Duplicate templates or rewards")
        XCTAssertEqual(en[DuplicateCatalogCopy.tidyKey], "Tidy up")
        XCTAssertEqual(en[DuplicateCatalogCopy.reviewAndTidyKey], "Review and tidy up")
        XCTAssertEqual(ja[DuplicateCatalogCopy.titleKey], "テンプレートやごほうびが重複しています")
        XCTAssertEqual(ja[DuplicateCatalogCopy.tidyKey], "整理する")
        XCTAssertEqual(ja[DuplicateCatalogCopy.reviewAndTidyKey], "確認して整理")
    }
}

// MARK: - 審查補修 P2：家庭內同 id 先收斂、再做標題配對

extension DuplicateCatalogTests {

    func testSameIdCollapsesBeforeTitlePairing() throws {
        let (f, c) = try home()
        let x = template(f, "早睡")
        let yId = UUID()
        let yOld = template(f, "早睡", id: yId, created: 100)
        let yNew = template(f, "刷牙", id: yId, created: 200)
        yNew.updatedAt = base.addingTimeInterval(300)
        let onOld = assign(yOld, to: c, created: 100, rule: .weekdays)
        let onNew = assign(yNew, to: c, created: 200, rule: .weekends)
        try context.save()

        let scan = DuplicateCatalogDetector.scan(family: f)
        XCTAssertEqual(scan.templateGroups.count, 1, "只有 Y 算一組：\(scan.templateGroups.map(\.title))")
        XCTAssertEqual(scan.templateGroups.first?.containerId, yId)
        XCTAssertEqual(scan.templateGroups.first?.count, 2)
        XCTAssertFalse(context.hasChanges)

        _ = try tidy(f)
        let liveY = (f.taskTemplates ?? []).filter { !$0.isDeleted && $0.id == yId }
        XCTAssertEqual(liveY.count, 1, "Y 只剩一列")
        XCTAssertEqual(liveY.first?.title, "刷牙", "標題取較新的那列")
        XCTAssertTrue(x.family === f && x.title == "早睡", "X 不動")
        XCTAssertEqual(onOld.template?.id, yId, "Y 舊列的指派留在 Y、不是搬到 X")
        XCTAssertEqual(onNew.template?.id, yId)
        XCTAssertFalse(DuplicateCatalogDetector.scan(family: f).needsTidy)
    }
}

// MARK: - 審查補修 P1：整理結果不會被雲端舊快照長回來

extension DuplicateCatalogTests {

    func testTidyResultSurvivesMergeWithStaleRemote() throws {
        let (f, c) = try home()
        let a = template(f, "字體端正")
        let b = template(f, "字體端正", created: 600)
        let ra = reward(f, "貼紙")
        let rb = reward(f, "貼紙", created: 600)
        assign(a, to: c)
        assign(b, to: c, created: 600)
        try context.save()
        let stale = FamilySnapshotData(from: f, profiles: f.profiles ?? [], hiddenChildIds: [])
        XCTAssertEqual(Set(stale.taskTemplates.compactMap(\.id)), [a.id, b.id])

        _ = try tidy(f)
        let local = FamilySnapshotData(from: f, profiles: f.profiles ?? [], hiddenChildIds: [])
        let res = SnapshotMergeService.merge(local: local, remote: stale)
        let ids = Set(res.merged.taskTemplates.compactMap(\.id))
        XCTAssertFalse(ids.contains(b.id), "B 沒有長回來")
        XCTAssertTrue(ids.contains(a.id))
        XCTAssertFalse(res.deactivateTemplateIds.contains(a.id), "沒有要停用 A")
        let rewardIds = Set(res.merged.rewards.compactMap(\.id))
        XCTAssertFalse(rewardIds.contains(rb.id))
        XCTAssertTrue(rewardIds.contains(ra.id))
        XCTAssertFalse(res.deactivateRewardIds.contains(ra.id))
    }
}

// MARK: - 1.17.6 C-P1-1：builtinKey 層只配封存狀態相同的兩列（整理卡）

extension DuplicateCatalogTests {

    func testDetectIgnoresArchivedAndActiveSameBuiltinKey() throws {
        let (f, _) = try home()
        template(f, "刷牙", key: "brush_teeth")
        template(f, "刷牙", key: "brush_teeth", created: 600, active: false)
        let r1 = Reward(family: f, title: "貼紙", iconName: "gift.fill", cost: 5, tier: .small, builtinKey: "sticker")
        r1.createdAt = base
        r1.updatedAt = base
        context.insert(r1)
        let r2 = Reward(family: f, title: "貼紙", iconName: "gift.fill", cost: 5, tier: .small, builtinKey: "sticker")
        r2.createdAt = base.addingTimeInterval(600)
        r2.updatedAt = base.addingTimeInterval(600)
        r2.isActive = false
        context.insert(r2)
        try context.save()
        let scan = DuplicateCatalogDetector.scan(family: f)
        XCTAssertTrue(scan.templateGroups.isEmpty, "同 builtinKey、一封存一有效不成組")
        XCTAssertTrue(scan.rewardGroups.isEmpty, "獎勵同理")
        XCTAssertFalse(scan.needsTidy)
    }

    /// 情況甲（報告觸發情境）：較早的 A 後來被封存、較晚的 B 有效且掛著指派；整理後 reconcile，指派仍有效。
    func testRunKeepsActiveBuiltinTemplateAndItsAssignment() throws {
        let (f, c) = try home()
        let archived = template(f, "刷牙", key: "brush_teeth", active: false)
        archived.updatedAt = base.addingTimeInterval(1_200)
        let active = template(f, "刷牙", key: "brush_teeth", created: 600)
        let a = assign(active, to: c, created: 600)
        // 情況乙：較早的 C 有效且掛指派、較晚的 D 後來被封存（D 的 updatedAt 較新）。
        let activeC = template(f, "洗臉", key: "wash_face")
        let b = assign(activeC, to: c)
        let archivedD = template(f, "洗臉", key: "wash_face", created: 600, active: false)
        archivedD.updatedAt = base.addingTimeInterval(1_200)
        let outcome = try tidy(f)
        TaskSchedulerService.reconcileAssignments(in: context, for: f)

        XCTAssertEqual(outcome.templatesMerged, 0)
        XCTAssertTrue(active.family === f && archived.family === f, "兩筆都留在家庭")
        XCTAssertTrue(active.isActive && activeC.isActive, "有效範本仍有效")
        XCTAssertFalse(archived.isActive || archivedD.isActive, "封存的還是封存")
        XCTAssertTrue(a.template === active && b.template === activeC)
        XCTAssertTrue(a.isActive, "情況甲：reconcile 之後指派仍有效")
        XCTAssertTrue(b.isActive, "情況乙：reconcile 之後指派仍有效")
        XCTAssertTrue(tombstoneIds(f, kind: .template).isEmpty, "沒有範本被當輸家")
    }

    /// 回歸：同 builtinKey、兩列都有效仍成組、仍會併。
    func testRunStillMergesBothActiveSameBuiltinKey() throws {
        let (f, c) = try home()
        let keep = template(f, "刷牙", key: "brush_teeth")
        let extra = template(f, "Brush teeth", key: "brush_teeth", created: 600)
        let a = assign(extra, to: c, created: 600)
        try context.save()
        XCTAssertEqual(DuplicateCatalogDetector.scan(family: f).templateGroups.map(\.count), [2])
        let outcome = try tidy(f)
        TaskSchedulerService.reconcileAssignments(in: context, for: f)
        XCTAssertEqual(outcome.templatesMerged, 1)
        XCTAssertNil(extra.family)
        XCTAssertTrue(a.template === keep)
        XCTAssertTrue(a.isActive)
    }
}
