import XCTest
import SwiftData
@testable import KidHabitTracker

/// WP2「合併語意」（FAMILY_DELETE_1.16_SPEC §十五）：
///
/// 1. 退回不會被同步蓋回（稽核 snapshot A7）：submitted 對上「同一次提交」的裁決時裁決贏，
///    重新提交時 submitted 贏；核准／部分完成照 rank。整段以 JSON 來回模擬雲端（快照只到秒）。
/// 2. 另一台傳來的小孩刪除改兩段式（snapshot A3／destructive A5／mirror A6）：判刪看整個活動
///    時鐘（成長、約定、兌換、交任務與審核、這台的日記）；merge 判刪的小孩不刪、放進
///    PendingChildDeletions（隱藏、不上傳），家長決定刪除或保留；別台保留／復活時自動收掉。
/// 3. 鏡射匯入中 assignment.template 為 nil（destructive A15／mirror A7）：reconcile 不停用、
///    不改時鐘；合併不把另一邊的範本參照 LWW 掉；重複的預設等級收斂。
/// 4. 同一秒「停用＋寫標記」（snapshot A15）；fetch 之後合併前再確認家庭還在（snapshot A13）。
///
/// 不碰真 CloudKit：純函式直接測，store 用 in-memory（cloudKitDatabase: .none），
/// UserDefaults 用獨立 suite。
@MainActor
final class MergeSemanticsTests: XCTestCase {

    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName: String!

    override func setUpWithError() throws {
        suiteName = "MergeSemanticsTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    /// 整秒起算、一小時前（在 180 天標記保留期內）；測試自己加小數秒。
    private let base = Date(timeIntervalSinceReferenceDate: (Date().timeIntervalSinceReferenceDate - 3600).rounded(.down))

    // MARK: Fixtures

    private func makeSnap(
        children: [FamilySnapshotData.ChildSnap] = [],
        tombstones: [FamilySnapshotData.TombstoneSnap]? = nil,
        instances: [FamilySnapshotData.InstanceSnap]? = nil,
        redemptions: [FamilySnapshotData.RedemptionSnap]? = nil,
        penalties: [FamilySnapshotData.PenaltySnap]? = nil
    ) -> FamilySnapshotData {
        FamilySnapshotData(
            version: 4, exportedAt: Date(), familyName: "測試家庭",
            levelDefinitions: [], taskTemplates: [], rewards: [],
            children: children, tombstones: tombstones, instances: instances,
            redemptions: redemptions, achievements: nil, penalties: penalties,
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil,
            travelShareGeneration: nil, travelOwnerRecordName: nil
        )
    }

    private func copy(
        _ s: FamilySnapshotData,
        children: [FamilySnapshotData.ChildSnap]? = nil,
        tombstones: [FamilySnapshotData.TombstoneSnap]? = nil
    ) -> FamilySnapshotData {
        FamilySnapshotData(
            version: s.version, exportedAt: s.exportedAt, familyName: s.familyName,
            levelDefinitions: s.levelDefinitions, taskTemplates: s.taskTemplates, rewards: s.rewards,
            children: children ?? s.children, tombstones: tombstones ?? s.tombstones,
            instances: s.instances, redemptions: s.redemptions, achievements: s.achievements,
            penalties: s.penalties, penaltyCapEnabled: s.penaltyCapEnabled, penaltyCap: s.penaltyCap,
            penaltySettingsUpdatedAt: s.penaltySettingsUpdatedAt,
            travelShareURL: s.travelShareURL, travelShareUpdatedAt: s.travelShareUpdatedAt,
            travelShareGeneration: s.travelShareGeneration, travelOwnerRecordName: s.travelOwnerRecordName
        )
    }

    /// 經過「雲端」：快照 JSON 來回一次（日期只到秒）。
    private func cloud(_ s: FamilySnapshotData) throws -> FamilySnapshotData {
        try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: JSONEncoder.snapshotEncoder.encode(s))
    }

    private func inst(
        _ id: UUID, assignment: UUID?, _ status: String,
        submittedAt: Date?, reviewedAt: Date? = nil, updatedAt: Date?,
        isMakeup: Bool? = nil, childId: UUID? = nil, reason: String? = nil
    ) -> FamilySnapshotData.InstanceSnap {
        .init(id: id, assignmentId: assignment, date: base.startOfDay, status: status,
              pointsAwarded: 0, submittedAt: submittedAt, reviewedAt: reviewedAt, updatedAt: updatedAt,
              isMakeup: isMakeup, makeupTitle: isMakeup == true ? "補救" : nil,
              makeupPointValue: isMakeup == true ? 2 : nil, childId: childId,
              rejectionReason: reason)
    }

    private func child(
        _ id: UUID, _ name: String, updatedAt: Date?,
        assignments: [FamilySnapshotData.AssignmentSnap] = [],
        growth: [FamilySnapshotData.GrowthSnap]? = nil
    ) -> FamilySnapshotData.ChildSnap {
        .init(id: id, name: name, avatarName: "figure.child", currentStars: 3,
              totalStarsEarned: 10, currentStreak: 0, longestStreak: 0,
              assignments: assignments, updatedAt: updatedAt, streakUpdatedAt: nil,
              starsUpdatedAt: nil, lastCompletedDate: nil, lastDailyBonusDate: nil,
              lastDailyBonusAmount: nil, bonusHistory: nil, birthDate: nil,
              gender: nil, growthRecords: growth)
    }

    private func assignment(
        _ id: UUID, templateId: UUID?, title: String, updatedAt: Date?, isActive: Bool = true
    ) -> FamilySnapshotData.AssignmentSnap {
        .init(id: id, templateId: templateId, templateTitle: title,
              recurrenceRule: "daily", isActive: isActive, updatedAt: updatedAt)
    }

    private func profileTomb(_ id: UUID, at date: Date) -> FamilySnapshotData.TombstoneSnap {
        .init(id: id, kind: Tombstone.Kind.profile.rawValue, deletedAt: date)
    }

    // MARK: - 1. 退回不會被同步蓋回（snapshot A7）

    /// 重現稽核的完整流程：小孩交任務 → 同步 → 家長退回 → 同步 → 小孩那台同步，
    /// 結果都是 rejected；之後小孩重做再交，家長那台舊的 rejected 不會蓋掉重交。
    func testRejectionSurvivesSyncAndAResubmissionStillWins() throws {
        let iid = UUID(), aid = UUID()
        let submitAt = base.addingTimeInterval(0.75)          // 小孩那台（完整精度）
        let childDevice = makeSnap(instances: [inst(iid, assignment: aid, "submitted",
                                                    submittedAt: submitAt, updatedAt: submitAt)])
        var server = try cloud(childDevice)

        // 家長那台抓到提交（apply 寫進本機的是雲端那份：只到秒），按「退回」。
        let fetched = try XCTUnwrap(SnapshotMergeService.merge(local: makeSnap(), remote: server).merged.instances?.first)
        let rejectAt = base.addingTimeInterval(95.4)
        let parentDevice = makeSnap(instances: [inst(iid, assignment: aid, "rejected",
                                                     submittedAt: fetched.submittedAt, reviewedAt: rejectAt,
                                                     updatedAt: rejectAt, reason: "後面的牙齒還沒刷到")])
        // 退回觸發的同步：抓回雲端的 submitted 再合併——以前這裡判 submitted 贏。
        let parentSync = SnapshotMergeService.merge(local: parentDevice, remote: server)
        XCTAssertEqual(parentSync.merged.instances?.first?.status, "rejected")
        server = try cloud(parentSync.merged)

        // 小孩那台（手上仍是完整精度的 submitted）同步。
        let childSync = SnapshotMergeService.merge(local: childDevice, remote: server)
        XCTAssertEqual(childSync.merged.instances?.first?.status, "rejected")
        XCTAssertEqual(childSync.merged.instances?.first?.rejectionReason, "後面的牙齒還沒刷到", "退回原因跟著到小孩那台")
        XCTAssertEqual(childSync.merged.instances?.first?.reviewedAt.map(SnapshotMergeService.wholeSeconds),
                       SnapshotMergeService.wholeSeconds(rejectAt))

        // 小孩重做再交（TodayView：submittedAt／updatedAt 更新，reviewedAt 保留）。
        let resubmitAt = base.addingTimeInterval(700.2)
        let childResubmit = makeSnap(instances: [inst(iid, assignment: aid, "submitted",
                                                      submittedAt: resubmitAt, reviewedAt: rejectAt,
                                                      updatedAt: resubmitAt)])
        server = try cloud(SnapshotMergeService.merge(local: childResubmit, remote: server).merged)
        XCTAssertEqual(server.instances?.first?.status, "submitted")
        // 家長那台還拿著舊的 rejected：重交贏。
        XCTAssertEqual(SnapshotMergeService.merge(local: parentDevice, remote: server).merged.instances?.first?.status,
                       "submitted")
    }

    /// 小孩那台的 store：退回與原因套用到本機；重交後原因清掉；舊版寫的 rejected（沒有這個 key）不動本機的原因。
    func testRejectionAndItsReasonLandInTheStore() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        let template = TaskTemplate(family: home.family, title: "刷牙", iconName: "circle",
                                    category: .hygiene, difficulty: .easy)
        context.insert(template)
        let a = TaskAssignment(template: template, assignedTo: home.elder, recurrenceRule: .daily)
        context.insert(a)
        let task = TaskInstance(assignment: a, date: Date().startOfDay)
        context.insert(task)
        let submittedAt = Date().addingTimeInterval(-300.5)
        task.status = .submitted
        task.submittedAt = submittedAt
        task.updatedAt = submittedAt
        try context.save()

        func remote(_ status: String, reason: String?, reviewedAt: Date?) throws -> FamilySnapshotData {
            let local = FamilySnapshotData(from: home.family, profiles: home.family.profiles ?? [], hiddenChildIds: [])
            let others = (local.instances ?? []).filter { $0.id != task.id }
            let snap = FamilySnapshotData.InstanceSnap(
                id: task.id, assignmentId: a.id, date: task.date, status: status, pointsAwarded: 0,
                submittedAt: submittedAt, reviewedAt: reviewedAt, updatedAt: reviewedAt ?? submittedAt,
                rejectionReason: reason)
            return try cloud(FamilySnapshotData(
                version: 4, exportedAt: Date(), familyName: local.familyName,
                levelDefinitions: local.levelDefinitions, taskTemplates: local.taskTemplates, rewards: local.rewards,
                children: local.children, tombstones: local.tombstones, instances: others + [snap],
                redemptions: local.redemptions, achievements: local.achievements, penalties: local.penalties,
                penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
                travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil, travelOwnerRecordName: nil))
        }

        try SnapshotMergeService.mergeRemote(try remote("rejected", reason: "要刷到後面", reviewedAt: Date().addingTimeInterval(-60)),
                                             into: home.family, context: context, pendingDefaults: defaults)
        XCTAssertEqual(task.status, .rejected)
        XCTAssertEqual(task.rejectionReason, "要刷到後面")
        XCTAssertEqual(FamilySnapshotData.exportedRejectionReason(of: task), "要刷到後面")

        // 舊版裝置寫的 rejected：沒有原因這個 key → 本機的原因留著。
        // （遠端的 updatedAt 較新，確定是遠端那份勝出、原因欄是 nil。）
        try SnapshotMergeService.mergeRemote(try remote("rejected", reason: nil, reviewedAt: Date().addingTimeInterval(-20)),
                                             into: home.family, context: context, pendingDefaults: defaults)
        XCTAssertEqual(task.rejectionReason, "要刷到後面")

        // 小孩重做再交（本機清原因）→ 這台的匯出不帶原因。
        task.status = .submitted
        task.rejectionReason = nil
        task.submittedAt = Date()
        task.updatedAt = Date()
        XCTAssertNil(FamilySnapshotData.exportedRejectionReason(of: task))
    }

    /// 稽核的原始重現資料（testAuditRejectIsRevertedBySubmittedInCloud）現在留在 rejected，兩個方向都是。
    func testAuditRejectReproductionNowKeepsTheRejection() {
        let id = UUID()
        let now = Date()
        let rejected = inst(id, assignment: UUID(), "rejected", submittedAt: now.addingTimeInterval(-600),
                            reviewedAt: now, updatedAt: now)
        let submitted = inst(id, assignment: rejected.assignmentId, "submitted",
                             submittedAt: now.addingTimeInterval(-600), updatedAt: now.addingTimeInterval(-600))
        XCTAssertEqual(SnapshotMergeService.merge(local: makeSnap(instances: [rejected]),
                                                  remote: makeSnap(instances: [submitted])).merged.instances?.first?.status,
                       "rejected")
        XCTAssertEqual(SnapshotMergeService.merge(local: makeSnap(instances: [submitted]),
                                                  remote: makeSnap(instances: [rejected])).merged.instances?.first?.status,
                       "rejected")
    }

    /// 裁決那邊沒有 submittedAt（舊資料）：退回比「審核時間」與「提交時間」。
    func testRejectionWithoutSubmittedAtFallsBackToReviewTime() {
        let id = UUID(), aid = UUID()
        let rejected = inst(id, assignment: aid, "rejected", submittedAt: nil,
                            reviewedAt: base.addingTimeInterval(60), updatedAt: base.addingTimeInterval(60))
        let before = inst(id, assignment: aid, "submitted", submittedAt: base, updatedAt: base)
        let after = inst(id, assignment: aid, "submitted", submittedAt: base.addingTimeInterval(300),
                         updatedAt: base.addingTimeInterval(300))
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: rejected, remote: before).status, "rejected")
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: before, remote: rejected).status, "rejected")
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: rejected, remote: after).status, "submitted")
    }

    /// 其他狀態轉移照 rank：核准、部分完成、退回後改判通過都不會被 submitted／rejected 蓋回。
    func testApprovalAndPartialStillOutrankEverything() {
        let id = UUID(), aid = UUID()
        let submitted = inst(id, assignment: aid, "submitted", submittedAt: base.addingTimeInterval(900),
                             updatedAt: base.addingTimeInterval(900))
        let rejected = inst(id, assignment: aid, "rejected", submittedAt: base, reviewedAt: base.addingTimeInterval(30),
                            updatedAt: base.addingTimeInterval(30))
        let approved = inst(id, assignment: aid, "approved", submittedAt: base, reviewedAt: base.addingTimeInterval(60),
                            updatedAt: base.addingTimeInterval(60))
        let partial = inst(id, assignment: aid, "partial", submittedAt: base, reviewedAt: base.addingTimeInterval(60),
                           updatedAt: base.addingTimeInterval(60))
        for other in [submitted, rejected] {
            XCTAssertEqual(SnapshotMergeService.instanceWinner(local: approved, remote: other).status, "approved")
            XCTAssertEqual(SnapshotMergeService.instanceWinner(local: other, remote: approved).status, "approved")
        }
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: submitted, remote: partial).status, "partial")
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: partial, remote: submitted).status, "partial")
        // pending 永遠輸給任何進度。
        let pending = inst(id, assignment: aid, "pending", submittedAt: nil, updatedAt: base.addingTimeInterval(999))
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: pending, remote: rejected).status, "rejected")
    }

    /// 補救任務被撤銷（expired，保留它審的那次 submittedAt）贏過舊的 submitted；
    /// 從沒交過就被自動過期的待辦（沒有 submittedAt）輸給小孩真的交了的那份。
    func testRevokedMakeupBeatsStaleSubmissionButAutoExpiryDoesNot() {
        let id = UUID(), cid = UUID()
        let submitted = inst(id, assignment: nil, "submitted", submittedAt: base.addingTimeInterval(0.6),
                             updatedAt: base.addingTimeInterval(0.6), isMakeup: true, childId: cid)
        let revoked = inst(id, assignment: nil, "expired", submittedAt: base,
                           updatedAt: base.addingTimeInterval(120), isMakeup: true, childId: cid)
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: revoked, remote: submitted).status, "expired")
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: submitted, remote: revoked).status, "expired")

        let aid = UUID()
        let autoExpired = inst(id, assignment: aid, "expired", submittedAt: nil, updatedAt: base.addingTimeInterval(9_000))
        let realSubmission = inst(id, assignment: aid, "submitted", submittedAt: base, updatedAt: base)
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: autoExpired, remote: realSubmission).status, "submitted")
    }

    // MARK: - 2. 判刪看活動時鐘（snapshot A3／destructive A5／mirror A6）

    /// 完全沒有動靜的小孩：標記照樣判刪（兩段式在 mergeRemote，不在純函式）。
    func testIdleChildIsStillSentencedByALaterTombstone() {
        let cid = UUID()
        let local = makeSnap(children: [child(cid, "哥哥", updatedAt: base.addingTimeInterval(-90 * 86_400))])
        let remote = makeSnap(tombstones: [profileTomb(cid, at: base.addingTimeInterval(-60 * 86_400))])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertEqual(res.deleteProfileIds, [cid])
        XCTAssertTrue(res.merged.children.isEmpty)
    }

    /// 刪除之後量過身高：小孩活下來、updatedAt 帶上活動時間、標記丟掉。
    func testGrowthAfterTheDeletionRevivesTheChildWithItsClock() {
        let cid = UUID()
        let deletedAt = base
        let measuredAt = base.addingTimeInterval(600)
        let g = FamilySnapshotData.GrowthSnap(id: UUID(), date: base, heightCm: 120, weightKg: nil, note: nil,
                                              updatedAt: measuredAt)
        let local = makeSnap(children: [child(cid, "哥哥", updatedAt: base.addingTimeInterval(-86_400), growth: [g])])
        let remote = makeSnap(tombstones: [profileTomb(cid, at: deletedAt)])
        let res = SnapshotMergeService.merge(local: local, remote: remote)
        XCTAssertTrue(res.deleteProfileIds.isEmpty)
        XCTAssertEqual(res.merged.children.first?.updatedAt, measuredAt)
        XCTAssertFalse(res.merged.tombstones?.contains { $0.id == cid } ?? false)
    }

    /// 這台的日記（不在快照裡）晚於標記：由呼叫端以 localActivity 帶進來。
    func testLocalDiaryAfterTheDeletionRevivesTheChild() {
        let cid = UUID()
        let diaryAt = base.addingTimeInterval(1_200)
        let local = makeSnap(children: [child(cid, "妹妹", updatedAt: base.addingTimeInterval(-86_400))])
        let remote = makeSnap(tombstones: [profileTomb(cid, at: base)])
        XCTAssertEqual(SnapshotMergeService.merge(local: local, remote: remote).deleteProfileIds, [cid])
        let res = SnapshotMergeService.merge(local: local, remote: remote, localActivity: [cid: diaryAt])
        XCTAssertTrue(res.deleteProfileIds.isEmpty)
        XCTAssertEqual(res.merged.children.first?.updatedAt, diaryAt)
    }

    /// 刪除之後交了任務（提交時間）算活動；每天自動產生的待辦（只有 updatedAt）不算。
    func testSubmittedTaskCountsButAutoGeneratedPendingDoesNot() {
        let cid = UUID(), aid = UUID()
        let kid = child(cid, "哥哥", updatedAt: base.addingTimeInterval(-86_400),
                        assignments: [assignment(aid, templateId: UUID(), title: "刷牙", updatedAt: base.addingTimeInterval(-86_400))])
        let remote = makeSnap(tombstones: [profileTomb(cid, at: base)])

        let autoPending = inst(UUID(), assignment: aid, "pending", submittedAt: nil, updatedAt: base.addingTimeInterval(3_000))
        XCTAssertEqual(SnapshotMergeService.merge(local: makeSnap(children: [kid], instances: [autoPending]),
                                                  remote: remote).deleteProfileIds, [cid],
                       "排程自動產生的待辦不能讓刪掉的小孩每天復活")

        let submitted = inst(UUID(), assignment: aid, "submitted", submittedAt: base.addingTimeInterval(300),
                             updatedAt: base.addingTimeInterval(300))
        XCTAssertTrue(SnapshotMergeService.merge(local: makeSnap(children: [kid], instances: [submitted]),
                                                 remote: remote).deleteProfileIds.isEmpty)
    }

    /// 復活要收斂：發出刪除的那台（只剩標記）收到帶著活動時鐘的小孩，也讓它復活並丟掉標記。
    func testActivityRevivalConvergesOnTheDeletingDevice() throws {
        let cid = UUID()
        let tomb = profileTomb(cid, at: base)
        let g = FamilySnapshotData.GrowthSnap(id: UUID(), date: base, heightCm: 110, weightKg: nil, note: nil,
                                              updatedAt: base.addingTimeInterval(45))
        let keeper = makeSnap(children: [child(cid, "哥哥", updatedAt: base.addingTimeInterval(-86_400), growth: [g])])
        let server = try cloud(SnapshotMergeService.merge(local: keeper, remote: makeSnap(tombstones: [tomb])).merged)
        let deleter = makeSnap(tombstones: [tomb])
        let res = SnapshotMergeService.merge(local: deleter, remote: server)
        XCTAssertEqual(res.merged.children.map(\.id), [cid])
        XCTAssertFalse(res.merged.tombstones?.contains { $0.id == cid } ?? false)
    }

    // MARK: - 3. 兩段式：mergeRemote／決定（in-memory store）

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        return try ModelContainer(for: schema,
                                  configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }

    private struct Home {
        let family: Family
        let elder: UserProfile
        let younger: UserProfile
        let diary: DiaryEntry
    }

    /// 兩個小孩；哥哥在這台有一篇日記（錄音＋文字），最後一次動靜在一天前。
    private func makeHome(in context: ModelContext, diaryAt: Date? = nil) throws -> Home {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let parent = UserProfile(family: family, name: "爸爸", role: .parent, avatarName: "person.fill")
        let elder = UserProfile(family: family, name: "哥哥", role: .child, avatarName: "figure.child")
        let younger = UserProfile(family: family, name: "妹妹", role: .child, avatarName: "figure.child")
        for p in [parent, elder, younger] { context.insert(p) }
        let dayAgo = Date().addingTimeInterval(-86_400)
        elder.updatedAt = dayAgo
        younger.updatedAt = dayAgo
        let diary = DiaryEntry(child: elder, text: "今天去公園", audioData: Data([1, 2, 3]), audioDuration: 3)
        context.insert(diary)
        diary.createdAt = diaryAt ?? dayAgo
        diary.updatedAt = diaryAt ?? dayAgo
        try context.save()
        return Home(family: family, elder: elder, younger: younger, diary: diary)
    }

    /// 另一台的快照：沒有哥哥，帶著哥哥的刪除標記。
    private func remoteDeleting(_ victim: UserProfile, from home: Home, at deletedAt: Date = Date()) -> FamilySnapshotData {
        let local = FamilySnapshotData(from: home.family, profiles: home.family.profiles ?? [], hiddenChildIds: [])
        return copy(local,
                    children: local.children.filter { $0.id != victim.id },
                    tombstones: (local.tombstones ?? []) + [profileTomb(victim.id, at: deletedAt)])
    }

    private func childRows(_ context: ModelContext) throws -> [UserProfile] {
        try context.fetch(FetchDescriptor<UserProfile>()).filter { $0.role == .child }
    }

    func testRemoteChildDeletionParksTheChildInsteadOfDeletingIt() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        let remote = remoteDeleting(home.elder, from: home)

        try SnapshotMergeService.mergeRemote(remote, into: home.family, context: context, pendingDefaults: defaults)

        XCTAssertEqual(PendingChildDeletions.ids(in: defaults), [home.elder.id])
        XCTAssertEqual(try childRows(context).count, 2, "不再當場刪")
        XCTAssertEqual(try context.fetch(FetchDescriptor<DiaryEntry>()).count, 1, "這台的日記還在")
        // 上傳／匯出都不帶這個小孩，但帶著標記（其他裝置照樣刪）。
        let export = FamilySnapshotData(from: home.family, profiles: home.family.profiles ?? [],
                                        hiddenChildIds: PendingChildDeletions.ids(in: defaults))
        XCTAssertEqual(export.children.map(\.id), [home.younger.id])
        XCTAssertTrue(export.tombstones?.contains { $0.id == home.elder.id } ?? false)

        // 再同步一輪：不刪、不復活、仍在清單裡。
        try SnapshotMergeService.mergeRemote(remote, into: home.family, context: context, pendingDefaults: defaults)
        XCTAssertEqual(PendingChildDeletions.ids(in: defaults), [home.elder.id])
        XCTAssertEqual(try childRows(context).count, 2)
    }

    func testKeepRevivesTheChildAndPushesItBack() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        let remote = remoteDeleting(home.elder, from: home)
        try SnapshotMergeService.mergeRemote(remote, into: home.family, context: context, pendingDefaults: defaults)

        try PendingChildDeletionDecision.keep(home.elder, family: home.family, context: context, defaults: defaults)
        XCTAssertTrue(PendingChildDeletions.ids(in: defaults).isEmpty)
        XCTAssertFalse(home.family.tombstones.contains { $0.id == home.elder.id })

        // 下一輪同步對上還帶著標記的雲端：小孩活下來、標記丟掉——推回其他裝置。
        let local = FamilySnapshotData(from: home.family, profiles: home.family.profiles ?? [], hiddenChildIds: [])
        let res = SnapshotMergeService.merge(local: local, remote: try cloud(remote))
        XCTAssertTrue(res.deleteProfileIds.isEmpty)
        XCTAssertTrue(res.merged.children.contains { $0.id == home.elder.id })
        XCTAssertFalse(res.merged.tombstones?.contains { $0.id == home.elder.id } ?? false)
    }

    func testConfirmDeleteRemovesTheChildWithItsDiary() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        let elderId = home.elder.id
        try SnapshotMergeService.mergeRemote(remoteDeleting(home.elder, from: home), into: home.family,
                                             context: context, pendingDefaults: defaults)

        try PendingChildDeletionDecision.confirmDelete(home.elder, family: home.family, context: context, defaults: defaults)
        XCTAssertTrue(PendingChildDeletions.ids(in: defaults).isEmpty)
        XCTAssertEqual(try childRows(context).map(\.id), [home.younger.id])
        XCTAssertEqual(try context.fetch(FetchDescriptor<DiaryEntry>()).count, 0)
        XCTAssertTrue(home.family.tombstones.contains { $0.id == elderId && $0.kind == "profile" })
    }

    /// 別台按了保留（或這個小孩在刪除之後又有活動）：合併結果又有這個小孩 → 自動收掉、重新顯示。
    func testAParkedChildRestoredElsewhereComesBack() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        let remote = remoteDeleting(home.elder, from: home, at: Date().addingTimeInterval(-600))
        try SnapshotMergeService.mergeRemote(remote, into: home.family, context: context, pendingDefaults: defaults)
        XCTAssertEqual(PendingChildDeletions.ids(in: defaults), [home.elder.id])

        let full = FamilySnapshotData(from: home.family, profiles: home.family.profiles ?? [], hiddenChildIds: [])
        let elderSnap = try XCTUnwrap(full.children.first { $0.id == home.elder.id })
        let kept = FamilySnapshotData.ChildSnap(
            id: elderSnap.id, name: elderSnap.name, avatarName: elderSnap.avatarName,
            currentStars: 42, totalStarsEarned: elderSnap.totalStarsEarned,
            currentStreak: 0, longestStreak: 0, assignments: elderSnap.assignments,
            updatedAt: Date(), streakUpdatedAt: nil, starsUpdatedAt: Date(),
            lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
            bonusHistory: nil, birthDate: nil, gender: nil, growthRecords: nil)
        let restored = copy(remote, children: remote.children + [kept],
                            tombstones: (remote.tombstones ?? []).filter { $0.id != home.elder.id })
        try SnapshotMergeService.mergeRemote(restored, into: home.family, context: context, pendingDefaults: defaults)

        XCTAssertTrue(PendingChildDeletions.ids(in: defaults).isEmpty)
        XCTAssertEqual(try childRows(context).count, 2, "同一列更新，不會多出一個小孩")
        XCTAssertEqual(home.elder.currentStars, 42)
        XCTAssertEqual(home.elder.diaryEntries?.count, 1)
    }

    /// 另一台刪了哥哥又建了一個同名的新哥哥：新哥哥拿新的一列，不會認領這台隱藏中的舊哥哥（和它的日記）。
    func testASameNameRecreatedChildDoesNotClaimTheParkedRow() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        let remote = remoteDeleting(home.elder, from: home)
        try SnapshotMergeService.mergeRemote(remote, into: home.family, context: context, pendingDefaults: defaults)

        let newId = UUID()
        let recreated = copy(remote, children: remote.children + [child(newId, "哥哥", updatedAt: Date())])
        try SnapshotMergeService.mergeRemote(recreated, into: home.family, context: context, pendingDefaults: defaults)

        let rows = try childRows(context)
        XCTAssertEqual(Set(rows.map(\.id)), [home.elder.id, home.younger.id, newId])
        XCTAssertEqual(home.elder.diaryEntries?.count, 1, "日記留在原本（隱藏中）的哥哥")
        XCTAssertEqual(PendingChildDeletions.ids(in: defaults), [home.elder.id])
    }

    /// 這台在刪除之後才寫的日記：這個小孩不進清單，照常顯示並推回（其他裝置跟著復活）。
    func testADiaryWrittenAfterTheRemoteDeletionKeepsTheChild() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context, diaryAt: Date().addingTimeInterval(-60))
        let remote = remoteDeleting(home.elder, from: home, at: Date().addingTimeInterval(-600))
        try SnapshotMergeService.mergeRemote(remote, into: home.family, context: context, pendingDefaults: defaults)

        XCTAssertTrue(PendingChildDeletions.ids(in: defaults).isEmpty)
        XCTAssertFalse(home.family.tombstones.contains { $0.id == home.elder.id })
        XCTAssertGreaterThan(home.elder.updatedAt, Date().addingTimeInterval(-600), "帶上活動時間，其他裝置才會一起復活")
    }

    /// 匯出（同步上傳、匯出家庭資料）排除隱藏中的小孩，連同他的任務紀錄與成長紀錄。
    func testExportLeavesOutAParkedChildAndItsRecords() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        let template = TaskTemplate(family: home.family, title: "刷牙", iconName: "circle",
                                    category: .hygiene, difficulty: .easy)
        context.insert(template)
        let a = TaskAssignment(template: template, assignedTo: home.elder, recurrenceRule: .daily)
        context.insert(a)
        let i = TaskInstance(assignment: a, date: Date().startOfDay)
        context.insert(i)
        context.insert(GrowthRecord(child: home.elder, date: Date(), heightCm: 120))
        try context.save()

        let all = FamilySnapshotData(from: home.family, profiles: home.family.profiles ?? [], hiddenChildIds: [])
        XCTAssertTrue(all.instances?.contains { $0.id == i.id } ?? false)
        let hidden = FamilySnapshotData(from: home.family, profiles: home.family.profiles ?? [],
                                        hiddenChildIds: [home.elder.id])
        XCTAssertFalse(hidden.children.contains { $0.id == home.elder.id })
        XCTAssertFalse(hidden.instances?.contains { $0.id == i.id } ?? false)
    }

    func testPendingStoreRoundTripAndPrune() {
        let a = UUID(), b = UUID()
        PendingChildDeletions.replace(with: [a, b], in: defaults)
        XCTAssertEqual(PendingChildDeletions.ids(in: defaults), [a, b])
        XCTAssertEqual(PendingChildDeletions.parse(defaults.string(forKey: PendingChildDeletions.key) ?? ""), [a, b])
        PendingChildDeletions.prune(keeping: [b], in: defaults)
        XCTAssertEqual(PendingChildDeletions.ids(in: defaults), [b])
        PendingChildDeletions.remove(b, in: defaults)
        XCTAssertNil(defaults.string(forKey: PendingChildDeletions.key))
    }

    // MARK: - 4. 鏡射匯入中關聯還沒接上（destructive A15／mirror A7）

    func testReconcileLeavesADanglingTemplateAssignmentAlone() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        let live = TaskTemplate(family: home.family, title: "刷牙", iconName: "circle", category: .hygiene, difficulty: .easy)
        let retired = TaskTemplate(family: home.family, title: "倒垃圾", iconName: "circle", category: .chores, difficulty: .easy)
        context.insert(live)
        context.insert(retired)
        let dangling = TaskAssignment(template: live, assignedTo: home.elder, recurrenceRule: .daily)
        let dead = TaskAssignment(template: retired, assignedTo: home.elder, recurrenceRule: .daily)
        context.insert(dangling)
        context.insert(dead)
        let stamp = Date().addingTimeInterval(-3_600)
        dangling.updatedAt = stamp
        try context.save()

        dangling.template = nil          // 匯入分批：template 還在後面的批次
        retired.isActive = false
        TaskSchedulerService.reconcileAssignments(in: context, for: home.family)

        XCTAssertTrue(dangling.isActive, "關聯還沒接上不是刪除")
        XCTAssertEqual(dangling.updatedAt, stamp, "不能寫出贏過全家的新時鐘")
        XCTAssertFalse(dead.isActive, "真的刪掉的範本照樣停用")
    }

    /// 懸空的那一邊匯出成 templateId nil／標題空白：合併不把另一邊的範本參照 LWW 掉。
    func testMergeKeepsTheTemplateReferenceAcrossADanglingCopy() {
        let cid = UUID(), aid = UUID(), tid = UUID()
        let local = makeSnap(children: [child(cid, "哥哥", updatedAt: base, assignments: [
            assignment(aid, templateId: nil, title: "", updatedAt: base.addingTimeInterval(60)),
        ])])
        let remote = makeSnap(children: [child(cid, "哥哥", updatedAt: base, assignments: [
            assignment(aid, templateId: tid, title: "刷牙", updatedAt: base),
        ])])
        let merged = SnapshotMergeService.merge(local: local, remote: remote).merged.children.first?.assignments.first
        XCTAssertEqual(merged?.templateId, tid)
        XCTAssertEqual(merged?.templateTitle, "刷牙")
        XCTAssertEqual(merged?.updatedAt, base.addingTimeInterval(60))
    }

    /// 匯入途中重複種出的預設等級：沒改過的重複列刪掉（寫標記），改過的與原本那組留著；冪等。
    func testDuplicateDefaultLevelsCollapseWithoutLosingCustomizations() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        DataSeeder.ensureLevelDefinitions(for: family, in: context)
        try context.save()
        let originals = family.levelDefinitions ?? []
        XCTAssertEqual(originals.count, 5)
        for level in originals { level.updatedAt = Date().addingTimeInterval(-30 * 86_400) }
        let customized = try XCTUnwrap(originals.first { $0.builtinKey == "sprout_2" })
        customized.name = "小芽芽"
        customized.updatedAt = Date().addingTimeInterval(-86_400)
        var duplicates: [UUID] = []
        for entry in LevelDefinition.defaults {
            let dup = LevelDefinition(family: family, order: entry.order, name: entry.name,
                                      requiredStars: entry.required, iconName: entry.icon, builtinKey: entry.key)
            context.insert(dup)
            duplicates.append(dup.id)
        }
        try context.save()
        XCTAssertEqual(family.levelDefinitions?.count, 10)

        XCTAssertEqual(DataSeeder.dedupeBuiltinLevels(for: family, in: context), 5)
        let remaining = Set((family.levelDefinitions ?? []).map(\.id))
        XCTAssertEqual(remaining, Set(originals.map(\.id)))
        XCTAssertEqual(customized.name, "小芽芽")
        let levelTombs = Set(family.tombstones.filter { $0.kind == "level" }.map(\.id))
        XCTAssertEqual(levelTombs, Set(duplicates), "其他 Apple ID 的裝置也跟著刪，不會再推回來")
        XCTAssertEqual(DataSeeder.dedupeBuiltinLevels(for: family, in: context), 0)
    }

    // MARK: - 5. 同一秒「停用＋寫標記」、合併前再確認（snapshot A15／A13）

    func testSameSecondRetireAndTombstoneStaysDead() throws {
        let cid = UUID(), aid = UUID()
        let retiredAt = base.addingTimeInterval(0.2)
        // 本機存標記也經過 snapshot encoder（Family.setTombstones）：deletedAt 只剩整秒。
        let storedTomb = try cloud(makeSnap(tombstones: [.init(id: aid, kind: "assignment",
                                                               deletedAt: base.addingTimeInterval(0.7))])).tombstones
        let local = makeSnap(children: [child(cid, "哥哥", updatedAt: base, assignments: [
            assignment(aid, templateId: UUID(), title: "刷牙", updatedAt: retiredAt, isActive: false),
        ])], tombstones: storedTomb)
        let res = SnapshotMergeService.merge(local: local, remote: try cloud(local))
        XCTAssertTrue(res.deactivateAssignmentIds.contains(aid))
        XCTAssertTrue(res.merged.tombstones?.contains { $0.id == aid } ?? false, "標記不能被當成已復活丟掉")

        // 下一秒以後才編輯＝刪除後重建，照樣復活。
        let revived = makeSnap(children: [child(cid, "哥哥", updatedAt: base, assignments: [
            assignment(aid, templateId: UUID(), title: "刷牙", updatedAt: base.addingTimeInterval(1.3)),
        ])], tombstones: storedTomb)
        XCTAssertFalse(SnapshotMergeService.merge(local: revived, remote: makeSnap()).merged.tombstones?
            .contains { $0.id == aid } ?? false)
    }

    func testMergeIsSkippedWhenTheFamilyChangedDuringTheFetch() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        defaults.set("ABCDEFGHJK", forKey: "familyCode")
        XCTAssertTrue(CloudKitSyncService.mayStillMerge(family: home.family, code: "ABCDEFGHJK", defaults: defaults))
        XCTAssertFalse(CloudKitSyncService.mayStillMerge(family: home.family, code: "ZZZZZZZZZZ", defaults: defaults),
                       "離開／刪除會先清代碼")
        defaults.set(false, forKey: TravelShareSettings.iCloudSyncKey)
        XCTAssertFalse(CloudKitSyncService.mayStillMerge(family: home.family, code: "ABCDEFGHJK", defaults: defaults))
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        XCTAssertTrue(CloudKitSyncService.mayStillMerge(family: home.family, code: "ABCDEFGHJK", defaults: defaults))
        context.delete(home.family)
        XCTAssertFalse(CloudKitSyncService.mayStillMerge(family: home.family, code: "ABCDEFGHJK", defaults: defaults),
                       "Family 已經被刪")
    }

    // MARK: - 6. 文案與接線

    private static let languages = ["zh-Hant", "en", "ja"]

    private func localizationTables() throws -> [String: [String: String]] {
        var tables: [String: [String: String]] = [:]
        for lang in Self.languages {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj missing")
            let bundle = try XCTUnwrap(Bundle(path: path))
            let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings"))
            tables[lang] = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
        }
        return tables
    }

    func testAllWP2CopyExistsInThreeLanguages() throws {
        let tables = try localizationTables()
        let keys = [
            "另一台裝置刪除了「%@」",
            "這台先把「%@」隱藏起來，等你決定。",
            // 第四輪審查：「保留」不承諾一定恢復到其他裝置（_icloud＝Create 時成員上傳不了）。
            "刪除的話，這台上「%@」的日記（含錄音與照片）與成長紀錄也會一起刪除；保留的話，「%@」會回到這台的畫面，這台同步上傳後，其他裝置也會跟著恢復。",
            "先匯出日記備份",
            "刪除「%@」？",
            "這台裝置上「%@」的任務、成長紀錄與日記（含錄音與照片）會一起刪除，無法復原。",
            "保留「%@」？",
            "「%@」會回到這台的畫面；這台同步上傳後，家裡的其他裝置也會跟著恢復。",
            "保留",
            "儲存失敗",
            "刪除",
        ]
        for key in keys {
            for lang in Self.languages {
                XCTAssertFalse((tables[lang]?[key] ?? "").isEmpty, "key「\(key)」缺 \(lang)")
            }
        }
        // 口吻：只說「另一台裝置」，不指向另一位家長。
        for lang in Self.languages {
            for key in keys {
                let value = tables[lang]?[key] ?? ""
                XCTAssertFalse(value.contains("另一位家長") || value.contains("other parent") || value.contains("別の保護者"), value)
            }
        }
    }

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    func testWiring() throws {
        let merge = try source("KidHabitTracker/Services/SnapshotMergeService.swift")
        XCTAssertFalse(merge.contains("for id in resolution.deleteProfileIds"), "apply 不再硬刪小孩")
        XCTAssertTrue(merge.contains("PendingChildDeletions.replace(with: stillPending.intersection(existing)"))
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        let guardAt = try XCTUnwrap(sync.range(of: "guard Self.mayStillMerge(family: family, code: code) else { return false }"))
        let mergeAt = try XCTUnwrap(sync.range(of: "try SnapshotMergeService.mergeRemote(remote, into: family, context: context)"))
        XCTAssertLessThan(guardAt.lowerBound, mergeAt.lowerBound)
        let dashboard = try source("KidHabitTracker/Views/Parent/DashboardView.swift")
        XCTAssertTrue(dashboard.contains("PendingChildDeletionCard(child: child)"))
        for view in ["KidHabitTracker/Views/Launch/ProfilePickerView.swift",
                     "KidHabitTracker/Views/Parent/SettingsView.swift",
                     "KidHabitTracker/Views/Parent/TaskManagementView.swift",
                     "KidHabitTracker/Views/Parent/GrowthTrackingView.swift",
                     "KidHabitTracker/Views/Parent/DashboardView.swift"] {
            XCTAssertTrue(try source(view).contains(".excludingPendingDeletion(pendingChildDeletionsRaw)"), view)
        }
        let diaryExport = try source("KidHabitTracker/Views/Parent/DiaryExportView.swift")
        XCTAssertFalse(diaryExport.contains("excludingPendingDeletion"), "日記備份照樣列出隱藏中的小孩")
    }
}
