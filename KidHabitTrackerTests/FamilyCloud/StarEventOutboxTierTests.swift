import XCTest
@testable import KidHabitTracker

/// 1.17.2 H4-2（P3-2）：outbox 拆成熱檔／封存檔兩層（`StarEventOutbox`）。
/// 設計：`DESIGN_sync_followups.md` 第 2 節 (c) H4-2、(e) 第 2 點。outbox 是 F2 的核心：搬移順序、合併去重、
/// 跨檔操作任何一個寫錯都會掉星星或幽靈加星，所以逐條釘。
final class StarEventOutboxTierTests: XCTestCase {

    private let code = "TIERCODE01"
    private let epoch = "ep-1"
    private let member = "_member_A"
    private var directory: URL!
    private var outbox: StarEventOutbox!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StarEventOutboxTier-\(UUID().uuidString)", isDirectory: true)
        outbox = StarEventOutbox(directory: directory)
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - consolidate

    /// consolidate 之後熱檔只剩 pending、封存檔有 committed；合併讀取的結果和搬移前**完全相同**。
    func testConsolidateMovesCommittedAndTheMergedViewIsUnchanged() throws {
        let committed = (0..<5).map { event("adj:c\($0)") }
        let pending = event("adj:p")
        for item in committed { try outbox.appendPending(item, code: code, epoch: epoch) }
        try outbox.commit(ids: Set(committed.map(\.id)), code: code)
        try outbox.markUploaded(ids: [committed[0].id], at: Date(timeIntervalSince1970: 1_790_000_000), code: code)
        try outbox.appendPending(pending, code: code, epoch: epoch)
        let before = outbox.load(code: code).file

        try outbox.consolidate(code: code)

        let hot = outbox.loadHot(code: code).file
        XCTAssertEqual(hot.events.map(\.event.id), [pending.id], "熱檔只剩 pending")
        XCTAssertEqual(hot.archivedCount, 5, "熱檔記下封存檔的筆數")
        let archive = outbox.loadArchive(code: code).file
        XCTAssertEqual(Set(archive.events.map(\.event.id)), Set(committed.map(\.id)))
        XCTAssertTrue(archive.events.allSatisfy { $0.st == .committed }, "封存檔只有 committed")
        XCTAssertEqual(outbox.load(code: code).file.events, before.events, "合併讀取和搬移前完全相同（含 upAt）")
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), committed.map(\.id))
        XCTAssertEqual(outbox.count(code: code), 6)

        // 沒有東西可搬時什麼都不寫（熱檔記的筆數已經對）。
        try outbox.consolidate(code: code)
        XCTAssertEqual(outbox.load(code: code).file.events, before.events)
    }

    /// 模擬「封存檔寫完、熱檔還沒改」就被殺掉：同一筆在兩個檔裡——讀取不多不少，下一次 consolidate 收乾淨。
    func testCrashBetweenTheTwoWritesNeitherLosesNorDuplicates() throws {
        let items = (0..<3).map { event("adj:\($0)") }
        for item in items { try outbox.appendPending(item, code: code, epoch: epoch) }
        try outbox.commit(ids: Set(items.map(\.id)), code: code)
        // 封存檔先寫好（照 consolidate 的第一步），熱檔維持原樣。
        var archive = StarEventOutboxFile(code: code, epoch: epoch)
        archive.events = items.map { StoredStarEvent(event: $0, st: .committed) }
        try write(archive, to: outbox.archiveURL(code: code))

        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), items.map(\.id), "不多不少")
        XCTAssertEqual(outbox.count(code: code), 3)

        try outbox.consolidate(code: code)
        XCTAssertTrue(outbox.loadHot(code: code).file.events.isEmpty)
        XCTAssertEqual(outbox.loadArchive(code: code).file.events.map(\.event.id), items.map(\.id), "封存檔不重複")
        XCTAssertEqual(outbox.count(code: code), 3)
    }

    /// 同一個 id：committed 優先於 pending（封存檔的 committed 不會被熱檔重寫的 pending 蓋掉，也不會被 discard 帶走）。
    func testCommittedCopyWinsOverAPendingRewriteOfTheSameId() throws {
        let item = event("asg:same:award")
        try outbox.appendPending(item, code: code, epoch: epoch)
        try outbox.commit(ids: [item.id], code: code)
        try outbox.consolidate(code: code)

        try outbox.appendPending(item, code: code, epoch: epoch)          // 同一個動作又記一次（重試、連點）
        XCTAssertEqual(outbox.allEvents(code: code).map(\.st), [.committed], "合併讀取：committed 優先")
        try outbox.discard(ids: [item.id], code: code)                   // 這一次交易回捲
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [item.id], "封存檔裡那一筆還在")
    }

    // MARK: - 跨兩個檔的操作

    /// `remove`（含 expired 桶）跨兩個檔；熱檔記的封存筆數跟著更新。
    func testRemoveReachesBothFiles() throws {
        let archived = event("adj:a"), hot = event("adj:h"), kept = event("adj:k")
        try commit([archived, kept])
        try outbox.consolidate(code: code)
        try commit([hot])

        try outbox.remove(ids: [archived.id, hot.id], code: code)
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [kept.id])
        XCTAssertEqual(outbox.loadHot(code: code).file.archivedCount, 1)
    }

    /// `expire` 兩個檔各自把舊事件移進自己的 expired；合併讀取看得到全部。
    func testExpireReachesBothFiles() throws {
        let now = Date()
        let oldArchived = event("adj:old-a", at: now.addingTimeInterval(-91 * 86_400))
        let oldHot = event("adj:old-h", at: now.addingTimeInterval(-92 * 86_400))
        let recent = event("adj:recent", at: now)
        try commit([oldArchived, recent])
        try outbox.consolidate(code: code)
        try commit([oldHot])

        let moved = try outbox.expire(now: now, code: code)
        XCTAssertEqual(Set(moved.map(\.id)), [oldArchived.id, oldHot.id])
        XCTAssertEqual(Set(outbox.expiredEvents(code: code).map(\.id)), [oldArchived.id, oldHot.id])
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [recent.id])
        try outbox.remove(ids: [oldArchived.id], code: code)
        XCTAssertEqual(outbox.expiredEvents(code: code).map(\.id), [oldHot.id], "expired 也跨檔移除")
    }

    /// `markUploaded` 跨兩個檔；consolidate 搬移時 upAt 原樣帶著走。
    func testMarkUploadedReachesBothFilesAndSurvivesConsolidate() throws {
        let archived = event("adj:a"), hot = event("adj:h")
        let first = Date(timeIntervalSince1970: 1_790_000_000)
        try commit([archived])
        try outbox.consolidate(code: code)
        try commit([hot])
        try outbox.markUploaded(ids: [archived.id, hot.id], at: first, code: code)
        try outbox.consolidate(code: code)
        let byId = Dictionary(uniqueKeysWithValues: outbox.allEvents(code: code).map { ($0.event.id, $0.upAt) })
        XCTAssertEqual(byId[archived.id] ?? nil, first)
        XCTAssertEqual(byId[hot.id] ?? nil, first)
    }

    /// `clear` 兩個檔都刪（離開、只清除這台、換世代都走它）。
    func testClearDeletesBothFiles() throws {
        try commit([event("adj:a")])
        try outbox.consolidate(code: code)
        try commit([event("adj:b")])
        XCTAssertTrue(FileManager.default.fileExists(atPath: outbox.archiveURL(code: code).path))

        try outbox.clear(code: code)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outbox.fileURL(code: code).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outbox.archiveURL(code: code).path))
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty)
    }

    // MARK: - 上限

    /// 注入 `capacity: 10`：第 11 筆被拒（`atCapacity`），舊的 10 筆一筆都不少——不論它們在熱檔還是封存檔。
    func testInjectedCapacityRefusesTheEleventhAcrossBothFiles() throws {
        let small = StarEventOutbox(directory: directory, capacity: 10)
        let first = (0..<6).map { event("adj:a\($0)") }
        for item in first { try small.appendPending(item, code: code, epoch: epoch) }
        try small.commit(ids: Set(first.map(\.id)), code: code)
        try small.consolidate(code: code)
        let second = (0..<4).map { event("adj:b\($0)") }
        for item in second { try small.appendPending(item, code: code, epoch: epoch) }
        try small.commit(ids: Set(second.map(\.id)), code: code)

        XCTAssertThrowsError(try small.appendPending(event("adj:eleventh"), code: code, epoch: epoch)) { error in
            XCTAssertEqual(error as? StarEventOutboxError, .atCapacity(10))
        }
        XCTAssertEqual(small.count(code: code), 10, "舊的一筆都不能被丟掉")
    }

    /// 封存檔已有 5,000 筆、熱檔是空的：`appendPending` 成功（以前的硬上限是 5,000），而且只讀寫熱檔。
    func testArchiveOfFiveThousandDoesNotBlockRecording() throws {
        var archive = StarEventOutboxFile(code: code, epoch: epoch)
        archive.events = (0..<5_000).map { StoredStarEvent(event: event("adj:\($0)"), st: .committed) }
        try write(archive, to: outbox.archiveURL(code: code))
        var hot = StarEventOutboxFile(code: code, epoch: epoch)
        hot.archivedCount = 5_000
        try write(hot, to: outbox.fileURL(code: code))
        let archiveBefore = try Data(contentsOf: outbox.archiveURL(code: code))

        let fresh = event("adj:fresh")
        XCTAssertNoThrow(try outbox.appendPending(fresh, code: code, epoch: epoch))
        try outbox.commit(ids: [fresh.id], code: code)
        XCTAssertEqual(outbox.count(code: code), 5_001)
        XCTAssertEqual(try Data(contentsOf: outbox.archiveURL(code: code)), archiveBefore, "加星不碰封存檔")
        XCTAssertEqual(StarEventOutbox.defaultCapacity, 50_000)
    }

    // MARK: - 壞檔

    /// 封存檔解不開：和熱檔同一套規則——改名留證、那一個檔當成空的，熱檔照常讀。
    func testCorruptArchiveIsQuarantinedNotErased() throws {
        let hot = event("adj:hot")
        try commit([hot])
        try Data("{ 壞掉的封存檔".utf8).write(to: outbox.archiveURL(code: code))

        let loaded = outbox.load(code: code)
        XCTAssertEqual(loaded.file.events.map(\.event.id), [hot.id], "熱檔照常讀")
        let backup = try XCTUnwrap(loaded.corruptedBackup, "原檔要留著當證據")
        XCTAssertTrue(backup.lastPathComponent.contains(".archive.json.corrupt-"))
        XCTAssertEqual(try Data(contentsOf: backup), Data("{ 壞掉的封存檔".utf8))
    }

    /// 升級：舊版留下的單檔（沒有 archivedCount）就是熱檔，讀得到、第一次 consolidate 之後才開始搬。
    func testLegacySingleFileIsTheHotFile() throws {
        var legacy = StarEventOutboxFile(code: code, epoch: epoch)
        let items = (0..<3).map { event("adj:\($0)") }
        legacy.events = items.map { StoredStarEvent(event: $0, st: .committed) }
        let data = try StarEventOutbox.encoder.encode(legacy)
        XCTAssertFalse(try XCTUnwrap(String(data: data, encoding: .utf8)).contains("archivedCount"),
                       "沒有值就不寫（舊 build 讀得到同一種格式）")
        try write(legacy, to: outbox.fileURL(code: code))
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), items.map(\.id))
        try outbox.consolidate(code: code)
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), items.map(\.id))
        XCTAssertEqual(outbox.loadHot(code: code).file.archivedCount, 3)
    }

    // MARK: - 1.17.3（審查 P3-9）：舊版留下的 expired 搬回 committed

    /// 1.17.0／1.17.1 第一輪的成員 outbox（單檔、`expired` 是沒有 st／up 的事件陣列）：目前世代的搬回 `events`
    /// （committed）；在記錄上的補記 upAt＝那一版的伺服器時間，不在記錄上的不補；其他世代的留在 `expired`。
    /// 搬回之後 upAt 規則認得它們（以前 `expired` 沒有 upAt，X1 C2 對它們不成立）。再搬一次什麼都不動。
    func testReviveExpiredMovesTheCurrentEpochBackAndStampsWhatIsOnTheRecord() throws {
        let old = Date().addingTimeInterval(-200 * 86_400)
        let onRecord = event("adj:on-record", at: old)
        let notOnRecord = event("adj:not-on-record", at: old)
        let otherEpoch = StarEvent.general(src: "adj:other-epoch",
                                           child: UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!,
                                           dCur: 1, dTot: 1, ep: "ep-0", by: member, at: old, now: Date())
        let live = event("adj:live")
        var legacy = StarEventOutboxFile(code: code, epoch: epoch)
        legacy.events = [StoredStarEvent(event: live, st: .committed)]
        legacy.expired = [onRecord, notOnRecord, otherEpoch]
        let text = try XCTUnwrap(String(data: try StarEventOutbox.encoder.encode(legacy), encoding: .utf8))
        XCTAssertFalse(text.contains("\"up\""), "前置：舊格式沒有 upAt")
        XCTAssertFalse(text.contains("archivedCount"), "前置：舊格式是單檔")
        try write(legacy, to: outbox.fileURL(code: code))
        XCTAssertFalse(outbox.allEvents(code: code).contains { $0.event.id == onRecord.id }, "前置：在 expired、不在 events")

        let recordedAt = Date().addingTimeInterval(-100 * 86_400)
        let moved = try outbox.reviveExpired(epoch: epoch, recordedIds: [onRecord.id, live.id],
                                             recordedAt: recordedAt, code: code)

        XCTAssertEqual(moved, 2, "目前世代的兩筆搬回")
        let byId = Dictionary(uniqueKeysWithValues: outbox.allEvents(code: code).map { ($0.event.id, $0) })
        XCTAssertEqual(byId[onRecord.id]?.st, .committed)
        let stamped = try XCTUnwrap(byId[onRecord.id]?.upAt, "在記錄上的補記 upAt")
        XCTAssertEqual(stamped.timeIntervalSince(recordedAt), 0, accuracy: 1, "upAt＝記錄那一版的伺服器時間")
        XCTAssertEqual(byId[notOnRecord.id]?.st, .committed)
        XCTAssertNil(byId[notOnRecord.id]?.upAt, "不在記錄上的不補（寫上記錄那一輪 markUploaded 才記）")
        XCTAssertNil(byId[live.id]?.upAt, "本來就在 events 的不歸這裡補")
        XCTAssertEqual(outbox.expiredEvents(code: code).map(\.id), [otherEpoch.id], "其他世代的留在 expired")
        XCTAssertEqual(Set(outbox.committedEvents(code: code).map(\.id)), [live.id, onRecord.id, notOnRecord.id])

        // 搬回之後和一般事件一樣受 upAt 規則保護：上傳 100 天、記錄上已經沒有、A 也沒有 → 兄弟裝置處理過。
        let resolved = MemberOutboxResolution.resolvedBySibling(stored: outbox.allEvents(code: code), recordedIds: [],
                                                                applied: AppliedStarEventSet(),
                                                                decided: DecidedStarEventSet(), now: Date())
        XCTAssertEqual(resolved, [onRecord.id], "有 upAt 的那一筆認得出來；沒有 upAt 的照舊送")

        XCTAssertEqual(try outbox.reviveExpired(epoch: epoch, recordedIds: [notOnRecord.id], recordedAt: Date(),
                                                code: code), 0, "再搬一次：沒有目前世代的 expired，什麼都不動")
        XCTAssertNil(outbox.allEvents(code: code).first { $0.event.id == notOnRecord.id }?.upAt,
                     "第二次不會順手補記（那是 markUploaded 的事）")
        XCTAssertEqual(try outbox.reviveExpired(epoch: "", recordedIds: [], recordedAt: nil, code: code), 0)
        try outbox.consolidate(code: code)
        XCTAssertEqual(Set(outbox.committedEvents(code: code).map(\.id)), [live.id, onRecord.id, notOnRecord.id],
                       "consolidate 之後合併讀取不變")
    }

    // MARK: - 工具

    private func event(_ src: String, at: Date = Date()) -> StarEvent {
        StarEvent.general(src: src, child: UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!,
                          dCur: 1, dTot: 1, ep: epoch, by: member, at: at, now: max(at, Date()))
    }

    private func commit(_ items: [StarEvent]) throws {
        for item in items { try outbox.appendPending(item, code: code, epoch: epoch) }
        try outbox.commit(ids: Set(items.map(\.id)), code: code)
    }

    private func write(_ file: StarEventOutboxFile, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try StarEventOutbox.writeAtomicallyWithFsync(try StarEventOutbox.encoder.encode(file), to: url)
    }
}
