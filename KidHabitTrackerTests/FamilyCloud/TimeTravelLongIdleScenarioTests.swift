import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.2：成員事件的生命週期——裝置閒置超過 A 的保留期（X1）、成員記錄與 outbox 的成長上限（H4＋P3-2）。
/// 設計：`DESIGN_sync_followups.md` 第 1、2 節；骨架能力 G1–G4 見第 5 節。
///
/// | 發現 | 情境 | 測試 |
/// |---|---|---|
/// | G10 | 骨架：`advance` 推 A／已決定的天數與建立者鏡像 | `testHarness_advanceAgesExtDays` |
@MainActor
final class TimeTravelLongIdleScenarioTests: TimeTravelSyncHarness {

    // MARK: - 骨架自我檢查（G10：修復前就該綠，否則 X1-a 會假綠）

    /// `advance(days:)` 把 family-<code> 的 A（firstSeenDay）、已決定集合的決定日、建立者鏡像的天數一起往回推；
    /// 分兩次走半天，累計起來正好推一天。
    func testHarness_advanceAgesExtDays() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        let earned = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        let event = try XCTUnwrap(earned.events.first, "前置：核准記一筆事件")
        try await memberRound(p, "骨架-1 手機送出")
        try await creatorRound(p, "骨架-2 建立者套用")
        let appliedBefore = await bulkServerApplied()
        let dayBefore = try XCTUnwrap(appliedBefore.entries[event.id], "前置：事件進 A")
        let decidedId = UUID()
        await bulkSeedServerDecided([decidedId: DecidedStarEventSet.Entry(decision: .skipped, day: dayBefore)])
        let mirrorBefore = try XCTUnwrap(bulkMirror(of: p.creator), "前置：建立者有鏡像")
        XCTAssertEqual(mirrorBefore.applied.entries[event.id], dayBefore, "前置：鏡像記的天數＝A 的")

        try await advance(days: 121)
        let appliedAfter = await bulkServerApplied()
        XCTAssertEqual(appliedAfter.entries[event.id], dayBefore - 121, "A 的 firstSeenDay 往回推 121 天")
        let decidedAfter = await bulkServerDecided()
        XCTAssertEqual(decidedAfter.entries[decidedId]?.day, dayBefore - 121, "已決定的決定日往回推 121 天")
        XCTAssertEqual(decidedAfter.entries[decidedId]?.decision, .skipped, "決定本身不變")
        let mirrorAfter = try XCTUnwrap(bulkMirror(of: p.creator))
        XCTAssertEqual(mirrorAfter.applied.entries[event.id], dayBefore - 121, "鏡像的 A 天數一起推")
        XCTAssertEqual(mirrorBefore.savedAt.timeIntervalSince(mirrorAfter.savedAt), 121 * 86_400, accuracy: 1,
                       "鏡像的 savedAt 一起推")

        try await advance(days: 0.5)
        try await advance(days: 0.5)
        let appliedHalfDays = await bulkServerApplied()
        XCTAssertEqual(appliedHalfDays.entries[event.id], dayBefore - 122, "兩次半天累計＝推一天")
        XCTAssertEqual(bulkMirror(of: p.creator)?.applied.entries[event.id], dayBefore - 122,
                       "鏡像同樣累計推一天")
    }

}
