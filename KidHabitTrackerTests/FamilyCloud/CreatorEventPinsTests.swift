import XCTest
@testable import KidHabitTracker

/// 1.17.2 X1 C1／C3：建立者修剪 A／已決定時保留「還在 active 成員記錄上的 id」（`CreatorEventPins`），
/// 以及用本機鏡像補回被舊版建立者剪掉的已保留 id（`CreatorEventPins.restoringPinned`）。
/// 設計：`DESIGN_sync_followups.md` 第 1 節 (c)、(e) 第 2 點。
final class CreatorEventPinsTests: XCTestCase {

    private let code = "PINSCODE01"
    private let epoch = "ep-1"
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let childA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!

    // MARK: - make：何時保留、保留哪些

    /// 全部 active 成員都讀到：保留集合＝候選事件的 id。
    func testAllActiveRecordsReadKeepsTheCandidateIds() {
        let roster = roster(active: ["m1", "m2"])
        let e1 = event("adj:1"), e2 = event("adj:2")
        var plan = MemberMergeGate.MergePlan()
        plan.candidates = [dated(e1), dated(e2)]
        let batch = fetch(found: ["m1": [e1], "m2": [e2]])
        XCTAssertEqual(CreatorEventPins.make(roster: roster, batch: batch, plan: plan), .keep([e1.id, e2.id]))
    }

    /// active 成員的記錄不在（離開、換 Apple ID）：他的記錄上沒有東西可保留，照常修剪其餘。
    func testMissingActiveRecordStillKeeps() {
        let roster = roster(active: ["m1", "m2"])
        let e1 = event("adj:1")
        var plan = MemberMergeGate.MergePlan()
        plan.candidates = [dated(e1)]
        let batch = fetch(found: ["m1": [e1]], missing: ["m2"])
        XCTAssertEqual(CreatorEventPins.make(roster: roster, batch: batch, plan: plan), .keep([e1.id]))
    }

    /// 有一位 active 成員這一輪讀取被略過（離線、限流）：不知道他的記錄上有什麼 → 整輪不修剪。
    func testSkippedActiveMemberSuspendsPruning() {
        let roster = roster(active: ["m1", "m2"])
        let e1 = event("adj:1")
        var plan = MemberMergeGate.MergePlan()
        plan.candidates = [dated(e1)]
        var batch = fetch(found: ["m1": [e1]])
        batch.skipped = [MemberRecordStore.SkippedMember(recordName: recordName("m2"), reason: "busy")]
        XCTAssertEqual(CreatorEventPins.make(roster: roster, batch: batch, plan: plan), .suspend)
    }

    /// active 超過一輪的讀取上限（20 位）：一定有人這一輪沒讀 → 整輪不修剪（`make`＝空狀態；有記憶時見
    /// `testMemoryOfAnUnreadMemberJoinsThePins`，輪流讀見 `FamilyRosterTests`）。
    func testMoreActiveMembersThanTheFetchLimitSuspendsPruning() {
        let names = (1...(FamilyRoster.maxFetchTargets + 1)).map { "m\($0)" }
        let roster = roster(active: names)
        let targets = roster.fetchTargets
        XCTAssertEqual(targets.count, FamilyRoster.maxFetchTargets, "前置：一輪只讀 20 位")
        var batch = MemberRecordStore.BatchFetch()
        batch.found = targets.map { record(name: $0, events: []) }
        XCTAssertEqual(CreatorEventPins.make(roster: roster, batch: batch, plan: MemberMergeGate.MergePlan()), .suspend)
    }

    /// 回傳的結果裡完全沒有某位 active 成員（三個桶子都找不到）：保守地整輪不修剪。
    func testActiveMemberAbsentFromEveryBucketSuspendsPruning() {
        let roster = roster(active: ["m1", "m2"])
        let batch = fetch(found: ["m1": []])
        XCTAssertEqual(CreatorEventPins.make(roster: roster, batch: batch, plan: MemberMergeGate.MergePlan()), .suspend)
    }

    /// 這台的身分這一輪拿不到（關卡 (a) 全部 `identityUnknown`）：誰的事件都沒進候選 → 整輪不修剪。
    func testUnknownSelfSuspendsPruning() {
        let roster = roster(active: ["m1"])
        let e1 = event("adj:1")
        var plan = MemberMergeGate.MergePlan()
        plan.skipped = [MemberMergeGate.SkipNote(memberId: nil, recordName: recordName("m1"), reason: .identityUnknown)]
        let batch = fetch(found: ["m1": [e1]])
        XCTAssertEqual(CreatorEventPins.make(roster: roster, batch: batch, plan: plan), .suspend)
    }

    /// pending 的記錄帶著 id：不算進保留集合（任何知道代碼的人都建得出 pending 記錄，算進來就能把 A 釘滿）。
    func testPendingRecordIdsAreNotPinned() {
        let roster = roster(active: ["m1"], pending: ["p1"])
        let e1 = event("adj:1"), stolen = event("asg:stolen:award")
        var plan = MemberMergeGate.MergePlan()
        plan.candidates = [dated(e1)]
        plan.skipped = [MemberMergeGate.SkipNote(memberId: "p1", recordName: recordName("p1"), reason: .pendingApproval)]
        let batch = fetch(found: ["m1": [e1], "p1": [stolen]])
        XCTAssertEqual(CreatorEventPins.make(roster: roster, batch: batch, plan: plan), .keep([e1.id]))
    }

    /// 佔著 active 成員名字、身分驗證不過的記錄（搶名）：事件不算。
    func testIdentityMismatchRecordIdsAreNotPinned() {
        let roster = roster(active: ["m1"])
        let squatted = event("asg:squat:award")
        var plan = MemberMergeGate.MergePlan()
        plan.skipped = [MemberMergeGate.SkipNote(memberId: "intruder", recordName: recordName("m1"),
                                                 reason: .identityMismatch("creator-vs-memberid"))]
        let batch = fetch(found: ["m1": [squatted]])
        XCTAssertEqual(CreatorEventPins.make(roster: roster, batch: batch, plan: plan), .keep([]))
    }

    /// active 成員的記錄比這台新（needsUpgrade，整筆略過、事件不進候選）：記錄上的 id 照樣保留。
    func testNewerAppActiveRecordIdsArePinnedFromTheRecord() {
        let roster = roster(active: ["m1"])
        let onRecord = event("adj:newer")
        var plan = MemberMergeGate.MergePlan()
        plan.skipped = [MemberMergeGate.SkipNote(memberId: "m1", recordName: recordName("m1"), reason: .needsUpgrade)]
        let batch = fetch(found: ["m1": [onRecord]])
        XCTAssertEqual(CreatorEventPins.make(roster: roster, batch: batch, plan: plan), .keep([onRecord.id]))
    }

    /// 沒有任何成員（名單空）：照舊只看天數修剪。
    func testNoMembersKeepsNothing() {
        XCTAssertEqual(CreatorEventPins.make(roster: FamilyRoster(), batch: MemberRecordStore.BatchFetch(),
                                             plan: MemberMergeGate.MergePlan()), .keep([]))
    }

    // MARK: - 1.17.3（審查 P3-2）：decide——輪流讀、保留記憶、lapsed

    /// 這一輪沒讀到的 active 成員有記憶：記憶裡的 id 進保留集合（不再整輪 `.suspend`），診斷 `pins=memory:1`。
    func testMemoryOfAnUnreadMemberJoinsThePins() {
        let roster = roster(active: ["m1", "m2"])
        let e1 = event("adj:1"), old = event("adj:old")
        var plan = MemberMergeGate.MergePlan()
        plan.candidates = [dated(e1)]
        plan.skipped = [verifiedNote("m1")]
        let batch = fetch(found: ["m1": [e1]])
        let state = PinState(memory: ["m2": PinState.Memory(ids: [old.id], readAt: t0.addingTimeInterval(-86_400))])
        let decision = CreatorEventPins.decide(roster: roster, targets: [recordName("m1")], batch: batch, plan: plan,
                                               state: state, now: t0)
        XCTAssertEqual(decision.pinning, .keep([e1.id, old.id]))
        XCTAssertEqual(decision.diagnostic, "pins=memory:1")
        XCTAssertEqual(decision.state.memory["m2"]?.ids, [old.id], "沒讀到：記憶不變")
        XCTAssertEqual(decision.state.memory["m1"], PinState.Memory(ids: [e1.id], readAt: t0), "讀到：記憶換成這一輪的")
    }

    /// 沒讀到、沒有記憶：第一次沒讀到起 30 天內整輪 `.suspend`（`pins=suspend(unread)`），滿 30 天 → lapsed（不擋、
    /// 保留集合裡沒有他的 id）。`firstMissedAt` 記第一次的時間，之後不覆寫。
    func testUnreadMemberWithoutMemorySuspendsThirtyDaysThenLapses() {
        let roster = roster(active: ["m1", "m2"])
        let e1 = event("adj:1")
        var plan = MemberMergeGate.MergePlan()
        plan.candidates = [dated(e1)]
        plan.skipped = [verifiedNote("m1")]
        var batch = fetch(found: ["m1": [e1]])
        batch.skipped = [MemberRecordStore.SkippedMember(recordName: recordName("m2"), reason: "busy")]
        let targets = [recordName("m1"), recordName("m2")]

        let first = CreatorEventPins.decide(roster: roster, targets: targets, batch: batch, plan: plan,
                                            state: PinState(), now: t0)
        XCTAssertEqual(first.pinning, .suspend)
        XCTAssertEqual(first.diagnostic, "pins=suspend(unread)")
        XCTAssertEqual(first.state.firstMissedAt["m2"], t0)

        let day29 = CreatorEventPins.decide(roster: roster, targets: targets, batch: batch, plan: plan,
                                            state: first.state, now: t0.addingTimeInterval(29 * 86_400))
        XCTAssertEqual(day29.pinning, .suspend, "未滿 30 天")
        XCTAssertEqual(day29.state.firstMissedAt["m2"], t0, "第一次的時間不覆寫")

        let day30 = CreatorEventPins.decide(roster: roster, targets: targets, batch: batch, plan: plan,
                                            state: day29.state, now: t0.addingTimeInterval(30 * 86_400))
        XCTAssertEqual(day30.pinning, .keep([e1.id]), "滿 30 天：不擋，他的 id 不在保留集合")
        XCTAssertEqual(day30.diagnostic, "pins=lapsed:1")
    }

    /// 讀到一次就清掉 `firstMissedAt`、建立記憶；missing（記錄不在）記成空集合。
    func testReadingOnceClearsFirstMissedAtAndMissingRemembersNothing() {
        let roster = roster(active: ["m1", "m2"])
        let e1 = event("adj:1")
        var plan = MemberMergeGate.MergePlan()
        plan.candidates = [dated(e1)]
        plan.skipped = [verifiedNote("m1")]
        let batch = fetch(found: ["m1": [e1]], missing: ["m2"])
        let state = PinState(firstMissedAt: ["m1": t0.addingTimeInterval(-10 * 86_400),
                                             "m2": t0.addingTimeInterval(-40 * 86_400)])
        let decision = CreatorEventPins.decide(roster: roster, targets: [recordName("m1"), recordName("m2")],
                                               batch: batch, plan: plan, state: state, now: t0)
        XCTAssertEqual(decision.pinning, .keep([e1.id]))
        XCTAssertNil(decision.diagnostic)
        XCTAssertTrue(decision.state.firstMissedAt.isEmpty, "讀到（found 或 missing）就清掉")
        XCTAssertEqual(decision.state.memory["m2"], PinState.Memory(ids: [], readAt: t0), "記錄不在：沒東西可保留")
        XCTAssertEqual(decision.state.memory["m1"]?.ids, [e1.id])
    }

    /// 不再是 active 的成員（移除、回到 pending）：記憶與 `firstMissedAt` 刪掉；不在名單上的嘗試時間也刪掉。
    func testMembersNoLongerActiveAreForgotten() {
        let members = [
            FamilyRosterPayload.Member(memberId: "m1", recordName: recordName("m1"), status: MemberRosterStatus.active,
                                       firstSeenAt: t0),
            FamilyRosterPayload.Member(memberId: "gone", recordName: recordName("gone"), status: MemberRosterStatus.removed,
                                       firstSeenAt: t0),
            FamilyRosterPayload.Member(memberId: "back", recordName: recordName("back"), status: MemberRosterStatus.pending,
                                       firstSeenAt: t0),
        ]
        let roster = FamilyRoster(FamilyRosterPayload(members: members))
        let memory = PinState.Memory(ids: [UUID()], readAt: t0)
        let state = PinState(lastAttemptedAt: ["gone": t0, "back": t0, "stranger": t0],
                             memory: ["gone": memory, "back": memory, "stranger": memory],
                             firstMissedAt: ["gone": t0, "back": t0])
        var plan = MemberMergeGate.MergePlan()
        plan.skipped = [verifiedNote("m1")]
        let decision = CreatorEventPins.decide(roster: roster, targets: [recordName("m1")],
                                               batch: fetch(found: ["m1": []]), plan: plan, state: state, now: t0)
        XCTAssertEqual(Set(decision.state.memory.keys), ["m1"], "只留 active 的記憶")
        XCTAssertTrue(decision.state.firstMissedAt.isEmpty)
        XCTAssertEqual(Set(decision.state.lastAttemptedAt.keys), ["m1", "back"], "removed 與不在名單上的嘗試時間刪掉")
        XCTAssertEqual(decision.state.lastAttemptedAt["m1"], t0, "這一輪嘗試讀的記成 now")
    }

    /// 身分不符的記錄（佔著 active 成員的名字）：照現行算「讀到」、事件不算，記憶不變。
    func testIdentityMismatchDoesNotUpdateTheMemory() {
        let roster = roster(active: ["m1"])
        let squatted = event("asg:squat:award"), remembered = event("adj:remembered")
        var plan = MemberMergeGate.MergePlan()
        plan.skipped = [MemberMergeGate.SkipNote(memberId: "m1", recordName: recordName("m1"),
                                                 reason: .identityMismatch("creator-vs-memberid"))]
        let state = PinState(memory: ["m1": PinState.Memory(ids: [remembered.id], readAt: t0.addingTimeInterval(-60))])
        let decision = CreatorEventPins.decide(roster: roster, targets: [recordName("m1")],
                                               batch: fetch(found: ["m1": [squatted]]), plan: plan, state: state, now: t0)
        XCTAssertEqual(decision.pinning, .keep([]), "搶名記錄上的 id 不算")
        XCTAssertEqual(decision.state.memory["m1"]?.ids, [remembered.id], "記憶不變")
    }

    /// active 成員的記錄比這台新（needsUpgrade）：記錄上的 id 進保留集合（現行），也進記憶。
    func testNeedsUpgradeRecordIdsGoIntoTheMemory() {
        let roster = roster(active: ["m1"])
        let onRecord = event("adj:newer")
        var plan = MemberMergeGate.MergePlan()
        plan.skipped = [MemberMergeGate.SkipNote(memberId: "m1", recordName: recordName("m1"), reason: .needsUpgrade)]
        let decision = CreatorEventPins.decide(roster: roster, targets: [recordName("m1")],
                                               batch: fetch(found: ["m1": [onRecord]]), plan: plan,
                                               state: PinState(), now: t0)
        XCTAssertEqual(decision.pinning, .keep([onRecord.id]))
        XCTAssertEqual(decision.state.memory["m1"]?.ids, [onRecord.id])
    }

    /// 這台身分拿不到：`.suspend`（`pins=suspend(no-identity)`），記憶與 `firstMissedAt` 都不動。
    func testUnknownSelfSuspendsWithoutTouchingTheMemory() {
        let roster = roster(active: ["m1"])
        var plan = MemberMergeGate.MergePlan()
        plan.skipped = [MemberMergeGate.SkipNote(memberId: nil, recordName: recordName("m1"), reason: .identityUnknown)]
        let state = PinState(memory: ["m1": PinState.Memory(ids: [UUID()], readAt: t0)])
        let decision = CreatorEventPins.decide(roster: roster, targets: [recordName("m1")],
                                               batch: fetch(found: ["m1": []]), plan: plan, state: state, now: t0)
        XCTAssertEqual(decision.pinning, .suspend)
        XCTAssertEqual(decision.diagnostic, "pins=suspend(no-identity)")
        XCTAssertEqual(decision.state.memory, state.memory)
    }

    /// 三參數的 `make` ＝ 空狀態、targets＝`roster.fetchTargets` 的 `decide`（1.17.2 的行為）。
    func testMakeIsDecideWithAnEmptyState() {
        let names = (1...(FamilyRoster.maxFetchTargets + 1)).map { "m\($0)" }
        let roster = roster(active: names)
        var batch = MemberRecordStore.BatchFetch()
        batch.found = roster.fetchTargets.map { record(name: $0, events: []) }
        let decision = CreatorEventPins.decide(roster: roster, targets: roster.fetchTargets, batch: batch,
                                               plan: MemberMergeGate.MergePlan(), state: PinState(), now: t0)
        XCTAssertEqual(decision.pinning, CreatorEventPins.make(roster: roster, batch: batch, plan: MemberMergeGate.MergePlan()))
        XCTAssertEqual(decision.pinning, .suspend)
    }

    // MARK: - FamilyRecordExtras.prune(pinning:)

    /// applied／decided 各三筆都是 121 天前：`.keep([id1])` → 只剩 id1；`.suspend` → 三筆都在；預設 → 全剪。
    func testPruneHonoursPinning() {
        let now = t0
        let today = ExtDay.day(for: now)
        let ids = (0..<3).map { _ in UUID() }
        var base = FamilyRecordExtras()
        for id in ids {
            base.applied.insert(id, firstSeenDay: today - 121)
            base.decided.record(id, .skipped, day: today - 121)
        }

        var kept = base
        kept.prune(now: now, pinning: .keep([ids[0]]))
        XCTAssertEqual(Set(kept.applied.entries.keys), [ids[0]], "保留集合裡的 id 不修剪")
        XCTAssertEqual(Set(kept.decided.entries.keys), [ids[0]], "已決定同一條規則")

        var suspended = base
        suspended.prune(now: now, pinning: .suspend)
        XCTAssertEqual(Set(suspended.applied.entries.keys), Set(ids), ".suspend 這一輪 A 不修剪")
        XCTAssertEqual(Set(suspended.decided.entries.keys), Set(ids), ".suspend 這一輪已決定不修剪")

        var legacy = base
        legacy.prune(now: now)
        XCTAssertTrue(legacy.applied.entries.isEmpty, "預設＝舊行為（只看天數）")
        XCTAssertTrue(legacy.decided.entries.isEmpty)
    }

    /// `.suspend` 只停 A／已決定：全勤暫存器與刪除紀錄照舊修剪。
    func testSuspendStillPrunesTheRegisterAndTheDeletionLog() {
        let now = t0
        var extras = FamilyRecordExtras()
        extras.deletionLog = [DeletionLogEntry(kind: "profile", entityId: UUID().uuidString,
                                               deletedAt: now.addingTimeInterval(-40 * 86_400),
                                               title: "舊的", byMemberId: "m1",
                                               publishedAt: now.addingTimeInterval(-40 * 86_400))]
        extras.prune(now: now, pinning: .suspend)
        XCTAssertTrue(extras.deletionLog.isEmpty, "刪除紀錄 30 天照舊修剪")
    }

    // MARK: - C3：鏡像補回

    /// 舊版建立者把還在記錄上的 id 剪掉：這台鏡像（同一個 epoch）有它 → 補回，天數沿用鏡像。
    func testPinnedIdMissingFromTheRecordIsRestoredFromTheMirror() {
        let pinned = UUID(), unpinned = UUID(), decidedPinned = UUID()
        var mirrorApplied = AppliedStarEventSet()
        mirrorApplied.insert(pinned, firstSeenDay: 100)
        mirrorApplied.insert(unpinned, firstSeenDay: 100)
        var mirrorDecided = DecidedStarEventSet()
        mirrorDecided.record(decidedPinned, .skipped, day: 101)
        let mirror = AppliedMirror(epoch: epoch, applied: mirrorApplied, decided: mirrorDecided, savedAt: t0)

        let restored = CreatorEventPins.restoringPinned(applied: AppliedStarEventSet(), decided: DecidedStarEventSet(),
                                                        mirror: mirror, epoch: epoch,
                                                        pinning: .keep([pinned, decidedPinned]))
        XCTAssertEqual(restored.applied.entries, [pinned: 100], "只補保留集合裡的，天數沿用鏡像")
        XCTAssertEqual(restored.decided.entries[decidedPinned], DecidedStarEventSet.Entry(decision: .skipped, day: 101))
    }

    /// 鏡像是別的 epoch、或這一輪 `.suspend`：不補（鏡像只對同一份 A 有意義；suspend 時本來就不修剪）。
    func testMirrorFromAnotherEpochOrSuspendRestoresNothing() {
        let pinned = UUID()
        var mirrorApplied = AppliedStarEventSet()
        mirrorApplied.insert(pinned, firstSeenDay: 100)
        let other = AppliedMirror(epoch: "ep-old", applied: mirrorApplied, savedAt: t0)
        let fromOther = CreatorEventPins.restoringPinned(applied: AppliedStarEventSet(), decided: DecidedStarEventSet(),
                                                         mirror: other, epoch: epoch, pinning: .keep([pinned]))
        XCTAssertTrue(fromOther.applied.entries.isEmpty)
        let same = AppliedMirror(epoch: epoch, applied: mirrorApplied, savedAt: t0)
        let suspended = CreatorEventPins.restoringPinned(applied: AppliedStarEventSet(), decided: DecidedStarEventSet(),
                                                         mirror: same, epoch: epoch, pinning: .suspend)
        XCTAssertTrue(suspended.applied.entries.isEmpty)
    }

    /// 記錄上已經有的不動（天數不被鏡像覆寫）。
    func testIdStillOnTheRecordKeepsItsRecordDay() {
        let pinned = UUID()
        var recordApplied = AppliedStarEventSet()
        recordApplied.insert(pinned, firstSeenDay: 90)
        var mirrorApplied = AppliedStarEventSet()
        mirrorApplied.insert(pinned, firstSeenDay: 100)
        let mirror = AppliedMirror(epoch: epoch, applied: mirrorApplied, savedAt: t0)
        let restored = CreatorEventPins.restoringPinned(applied: recordApplied, decided: DecidedStarEventSet(),
                                                        mirror: mirror, epoch: epoch, pinning: .keep([pinned]))
        XCTAssertEqual(restored.applied.entries[pinned], 90)
    }

    /// C3 整合（planner）：舊版建立者剪掉了還在記錄上的 e、閒置成員用新的修改時間把 e 送回來——這一輪用鏡像補回 A，
    /// e 落在 skippedAlreadyApplied、V 不變，寫出去的 A 帶著 e（天數＝鏡像的）。
    func testPlannerDoesNotReapplyAPinnedIdRestoredFromTheMirror() throws {
        let e = StarEvent.general(src: "asg:idle:award", child: childA, dCur: 3, dTot: 3, ep: epoch, by: "m1",
                                  at: t0.addingTimeInterval(-125 * 86_400), now: t0)
        let mirrorDay = ExtDay.day(for: t0) - 122
        var mirrorApplied = AppliedStarEventSet()
        mirrorApplied.insert(e.id, firstSeenDay: mirrorDay)
        let mirror = AppliedMirror(epoch: epoch, applied: mirrorApplied, savedAt: t0.addingTimeInterval(-86_400))
        let state = try serverState(stars: 13)
        let candidate = DatedStarEvent(event: e, serverSeenAt: t0.addingTimeInterval(-60))

        let restored = try CreatorPublishPlanner.plan(state: state,
                                                      content: roundContent(stars: 13, member: [candidate],
                                                                            pinning: .keep([e.id])),
                                                      context: publishContext(mirror: mirror))
        XCTAssertEqual(restored.values[childA]?.currentStars, 13, "C3：補回之後不再套用（V＝B）")
        XCTAssertTrue(restored.result.skippedAlreadyApplied.contains { $0.id == e.id })
        XCTAssertEqual(restored.extras.applied.entries[e.id], mirrorDay, "C3：寫出去的 A 帶著 e，天數沿用鏡像")

        // 對照：沒有鏡像（或保留集合裡沒有它）＝舊行為，e 被當成新事件再套用一次。
        let unrestored = try CreatorPublishPlanner.plan(state: state,
                                                        content: roundContent(stars: 13, member: [candidate],
                                                                              pinning: .keep([e.id])),
                                                        context: publishContext(mirror: nil))
        XCTAssertEqual(unrestored.values[childA]?.currentStars, 16, "對照：沒有鏡像時照舊再套用")
    }

    // MARK: - 1.17.3（審查 P3-8）：移出之後又重新允許

    /// 只收「pending、以前 active 過（`lastMergedAt` 有值）、身分驗證通過」的記錄：第一次加入的 pending、active、
    /// 身分不符的都不收。
    func testReallowedRecordsOnlyCoverPendingMembersThatWereActiveBefore() {
        let returning = FamilyRosterPayload.Member(memberId: "back", recordName: recordName("back"),
                                                   status: MemberRosterStatus.pending, firstSeenAt: t0,
                                                   lastMergedAt: t0.addingTimeInterval(-200 * 86_400))
        let newcomer = FamilyRosterPayload.Member(memberId: "new", recordName: recordName("new"),
                                                  status: MemberRosterStatus.pending, firstSeenAt: t0)
        let active = FamilyRosterPayload.Member(memberId: "m1", recordName: recordName("m1"),
                                                status: MemberRosterStatus.active, firstSeenAt: t0, lastMergedAt: t0)
        let roster = FamilyRoster(FamilyRosterPayload(members: [returning, newcomer, active]))
        let old = event("adj:old"), fresh = event("adj:fresh"), mine = event("adj:m1")
        var batch = fetch(found: ["back": [old], "new": [fresh], "m1": [mine]])
        batch.found = batch.found.map { dto in
            var copy = dto
            copy.modificationDate = t0.addingTimeInterval(-130 * 86_400)
            return copy
        }
        var plan = MemberMergeGate.MergePlan()
        plan.candidates = [dated(mine)]
        plan.skipped = [
            MemberMergeGate.SkipNote(memberId: "back", recordName: recordName("back"), reason: .pendingApproval),
            MemberMergeGate.SkipNote(memberId: "new", recordName: recordName("new"), reason: .pendingApproval),
        ]
        XCTAssertEqual(CreatorEventPins.reallowedRecords(roster: roster, batch: batch, plan: plan),
                       ["back": ReallowedRecord(modifiedAt: t0.addingTimeInterval(-130 * 86_400), eventIds: [old.id])])

        plan.skipped = [MemberMergeGate.SkipNote(memberId: "intruder", recordName: recordName("back"),
                                                 reason: .identityMismatch("creator-vs-memberid"))]
        XCTAssertTrue(CreatorEventPins.reallowedRecords(roster: roster, batch: batch, plan: plan).isEmpty,
                      "身分驗證不過的記錄不收")
    }

    /// 判斷表：只有「允許」真的把以前 active 過的 pending 成員轉回 active、而且那一版記錄已經超出接受窗口時，才把記錄上
    /// 不在 A／已決定的事件記成略過。
    func testReallowSettlementOnlySettlesStaleRecordsOfReturningMembers() {
        let applied = event("adj:applied"), decided = event("adj:decided"), loose = event("adj:loose")
        var appliedSet = AppliedStarEventSet()
        appliedSet.insert(applied.id, firstSeenDay: ExtDay.day(for: t0))
        var decidedSet = DecidedStarEventSet()
        decidedSet.record(decided.id, .applied, day: ExtDay.day(for: t0))
        let returning = FamilyRosterPayload.Member(memberId: "back", recordName: recordName("back"),
                                                   status: MemberRosterStatus.pending, firstSeenAt: t0,
                                                   lastMergedAt: t0.addingTimeInterval(-200 * 86_400))
        var newcomer = returning
        newcomer.lastMergedAt = nil
        let stale = ReallowedRecord(modifiedAt: t0.addingTimeInterval(-130 * 86_400),
                                    eventIds: [applied.id, decided.id, loose.id])
        var recent = stale
        recent.modifiedAt = t0.addingTimeInterval(-60 * 86_400)
        var undated = stale
        undated.modifiedAt = nil
        let activeNow = FamilyRoster.DecisionOutcome.changed(status: MemberRosterStatus.active)
        func settle(_ decision: FamilyRoster.Decision = .allow,
                    before: FamilyRosterPayload.Member? = returning,
                    outcome: FamilyRoster.DecisionOutcome = activeNow,
                    record: ReallowedRecord? = stale) -> Set<UUID> {
            CreatorEventPins.reallowSettlement(decision: decision, memberBefore: before, outcome: outcome,
                                               record: record, applied: appliedSet, decided: decidedSet,
                                               now: t0, retentionDays: AppliedStarEventSet.defaultRetentionDays)
        }
        XCTAssertEqual(settle(), [loose.id], "超出接受窗口、不在 A／已決定的那一筆")
        XCTAssertEqual(settle(before: newcomer), [], "第一次允許：§6 剛送上來的事件不碰")
        XCTAssertEqual(settle(record: recent), [], "那一版還在接受窗口內：已套用的還在 A，從這一輪起有 C1 保護")
        XCTAssertEqual(settle(record: undated), [], "沒有伺服器時間＝當成剛寫的")
        XCTAssertEqual(settle(record: nil), [], "這一輪沒讀到他的記錄")
        XCTAssertEqual(settle(.remove, outcome: .changed(status: MemberRosterStatus.removed)), [])
        XCTAssertEqual(settle(outcome: .unchanged(status: MemberRosterStatus.active)), [], "已經是 active（重複的決定）")
        XCTAssertEqual(settle(.reallow, outcome: .changed(status: MemberRosterStatus.pending)), [])
    }

    // MARK: - 工具

    private func recordName(_ memberId: String) -> String { "family-\(code)-m-\(memberId)" }

    /// 身分驗過、名單 active、只收事件的那一種判決（`plan.skipped` 裡的一筆；合併過內容的走 `plan.absorbed`）。
    private func verifiedNote(_ memberId: String) -> MemberMergeGate.SkipNote {
        MemberMergeGate.SkipNote(memberId: memberId, recordName: recordName(memberId), reason: .noContent)
    }

    private func roster(active: [String], pending: [String] = []) -> FamilyRoster {
        let members = active.map {
            FamilyRosterPayload.Member(memberId: $0, recordName: recordName($0), status: MemberRosterStatus.active,
                                       firstSeenAt: t0)
        } + pending.map {
            FamilyRosterPayload.Member(memberId: $0, recordName: recordName($0), status: MemberRosterStatus.pending,
                                       firstSeenAt: t0)
        }
        return FamilyRoster(FamilyRosterPayload(members: members))
    }

    private func event(_ src: String) -> StarEvent {
        StarEvent.general(src: src, child: childA, dCur: 1, dTot: 1, ep: epoch, by: "m1", at: t0, now: t0)
    }

    private func dated(_ event: StarEvent) -> DatedStarEvent { DatedStarEvent(event: event, serverSeenAt: t0) }

    private func record(name: String, events: [StarEvent]) -> MemberRecordDTO {
        var dto = MemberRecordDTO(recordName: name)
        dto.starEventsJSON = events.isEmpty ? nil : StarEvent.encodeList(events, encoder: MemberRecordCoder.encoder)
        return dto
    }

    private func fetch(found: [String: [StarEvent]], missing: [String] = []) -> MemberRecordStore.BatchFetch {
        var batch = MemberRecordStore.BatchFetch()
        batch.found = found.sorted { $0.key < $1.key }.map { record(name: recordName($0.key), events: $0.value) }
        batch.missing = missing.map(recordName)
        return batch
    }

    private func childSnapshot(stars: Int) -> FamilySnapshotData {
        let child = FamilySnapshotData.ChildSnap(
            id: childA, name: "小孩", avatarName: "bear",
            currentStars: stars, totalStarsEarned: stars,
            currentStreak: 0, longestStreak: 0, assignments: [],
            updatedAt: t0, streakUpdatedAt: t0, starsUpdatedAt: t0,
            lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
            bonusHistory: nil, birthDate: nil, gender: nil, growthRecords: nil)
        return FamilySnapshotData(
            version: 4, exportedAt: t0, familyName: "測試家庭",
            levelDefinitions: [], taskTemplates: [], rewards: [], children: [child],
            tombstones: nil, instances: nil, redemptions: nil, achievements: nil, penalties: nil,
            penaltyCapEnabled: true, penaltyCap: 5, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil,
            travelOwnerRecordName: nil)
    }

    private func publishContext(mirror: AppliedMirror?) -> CreatorPublishContext {
        CreatorPublishContext(code: code, deviceIdentifier: "_this_device", writer: "1.17.2(1)|_this_device",
                              now: t0, calendar: .current, syncStateToWrite: nil, mirror: mirror,
                              newEpoch: { "ep-new" })
    }

    /// 伺服器上的 family-<code>（epoch＝`epoch`、A 是空的＝舊版建立者已經剪掉了）解出來的狀態。
    private func serverState(stars: Int) throws -> CreatorServerState {
        let data = try JSONEncoder.snapshotEncoder.encode(childSnapshot(stars: stars))
        var extras = FamilyRecordExtras()
        extras.epoch = epoch
        extras.syncState = ExtSyncState(on: true, generation: 1, decidedAt: t0.addingTimeInterval(-200 * 86_400))
        extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: data)
        var record = FamilyRecordDTO(recordName: "family-\(code)")
        record.familyCode = code
        record.dataJSON = data
        record.modificationDate = t0.addingTimeInterval(-3_600)
        for (key, value) in extras.encodedFields() { record.ext[key] = value }
        return try CreatorServerState(record: record, context: publishContext(mirror: nil))
    }

    private func roundContent(stars: Int, member: [DatedStarEvent], pinning: EventPinning) -> CreatorRoundContent {
        let gate = MemberMergeGate.Context(
            code: code, me: "_creator", epoch: epoch, now: t0,
            localStars: [childA: StarsValue(currentStars: stars, totalStarsEarned: stars, starsUpdatedAt: t0)])
        return CreatorRoundContent(snapshot: childSnapshot(stars: stars), gate: gate,
                                   memberCandidates: member, eventPinning: pinning)
    }
}
