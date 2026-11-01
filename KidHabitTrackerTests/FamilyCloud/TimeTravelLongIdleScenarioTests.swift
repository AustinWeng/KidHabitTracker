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
/// | X1-b | 同一個 Apple ID 的兄弟裝置天天用、這台閒置 125 天 | `testX1_siblingIdle125Days_outboxEventNotResent` |
/// | H4 | T1：建立者久未開，成員累積 4,500 筆（事件超過 1 MB） | `testH4_T1_creatorAway_backlogDrainsWithoutLimitExceeded` |
/// | P3-2 | 成員 outbox 已有 5,000 筆，再校正一次 | `testP3_2_memberOutboxPastFiveThousand_stillRecordsStars` |
/// | 1.17.3 P3-8 | 家長移出閒置的 iPad、超過 120 天後重新允許 | `testP3_8_reallowedAfter120Days_idleDeviceDoesNotResendAppliedEvent` |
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

    /// X1-b（同一個 Apple ID 的兄弟成員裝置）：iPad（B1）第 0 天核准、送出 e 之後閒置；iPhone（B2）天天用，
    /// 第 2 天看到 e 在 A 就把它從記錄上拿掉。第 121 天 A 修剪 e（記錄上已經沒有，照常剪）。
    /// 第 125 天 B1 回來：outbox 裡的 e 已上傳超過 90 天、記錄上沒有、A 也沒有 → 視為兄弟裝置處理過（C2 upAt 規則），不再送出。
    /// 修復前：B1 把 e 聯集回記錄，建立者第二次套用（10＋2δ）。
    func testX1_siblingIdle125Days_outboxEventNotResent() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        let base = try await requireServerKid(kid).currentStars
        let b2 = try await joinSiblingOfMember(mirrorOf: p.member, seed: p.seed)
        let review = try await memberActivation(on: b2, expecting: .secondDevice, keep: true, deviceTag: "b2-tag")
        XCTAssertEqual(review.phase, .activated, "前置：B2 §6.4 完成（\(review.diagnostic ?? "-")）")
        try await round(b2, "X1-b 前置 B2 第一輪")

        let earned = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        let ids = Set(earned.events.map(\.id))
        XCTAssertFalse(ids.isEmpty, "前置：B1 核准記了事件 e")
        try await memberRound(p, "X1-b-0 第 0 天 B1 送出後閒置")
        let uploaded = Dictionary(uniqueKeysWithValues: p.member.outbox.allEvents(code: code).map { ($0.event.id, $0) })
        for id in ids {
            XCTAssertNotNil(uploaded[id]?.upAt, "X1-b：B1 寫入成功的同一輪替 e 記下第一次上傳時間")
        }

        try await creatorRound(p, at: 1, "X1-b-1 第 1 天建立者套用")
        try await advanceTo(day: 2)
        try await round(b2, "X1-b-2 第 2 天 B2（看到 e 在 A）")
        let snapshot6 = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(snapshot6.isDisjoint(with: ids), "前置：B2 把 e 從記錄上拿掉")

        for (creatorDay, siblingDay) in [(30.0, 31.0), (60, 61), (90, 91)] {
            try await creatorRound(p, at: creatorDay, "X1-b 第 \(Int(creatorDay)) 天建立者")
            try await advanceTo(day: siblingDay)
            try await round(b2, "X1-b 第 \(Int(siblingDay)) 天 B2")
        }
        try await creatorRound(p, at: 121, "X1-b 第 121 天建立者")
        let snapshot7 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(snapshot7.isDisjoint(with: ids),
                      "前置：記錄上沒有 e，第 121 天 A 照常修剪")

        try await memberRound(p, at: 125, "X1-b-3 第 125 天 B1 回來")
        XCTAssertTrue(Set(p.member.outbox.allEvents(code: code).map(\.event.id)).isDisjoint(with: ids),
                      "X1-b：B1 判定 e 已由兄弟裝置處理，從 outbox 拿掉")
        let snapshot8 = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(snapshot8.isDisjoint(with: ids), "X1-b：e 沒有被送回記錄")
        XCTAssertEqual(p.member.stars(kid), base + earned.delta, "X1-b：B1 顯示值只含 δ 一次")

        try await creatorRound(p, at: 125, "X1-b-4 第 125 天建立者")
        let canonical = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonical, base + earned.delta, "X1-b：canonical 不重複套用")
    }

    // MARK: - 1.17.3 P3-8：移出超過 120 天又重新允許的成員，閒置裝置回來不重送

    /// iPad（成員）第 0 天核准送出 e、第 1 天建立者套用；第 2 天家長移出 iPad，iPad 一直沒開（沒走到 `retire`、記錄停在
    /// 移出之前那一版）。移出期間 iPad 的記錄不在保留集合，第 121 天 A 照天數剪掉 e。第 130 天家長重新允許（→ pending）、
    /// 第 131 天允許（→ active）：那一次寫入把記錄上已經超出接受窗口、又不在 A 的 e 記成已決定（略過）。第 135 天 iPad
    /// 回來：看到 e 已決定 → 從 outbox 拿掉、不送回記錄、顯示值只含 δ 一次；建立者不再套用第二次。
    /// 修復前：iPad 把 e 以新的修改時間寫回記錄，iPad 顯示 10＋2δ，建立者第二次套用（canonical 10＋2δ）。
    func testP3_8_reallowedAfter120Days_idleDeviceDoesNotResendAppliedEvent() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        let base = try await requireServerKid(kid).currentStars
        let earned = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        let ids = Set(earned.events.map(\.id))
        XCTAssertGreaterThan(earned.delta, 0, "前置：核准有加星")
        XCTAssertFalse(ids.isEmpty, "前置：核准記了事件 e")
        try await memberRound(p, "P3-8-0 第 0 天 iPad 送出後閒置")
        try await creatorRound(p, at: 1, "P3-8-1 第 1 天建立者套用")
        let canonicalDay1 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonicalDay1, base + earned.delta, "前置：canonical＝10＋δ")
        let rosterBefore = try await serverRoster()
        XCTAssertNotNil(rosterBefore.member(memberId: memberId)?.lastMergedAt, "前置：iPad 以前合併過內容")

        try await decideRoster(.remove, p, at: 2, "P3-8-2 第 2 天家長移出 iPad")
        let removed = try await serverRoster()
        XCTAssertEqual(removed.status(memberId: memberId), MemberRosterStatus.removed, "前置：名單 removed")
        for day in [30.0, 60, 90, 121] {
            try await creatorRound(p, at: day, "P3-8 第 \(Int(day)) 天只有建立者開")
        }
        let appliedDay121 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(appliedDay121.isDisjoint(with: ids), "前置：移出期間不保留，第 121 天 A 照天數剪掉 e")

        try await decideRoster(.reallow, p, at: 130, "P3-8-3 第 130 天家長重新允許")
        let reallowed = try await serverRoster()
        XCTAssertEqual(reallowed.status(memberId: memberId), MemberRosterStatus.pending, "前置：名單 pending")
        try await decideRoster(.allow, p, at: 131, "P3-8-4 第 131 天家長允許")
        let allowed = try await serverRoster()
        XCTAssertEqual(allowed.status(memberId: memberId), MemberRosterStatus.active, "前置：名單 active")
        let decided = await bulkServerDecided()
        for id in ids {
            XCTAssertEqual(decided.decision(for: id), .skipped,
                           "P3-8：轉回 active 的那一次，移出之前那一版記錄上超出接受窗口的 e 記成已決定（略過）")
        }

        try await memberRound(p, at: 135, "P3-8-5 第 135 天 iPad 回來")
        XCTAssertTrue(Set(p.member.outbox.allEvents(code: code).map(\.event.id)).isDisjoint(with: ids),
                      "P3-8：iPad 看到 e 已決定，從 outbox 拿掉")
        let onRecord = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(onRecord.isDisjoint(with: ids), "P3-8：e 沒有被送回記錄")
        XCTAssertEqual(p.member.stars(kid), base + earned.delta, "P3-8：iPad 顯示值只含 δ 一次")

        try await creatorRound(p, at: 135, "P3-8-6 第 135 天建立者")
        let canonical = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonical, base + earned.delta, "P3-8：canonical 不重複套用")
        XCTAssertEqual(p.creator.stars(kid), base + earned.delta, "P3-8：建立者本機＝canonical")
        try await memberRound(p, "P3-8-7 iPad 再一輪")
        XCTAssertEqual(p.member.stars(kid), base + earned.delta, "P3-8：iPad 最終＝canonical")
    }

    /// 家長在「家庭成員」頁按下決定（PIN 憑證）→ 建立者跑一輪寫進名單。
    private func decideRoster(_ decision: FamilyRoster.Decision, _ p: TimeTravelPair, at day: Double,
                              _ label: String) async throws {
        try await advanceTo(day: day)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: p.creator.family))
        p.creator.service.enqueueRosterDecision(decision, memberId: memberId, proof: proof)
        try await round(p.creator, label)
    }

    // MARK: - H4：成員記錄的成長上限（建立者久未開，積壓分好幾窗送完）

    /// T1：建立者 iPad 很久沒開，成員手機在 200 天裡累積了 N 筆校正（+1）。N 筆的事件 JSON 超過 1 MB（實測每筆約
    /// 250 B；骨架的 memberId 比真的 Apple ID 短，所以 N 取 4,500 才確定超過）。
    /// 目標（H4-1）：成員記錄一律寫得進去（≤ 900 KB、沒有 too-large），建立者每一輪消化一窗、成員下一輪送下一窗，
    /// 最多 5 個來回送完；canonical 只增不減、最後＝10＋N，A 剛好 N 筆，兩台本機都＝canonical，沒有 §4.8 旗標。
    /// 修復前（G4 生效）：整筆超過 1 MB → `too-large`，記錄停在舊版，事件永遠送不出去。
    func testH4_T1_creatorAway_backlogDrainsWithoutLimitExceeded() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        let backlog = 4_500
        try await bulkFillOutbox(on: p.member, kid: kid, count: backlog)
        XCTAssertEqual(p.member.stars(kid), 10 + backlog, "前置：手機本機＝10＋N")

        try await memberRound(p, "H4-0 手機送出第一窗")
        XCTAssertNil(p.member.service.memberRecordDiagnostic, "H4：成員記錄寫得進去（沒有 too-large）")
        let firstBytes = await bulkMemberRecordBytes()
        XCTAssertLessThanOrEqual(firstBytes, MemberRecordPlanner.uploadRecordBytesTarget, "H4：整筆 ≤ 900 KB")
        let firstWindow = await memberRecordEvents().count
        XCTAssertGreaterThan(firstWindow, 0)
        XCTAssertLessThan(firstWindow, backlog, "H4：一窗送不完（分好幾輪）")
        print("[H4] 第一窗 \(firstWindow) 筆、記錄 \(firstBytes) B")
        XCTAssertEqual(p.member.stars(kid), 10 + backlog, "H4：顯示值看完整事件，不是只看視窗")

        var canonical = 10
        var rounds = 0
        while rounds < 5 {
            rounds += 1
            try await creatorRound(p, "H4-\(rounds) 建立者消化一窗")
            let now = try await requireServerKid(kid).currentStars
            XCTAssertGreaterThanOrEqual(now, canonical, "H4：canonical 只增不減")
            XCTAssertLessThanOrEqual(now, 10 + backlog, "H4：canonical 不超過 10＋N")
            canonical = now
            try await memberRound(p, "H4-\(rounds) 手機送下一窗")
            XCTAssertNil(p.member.service.memberRecordDiagnostic, "H4：第 \(rounds) 輪成員記錄照樣寫得進去")
            let bytes = await bulkMemberRecordBytes()
            XCTAssertLessThanOrEqual(bytes, MemberRecordPlanner.uploadRecordBytesTarget)
            if await memberRecordEvents().isEmpty { break }
        }
        let leftOnRecord = await memberRecordEvents().count
        XCTAssertEqual(leftOnRecord, 0, "H4：\(rounds) 個來回內送完")
        try await creatorRound(p, "H4-收尾 建立者")
        try await memberRound(p, "H4-收尾 手機")

        let final = try await requireServerKid(kid)
        XCTAssertEqual(final.currentStars, 10 + backlog, "H4：canonical＝10＋N")
        let applied = await bulkServerApplied()
        XCTAssertEqual(applied.count, backlog, "H4：A 剛好 N 筆")
        XCTAssertEqual(p.member.stars(kid), 10 + backlog, "H4：手機本機＝canonical")
        XCTAssertEqual(p.creator.stars(kid), 10 + backlog, "H4：建立者本機＝canonical")
        await switchTo(p.member)
        XCTAssertTrue(TimeTravelAdapter.unexplainedChildIds(code: code).isEmpty, "H4：手機沒有 §4.8 旗標")
        await switchTo(p.creator)
        XCTAssertTrue(TimeTravelAdapter.unexplainedChildIds(code: code).isEmpty, "H4：建立者沒有 §4.8 旗標")
    }

    // MARK: - P3-2：outbox 5,000 筆之後照樣能加扣星

    /// 成員 outbox 已經有 5,000 筆 committed（建立者久未開的積壓）。目標（H4-2）：家長在手機校正 +1 照樣成功、
    /// 事件進 outbox；下一輪同步把 committed 搬進封存檔（熱檔只剩 0 筆 committed）。
    /// 修復前：outbox 硬上限 5,000 → `appendPending` 丟 atCapacity，加扣星直接失敗（「星星紀錄寫入失敗」）。
    func testP3_2_memberOutboxPastFiveThousand_stillRecordsStars() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        try await bulkFillOutbox(on: p.member, kid: kid, count: 5_000)
        let added = try await adjust(1, kid: kid, on: p.member)
        XCTAssertEqual(added.count, 1, "P3-2：第 5,001 筆照樣記下")
        XCTAssertEqual(p.member.stars(kid), 10 + 5_001)
        let ids = Set(p.member.outbox.committedEvents(code: code).map(\.id))
        XCTAssertEqual(ids.count, 5_001, "P3-2：舊的一筆都沒少")

        try await memberRound(p, "P3-2 手機一輪")
        XCTAssertEqual(try bulkHotCommittedCount(on: p.member), 0, "P3-2：committed 已搬進封存檔")
        XCTAssertEqual(Set(p.member.outbox.committedEvents(code: code).map(\.id)), ids, "P3-2：合併讀取不多不少")
        XCTAssertEqual(p.member.stars(kid), 10 + 5_001, "P3-2：顯示值不變")
    }
}
