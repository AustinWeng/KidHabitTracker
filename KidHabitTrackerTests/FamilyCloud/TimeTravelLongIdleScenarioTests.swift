import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.2：成員事件的生命週期——裝置閒置超過 A 的保留期（X1）、成員記錄與 outbox 的成長上限（H4＋P3-2）。
/// 設計：`DESIGN_sync_followups.md` 第 1、2 節；骨架能力 G1–G4 見第 5 節。
///
/// | 發現 | 情境 | 測試 |
/// |---|---|---|
/// | G10 | 骨架：`advance` 推 A／已決定的天數與建立者鏡像 | `testHarness_advanceAgesExtDays` |
/// | X1-a | T2：成員 iPad 閒置 125 天，A 在第 121 天修剪 | `testX1_T2_memberIdle125Days_eventAppliedOnce` |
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

    // MARK: - X1：成員閒置超過 A 的保留期（120 天），已套用的事件被再套用一次

    /// X1-a（T2：建立者手機天天開、成員 iPad 久久開一次）。第 0 天 iPad 核准（事件 e、δ），第 1 天建立者套用；
    /// 之後只有建立者每 30 天開一次。第 121 天 A 修剪時 e 還在 iPad 的成員記錄上 → 必須保留（C1）；
    /// 第 125 天 iPad 回來：看到 e 在 A → 拿掉、顯示值不重算 δ；建立者不再套用第二次。
    /// 修復前：第 121 天 A 只看天數就剪掉 e，第 125 天 iPad 顯示 10＋2δ、強制重寫把 e 以新的修改時間送回，canonical 再＋δ。
    func testX1_T2_memberIdle125Days_eventAppliedOnce() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        let base = try await requireServerKid(kid).currentStars
        let earned = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        let ids = Set(earned.events.map(\.id))
        XCTAssertGreaterThan(earned.delta, 0, "前置：核准有加星")
        XCTAssertFalse(ids.isEmpty, "前置：核准記了事件 e")
        try await memberRound(p, "X1-a-0 第 0 天 iPad 送出")
        let snapshot1 = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(snapshot1.isSuperset(of: ids), "前置：e 在成員記錄上")

        try await creatorRound(p, at: 1, "X1-a-1 第 1 天建立者套用")
        let canonicalDay1 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonicalDay1, base + earned.delta, "前置：canonical＝10＋δ")
        let snapshot2 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(ids.isSubset(of: snapshot2), "前置：e 進 A")

        for day in [30.0, 60, 90, 121] {
            try await creatorRound(p, at: day, "X1-a 第 \(Int(day)) 天只有建立者開")
        }
        let snapshot3 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(ids.isSubset(of: snapshot3),
                      "X1-a：第 121 天 e 還在 iPad 的成員記錄上，A 不可以把它剪掉")

        try await memberRound(p, at: 125, "X1-a-2 第 125 天 iPad 終於打開")
        XCTAssertEqual(p.member.stars(kid), base + earned.delta, "X1-a：iPad 顯示值只含 δ 一次")
        let snapshot4 = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(snapshot4.isDisjoint(with: ids),
                      "X1-a：iPad 看到 e 在 A，記錄上拿掉")

        try await creatorRound(p, at: 125, "X1-a-3 第 125 天建立者")
        let canonicalDay125 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonicalDay125, base + earned.delta, "X1-a：canonical 不重複套用")
        XCTAssertEqual(p.creator.stars(kid), base + earned.delta, "X1-a：建立者本機＝canonical")

        try await creatorRound(p, at: 126, "X1-a-4 第 126 天建立者")
        let snapshot5 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(snapshot5.isDisjoint(with: ids),
                      "X1-a：記錄上已經沒有 e，A 照常修剪")
        try await memberRound(p, "X1-a-5 iPad 再一輪")
        XCTAssertEqual(p.member.stars(kid), base + earned.delta, "X1-a：iPad 最終＝canonical")
    }
}
