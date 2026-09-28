import XCTest
@testable import KidHabitTracker

/// 1.17 §12 第 7 列交接項 (2)（SYNC_PR7_DESIGN.md §3.2）：「匯入家庭資料」的星星差異
/// 記成 `import:` 事件。
///
/// | 驗收項 | 測試 |
/// |---|---|
/// | δ＝匯入後值−匯入前值；新小孩從 0/0 起算；沒變的不記 | `testComputeReturnsOnlyChangedChildrenAndTreatsNewChildrenAsFromZero` |
/// | recorder 未啟用（開關關閉／1.16 家庭）→ 一筆都不記 | `testRecorderOffImportRecordsNothing` |
/// | 已啟用 → `import:` 事件進 outbox 並 committed（下一輪同步會帶走） | `testImportDeltasBecomeCommittedImportEvents` |
@MainActor
final class ImportStarDeltaTests: XCTestCase {

    private let code = "IMPORTTEST"
    private var directory: URL!
    private var outbox: StarEventOutbox!
    private var savedState: Any?

    override func setUp() async throws {
        savedState = UserDefaults.standard.object(forKey: MemberSyncState.key(code: code))
        UserDefaults.standard.removeObject(forKey: MemberSyncState.key(code: code))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImportStarDeltaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: directory)
        StarEventRecorder.shared.configure(outbox: outbox)
        StarEventRecorder.shared.deactivate(code: code)
    }

    override func tearDown() async throws {
        StarEventRecorder.shared.deactivate(code: code)
        StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard)
        if let savedState {
            UserDefaults.standard.set(savedState, forKey: MemberSyncState.key(code: code))
        } else {
            UserDefaults.standard.removeObject(forKey: MemberSyncState.key(code: code))
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - δ 計算

    func testComputeReturnsOnlyChangedChildrenAndTreatsNewChildrenAsFromZero() {
        let unchanged = UUID()
        let edited = UUID()
        let imported = UUID()

        let before: [UUID: FamilyImportStarDelta.StarPair] = [
            unchanged: .init(cur: 10, tot: 20),
            edited: .init(cur: 5, tot: 30),
        ]
        let after: [UUID: FamilyImportStarDelta.StarPair] = [
            unchanged: .init(cur: 10, tot: 20),
            edited: .init(cur: 8, tot: 28),            // 匯入合併 newer-wins 改了值
            imported: .init(cur: 42, tot: 210),        // 匯入帶進來的新小孩：0/0 起算
        ]

        let deltas = FamilyImportStarDelta.compute(before: before, after: after)
        XCTAssertEqual(deltas.count, 2, "沒變的小孩不記")
        let byChild = Dictionary(uniqueKeysWithValues: deltas.map { ($0.child, $0) })
        XCTAssertEqual(byChild[edited]?.dCur, 3)
        XCTAssertEqual(byChild[edited]?.dTot, -2)
        XCTAssertEqual(byChild[imported]?.dCur, 42, "交接項 (2) 的事故本體：42 顆要靠事件傳出去")
        XCTAssertEqual(byChild[imported]?.dTot, 210)
    }

    // MARK: - 開關關閉：1.16 行為原封不動

    func testRecorderOffImportRecordsNothing() {
        let child = UUID()
        let recorded = FamilyImportStarDelta.recordAfterImport(
            before: [:], after: [child: .init(cur: 42, tot: 210)])
        XCTAssertEqual(recorded, 0, "未啟用時 `record` 第一行就 return")
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty)
    }

    // MARK: - 已啟用：import: 事件進 outbox 並 committed

    func testImportDeltasBecomeCommittedImportEvents() throws {
        StarEventRecorder.shared.activate(
            StarEventRecorder.Session(code: code, epoch: "ep-import", by: "_member_M"))
        let importedA = UUID()
        let importedB = UUID()

        let recorded = FamilyImportStarDelta.recordAfterImport(
            before: [importedB: .init(cur: 1, tot: 1)],
            after: [importedA: .init(cur: 42, tot: 210),
                    importedB: .init(cur: 1, tot: 1)])   // B 沒變 → 不記

        XCTAssertEqual(recorded, 1)
        let events = outbox.committedEvents(code: code)
        XCTAssertEqual(events.count, 1, "recordAfterImport 內部就 commit，事件立即可送")
        let event = try XCTUnwrap(events.first)
        XCTAssertTrue(event.src.hasPrefix("import:"), "§4.2 事件表：src = import:<uuid>，得到 \(event.src)")
        XCTAssertEqual(event.child, importedA)
        XCTAssertEqual(event.dCur, 42)
        XCTAssertEqual(event.dTot, 210)
        XCTAssertEqual(event.ep, "ep-import")
        XCTAssertEqual(event.by, "_member_M")
        // 「匯入後同步被觸發」的機器面：committed 事件＝`pendingEvents()` 的內容，
        // 下一輪成員記錄寫入（PR5 既有管道）一定帶走；applyImport 尾端的既有
        // `sync(...)` 呼叫（1.16 起就在）就是那一輪。
        XCTAssertEqual(StarEventRecorder.shared.pendingEvents().map(\.id), events.map(\.id))
    }
}
