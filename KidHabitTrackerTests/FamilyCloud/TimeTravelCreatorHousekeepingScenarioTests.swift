import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.3（實作者 B）：建立者端的家務——指向已永久刪除小孩的成員事件結案（3a）、`.suspend` 長期成立（4）。
/// 設計：`DESIGN_sync_followups_2.md` 第 3、4 節；骨架能力 G13–G16 見第 5 節（`TimeTravelHarness+Housekeeping.swift`）。
///
/// | 項目 | 情境 | 測試 |
/// |---|---|---|
/// | G14 | 骨架：只推一個小孩的刪除時間 | `testHarness_ageChildDeletionMovesOnlyThatChild` |
/// | 3a（H4-4） | 成員記錄塞滿指向已永久刪除小孩的事件 | `testH4_4_eventsForAPermanentlyDeletedChild_areResolvedAndStopBlocking` |
@MainActor
final class TimeTravelCreatorHousekeepingScenarioTests: TimeTravelSyncHarness {

    // MARK: - 骨架自我檢查（G14）

    /// 建立者刪掉新加的小孩 kid2（同時有一個範本的刪除當對照）、成員確認兩段式卡片；`ageChildDeletion(kid2, 91)` 之後：
    /// kid2 的墓碑（伺服器 dataJSON、每台本機、成員記錄）、刪除紀錄、vault 檔名都往回推 91 天，範本的墓碑一秒都沒動；
    /// `extDataHash` 和 dataJSON 對得上；建立者下一輪沒有 §4.7 卡、也沒有把 kid2 的墓碑改回新的時間。
    func testHarness_ageChildDeletionMovesOnlyThatChild() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid2 = try await addKid(on: p.creator)
        try await memberRound(p, "G14-1 成員拿到 kid2")
        XCTAssertNotNil(p.member.kid(kid2), "前置：成員有 kid2")

        try await deleteTemplateOnMember(p.seed.template2, on: p.creator)
        try await deleteChildOnCreator(kid2, on: p.creator)
        try await creatorRound(p, "G14-2 建立者發布刪除")
        try await memberRound(p, "G14-3 成員收到墓碑")
        if p.member.kid(kid2) != nil {
            XCTAssertTrue(TimeTravelAdapter.pendingRemoteChildDeletions().contains(kid2), "前置：成員出現兩段式卡片")
            try await deleteChildOnCreator(kid2, on: p.member)
            try await memberRound(p, "G14-4 成員確認刪除")
        }
        try await creatorRound(p, "G14-5 建立者讀到成員確認後的記錄")
        XCTAssertNil(p.member.kid(kid2), "前置：kid2 已從成員 store 消失")
        XCTAssertNil(p.creator.kid(kid2), "前置：kid2 已從建立者 store 消失")

        let shift: TimeInterval = 91 * 86_400
        let before = try await housekeepingServerTombstones()
        let kidKey = "\(Tombstone.Kind.profile.rawValue)|\(kid2.uuidString)"
        let kidBefore = try XCTUnwrap(before[kidKey], "前置：伺服器上有 kid2 的墓碑")
        XCTAssertGreaterThan(before.count, 1, "前置：還有其他實體（範本／指派）的墓碑當對照")
        let creatorLocalBefore = Self.localMarks(p.creator)
        let memberLocalBefore = Self.localMarks(p.member)
        let logBefore = try await serverDeletionLog().filter { $0.entityId.uppercased() == kid2.uuidString }
        XCTAssertFalse(logBefore.isEmpty, "前置：刪除紀錄有 kid2")
        let vaultBefore = vault(of: p.creator).entries(code: code).filter { $0.entityId == kid2.uuidString }
        XCTAssertEqual(vaultBefore.count, 1, "前置：建立者的 vault 有 kid2")
        let memberRecordMarkBefore = await memberRecordTombstones()[kidKey]
        let hashMatchedBefore = await housekeepingDataHashMatches()
        XCTAssertTrue(hashMatchedBefore, "前置：extDataHash 對得上")

        try await ageChildDeletion(kid2, byDays: 91)

        let after = try await housekeepingServerTombstones()
        XCTAssertEqual(try XCTUnwrap(after[kidKey]).timeIntervalSince(kidBefore), -shift, accuracy: 1,
                       "伺服器：kid2 的墓碑往回推 91 天")
        for (key, date) in before where key != kidKey {
            XCTAssertEqual(after[key], date, "伺服器：\(key) 的墓碑不動")
        }
        let hashMatchedAfter = await housekeepingDataHashMatches()
        XCTAssertTrue(hashMatchedAfter, "extDataHash 跟著 dataJSON 重算")
        for (device, marksBefore) in [(p.creator, creatorLocalBefore), (p.member, memberLocalBefore)] {
            let marksAfter = Self.localMarks(device)
            for (key, date) in marksBefore {
                let expected = key == kidKey ? date.addingTimeInterval(-shift) : date
                XCTAssertEqual(try XCTUnwrap(marksAfter[key]).timeIntervalSince(expected), 0, accuracy: 1,
                               "\(device.label) 本機：\(key)")
            }
        }
        if let memberRecordMarkBefore {
            let movedMarks = await memberRecordTombstones()
            let moved = try XCTUnwrap(movedMarks[kidKey])
            XCTAssertEqual(moved.timeIntervalSince(memberRecordMarkBefore), -shift, accuracy: 1, "成員記錄：kid2 的墓碑往回推")
        }
        let logAfter = try await serverDeletionLog().filter { $0.entityId.uppercased() == kid2.uuidString }
        XCTAssertEqual(logAfter.count, logBefore.count)
        for (old, new) in zip(logBefore, logAfter) {
            XCTAssertEqual(new.deletedAt.timeIntervalSince(old.deletedAt), -shift, accuracy: 1, "刪除紀錄：deletedAt 往回推")
        }
        let vaultAfter = vault(of: p.creator).entries(code: code).filter { $0.entityId == kid2.uuidString }
        XCTAssertEqual(vaultAfter.count, 1)
        XCTAssertEqual(try XCTUnwrap(vaultAfter.first).deletedAt.timeIntervalSince(try XCTUnwrap(vaultBefore.first).deletedAt),
                       -shift, accuracy: 1, "vault：檔名裡的 deletedAt 往回推")
        for entry in logAfter {
            guard let ref = entry.vaultRef, let parsed = DeletionVault.parse(ref: ref) else { continue }
            XCTAssertEqual(parsed.fileName, vaultAfter.first?.fileName, "刪除紀錄的 vaultRef 跟著改名")
        }

        try await creatorRound(p, "G14-6 建立者下一輪")
        XCTAssertNil(p.creator.service.creatorLegacyOverwrite, "沒有 §4.7 卡（extDataHash 對得上）")
        XCTAssertNil(p.creator.service.syncError, p.creator.service.syncError ?? "")
        let afterRound = try await housekeepingServerTombstones()
        XCTAssertEqual(try XCTUnwrap(afterRound[kidKey]).timeIntervalSince(kidBefore), -shift, accuracy: 1,
                       "建立者下一輪沒有把 kid2 的墓碑改回新的時間")
        try await memberRound(p, "G14-7 成員下一輪")
        try await creatorRound(p, "G14-8 建立者再一輪")
        let settled = try await housekeepingServerTombstones()
        XCTAssertEqual(try XCTUnwrap(settled[kidKey]).timeIntervalSince(kidBefore), -shift, accuracy: 1,
                       "成員重寫記錄之後仍是推過的時間")
        XCTAssertNil(p.creator.kid(kid2), "kid2 沒有復活")
        XCTAssertNil(p.member.kid(kid2), "kid2 沒有復活")
    }

    // MARK: - 3a（H4-4）：指向已永久刪除小孩的成員事件由建立者結案

    /// 成員記錄上一整窗的 kid2 事件（held）、建立者刪掉 kid2：
    /// * 刪除當下（墓碑新、刪除紀錄還在、vault 30 天內）：held、不進 A、**不**結案；
    /// * 刪除推到 91 天前：建立者第一輪 `extStarsWritten` 還帶著 kid2（vault 續帶的暫存這一輪才丟），第二輪把記錄上那一整窗
    ///   以 `.skipped` 記進已決定、A 不含、診斷 `heldResolved=`；
    /// * 成員下一輪照 I5 從記錄與 outbox 拿掉，剩下沒上傳過的那幾筆送上去、再結案一次，outbox 清空；
    /// * 之後 kid1 的新星星照常前進（canonical 10＋1）。
    /// 修復前：第二輪之後已決定一筆都沒有，held 永遠沒有結局（第 5 步的斷言紅）。
    func testH4_4_eventsForAPermanentlyDeletedChild_areResolvedAndStopBlocking() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid1 = p.seed.kidId
        let kid2 = try await addKid(on: p.creator)
        try await memberRound(p, "3a-1 成員拿到 kid2")
        XCTAssertNotNil(p.member.kid(kid2), "前置：成員有 kid2")

        let bulk = try await bulkFillOutbox(on: p.member, kid: kid2, count: 2_100)
        let bulkIds = Set(bulk.map(\.id))
        try await memberRound(p, "3a-2 成員送出第一窗")
        let recorded = Set(await memberRecordEvents().map(\.id)).intersection(bulkIds)
        XCTAssertGreaterThan(recorded.count, 1_000, "前置：記錄上有一整窗的 kid2 事件")
        XCTAssertLessThan(recorded.count, bulkIds.count, "前置：視窗沒有全部送上去（記錄上已有的佔滿視窗）")

        try await deleteChildOnCreator(kid2, on: p.creator)
        try await creatorRound(p, "3a-3 建立者刪掉 kid2")
        let appliedAfterDelete = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(appliedAfterDelete.isDisjoint(with: bulkIds), "刪除當下：kid2 的事件不進 A（I5）")
        let decidedAfterDelete = await bulkServerDecided()
        XCTAssertTrue(bulkIds.allSatisfy { decidedAfterDelete.decision(for: $0) == nil },
                      "刪除當下：還不是永久刪除（墓碑新、刪除紀錄還在、vault 30 天內），不結案")
        let heldDiag = p.creator.service.creatorRoundDiagnostic ?? ""
        XCTAssertFalse(heldDiag.contains("held=0 "), "刪除當下：診斷 held 大於 0（\(heldDiag)）")

        try await memberRound(p, "3a-4 成員收到墓碑")
        if p.member.kid(kid2) != nil {
            XCTAssertTrue(TimeTravelAdapter.pendingRemoteChildDeletions().contains(kid2), "前置：成員出現兩段式卡片")
            try await deleteChildOnCreator(kid2, on: p.member)
            try await memberRound(p, "3a-4b 成員確認刪除")
        }
        XCTAssertNil(p.member.kid(kid2), "前置：kid2 已從成員 store 消失")

        try await ageChildDeletion(kid2, byDays: 91)
        try await creatorRound(p, "3a-5a 建立者（記錄上的 extStarsWritten 可能還帶著 kid2）")
        try await creatorRound(p, "3a-5b 建立者再一輪")
        let decided = await bulkServerDecided()
        let unresolved = recorded.filter { decided.decision(for: $0) != .skipped }
        XCTAssertTrue(unresolved.isEmpty, "3a：記錄上那一整窗都以略過結案（還有 \(unresolved.count) 筆沒有）")
        let appliedAfterResolve = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(appliedAfterResolve.isDisjoint(with: bulkIds), "3a：結案是略過，不進 A")
        let resolvedDiag = p.creator.service.creatorRoundDiagnostic ?? ""
        XCTAssertTrue(resolvedDiag.contains("heldResolved=\(recorded.count)"), "3a：診斷記下結案筆數（\(resolvedDiag)）")
        let kid1AfterResolve = try await requireServerKid(kid1).currentStars
        XCTAssertEqual(kid1AfterResolve, 10, "3a：kid1 不受影響")

        try await memberRound(p, "3a-6a 成員看到已決定")
        let onRecordAfter = Set(await memberRecordEvents().map(\.id)).intersection(bulkIds)
        XCTAssertTrue(onRecordAfter.isDisjoint(with: recorded), "成員：已結案的從記錄拿掉")
        let leftInOutbox = Set(p.member.outbox.allEvents(code: code).map(\.event.id)).intersection(bulkIds)
        XCTAssertEqual(leftInOutbox, bulkIds.subtracting(recorded), "成員：outbox 只剩從沒上傳過的那幾筆")
        try await memberRound(p, "3a-6b 成員送出剩下的")
        try await creatorRound(p, "3a-6c 建立者結案剩下的")
        try await memberRound(p, "3a-6d 成員看到已決定")
        let finalOutbox = Set(p.member.outbox.allEvents(code: code).map(\.event.id)).intersection(bulkIds)
        XCTAssertTrue(finalOutbox.isEmpty, "成員：kid2 的事件全部有了結局（outbox 還有 \(finalOutbox.count) 筆）")
        let finalRecord = Set(await memberRecordEvents().map(\.id)).intersection(bulkIds)
        XCTAssertTrue(finalRecord.isEmpty, "成員：記錄上不再帶 kid2 的事件")

        try await adjust(1, kid: kid1, on: p.member)
        try await memberRound(p, "3a-7a 成員替 kid1 加一顆")
        try await creatorRound(p, "3a-7b 建立者套用")
        let kid1Final = try await requireServerKid(kid1).currentStars
        XCTAssertEqual(kid1Final, 11, "kid1 的新星星照常前進")
    }

    // MARK: - 工具

    /// 這台本機 `Family.tombstones`（`kind|id` → deletedAt）。
    private static func localMarks(_ device: TimeTravelDevice) -> [String: Date] {
        var marks: [String: Date] = [:]
        for mark in device.family.tombstones { marks["\(mark.kind)|\(mark.id.uuidString)"] = mark.deletedAt }
        return marks
    }

    /// 成員記錄 dataJSON 裡的墓碑（`kind|id` → deletedAt）；沒有內容＝空。
    private func memberRecordTombstones() async -> [String: Date] {
        guard let data = await gateway.memberRecords[memberRecordName]?.dataJSON,
              let snapshot = try? MemberRecordCoder.decoder.decode(FamilySnapshotData.self, from: data) else { return [:] }
        var marks: [String: Date] = [:]
        for mark in snapshot.tombstones ?? [] { marks["\(mark.kind)|\(mark.id.uuidString)"] = mark.deletedAt }
        return marks
    }
}
