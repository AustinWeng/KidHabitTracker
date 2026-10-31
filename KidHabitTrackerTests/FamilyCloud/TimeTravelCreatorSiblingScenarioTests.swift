import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.2：建立者的刪除路徑——同一個 Apple ID 的兩台建立者（`DESIGN_sync_followups.md` 第 3、4 節）。
///
/// 骨架見 `TimeTravelHarness+CreatorSibling.swift`（G5–G9）：C1＝`p.creator`（dev-C1），C2＝`joinSiblingOfCreator`
/// （dev-C2），兩台同一個 `creatorId`、各自的 vault 與裝置識別碼。
///
/// | 發現 | 情境 | 測試 |
/// |---|---|---|
/// | 骨架自測 | 兩台建立者各自發布、識別碼分得開，成員裝置仍用共用的那一個 | `testHarness_creatorSiblingSharesTheRecord` |
@MainActor
final class TimeTravelCreatorSiblingScenarioTests: TimeTravelSyncHarness {

    // MARK: - G10：骨架自測

    /// G5＋G6：第二台建立者第一輪就走建立者路線、寫同一筆 family-<code>，記錄的 `deviceName`（＝寫入那台的識別碼）
    /// 跟著寫的那台走；C2 的鏡像認得小孩（6b 的前提）；成員裝置沒有給識別碼，仍是行程共用的那一個。星星不動、不起 §4.8。
    func testHarness_creatorSiblingSharesTheRecord() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        assignDeviceId("dev-C1", to: p.creator)

        let c2 = try await joinSiblingOfCreator(seed: p.seed, deviceId: "dev-C2")
        XCTAssertEqual(CloudKitSyncService.localDeviceIdentifier, "dev-C2", "切到 C2 時識別碼是 C2 的")
        try await round(c2, "骨架-1 C2 第一輪")
        XCTAssertEqual(c2.service.twoWaySyncRoute, .creator, "C2 走建立者路線")
        let writtenByC2 = await serverDeviceName()
        XCTAssertEqual(writtenByC2, "dev-C2", "C2 寫了 family-<code>")
        XCTAssertEqual(creatorMirror(of: c2)?.recognizedChildIds.contains(kid), true, "C2 的鏡像認得小孩")
        XCTAssertNil(c2.service.syncError, c2.service.syncError ?? "")

        try await creatorRound(p, "骨架-2 C1 一輪")
        XCTAssertEqual(CloudKitSyncService.localDeviceIdentifier, "dev-C1", "切回 C1 時識別碼是 C1 的")
        let writtenByC1 = await serverDeviceName()
        XCTAssertEqual(writtenByC1, "dev-C1", "C1 寫了 family-<code>")

        try await memberRound(p, "骨架-3 成員一輪")
        let memberIdentifier = CloudKitSyncService.localDeviceIdentifier
        XCTAssertFalse(memberIdentifier.hasPrefix("dev-C"), "成員裝置沒有給識別碼 → 覆寫清掉（\(memberIdentifier)）")

        try await round(c2, "骨架-4 C2 再一輪")
        let canonical = try await requireServerKid(kid)
        XCTAssertEqual(canonical.currentStars, 10, "星星不動")
        XCTAssertEqual(c2.stars(kid), 10)
        XCTAssertEqual(p.creator.stars(kid), 10)
        XCTAssertEqual(p.member.stars(kid), 10)
        XCTAssertTrue(TimeTravelAdapter.unexplainedChildIds(code: code).isEmpty, "C2 沒有 §4.8 差異")
    }
}
