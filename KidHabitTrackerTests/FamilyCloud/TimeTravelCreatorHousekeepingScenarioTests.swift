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
/// | 3a（H4-4，審查 P3-5） | 待送的事件超過一窗：結案、送下一批、第二次結案 | `testH4_4_eventsForAPermanentlyDeletedChild_backlogBeyondOneWindowResolvesOverTwoRounds` |
/// | 4（P3-2） | active 22 位（超過一輪讀取上限）：輪流讀、記憶保留、天天用的那位不再餓死 | `testSuspend_moreThanTwentyActiveMembers_pruningResumesAndNobodyStarves` |
/// | 4（P3-2） | 一位成員長期讀不到、但讀到過（有記憶） | `testSuspend_oneMemberUnreadableWithMemory_pruningContinues` |
/// | 4（P3-2） | 一位成員從一開始就讀不到（沒有記憶）：30 天內 suspend、之後 lapsed | `testSuspend_unreadableWithoutMemory_suspendsThirtyDaysThenLapses` |
@MainActor
final class TimeTravelCreatorHousekeepingScenarioTests: TimeTravelSyncHarness {

    // MARK: - 骨架自我檢查（G14）

    /// 建立者刪掉新加的小孩 kid2（同時有一個範本的刪除當對照）、成員確認兩段式卡片；`ageChildDeletion(kid2, 91)` 之後：
    /// kid2 的墓碑（伺服器 dataJSON、每台本機、成員記錄）、刪除紀錄、vault 檔名都往回推 91 天，範本的墓碑一秒都沒動；
    /// `extDataHash` 和 dataJSON 對得上；建立者下一輪沒有 §4.7 卡、也沒有把 kid2 的墓碑改回新的時間。
    /// 1.17.3 審查 P3-2：刪除之前成員替 kid2 記的一筆（held）在記錄上與 outbox 裡的 `at` 一起往回推 91 天（仍早於墓碑）。
    func testHarness_ageChildDeletionMovesOnlyThatChild() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid2 = try await addKid(on: p.creator)
        try await memberRound(p, "G14-1 成員拿到 kid2")
        XCTAssertNotNil(p.member.kid(kid2), "前置：成員有 kid2")
        let kid2Events = try await adjust(1, kid: kid2, on: p.member)
        let kid2EventId = try XCTUnwrap(kid2Events.first?.id, "前置：成員替 kid2 記了一筆")
        try await memberRound(p, "G14-1b 成員送出 kid2 的那一筆")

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
        let recordEventBefore = await memberRecordEvents().first { $0.id == kid2EventId }
        let recordAtBefore = try XCTUnwrap(recordEventBefore?.at, "前置：kid2 的那一筆在成員記錄上（held）")
        let outboxAtBefore = try XCTUnwrap(p.member.outbox.allEvents(code: code).first { $0.event.id == kid2EventId }?.event.at,
                                           "前置：kid2 的那一筆在成員 outbox")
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
        let recordEventAfter = await memberRecordEvents().first { $0.id == kid2EventId }
        let recordAtAfter = try XCTUnwrap(recordEventAfter?.at)
        XCTAssertEqual(recordAtAfter.timeIntervalSince(recordAtBefore), -shift, accuracy: 1, "成員記錄：kid2 事件的 at 往回推")
        let outboxAtAfter = try XCTUnwrap(p.member.outbox.allEvents(code: code).first { $0.event.id == kid2EventId }?.event.at)
        XCTAssertEqual(outboxAtAfter.timeIntervalSince(outboxAtBefore), -shift, accuracy: 1, "outbox：kid2 事件的 at 往回推")
        XCTAssertLessThanOrEqual(recordAtAfter, try XCTUnwrap(after[kidKey]), "推完仍早於墓碑（刪除之前記的）")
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
    ///
    /// 1.17.3 A、B 合併後（3a＋3b）：成員端的上傳視窗替新事件保留 32 KB（3b），記錄上那一整窗 held 事件吃滿事件預算時，
    /// 沒上傳過的那 53 筆在第 4 步的成員輪就送上記錄；第 4 步之後（還沒到 90 天、held 不結案）成員替 kid1 加一顆，
    /// 也照樣送上記錄、建立者套用（canonical 10＋1）——沒有 3b 時視窗滿而 noChange，這一顆送不出去。之後的筆數改用
    /// 「結案前記錄上的 kid2 事件」算（3b 讓它是全部 2,100 筆，不再是第一窗），kid1 最後是 10＋2。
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

        // 3a＋3b：還沒到 90 天、記錄上塞滿 kid2 的 held 事件（吃滿事件預算）——新事件靠保留預算照樣送得上記錄。
        let heldBytes = await memberRecordOnServer()?.starEventsJSON?.count ?? 0
        XCTAssertGreaterThan(heldBytes, MemberRecordPlanner.uploadEventBytesCap - MemberRecordPlanner.uploadNewEventReserveBytes,
                             "前置：記錄上的事件吃滿事件預算（保留預算才派得上用場）")
        let heldStillOnRecord = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(heldStillOnRecord.isSuperset(of: recorded), "前置：記錄上仍是那一整窗 kid2 的 held 事件")
        let plusOne = try await adjust(1, kid: kid1, on: p.member)
        let plusOneIds = Set(plusOne.map(\.id))
        XCTAssertEqual(plusOneIds.count, 1, "前置：成員替 kid1 記了一筆")
        try await memberRound(p, "3a＋3b-1 成員替 kid1 加一顆（記錄上的 held 吃滿預算）")
        let withNew = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(withNew.isSuperset(of: plusOneIds), "3b：保留預算讓新事件送得上記錄")
        XCTAssertTrue(withNew.isSuperset(of: recorded), "3b：記錄上已有的 held 照樣全帶")
        try await creatorRound(p, "3a＋3b-2 建立者套用 kid1 的新星星")
        let kid1WhileHeld = try await requireServerKid(kid1).currentStars
        XCTAssertEqual(kid1WhileHeld, 11, "3a＋3b：held 還沒結案、佔著記錄，kid1 的新星星照樣前進（canonical 10＋1）")
        let decidedWhileHeld = await bulkServerDecided()
        XCTAssertTrue(bulkIds.allSatisfy { decidedWhileHeld.decision(for: $0) == nil }, "還沒到 90 天：kid2 的事件不結案")
        let heldBeforeResolve = Set(await memberRecordEvents().map(\.id)).intersection(bulkIds)
        XCTAssertTrue(heldBeforeResolve.isSuperset(of: recorded), "前置：結案前記錄上的 kid2 事件至少是第一窗")
        // 合併前（只有 3a）這裡是第一窗 2,047 筆、另 53 筆留在 outbox；3b 之後 53 筆在第 4 步就靠保留預算上了記錄。
        XCTAssertEqual(heldBeforeResolve, bulkIds, "3b：沒上傳過的那幾筆也上了記錄，一筆都沒丟")
        XCTAssertNil(p.member.service.memberRecordDiagnostic, "3b：記錄照樣寫得進去（沒有 too-large、內容沒延後）")
        let recordBytes = await bulkMemberRecordBytes()
        XCTAssertLessThanOrEqual(recordBytes, MemberRecordPlanner.uploadRecordBytesTarget, "3b：整筆 ≤ 900 KB")

        try await ageChildDeletion(kid2, byDays: 91)
        try await creatorRound(p, "3a-5a 建立者（記錄上的 extStarsWritten 可能還帶著 kid2）")
        try await creatorRound(p, "3a-5b 建立者再一輪")
        let decided = await bulkServerDecided()
        let unresolved = heldBeforeResolve.filter { decided.decision(for: $0) != .skipped }
        XCTAssertTrue(unresolved.isEmpty, "3a：記錄上那一整窗都以略過結案（還有 \(unresolved.count) 筆沒有）")
        let appliedAfterResolve = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(appliedAfterResolve.isDisjoint(with: bulkIds), "3a：結案是略過，不進 A")
        let resolvedDiag = p.creator.service.creatorRoundDiagnostic ?? ""
        XCTAssertTrue(resolvedDiag.contains("heldResolved=\(heldBeforeResolve.count)"), "3a：診斷記下結案筆數（\(resolvedDiag)）")
        let kid1AfterResolve = try await requireServerKid(kid1).currentStars
        XCTAssertEqual(kid1AfterResolve, 11, "3a：kid1 不受影響（第 4 步之後加的那一顆還在）")

        try await memberRound(p, "3a-6a 成員看到已決定")
        let onRecordAfter = Set(await memberRecordEvents().map(\.id)).intersection(bulkIds)
        XCTAssertTrue(onRecordAfter.isDisjoint(with: heldBeforeResolve), "成員：已結案的從記錄拿掉")
        let leftInOutbox = Set(p.member.outbox.allEvents(code: code).map(\.event.id)).intersection(bulkIds)
        XCTAssertEqual(leftInOutbox, bulkIds.subtracting(heldBeforeResolve), "成員：outbox 只剩從沒上傳過的那幾筆（3b 之後通常沒有）")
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
        XCTAssertEqual(kid1Final, 12, "kid1 的新星星照常前進（第 4 步之後那一顆＋這一顆）")
    }

    /// 審查 P3-5：3b 之後上面那支的 2,100 筆在結案前就全部上了記錄，「從沒上傳過的事件 → 送上去 → 第二次結案」那一段空轉。
    /// 這一支把待送的 kid2 事件加到 4,500 筆（第一次成員輪只送得上一窗，之後每輪只多約 110 筆保留預算）：
    /// * 第一次結案只結掉當時記錄上的那一批，outbox 還留著一大批從沒上傳過的（`leftInOutbox` 非空）；
    /// * 成員下一輪拿掉已結案的、把下一批送上記錄 → 建立者第二次（以後）結案，`heldResolved` 大於 0；
    /// * 幾輪之後 outbox 與記錄都沒有 kid2 的事件，4,500 筆全部是略過、沒有一筆進 A；kid1 的新星星照常前進。
    func testH4_4_eventsForAPermanentlyDeletedChild_backlogBeyondOneWindowResolvesOverTwoRounds() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid1 = p.seed.kidId
        let kid2 = try await addKid(on: p.creator)
        try await memberRound(p, "3a-B-1 成員拿到 kid2")
        XCTAssertNotNil(p.member.kid(kid2), "前置：成員有 kid2")

        let bulk = try await bulkFillOutbox(on: p.member, kid: kid2, count: 4_500)
        let bulkIds = Set(bulk.map(\.id))
        try await memberRound(p, "3a-B-2 成員送出第一窗")
        let firstWindow = Set(await memberRecordEvents().map(\.id)).intersection(bulkIds)
        XCTAssertGreaterThan(firstWindow.count, 1_000, "前置：記錄上有一整窗的 kid2 事件")
        XCTAssertLessThan(firstWindow.count, bulkIds.count, "前置：第一次成員輪只送得上一窗")

        try await deleteChildOnCreator(kid2, on: p.creator)
        try await creatorRound(p, "3a-B-3 建立者刪掉 kid2")
        try await memberRound(p, "3a-B-4 成員收到墓碑")
        if p.member.kid(kid2) != nil {
            XCTAssertTrue(TimeTravelAdapter.pendingRemoteChildDeletions().contains(kid2), "前置：成員出現兩段式卡片")
            try await deleteChildOnCreator(kid2, on: p.member)
            try await memberRound(p, "3a-B-4b 成員確認刪除")
        }
        XCTAssertNil(p.member.kid(kid2), "前置：kid2 已從成員 store 消失")

        try await ageChildDeletion(kid2, byDays: 91)
        let heldBeforeFirst = Set(await memberRecordEvents().map(\.id)).intersection(bulkIds)
        XCTAssertLessThan(heldBeforeFirst.count, bulkIds.count, "前置：第一次結案前，還有一批從沒上傳過")
        try await creatorRound(p, "3a-B-5a 建立者（記錄上的 extStarsWritten 可能還帶著 kid2）")
        try await creatorRound(p, "3a-B-5b 建立者第一次結案")
        let decidedFirst = await bulkServerDecided()
        XCTAssertTrue(heldBeforeFirst.allSatisfy { decidedFirst.decision(for: $0) == .skipped }, "第一次結案：記錄上那一批都略過")
        let firstDiag = p.creator.service.creatorRoundDiagnostic ?? ""
        XCTAssertTrue(firstDiag.contains("heldResolved=\(heldBeforeFirst.count)"), "第一次結案的筆數（\(firstDiag)）")

        try await memberRound(p, "3a-B-6 成員拿掉已結案的、送下一批")
        let leftInOutbox = Set(p.member.outbox.allEvents(code: code).map(\.event.id)).intersection(bulkIds)
        XCTAssertFalse(leftInOutbox.isEmpty, "P3-5：第一次結案之後 outbox 還有從沒上傳過的那一批（這條路徑真的有走到）")
        XCTAssertEqual(leftInOutbox, bulkIds.subtracting(heldBeforeFirst), "outbox 只剩第一次沒結案的")
        let onRecordAfterFirst = Set(await memberRecordEvents().map(\.id)).intersection(bulkIds)
        XCTAssertTrue(onRecordAfterFirst.isDisjoint(with: heldBeforeFirst), "已結案的從記錄拿掉、不再送")

        var laterResolved: [Int] = []
        for round in 1...6 {
            try await creatorRound(p, "3a-B-7 建立者第 \(round + 1) 次結案")
            let diagnostic = p.creator.service.creatorRoundDiagnostic ?? ""
            if let range = diagnostic.range(of: "heldResolved="),
               let count = Int(diagnostic[range.upperBound...].prefix { $0.isNumber }) {
                laterResolved.append(count)
            }
            try await memberRound(p, "3a-B-8 成員看到已決定（第 \(round) 輪）")
            let remaining = Set(p.member.outbox.allEvents(code: code).map(\.event.id)).intersection(bulkIds)
            if remaining.isEmpty { break }
        }
        XCTAssertGreaterThan(laterResolved.first ?? 0, 0, "P3-5：第二次結案真的結到東西（\(laterResolved)）")
        XCTAssertEqual(laterResolved.reduce(0, +), bulkIds.count - heldBeforeFirst.count, "之後幾次結案加起來＝第一次沒結到的")

        let decided = await bulkServerDecided()
        let unresolved = bulkIds.filter { decided.decision(for: $0) != .skipped }
        XCTAssertTrue(unresolved.isEmpty, "4,500 筆全部以略過結案（還有 \(unresolved.count) 筆沒有）")
        let applied = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(applied.isDisjoint(with: bulkIds), "結案是略過，不進 A")
        let finalOutbox = Set(p.member.outbox.allEvents(code: code).map(\.event.id)).intersection(bulkIds)
        XCTAssertTrue(finalOutbox.isEmpty, "成員 outbox 沒有 kid2 的事件（還有 \(finalOutbox.count) 筆）")
        let finalRecord = Set(await memberRecordEvents().map(\.id)).intersection(bulkIds)
        XCTAssertTrue(finalRecord.isEmpty, "記錄上不再帶 kid2 的事件")

        try await adjust(1, kid: kid1, on: p.member)
        try await memberRound(p, "3a-B-9a 成員替 kid1 加一顆")
        try await creatorRound(p, "3a-B-9b 建立者套用")
        let kid1Final = try await requireServerKid(kid1).currentStars
        XCTAssertEqual(kid1Final, 11, "kid1 的新星星照常前進")
    }

    // MARK: - 4（審查 P3-2）：`.suspend` 長期成立

    /// active 22 位：20 位閒置 200 天（G15）、1 位 x 的記錄帶 x1（剛寫的）、加上天天用的成員。
    /// * 第 1 天兩輪讀遍 22 位（輪流讀，F1），x1、e 進 A；第 2 天成員把 e 從記錄拿掉。
    /// * 第 30、60、90、121、122 天建立者各一輪：每輪只讀 20 位，沒讀到的用記憶當保留集合（F2）→ 不再整輪 `.suspend`，
    ///   第 122 天 A 剪掉 e；x 那幾輪沒讀到時靠記憶保住 x1（第 122 天正是靠記憶的那一輪）。
    /// * 第 123 天 x 的裝置回來重寫記錄（x1 還在、修改時間是新的）：x1 在 A → 不再套用；成員加一顆星 → 兩輪內合併。
    /// 修復前：fetchTargets 只看 `lastSeenAt`，閒置的 20 位每輪佔滿名額，x 與成員永遠讀不到（餓死：e、x1、+1 都不進 canonical），
    /// 而且每輪都 `.suspend`、A 從不修剪。
    func testSuspend_moreThanTwentyActiveMembers_pruningResumesAndNobodyStarves() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        let epoch = try await serverEpoch()
        try await seedActiveMembers(count: 20, idle: true, idPrefix: "_idle")
        let x1 = StarEvent.general(src: "adj:housekeeping-x1", child: kid, dCur: 3, dTot: 3, ep: epoch, by: "_x00")
        let xSeeded = try await seedActiveMembers(count: 1, idle: false, events: [0: [x1]], idPrefix: "_x")
        let x = try XCTUnwrap(xSeeded.first)
        let activeCount = try await serverRoster().members.filter { $0.status == MemberRosterStatus.active }.count
        XCTAssertEqual(activeCount, 22, "前置：active 22 位（超過一輪讀取上限 \(FamilyRoster.maxFetchTargets)）")

        let earned = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        let eIds = Set(earned.events.map(\.id))
        XCTAssertFalse(eIds.isEmpty, "前置：核准記了事件 e")
        try await memberRound(p, "S1-0 第 0 天成員送出 e")

        try await creatorRound(p, at: 1, "S1-1a 第 1 天建立者（讀最久沒試過的 20 位）")
        try await creatorRound(p, at: 1, "S1-1b 第 1 天建立者再一輪（輪到其餘 2 位）")
        var diagnostics = [p.creator.service.creatorRoundDiagnostic ?? ""]
        let appliedDay1 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(eIds.isSubset(of: appliedDay1), "輪流讀：兩輪內讀到天天用的成員，e 進 A")
        XCTAssertTrue(appliedDay1.contains(x1.id), "輪流讀：兩輪內讀到 x，x1 進 A")
        let canonicalDay1 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonicalDay1, 10 + earned.delta + 3, "前置：canonical＝10＋δ＋3")

        try await memberRound(p, at: 2, "S1-2 第 2 天成員（e 從記錄拿掉）")
        let onRecordDay2 = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(onRecordDay2.isDisjoint(with: eIds), "前置：e 已不在成員記錄上")
        for day in [30.0, 60, 90, 121, 122] {
            try await creatorRound(p, at: day, "S1 第 \(Int(day)) 天建立者")
            diagnostics.append(p.creator.service.creatorRoundDiagnostic ?? "")
        }
        let appliedDay122 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(appliedDay122.isDisjoint(with: eIds), "第 122 天：e 已不在任何記錄上，A 照常修剪（不再整輪 .suspend）")
        XCTAssertTrue(appliedDay122.contains(x1.id), "第 122 天：x 的記錄還帶著 x1，沒讀到 x 的那一輪靠記憶保留")
        let canonicalDay122 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonicalDay122, canonicalDay1, "canonical 不變")

        await housekeepingTouchMemberRecord(x.recordName)
        try await advanceTo(day: 123)
        try await adjust(1, kid: kid, on: p.member)
        try await memberRound(p, "S1-3 第 123 天成員加一顆星")
        try await creatorRound(p, "S1-4a 第 123 天建立者")
        diagnostics.append(p.creator.service.creatorRoundDiagnostic ?? "")
        try await creatorRound(p, "S1-4b 第 123 天建立者再一輪")
        diagnostics.append(p.creator.service.creatorRoundDiagnostic ?? "")
        let canonicalDay123 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonicalDay123, canonicalDay1 + 1, "成員的 +1 兩輪內合併、x1 沒有被重新套用")
        let appliedDay123 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(appliedDay123.contains(x1.id), "x1 仍在 A")
        for (index, diagnostic) in diagnostics.enumerated() {
            XCTAssertFalse(diagnostic.contains("pins=suspend"), "第 \(index) 筆診斷不該整輪不修剪：\(diagnostic)")
        }
        XCTAssertTrue(diagnostics.contains { $0.contains("pins=memory:") }, "有幾輪靠記憶保留（診斷看得到）")
    }

    /// 一位成員 y 讀到過一次（記憶建立，y1 進 A），之後每輪讀取都失敗（非 unknownItem → 略過）：
    /// 有記憶就照記憶保留，A 照常修剪——第 122 天 A 不含 e、含 y1；第 130 天錯誤消失、y 的裝置重寫記錄 → y1 不重複套用。
    /// 修復前：y 每輪都被略過 → 整輪 `.suspend`，A 從不修剪（第 122 天 e 還在）。
    func testSuspend_oneMemberUnreadableWithMemory_pruningContinues() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        let epoch = try await serverEpoch()
        let y1 = StarEvent.general(src: "adj:housekeeping-y1", child: kid, dCur: 2, dTot: 2, ep: epoch, by: "_y00")
        let ySeeded = try await seedActiveMembers(count: 1, idle: false, events: [0: [y1]], idPrefix: "_y")
        let y = try XCTUnwrap(ySeeded.first)

        let earned = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        let eIds = Set(earned.events.map(\.id))
        try await memberRound(p, "S2-0 第 0 天成員送出 e")
        try await creatorRound(p, at: 1, "S2-1 第 1 天建立者（y 讀得到，記憶建立）")
        let appliedDay1 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(eIds.isSubset(of: appliedDay1) && appliedDay1.contains(y1.id), "前置：e、y1 進 A")
        let canonicalDay1 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonicalDay1, 10 + earned.delta + 2)

        await gateway.setMemberFetchError(y.recordName, FamilyCloudError(code: .serviceUnavailable, message: "busy"))
        try await memberRound(p, at: 2, "S2-2 第 2 天成員（e 從記錄拿掉）")
        var diagnostics: [String] = []
        for day in [30.0, 60, 90, 121, 122] {
            try await creatorRound(p, at: day, "S2 第 \(Int(day)) 天建立者（y 讀不到）")
            diagnostics.append(p.creator.service.creatorRoundDiagnostic ?? "")
        }
        let appliedDay122 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(appliedDay122.isDisjoint(with: eIds), "第 122 天：A 照常修剪 e（y 讀不到但有記憶）")
        XCTAssertTrue(appliedDay122.contains(y1.id), "第 122 天：y1 靠記憶保留")
        for diagnostic in diagnostics {
            XCTAssertFalse(diagnostic.contains("pins=suspend"), diagnostic)
            XCTAssertTrue(diagnostic.contains("pins=memory:1"), diagnostic)
        }

        await gateway.clearMemberFetchErrors()
        await housekeepingTouchMemberRecord(y.recordName)
        try await creatorRound(p, at: 130, "S2-3 第 130 天 y 回來（記錄重寫，y1 還在上面）")
        let canonicalDay130 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonicalDay130, canonicalDay1, "y1 沒有重複套用")
        let appliedDay130 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(appliedDay130.contains(y1.id))
    }

    /// 一位成員 y 從一開始就讀不到（沒有記憶）：第一次沒讀到起 30 天內整輪 `.suspend`（保守），滿 30 天之後不再擋修剪
    /// （`pins=lapsed:1`，他的 id 不在保留集合）；第 152 天 A 不含 e。
    /// 修復前：每輪都 `.suspend`，永遠不 lapsed，A 從不修剪。
    func testSuspend_unreadableWithoutMemory_suspendsThirtyDaysThenLapses() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        let ySeeded = try await seedActiveMembers(count: 1, idle: false, idPrefix: "_y")
        let y = try XCTUnwrap(ySeeded.first)
        await gateway.setMemberFetchError(y.recordName, FamilyCloudError(code: .serviceUnavailable, message: "busy"))

        let earned = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        let eIds = Set(earned.events.map(\.id))
        try await memberRound(p, "S3-0 第 0 天成員送出 e")
        try await creatorRound(p, at: 1, "S3-1 第 1 天建立者（y 第一次沒讀到）")
        let day1 = p.creator.service.creatorRoundDiagnostic ?? ""
        XCTAssertTrue(day1.contains("pins=suspend"), "第 1 天：沒有記憶、未滿 30 天 → 整輪不修剪（\(day1)）")
        let appliedDay1 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(eIds.isSubset(of: appliedDay1), "前置：e 進 A")
        try await memberRound(p, at: 2, "S3-2 第 2 天成員（e 從記錄拿掉）")

        try await creatorRound(p, at: 29, "S3-3 第 29 天建立者")
        let day29 = p.creator.service.creatorRoundDiagnostic ?? ""
        XCTAssertTrue(day29.contains("pins=suspend"), "第 29 天：還沒滿 30 天（\(day29)）")
        for day in [31.0, 60, 90, 121, 152] {
            try await creatorRound(p, at: day, "S3 第 \(Int(day)) 天建立者")
            let diagnostic = p.creator.service.creatorRoundDiagnostic ?? ""
            XCTAssertTrue(diagnostic.contains("pins=lapsed:1"), "第 \(Int(day)) 天：滿 30 天 → lapsed（\(diagnostic)）")
            XCTAssertFalse(diagnostic.contains("pins=suspend"), diagnostic)
        }
        let appliedDay152 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(appliedDay152.isDisjoint(with: eIds), "第 152 天：A 照常修剪 e")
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
