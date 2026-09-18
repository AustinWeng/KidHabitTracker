import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.13 家長管理批（10 項）中有純邏輯可測的部分：
/// #1 成長等級門檻嚴格遞增、#2 iCloud 本機儲存診斷文字、#3 週／月摘要口徑
/// （含補救任務、共用時間窗）、#4 PIN 冷卻策略（PINEntryView 與
/// ParentPINGateSheet 共用）、#7 檔案匯入版本閘門。
@MainActor
final class ParentManagementFixTests: XCTestCase {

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

    // MARK: - #1 成長等級門檻必須嚴格遞增

    private let defaultLadder: [(order: Int, requiredStars: Int)] = [
        (0, 0), (1, 50), (2, 150), (3, 400), (4, 1000),
    ]

    private func ladder(excludingOrder order: Int) -> [(order: Int, requiredStars: Int)] {
        defaultLadder.filter { $0.order != order }
    }

    func testThresholdBoundsSitStrictlyBetweenNeighbours() {
        let middle = LevelDefinition.thresholdBounds(forOrder: 2, ladder: ladder(excludingOrder: 2))
        XCTAssertEqual(middle.minimum, 51)
        XCTAssertEqual(middle.maximum, 399)
        XCTAssertTrue(middle.isSatisfiable)

        let top = LevelDefinition.thresholdBounds(forOrder: 4, ladder: ladder(excludingOrder: 4))
        XCTAssertEqual(top.minimum, 401)
        XCTAssertNil(top.maximum, "最高階沒有上限")
        XCTAssertTrue(top.isSatisfiable)

        let base = LevelDefinition.thresholdBounds(forOrder: 0, ladder: ladder(excludingOrder: 0))
        XCTAssertEqual(base.minimum, 0)
        XCTAssertEqual(base.maximum, 0)
    }

    func testThresholdErrorRejectsNonIncreasingValues() {
        let siblings = ladder(excludingOrder: 2)
        // 體檢重現的 0/50/40/400/1000：第 3 階填 40，沒有大於上一階的 50。
        XCTAssertEqual(LevelDefinition.thresholdError(for: 40, order: 2, ladder: siblings),
                       .notAbovePrevious(previous: 50))
        // 等於上一階也不行（要嚴格遞增）。
        XCTAssertEqual(LevelDefinition.thresholdError(for: 50, order: 2, ladder: siblings),
                       .notAbovePrevious(previous: 50))
        XCTAssertEqual(LevelDefinition.thresholdError(for: 400, order: 2, ladder: siblings),
                       .notBelowNext(next: 400))
        XCTAssertEqual(LevelDefinition.thresholdError(for: 5000, order: 2, ladder: siblings),
                       .notBelowNext(next: 400))
        XCTAssertNil(LevelDefinition.thresholdError(for: 51, order: 2, ladder: siblings))
        XCTAssertNil(LevelDefinition.thresholdError(for: 150, order: 2, ladder: siblings))
        XCTAssertNil(LevelDefinition.thresholdError(for: 399, order: 2, ladder: siblings))

        // 最低階固定 0 星。
        XCTAssertEqual(LevelDefinition.thresholdError(for: 5, order: 0, ladder: ladder(excludingOrder: 0)),
                       .baseMustBeZero)
        XCTAssertNil(LevelDefinition.thresholdError(for: 0, order: 0, ladder: ladder(excludingOrder: 0)))

        // 最高階只受上一階約束。
        XCTAssertNil(LevelDefinition.thresholdError(for: 99_999, order: 4, ladder: ladder(excludingOrder: 4)))
        XCTAssertEqual(LevelDefinition.thresholdError(for: 400, order: 4, ladder: ladder(excludingOrder: 4)),
                       .notAbovePrevious(previous: 400))
    }

    func testThresholdErrorWhenNeighboursAlreadyInverted() {
        // 已存在的壞資料：上一階 100、下一階 100 → 中間這一階怎麼填都不合法，
        // 要先修相鄰等級。
        let siblings: [(order: Int, requiredStars: Int)] = [(0, 0), (1, 100), (3, 100)]
        XCTAssertEqual(LevelDefinition.thresholdError(for: 100, order: 2, ladder: siblings),
                       .neighboursInverted(previous: 100, next: 100))
        XCTAssertEqual(LevelDefinition.thresholdError(for: 1, order: 2, ladder: siblings),
                       .neighboursInverted(previous: 100, next: 100))
        XCTAssertFalse(LevelDefinition.thresholdBounds(forOrder: 2, ladder: siblings).isSatisfiable)
    }

    func testLadderExcludesTheLevelBeingEdited() throws {
        let container = try makeContainer()   // 留在區域變數，context 才不會失去 container
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        DataSeeder.ensureLevelDefinitions(for: family, in: context)
        try context.save()

        let levels = try context.fetch(FetchDescriptor<LevelDefinition>())
        XCTAssertEqual(levels.count, LevelDefinition.defaults.count)
        let tree = try XCTUnwrap(levels.first { $0.order == 2 })
        let siblings = LevelDefinition.ladder(excluding: tree, in: levels)
        XCTAssertEqual(siblings.count, levels.count - 1)
        XCTAssertFalse(siblings.contains { $0.order == 2 })

        // 預設階梯 0/50/150/400/1000：小樹（order 2）可填 51～399。
        let bounds = LevelDefinition.thresholdBounds(forOrder: tree.order, ladder: siblings)
        XCTAssertEqual(bounds.minimum, 51)
        XCTAssertEqual(bounds.maximum, 399)
        XCTAssertNil(LevelDefinition.thresholdError(for: tree.requiredStars, order: tree.order, ladder: siblings),
                     "預設階梯本身必須是合法的")
    }

    // MARK: - #2 本機儲存診斷文字

    func testCloudKitStatusTextNeverReportsNoneAsAutomatic() {
        // 舊法對 String(describing: cloudKitMode) 做 contains("automatic")，而
        // .none 的描述「CloudKitDatabase(_automatic: false, _none: true, …)」
        // 也含這個字——所以改成以工廠要求的模式為準。
        let disabled = CloudKitSharingService.cloudKitStatusText(
            isAutomatic: false, skippedReason: "Running on simulator"
        )
        XCTAssertFalse(disabled.contains("automatic"))
        XCTAssertTrue(disabled.contains("Running on simulator"))

        let enabled = CloudKitSharingService.cloudKitStatusText(isAutomatic: true, skippedReason: nil)
        XCTAssertTrue(enabled.contains("automatic"))

        let unknown = CloudKitSharingService.cloudKitStatusText(isAutomatic: false, skippedReason: nil)
        XCTAssertFalse(unknown.contains("automatic"))
    }

    // MARK: - #3 週／月摘要口徑

    private struct SummaryFixture {
        let family: Family
        let child: UserProfile
        let sibling: UserProfile
    }

    private func makeSummaryFixture(in context: ModelContext) throws -> SummaryFixture {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "figure.child")
        let sibling = UserProfile(family: family, name: "沛沛", role: .child, avatarName: "star")
        context.insert(child)
        context.insert(sibling)
        try context.save()
        return SummaryFixture(family: family, child: child, sibling: sibling)
    }

    /// 一般任務（有 assignment）已通過。
    @discardableResult
    private func insertApprovedTask(
        for child: UserProfile, family: Family, reviewedAt: Date, in context: ModelContext
    ) -> TaskInstance {
        let template = TaskTemplate(
            family: family, title: "刷牙", iconName: "mouth", category: .hygiene, difficulty: .easy
        )
        context.insert(template)
        let assignment = TaskAssignment(template: template, assignedTo: child, recurrenceRule: .daily)
        context.insert(assignment)
        let instance = TaskInstance(assignment: assignment, date: reviewedAt)
        instance.status = .approved
        instance.reviewedAt = reviewedAt
        instance.pointsAwarded = 1
        context.insert(instance)
        return instance
    }

    /// 補救任務（沒有 assignment、掛在 makeupChild）已通過。
    @discardableResult
    private func insertApprovedMakeup(for child: UserProfile, reviewedAt: Date, in context: ModelContext) -> TaskInstance {
        let instance = TaskInstance(makeupFor: child, title: "收玩具", pointValue: 2, date: reviewedAt)
        instance.status = .approved
        instance.reviewedAt = reviewedAt
        context.insert(instance)
        return instance
    }

    func testWeeklyApprovedTasksCountMakeupForChildFilterAndEveryone() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try makeSummaryFixture(in: context)
        let now = Date()
        let weekStart = ActivitySummary.weekStart(now: now)

        insertApprovedTask(for: fixture.child, family: fixture.family, reviewedAt: now, in: context)
        insertApprovedMakeup(for: fixture.child, reviewedAt: now, in: context)
        insertApprovedTask(for: fixture.sibling, family: fixture.family, reviewedAt: now, in: context)
        // 窗口外（起點前 1 秒）與尚未通過的都不算。
        insertApprovedTask(for: fixture.child, family: fixture.family,
                           reviewedAt: weekStart.addingTimeInterval(-1), in: context)
        let pending = insertApprovedMakeup(for: fixture.child, reviewedAt: now, in: context)
        pending.status = .submitted
        try context.save()

        let all = try context.fetch(FetchDescriptor<TaskInstance>())
        XCTAssertEqual(all.count, 5)

        // 小孩端（childFilter＝阿倢）：一般 1 ＋ 補救 1 ＝ 2（舊口徑只算到 1）。
        XCTAssertEqual(ActivitySummary.approvedTasks(in: all, from: weekStart, child: fixture.child).count, 2)
        // 家長端（不篩）：阿倢 2 ＋ 沛沛 1 ＝ 3——總覽卡片與明細頁走同一個函式。
        XCTAssertEqual(ActivitySummary.approvedTasks(in: all, from: weekStart).count, 3)
        XCTAssertEqual(ActivitySummary.approvedTasks(in: all, from: weekStart, child: fixture.sibling).count, 1)
        // 起點當下（>= start）算在內。
        XCTAssertEqual(ActivitySummary.approvedTasks(in: all, from: weekStart.addingTimeInterval(-1)).count, 4)
    }

    func testWeekStartIsDayAlignedSevenDaysBack() {
        let calendar = Calendar.current
        let now = Date()
        let start = ActivitySummary.weekStart(now: now, calendar: calendar)
        XCTAssertEqual(start, calendar.startOfDay(for: start), "起點必須落在 00:00")
        XCTAssertEqual(
            calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: now)).day,
            ActivitySummary.weekLookbackDays
        )
        // 同一天內任何時刻算出來的起點都一樣——總覽與明細頁才會給同一個數字。
        let laterToday = calendar.date(byAdding: .minute, value: 1, to: calendar.startOfDay(for: now))!
        XCTAssertEqual(ActivitySummary.weekStart(now: laterToday, calendar: calendar), start)
    }

    func testMonthlyRangeIsEndExclusiveAndCountsMakeup() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try makeSummaryFixture(in: context)
        let calendar = Calendar.current
        let (start, end) = ActivitySummary.monthRange(containing: Date(), calendar: calendar)
        XCTAssertEqual(start, calendar.startOfMonth(for: Date()))
        XCTAssertEqual(calendar.dateComponents([.month], from: start, to: end).month, 1)

        insertApprovedMakeup(for: fixture.child, reviewedAt: start, in: context)                       // 月初 00:00 → 算
        insertApprovedTask(for: fixture.child, family: fixture.family, reviewedAt: end, in: context)   // 下月 00:00 → 不算
        insertApprovedTask(for: fixture.child, family: fixture.family,
                           reviewedAt: end.addingTimeInterval(-1), in: context)                        // 月底最後一秒 → 算
        try context.save()

        let all = try context.fetch(FetchDescriptor<TaskInstance>())
        XCTAssertEqual(ActivitySummary.approvedTasks(in: all, from: start, before: end, child: fixture.child).count, 2)
        XCTAssertEqual(ActivitySummary.approvedTasks(in: all, from: start, before: end).count, 2)
    }

    func testApprovedRedemptionsFilterByChildAndWindow() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let fixture = try makeSummaryFixture(in: context)
        let reward = Reward(family: fixture.family, title: "看卡通", iconName: "tv", cost: 10, tier: .small)
        context.insert(reward)
        let weekStart = ActivitySummary.weekStart()

        let approved = RewardRedemption(reward: reward, redeemedBy: fixture.child)
        approved.status = .approved
        context.insert(approved)
        let stillRequested = RewardRedemption(reward: reward, redeemedBy: fixture.child)
        context.insert(stillRequested)
        let old = RewardRedemption(reward: reward, redeemedBy: fixture.child)
        old.status = .approved
        old.requestedAt = weekStart.addingTimeInterval(-60)
        context.insert(old)
        let siblingApproved = RewardRedemption(reward: reward, redeemedBy: fixture.sibling)
        siblingApproved.status = .approved
        context.insert(siblingApproved)
        try context.save()

        let all = try context.fetch(FetchDescriptor<RewardRedemption>())
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(ActivitySummary.approvedRedemptions(in: all, from: weekStart, child: fixture.child).count, 1)
        XCTAssertEqual(ActivitySummary.approvedRedemptions(in: all, from: weekStart).count, 2)
    }

    // MARK: - #4 PIN 冷卻策略（兩個閘門共用）

    func testCooldownEscalatesFromThirdFailureAndCaps() {
        XCTAssertNil(PINLockoutPolicy.cooldownSeconds(afterAttempt: 1))
        XCTAssertNil(PINLockoutPolicy.cooldownSeconds(afterAttempt: 2))
        XCTAssertEqual(PINLockoutPolicy.cooldownSeconds(afterAttempt: 3), 30)
        XCTAssertEqual(PINLockoutPolicy.cooldownSeconds(afterAttempt: 4), 60)
        XCTAssertEqual(PINLockoutPolicy.cooldownSeconds(afterAttempt: 5), 120)
        XCTAssertEqual(PINLockoutPolicy.cooldownSeconds(afterAttempt: 7), 480)
        XCTAssertEqual(PINLockoutPolicy.cooldownSeconds(afterAttempt: 8), 600)
        XCTAssertEqual(PINLockoutPolicy.cooldownSeconds(afterAttempt: 50), 600)
        XCTAssertEqual(PINLockoutPolicy.cooldownSeconds(afterAttempt: 1_000_000), 600, "不能溢位")
    }

    func testRegisterFailureNeverLocksPermanentlyAndResetsAfterAnHour() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var state = PINLockoutPolicy.State()

        state = PINLockoutPolicy.registerFailure(state, now: t0)
        XCTAssertEqual(state.attempts, 1)
        XCTAssertEqual(state.lockedUntilEpoch, 0)
        XCTAssertEqual(state.lastAttemptEpoch, t0.timeIntervalSince1970)
        XCTAssertEqual(PINLockoutPolicy.remainingAttemptsBeforeCooldown(state), 2)

        state = PINLockoutPolicy.registerFailure(state, now: t0.addingTimeInterval(5))
        XCTAssertEqual(state.attempts, 2)
        XCTAssertEqual(state.lockedUntilEpoch, 0)
        XCTAssertEqual(PINLockoutPolicy.remainingAttemptsBeforeCooldown(state), 1)

        // 第 3 次 → 30 秒冷卻，持久化的是「解鎖時刻」。
        let t3 = t0.addingTimeInterval(10)
        state = PINLockoutPolicy.registerFailure(state, now: t3)
        XCTAssertEqual(state.attempts, 3)
        XCTAssertEqual(state.lockedUntilEpoch, t3.addingTimeInterval(30).timeIntervalSince1970)
        XCTAssertNotNil(state.lockedUntil(now: t3.addingTimeInterval(20)))
        XCTAssertNil(state.lockedUntil(now: t3.addingTimeInterval(31)))
        XCTAssertEqual(PINLockoutPolicy.remainingAttemptsBeforeCooldown(state), 0)

        // 連錯 20 次（每次間隔 < 1 小時）也只是 10 分鐘冷卻，永遠不會永久鎖。
        var t = t3
        for _ in 0..<20 {
            t = t.addingTimeInterval(700)
            state = PINLockoutPolicy.registerFailure(state, now: t)
        }
        XCTAssertEqual(state.attempts, 23)
        XCTAssertEqual(state.lockedUntilEpoch, t.addingTimeInterval(600).timeIntervalSince1970)
        XCTAssertNil(state.lockedUntil(now: t.addingTimeInterval(601)))

        // 超過 1 小時沒再試 → 從第 1 次重新計，過期的冷卻也一併清掉。
        let later = t.addingTimeInterval(3601)
        state = PINLockoutPolicy.registerFailure(state, now: later)
        XCTAssertEqual(state.attempts, 1)
        XCTAssertEqual(state.lockedUntilEpoch, 0)
        XCTAssertEqual(PINLockoutPolicy.remainingAttemptsBeforeCooldown(state), 2)
    }

    func testLegacyPermanentLockBecomesOneTenMinuteCooldown() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let locked = PINLockoutPolicy.State(attempts: 5)
        let migrated = PINLockoutPolicy.migratingLegacyPermanentLock(locked, legacyLocked: true, now: now)
        XCTAssertEqual(migrated.lockedUntilEpoch, now.addingTimeInterval(600).timeIntervalSince1970)
        XCTAssertNotNil(migrated.lockedUntil(now: now.addingTimeInterval(599)))
        XCTAssertNil(migrated.lockedUntil(now: now.addingTimeInterval(601)))

        let untouched = PINLockoutPolicy.State(attempts: 1)
        XCTAssertEqual(PINLockoutPolicy.migratingLegacyPermanentLock(untouched, legacyLocked: false, now: now), untouched)
    }

    func testPersistedKeysAreSharedAndClearable() {
        // 兩個閘門與設定頁「刪除所有家庭資料」必須用同一組 key（1.12.2 定案的
        // 三個，加上要遷移掉的舊永久鎖旗標）。
        XCTAssertEqual(PINLockoutPolicy.attemptsKey, "pinAttempts")
        XCTAssertEqual(PINLockoutPolicy.lockedUntilKey, "pinLockedUntilEpoch")
        XCTAssertEqual(PINLockoutPolicy.lastAttemptKey, "pinLastAttemptEpoch")
        XCTAssertEqual(PINLockoutPolicy.legacyPermanentLockKey, "pinPermanentLock")

        let suite = "ParentManagementFixTests.PINLockout"
        let defaults = try! XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(4, forKey: PINLockoutPolicy.attemptsKey)
        defaults.set(1.0, forKey: PINLockoutPolicy.lockedUntilKey)
        defaults.set(2.0, forKey: PINLockoutPolicy.lastAttemptKey)
        defaults.set(true, forKey: PINLockoutPolicy.legacyPermanentLockKey)
        PINLockoutPolicy.clearPersistedState(in: defaults)
        XCTAssertNil(defaults.object(forKey: PINLockoutPolicy.attemptsKey))
        XCTAssertNil(defaults.object(forKey: PINLockoutPolicy.lockedUntilKey))
        XCTAssertNil(defaults.object(forKey: PINLockoutPolicy.lastAttemptKey))
        XCTAssertNil(defaults.object(forKey: PINLockoutPolicy.legacyPermanentLockKey))
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: - #7 檔案匯入版本閘門

    func testSnapshotVersionProbeGatesNewerExports() {
        func export(version: Int) -> Data {
            Data("{\"version\": \(version), \"familyName\": \"x\", \"fieldFromTheFuture\": true}".utf8)
        }
        let current = FamilySnapshotData.currentVersion
        XCTAssertTrue(SnapshotVersionProbe.isFromNewerApp(export(version: current + 1)))
        XCTAssertFalse(SnapshotVersionProbe.isFromNewerApp(export(version: current)))
        XCTAssertFalse(SnapshotVersionProbe.isFromNewerApp(export(version: 1)))
        XCTAssertEqual(SnapshotVersionProbe.version(of: export(version: 9)), 9)

        // 沒有 version 欄位／不是 JSON：交給完整解碼去報「格式不正確」，閘門不擋。
        XCTAssertFalse(SnapshotVersionProbe.isFromNewerApp(Data("{}".utf8)))
        XCTAssertNil(SnapshotVersionProbe.version(of: Data("not json".utf8)))
        XCTAssertFalse(SnapshotVersionProbe.isFromNewerApp(Data("not json".utf8)))
    }
}
