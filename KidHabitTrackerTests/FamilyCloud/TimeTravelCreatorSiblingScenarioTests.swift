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
/// | 6b | C1 自刪小孩（42）→ 私有庫鏡射到 C2 → C2 發布 → 成員［保留］→ C2 合併：canonical 42 | `testSixB_creatorSiblingMirroredDeletion_memberKeeps_canonicalKeeps42` |
/// | 6b 對照 | 同一個劇本、在 C1（有 vault）合併：修法前就綠 | `testSixB_control_mergedOnTheDeletingCreator_canonicalKeeps42` |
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

    // MARK: - 6b：另一台建立者刪小孩、經私有庫鏡射過來

    /// C1（建立者 iPhone）刪了小孩（42 顆）並發布：vault 在 C1、刪除紀錄的 vaultRef 指向 C1、暫存 42 留在 extStarsWritten。
    /// 私有庫把刪除鏡射到 C2（同一個 Apple ID 的 iPad，沒有 vault、沒有 park），C2 發布；成員按［保留］；C2 合併。
    /// 目標：C2 發布時暫存不能丟（刪除是 C1 做的，照「不認得」續帶，期限仍是紀錄的 30 天）→ C2 合併時 B 有他 → canonical 42。
    /// 修法前：C2 認得他、現在沒有、沒有 park → 當成「這台按了［刪除］」把暫存丟掉 → (g) 中和時 C2 本機、B、vault 都沒有他 → 0。
    func testSixB_creatorSiblingMirroredDeletion_memberKeeps_canonicalKeeps42() async throws {
        try await runCreatorSiblingDeletesMemberKeeps(mergeOnSibling: true)
    }

    /// 對照組（修法前就該綠）：同一個劇本、在 C1 合併——C1 有 vault，(g) 中和用 vault 的 canonical 值（H2）。
    /// 證明紅燈只出在沒有 vault 的那一台。
    func testSixB_control_mergedOnTheDeletingCreator_canonicalKeeps42() async throws {
        try await runCreatorSiblingDeletesMemberKeeps(mergeOnSibling: false)
    }

    private func runCreatorSiblingDeletesMemberKeeps(mergeOnSibling: Bool) async throws {
        let tag = mergeOnSibling ? "6b" : "6b 對照"
        let p = try await bringUp(kidStars: 42)
        let kid = p.seed.kidId
        assignDeviceId("dev-C1", to: p.creator)
        let c2 = try await joinSiblingOfCreator(seed: p.seed, deviceId: "dev-C2")
        try await round(c2, "\(tag)-1 C2 第一輪")
        XCTAssertEqual(c2.service.twoWaySyncRoute, .creator, "前置：C2 走建立者路線")
        XCTAssertEqual(creatorMirror(of: c2)?.recognizedChildIds.contains(kid), true, "前置：C2 的鏡像認得小孩")

        // C1 自刪並發布：vault 在 C1、暫存 42 因 vault 內＝parked 而留著。
        try await deleteChildOnCreator(kid, on: p.creator)
        try await creatorRound(p, "\(tag)-2 C1 自刪小孩並發布")
        let deletedKid = try await serverKid(kid)
        XCTAssertNil(deletedKid, "前置：canonical 沒有這個小孩")
        let stashAfterDelete = try await serverStarsWritten()
        XCTAssertEqual(stashAfterDelete[kid]?.currentStars, 42, "前置：C1 的 vault 內＝parked → 暫存 42")
        let logged = try await serverDeletionLog().first { $0.entityId == kid.uuidString && $0.kind == "profile" }
        XCTAssertEqual(logged?.vaultRef?.hasPrefix("dev-C1|"), true,
                       "前置：刪除紀錄的 vaultRef 指向 C1（\(logged?.vaultRef ?? "nil")）")

        // 私有庫把刪除鏡射到 C2（只搬標記、刪列），C2 發布。
        try mirrorChildDeletion(kid, from: p.creator, to: c2)
        try await round(c2, "\(tag)-3 C2 收到鏡射的刪除後發布")
        if mergeOnSibling {
            let stashAfterSibling = try await serverStarsWritten()
            XCTAssertEqual(stashAfterSibling[kid]?.currentStars, 42,
                           "6b：刪除是 C1 做的（vault 在 C1）→ C2 續帶暫存，不丟")
            XCTAssertEqual(creatorMirror(of: c2)?.carriedForward.contains(kid), true, "6b：C2 的鏡像記成續帶")
        }

        // 成員看到「另一台裝置刪除了」卡 → ［保留］→ 寫回。
        try await memberRound(p, "\(tag)-4 成員看到刪除")
        await switchTo(p.member)
        XCTAssertTrue(TimeTravelAdapter.pendingRemoteChildDeletions().contains(kid), "前置：成員出現兩段式刪除卡")
        try await keepRemotelyDeletedChild(kid, on: p.member)
        try await memberRound(p, "\(tag)-5 成員寫回保留的小孩")
        XCTAssertEqual(p.member.stars(kid), 42, "前置：成員本機仍 42")

        let merger = mergeOnSibling ? c2 : p.creator
        try await round(merger, "\(tag)-6 \(merger.label) 合併")
        let revived = try await serverKid(kid)
        XCTAssertNotNil(revived, "\(tag)：小孩復活")
        XCTAssertEqual(revived?.currentStars, 42, "\(tag)：canonical 該小孩 42 顆（不是 0）")
        XCTAssertEqual(revived?.totalStarsEarned, 42, "\(tag)：累積星星也是 42")
        XCTAssertEqual(merger.stars(kid), 42, "\(tag)：合併那台本機 42")
        XCTAssertTrue(TimeTravelAdapter.unexplainedChildIds(code: code).isEmpty, "\(tag)：合併那台沒有 §4.8 差異")

        try await memberRound(p, "\(tag)-7 成員拿到合併結果")
        XCTAssertEqual(p.member.stars(kid), 42, "\(tag)：成員最終 42")
    }
}
