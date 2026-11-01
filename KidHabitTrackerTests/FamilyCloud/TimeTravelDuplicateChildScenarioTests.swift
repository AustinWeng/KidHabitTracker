import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.4：同一個 Apple ID 的重複小孩（`DESIGN_dup_children_guard.md` 第 1 節 (e)）。
///
/// 骨架見 `TimeTravelHarness+Mirror.swift`（G17–G19）。拓撲：建立者 C（`p.creator`，Apple ID＝creatorId，dev-C1）、
/// 同一個 Apple ID 的 iPad I（空 store 用代碼加入，dev-I）、另一個 Apple ID 的成員 M（`p.member`）。
///
///     C ── 私有庫鏡射（mirror）──► I ◄── joinByCode（canonical）
///     │                             │
///     └──── family-<code> ◄─────────┘（同一個 Apple ID，兩台都走建立者路線）
@MainActor
final class TimeTravelDuplicateChildScenarioTests: TimeTravelSyncHarness {

    /// 建立者家庭＋同一個 Apple ID 的 iPad 用代碼加入（還沒有鏡射）。建立者的小孩有照片。
    func bringUpWithIPad(kidStars: Int = 10) async throws -> (p: TimeTravelPair, ipad: TimeTravelDevice, joined: Family) {
        let p = try await bringUp(kidStars: kidStars)
        assignDeviceId("dev-C1", to: p.creator)
        await switchTo(p.creator)
        let kid = try XCTUnwrap(p.creator.kid(p.seed.kidId))
        kid.avatarImageData = Data([0x89, 0x50, 0x4E, 0x47])
        try p.creator.context.save()
        let ipad = try makeDevice("ipad", me: creatorId, role: .member, deviceId: "dev-I")
        let joined = try await joinByCode(on: ipad)
        return (p, ipad, joined)
    }

    // MARK: - 骨架自測

    /// G17＋G18：用代碼加入後再整份鏡射 → I 有兩個 Family，同一個小孩 id 兩列（兩個物件、分屬兩個 Family），
    /// 照片只在鏡射來的那一列。
    func testHarness_mirrorCreatesSameIdDistinctRows() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        XCTAssertEqual(families(of: ipad).count, 1, "加入後 I 只有一個 Family")
        XCTAssertEqual(rows(of: kid, on: ipad).count, 1, "加入後 I 有一列")
        XCTAssertNil(rows(of: kid, on: ipad).first?.avatarImageData, "加入的那一列沒有照片（ChildSnap 不帶照片）")

        try mirror(p.creator, into: ipad, scope: .full)
        let fams = families(of: ipad)
        XCTAssertEqual(fams.count, 2, "鏡射後 I 有兩個 Family")
        XCTAssertTrue(fams.contains { $0.id == p.creator.family.id }, "鏡射來的 Family 保留原 id")
        let both = rows(of: kid, on: ipad)
        XCTAssertEqual(both.count, 2, "同一個 id 兩列")
        XCTAssertFalse(both[0] === both[1], "兩個物件")
        XCTAssertEqual(Set(both.compactMap { $0.family?.id }).count, 2, "分屬兩個 Family")
        XCTAssertEqual(both.filter { $0.avatarImageData != nil }.count, 1, "照片只在鏡射來的那一列")
        XCTAssertTrue(both.contains { $0.family === joined }, "加入時建的那一列還在加入的 Family")
        let mirrored = try XCTUnwrap(both.first { $0.family?.id == p.creator.family.id })
        XCTAssertEqual(mirrored.createdAt, try XCTUnwrap(p.creator.kid(kid)).createdAt, "鏡射保留 createdAt")
        XCTAssertEqual((mirrored.assignments ?? []).count, 2, "子孫一起鏡射（指派）")
        XCTAssertEqual((mirrored.assignments ?? []).flatMap { $0.instances ?? [] }.count, 2, "子孫一起鏡射（實例）")

        // .replace：收斂成 source 的樣子，target 的 device.family 物件不失效。
        try mirror(ipad, into: p.creator, scope: .replace)
        XCTAssertEqual(families(of: p.creator).count, 2, ".replace 後 C 和 I 一樣有兩個 Family")
        XCTAssertFalse(p.creator.family.isDeleted, "C 的 device.family 還在")
        XCTAssertEqual(rows(of: kid, on: p.creator).count, 2)
    }
}
