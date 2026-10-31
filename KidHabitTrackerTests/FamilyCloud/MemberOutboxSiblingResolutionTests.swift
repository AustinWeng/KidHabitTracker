import XCTest
@testable import KidHabitTracker

/// 1.17.2 X1 C2：成員 outbox 的「兄弟裝置已處理」規則（`MemberOutboxResolution.resolvedBySibling`）與
/// 第一次上傳時間（`StoredStarEvent.upAt`、`StarEventOutbox.markUploaded`）。
/// 設計：`DESIGN_sync_followups.md` 第 1 節 (c) C2、(e) 第 3、4 點。
final class MemberOutboxSiblingResolutionTests: XCTestCase {

    private let code = "SIBLING001"
    private let epoch = "ep-1"
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let child = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemberOutboxSibling-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - resolvedBySibling：五個條件逐一做反例

    /// 正例：committed、上傳 91 天、記錄上沒有、A／已決定都沒有 → 視為兄弟裝置處理過。
    func testUploadedLongAgoAndGoneEverywhereIsResolved() {
        let item = stored("adj:1", upDaysAgo: 91)
        XCTAssertEqual(resolve([item]), [item.event.id])
    }

    /// 反例 1：沒有 upAt（從沒上傳過、或舊版 build 記的）→ 不動。
    func testNeverUploadedIsKept() {
        XCTAssertTrue(resolve([stored("adj:1", upDaysAgo: nil)]).isEmpty)
    }

    /// 反例 2：上傳才 89 天 → 不動（A 一定還記得它，不需要這條規則）。
    func testUploadedEightyNineDaysAgoIsKept() {
        XCTAssertTrue(resolve([stored("adj:1", upDaysAgo: 89)]).isEmpty)
    }

    /// 反例 3：還在記錄上 → 不動（還沒有結局，建立者那邊有保留集合擋著）。
    func testStillOnTheRecordIsKept() {
        let item = stored("adj:1", upDaysAgo: 120)
        XCTAssertTrue(resolve([item], recorded: [item.event.id]).isEmpty)
    }

    /// 反例 4：在 A 或已決定 → 不歸這條規則（`MemberOutboxResolution.resolve` 已經會清，而且要算「略過」提示）。
    func testAppliedOrDecidedIsLeftToTheRegularRule() {
        let applied = stored("adj:applied", upDaysAgo: 120)
        let decided = stored("adj:decided", upDaysAgo: 120)
        var appliedSet = AppliedStarEventSet()
        appliedSet.insert(applied.event.id, firstSeenDay: ExtDay.day(for: now))
        var decidedSet = DecidedStarEventSet()
        decidedSet.record(decided.event.id, .skipped, day: ExtDay.day(for: now))
        XCTAssertTrue(resolve([applied, decided], applied: appliedSet, decided: decidedSet).isEmpty)
    }

    /// 反例 5：pending（還在交易裡）→ 不動。
    func testPendingIsKept() {
        var item = stored("adj:1", upDaysAgo: 120)
        item.st = .pending
        XCTAssertTrue(resolve([item]).isEmpty)
    }

    /// F13：裝置時鐘被設到 2026 年以前 → 一律不動（拿它算齡會把全部判成「很久以前」）。
    func testClockBeforeTheEpochResolvesNothing() {
        let wrongNow = ExtDay.epochStart.addingTimeInterval(-86_400)
        let item = StoredStarEvent(event: event("adj:1"), st: .committed,
                                   upAt: wrongNow.addingTimeInterval(-200 * 86_400))
        XCTAssertTrue(MemberOutboxResolution.resolvedBySibling(stored: [item], recordedIds: [],
                                                               applied: AppliedStarEventSet(),
                                                               decided: DecidedStarEventSet(),
                                                               now: wrongNow).isEmpty)
    }

    // MARK: - 1.17.3（H4-4 3c）：「家長略過了 N 筆」不算已經不在的小孩

    /// 指向本機 store 裡已經不在的小孩的略過（建立者把永久刪除小孩的 held 事件以略過結案）照樣移除，但不算進
    /// `skippedIds`；還在的小孩照舊算。`knownChildIds` 沒給＝1.17.2 以前的行為（全部算）。
    func testSkippedEventsOfAChildNoLongerOnThisDeviceAreRemovedButNotCounted() {
        let gone = UUID()
        let mine = StarEvent.general(src: "adj:mine", child: child, dCur: 1, dTot: 1, ep: epoch, by: "_member_A",
                                     at: now, now: now)
        let orphan = StarEvent.general(src: "adj:orphan", child: gone, dCur: 1, dTot: 1, ep: epoch, by: "_member_A",
                                       at: now, now: now)
        let applied = StarEvent.general(src: "adj:applied", child: gone, dCur: 1, dTot: 1, ep: epoch, by: "_member_A",
                                        at: now, now: now)
        var appliedSet = AppliedStarEventSet()
        appliedSet.insert(applied.id, firstSeenDay: ExtDay.day(for: now))
        var decided = DecidedStarEventSet()
        decided.record(mine.id, .skipped, day: ExtDay.day(for: now))
        decided.record(orphan.id, .skipped, day: ExtDay.day(for: now))

        let filtered = MemberOutboxResolution.resolve(committed: [mine, orphan, applied], applied: appliedSet,
                                                      decided: decided, knownChildIds: [child])
        XCTAssertEqual(filtered.resolvedIds, [mine.id, orphan.id, applied.id], "移除照舊")
        XCTAssertEqual(filtered.skippedIds, [mine.id], "已經不在的小孩不算「家長略過」")

        let legacy = MemberOutboxResolution.resolve(committed: [mine, orphan, applied], applied: appliedSet,
                                                    decided: decided)
        XCTAssertEqual(legacy.skippedIds, [mine.id, orphan.id], "沒給 knownChildIds＝舊行為")
    }

    // MARK: - upAt 的線上格式與 markUploaded

    /// `up` 只在有值時寫出；舊檔（沒有 `up`）照樣解得開；寫出去的事件本身（成員記錄的格式）不含 `up`。
    func testUpAtIsALocalOnlyOptionalKey() throws {
        let plain = StoredStarEvent(event: event("adj:1"), st: .committed)
        let plainJSON = try XCTUnwrap(String(data: StarEventOutbox.encoder.encode(plain), encoding: .utf8))
        XCTAssertFalse(plainJSON.contains("\"up\""), "沒有值就不寫")

        let uploaded = StoredStarEvent(event: event("adj:2"), st: .committed, upAt: now)
        let data = try StarEventOutbox.encoder.encode(uploaded)
        XCTAssertTrue(try XCTUnwrap(String(data: data, encoding: .utf8)).contains("\"up\""))
        let decoded = try StarEventOutbox.decoder.decode(StoredStarEvent.self, from: data)
        XCTAssertEqual(decoded, uploaded, "一來一回不變（整秒）")

        let recordJSON = try XCTUnwrap(String(data: try XCTUnwrap(StarEvent.encodeList([decoded.event])), encoding: .utf8))
        XCTAssertFalse(recordJSON.contains("\"up\""), "成員記錄的事件格式不含 up")
    }

    /// 只填還沒有 upAt 的那幾筆（第一次上傳的時間不被之後的重寫蓋掉）；不在 ids 裡的不動。
    func testMarkUploadedOnlyFillsTheFirstUploadTime() throws {
        let outbox = StarEventOutbox(directory: directory)
        let a = event("adj:a"), b = event("adj:b"), c = event("adj:c")
        for item in [a, b, c] { try outbox.appendPending(item, code: code, epoch: epoch) }
        try outbox.commit(ids: [a.id, b.id, c.id], code: code)

        try outbox.markUploaded(ids: [a.id, b.id], at: now, code: code)
        try outbox.markUploaded(ids: [a.id, c.id], at: now.addingTimeInterval(86_400), code: code)

        let byId = Dictionary(uniqueKeysWithValues: outbox.allEvents(code: code).map { ($0.event.id, $0.upAt) })
        XCTAssertEqual(byId[a.id], now, "第一次的時間留著")
        XCTAssertEqual(byId[b.id], now)
        XCTAssertEqual(byId[c.id], now.addingTimeInterval(86_400), "c 第一次上傳是第二次那一輪")
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id).sorted { $0.uuidString < $1.uuidString },
                       [a.id, b.id, c.id].sorted { $0.uuidString < $1.uuidString }, "事件本身不變")
    }

    // MARK: - 工具

    private func event(_ src: String) -> StarEvent {
        StarEvent.general(src: src, child: child, dCur: 1, dTot: 1, ep: epoch, by: "_member_A",
                          at: now.addingTimeInterval(-100 * 86_400), now: now)
    }

    private func stored(_ src: String, upDaysAgo: Double?) -> StoredStarEvent {
        StoredStarEvent(event: event(src), st: .committed,
                        upAt: upDaysAgo.map { now.addingTimeInterval(-$0 * 86_400) })
    }

    private func resolve(_ items: [StoredStarEvent], recorded: Set<UUID> = [],
                         applied: AppliedStarEventSet = AppliedStarEventSet(),
                         decided: DecidedStarEventSet = DecidedStarEventSet()) -> Set<UUID> {
        MemberOutboxResolution.resolvedBySibling(stored: items, recordedIds: recorded,
                                                 applied: applied, decided: decided, now: now)
    }
}
