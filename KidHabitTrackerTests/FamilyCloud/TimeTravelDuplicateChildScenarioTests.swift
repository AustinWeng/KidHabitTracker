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

    // MARK: - D0：同 id 防擴散

    /// 1.7 用 `allProfiles` 匯出（跨 Family）時，canonical 會出現同一個小孩 id 兩筆（第二筆是舊副本的星星）。
    /// 現況：建立者的基準 B 取排在後面那筆（`ServerBaseline` 後蓋前）、成員 `apply` 也被後面那筆覆寫 → 星星退回舊值。
    /// 修後：兩台都取 D0 規則的那一筆（星星時鐘最新 → 累積較大 → …），canonical 下一輪只剩一筆。
    func testDuplicateIdSnapshotDoesNotOverwriteStars() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        try await writeDuplicateIdV3(kid: kid, staleStars: 7)
        let written = try await serverSnapshot()
        XCTAssertEqual(written.children.filter { $0.id == kid }.count, 2, "前置：canonical 同 id 兩筆")

        try await memberRound(p, "D0-1 成員讀到同 id 兩筆")
        XCTAssertEqual(rows(of: kid, on: p.member).count, 1, "成員本機仍是一列")
        XCTAssertEqual(p.member.stars(kid), 10, "成員本機沒有被後面那筆（舊值 7）覆寫")

        try await creatorRound(p, "D0-2 建立者讀到同 id 兩筆")
        XCTAssertEqual(p.creator.stars(kid), 10, "建立者的基準取 D0 那一筆，不是後面那筆舊值")
        let canonical = try await serverSnapshot()
        XCTAssertEqual(canonical.children.filter { $0.id == kid }.count, 1, "canonical 下一輪只剩一筆")
        let canonicalKid = try await requireServerKid(kid)
        XCTAssertEqual(canonicalKid.currentStars, 10, "canonical 星星 10")

        try await memberRound(p, "D0-3 成員再一輪")
        XCTAssertEqual(p.member.stars(kid), 10)
        XCTAssertEqual(rows(of: kid, on: p.member).count, 1)
    }

    // MARK: - D1：決定性的主家庭

    /// M3：iPad 用代碼加入後，鏡射先把建立者的 Family 帶來（還沒接上小孩）。`@Query` 沒排序，空殼排在前面時
    /// App 拿它跑同步 → 同步把 canonical 合併進空殼、新建一列 K → 小孩接上後 K 三列。
    /// 修後：主家庭永遠不選空殼（有小孩的優先），同一輪改用加入時的 Family，K 只有兩列（之後由合併工具收成一列）。
    func testPartialMirrorRaceMakesThirdCopy() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try mirror(p.creator, into: ipad, scope: .familyShell(nil))
        let shell = try XCTUnwrap(families(of: ipad).first { $0.id == p.creator.family.id }, "空殼到了")
        XCTAssertTrue((shell.profiles ?? []).isEmpty, "前置：空殼沒有任何列")

        // @Query 的列順序：空殼排在前面。
        try await roundWithFamily(ipad, pick: .app([shell, joined]), "M3 鏡射途中 App 選 Family 跑一輪")
        XCTAssertTrue((shell.profiles ?? []).isEmpty, "同步沒有把 canonical 合併進空殼")

        try mirror(p.creator, into: ipad, scope: .linkProfiles(p.creator.family.id))
        XCTAssertEqual(rows(of: kid, on: ipad).count, 2, "鏡射接上後只有兩份（加入的一份＋鏡射的一份），不是三份")
    }

    // MARK: - 舊版寫入的最小替身

    /// 最小的「1.7 寫 v3 快照」替身：把目前 canonical 的這個小孩複製一份接在後面（星星是舊值）、拿掉所有時鐘與
    /// v4 欄位、`version` 3，經強制覆寫寫回（ext 欄位保留，同 1.7 的 `saveOverwriting`）。
    // TODO 合併後改用 +Legacy17（G20 `writeLegacyV3`，B 負責）
    func writeDuplicateIdV3(kid: UUID, staleStars: Int) async throws {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var children = try XCTUnwrap(json["children"] as? [[String: Any]])
        let clockKeys = ["updatedAt", "streakUpdatedAt", "starsUpdatedAt"]
        children = children.map { child in
            var c = child
            for key in clockKeys { c.removeValue(forKey: key) }
            return c
        }
        let index = try XCTUnwrap(children.firstIndex {
            ($0["id"] as? String)?.uppercased() == kid.uuidString.uppercased()
        }, "canonical 有這個小孩")
        var stale = children[index]
        stale["currentStars"] = staleStars
        stale["totalStarsEarned"] = staleStars
        children.append(stale)
        json["children"] = children
        json["version"] = 3
        for key in ["tombstones", "instances", "redemptions", "achievements", "penalties",
                    "penaltyCapEnabled", "penaltyCap", "penaltySettingsUpdatedAt"] {
            json.removeValue(forKey: key)
        }
        let out = try JSONSerialization.data(withJSONObject: json)
        let restore = current?.me
        await gateway.setMe(creatorId)
        try await gateway.saveOverwritingFamilyRecord(name: familyName, fields: [
            "dataJSON": .data(out),
            "updatedAt": .date(Date()),
            "deviceName": .string("legacy-17"),
        ])
        if let restore { await gateway.setMe(restore) }
    }
}
