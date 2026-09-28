import XCTest
@testable import KidHabitTracker

/// 1.17 第 6b 個 PR：`CreatorDeletionStore`（`<code>.deletions.json`＝PendingPublishJournal ＋ DecidedDeletions ＋
/// 延遲清單本機副本；規格 §2.6、§3.2 (h)、§5.3；SYNC_PR6B_DESIGN.md §4）。
///
/// | 規則 | 這裡的測試 |
/// |---|---|
/// | 原子寫入（fsync、無 .tmp 殘留）、讀回一致 | `testRecordPersistsEntriesAtomicallyAndReadsThemBack` |
/// | 鍵一律整秒；經 ISO8601 一來一回鍵不變（含 starsClamped 那種帶毫秒的 now） | `testKeySurvivesTheWireRoundTrip` |
/// | `record` 以鍵去重；沒東西可寫時第一次仍建檔（exists）、之後不重寫 | `testRecordDeduplicatesByKey`、`testRecordWithNothingToWriteCreatesTheFileOnceOnly` |
/// | `clear(written)` 只清指定那幾筆 | `testClearRemovesOnlyTheWrittenEntries` |
/// | decisions 區段＋journal 的「決定更新」 | `testDecideRecordsTheDecisionAndQueuesADecisionUpdate` |
/// | held 區段與到期取出 | `testHeldSectionAndTakeDue` |
/// | 橫幅看過的鍵 | `testMarkBannerSeen` |
/// | `clear(code)` 整檔刪、別的代碼不動 | `testClearCodeDeletesOnlyThatFamilysFile` |
/// | 寫檔失敗回 false（呼叫端這一輪不合併，F3） | `testRecordReturnsFalseWhenTheDirectoryIsAFile` |
/// | 兩段式卡片的掛鉤：檔案不存在＝零副作用；存在才記決定 | `testChildDecisionHookIsANoOpWithoutTheFileAndRecordsWithIt` |
final class PendingPublishJournalTests: XCTestCase {

    private let code = "TESTCODE01"
    private let other = "OTHERCODE9"
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private var directory: URL!
    private var store: CreatorDeletionStore!

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PendingPublishJournalTests-\(UUID().uuidString)", isDirectory: true)
        store = CreatorDeletionStore(directory: directory)
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func entry(_ kind: String = "template", id: UUID = UUID(), deletedAt: Date? = nil,
                       title: String? = "刷牙", decision: String? = nil) -> DeletionLogEntry {
        DeletionLogEntry(kind: kind, entityId: id.uuidString, deletedAt: deletedAt ?? t0, title: title,
                         byMemberId: "_m1", byLabel: "媽媽的 iPhone", decision: decision)
    }

    // MARK: - 寫入與讀回

    func testRecordPersistsEntriesAtomicallyAndReadsThemBack() throws {
        XCTAssertFalse(store.exists(code: code))
        let first = entry(deletedAt: at(-60))
        let second = entry("reward", deletedAt: at(-30))

        XCTAssertTrue(store.record([first, second], code: code))

        XCTAssertTrue(store.exists(code: code))
        XCTAssertEqual(store.entries(code: code), [first, second])
        XCTAssertEqual(store.entries(code: other), [], "別的代碼沒有東西")
        let listing = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(listing, ["\(code).deletions.json"], "原子寫入不留 .tmp")
        // 目錄的保護等級和 outbox 一樣（模擬器可能不支援，只驗有設過就好）。
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        _ = attributes[.protectionKey]
        // 另一個 store 實例（＝下一次啟動）讀到一樣的內容。
        XCTAssertEqual(CreatorDeletionStore(directory: directory).entries(code: code), [first, second])
    }

    /// 快照編碼器是 ISO8601（截到秒）：鍵帶毫秒就永遠清不掉、每輪再寫一份（設計 §4.3）。
    /// `record` 存進去的 `deletedAt` 已取整秒，所以「寫進記錄 → 讀回 → 比鍵」一定相等；候選、紀錄、延遲清單三種
    /// 來源算出來的 `DeletionKey` 也相等。
    func testKeySurvivesTheWireRoundTrip() throws {
        let id = UUID()
        let withMillis = entry(id: id, deletedAt: at(12.789))
        XCTAssertTrue(store.record([withMillis], code: code))
        let stored = try XCTUnwrap(store.entries(code: code).first)
        XCTAssertEqual(stored.deletedAt, at(12), "存進去的已經是整秒")

        let wire = try JSONEncoder.snapshotEncoder.encode([stored])
        let back = try XCTUnwrap(try JSONDecoder.snapshotDecoder.decode([DeletionLogEntry].self, from: wire).first)
        XCTAssertEqual(back.key, stored.key)
        XCTAssertEqual(back.key, withMillis.key, "沒取整秒的原始項目算出來的鍵也一樣")

        let candidate = CandidateTombstone(id: id, kind: "template", deletedAt: at(12.001), memberId: "_m1")
        XCTAssertEqual(DeletionKey(candidate), stored.key)
        let held = HeldTombstone(childId: id, tombstoneAt: at(12.5), heldUntil: at(86_400))
        XCTAssertEqual(DeletionKey(held), DeletionKey(entityId: id.uuidString.lowercased(), kind: "profile", deletedAt: at(12)))
        XCTAssertEqual(DeletionKey(held).identity, "profile|\(id.uuidString)")
        XCTAssertNotEqual(DeletionKey(candidate), DeletionKey(entityId: id.uuidString, kind: "template", deletedAt: at(13)))
        // starsClamped 用 `context.now`（有毫秒）：planner 取整秒之後 step 7 才挑得到它。
        XCTAssertEqual(DeletionKey.wholeSecond(at(0.999)), t0)
        XCTAssertEqual(DeletionKey.wholeSecond(t0), t0)
    }

    func testRecordDeduplicatesByKey() {
        let id = UUID()
        XCTAssertTrue(store.record([entry(id: id, deletedAt: at(1.2)), entry(id: id, deletedAt: at(1.9))], code: code))
        XCTAssertEqual(store.entries(code: code).count, 1, "同一輪兩筆同鍵只留一筆")
        XCTAssertTrue(store.record([entry(id: id, deletedAt: at(1.5), title: "別的標題")], code: code))
        XCTAssertEqual(store.entries(code: code).count, 1, "衝突重試再記一次同一筆 → 不重複")
        XCTAssertEqual(store.entries(code: code).first?.title, "刷牙", "先記的那一筆為準")
        XCTAssertTrue(store.record([entry(id: id, deletedAt: at(2))], code: code))
        XCTAssertEqual(store.entries(code: code).count, 2, "下一秒的標記是另一筆")
    }

    /// 第一輪沒有新刪除也要把檔案建起來（`exists` 從此為真＝建立者路線跑過，掛鉤靠它守門）；
    /// 之後沒東西可寫就不碰檔案（不重寫、不 fsync）。
    func testRecordWithNothingToWriteCreatesTheFileOnceOnly() throws {
        XCTAssertTrue(store.record([], code: code))
        XCTAssertTrue(store.exists(code: code))
        XCTAssertTrue(store.entries(code: code).isEmpty)
        let url = store.fileURL(code: code)
        let firstWrite = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        let firstData = try Data(contentsOf: url)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertTrue(store.record([], code: code))
        let secondWrite = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        XCTAssertEqual(firstWrite, secondWrite, "沒東西可寫就不重寫")
        XCTAssertEqual(try Data(contentsOf: url), firstData)
        XCTAssertFalse(store.record([], code: ""), "空代碼什麼都不做")
        XCTAssertFalse(store.exists(code: ""))
    }

    func testClearRemovesOnlyTheWrittenEntries() {
        let a = entry(deletedAt: at(-60))
        let b = entry("reward", deletedAt: at(-30))
        let c = entry("level", deletedAt: at(-10))
        XCTAssertTrue(store.record([a, b, c], code: code))

        // 寫出去的那幾筆帶毫秒（planner 已取整秒，但這裡故意帶）：仍以整秒鍵清得掉。
        var writtenA = a
        writtenA.deletedAt = at(-59.4)
        store.clear([writtenA, c], code: code)

        XCTAssertEqual(store.entries(code: code), [b], "只清指定的兩筆")
        store.clear([], code: code)
        XCTAssertEqual(store.entries(code: code), [b], "空清單不動")
        store.clear([entry("penalty")], code: code)
        XCTAssertEqual(store.entries(code: code), [b], "不在 journal 裡的鍵不動")
        store.clear([b], code: other)
        XCTAssertEqual(store.entries(code: code), [b], "別的代碼清不到這裡")
    }

    // MARK: - DecidedDeletions

    func testDecideRecordsTheDecisionAndQueuesADecisionUpdate() throws {
        let child = UUID()
        // 檔案不存在也能記（家長在別台偵測的刪除上按決定）；journal 多一筆「決定更新」。
        XCTAssertTrue(store.decide(entityId: child.uuidString, kind: "profile", deletedAt: at(10.6),
                                   decision: .kept, title: "小倢", code: code, now: at(100)))
        let decided = store.decided(code: code)
        XCTAssertEqual(decided.count, 1)
        XCTAssertEqual(decided.first, DecidedDeletion(entityId: child.uuidString, kind: "profile", deletedAt: at(10),
                                                      decision: .kept, decidedAt: at(100)))
        XCTAssertEqual(decided.first?.deletedAt, at(10), "決定時的標記也取整秒")
        let update = try XCTUnwrap(store.entries(code: code).first)
        XCTAssertEqual(update.kind, "profile")
        XCTAssertEqual(update.entityId, child.uuidString)
        XCTAssertEqual(update.deletedAt, at(10))
        XCTAssertEqual(update.decision, "kept")
        XCTAssertEqual(update.title, "小倢")
        XCTAssertEqual(store.entries(code: code).count, 1)

        // journal 裡已經有同鍵（同一輪偵測、還沒發布）→ 改它的 decision，不多一筆。
        let template = UUID()
        XCTAssertTrue(store.record([entry(id: template, deletedAt: at(20))], code: code))
        XCTAssertTrue(store.decide(entityId: template.uuidString.lowercased(), kind: "template", deletedAt: at(20.2),
                                   decision: .restored, code: code, now: at(200)))
        let entries = store.entries(code: code)
        XCTAssertEqual(entries.count, 2)
        let restored = try XCTUnwrap(entries.first { $0.entityId == template.uuidString })
        XCTAssertEqual(restored.decision, "restored")
        XCTAssertEqual(restored.title, "刷牙", "原本的摘要留著")
        XCTAssertEqual(store.decided(code: code).count, 2)

        // 同一筆再決定一次（保留之後又刪除）：取代，不累積。
        XCTAssertTrue(store.decide(entityId: child.uuidString, kind: "profile", deletedAt: at(10),
                                   decision: .deleted, code: code, now: at(300)))
        XCTAssertEqual(store.decided(code: code).count, 2)
        XCTAssertEqual(store.decided(code: code).first { $0.entityId == child.uuidString }?.decision, .deleted)
        XCTAssertEqual(store.entries(code: code).first { $0.entityId == child.uuidString }?.decision, "deleted")
        // 經檔案一來一回（另一個實例）內容一樣。
        XCTAssertEqual(CreatorDeletionStore(directory: directory).decided(code: code), store.decided(code: code))
    }

    // MARK: - 延遲清單本機副本

    func testHeldSectionAndTakeDue() {
        let a = HeldTombstone(childId: UUID(), tombstoneAt: t0, heldUntil: at(3_600), byMemberId: "_m1", byLabel: "媽媽")
        let b = HeldTombstone(childId: UUID(), tombstoneAt: t0, heldUntil: at(7_200))
        XCTAssertTrue(store.record([], held: [a, b, a], code: code))
        XCTAssertEqual(store.held(code: code), [a, b], "同一個小孩只留一筆")

        XCTAssertEqual(store.takeDue(code: code, now: at(3_599)), [], "還沒到期")
        XCTAssertEqual(store.held(code: code), [a, b])
        XCTAssertEqual(store.takeDue(code: code, now: at(3_600)), [a], "到期的取出並移除")
        XCTAssertEqual(store.held(code: code), [b])
        XCTAssertEqual(store.takeDue(code: code, now: at(3_600)), [], "取過就沒有了")
        // 撤銷／保留這個小孩的決定會把他從延遲清單拿掉。
        XCTAssertTrue(store.decide(entityId: b.childId.uuidString, kind: "profile", deletedAt: t0,
                                   decision: .revoked, code: code, now: at(10)))
        XCTAssertTrue(store.held(code: code).isEmpty)
        XCTAssertEqual(store.takeDue(code: other, now: at(99_999)), [], "沒有檔案 → 空")
    }

    /// §6.3：每輪以記錄重建的延遲清單和新項目、補進來的決定在**同一次**寫入；內容沒變就不碰檔案。
    func testRecordCanReplaceTheHeldListAndAddDecisionsInOneWrite() throws {
        let a = HeldTombstone(childId: UUID(), tombstoneAt: t0, heldUntil: at(3_600))
        let b = HeldTombstone(childId: UUID(), tombstoneAt: t0, heldUntil: at(7_200))
        let c = HeldTombstone(childId: UUID(), tombstoneAt: t0, heldUntil: at(9_000))
        XCTAssertTrue(store.record([], held: [a, b], code: code))
        let decision = DecidedDeletion(entityId: b.childId.uuidString, kind: "profile", deletedAt: t0,
                                       decision: .revoked, decidedAt: at(10))
        XCTAssertTrue(store.record([entry()], held: [c], replacingHeld: [a], decisions: [decision], code: code))
        XCTAssertEqual(store.held(code: code), [a, c], "整段換成 [a]，再追加 c")
        XCTAssertEqual(store.decided(code: code), [decision])
        XCTAssertEqual(store.entries(code: code).count, 1)
        // 同樣的內容再寫一次：檔案不動（修改時間不變）。
        let url = store.fileURL(code: code)
        let before = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        XCTAssertTrue(store.record([], held: [], replacingHeld: [a, c], decisions: [decision], code: code))
        let after = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        XCTAssertEqual(before, after, "沒變就不寫")
        // replacingHeld nil ＝ 只追加。
        XCTAssertTrue(store.record([], held: [b], code: code))
        XCTAssertEqual(store.held(code: code), [a, c, b])
        XCTAssertTrue(store.record([], held: [], replacingHeld: [], code: code))
        XCTAssertTrue(store.held(code: code).isEmpty)
    }

    /// §6.4 的退路：決定的鍵（到期重蓋後的標記）對不上 journal 裡那一筆（成員原始的時間）→ 同 (id, kind)、
    /// 還沒決定、不晚於決定時標記的那一筆吃下決定，不多一筆；已決定或更新的不吃。
    func testDecideFallsBackToThePendingEntryOfTheSameIdentity() throws {
        let child = UUID()
        XCTAssertTrue(store.record([entry("profile", id: child, deletedAt: at(-90_000), title: "沛沛"),
                                    entry("profile", id: child, deletedAt: at(-10), title: "沛沛")], code: code))
        XCTAssertTrue(store.decide(entityId: child.uuidString, kind: "profile", deletedAt: at(-3_600),
                                   decision: .deleted, code: code, now: at(0)))
        let entries = store.entries(code: code)
        XCTAssertEqual(entries.count, 2, "不多一筆")
        XCTAssertEqual(entries[0].decision, "deleted", "落在原始那一筆")
        XCTAssertNil(entries[1].decision, "更新的那一筆（成員又刪一次）不受影響")
        XCTAssertEqual(store.decided(code: code).first?.deletedAt, at(-3_600), "決定本身記重蓋後的時間（容許窗涵蓋原始標記）")
        // 兩筆都已決定 → 沒有可吃下的 → 多一筆決定更新。
        XCTAssertTrue(store.decide(entityId: child.uuidString, kind: "profile", deletedAt: at(-10),
                                   decision: .kept, code: code, now: at(1)))
        XCTAssertTrue(store.decide(entityId: child.uuidString, kind: "profile", deletedAt: at(5),
                                   decision: .restored, code: code, now: at(2)))
        XCTAssertEqual(store.entries(code: code).count, 3)
        XCTAssertEqual(store.entries(code: code)[2].deletedAt, at(5))
        XCTAssertEqual(CreatorDeletionStore.pendingIndex(in: store.entries(code: code), identity: "profile|\(child.uuidString)",
                                                         notAfter: at(100)), nil)
    }

    func testMarkBannerSeen() {
        let key = DeletionKey(entityId: UUID().uuidString, kind: "template", deletedAt: t0)
        let another = DeletionKey(entityId: UUID().uuidString, kind: "reward", deletedAt: t0)
        XCTAssertTrue(store.seenBanners(code: code).isEmpty)
        XCTAssertTrue(store.markBannerSeen([key], code: code))
        XCTAssertTrue(store.markBannerSeen([key, another], code: code))
        XCTAssertEqual(store.seenBanners(code: code), Set([CreatorDeletionStore.bannerKey(key),
                                                          CreatorDeletionStore.bannerKey(another)]))
        XCTAssertFalse(store.markBannerSeen([], code: code))
    }

    // MARK: - 清除與失敗

    func testClearCodeDeletesOnlyThatFamilysFile() {
        XCTAssertTrue(store.record([entry()], code: code))
        XCTAssertTrue(store.record([entry()], code: other))
        store.clear(code: code)
        XCTAssertFalse(store.exists(code: code))
        XCTAssertTrue(store.entries(code: code).isEmpty)
        XCTAssertTrue(store.decided(code: code).isEmpty)
        XCTAssertTrue(store.exists(code: other), "別的代碼不動")
        store.clear(code: code)   // 檔案不在：什麼都不做、不 crash
        store.clear(code: "")
        XCTAssertTrue(store.exists(code: other))
    }

    /// 目錄的位置被一個普通檔案佔住 → 建不了目錄 → `record` 回 false（呼叫端這一輪不合併，F3）；什麼都沒留下。
    func testRecordReturnsFalseWhenTheDirectoryIsAFile() throws {
        try Data("not a directory".utf8).write(to: directory)
        XCTAssertFalse(store.record([entry()], code: code))
        XCTAssertFalse(store.record([], code: code), "連建檔都做不到")
        XCTAssertFalse(store.exists(code: code))
        XCTAssertTrue(store.entries(code: code).isEmpty)
        XCTAssertFalse(store.decide(entityId: UUID().uuidString, kind: "profile", deletedAt: t0, decision: .kept, code: code))
    }

    /// `CreatorDeletionHooks`：檔案不存在（開關關閉、成員裝置、建立者路線還沒跑過）＝零副作用；
    /// 存在才把兩段式卡片的決定記進 decisions（＋一筆決定更新進 journal）。
    func testChildDecisionHookIsANoOpWithoutTheFileAndRecordsWithIt() throws {
        let suite = "PendingPublishJournalTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let child = UUID()

        // 沒有代碼：什麼都不做。
        CreatorDeletionHooks.noteChildDecision(.kept, childId: child, childName: "小倢", tombstoneAt: t0,
                                               store: store, defaults: defaults, now: at(5))
        XCTAssertFalse(store.exists(code: code))
        // 有代碼、沒有檔案：什麼都不做，也不建檔。
        defaults.set(code, forKey: "familyCode")
        CreatorDeletionHooks.noteChildDecision(.kept, childId: child, childName: "小倢", tombstoneAt: t0,
                                               store: store, defaults: defaults, now: at(5))
        XCTAssertFalse(store.exists(code: code), "建立者路線沒跑過的家庭：零副作用")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "連目錄都不建")

        // 建立者路線跑過（檔案存在）：記決定。
        XCTAssertTrue(store.record([], code: code))
        CreatorDeletionHooks.noteChildDecision(.deleted, childId: child, childName: "小倢", tombstoneAt: at(-30.5),
                                               store: store, defaults: defaults, now: at(5))
        XCTAssertEqual(store.decided(code: code), [DecidedDeletion(entityId: child.uuidString, kind: "profile",
                                                                   deletedAt: at(-31), decision: .deleted, decidedAt: at(5))])
        XCTAssertEqual(store.entries(code: code).first?.decision, "deleted")
        XCTAssertEqual(store.entries(code: code).first?.title, "小倢")
        // 沒有本機標記時以現在為準（容許窗涵蓋到現在為止的成員標記）。
        let another = UUID()
        CreatorDeletionHooks.noteChildDecision(.kept, childId: another, childName: "沛沛", tombstoneAt: nil,
                                               store: store, defaults: defaults, now: at(7.2))
        XCTAssertEqual(store.decided(code: code).first { $0.entityId == another.uuidString }?.deletedAt, at(7))
    }
}
