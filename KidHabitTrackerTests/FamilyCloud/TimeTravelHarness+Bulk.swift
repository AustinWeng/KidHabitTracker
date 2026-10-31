import XCTest
@testable import KidHabitTracker

// MARK: - 1.17.2 實作者 A 的骨架工具（設計 DESIGN_sync_followups.md 第 5 節 G3、G9 的 A 版）
//
// 讀伺服器的工具刻意取 `bulk` 開頭的名字：實作者 B 在 `+CreatorSibling.swift` 加的 `serverApplied` 等同名工具
// 合併時不會撞名。內部 API 一律經過這裡，劇本只呼叫這些函式。

extension TimeTravelSyncHarness {

    // MARK: 讀伺服器（G9 的 A 版）

    /// family-<code> 上的 `extAppliedStarEvents`（沒有＝空集合）。
    func bulkServerApplied() async -> AppliedStarEventSet {
        let fields = await gateway.fields(of: familyName)
        return AppliedStarEventSet.unpack(fields[FamilyRecordExtras.Key.appliedStarEvents]?.dataValue)
    }

    /// family-<code> 上的 `extDecidedStarEvents`（沒有＝空集合）。
    func bulkServerDecided() async -> DecidedStarEventSet {
        let fields = await gateway.fields(of: familyName)
        return DecidedStarEventSet.unpack(fields[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue)
    }

    /// 骨架自測用：直接在伺服器的已決定集合放幾筆（不經建立者路線）。
    func bulkSeedServerDecided(_ entries: [UUID: DecidedStarEventSet.Entry]) async {
        guard var record = await gateway.records[familyName] else { return XCTFail("前置：家庭記錄不在") }
        var decided = DecidedStarEventSet.unpack(record.fields[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue)
        for (id, entry) in entries { decided.record(id, entry.decision, day: entry.day) }
        record.fields[FamilyRecordExtras.Key.decidedStarEvents] = .data(decided.packed())
        await gateway.setRecord(familyName, record)
    }

    /// 建立者本機的 `AppliedMirror`（G2 自測用）。
    func bulkMirror(of device: TimeTravelDevice) -> AppliedMirror? {
        CreatorSyncStore(directory: device.directory).loadMirror(code: code)
    }

    // MARK: G3：大量塞 outbox

    /// 在 `device` 的 outbox **熱檔**直接寫進 `count` 筆 committed 的 `adj:` +1 事件（`at` 由 `spanDays` 天前到現在
    /// 均勻分布），本機小孩星星同步加 `count`、§4.8 出處（`SelfWrittenStars`）一起加——等於這台在那段期間一筆一筆
    /// 校正過，只是不經 `PointsService` 逐筆寫（5,000 次整檔重寫太慢）。回傳寫進去的事件。
    @discardableResult
    func bulkFillOutbox(on device: TimeTravelDevice, kid kidId: UUID, count: Int,
                        spanDays: Double = 200) async throws -> [StarEvent] {
        await switchTo(device)
        let state = try XCTUnwrap(MemberSyncState.load(code: code), "前置：這台已啟用記錄器")
        let child = try XCTUnwrap(device.kid(kidId))
        let now = Date()
        let events = (0..<count).map { index -> StarEvent in
            let fraction = count > 1 ? Double(index) / Double(count - 1) : 1
            let at = now.addingTimeInterval(-spanDays * 86_400 * (1 - fraction))
            return StarEvent.general(src: StarEventSource.adjustment(), child: kidId, dCur: 1, dTot: 1,
                                     ep: state.epoch, by: state.by, at: at, now: now)
        }
        let url = device.outbox.fileURL(code: code)
        var file = StarEventOutboxFile(code: code, epoch: state.epoch)
        if let data = try? Data(contentsOf: url), !data.isEmpty {
            file = try StarEventOutbox.decoder.decode(StarEventOutboxFile.self, from: data)
        }
        file.events.append(contentsOf: events.map { StoredStarEvent(event: $0, st: .committed) })
        try StarEventOutbox.writeAtomicallyWithFsync(try StarEventOutbox.encoder.encode(file), to: url)

        let before = StarsValue(of: child)
        child.currentStars += count
        child.totalStarsEarned += count
        child.starsUpdatedAt = now
        child.updatedAt = now
        try device.context.save()
        SelfWrittenStars.accumulate(childId: kidId, before: before, after: StarsValue(of: child), code: code)
        return events
    }

    /// outbox 熱檔（`fileURL`）裡 committed 的筆數——直接解檔，不經合併讀取（H4-2 之後封存檔另算）。
    func bulkHotCommittedCount(on device: TimeTravelDevice) throws -> Int {
        guard let data = try? Data(contentsOf: device.outbox.fileURL(code: code)), !data.isEmpty else { return 0 }
        return try StarEventOutbox.decoder.decode(StarEventOutboxFile.self, from: data)
            .events.filter { $0.st == .committed }.count
    }

    /// 伺服器上這台成員記錄的整筆大小（G4 的同一套算法：各欄位 bytes 加總）。
    func bulkMemberRecordBytes() async -> Int {
        guard let saved = await gateway.memberRecords[memberRecordName] else { return 0 }
        let strings = [saved.recordName, saved.familyCode, saved.memberId, saved.state, saved.contentHash,
                       saved.epoch, saved.label, saved.appVersion].compactMap { $0 }
        return (saved.dataJSON?.count ?? 0) + (saved.starEventsJSON?.count ?? 0)
            + (saved.discardedJSON?.count ?? 0) + (saved.activation?.count ?? 0)
            + strings.reduce(0) { $0 + $1.utf8.count } + 3 * 8
    }
}
