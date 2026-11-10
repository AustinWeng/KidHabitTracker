import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 6b 個 PR 後段：「最近刪除」的復原、撤銷、列狀態與橫幅（規格 §5.3、§5.4；SYNC_PR6B_DESIGN.md §7、§8、§9.1 第 3 列、§9.3 第 3 列）。
///
/// | 鐵則 | 這裡的測試 |
/// |---|---|
/// | 復原後實體在全家復活（規則 2）：本機活、標記消失、下一輪發布、成員舊標記再送也殺不掉 | `testRestoringAMemberDeletedTemplateRevivesItForTheWholeFamily`、`testRestoringADeactivatedAssignmentBringsBackOnlyThatAssignment` |
/// | 小孩的星星只走種子（暫存），不直接寫值、不記事件；沒有種子 → 先同步（B1，不雙算）；下一輪 `unexplained=0` | `testRestoringADeletedChildSeedsStarsFromTheStashAndRecordsNoEvent`、`testRestoreWithoutAStashNeedsASyncFirstAndNeverDoubleCounts`、`testRestoreNeverWritesStarsDirectly` |
/// | 端對端：刪除 → 期間成員事件 held → vault 復原 → 事件補上（20＋5＝25），一顆不差 | `testHeldEventSurvivesDeletionAndLandsAfterVaultRestore` |
/// | 已決定的不再提示；橫幅一筆只顯示一次 | `testBannerShowsOnceUntilDismissedAndNeverForDecidedEntries` |
/// | vault 不在這台 → 反灰、按了也不做事 | `testRowIsGreyedOutWhenTheVaultLivesOnAnotherDevice` |
/// | 同名小孩 → 拒絕（P4） | `testRestoreRefusesWhenAChildWithTheSameNameExists` |
/// | 撤銷要延遲中的列＋PIN 憑證 | `testRevokeThroughTheModelNeedsAHeldRow` |
@MainActor
final class RecentDeletionsModelTests: XCTestCase {

    private let code = "TESTCODE01"
    private let me = "_creator_A"
    private let member = "_member_B"
    private let epoch = "ep-1"
    private var familyName: String { "family-\(code)" }
    private var memberName: String { "family-\(code)-m-\(member)" }
    private let canonicalClock = Date(timeIntervalSince1970: 1_700_000_000)
    private var device: String { CloudKitSyncService.localDeviceIdentifier }

    private var directory: URL!
    private var outbox: StarEventOutbox!
    private var store: CreatorSyncStore!
    private var deletionStore: CreatorDeletionStore!
    private var vault: DeletionVault!
    private var savedDefaults: [String: Any?] = [:]
    private var touchedKeys: [String] {
        ["familyCode",
         FamilyCreatorPin.key(for: code),
         TravelShareSettings.iCloudSyncKey,
         AppConfigCache.defaultsKey,
         DebugSwitchOverride.defaultsKey,
         PendingChildDeletions.key,
         PendingMemberRecordCleanup.key,
         MemberSyncState.key(code: code),
         UnexplainedStarStore.key(code: code),
         // PR7 §4.8 出處與［加進家庭］安全閘：每輪重算都會寫，別讓同代碼的其他測試類別讀到。
         SelfWrittenStars.key(code: code),
         StarSiblingWriters.key(code: code),
         // PR7 驗收 UI 接線：成員狀態卡的兩個一次性提示（被略過、過期）。
         SkippedStarEventsNotice.key(code: code),
         SeenExpiredStarEvents.key(code: code),
         MemberDiscoveryThrottle.key(code: code),
         MemberRecordLabel.key(for: code)]
    }

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = Dictionary(uniqueKeysWithValues: touchedKeys.map { ($0, defaults.object(forKey: $0)) })
        for key in touchedKeys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        _ = FamilyCreatorPin.pinIfAbsent(me, code: code)
        ICloudSignInTestOverride.forced = true
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecentDeletionsModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: directory)
        store = CreatorSyncStore(directory: directory)
        deletionStore = CreatorDeletionStore(directory: directory)
        vault = DeletionVault.sibling(of: directory)
        StarEventRecorder.shared.configure(outbox: outbox)
        StarEventRecorder.shared.deactivate(code: code)
    }

    override func tearDown() async throws {
        ICloudSignInTestOverride.forced = nil
        StarEventRecorder.shared.deactivate(code: code)
        StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard)
        let defaults = UserDefaults.standard
        for (key, value) in savedDefaults {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        savedDefaults = [:]
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - 1. 復原後實體在全家復活（規則 2）

    /// 成員刪了模板 → 建立者合併（模板停用、vault 一份、摘要一筆）→ 家長在「最近刪除」復原 →
    /// 本機模板回到啟用、`Family.tombstones` 沒有它、決定＝restored → 下一輪發布：canonical 有模板、沒標記、
    /// 摘要 `decision=restored` → 成員記錄仍帶著同一筆標記再送一次：模板照樣活著（已決定 → 剝除；而且
    /// updatedAt 晚於標記，規則 2）。
    func testRestoringAMemberDeletedTemplateRevivesItForTheWholeFamily() async throws {
        let world = try makeWorld()
        let template = TaskTemplate(family: world.family, title: "刷牙", iconName: "tooth", category: .hygiene, difficulty: .easy)
        template.updatedAt = canonicalClock
        world.context.insert(template)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, label: "媽媽的 iPhone")])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .template)
        }
        let tombstoneAt = try XCTUnwrap(memberSnapshot.tombstones?.first { $0.id == template.id }?.deletedAt)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let service = makeService(gateway)
        XCTAssertFalse(service.hasRecentDeletionsEntry(code: code), "建立者路線還沒跑過：設定頁沒有入口")

        let round1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round1)
        XCTAssertFalse(template.isActive, "刪除照舊生效（決定 2）")
        XCTAssertTrue(world.family.tombstones.contains { $0.id == template.id && $0.kind == "template" })
        XCTAssertTrue(service.hasRecentDeletionsEntry(code: code), "跑過一輪 → 設定頁有入口")

        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        let row = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(model.rows.count, 1)
        XCTAssertEqual(row.kind, .template)
        XCTAssertEqual(row.entry.title, "刷牙")
        XCTAssertEqual(row.entry.byLabel, "媽媽的 iPhone")
        XCTAssertEqual(row.state, .restorable, "vault 在這台、還沒決定 → 可復原")

        let outcome = try model.restore(row, family: world.family, context: world.context, proof: try proof(world))
        XCTAssertEqual(outcome, .restored)
        XCTAssertTrue(template.isActive, "本機復活")
        XCTAssertGreaterThan(template.updatedAt, tombstoneAt, "updatedAt 晚於標記（規則 2）")
        XCTAssertFalse(world.family.tombstones.contains { $0.id == template.id && $0.kind == "template" }, "標記從 Family.tombstones 消失")
        XCTAssertEqual(deletionStore.decided(code: code).map(\.decision), [.restored])
        XCTAssertEqual(deletionStore.entries(code: code).first?.decision, "restored", "journal 帶一筆決定更新")
        model.reload(published: service.creatorDeletionLog)
        XCTAssertEqual(model.rows.first?.state, .decided(.restored, try XCTUnwrap(deletionStore.decided(code: code).first?.decidedAt)))
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "非小孩實體沒有星星，不記任何事件")

        // 再按一次：實體已經活著 → 只記決定、不動 store。
        let again = try model.restore(RecentDeletionRow(entry: row.entry, state: .restorable),
                                      family: world.family, context: world.context, proof: try proof(world))
        XCTAssertEqual(again, .alreadyAlive)

        let round2 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round2)
        let published = try await serverSnapshot(gateway)
        XCTAssertTrue(published.taskTemplates.contains { $0.id == template.id }, "canonical 有模板")
        XCTAssertFalse(published.tombstones?.contains { $0.id == template.id } ?? false, "canonical 沒有標記")
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1)
        XCTAssertEqual(log.first?.decision, "restored")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty, "決定更新發布後清掉")

        // 成員重寫記錄、還帶著同一筆標記（甚至爬升 2 分鐘）：模板照樣活著、不再記。
        let climbed = FamilySnapshotData.TombstoneSnap(id: template.id, kind: "template", deletedAt: tombstoneAt.addingTimeInterval(120))
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot.replacingTombstones([climbed]), tag: "tag-3"))
        let round3 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round3)
        XCTAssertTrue(template.isActive, "成員的舊標記殺不掉復原後的模板")
        XCTAssertFalse(world.family.tombstones.contains { $0.id == template.id && $0.kind == "template" })
        let publishedAgain = try await serverSnapshot(gateway)
        XCTAssertTrue(publishedAgain.taskTemplates.contains { $0.id == template.id })
        let logAfterResend = try await serverDeletionLog(gateway)
        XCTAssertEqual(logAfterResend.count, 1, "不重記")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("deletions=0"), true, service.creatorRoundDiagnostic ?? "nil")
    }

    /// 成員停用了一筆指派（標記 assignment）：復原只把那一筆指派拉回來，殼層小孩的其他欄位（名字、星星）全部輸給本機。
    func testRestoringADeactivatedAssignmentBringsBackOnlyThatAssignment() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
        kid.currentStars = 20
        kid.totalStarsEarned = 30
        let template = TaskTemplate(family: world.family, title: "刷牙", iconName: "tooth", category: .hygiene, difficulty: .easy)
        template.updatedAt = canonicalClock
        world.context.insert(template)
        let assignment = TaskAssignment(template: template, assignedTo: kid, recurrenceRule: .daily)
        assignment.updatedAt = canonicalClock
        world.context.insert(assignment)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let child2 = try XCTUnwrap((family2.profiles ?? []).first { $0.id == kid.id })
            let clone = try XCTUnwrap(child2.assignments?.first { $0.id == assignment.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .assignment)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let service = makeService(gateway)
        let round1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round1)
        XCTAssertFalse(assignment.isActive, "刪除照舊生效")

        // 復原前家長在這台改了小孩的名字：殼層小孩不能把它蓋回去。
        kid.name = "小倢二號"
        kid.updatedAt = Date()
        try world.context.save()

        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        let row = try XCTUnwrap(model.rows.first { $0.kind == .assignment })
        XCTAssertEqual(row.state, .restorable)
        XCTAssertEqual(try model.restore(row, family: world.family, context: world.context, proof: try proof(world)), .restored)
        XCTAssertTrue(assignment.isActive, "指派回來了")
        XCTAssertFalse(world.family.tombstones.contains { $0.id == assignment.id && $0.kind == "assignment" })
        XCTAssertEqual(kid.name, "小倢二號", "殼層小孩輸給本機")
        XCTAssertEqual(kid.currentStars, 20)
        XCTAssertEqual(kid.totalStarsEarned, 30)
        XCTAssertEqual((world.family.profiles ?? []).count, 1, "沒有多出小孩")
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty)

        let round2 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round2)
        let published = try await serverSnapshot(gateway)
        let publishedAssignment = try XCTUnwrap(published.children.first { $0.id == kid.id }?.assignments.first { $0.id == assignment.id })
        XCTAssertTrue(publishedAssignment.isActive)
        XCTAssertFalse(published.tombstones?.contains { $0.id == assignment.id } ?? false)
    }

    /// 1.17.6 A-P1-2 補修：本機小孩從沒動過星星時鐘（`starsUpdatedAt == nil`，新建小孩的預設）但星星不是 0，
    /// 家長在「最近刪除」復原一筆指派。殼層小孩是 0／0＋`starsUpdatedAt = .distantPast`（哨兵＝對星星一無所知），
    /// 不得被當成「有星星時鐘」而贏過本機：星星仍是 12／30、時鐘仍是 nil，指派確實回來。
    func testRestoringAnAssignmentKeepsStarsOfAChildWithoutAStarsClock() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = nil
        kid.currentStars = 12
        kid.totalStarsEarned = 30
        let template = TaskTemplate(family: world.family, title: "刷牙", iconName: "tooth", category: .hygiene, difficulty: .easy)
        template.updatedAt = canonicalClock
        world.context.insert(template)
        let assignment = TaskAssignment(template: template, assignedTo: kid, recurrenceRule: .daily)
        assignment.updatedAt = canonicalClock
        world.context.insert(assignment)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let child2 = try XCTUnwrap((family2.profiles ?? []).first { $0.id == kid.id })
            let clone = try XCTUnwrap(child2.assignments?.first { $0.id == assignment.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .assignment)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let service = makeService(gateway)
        let round1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round1)
        XCTAssertFalse(assignment.isActive, "前置：刪除照舊生效")
        XCTAssertEqual(kid.currentStars, 12, "前置：合併一輪後星星不變")
        XCTAssertEqual(kid.totalStarsEarned, 30)
        XCTAssertNil(kid.starsUpdatedAt, "前置：本機仍沒有星星時鐘")

        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        let row = try XCTUnwrap(model.rows.first { $0.kind == .assignment })
        XCTAssertEqual(row.state, .restorable)
        XCTAssertEqual(try model.restore(row, family: world.family, context: world.context, proof: try proof(world)), .restored)
        XCTAssertTrue(assignment.isActive, "指派回來了")
        XCTAssertFalse(world.family.tombstones.contains { $0.id == assignment.id && $0.kind == "assignment" })
        XCTAssertEqual(kid.currentStars, 12, "殼層小孩的 0 顆星不得蓋掉本機")
        XCTAssertEqual(kid.totalStarsEarned, 30)
        XCTAssertNil(kid.starsUpdatedAt, "哨兵不得寫進本機的星星時鐘")
        XCTAssertEqual((world.family.profiles ?? []).count, 1, "沒有多出小孩")
    }

    /// 1.17.1 第二輪 M15：成員刪範本會連帶停用它的指派（N＋1 筆標記）。範本的 vault 帶著同一輪被刪的指派：
    /// 先按指派的［復原］→ 要家長先復原範本（不然 `reconcileAssignments` 會立刻再停用、決定卻記成已復原）；
    /// 按範本的［復原］→ 範本與指派一起回來、兩筆標記都消失、兩列都記成已復原；發布出去也都是活的。
    func testRestoringATemplateAlsoRestoresTheAssignmentsDeletedWithIt() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
        let template = TaskTemplate(family: world.family, title: "刷牙", iconName: "tooth", category: .hygiene, difficulty: .easy)
        template.updatedAt = canonicalClock
        world.context.insert(template)
        let assignment = TaskAssignment(template: template, assignedTo: kid, recurrenceRule: .daily)
        assignment.updatedAt = canonicalClock
        world.context.insert(assignment)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        // 成員端 `TaskManagementView.deleteTemplates` 的做法：範本停用＋標記，指派也停用＋標記。
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .template)
            for linked in (clone.assignments ?? []) where linked.isActive {
                linked.isActive = false
                linked.updatedAt = Date()
                family2.appendTombstone(id: linked.id, kind: .assignment)
            }
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let service = makeService(gateway)
        let round1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round1)
        XCTAssertFalse(template.isActive)
        XCTAssertFalse(assignment.isActive)

        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        XCTAssertEqual(model.rows.count, 2, "範本＋指派各一列")
        let assignmentRow = try XCTUnwrap(model.rows.first { $0.kind == .assignment })
        let templateRow = try XCTUnwrap(model.rows.first { $0.kind == .template })
        let templateFile = try XCTUnwrap(vault.load(ref: try XCTUnwrap(templateRow.entry.vaultRef), code: code, device: device))
        XCTAssertEqual(templateFile.payload.children.flatMap { $0.assignments.compactMap(\.id) }, [assignment.id],
                       "範本的切片帶著同一輪被刪的指派")

        XCTAssertThrowsError(try model.restore(assignmentRow, family: world.family, context: world.context,
                                               proof: try proof(world))) { error in
            XCTAssertEqual(error as? RecentDeletionError, .templateDeletedFirst("刷牙"))
        }
        XCTAssertFalse(assignment.isActive, "被擋下：什麼都沒動")
        XCTAssertTrue(deletionStore.decided(code: code).isEmpty, "也沒有記成已復原")

        XCTAssertEqual(try model.restore(templateRow, family: world.family, context: world.context, proof: try proof(world)),
                       .restored)
        XCTAssertTrue(template.isActive)
        XCTAssertTrue(assignment.isActive, "指派跟著範本回來")
        XCTAssertTrue(assignment.template?.id == template.id)
        XCTAssertFalse(world.family.tombstones.contains { $0.id == template.id })
        XCTAssertFalse(world.family.tombstones.contains { $0.id == assignment.id }, "指派的標記也消失")
        TaskSchedulerService.reconcileAssignments(in: world.context, for: world.family)
        XCTAssertTrue(assignment.isActive, "reconcile 不再把它停用")
        XCTAssertEqual(Set(deletionStore.decided(code: code).map(\.kind)), ["template", "assignment"], "兩列都記成已復原")
        XCTAssertTrue(deletionStore.decided(code: code).allSatisfy { $0.decision == .restored })

        let round2 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round2)
        let published = try await serverSnapshot(gateway)
        XCTAssertTrue(published.taskTemplates.contains { $0.id == template.id })
        let publishedAssignment = try XCTUnwrap(published.children.first { $0.id == kid.id }?.assignments.first { $0.id == assignment.id })
        XCTAssertTrue(publishedAssignment.isActive)
        XCTAssertFalse(published.tombstones?.contains { $0.id == assignment.id || $0.id == template.id } ?? false)
    }

    /// 1.17.2（P3-6）情況二：範本只是在這台被停用（沒有刪除標記：舊版停用、或標記已修剪），成員刪了它的一筆指派。
    /// 「最近刪除」裡沒有範本可以復原，不能再叫家長「先復原這個任務」：提示改成到「已封存的任務與獎勵」重新上架；
    /// 照 `ArchivedItemsView` 重新上架之後再按指派的［復原］→ 指派回來，`reconcileAssignments` 也不會再停用它。
    func testRestoringAnAssignmentWhoseTemplateIsOnlyDeactivatedPointsToTheArchivedPage() async throws {
        let (world, template, assignment, service) = try await deletedAssignmentScenario(alsoDeleteTemplate: false)
        // 家長在這台停用範本，沒有刪除標記。
        template.isActive = false
        template.updatedAt = Date()
        try world.context.save()
        XCTAssertFalse(world.family.tombstones.contains { $0.id == template.id }, "前置：範本沒有刪除標記")

        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        XCTAssertNil(model.rows.first { $0.kind == .template }, "前置：「最近刪除」沒有範本那一列")
        let assignmentRow = try XCTUnwrap(model.rows.first { $0.kind == .assignment })
        XCTAssertEqual(assignmentRow.state, .restorable)
        XCTAssertThrowsError(try model.restore(assignmentRow, family: world.family, context: world.context,
                                               proof: try proof(world))) { error in
            XCTAssertEqual(error as? RecentDeletionError, .templateArchivedFirst("刷牙"),
                           "範本復原不了，不能叫家長「先復原這個任務」")
        }
        XCTAssertFalse(assignment.isActive, "被擋下：什麼都沒動")
        XCTAssertTrue(deletionStore.decided(code: code).isEmpty, "也沒有記成已復原")

        reshelveLikeArchivedItemsView(template, world: world)
        XCTAssertEqual(try model.restore(assignmentRow, family: world.family, context: world.context,
                                         proof: try proof(world)), .restored)
        XCTAssertTrue(assignment.isActive)
        TaskSchedulerService.reconcileAssignments(in: world.context, for: world.family)
        XCTAssertTrue(assignment.isActive, "範本已重新上架：reconcile 不再把它停用")
    }

    /// 1.17.2（P3-6）情況三：成員刪範本（連帶指派），範本有刪除標記，但這台的 vault 已經沒有範本那一份
    /// （過期修剪、或存在別台）。以前照樣叫家長「先復原這個任務」，但那一列已經復原不了 → 改成到「已封存」重新上架。
    func testRestoringAnAssignmentWhoseTemplateVaultIsGonePointsToTheArchivedPage() async throws {
        let (world, template, assignment, service) = try await deletedAssignmentScenario(alsoDeleteTemplate: true)
        let templateEntry = try XCTUnwrap(vault.latestEntry(kind: Tombstone.Kind.template.rawValue,
                                                            entityId: template.id.uuidString, code: code))
        try FileManager.default.removeItem(at: vault.directory(code: code).appendingPathComponent(templateEntry.fileName))
        XCTAssertTrue(world.family.tombstones.contains { $0.id == template.id && $0.kind == "template" },
                      "前置：範本仍有刪除標記（以前這裡會叫家長先復原它）")

        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        let assignmentRow = try XCTUnwrap(model.rows.first { $0.kind == .assignment })
        XCTAssertEqual(assignmentRow.state, .restorable)
        XCTAssertNotEqual(model.rows.first { $0.kind == .template }?.state, .restorable, "前置：範本那一列復原不了")
        XCTAssertThrowsError(try model.restore(assignmentRow, family: world.family, context: world.context,
                                               proof: try proof(world))) { error in
            XCTAssertEqual(error as? RecentDeletionError, .templateArchivedFirst("刷牙"))
        }
        XCTAssertFalse(assignment.isActive)
        XCTAssertTrue(deletionStore.decided(code: code).isEmpty)

        reshelveLikeArchivedItemsView(template, world: world)
        XCTAssertEqual(try model.restore(assignmentRow, family: world.family, context: world.context,
                                         proof: try proof(world)), .restored)
        XCTAssertTrue(assignment.isActive)
        TaskSchedulerService.reconcileAssignments(in: world.context, for: world.family)
        XCTAssertTrue(assignment.isActive)
    }

    /// 1.17.2（P3-6）判斷表（純函式）：啟用 → 放行；只是停用 → 已封存；有標記但 vault 沒有 → 已封存；
    /// 有標記而且 vault 有（沒過期）→ 先復原範本；vault 過期 → 已封存；範本不在這台 → 有標記＋vault 仍先復原範本，
    /// 否則提示先同步（指派的切片不帶範本，直接放行合併會整筆跳過，決定卻記成已復原）。
    func testAssignmentRestoreBlockerOnlyAsksToRestoreTheTemplateWhenItIsRestorable() throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let template = TaskTemplate(family: world.family, title: "刷牙", iconName: "tooth", category: .hygiene, difficulty: .easy)
        world.context.insert(template)
        let assignment = TaskAssignment(template: template, assignedTo: kid, recurrenceRule: .daily)
        world.context.insert(assignment)
        try world.context.save()
        let payload = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        let now = Date()
        func blocker(at time: Date = now) -> RecentDeletionError? {
            RecentDeletionsModel.assignmentRestoreBlocker(ofAssignment: assignment.id, in: payload, family: world.family,
                                                          vault: vault, code: code, now: time)
        }

        XCTAssertNil(blocker(), "範本啟用中：放行")
        template.isActive = false
        XCTAssertEqual(blocker(), .templateArchivedFirst("刷牙"), "只是停用（沒有標記）")
        world.family.appendTombstone(id: template.id, kind: .template, deletedAt: now)
        XCTAssertEqual(blocker(), .templateArchivedFirst("刷牙"), "有標記，但 vault 沒有範本")

        let slice = try XCTUnwrap(VaultPayloadBuilder.slice(payload, kind: .template, entityId: template.id))
        let file = VaultFile(kind: Tombstone.Kind.template.rawValue, entityId: template.id.uuidString, deletedAt: now,
                             title: "刷牙", savedAt: now, device: device, payload: slice)
        XCTAssertNotNil(vault.save(file, code: code))
        XCTAssertEqual(blocker(), .templateDeletedFirst("刷牙"), "有標記而且 vault 有：先復原範本")
        XCTAssertEqual(blocker(at: now.addingTimeInterval(31 * 86_400)), .templateArchivedFirst("刷牙"),
                       "vault 過期（還沒被修剪）：復原不了，改成已封存")

        world.context.delete(template)
        try world.context.save()
        XCTAssertNil((world.family.taskTemplates ?? []).first { $0.id == template.id }, "前置：範本不在這台")
        XCTAssertEqual(blocker(), .templateDeletedFirst("刷牙"), "範本不在這台，但有標記＋vault：復原範本會把它建回來")
        try FileManager.default.removeItem(at: vault.directory(code: code).appendingPathComponent(file.fileName))
        XCTAssertEqual(blocker(), .templateMissing("刷牙"), "範本不在這台、vault 也沒有：先同步")
    }

    /// P3-6 的共同前置：小孩、範本「刷牙」與它的一筆指派（時鐘在過去）；成員刪了那筆指派
    /// （`alsoDeleteTemplate`：照 `TaskManagementView.deleteTemplates` 連範本一起刪）；建立者合併一輪。
    private func deletedAssignmentScenario(
        alsoDeleteTemplate: Bool
    ) async throws -> (World, TaskTemplate, TaskAssignment, CloudKitSyncService) {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
        let template = TaskTemplate(family: world.family, title: "刷牙", iconName: "tooth", category: .hygiene, difficulty: .easy)
        template.updatedAt = canonicalClock
        world.context.insert(template)
        let assignment = TaskAssignment(template: template, assignedTo: kid, recurrenceRule: .daily)
        assignment.updatedAt = canonicalClock
        world.context.insert(assignment)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            if alsoDeleteTemplate {
                clone.isActive = false
                clone.updatedAt = Date()
                family2.appendTombstone(id: clone.id, kind: .template)
            }
            for linked in (clone.assignments ?? []) where linked.isActive {
                linked.isActive = false
                linked.updatedAt = Date()
                family2.appendTombstone(id: linked.id, kind: .assignment)
            }
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let service = makeService(gateway)
        let round1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round1)
        XCTAssertFalse(assignment.isActive, "前置：刪除照舊生效")
        XCTAssertEqual(template.isActive, !alsoDeleteTemplate)
        return (world, template, assignment, service)
    }

    /// `ArchivedItemsView.restore(template:)` 的做法：啟用、碰時鐘、拿掉刪除標記。
    private func reshelveLikeArchivedItemsView(_ template: TaskTemplate, world: World) {
        template.isActive = true
        template.updatedAt = Date()
        world.family.removeTombstone(id: template.id, kind: .template)
        try? world.context.save()
    }

    // MARK: - 2. 小孩：星星只走種子或 restore 事件

    /// 時數 0 → 成員的刪除立即 park → 家長按［刪除］（vault 重寫、暫存留 30 天）→ 在「最近刪除」復原：
    /// 小孩以鏡像的暫存（＝記錄上的 B[X]）當種子重建，outbox **沒有**事件；下一輪 `unexplained=0`、
    /// 發布的星星＝暫存；成員舊記錄上的標記再也殺不掉他。
    func testRestoringADeletedChildSeedsStarsFromTheStashAndRecordsNoEvent() async throws {
        saveTrustedConfig(heldHours: 0)
        let (world, kid, gateway, service) = try await deletedChildScenario()
        let kidId = kid.id

        let round1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round1)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kidId), "時數 0：立即 park")
        try PendingChildDeletionDecision.confirmDelete(kid, family: world.family, context: world.context, deletionStore: deletionStore)
        XCTAssertFalse((world.family.profiles ?? []).contains { $0.id == kidId })
        let round2 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round2)
        let stash = try XCTUnwrap(store.loadMirror(code: code)?.starsWritten[kidId])
        XCTAssertEqual(stash.currentStars, 20)
        XCTAssertEqual(stash.totalStarsEarned, 30)
        XCTAssertNil(service.creatorNewDeletionBanner, "已決定（deleted）的不再提示")

        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        let row = try XCTUnwrap(model.rows.first { $0.entityId == kidId })
        XCTAssertEqual(row.entry.decision, "deleted")
        XCTAssertEqual(row.state, .restorable, "按過［刪除］的 30 天內仍可復原（vault 在這台）")

        let outcome = try model.restore(row, family: world.family, context: world.context, proof: try proof(world))
        XCTAssertEqual(outcome, .restored)
        let restored = try XCTUnwrap((world.family.profiles ?? []).first { $0.id == kidId }, "小孩回到 store，id 不變")
        XCTAssertEqual(restored.name, "小倢")
        XCTAssertEqual(restored.currentStars, 20, "種子＝暫存")
        XCTAssertEqual(restored.totalStarsEarned, 30)
        XCTAssertEqual(restored.starsUpdatedAt, stash.starsValue.starsUpdatedAt, "種子的時鐘，不是 now")
        XCTAssertFalse(world.family.tombstones.contains { $0.id == kidId && $0.kind == "profile" })
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty)
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "有種子 → 不記事件")
        XCTAssertEqual(deletionStore.decided(code: code).last?.decision, .restored)

        let round3 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round3)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("unexplained=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertTrue((world.family.profiles ?? []).contains { $0.id == kidId }, "成員舊標記殺不掉他")
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty, "不再 park")
        let published = try await serverSnapshot(gateway)
        let publishedKid = try XCTUnwrap(published.children.first { $0.id == kidId })
        XCTAssertEqual(publishedKid.currentStars, 20)
        XCTAssertEqual(publishedKid.totalStarsEarned, 30)
        XCTAssertFalse(published.tombstones?.contains { $0.id == kidId } ?? false)
        XCTAssertEqual(restored.currentStars, 20)
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.count, 1)
        XCTAssertEqual(log.first?.decision, "restored")
        XCTAssertNil(service.creatorNewDeletionBanner)
    }

    /// 端對端（6b 驗收 B3）：規格 §5.3／§5.4 全鏈接線後「一顆不差」。
    /// X 有 20／30 → 成員刪除 X（成員記錄帶標記＋一筆 +5／+5 事件）→ park（時數 0）→ 家長確認
    /// ［刪除］→ 發布：X 不在 dataJSON、暫存 20／30 留在 extStarsWritten、+5 事件 held 不進 A、
    /// 不遺失 → 30 天內從 vault 復原（種子＝暫存 20／30）→ 下一輪：held 的事件套用，
    /// **本機與伺服器都是 25／35**。零件各自的測試（暫存續帶、held 不丟、種子＝暫存）原本都綠，
    /// 這一支把「接線後 25」釘住。
    func testHeldEventSurvivesDeletionAndLandsAfterVaultRestore() async throws {
        saveTrustedConfig(heldHours: 0)
        let src = StarEventSource.adjustment()
        let heldEventId = StarEventLedger.eventId(src: src)
        // 事件要指到情境裡的小孩：closure 拿到小孩 id 再組事件放進成員記錄。
        let (world, kid, gateway, service) = try await deletedChildScenario(memberEvents: { kidId in
            [StarEvent.general(src: src, child: kidId, dCur: 5, dTot: 5, ep: self.epoch, by: self.member)]
        })
        let kidId = kid.id

        // 第 1 輪：偵測＋park（時數 0）。事件指到 parked 小孩 → held、不進 A。
        let round1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round1)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kidId))
        let appliedAfterPark = try await serverApplied(gateway)
        XCTAssertFalse(appliedAfterPark.contains(heldEventId), "park 期間事件 held、不進 A")

        // 家長確認［刪除］→ 第 2 輪發布：X 不在 dataJSON、暫存留（vault 30 天內算 parked）、事件仍 held。
        try PendingChildDeletionDecision.confirmDelete(kid, family: world.family, context: world.context, deletionStore: deletionStore)
        let round2 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round2)
        let publishedDeleted = try await serverSnapshot(gateway)
        XCTAssertFalse(publishedDeleted.children.contains { $0.id == kidId }, "刪除已發布")
        XCTAssertTrue(publishedDeleted.tombstones?.contains { $0.id == kidId } ?? false)
        let stashOnRecord = try await serverStarsWritten(gateway)
        XCTAssertEqual(stashOnRecord[kidId]?.currentStars, 20, "暫存留 30 天（P2）")
        XCTAssertEqual(stashOnRecord[kidId]?.totalStarsEarned, 30)
        let appliedAfterDelete = try await serverApplied(gateway)
        XCTAssertFalse(appliedAfterDelete.contains(heldEventId), "刪除後事件仍 held、不遺失（I5）")

        // 30 天內從 vault 復原：種子＝暫存 20／30，不記事件。
        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        let row = try XCTUnwrap(model.rows.first { $0.entityId == kidId })
        XCTAssertEqual(row.entry.decision, "deleted")
        XCTAssertEqual(row.state, .restorable)
        XCTAssertEqual(try model.restore(row, family: world.family, context: world.context, proof: try proof(world)), .restored)
        let restored = try XCTUnwrap((world.family.profiles ?? []).first { $0.id == kidId })
        XCTAssertEqual(restored.currentStars, 20, "復原當下＝種子（事件下一輪才套用）")
        XCTAssertEqual(restored.totalStarsEarned, 30)
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "復原不記事件")

        // 下一輪：小孩回到 canonical、held 的 +5 套用 → 本機與伺服器都是 25／35，一顆不差。
        let round3 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round3)
        XCTAssertEqual(restored.currentStars, 25, "20（暫存）＋ 5（held 事件）＝ 25")
        XCTAssertEqual(restored.totalStarsEarned, 35)
        let published = try await serverSnapshot(gateway)
        let publishedKid = try XCTUnwrap(published.children.first { $0.id == kidId })
        XCTAssertEqual(publishedKid.currentStars, 25)
        XCTAssertEqual(publishedKid.totalStarsEarned, 35)
        XCTAssertFalse(published.tombstones?.contains { $0.id == kidId } ?? false, "標記消失")
        let appliedFinal = try await serverApplied(gateway)
        XCTAssertTrue(appliedFinal.contains(heldEventId), "事件進 A：不會再套用第二次")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("unexplained=0"), true, service.creatorRoundDiagnostic ?? "nil")

        // 再一輪（成員記錄還帶著同一筆事件）：已在 A → 不重複套用，仍是 25／35。
        let round4 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round4)
        XCTAssertEqual(restored.currentStars, 25)
        let publishedAgain = try await serverSnapshot(gateway)
        XCTAssertEqual(publishedAgain.children.first { $0.id == kidId }?.currentStars, 25)
    }

    /// B1（F1 雙算的邊角）：**「這台鏡像沒有暫存」≠「記錄上也沒有」**。另一台建立者裝置可能已把
    /// X 的暫存（20／30）發布上去，而這台從 park 起條件寫入一直失敗、鏡像是舊的——舊行為在這裡以
    /// `restore:` 事件補差額 ＋20／＋30，下一輪 V ＝ B[X]（記錄上的暫存 20）＋ δ ＝ 40／60，同一批
    /// 星星算兩次。新行為：沒有種子一律 `.needsSyncFirst`（什麼都不動）；同步一輪把記錄上的暫存
    /// 續帶回鏡像（parked ∪ vault），再復原就有種子，最終 canonical 仍是 20／30，**不是 40／60**。
    /// 負向對照：改回「無種子記 `restore:` 事件」的舊行為，最後一段的 20／30 斷言必紅（會變 40／60）。
    func testRestoreWithoutAStashNeedsASyncFirstAndNeverDoubleCounts() async throws {
        saveTrustedConfig(heldHours: 0)
        let (world, kid, gateway, service) = try await deletedChildScenario()
        let kidId = kid.id
        let synced1 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced1)
        try PendingChildDeletionDecision.confirmDelete(kid, family: world.family, context: world.context, deletionStore: deletionStore)
        let synced2 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced2)

        // B1 的事故：這台鏡像沒有 X 的暫存，但**記錄上的 extStarsWritten 還有**（＝另一台建立者
        // 裝置發布的暫存；這台的鏡像因為條件寫入一直失敗而停在舊版）。
        store.clear(code: code)
        XCTAssertNil(store.loadMirror(code: code))
        let stashOnRecord = try await serverStarsWritten(gateway)
        XCTAssertEqual(stashOnRecord[kidId]?.currentStars, 20, "前置：記錄上的暫存還在")

        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        let row = try XCTUnwrap(model.rows.first { $0.entityId == kidId })
        XCTAssertEqual(row.state, .restorable)
        XCTAssertThrowsError(try model.restore(row, family: world.family, context: world.context, proof: try proof(world))) { error in
            XCTAssertEqual(error as? RecentDeletionError, .needsSyncFirst, "沒有種子 → 先同步，不走事件")
        }
        XCTAssertFalse((world.family.profiles ?? []).contains { $0.id == kidId }, "整個復原不做")
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "**沒有** `restore:` 事件（B1：事件會雙算）")
        XCTAssertFalse(deletionStore.decided(code: code).contains { $0.decision == .restored }, "不記決定")

        // 「先完成一次同步」：X 在 vault 30 天內仍算 parked，記錄上的暫存被續帶回這台的鏡像。
        let synced3 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced3)
        let stash = try XCTUnwrap(store.loadMirror(code: code)?.starsWritten[kidId], "同步一輪 → 鏡像有種子了")
        XCTAssertEqual(stash.currentStars, 20)
        XCTAssertEqual(stash.totalStarsEarned, 30)

        // 再復原：種子＝暫存，一顆不差；下一輪 canonical 仍是 20／30——不是 40／60（雙算釘死）。
        model.reload(published: service.creatorDeletionLog)
        let rowAfterSync = try XCTUnwrap(model.rows.first { $0.entityId == kidId })
        XCTAssertEqual(try model.restore(rowAfterSync, family: world.family, context: world.context, proof: try proof(world)), .restored)
        let restored = try XCTUnwrap((world.family.profiles ?? []).first { $0.id == kidId })
        XCTAssertEqual(restored.currentStars, 20, "種子＝暫存")
        XCTAssertEqual(restored.totalStarsEarned, 30)
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "復原自始至終不記事件")

        let round4 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(round4)
        XCTAssertEqual(restored.currentStars, 20, "不是 40：暫存沒有被事件再加一次")
        XCTAssertEqual(restored.totalStarsEarned, 30, "不是 60")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("unexplained=0"), true, service.creatorRoundDiagnostic ?? "nil")
        let published = try await serverSnapshot(gateway)
        let publishedKid = try XCTUnwrap(published.children.first { $0.id == kidId })
        XCTAssertEqual(publishedKid.currentStars, 20)
        XCTAssertEqual(publishedKid.totalStarsEarned, 30)
    }

    /// 原始碼比對：復原只透過合併引擎（種子）動星星——不直接寫值、也**不記任何星星事件**
    /// （B1：無種子的差額事件會和別台發布的暫存相加、雙算）；`ParentPINProof` 只在 PIN 閘門鑄造。
    func testRestoreNeverWritesStarsDirectly() throws {
        let file = try source("KidHabitTracker/Services/FamilyCloud/RecentDeletions.swift")
        let code = file.split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        for forbidden in ["currentStars +=", "currentStars -=", "totalStarsEarned +=", "totalStarsEarned -=",
                          ".currentStars =", ".totalStarsEarned =", ".starsUpdatedAt =", "starsUpdatedAt: Date()",
                          "ServerBaseline(", "saveFamilyRecord",
                          "StarEventRecorder", "StarEventSource.vaultRestore(", "StarEventOutbox"] {
            XCTAssertFalse(code.contains(forbidden), "復原不能直接寫星星、不能記事件：\(forbidden)")
        }
        for required in ["mergeRemoteChain(", "loadMirror(code:", "starsWritten[id]",
                         "RecentDeletionError.needsSyncFirst"] {
            XCTAssertTrue(code.contains(required), "復原要接上 \(required)")
        }
        let restore = try section(from: "func restore(_ row: RecentDeletionRow", in: file)
        let seedAt = try XCTUnwrap(restore.range(of: "loadMirror(code: code)?.starsWritten[id]")).lowerBound
        let mergeAt = try XCTUnwrap(restore.range(of: "mergeRemoteChain(")).lowerBound
        let saveAt = try XCTUnwrap(restore.range(of: "try context.save()")).lowerBound
        let decideAt = try XCTUnwrap(restore.range(of: "title: row.entry.title ?? file.title")).lowerBound
        XCTAssertLessThan(seedAt, mergeAt, "先拿種子（沒有就 needsSyncFirst），才進合併")
        XCTAssertLessThan(mergeAt, saveAt)
        XCTAssertLessThan(saveAt, decideAt, "存檔成功才記決定")
        // 憑證只在 PIN 閘門鑄造：`ParentPINProof` 的 init 是 private（FamilyRoster.swift 只宣告 `verify`），
        // 產品碼裡呼叫 `ParentPINProof.verify(` 的只有 `ParentPINGateSheet`。
        let root = repoRoot()
        let product = root.appendingPathComponent("KidHabitTracker")
        var minters: [String] = []
        if let files = FileManager.default.enumerator(at: product, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension == "swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8), text.contains("ParentPINProof.verify(") else { continue }
                minters.append(url.lastPathComponent)
            }
        }
        XCTAssertEqual(Set(minters), ["ParentPINGateSheet.swift"], "只有 PIN 閘門能鑄造憑證：\(minters)")
        let roster = try source("KidHabitTracker/Services/FamilyCloud/FamilyRoster.swift")
        XCTAssertTrue(roster.contains("private init(verifiedAt: Date)"), "憑證的 init 仍是 private")
    }

    // MARK: - 3. 橫幅：已決定的不再提示、同一筆只顯示一次

    func testBannerShowsOnceUntilDismissedAndNeverForDecidedEntries() async throws {
        let now = Date()
        let fresh = DeletionLogEntry(kind: "template", entityId: UUID().uuidString, deletedAt: now.addingTimeInterval(-60),
                                     title: "刷牙", byMemberId: member, byLabel: "媽媽的 iPhone")
        let kept = DeletionLogEntry(kind: "profile", entityId: UUID().uuidString, deletedAt: now.addingTimeInterval(-120),
                                    title: "小倢", byMemberId: member, byLabel: "媽媽的 iPhone", decision: "kept")
        let mine = DeletionLogEntry(kind: "profile", entityId: UUID().uuidString, deletedAt: now.addingTimeInterval(-30),
                                    title: "沛沛", decision: "deleted")
        let clamped = DeletionLogEntry(kind: DeletionLogEntry.starsClampedKind, entityId: UUID().uuidString,
                                       deletedAt: now, byMemberId: member)
        let old = DeletionLogEntry(kind: "reward", entityId: UUID().uuidString, deletedAt: now.addingTimeInterval(-31 * 86_400),
                                   byMemberId: member, byLabel: "媽媽的 iPhone")
        let banner = try XCTUnwrap(DeletionBanner.build(log: [fresh, kept, mine, clamped, old], seen: [], now: now))
        XCTAssertEqual(banner.count, 1, "已決定的、沒有成員的、starsClamped、超過 30 天的都不算")
        XCTAssertEqual(banner.byLabel, "媽媽的 iPhone")
        XCTAssertEqual(banner.keys, [fresh.key])
        XCTAssertNil(DeletionBanner.build(log: [fresh], seen: [CreatorDeletionStore.bannerKey(fresh.key)], now: now), "看過的不再顯示")
        XCTAssertNil(DeletionBanner.build(log: [], seen: [], now: now))

        // 兩位成員各刪一筆：最新的那一組先；關閉後另一組才出現。
        let other = DeletionLogEntry(kind: "reward", entityId: UUID().uuidString, deletedAt: now.addingTimeInterval(-10),
                                     title: "看卡通", byMemberId: "_member_C", byLabel: "爸爸的 iPad")
        let first = try XCTUnwrap(DeletionBanner.build(log: [fresh, other], seen: [], now: now))
        XCTAssertEqual(first.byLabel, "爸爸的 iPad")
        let second = try XCTUnwrap(DeletionBanner.build(log: [fresh, other], seen: Set(first.keys.map(CreatorDeletionStore.bannerKey)), now: now))
        XCTAssertEqual(second.byLabel, "媽媽的 iPhone")

        // 路線級：合併到成員的刪除 → 橫幅一次；關閉 → 之後每一輪都不再出現；復原（已決定）也不出現。
        let world = try makeWorld()
        let template = TaskTemplate(family: world.family, title: "刷牙", iconName: "tooth", category: .hygiene, difficulty: .easy)
        template.updatedAt = canonicalClock
        world.context.insert(template)
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, label: "媽媽的 iPhone")])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let clone = try XCTUnwrap(family2.taskTemplates?.first { $0.id == template.id })
            clone.isActive = false
            clone.updatedAt = Date()
            family2.appendTombstone(id: clone.id, kind: .template)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, tag: "tag-1"))
        let service = makeService(gateway)
        XCTAssertNil(service.creatorNewDeletionBanner)
        let synced3 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced3)
        let shown = try XCTUnwrap(service.creatorNewDeletionBanner, "合併到成員發起的新刪除 → 橫幅")
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown.byLabel, "媽媽的 iPhone")
        let synced4 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced4)
        XCTAssertNotNil(service.creatorNewDeletionBanner, "還沒關閉、還沒決定 → 每輪重算仍在（同一筆）")
        service.dismissNewDeletionBanner()
        XCTAssertNil(service.creatorNewDeletionBanner)
        XCTAssertEqual(deletionStore.seenBanners(code: code), [CreatorDeletionStore.bannerKey(shown.keys[0])])
        let synced5 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced5)
        XCTAssertNil(service.creatorNewDeletionBanner, "看過的不隨每輪重算重現")

        // 復原之後（已決定）：就算 seenBanners 被清掉，也不再提示。
        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        let row = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(try model.restore(row, family: world.family, context: world.context, proof: try proof(world)), .restored)
        let synced6 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced6)
        let log = try await serverDeletionLog(gateway)
        XCTAssertEqual(log.first?.decision, "restored")
        XCTAssertNil(DeletionBanner.build(log: log, seen: [], now: Date()), "已決定過的不再顯示")
    }

    // MARK: - 4. vault 不在這台 → 反灰

    func testRowIsGreyedOutWhenTheVaultLivesOnAnotherDevice() async throws {
        let now = Date()
        let localName = DeletionVault.fileName(kind: "template", entityId: UUID().uuidString, deletedAt: now.addingTimeInterval(-60))
        let entryHere = DeletionVault.entry(fromFileName: localName)!
        func entry(_ kind: String, hoursAgo: Double, vaultRef: String?, decision: String? = nil,
                   entityId: String = UUID().uuidString) -> DeletionLogEntry {
            DeletionLogEntry(kind: kind, entityId: entityId, deletedAt: now.addingTimeInterval(-hoursAgo * 3_600),
                             title: "x", byMemberId: member, byLabel: "媽媽的 iPhone", vaultRef: vaultRef, decision: decision)
        }
        let onOther = entry("template", hoursAgo: 1, vaultRef: DeletionVault.ref(device: "Austin-iPad", fileName: "a.json"))
        let noRef = entry("reward", hoursAgo: 2, vaultRef: nil)
        let hereButPruned = entry("reward", hoursAgo: 3, vaultRef: DeletionVault.ref(device: device, fileName: "gone.json"))
        let here = DeletionLogEntry(kind: entryHere.kind, entityId: entryHere.entityId, deletedAt: entryHere.deletedAt,
                                    title: "刷牙", byMemberId: member, byLabel: "媽媽的 iPhone",
                                    vaultRef: DeletionVault.ref(device: device, fileName: localName))
        let expired = entry("level", hoursAgo: 31 * 24, vaultRef: DeletionVault.ref(device: device, fileName: localName))
        let keptChild = entry("profile", hoursAgo: 4, vaultRef: DeletionVault.ref(device: device, fileName: localName), decision: "kept")
        let deletedChild = DeletionLogEntry(kind: "profile", entityId: entryHere.entityId, deletedAt: entryHere.deletedAt,
                                            title: "小倢", byMemberId: member,
                                            vaultRef: DeletionVault.ref(device: device, fileName: localName), decision: "deleted")
        let heldId = UUID()
        let heldEntry = entry("profile", hoursAgo: 5, vaultRef: nil, entityId: heldId.uuidString)
        let held = HeldTombstone(childId: heldId, tombstoneAt: heldEntry.deletedAt, heldUntil: now.addingTimeInterval(19 * 3_600))
        let parkedId = UUID()
        let parkedEntry = entry("profile", hoursAgo: 6, vaultRef: nil, entityId: parkedId.uuidString)

        let rows = RecentDeletionRows.build(RecentDeletionRows.Input(
            published: [onOther, noRef, hereButPruned, here, expired, keptChild, deletedChild, heldEntry, parkedEntry],
            held: [held], vaultEntries: [entryHere], parked: [parkedId], device: device, now: now))
        func state(_ entry: DeletionLogEntry) -> RecentDeletionState? { rows.first { $0.entry.key == entry.key }?.state }
        // PR7 B5-1：別台的 vault 不再顯示識別碼——顯示名只從 `vaultDeviceName` 來（這幾筆沒有 → nil）。
        XCTAssertEqual(state(onOther), .onAnotherDevice(name: nil), "vault 在別台 → 反灰＋『另一台家長裝置』")
        XCTAssertEqual(state(noRef), .unavailable)
        XCTAssertEqual(state(hereButPruned), .unavailable)
        XCTAssertEqual(state(here), .restorable)
        XCTAssertEqual(state(expired), .expired)
        XCTAssertEqual(state(keptChild), .decided(.kept, keptChild.deletedAt))
        XCTAssertEqual(state(deletedChild), .restorable, "按過［刪除］的仍可復原")
        XCTAssertEqual(state(heldEntry), .held(held))
        XCTAssertEqual(state(parkedEntry), .awaiting)
        let ordered: [DeletionKey] = rows.map { $0.entry.key }
        let expected: [DeletionKey] = rows.sorted { $0.deletedAt > $1.deletedAt }.map { $0.entry.key }
        XCTAssertEqual(ordered, expected, "由新到舊")
        XCTAssertTrue(rows.first { $0.entry.key == onOther.key }!.isDimmed)
        XCTAssertFalse(rows.first { $0.entry.key == here.key }!.isDimmed)

        // 模型：反灰的列按下去不做事、不寫決定。
        let world = try makeWorld()
        let model = RecentDeletionsModel(code: code, deletionStore: deletionStore, device: device)
        XCTAssertThrowsError(try model.restore(RecentDeletionRow(entry: onOther, state: .onAnotherDevice(name: nil)),
                                               family: world.family, context: world.context, proof: try proof(world))) { error in
            XCTAssertEqual(error as? RecentDeletionError, .vaultOnAnotherDevice(device: nil))
        }
        // 就算列被硬標成 restorable，vault 讀不到（別台的 ref）也一樣擋住（訊息不含識別碼）。
        XCTAssertThrowsError(try model.restore(RecentDeletionRow(entry: onOther, state: .restorable),
                                               family: world.family, context: world.context, proof: try proof(world))) { error in
            XCTAssertEqual(error as? RecentDeletionError, .vaultOnAnotherDevice(device: nil))
        }
        XCTAssertTrue(deletionStore.decided(code: code).isEmpty)
        XCTAssertFalse(deletionStore.exists(code: code), "沒碰檔案")
        XCTAssertEqual((world.family.profiles ?? []).count, 1)

        // 冷啟動、紀錄還沒讀到：vault 才有的檔案也列出來（可復原）。
        let file = VaultFile(kind: "template", entityId: UUID().uuidString, deletedAt: now.addingTimeInterval(-90),
                             title: "刷牙", byMemberId: member, byLabel: "媽媽的 iPhone", savedAt: now, device: device,
                             payload: VaultPayloadBuilder.shell(FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])))
        XCTAssertNotNil(vault.save(file, code: code))
        model.reload(published: [])
        XCTAssertEqual(model.rows.count, 1)
        XCTAssertEqual(model.rows.first?.state, .restorable)
        XCTAssertEqual(model.rows.first?.entry.vaultRef, DeletionVault.ref(device: device, fileName: file.fileName))
    }

    // MARK: - 5. 同名小孩（P4）

    func testRestoreRefusesWhenAChildWithTheSameNameExists() async throws {
        saveTrustedConfig(heldHours: 0)
        let (world, kid, gateway, service) = try await deletedChildScenario()
        let kidId = kid.id
        let synced7 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced7)
        try PendingChildDeletionDecision.confirmDelete(kid, family: world.family, context: world.context, deletionStore: deletionStore)
        let synced8 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced8)

        let twin = UserProfile(family: world.family, name: "小倢", role: .child, avatarName: "figure.child")
        world.context.insert(twin)
        try world.context.save()
        let before = (world.family.profiles ?? []).map(\.id)

        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        let row = try XCTUnwrap(model.rows.first { $0.entityId == kidId })
        XCTAssertThrowsError(try model.restore(row, family: world.family, context: world.context, proof: try proof(world))) { error in
            XCTAssertEqual(error as? RecentDeletionError, .sameNameChild("小倢"))
        }
        XCTAssertEqual((world.family.profiles ?? []).map(\.id), before, "store 一列都沒變")
        XCTAssertEqual(twin.id, twin.id)
        XCTAssertFalse(deletionStore.decided(code: code).contains { $0.decision == .restored })
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty)

        // 改名之後：復原成功、多一位小孩、id ＝ vault 的 id、同名的那位沒被認領。
        twin.name = "小倢二號"
        try world.context.save()
        XCTAssertEqual(try model.restore(row, family: world.family, context: world.context, proof: try proof(world)), .restored)
        XCTAssertEqual((world.family.profiles ?? []).count, before.count + 1)
        XCTAssertTrue((world.family.profiles ?? []).contains { $0.id == kidId && $0.name == "小倢" })
        XCTAssertTrue((world.family.profiles ?? []).contains { $0.id == twin.id && $0.name == "小倢二號" })
        _ = gateway
    }

    // MARK: - 6. 撤銷

    func testRevokeThroughTheModelNeedsAHeldRow() async throws {
        let (world, kid, gateway, service) = try await deletedChildScenario()
        let synced9 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced9)
        XCTAssertEqual(deletionStore.held(code: code).map(\.childId), [kid.id], "預設 24 小時 → 延遲")
        let model = service.makeRecentDeletionsModel(code: code)
        model.reload(published: service.creatorDeletionLog)
        let row = try XCTUnwrap(model.rows.first { $0.entityId == kid.id })
        guard case .held(let held) = row.state else { return XCTFail("延遲中的列：\(row.state)") }
        XCTAssertEqual(held.childId, kid.id)
        XCTAssertGreaterThan(held.heldUntil, Date())
        XCTAssertFalse(row.isDimmed)
        XCTAssertThrowsError(try model.restore(row, family: world.family, context: world.context, proof: try proof(world))) { error in
            XCTAssertEqual(error as? RecentDeletionError, .notRestorable, "延遲中的列不能［復原］，只能［撤銷］")
        }

        XCTAssertTrue(try model.revoke(row, family: world.family, context: world.context, proof: try proof(world)))
        XCTAssertTrue(deletionStore.held(code: code).isEmpty)
        XCTAssertEqual(deletionStore.decided(code: code).first?.decision, .revoked)
        XCTAssertGreaterThan(kid.updatedAt, held.tombstoneAt)
        model.reload(published: service.creatorDeletionLog)
        let after = try XCTUnwrap(model.rows.first { $0.entityId == kid.id })
        XCTAssertEqual(after.state, .decided(.revoked, try XCTUnwrap(deletionStore.decided(code: code).first?.decidedAt)))
        XCTAssertTrue(after.isDimmed)
        XCTAssertThrowsError(try model.revoke(after, family: world.family, context: world.context, proof: try proof(world))) { error in
            XCTAssertEqual(error as? RecentDeletionError, .notHeld)
        }

        let synced10 = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(synced10)
        let heldOnRecord = try await serverHeld(gateway)
        XCTAssertTrue(heldOnRecord.isEmpty)
        let logAfterRevoke = try await serverDeletionLog(gateway)
        XCTAssertEqual(logAfterRevoke.first?.decision, "revoked")
        XCTAssertTrue((world.family.profiles ?? []).contains { $0.id == kid.id })
    }

    // MARK: - 測試世界

    private struct World {
        let container: ModelContainer
        let context: ModelContext
        let family: Family
        let profiles: [UserProfile]
    }

    private func makeWorld(withChild: Bool = true) throws -> World {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        var profiles: [UserProfile] = []
        if withChild {
            let child = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
            context.insert(child)
            profiles = [child]
        }
        try context.save()
        return World(container: container, context: context, family: family, profiles: profiles)
    }

    /// 家長 PIN 憑證：只有 `ParentPINProof.verify` 通過才拿得到（測試家庭的 PIN 是 0000）。
    private func proof(_ world: World) throws -> ParentPINProof {
        try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
    }

    private func makeService(_ gateway: FakeFamilyCloudGateway) -> CloudKitSyncService {
        CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store, deletionStore: deletionStore)
    }

    /// 共同前置：小孩 20／30、時鐘在過去；成員剛刪了他（標記＝現在）。
    /// `memberEvents`：成員記錄額外帶的事件（closure 拿到小孩 id），端對端測試用。
    private func deletedChildScenario(
        memberEvents: ((UUID) -> [StarEvent])? = nil
    ) async throws -> (World, UserProfile, FakeFamilyCloudGateway, CloudKitSyncService) {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.starsUpdatedAt = canonicalClock
        kid.currentStars = 20
        kid.totalStarsEarned = 30
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, label: "媽媽的 iPhone")])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, context2 in
            let clone = try XCTUnwrap((family2.profiles ?? []).first { $0.id == kid.id })
            family2.appendTombstone(id: clone.id, kind: .profile)
            context2.delete(clone)
        }
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, events: memberEvents?(kid.id) ?? [], tag: "tag-1"))
        return (world, kid, gateway, makeService(gateway))
    }

    private func snapshotFields(of world: World) throws -> [String: FamilyFieldValue] {
        let snapshot = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        return [
            "familyCode": .string(code),
            "dataJSON": .data(try JSONEncoder.snapshotEncoder.encode(snapshot)),
            "updatedAt": .date(canonicalClock),
            "deviceName": .string("_seeded_device")
        ]
    }

    private func seedCreatorFamily(_ gateway: FakeFamilyCloudGateway,
                                   world: World,
                                   roster members: [FamilyRosterPayload.Member] = []) async {
        var fields = (try? snapshotFields(of: world)) ?? [:]
        let data = fields["dataJSON"]?.dataValue ?? Data()
        let exported = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: 1, decidedAt: canonicalClock)
        extras.epoch = epoch
        extras.roster = FamilyRosterPayload(members: members)
        extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: data)
        extras.starsWritten = CreatorPublishPlanner.starsWritten(of: exported)
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: me)
    }

    private func rosterMember(_ memberId: String, label: String? = nil) -> FamilyRosterPayload.Member {
        FamilyRosterPayload.Member(memberId: memberId, recordName: "family-\(code)-m-\(memberId)", label: label,
                                   status: MemberRosterStatus.active, firstSeenAt: canonicalClock)
    }

    private func memberRecord(snapshot: FamilySnapshotData? = nil, events: [StarEvent] = [],
                              tag: String = "tag-1", modificationDate: Date? = nil) -> MemberRecordDTO {
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = member
        record.memberId = member
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.schemaV = MemberRecordPlanner.schemaVersion
        record.dataJSON = snapshot.flatMap { try? MemberSnapshotCodec.payload($0) }
        record.starEventsJSON = events.isEmpty ? nil : StarEvent.encodeList(events, encoder: MemberRecordCoder.encoder)
        record.recordChangeTag = tag
        record.modificationDate = modificationDate ?? Date()
        record.updatedAt = modificationDate ?? Date()
        return record
    }

    private func memberWorldSnapshot(cloning world: World,
                                     mutate: (Family, ModelContext) throws -> Void) throws -> FamilySnapshotData {
        let world2 = try makeWorld(withChild: false)
        let creatorSnapshot = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        try SnapshotMergeService.mergeRemote(creatorSnapshot, into: world2.family, context: world2.context)
        try mutate(world2.family, world2.context)
        try world2.context.save()
        return FamilySnapshotData(from: world2.family, profiles: world2.family.profiles ?? [], hiddenChildIds: [])
            .strippingTravelShare()
    }

    /// 驗證通過、新鮮、和記錄上的 extSyncState 一致（on、generation 1）的 AppConfig，只換延遲時數。
    private func saveTrustedConfig(heldHours: Int64?) {
        AppConfigCache(
            config: AppConfigDTO(memberSyncEnabled: true, generation: 1, minBuild: 0,
                                 heldChildDeletionHours: heldHours, note: nil, updatedAt: Date(),
                                 creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                                 lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName),
            verdict: AppConfigSwitch.Verdict.trusted.storageValue, fetchedAt: Date(),
            lastKnownMinBuild: 0, lastKnownGeneration: 1
        ).save(to: .standard)
    }

    // MARK: - 讀伺服器上的結果

    private func serverSnapshot(_ gateway: FakeFamilyCloudGateway) async throws -> FamilySnapshotData {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        return try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
    }

    private func serverDeletionLog(_ gateway: FakeFamilyCloudGateway) async throws -> [DeletionLogEntry] {
        let fields = await gateway.fields(of: familyName)
        guard let data = fields[FamilyRecordExtras.Key.deletionLog]?.dataValue else { return [] }
        return try JSONDecoder.snapshotDecoder.decode([DeletionLogEntry].self, from: data)
    }

    private func serverHeld(_ gateway: FakeFamilyCloudGateway) async throws -> [HeldTombstone] {
        let fields = await gateway.fields(of: familyName)
        guard let data = fields[FamilyRecordExtras.Key.heldTombstones]?.dataValue else { return [] }
        return try JSONDecoder.snapshotDecoder.decode([HeldTombstone].self, from: data)
    }

    /// 記錄上的 `extStarsWritten`（§4.7；也是 parked 小孩的基準暫存，設計 §5.5）。
    private func serverStarsWritten(_ gateway: FakeFamilyCloudGateway) async throws -> [UUID: StarsWrittenEntry] {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields[FamilyRecordExtras.Key.starsWritten]?.dataValue)
        let byString = try JSONDecoder.snapshotDecoder.decode([String: StarsWrittenEntry].self, from: data)
        return Dictionary(uniqueKeysWithValues: byString.compactMap { key, entry in UUID(uuidString: key).map { ($0, entry) } })
    }

    private func serverApplied(_ gateway: FakeFamilyCloudGateway) async throws -> AppliedStarEventSet {
        let fields = await gateway.fields(of: familyName)
        return AppliedStarEventSet.unpack(fields[FamilyRecordExtras.Key.appliedStarEvents]?.dataValue)
    }

    // MARK: - 原始碼比對輔助

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relativePath: String) throws -> String {
        guard let text = try? String(contentsOf: repoRoot().appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    private func section(from marker: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: marker), marker)
        let rest = text[start.upperBound...]
        let ends = ["\n    private func ", "\n    static func ", "\n    func ", "\n    private enum ",
                    "\n    private var ", "\n    private struct ", "\n    private static var ",
                    "\n    private static func ", "\n    @discardableResult\n", "\n    // MARK: ", "\n    #if DEBUG\n"]
            .compactMap { rest.range(of: $0)?.lowerBound }
        return String(rest[..<(ends.min() ?? rest.endIndex)])
    }
}
