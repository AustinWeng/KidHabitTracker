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
}
