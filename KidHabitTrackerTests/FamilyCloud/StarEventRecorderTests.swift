import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.17 第 4 個 PR 的第二半：`StarEventOutbox`（持久層）、`StarEventRecorder`（守門與交易）
/// 與 **12 個星星變動點的接線**（規格 §4.1、§4.2、§4.4 I5、§9 的 F1／F2；設計 §1、§3、§4）。
///
/// 三條主線，缺一不可：
///   1. **開關關閉時一個位元都不寫**——連 `Application Support/SyncOutbox` 這個目錄都不會出現，
///      星星數字完全等同 1.16。
///   2. **開關打開時每個變動點各產生一筆正確的事件**——src、δ（一定是實際生效的值，不是名目值）、
///      amount（全勤送的是當天最終金額）都逐點驗。
///   3. **outbox 寫入失敗時星星不變**——寧可「這次加不了星、請再試一次」，也不要
///      「星星加了、事件沒記」（下一輪重算會把它抹掉，F2）。
@MainActor
final class StarEventRecorderTests: XCTestCase {

    private let code = "ABC123"
    private let epoch = "EPOCH-1"
    private let member = "member-1"

    private var root: URL!
    private var outbox: StarEventOutbox!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("StarEventRecorderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: root.appendingPathComponent("SyncOutbox", isDirectory: true))
        suiteName = "StarEventRecorderTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        StarEventRecorder.shared.configure(outbox: outbox, defaults: defaults)
        StarEventRecorder.shared.deactivate(code: code)
    }

    override func tearDown() async throws {
        StarEventRecorder.shared.deactivate(code: code)
        // 還原正式設定，別把測試用的暫存目錄留給其他測試。
        StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard)
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                               ofItemAtPath: outbox.directory.path)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - 工具

    private func enable() {
        StarEventRecorder.shared.activate(
            StarEventRecorder.Session(code: code, epoch: epoch, by: member))
    }

    /// 讓之後每一次寫入都失敗：把 outbox 目錄建好再拿掉寫入權限。
    private func breakOutbox() throws {
        try FileManager.default.createDirectory(at: outbox.directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555],
                                              ofItemAtPath: outbox.directory.path)
    }

    private func repairOutbox() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: outbox.directory.path)
    }

    private func stored() -> [StoredStarEvent] { outbox.allEvents(code: code) }
    private func events() -> [StarEvent] { stored().map(\.event) }
    private func committed() -> [StarEvent] { outbox.committedEvents(code: code) }

    private func onlyEvent(file: StaticString = #filePath, line: UInt = #line) throws -> StarEvent {
        let all = events()
        XCTAssertEqual(all.count, 1, "應該剛好一筆事件，實際 \(all.map(\.src))", file: file, line: line)
        return try XCTUnwrap(all.first, file: file, line: line)
    }

    /// 「一個位元都不寫」：連目錄都不該出現。
    private func assertNothingWritten(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(FileManager.default.fileExists(atPath: outbox.directory.path),
                       "開關關閉時連 SyncOutbox 目錄都不該被建立", file: file, line: line)
    }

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

    private struct Fixture {
        var family: Family
        var child: UserProfile
        var streak: StreakRecord
        var assignment: TaskAssignment
    }

    private func seed(in context: ModelContext, stars: Int = 10, total: Int = 100) throws -> Fixture {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "沛沛", role: .child, avatarName: "figure.child")
        child.currentStars = stars
        child.totalStarsEarned = total
        context.insert(child)
        let streak = StreakRecord(child: child)
        context.insert(streak)
        let template = TaskTemplate(family: family, title: "收玩具", iconName: "house.fill",
                                    category: .chores, difficulty: .medium)
        context.insert(template)
        let assignment = TaskAssignment(template: template, assignedTo: child, recurrenceRule: .daily)
        context.insert(assignment)
        try context.save()
        return Fixture(family: family, child: child, streak: streak, assignment: assignment)
    }

    @discardableResult
    private func addToday(_ assignment: TaskAssignment, status: TaskStatus,
                          in context: ModelContext) throws -> TaskInstance {
        let instance = TaskInstance(assignment: assignment, date: Date())
        instance.status = status
        context.insert(instance)
        try context.save()
        return instance
    }

    private var today: String { StarEventLedger.dayKey(Date()) }

    // MARK: - A. outbox：同步寫入、兩階段、上限、損毀、過期

    private func sampleEvent(_ src: String = "adj:test", dCur: Int = 1) -> StarEvent {
        StarEvent.general(src: src, child: UUID(), dCur: dCur, dTot: dCur, ep: epoch, by: member)
    }

    /// 寫進去的是 `p`（pending），**只有 commit 之後才算數**（設計 §3.4 第 4 步）。
    func testAppendWritesPendingAndCommitFlipsIt() throws {
        let event = sampleEvent()
        try outbox.appendPending(event, code: code, epoch: epoch)

        XCTAssertTrue(FileManager.default.fileExists(atPath: outbox.fileURL(code: code).path))
        XCTAssertEqual(stored().map(\.st), [.pending])
        XCTAssertTrue(committed().isEmpty, "pending 的事件不能被送出去")

        try outbox.commit(ids: [event.id], code: code)
        XCTAssertEqual(stored().map(\.st), [.committed])
        XCTAssertEqual(committed().map(\.id), [event.id])
    }

    /// 存檔失敗 → `discard` 只移除這次交易的 pending，已確認的不動。
    func testDiscardRemovesOnlyThisTransactionsPending() throws {
        let older = sampleEvent("adj:older")
        try outbox.appendPending(older, code: code, epoch: epoch)
        try outbox.commit(ids: [older.id], code: code)
        let doomed = sampleEvent("adj:doomed")
        try outbox.appendPending(doomed, code: code, epoch: epoch)

        try outbox.discard(ids: [doomed.id], code: code)
        XCTAssertEqual(events().map(\.src), ["adj:older"])
    }

    /// 上限到了 **拒絕新事件**，不丟舊事件（設計 §4.3：丟舊事件＝星星遺失）。
    /// 1.17.2 H4-2（P3-2）：上限改成可注入、預設 50,000——這裡注入 10 筆，斷言的語意不變
    /// （照預設值要塞 50,000 筆、約 15 MB，測試會很慢）。
    func testCapacityRefusesNewEventsInsteadOfDroppingOld() throws {
        let capacity = 10
        let small = StarEventOutbox(directory: outbox.directory, capacity: capacity)
        var file = StarEventOutboxFile(code: code, epoch: epoch)
        file.events = (0 ..< capacity).map {
            StoredStarEvent(event: sampleEvent("adj:\($0)"), st: .committed)
        }
        try FileManager.default.createDirectory(at: outbox.directory, withIntermediateDirectories: true)
        let data = try StarEventOutbox.encoder.encode(file)
        try StarEventOutbox.writeAtomicallyWithFsync(data, to: small.fileURL(code: code))

        XCTAssertThrowsError(try small.appendPending(sampleEvent("adj:new"), code: code, epoch: epoch)) { error in
            XCTAssertEqual(error as? StarEventOutboxError, .atCapacity(capacity))
        }
        XCTAssertEqual(small.count(code: code), capacity, "一筆舊事件都不能被丟掉")
    }

    /// 檔案解不開時 **不清空**：改名留證、起新檔（設計 §4.3）。
    func testCorruptFileIsQuarantinedNotErased() throws {
        try FileManager.default.createDirectory(at: outbox.directory, withIntermediateDirectories: true)
        try Data("{ 這不是 JSON".utf8).write(to: outbox.fileURL(code: code))

        let loaded = outbox.load(code: code)
        XCTAssertTrue(loaded.file.events.isEmpty)
        let backup = try XCTUnwrap(loaded.corruptedBackup, "原檔要留著當證據")
        XCTAssertTrue(backup.lastPathComponent.contains(".json.corrupt-"))
        XCTAssertEqual(try Data(contentsOf: backup), Data("{ 這不是 JSON".utf8))
    }

    /// 90 天以上的事件移進 `expired`（§4.4 I5：過期要提示，不是靜默消失）。
    func testExpireMovesOldEventsAsideAndKeepsRecentOnes() throws {
        let now = Date()
        let old = StarEvent.general(src: "adj:old", child: UUID(), dCur: 1, dTot: 1,
                                    ep: epoch, by: member,
                                    at: now.addingTimeInterval(-91 * 86_400), now: now)
        let recent = StarEvent.general(src: "adj:recent", child: UUID(), dCur: 1, dTot: 1,
                                       ep: epoch, by: member,
                                       at: now.addingTimeInterval(-89 * 86_400), now: now)
        try outbox.appendPending(old, code: code, epoch: epoch)
        try outbox.appendPending(recent, code: code, epoch: epoch)

        let expired = try outbox.expire(now: now, code: code)
        XCTAssertEqual(expired.map(\.src), ["adj:old"])
        XCTAssertEqual(events().map(\.src), ["adj:recent"])
        XCTAssertEqual(outbox.expiredEvents(code: code).map(\.src), ["adj:old"])
    }

    /// 上次在「寫 outbox」與「存檔」之間被殺掉 → 殘留的 `p` 在啟動時丟掉；`c` 全部留著。
    func testPrimeDropsStalePendingButKeepsCommitted() throws {
        let kept = sampleEvent("adj:kept")
        try outbox.appendPending(kept, code: code, epoch: epoch)
        try outbox.commit(ids: [kept.id], code: code)
        try outbox.appendPending(sampleEvent("adj:halfway"), code: code, epoch: epoch)

        MemberSyncState(epoch: epoch, by: member, role: "member", activated: true)
            .save(code: code, in: defaults)
        defaults.set(code, forKey: "familyCode")
        StarEventRecorder.shared.prime()

        XCTAssertEqual(StarEventRecorder.shared.session,
                       StarEventRecorder.Session(code: code, epoch: epoch, by: member))
        XCTAssertEqual(events().map(\.src), ["adj:kept"])
    }

    /// 1.16 升上來的裝置沒有 `MemberSyncState`：priming 之後仍然是未啟用。
    func testPrimeWithoutMemberSyncStateStaysDisabled() {
        defaults.set(code, forKey: "familyCode")
        StarEventRecorder.shared.prime()
        XCTAssertNil(StarEventRecorder.shared.session)
        assertNothingWritten()
    }

    /// 開關關掉（kill switch、被移出家庭）**不清空 outbox**：事件要留到被套用或決定為止（§4.4 I5）。
    func testDeactivateKeepsEventsForLaterPublication() throws {
        enable()
        let event = sampleEvent("adj:pending-publication")
        try outbox.appendPending(event, code: code, epoch: epoch)
        try outbox.commit(ids: [event.id], code: code)

        StarEventRecorder.shared.deactivate()
        XCTAssertNil(StarEventRecorder.shared.session)
        XCTAssertEqual(committed().map(\.src), ["adj:pending-publication"])
    }

    /// 成員啟用（§6.2 第 4 步）與換世代（§6.5）要清空 outbox，舊世代的事件不能被誤送。
    func testActivateClearingOutboxEmptiesIt() throws {
        try outbox.appendPending(sampleEvent("adj:old-generation"), code: code, epoch: "EPOCH-0")
        StarEventRecorder.shared.activate(
            StarEventRecorder.Session(code: code, epoch: "EPOCH-2", by: member), clearingOutbox: true)
        XCTAssertTrue(events().isEmpty)
    }

    /// 同一筆交易中只要有一筆寫失敗，`commit()` 一律改成丟棄——不留半套。
    func testCommitAfterAFailedWriteDiscardsTheWholeTransaction() throws {
        enable()
        XCTAssertEqual(StarEventRecorder.shared.record { _ in self.sampleEvent("adj:first") }, .recorded)
        try breakOutbox()
        XCTAssertEqual(StarEventRecorder.shared.record { _ in self.sampleEvent("adj:second") }, .failed)
        XCTAssertTrue(StarEventRecorder.shared.transactionFailed)

        try repairOutbox()
        StarEventRecorder.shared.commit()
        XCTAssertTrue(committed().isEmpty, "失敗的交易不能留下任何已確認的事件")
        XCTAssertTrue(events().isEmpty)
    }

    /// 設計 §3.4 要求量測兩次 fsync 的成本（> 20 ms 就退回單階段）。這裡把數字印出來。
    func testAppendAndCommitCostIsMeasured() throws {
        let rounds = 50
        let start = Date()
        for index in 0 ..< rounds {
            let event = sampleEvent("adj:perf-\(index)")
            try outbox.appendPending(event, code: code, epoch: epoch)
            try outbox.commit(ids: [event.id], code: code)
        }
        let perOperation = Date().timeIntervalSince(start) / Double(rounds) * 1_000
        print("[StarEvents] append+commit（兩次整檔寫入＋各三段 fsync）平均 \(String(format: "%.2f", perOperation)) ms")
        XCTAssertEqual(outbox.count(code: code), rounds)
        XCTAssertLessThan(perOperation, 200, "單次星星變動的持久化成本不該到這個量級")
    }

    func testMemberSyncStateRoundTrips() throws {
        MemberSyncState(epoch: epoch, generation: 3, by: member, role: "creator", activated: true)
            .save(code: code, in: defaults)
        let loaded = try XCTUnwrap(MemberSyncState.load(code: code, in: defaults))
        XCTAssertEqual(loaded, MemberSyncState(epoch: epoch, generation: 3, by: member,
                                               role: "creator", activated: true))
        MemberSyncState.clear(code: code, in: defaults)
        XCTAssertNil(MemberSyncState.load(code: code, in: defaults))
    }

    /// §2.6 的 `UnexplainedStars.<code>`（§4.8 的旗標；1.17 第 5b 個 PR 新增）。
    /// 寬限期是「30 分鐘**而且** 2 輪成功讀取」，`successfulReadsSince` 跨輪累加靠的
    /// 就是這個 key 存得住——存不住的話每一輪都從 1 開始，確認卡永遠不會出現。
    func testUnexplainedStarStoreRoundTrips() throws {
        let child = UUID()
        let diff = UnexplainedStarDiff(
            childId: child, firstSeenAt: Date(timeIntervalSince1970: 1_000), successfulReadsSince: 2,
            localValue: StarsValue(currentStars: 8, totalStarsEarned: 15,
                                   starsUpdatedAt: Date(timeIntervalSince1970: 2_000)),
            canonicalPlusPending: StarsValue(currentStars: 3, totalStarsEarned: 10,
                                             starsUpdatedAt: Date(timeIntervalSince1970: 1_000)))

        UnexplainedStarStore.save([child: diff], code: code, in: defaults)
        XCTAssertEqual(UnexplainedStarStore.load(code: code, in: defaults), [child: diff])

        // 空字典＝把 key 移掉，不留一筆空紀錄。
        UnexplainedStarStore.save([:], code: code, in: defaults)
        XCTAssertNil(defaults.data(forKey: UnexplainedStarStore.key(code: code)))
        XCTAssertTrue(UnexplainedStarStore.load(code: code, in: defaults).isEmpty)

        UnexplainedStarStore.save([child: diff], code: code, in: defaults)
        UnexplainedStarStore.clear(code: code, in: defaults)
        XCTAssertTrue(UnexplainedStarStore.load(code: code, in: defaults).isEmpty)

        // 代碼是空字串（還沒加入家庭）：不讀也不寫，免得寫出 `UnexplainedStars.` 這種孤兒 key。
        UnexplainedStarStore.save([child: diff], code: "", in: defaults)
        XCTAssertNil(defaults.data(forKey: UnexplainedStarStore.key(code: "")))
        XCTAssertTrue(UnexplainedStarStore.load(code: "", in: defaults).isEmpty)
    }

    // MARK: - B. 開關關閉：一個位元都不寫，星星行為等同 1.16

    /// 未啟用時 `record` 的第一行就 return：closure 完全不會被呼叫。
    func testRecordDoesNotEvenBuildTheEventWhenDisabled() {
        var closureRan = false
        let outcome = StarEventRecorder.shared.record { _ in
            closureRan = true
            return self.sampleEvent()
        }
        XCTAssertEqual(outcome, .notRecording)
        XCTAssertFalse(closureRan, "未啟用時連事件都不該被建出來（不叫 Date()、不算 SHA-1）")
        assertNothingWritten()
    }

    /// 開關關閉時跑完所有變動點：星星數字和 1.16 一模一樣，而且 outbox 目錄不存在。
    func testEveryChangePointIsUntouchedWhenDisabled() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 10, total: 100)
        let child = fixture.child
        fixture.family.dailyCompletionBonusEnabled = true
        fixture.family.dailyCompletionBonusStars = 2

        // (1) 核准任務：maxPoints 2 ＋ streak 0
        let instance = try addToday(fixture.assignment, status: .submitted, in: context)
        XCTAssertTrue(PointsService.awardPoints(for: instance, child: child))
        XCTAssertEqual(child.currentStars, 12)
        XCTAssertEqual(child.totalStarsEarned, 102)

        // (3) 全勤獎勵
        instance.status = .approved
        try context.save()
        XCTAssertEqual(PointsService.checkDailyBonus(for: child, family: fixture.family), 2)
        XCTAssertEqual(child.currentStars, 14)

        // (4) 關掉全勤 → 撤銷
        fixture.family.dailyCompletionBonusEnabled = false
        XCTAssertTrue(PointsService.revokeOrAdjustTodayBonus(for: child, family: fixture.family))
        XCTAssertEqual(child.currentStars, 12)

        // (2) 兌換
        let reward = Reward(family: fixture.family, title: "看卡通", iconName: "tv", cost: 5, tier: .small)
        context.insert(reward)
        XCTAssertNotNil(PointsService.redeemReward(reward, for: child, in: context))
        XCTAssertEqual(child.currentStars, 7)

        // (6)(7)(8) 約定：扣星 → 補救賺回 → 撤銷
        let deducted = PointsService.applyPenalty(child: child, stars: 3)
        XCTAssertEqual(deducted, 3)
        XCTAssertEqual(child.currentStars, 4)
        let record = PenaltyRecord(child: child, reason: "說謊", stars: deducted)
        context.insert(record)
        XCTAssertEqual(PointsService.redeemPenalty(record: record, child: child, makeupPointValue: 2), 2)
        XCTAssertEqual(child.currentStars, 6)
        let second = PenaltyRecord(child: child, reason: "亂丟", stars: 2)
        context.insert(second)
        _ = PointsService.applyPenalty(child: child, stars: 2, recordId: second.id)
        XCTAssertEqual(PointsService.revokePenalty(record: second, child: child), 2)
        XCTAssertEqual(child.currentStars, 6)

        XCTAssertFalse(StarEventRecorder.shared.transactionFailed)
        assertNothingWritten()
    }

    // MARK: - C. 開關打開：每個變動點各一筆正確的事件

    /// (1) 一般任務核准：`asg:<指派>:<yyyyMMdd>:award`，dCur ＝ dTot ＝ 實際加的星數。
    func testApproveTaskRecordsAssignmentDayEvent() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context)
        let instance = try addToday(fixture.assignment, status: .submitted, in: context)

        XCTAssertTrue(PointsService.awardPoints(for: instance, child: fixture.child))

        let event = try onlyEvent()
        XCTAssertEqual(event.src, StarEventSource.taskAward(assignmentId: fixture.assignment.id, day: today))
        XCTAssertEqual(event.id, StarEventLedger.eventId(src: event.src))
        XCTAssertEqual(event.dCur, instance.pointsAwarded)
        XCTAssertEqual(event.dTot, instance.pointsAwarded)
        XCTAssertEqual(event.child, fixture.child.id)
        XCTAssertEqual(event.ep, epoch)
        XCTAssertEqual(event.by, member)
        XCTAssertNil(event.amount, "一般事件不帶 amount")
    }

    /// (1') 部分完成和完成共用同一個 id：兩台一台部分、一台完成時只套用一次（§4.2）。
    func testPartialApprovalSharesTheSameEventIdAsFullApproval() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context)
        let instance = try addToday(fixture.assignment, status: .submitted, in: context)

        XCTAssertTrue(PointsService.awardPoints(for: instance, child: fixture.child, partial: true))
        let event = try onlyEvent()
        XCTAssertEqual(event.src, StarEventSource.taskAward(assignmentId: fixture.assignment.id, day: today))
        XCTAssertEqual(event.dCur, max(1, instance.maxPoints / 2))
    }

    /// (1'') `assignment == nil` 的退路：`asgx:<instanceId>:award`，不會讓不同指派共用 id。
    func testAwardWithoutAssignmentFallsBackToInstanceId() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context)
        let orphan = TaskInstance(makeupFor: fixture.child, title: "補救", pointValue: 2, date: Date())
        context.insert(orphan)
        try context.save()

        XCTAssertTrue(PointsService.awardPoints(for: orphan, child: fixture.child))
        let event = try onlyEvent()
        XCTAssertEqual(event.src, StarEventSource.taskAwardWithoutAssignment(instanceId: orphan.id))
    }

    /// (2) 兌換：`rdm:<redemptionId>:spend`，而且 src 裡的 id 就是實體的 id。
    func testRedeemRewardRecordsSpendWithTheRealRedemptionId() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 10)
        let reward = Reward(family: fixture.family, title: "看卡通", iconName: "tv", cost: 4, tier: .small)
        context.insert(reward)

        let redemption = try XCTUnwrap(PointsService.redeemReward(reward, for: fixture.child, in: context))
        let event = try onlyEvent()
        XCTAssertEqual(event.src, StarEventSource.rewardSpend(redemptionId: redemption.id))
        XCTAssertEqual(event.dCur, -4)
        XCTAssertEqual(event.dTot, 0, "兌換不動 totalStarsEarned")
        XCTAssertEqual(fixture.child.currentStars, 6)
    }

    /// (3) 全勤獎勵：`bonusset`，`amount` 是「這次操作之後當天的金額」，不是差額。
    func testDailyBonusRecordsRegisterEvent() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context)
        fixture.family.dailyCompletionBonusEnabled = true
        fixture.family.dailyCompletionBonusStars = 3
        try addToday(fixture.assignment, status: .approved, in: context)

        XCTAssertEqual(PointsService.checkDailyBonus(for: fixture.child, family: fixture.family), 3)
        let event = try onlyEvent()
        XCTAssertEqual(event.kind, .bonusSet)
        XCTAssertEqual(event.src, StarEventSource.dailyBonusSet(childId: fixture.child.id, day: today))
        XCTAssertEqual(event.amount, 3)
        XCTAssertEqual(event.dCur, 0, "bonusset 不帶 δ")

        // 同一天第二次呼叫（小孩開獎勵商店的 .task）不該再記一筆。
        XCTAssertEqual(PointsService.checkDailyBonus(for: fixture.child, family: fixture.family), 0)
        XCTAssertEqual(events().count, 1)
    }

    /// (4) 關掉全勤：`amount = 0`。「關掉又打開」收斂成當天最終金額，不會重複加也不會吞掉。
    func testDisablingDailyBonusRecordsAmountZero() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context)
        fixture.family.dailyCompletionBonusEnabled = true
        fixture.family.dailyCompletionBonusStars = 3
        try addToday(fixture.assignment, status: .approved, in: context)
        _ = PointsService.checkDailyBonus(for: fixture.child, family: fixture.family)

        fixture.family.dailyCompletionBonusEnabled = false
        XCTAssertTrue(PointsService.revokeOrAdjustTodayBonus(for: fixture.child, family: fixture.family))

        let all = events()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.map(\.amount), [3, 0])
        XCTAssertNotEqual(all[0].id, all[1].id, "bonusset 每次操作一個新 id")
    }

    /// (5) Stepper 3→4：`amount = 4`（最終金額），**不是** δ＝＋1。
    func testChangingDailyBonusAmountRecordsTheFinalAmount() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context)
        fixture.family.dailyCompletionBonusEnabled = true
        fixture.family.dailyCompletionBonusStars = 3
        try addToday(fixture.assignment, status: .approved, in: context)
        _ = PointsService.checkDailyBonus(for: fixture.child, family: fixture.family)
        let before = fixture.child.currentStars

        fixture.family.dailyCompletionBonusStars = 4
        XCTAssertTrue(PointsService.revokeOrAdjustTodayBonus(for: fixture.child, family: fixture.family))

        XCTAssertEqual(fixture.child.currentStars - before, 1, "本機仍然只動差額")
        XCTAssertEqual(events().map(\.amount), [3, 4])
    }

    /// (6) 扣星：δ 一定是 **clamp 過的實際值**，不是家長按的數字。
    func testApplyPenaltyRecordsTheClampedActualDeduction() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 1)
        let recordId = UUID()

        let actual = PointsService.applyPenalty(child: fixture.child, stars: 3, recordId: recordId)

        XCTAssertEqual(actual, 1)
        let event = try onlyEvent()
        XCTAssertEqual(event.src, StarEventSource.penaltyApply(penaltyId: recordId))
        XCTAssertEqual(event.dCur, -1, "記名目的 −3 會讓建立者端扣得比本機多，小孩直接少星")
        XCTAssertEqual(event.dTot, 0)
        XCTAssertEqual(fixture.child.currentStars, 0)
    }

    /// (7) 補救任務核准：`pen:<id>:makeup`，δ ＝ clamp 過的 giveBack；**不走 `asg:`**。
    func testRedeemPenaltyRecordsMakeupGiveBack() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 5)
        let record = PenaltyRecord(child: fixture.child, reason: "說謊", stars: 2)
        context.insert(record)

        XCTAssertEqual(PointsService.redeemPenalty(record: record, child: fixture.child, makeupPointValue: 5), 2)
        let event = try onlyEvent()
        XCTAssertEqual(event.src, StarEventSource.penaltyMakeup(penaltyId: record.id))
        XCTAssertEqual(event.dCur, 2, "賺回被 clamp 到剩餘扣數")
        XCTAssertEqual(event.dTot, 0)
    }

    /// (8) 撤銷約定：`pen:<id>:revoke`，δ ＝ 淨值。
    func testRevokePenaltyRecordsNetRefund() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 5)
        let record = PenaltyRecord(child: fixture.child, reason: "說謊", stars: 3)
        record.redeemedStars = 1
        context.insert(record)

        XCTAssertEqual(PointsService.revokePenalty(record: record, child: fixture.child), 2)
        let event = try onlyEvent()
        XCTAssertEqual(event.src, StarEventSource.penaltyRevoke(penaltyId: record.id))
        XCTAssertEqual(event.dCur, 2)
    }

    // MARK: - 1.17.1 家長校正星星（PointsService.adjustStars）

    /// 1.17.1 校正星星：`adj:` 事件，δ 是**夾過的實際值**。
    /// 1.17.1 第二輪（F5）改了下半段：累積星星不再「只加不減」，預設和目前星星對稱（夾過的 dCur），
    /// 明確給的 dTot 照給的值（下限是「累積 ≥ 目前」）。這支測試原本釘的是舊規則（−20／−3 → 累積不動）。
    func testAdjustStarsRecordsAnAdjustmentWithTheClampedDelta() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 10, total: 100)

        XCTAssertTrue(PointsService.adjustStars(child: fixture.child, dCur: 5, dTot: 5))
        let raise = try onlyEvent()
        XCTAssertTrue(raise.src.hasPrefix("adj:"), raise.src)
        XCTAssertEqual(raise.id, StarEventLedger.eventId(src: raise.src))
        XCTAssertEqual(raise.dCur, 5)
        XCTAssertEqual(raise.dTot, 5)
        XCTAssertEqual(raise.ep, epoch)
        XCTAssertEqual(raise.by, member)
        XCTAssertEqual(fixture.child.currentStars, 15)
        XCTAssertEqual(fixture.child.totalStarsEarned, 105)
        XCTAssertNotNil(fixture.child.starsUpdatedAt, "星星群組的時鐘要前推")

        // 往下校正：超過餘額的部分夾掉，事件記實際的 −15；明確給的累積差額 −3 照記（F5）。
        XCTAssertTrue(PointsService.adjustStars(child: fixture.child, dCur: -20, dTot: -3))
        let lower = try XCTUnwrap(events().first { $0.id != raise.id })
        XCTAssertTrue(lower.src.hasPrefix("adj:"))
        XCTAssertNotEqual(lower.src, raise.src, "每次校正一個新 id（沒有冪等性，靠按鈕防連點）")
        XCTAssertEqual(lower.dCur, -15, "記名目的 −20 會讓建立者端扣得比本機多")
        XCTAssertEqual(lower.dTot, -3)
        XCTAssertEqual(fixture.child.currentStars, 0)
        XCTAssertEqual(fixture.child.totalStarsEarned, 102)
    }

    /// 1.17.1 第二輪（F5）：誤按 +100 再 −100——目前與累積星星都回到原值，事件一正一負對稱
    /// （以前累積星星只加不減，等級永久跳升）。
    func testAdjustStarsUpThenDownRestoresTheTotal() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 37, total: 50)

        XCTAssertTrue(PointsService.adjustStars(child: fixture.child, dCur: 100))
        XCTAssertEqual(fixture.child.currentStars, 137)
        XCTAssertEqual(fixture.child.totalStarsEarned, 150)
        XCTAssertTrue(PointsService.adjustStars(child: fixture.child, dCur: -100))
        XCTAssertEqual(fixture.child.currentStars, 37)
        XCTAssertEqual(fixture.child.totalStarsEarned, 50, "累積星星回到原值，等級不會永久跳升")
        let all = events()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.map(\.dCur).reduce(0, +), 0)
        XCTAssertEqual(all.map(\.dTot).reduce(0, +), 0, "建立者端套用後累積星星也回到原值")
    }

    /// 1.17.1 第二輪（F5）：套用後一定維持「累積 ≥ 目前」——下修的累積差額下限＝−(累積 − 改完的目前)。
    func testAdjustStarsNeverLeavesTheTotalBelowTheCurrentStars() throws {
        // 純函式：37／50，往下 −5 → 累積 −5（45 ≥ 32）；要求累積 −40 → 夾到 −18（32 ＝ 32）。
        XCTAssertEqual(PointsService.correctedDeltas(currentStars: 37, totalStarsEarned: 50, dCur: -5).tot, -5)
        XCTAssertEqual(PointsService.correctedDeltas(currentStars: 37, totalStarsEarned: 50, dCur: -5, dTot: -40).tot, -18)
        // 往上：累積照加；舊資料「累積 < 目前」（10／8）往上 +5 → 累積補到 15。
        XCTAssertEqual(PointsService.correctedDeltas(currentStars: 37, totalStarsEarned: 50, dCur: 5).tot, 5)
        XCTAssertEqual(PointsService.correctedDeltas(currentStars: 10, totalStarsEarned: 8, dCur: 5).tot, 7)
        // 夾到 0 的目前星星：dCur −50 → −37，累積跟著 −37。
        let clamped = PointsService.correctedDeltas(currentStars: 37, totalStarsEarned: 50, dCur: -50)
        XCTAssertEqual(clamped.cur, -37)
        XCTAssertEqual(clamped.tot, -37)

        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 37, total: 50)
        XCTAssertTrue(PointsService.adjustStars(child: fixture.child, dCur: -5, dTot: -40))
        XCTAssertEqual(fixture.child.currentStars, 32)
        XCTAssertEqual(fixture.child.totalStarsEarned, 32, "被夾住：累積不低於目前")
        XCTAssertEqual(try onlyEvent().dTot, -18, "事件記夾過的實際差額")
    }

    /// 開關關閉（1.16 路線）：照常直接改值、一個位元都不寫；差額為 0 是 no-op。
    func testAdjustStarsChangesStarsDirectlyWhenRecordingIsOff() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 37, total: 50)

        XCTAssertTrue(PointsService.adjustStars(child: fixture.child, dCur: 5, dTot: 10))
        XCTAssertEqual(fixture.child.currentStars, 42)
        XCTAssertEqual(fixture.child.totalStarsEarned, 60)
        let clock = fixture.child.starsUpdatedAt

        XCTAssertTrue(PointsService.adjustStars(child: fixture.child, dCur: 0, dTot: 0))
        XCTAssertEqual(fixture.child.currentStars, 42)
        XCTAssertEqual(fixture.child.starsUpdatedAt, clock, "沒有變動就不碰時鐘")
        XCTAssertFalse(StarEventRecorder.shared.transactionFailed)
        assertNothingWritten()
    }

    /// outbox 寫入失敗：回 false，星星（含時鐘）一律不動。
    func testAdjustStarsLeavesStarsUntouchedWhenTheOutboxFails() throws {
        enable()
        try breakOutbox()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 37, total: 50)
        let clock = fixture.child.starsUpdatedAt

        XCTAssertFalse(PointsService.adjustStars(child: fixture.child, dCur: 5, dTot: 5))
        XCTAssertEqual(fixture.child.currentStars, 37)
        XCTAssertEqual(fixture.child.totalStarsEarned, 50)
        XCTAssertEqual(fixture.child.starsUpdatedAt, clock)
        XCTAssertTrue(StarEventRecorder.shared.transactionFailed)
        StarEventRecorder.shared.discard()
        try repairOutbox()
    }

    /// 接線：「編輯小孩 → 星星校正」走 PIN 關卡、套用中停用按鈕、記事件 → 存檔 → commit，失敗就 discard。
    func testStarCorrectionSheetIsGatedAndCommitsOnlyAfterSaving() throws {
        let edit = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertTrue(edit.contains("ChildStarCorrectionSection(currentStars: child.currentStars)"),
                      "EditChildView 有「星星校正」一節")
        let page = try source("KidHabitTracker/Views/Parent/StarCorrectionViews.swift")
        XCTAssertTrue(page.contains("ParentPINGateSheet("), "校正前先過家長 PIN")
        // 1.17.1 第二輪（F5）：累積星星對稱（dTot 預設＝dCur），不再傳 `max(0, dCur)`。
        XCTAssertTrue(page.contains("PointsService.adjustStars(child: child, dCur: dCur)"))
        XCTAssertFalse(page.contains("dTot: max(0, dCur)"))
        XCTAssertTrue(page.contains("PointsService.correctedDeltas("), "預覽的累積星星和套用同一個函式")
        let adjust = try XCTUnwrap(page.range(of: "PointsService.adjustStars(child: child, dCur: dCur)"))
        let save = try XCTUnwrap(page.range(of: "try modelContext.save()", range: adjust.upperBound..<page.endIndex))
        let commit = try XCTUnwrap(page.range(of: "StarEventRecorder.shared.commit()", range: save.upperBound..<page.endIndex))
        XCTAssertLessThan(save.lowerBound, commit.lowerBound, "存檔成功才 commit")
        XCTAssertTrue(page.contains("StarEventRecorder.shared.discard()"), "失敗要丟掉這次交易")
        XCTAssertTrue(page.contains(".disabled(isApplying || delta == 0)"), "套用中停用按鈕防連點")
        XCTAssertTrue(page.contains("CloudKitSyncService.shared.sync("), "套用後立即同步")
    }

    /// 沒有星星變動的路徑一律不記事件（否則 A 會被垃圾塞滿、成員 outbox 也清不掉）。
    func testNoStarChangeMeansNoEvent() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 0)

        // 已經發過星的實例
        let instance = try addToday(fixture.assignment, status: .approved, in: context)
        instance.pointsAwarded = 2
        XCTAssertTrue(PointsService.awardPoints(for: instance, child: fixture.child))

        // 餘額 0 的扣星、賺回 0、退 0
        XCTAssertEqual(PointsService.applyPenalty(child: fixture.child, stars: 3), 0)
        let record = PenaltyRecord(child: fixture.child, reason: "說謊", stars: 0)
        context.insert(record)
        XCTAssertEqual(PointsService.redeemPenalty(record: record, child: fixture.child, makeupPointValue: 0), 0)
        XCTAssertEqual(PointsService.revokePenalty(record: record, child: fixture.child), 0)

        // 今天沒發過全勤 → 撤銷是 no-op
        XCTAssertTrue(PointsService.revokeOrAdjustTodayBonus(for: fixture.child, family: fixture.family))

        XCTAssertTrue(events().isEmpty)
    }

    /// 兩台裝置核准同一天同一個指派 → 同一個事件 id（§4.2、§4.5），建立者只會套用一次。
    func testTwoDevicesApprovingTheSameAssignmentProduceTheSameId() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context)
        // 同一台上「退回 → 再核准」也是同一個 key（ApprovalQueueView.swift:213 的路徑）。
        let first = try addToday(fixture.assignment, status: .submitted, in: context)
        XCTAssertTrue(PointsService.awardPoints(for: first, child: fixture.child))
        let firstId = try onlyEvent().id

        // 另一台自己產生的今日實例是不同的 instanceId，但事件 id 必須一樣。
        let second = TaskInstance(assignment: fixture.assignment, date: Date())
        context.insert(second)
        XCTAssertNotEqual(second.id, first.id)
        XCTAssertTrue(PointsService.awardPoints(for: second, child: fixture.child))

        XCTAssertEqual(events().count, 1, "同一個 id 只會在 outbox 佔一格")
        XCTAssertEqual(try onlyEvent().id, firstId)
    }

    // MARK: - D. outbox 寫入失敗 → 星星一定不變

    func testOutboxFailureLeavesEveryChangePointUntouched() throws {
        enable()
        try breakOutbox()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 10, total: 100)
        let child = fixture.child
        fixture.family.dailyCompletionBonusEnabled = true
        fixture.family.dailyCompletionBonusStars = 2

        // (1) 核准任務
        let instance = try addToday(fixture.assignment, status: .submitted, in: context)
        XCTAssertFalse(PointsService.awardPoints(for: instance, child: child))
        XCTAssertEqual(instance.pointsAwarded, 0, "連 pointsAwarded 都不能動，否則之後永遠補不回來")
        XCTAssertEqual(child.currentStars, 10)
        XCTAssertEqual(child.totalStarsEarned, 100)

        // (2) 兌換
        let reward = Reward(family: fixture.family, title: "看卡通", iconName: "tv", cost: 4, tier: .small)
        context.insert(reward)
        XCTAssertNil(PointsService.redeemReward(reward, for: child, in: context))
        XCTAssertEqual(child.currentStars, 10)

        // (3) 全勤獎勵
        instance.status = .approved
        try context.save()
        XCTAssertEqual(PointsService.checkDailyBonus(for: child, family: fixture.family), 0)
        XCTAssertEqual(child.currentStars, 10)
        XCTAssertNil(child.streakRecord?.lastDailyBonusDate, "沒發成功就不能留下「今天發過了」的痕跡")

        // (6) 扣星
        XCTAssertEqual(PointsService.applyPenalty(child: child, stars: 3), 0)
        XCTAssertEqual(child.currentStars, 10)

        // (7) 補救賺回
        let record = PenaltyRecord(child: child, reason: "說謊", stars: 3)
        context.insert(record)
        XCTAssertEqual(PointsService.redeemPenalty(record: record, child: child, makeupPointValue: 3), 0)
        XCTAssertEqual(child.currentStars, 10)
        XCTAssertEqual(record.statusEnum, .active, "記錄狀態也不能改")
        XCTAssertEqual(record.redeemedStars, 0)

        // (8) 撤銷
        XCTAssertEqual(PointsService.revokePenalty(record: record, child: child), 0)
        XCTAssertEqual(child.currentStars, 10)
        XCTAssertEqual(record.statusEnum, .active)

        XCTAssertTrue(StarEventRecorder.shared.transactionFailed)
        XCTAssertEqual(StarEventRecorder.shared.lastFailure, StarEventRecorder.failureMessage)
        try repairOutbox()
    }

    /// 全勤撤銷／調整失敗時，星星與暫存器狀態都不能動。
    func testOutboxFailureLeavesDailyBonusRevokeUntouched() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context)
        fixture.family.dailyCompletionBonusEnabled = true
        fixture.family.dailyCompletionBonusStars = 3
        try addToday(fixture.assignment, status: .approved, in: context)
        _ = PointsService.checkDailyBonus(for: fixture.child, family: fixture.family)
        let stars = fixture.child.currentStars

        try breakOutbox()
        fixture.family.dailyCompletionBonusEnabled = false
        XCTAssertFalse(PointsService.revokeOrAdjustTodayBonus(for: fixture.child, family: fixture.family))
        XCTAssertEqual(fixture.child.currentStars, stars)
        XCTAssertNotNil(fixture.child.streakRecord?.lastDailyBonusDate, "撤銷沒生效，紀錄要留著")
        try repairOutbox()
    }

    // MARK: - E. View 端接線（原始碼比對：先記錄、後變動、失敗就回捲）

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    /// (9) `RewardManagementView`：拒絕兌換的退回要先記事件、再加星；失敗把狀態改回 `.requested`。
    func testRewardManagementRefundRecordsBeforeMutating() throws {
        let page = try source("KidHabitTracker/Views/Parent/RewardManagementView.swift")
        let record = try XCTUnwrap(page.range(of: "StarEventSource.rewardRefund(redemptionId: redemption.id)"))
        let mutate = try XCTUnwrap(page.range(of: "child.currentStars += redemption.pointsSpent"))
        XCTAssertLessThan(record.lowerBound, mutate.lowerBound, "先記錄、後變動")
        XCTAssertTrue(page.contains("redemption.status = .requested\n                    StarEventRecorder.shared.discard()"))
        XCTAssertTrue(page.contains("StarEventRecorder.shared.commit()"))
    }

    /// (11) `ApprovalQueueView`：兩個核准路徑都看回傳值，失敗時回捲狀態且不存檔。
    func testApprovalQueueRollsBackWhenRecordingFails() throws {
        let page = try source("KidHabitTracker/Views/Parent/ApprovalQueueView.swift")
        XCTAssertTrue(page.contains("guard PointsService.awardPoints(for: task, child: child) else {"))
        XCTAssertTrue(page.contains("guard PointsService.awardPoints(for: task, child: child, partial: true) else {"))
        XCTAssertTrue(page.contains("private func abortStarChange(restoring status: TaskStatus, on task: TaskInstance) {"))
        XCTAssertTrue(page.contains("StarEventRecorder.shared.discard()\n        modelContext.rollback()"))
        XCTAssertEqual(page.components(separatedBy: "abortStarChange(restoring: previousStatus, on: task)").count - 1, 5,
                       "核准：補救賺回、一般加星、全勤；部分完成：加星、全勤——五個失敗出口")
    }

    /// (10) `SettingsView` 的全勤 Toggle 與 Stepper：迴圈中任一個小孩失敗就整批回捲。
    func testSettingsDailyBonusLoopsRollBackAsAWhole() throws {
        let page = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertEqual(page.components(separatedBy: "if StarEventRecorder.shared.transactionFailed {").count - 1, 2,
                       "Toggle 與 Stepper 各一個")
        XCTAssertEqual(page.components(separatedBy: "StarEventRecorder.shared.commit()").count - 1, 2)
        XCTAssertEqual(page.components(separatedBy: "PointsService.revokeOrAdjustTodayBonus").count - 1, 2,
                       "Toggle 與 Stepper 兩個迴圈，位置沒有移動")
    }

    /// (12) `AgreementSheetView`：先決定 PenaltyRecord 的 id，失敗時連記錄都不建立。
    func testAgreementSheetDecidesRecordIdBeforeApplyingPenalty() throws {
        let page = try source("KidHabitTracker/Views/Parent/AgreementSheetView.swift")
        let decide = try XCTUnwrap(page.range(of: "let recordId = UUID()"))
        let apply = try XCTUnwrap(page.range(of: "PointsService.applyPenalty(child: child, stars: max(0, requested), recordId: recordId)"))
        let insert = try XCTUnwrap(page.range(of: "modelContext.insert(record)"))
        XCTAssertLessThan(decide.lowerBound, apply.lowerBound)
        XCTAssertLessThan(apply.lowerBound, insert.lowerBound)
        XCTAssertTrue(page.contains("record.id = recordId"))
        XCTAssertTrue(page.contains("guard !StarEventRecorder.shared.transactionFailed else {"))
    }

    /// `RewardShopView`：兌換失敗時文案要分得出「星星不夠」和「紀錄寫不進去」。
    func testRewardShopSeparatesInsufficientStarsFromWriteFailure() throws {
        let page = try source("KidHabitTracker/Views/Child/RewardShopView.swift")
        XCTAssertTrue(page.contains("} else if StarEventRecorder.shared.transactionFailed {"))
        XCTAssertTrue(page.contains("saveError = StarEventRecorder.shared.lastFailure"))
        XCTAssertEqual(page.components(separatedBy: "StarEventRecorder.shared.commit()").count - 1, 3,
                       "全勤補發、兌換，加上 1.17 第 5 個 PR 補的「儲存失敗 → 重試」鈕")
    }

    /// App 啟動就 priming（設計 §3.2）：冷啟動到第一輪 performSync 之間的加星也要有事件。
    func testAppPrimesTheRecorderAtLaunch() throws {
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertTrue(app.contains("StarEventRecorder.shared.prime()"))
        let prime = try XCTUnwrap(app.range(of: "StarEventRecorder.shared.prime()"))
        let body = try XCTUnwrap(app.range(of: "var body: some Scene {"))
        XCTAssertLessThan(prime.lowerBound, body.lowerBound, "在任何 View 能改星星之前")
    }

    /// `PointsService` 的九個星星變動點（1.17.1 加上 `adjustStars`），每一個都在改 model 之前先記錄。
    func testPointsServiceRecordsBeforeMutatingAtEveryChangePoint() throws {
        let page = try source("KidHabitTracker/Services/PointsService.swift")
        XCTAssertTrue(page.contains("@MainActor\nstruct PointsService {"))
        XCTAssertFalse(page.contains("nonisolated(unsafe) private static var"),
                       "型別本身是 @MainActor 之後就不需要這個標註")
        XCTAssertTrue(page.contains("private static var activeRedemptionChildIDs: Set<UUID> = []"))
        let pairs: [(record: String, mutate: String)] = [
            ("StarEventSource.taskAward(assignmentId:", "instance.pointsAwarded = total"),
            ("StarEventSource.rewardSpend(redemptionId: redemptionId)", "child.currentStars -= reward.cost"),
            ("StarEventSource.penaltyApply(penaltyId: recordId)", "child.currentStars -= actual"),
            ("StarEventSource.penaltyMakeup(penaltyId: record.id)", "child.currentStars += giveBack"),
            ("StarEventSource.penaltyRevoke(penaltyId: record.id)", "child.currentStars += refund"),
            // 1.17.1：家長校正星星。
            ("StarEventSource.adjustment()", "child.currentStars = max(0, child.currentStars + actualCur)"),
        ]
        for pair in pairs {
            let record = try XCTUnwrap(page.range(of: pair.record), pair.record)
            let mutate = try XCTUnwrap(page.range(of: pair.mutate), pair.mutate)
            XCTAssertLessThan(record.lowerBound, mutate.lowerBound, pair.record)
        }
        XCTAssertEqual(page.components(separatedBy: "StarEvent.bonusSet(").count - 1, 3,
                       "全勤三處：發放、撤銷、調整")
    }

    // MARK: - §6.3 只在這台的小孩（1.17 第 5 個 PR）

    /// 被排除的小孩不產生事件，而且回的是 `.notRecording`——呼叫端照常改星星（1.16 行為）。
    func testExcludedChildProducesNoEventButStillLetsTheStarsChange() throws {
        let excluded = UUID(), normal = UUID()
        StarEventRecorder.shared.activate(
            StarEventRecorder.Session(code: code, epoch: epoch, by: member,
                                      excludedChildIds: [excluded]))

        let skipped = StarEventRecorder.shared.record { session in
            StarEvent.general(src: "excluded", child: excluded, dCur: 1, dTot: 1,
                              ep: session.epoch, by: session.by)
        }
        let kept = StarEventRecorder.shared.record { session in
            StarEvent.general(src: "normal", child: normal, dCur: 1, dTot: 1,
                              ep: session.epoch, by: session.by)
        }

        XCTAssertEqual(skipped, .notRecording, "他不同步，事件送出去沒有對應的小孩可以套用")
        XCTAssertEqual(kept, .recorded)
        XCTAssertEqual(events().map(\.child), [normal])
    }

    /// 既有呼叫點一個字都不用改：`excludedChildIds` 預設是空集合。
    func testSessionExcludesNobodyByDefault() {
        let session = StarEventRecorder.Session(code: code, epoch: epoch, by: member)
        XCTAssertTrue(session.excludedChildIds.isEmpty)
    }

    // MARK: - PR7 驗收必修 1：§4.8 出處寫入點 (d)（`SelfWrittenStars`）

    /// 記了事件的寫入：commit 成功才把**整筆交易**的差額累加進出處，時鐘換成寫入後的時鐘。
    /// 同一個小孩在一次交易裡記兩筆（例如核准＋全勤），差額從第一筆之前算起。
    /// 沒有出處時什麼都不建（沒有基準，加出來的也不是交代得出來的值）。
    ///
    /// 負向對照（驗收時手動跑）：把 `commit()` 裡的 `accumulateProvenance` 拿掉 → 必翻紅。
    func testCommitAccumulatesTheWholeTransactionIntoTheProvenance() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 10, total: 100)
        let child = fixture.child
        child.starsUpdatedAt = Date(timeIntervalSince1970: 1_000)
        try context.save()

        // 沒有出處：累加不會憑空建一份。
        XCTAssertEqual(PointsService.applyPenalty(child: child, stars: 1, recordId: UUID()), 1)
        try context.save()
        StarEventRecorder.shared.commit()
        XCTAssertNil(SelfWrittenStars.load(code: code, in: defaults)[child.id])

        // 有出處（例如上一輪重算記下的值，這裡刻意和本機差 2：模擬本機混了別台鏡射來的 2 顆）。
        let anchor = StarsValue(currentStars: child.currentStars - 2, totalStarsEarned: 100,
                                starsUpdatedAt: Date(timeIntervalSince1970: 1_000))
        SelfWrittenStars.record([child.id: anchor], code: code, in: defaults)
        XCTAssertEqual(PointsService.applyPenalty(child: child, stars: 1, recordId: UUID()), 1)
        XCTAssertEqual(PointsService.applyPenalty(child: child, stars: 2, recordId: UUID()), 2)
        try context.save()
        StarEventRecorder.shared.commit()

        let after = try XCTUnwrap(SelfWrittenStars.load(code: code, in: defaults)[child.id])
        XCTAssertEqual(after.currentStars, anchor.currentStars - 3, "整筆交易的差額（−1 −2），不是直接蓋成本機值")
        XCTAssertEqual(after.totalStarsEarned, 100)
        XCTAssertEqual(after.starsUpdatedAt, child.starsUpdatedAt, "時鐘換成寫入後的時鐘")
        XCTAssertEqual(SelfWrittenStars.unaccounted(local: StarsValue(of: child), recorded: after)?.cur, 2,
                       "別台鏡射來的 2 顆仍然交代不出來（F18 不會被自己的寫入洗掉）")
    }

    /// 事件沒成立（discard、交易中有一筆寫失敗）：出處一格都不動。
    func testDiscardedOrFailedTransactionLeavesTheProvenanceAlone() throws {
        enable()
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 10, total: 100)
        let child = fixture.child
        let anchor = StarsValue(of: child)
        SelfWrittenStars.record([child.id: anchor], code: code, in: defaults)

        XCTAssertEqual(PointsService.applyPenalty(child: child, stars: 2, recordId: UUID()), 2)
        StarEventRecorder.shared.discard()
        context.rollback()
        XCTAssertEqual(SelfWrittenStars.load(code: code, in: defaults)[child.id], anchor, "discard：不累加")

        XCTAssertEqual(PointsService.applyPenalty(child: child, stars: 2, recordId: UUID()), 2)
        try breakOutbox()
        XCTAssertEqual(StarEventRecorder.shared.record { _ in self.sampleEvent("adj:second") }, .failed)
        try repairOutbox()
        StarEventRecorder.shared.commit()
        XCTAssertEqual(SelfWrittenStars.load(code: code, in: defaults)[child.id], anchor,
                       "交易失敗整批丟棄：這筆寫入沒有事件交代，出處不能先記")
    }

    /// 未啟用（開關關閉）：`record` 第一行就 return，連出處註記都不會留，commit 也不碰出處。
    func testRecordingOffNeverTouchesTheProvenance() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try seed(in: context, stars: 10, total: 100)
        let anchor = StarsValue(currentStars: 7, totalStarsEarned: 100, starsUpdatedAt: nil)
        SelfWrittenStars.record([fixture.child.id: anchor], code: code, in: defaults)

        XCTAssertEqual(PointsService.applyPenalty(child: fixture.child, stars: 2, recordId: UUID()), 2)
        try context.save()
        StarEventRecorder.shared.commit()

        XCTAssertEqual(SelfWrittenStars.load(code: code, in: defaults)[fixture.child.id], anchor)
        assertNothingWritten()
    }

    /// 停用（開關關閉、被移出、等檢視）與換世代的啟用（清空 outbox）：整份出處清掉——
    /// 停用期間星星照 1.16 加減、不記事件，舊出處交代不了本機值。
    func testDeactivateAndClearingActivationDropTheProvenance() {
        let value = StarsValue(currentStars: 1, totalStarsEarned: 1, starsUpdatedAt: nil)
        enable()
        SelfWrittenStars.record([UUID(): value], code: code, in: defaults)
        StarEventRecorder.shared.deactivate(code: code)
        XCTAssertTrue(SelfWrittenStars.load(code: code, in: defaults).isEmpty, "deactivate 清掉")

        SelfWrittenStars.record([UUID(): value], code: code, in: defaults)
        enable()
        XCTAssertFalse(SelfWrittenStars.load(code: code, in: defaults).isEmpty, "平常的 activate 不清")
        StarEventRecorder.shared.activate(
            StarEventRecorder.Session(code: code, epoch: "EPOCH-2", by: member), clearingOutbox: true)
        XCTAssertTrue(SelfWrittenStars.load(code: code, in: defaults).isEmpty, "換世代清掉")
    }

    /// 接線：會改本機星星的記錄點全部帶小孩（出處寫入點 (d)）。少帶一個的後果是方向安全的
    /// （那個小孩出 §4.8 卡片），但［加進家庭］會把那筆自己的變動當成別台的——所以用原始碼比對釘住。
    func testEveryStarMutationPointPassesTheChildForProvenance() throws {
        let points = try source("KidHabitTracker/Services/PointsService.swift")
        XCTAssertEqual(points.components(separatedBy: "StarEventRecorder.shared.record(writing: child, {").count - 1, 9,
                       "PointsService 九個變動點（1.17.1 加上家長校正星星 adjustStars）")
        XCTAssertFalse(points.contains("StarEventRecorder.shared.record({"), "不能有不帶小孩的變動點")
        let refund = try source("KidHabitTracker/Views/Parent/RewardManagementView.swift")
        XCTAssertTrue(refund.contains("StarEventRecorder.shared.record(writing: child, {"), "兌換被拒的退回")
        XCTAssertFalse(refund.contains("StarEventRecorder.shared.record({"))
        let recorder = try source("KidHabitTracker/Services/FamilyCloud/StarEventRecorder.swift")
        XCTAssertTrue(recorder.contains("StarEventRecorder.shared.noteProvenance("), "匯入家庭資料（先改值、後記事件）")
    }
}
