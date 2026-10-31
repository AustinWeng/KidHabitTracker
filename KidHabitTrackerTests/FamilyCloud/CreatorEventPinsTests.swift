import XCTest
@testable import KidHabitTracker

/// 1.17.2 X1 C1：建立者修剪 A／已決定時保留「還在 active 成員記錄上的 id」（`CreatorEventPins`）。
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

    /// active 超過一輪的讀取上限（20 位）：一定有人這一輪沒讀 → 整輪不修剪。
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

    // MARK: - 工具

    private func recordName(_ memberId: String) -> String { "family-\(code)-m-\(memberId)" }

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
}
