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
/// | L4 假刪除 | 成員刪範本 T、C2 之後改了 T 並發布、C1（preRound 舊）一輪：不記、不存 vault、沒有橫幅 | `testL4_creatorSiblingEditedTheTemplate_noPhantomDeletion` |
/// | L4 漏記 | C2 新建 T2、成員刪掉、C1（preRound 沒有 T2）一輪：照記、vault 從 canonical 切、這一輪不中止 | `testL4_templateOnlyOnCanonical_memberDeletes_isLoggedAndVaulted` |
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

    // MARK: - L4 後半：偵測器只看本輪開始前的本機快照

    /// 假刪除：成員刪了範本 T；同一個 Apple ID 的 C2 晚一點改了 T 並發布（canonical 的 T 比成員的標記新）；
    /// C1 還沒收到 C2 的修改（preRound 是舊的 T）。目標：C1 不記刪除（沒有紀錄、沒有 vault、橫幅沒有 T），canonical
    /// 仍有新標題的 T。修法前：C1 只看 preRound → 「殺得掉」→ 寫 vault、journal、發布刪除紀錄、跳橫幅，
    /// 但同一輪的合併裡 canonical 的 T 贏，T 根本沒被刪。**全部在同一天**（避開骨架 (e) 夾限的已知限制）。
    ///
    /// 和設計文件 (e) 的步驟差一處：C2 那一輪**讀不到成員記錄**（一次性的網路錯誤）。C2 若讀到並合併了成員記錄，
    /// 名單上這位成員的 absorbedTag 就前進到記錄目前的 tag，C1 下一輪對同一份記錄只解事件、不合併內容
    /// （`MemberMergeGate.decodePolicy` → eventsOnly），根本沒有候選標記，假刪除不會出現（修法前也綠，量不到）。
    /// 真實世界會出現假刪除的，正是「C2 改了 T 並發布，卻沒有吸收到成員帶著標記的那一版記錄」：C2 那一輪讀成員失敗、
    /// C2 是直接寫 dataJSON 的舊版、或成員 ③ 讀到舊 canonical 之後才寫記錄而 C2 剛好在中間發布。
    func testL4_creatorSiblingEditedTheTemplate_noPhantomDeletion() async throws {
        let p = try await bringUp(kidStars: 10)
        let t = p.seed.template1
        assignDeviceId("dev-C1", to: p.creator)
        let c2 = try await joinSiblingOfCreator(seed: p.seed, deviceId: "dev-C2")
        try await round(c2, "L4a-1 C2 第一輪")

        try await deleteTemplateOnMember(t, on: p.member)
        try await memberRound(p, "L4a-2 成員刪範本")
        try await waitForNextWholeSecond()
        try await editTemplate(t, title: "刷牙（改）", on: c2)
        await gateway.setMemberFetchError(memberRecordName, FamilyCloudError(code: .networkUnavailable, message: "flaky"),
                                          once: true)
        try await round(c2, "L4a-3 C2 改了範本並發布（這一輪讀不到成員記錄）")
        XCTAssertEqual(c2.service.creatorRoundDiagnostic?.contains("skipped=1"), true,
                       "前置：C2 這一輪略過成員（\(c2.service.creatorRoundDiagnostic ?? "nil")）")
        let afterC2 = try await serverSnapshot()
        XCTAssertEqual(afterC2.taskTemplates.first { $0.id == t }?.title, "刷牙（改）",
                       "前置：C2 發布了修改 → T 在 canonical、標題是新的")
        XCTAssertFalse(afterC2.tombstones?.contains { $0.id == t && $0.kind == "template" } ?? false,
                       "前置：canonical 沒有 T 的標記")
        let logAfterC2 = try await serverDeletionLog()
        XCTAssertFalse(logAfterC2.contains { $0.entityId == t.uuidString && $0.kind == "template" }, "前置：C2 沒記 T")
        XCTAssertEqual(template(t, on: p.creator)?.title, "刷牙", "前置：C1 還沒收到 C2 的修改")

        try await creatorRound(p, "L4a-4 C1（preRound 是舊的 T）一輪")
        XCTAssertNil(p.creator.service.syncError, p.creator.service.syncError ?? "")
        let log = try await serverDeletionLog()
        XCTAssertFalse(log.contains { $0.entityId == t.uuidString && $0.kind == "template" },
                       "L4：C1 不能記 T 的刪除（合併裡 canonical 的 T 贏）")
        XCTAssertNil(vault(of: p.creator).latestEntry(kind: "template", entityId: t.uuidString, code: code),
                     "L4：C1 的 vault 沒有 T 的檔")
        let banner = p.creator.service.creatorNewDeletionBanner
        XCTAssertFalse(banner?.keys.contains { $0.entityId == t.uuidString && $0.kind == "template" } ?? false,
                       "L4：C1 的橫幅沒有 T")
        let canonical = try await serverSnapshot()
        XCTAssertEqual(canonical.taskTemplates.first { $0.id == t }?.title, "刷牙（改）", "canonical 仍有 T（新標題）")
        XCTAssertEqual(template(t, on: p.creator)?.title, "刷牙（改）", "C1 本機拿到 C2 的修改")
        XCTAssertEqual(template(t, on: p.creator)?.isActive, true, "C1 本機的 T 沒被退役")
    }

    /// 漏掉的真刪除：C2 新建範本 T2 並發布；成員拿到後刪掉；C1 的 preRound 沒有 T2（還沒鏡射過來）。目標：C1 這一輪
    /// 照常偵測——canonical 沒有 T2、有 T2 的標記；刪除紀錄有 T2、vaultRef 指向 C1；C1 的 vault 有 T2 的檔，而且是從
    /// canonical 切出來的（含同一輪被停用的指派）。修法前：找不到實體 → 不記、沒有 vault，T2 就這樣被刪、無法復原（F3）。
    /// 這一支也覆蓋 vault 的後備切片：只修偵測器、不修 vault 時 `vaultRefs.count != detected.count`，這一輪（以及之後
    /// 每一輪）都會中止。
    func testL4_templateOnlyOnCanonical_memberDeletes_isLoggedAndVaulted() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        assignDeviceId("dev-C1", to: p.creator)
        let c2 = try await joinSiblingOfCreator(seed: p.seed, deviceId: "dev-C2")
        try await round(c2, "L4b-1 C2 第一輪")

        let t2 = try await createTemplate("新範本", kid: kid, on: c2)
        try await round(c2, "L4b-2 C2 新建範本並發布")
        let afterC2 = try await serverSnapshot()
        XCTAssertNotNil(afterC2.taskTemplates.first { $0.id == t2 }, "前置：canonical 有 T2")
        let assignment = try XCTUnwrap(afterC2.children.first { $0.id == kid }?.assignments.first { $0.templateId == t2 }?.id,
                                       "前置：canonical 有 T2 的指派")

        try await memberRound(p, "L4b-3 成員拿到 T2")
        XCTAssertEqual(template(t2, on: p.member)?.isActive, true, "前置：成員有 T2")
        try await deleteTemplateOnMember(t2, on: p.member)
        try await memberRound(p, "L4b-4 成員刪掉 T2")
        XCTAssertNil(template(t2, on: p.creator), "前置：C1 本機沒有 T2（還沒鏡射過來）")

        try await creatorRound(p, "L4b-5 C1（preRound 沒有 T2）一輪")
        XCTAssertNil(p.creator.service.syncError, "L4：這一輪不能中止（\(p.creator.service.syncError ?? "")）")
        XCTAssertNotEqual(p.creator.service.creatorRoundDiagnostic, "deletion-vault-write-failed",
                          "L4：vault 切不到就每一輪中止（死結）")
        let canonical = try await serverSnapshot()
        XCTAssertNil(canonical.taskTemplates.first { $0.id == t2 }, "canonical 沒有 T2")
        XCTAssertTrue(canonical.tombstones?.contains { $0.id == t2 && $0.kind == "template" } ?? false, "canonical 有 T2 的標記")
        let log = try await serverDeletionLog()
        let entry = log.first { $0.entityId == t2.uuidString && $0.kind == "template" }
        XCTAssertNotNil(entry, "L4：刪除紀錄有 T2")
        XCTAssertEqual(entry?.title, "新範本", "標題取自 canonical")
        XCTAssertEqual(entry?.vaultRef?.hasPrefix("dev-C1|"), true, "L4：vaultRef 指向 C1（\(entry?.vaultRef ?? "nil")）")
        let c1Vault = vault(of: p.creator)
        let file = try XCTUnwrap(entry?.vaultRef.flatMap { c1Vault.load(ref: $0, code: code, device: "dev-C1") },
                                 "L4：C1 的 vault 有 T2 的檔")
        XCTAssertEqual(file.payload.taskTemplates.map(\.id), [t2], "切片只有 T2")
        XCTAssertEqual(file.payload.taskTemplates.first?.title, "新範本", "從 canonical 切出來的（C1 本機從沒有 T2）")
        XCTAssertEqual(file.payload.children.flatMap(\.assignments).compactMap(\.id), [assignment],
                       "同一輪被停用的指派一起放進切片（M15）")
        let assignmentEntry = log.first { $0.entityId == assignment.uuidString && $0.kind == "assignment" }
        XCTAssertEqual(assignmentEntry?.vaultRef?.hasPrefix("dev-C1|"), true, "指派也記了、也有 vault")
    }
}
