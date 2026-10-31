import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.3：同一個 Apple ID 的兄弟成員裝置「離開／只清除這台」（P2-1）與 §6 啟用寫入的上傳視窗（審查 P3-1）。
/// 設計：`DESIGN_sync_followups_2.md` 第 1、2 節；骨架能力 G11、G12 見第 5 節（`TimeTravelHarness+Departure.swift`）。
///
/// | 發現 | 情境 | 測試 |
/// |---|---|---|
/// | G12 | 骨架：兄弟成員各有自己的裝置代號 | `testHarness_distinctSiblingTagsAreBothOnTheRecord` |
/// | P2-1 主案 | B2 只清除這台、B1 閒置 125 天回來 | `testP2_1_siblingClearsThisDevice_idleSiblingReturnsWithoutReviewOrResend` |
/// | P2-1 (3) | B2 送出的事件還沒被合併就離開 | `testP2_1_siblingDepartsBeforeTheCreatorMerges_itsSentEventsStillLand` |
/// | P2-1 (2) | B2 離線離開，佇列記「摘代號」 | `testP2_1_siblingDepartsOffline_queueDetachesInsteadOfDeleting` |
/// | P2-1 (2) | 這台又加入同一個家庭，佇列裡的摘代號撤掉 | `testP2_1_rejoinedDeviceKeepsItsRecord_queuedDetachIsCancelled` |
/// | 守門 | 最後一台離開：照舊告別＋刪除 | `testP2_1_lastDeviceLeaves_recordIsClearedAndDeleted`、`…Offline_queueStillDeletes` |
/// | P3-1 | 舊版兄弟刪掉記錄，4,500 筆積壓重走 §6 | `testP3_1_reactivationWithABacklogBeyondOneRecord_drainsWithoutTooLarge` |
@MainActor
final class TimeTravelDepartureScenarioTests: TimeTravelSyncHarness {

    // MARK: - 骨架自測（G12）

    /// B1、B2 各自的裝置識別碼 → 記錄上的 activation 有兩個不同的代號，各自的成員路線都不需要檢視。
    /// 以前兄弟成員共用行程的識別碼（`TimeTravelLongIdleScenarioTests` 的 X1-b 只在 §6 傳 `"b2-tag"`），
    /// 成員路線算出來的代號是同一個，離開時「自己的代號」會連對方一起摘掉，P2-1 測不出來。
    func testHarness_distinctSiblingTagsAreBothOnTheRecord() async throws {
        let tagB1 = deviceTag(of: "dev-B1")
        let tagB2 = deviceTag(of: "dev-B2")
        XCTAssertNotEqual(tagB1, tagB2)
        let p = try await bringUpWithMemberDeviceId("dev-B1")
        let first = await reviewedDeviceTags()
        XCTAssertEqual(first, [tagB1], "前置：B1 自己的代號")
        let b2 = try await joinDistinctSibling(of: p, deviceId: "dev-B2")
        let both = await reviewedDeviceTags()
        XCTAssertEqual(both, [tagB1, tagB2], "G12：兩台各自的代號都在記錄上")

        try await memberRound(p, "骨架 B1 一輪")
        XCTAssertFalse(p.member.service.memberNeedsActivationReview, "G12：B1 不需要檢視")
        XCTAssertEqual(p.member.service.memberDeviceTag, tagB1, "B1 的服務算出自己的代號")
        try await round(b2, "骨架 B2 一輪")
        XCTAssertFalse(b2.service.memberNeedsActivationReview, "G12：B2 不需要檢視")
        XCTAssertEqual(b2.service.memberDeviceTag, tagB2, "B2 的服務算出自己的代號")
        let queued = await queuedCleanups(on: b2)
        XCTAssertTrue(queued.isEmpty, "骨架：佇列是空的")
    }

    // MARK: - P2-1：兄弟裝置離開時不要毀掉共用記錄

    /// 主案（審查 P2-1 的四步）。B1（iPad）第 0 天核准送出 e 後閒置；第 1 天建立者套用；第 2 天 B2（iPhone）看到 e 在 A，
    /// 把它從記錄上拿掉；第 3 天 B2「只清除這台」。修後：只摘掉 B2 的代號、清掉 dataJSON，記錄留給 B1。
    /// 第 121 天 A 剪掉 e；第 125 天 B1 回來：記錄還在、activation 有 B1 → 不走 §6；upAt 規則把 e 從 outbox 拿掉、不重送。
    /// 修復前：第 3 天記錄被刪 → 第 125 天 B1 被迫重走 §6（第一次啟用的完整檢視），outbox 的 e 被寫回記錄、建立者再套用一次。
    func testP2_1_siblingClearsThisDevice_idleSiblingReturnsWithoutReviewOrResend() async throws {
        let p = try await bringUpWithMemberDeviceId("dev-B1")
        let b2 = try await joinDistinctSibling(of: p, deviceId: "dev-B2")
        let kid = p.seed.kidId
        let base = try await requireServerKid(kid).currentStars
        let tags0 = await reviewedDeviceTags()
        XCTAssertEqual(tags0, [deviceTag(of: "dev-B1"), deviceTag(of: "dev-B2")], "前置：兩個代號")

        let earned = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        let ids = Set(earned.events.map(\.id))
        XCTAssertGreaterThan(earned.delta, 0, "前置：核准有加星")
        XCTAssertFalse(ids.isEmpty, "前置：B1 核准記了事件 e")
        try await memberRound(p, "P2-1-0 第 0 天 B1 送出後閒置")
        let onRecord0 = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(onRecord0.isSuperset(of: ids), "前置：e 在記錄上")

        try await creatorRound(p, at: 1, "P2-1-1 第 1 天建立者套用")
        let canonical1 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonical1, base + earned.delta, "前置：canonical＝10＋δ")
        try await advanceTo(day: 2)
        try await round(b2, "P2-1-2 第 2 天 B2（看到 e 在 A）")
        let onRecord2 = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(onRecord2.isDisjoint(with: ids), "前置：B2 把 e 從記錄上拿掉")

        try await advanceTo(day: 3)
        let departed = try await departThisDevice(b2, "P2-1-3 第 3 天 B2 只清除這台")
        XCTAssertEqual(departed.readiness.unsentStarEvents, 0, "前置：B2 沒有沒傳回的")
        let record = await memberRecordOnServer()
        XCTAssertNotNil(record, "P2-1：B1 還在用，記錄不可以刪")
        let tags3 = await reviewedDeviceTags()
        XCTAssertEqual(tags3, [deviceTag(of: "dev-B1")], "P2-1：只摘掉 B2 的代號")
        XCTAssertNil(record?.dataJSON, "P2-1：家庭資料內容清掉（F14）")
        XCTAssertNotEqual(record?.state, MemberRecordState.left, "P2-1：不改 state（left 會停掉 B1 的 upAt 規則）")
        let deleted = await gateway.deletedNames
        XCTAssertFalse(deleted.contains(memberRecordName), "P2-1：沒有刪除")
        let queued = await queuedCleanups(on: b2)
        XCTAssertTrue(queued.isEmpty, "P2-1：B2 佇列是空的")

        for day in [30.0, 60, 90, 121] {
            try await creatorRound(p, at: day, "P2-1 第 \(Int(day)) 天只有建立者開")
        }
        let applied121 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(applied121.isDisjoint(with: ids), "前置：記錄上沒有 e，第 121 天 A 照常修剪")

        try await memberRound(p, at: 125, "P2-1-4 第 125 天 B1 回來")
        XCTAssertFalse(p.member.service.memberNeedsActivationReview,
                       "P2-1：記錄還在、activation 有 B1 → 不走 §6（以前被迫重走第一次啟用的完整檢視）")
        if p.member.service.memberNeedsActivationReview {
            // 修復前的路：照實走完 §6（不保留），下一步才量得到重複加星。
            _ = try await memberActivation(on: p.member, expecting: .firstTime, keep: false)
            try await memberRound(p, "P2-1-4b B1 §6 之後一輪")
        }
        XCTAssertTrue(Set(p.member.outbox.allEvents(code: code).map(\.event.id)).isDisjoint(with: ids),
                      "P2-1：B1 判定 e 已由兄弟裝置處理，從 outbox 拿掉")
        let onRecord125 = await memberRecordOnServer()
        XCTAssertTrue(Set(StarEvent.decodeList(onRecord125?.starEventsJSON).events.map(\.id)).isDisjoint(with: ids),
                      "P2-1：e 沒有被送回記錄")
        XCTAssertNotNil(onRecord125?.dataJSON, "P2-1：B1 回來後重寫自己的內容")

        try await creatorRound(p, at: 125, "P2-1-5 第 125 天建立者")
        let canonical125 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonical125, base + earned.delta, "P2-1：canonical 不重複套用（修復前 10＋2δ）")
        try await memberRound(p, "P2-1-6 B1 再一輪")
        XCTAssertEqual(p.member.stars(kid), base + earned.delta, "P2-1：B1 最終＝canonical")
    }

    /// B2 第 0 天記事件 f、送上記錄，同一天「只清除這台」（盤點 1 筆、家長確認）→ 第 1 天建立者合併。
    /// 修後：只摘代號，記錄上的 f 留著 → 建立者照常套用。修復前：告別寫入清掉 f、記錄刪掉，canonical 少 δf。
    func testP2_1_siblingDepartsBeforeTheCreatorMerges_itsSentEventsStillLand() async throws {
        let p = try await bringUpWithMemberDeviceId("dev-B1")
        let b2 = try await joinDistinctSibling(of: p, deviceId: "dev-B2")
        let kid = p.seed.kidId
        let base = try await requireServerKid(kid).currentStars

        let f = try await adjust(3, kid: kid, on: b2)
        let fIds = Set(f.map(\.id))
        XCTAssertEqual(fIds.count, 1, "前置：B2 記了一筆 f")
        try await round(b2, "P2-1(3)-0 B2 送出 f")
        let onRecord0 = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(onRecord0.isSuperset(of: fIds), "前置：f 在記錄上")

        let departed = try await departThisDevice(b2, confirmUnsent: true, "P2-1(3)-1 B2 同一天只清除這台")
        XCTAssertEqual(departed.readiness.unsentStarEvents, 1, "盤點：f 還沒被合併")
        XCTAssertNotNil(departed.retired, "前置：家長確認之後真的走了 retire")
        let onRecord1 = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(onRecord1.isSuperset(of: fIds), "P2-1：摘代號不清事件，f 還在記錄上")

        try await creatorRound(p, at: 1, "P2-1(3)-2 第 1 天建立者合併")
        let canonical1 = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonical1, base + 3, "P2-1：B2 已送出的 f 照常落地")
        let applied1 = Set(await bulkServerApplied().entries.keys)
        XCTAssertTrue(fIds.isSubset(of: applied1), "P2-1：f 進 A")

        try await memberRound(p, "P2-1(3)-3 B1 一輪")
        XCTAssertEqual(p.member.stars(kid), base + 3, "B1 顯示值＝canonical")
        let onRecord3 = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(onRecord3.isDisjoint(with: fIds), "B1 看到 f 在 A，記錄上拿掉")
    }

    /// B2 離線離開：`locateMine` 讀不到 → 佇列記一筆 mode＝detach（不是刪除）。B1 照常一輪；之後 B2 開 App 清佇列
    /// （本機代碼已清）→ 讀到記錄、只摘 B2 的代號。修復前：佇列只認名字，直接把 B1 正在用的記錄刪掉。
    func testP2_1_siblingDepartsOffline_queueDetachesInsteadOfDeleting() async throws {
        let p = try await bringUpWithMemberDeviceId("dev-B1")
        let b2 = try await joinDistinctSibling(of: p, deviceId: "dev-B2")
        let offline = FamilyCloudError(code: .networkUnavailable, message: "offline")

        let departed = try await departThisDevice(b2, beforeRetire: {
            await self.gateway.setErrorOnce("fetchMemberRecords", offline)
        }, "P2-1(2)-0 B2 離線只清除這台")
        XCTAssertEqual(departed.retired, false, "前置：離線，記錄沒處理到")
        let stillThere = await memberRecordOnServer()
        XCTAssertNotNil(stillThere, "前置：記錄還在")
        let queued = try await rawQueue(on: b2)
        XCTAssertEqual(queued.count, 1, "P2-1：B2 佇列有一筆")
        XCTAssertEqual(queued.first?["recordName"] as? String, memberRecordName)
        XCTAssertEqual(queued.first?["mode"] as? String, "detach", "P2-1：佇列記的是「摘代號」，不是刪除")

        try await memberRound(p, "P2-1(2)-1 B1 照常一輪")
        await drainCleanup(on: b2, asLeftDevice: true)
        let afterDrain = await memberRecordOnServer()
        XCTAssertNotNil(afterDrain, "P2-1：清佇列不可以刪掉 B1 正在用的記錄")
        let tags = await reviewedDeviceTags()
        XCTAssertEqual(tags, [deviceTag(of: "dev-B1")], "P2-1：只摘掉 B2 的代號")
        XCTAssertNil(afterDrain?.dataJSON, "P2-1：家庭資料內容清掉（F14）")
        let after = await queuedCleanups(on: b2)
        XCTAssertTrue(after.isEmpty, "P2-1：做完就出佇列")

        try await memberRound(p, "P2-1(2)-2 B1 下一輪")
        XCTAssertFalse(p.member.service.memberNeedsActivationReview, "P2-1：B1 不需要重走 §6")
        let rewritten = await memberRecordOnServer()
        XCTAssertNotNil(rewritten?.dataJSON, "B1 重寫自己的內容")
    }

    /// 這台的佇列裡有一筆 mode＝detach、記錄名就是自己目前用的那一筆（同一台離開後又用同一個代碼加回來）。
    /// 修後：清理時屬於目前家庭代碼 → 跳過；成員路線 ⑦ 寫入（或 noChange）之後撤掉。修復前：`performSync` 一開頭的清理
    /// 就把記錄刪了，這台被迫重走 §6。
    func testP2_1_rejoinedDeviceKeepsItsRecord_queuedDetachIsCancelled() async throws {
        let p = try await bringUpWithMemberDeviceId("dev-B1")
        try await seedRawQueue(on: p.member, [["recordName": memberRecordName, "mode": "detach"]])
        let seeded = try await rawQueue(on: p.member)
        XCTAssertEqual(seeded.count, 1, "前置：佇列有一筆")

        try await memberRound(p, "P2-1(4)-0 B1 一輪")
        let record = await memberRecordOnServer()
        XCTAssertNotNil(record, "P2-1：這台正在用的記錄不可以刪")
        let deleted = await gateway.deletedNames
        XCTAssertFalse(deleted.contains(memberRecordName), "P2-1：沒有刪除")
        let tags = await reviewedDeviceTags()
        XCTAssertTrue(tags.contains(deviceTag(of: "dev-B1")), "P2-1：B1 的代號還在")
        XCTAssertFalse(p.member.service.memberNeedsActivationReview, "P2-1：不需要重走 §6")
        let after = await queuedCleanups(on: p.member)
        XCTAssertTrue(after.isEmpty, "P2-1：成員路線寫入（或 noChange）之後撤掉同名的佇列項目")
    }

    /// 守門：只有一台時離開＝最後一台 → 照現行告別寫入（state left、清 dataJSON／contentHash／starEventsJSON）再刪除。
    func testP2_1_lastDeviceLeaves_recordIsClearedAndDeleted() async throws {
        let p = try await bringUpWithMemberDeviceId("dev-B1")
        let savesBefore = await gateway.memberSaves.count
        let departed = try await departThisDevice(p.member, "最後一台離開")
        XCTAssertEqual(departed.retired, true, "記錄已經不在伺服器上")
        let saves = Array(await gateway.memberSaves.dropFirst(savesBefore))
        let farewell = try XCTUnwrap(saves.last, "先寫告別")
        XCTAssertEqual(farewell.state, MemberRecordState.left)
        XCTAssertEqual(farewell.clearedFields, [MemberRecordDTO.Field.dataJSON, MemberRecordDTO.Field.contentHash,
                                                MemberRecordDTO.Field.starEventsJSON], "告別清三個欄位")
        let deleted = await gateway.deletedNames
        XCTAssertTrue(deleted.contains(memberRecordName), "再刪除")
        let record = await memberRecordOnServer()
        XCTAssertNil(record, "記錄不在")
        let queued = await queuedCleanups(on: p.member)
        XCTAssertTrue(queued.isEmpty)
    }

    /// 守門（離線版）：最後一台離開、刪除失敗 → 告別寫入已經清掉內容，佇列有一筆；之後清佇列（本機代碼已清）→ 記錄不在。
    func testP2_1_lastDeviceLeavesOffline_queueStillDeletes() async throws {
        let p = try await bringUpWithMemberDeviceId("dev-B1")
        let offline = FamilyCloudError(code: .networkUnavailable, message: "offline")
        let departed = try await departThisDevice(p.member, beforeRetire: {
            await self.gateway.setErrorOnce("deleteRecord", offline)
        }, "最後一台離線離開")
        XCTAssertEqual(departed.retired, false, "刪除失敗")
        let stored = await memberRecordOnServer()
        let left = try XCTUnwrap(stored, "前置：記錄還在")
        XCTAssertEqual(left.state, MemberRecordState.left, "告別寫入已經做了")
        XCTAssertNil(left.dataJSON, "F14：內容先清掉")
        XCTAssertNil(left.starEventsJSON)
        let queued = await queuedCleanups(on: p.member)
        XCTAssertEqual(queued.map(\.recordName), [memberRecordName], "佇列有一筆")

        await drainCleanup(on: p.member, asLeftDevice: true)
        let record = await memberRecordOnServer()
        XCTAssertNil(record, "清佇列之後記錄不在")
        let after = await queuedCleanups(on: p.member)
        XCTAssertTrue(after.isEmpty)
    }

    // MARK: - P3-1：§6 啟用寫入開上傳視窗

    /// 舊版兄弟離開把共用記錄刪掉，帶著 4,500 筆目前世代事件（全部沒上傳、沒有 upAt）的這台被迫重走 §6。
    /// 修後：§6 寫一窗、啟用完成，沒送出的留在 outbox；之後「建立者一輪、成員一輪」分窗送完，canonical 只增不減、最後＝10＋N。
    /// 修正前：§6 整批寫超過 1 MB → `record-too-large`，畫面停在失敗、每次重試都一樣。
    func testP3_1_reactivationWithABacklogBeyondOneRecord_drainsWithoutTooLarge() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        let backlog = 4_500
        let filled = try await bulkFillOutbox(on: p.member, kid: kid, count: backlog)
        try await gateway.deleteRecord(name: memberRecordName)   // 舊版兄弟離開：整筆刪除

        try await memberRound(p, "P3-1-0 成員一輪（記錄不見了）")
        XCTAssertTrue(p.member.service.memberNeedsActivationReview, "前置：被迫重走 §6")
        let outcome = try await memberActivation(on: p.member, expecting: .firstTime, keep: false)
        XCTAssertEqual(outcome.phase, .activated, "P3-1：§6 寫得進去（以前 record-too-large）")
        let events = await memberRecordEvents()
        let json = StarEvent.encodeList(events, encoder: MemberRecordCoder.encoder)?.count ?? 0
        XCTAssertFalse(events.isEmpty, "P3-1：寫上去一窗")
        XCTAssertLessThanOrEqual(json, MemberRecordPlanner.uploadEventBytesCap, "P3-1：事件 ≤ 一窗")
        XCTAssertEqual(p.member.outbox.committedEvents(code: code).count, backlog, "P3-1：沒送出的留在 outbox")
        XCTAssertEqual(p.member.stars(kid), 10 + backlog, "P3-1：本機＝canonical＋完整的 N 筆")
        XCTAssertTrue(p.member.outbox.allEvents(code: code).allSatisfy { $0.upAt == nil }, "P3-1：§6 不記 upAt")

        var previous = try await requireServerKid(kid).currentStars
        for pass in 1...5 {
            try await creatorRound(p, "P3-1 第 \(pass) 輪建立者")
            let canonical = try await requireServerKid(kid).currentStars
            XCTAssertGreaterThanOrEqual(canonical, previous, "P3-1：canonical 只增不減")
            XCTAssertLessThanOrEqual(canonical, 10 + backlog, "P3-1：不超過 10＋N")
            previous = canonical
            try await memberRound(p, "P3-1 第 \(pass) 輪成員")
            let remaining = await memberRecordEvents()
            if remaining.isEmpty { break }
        }
        let leftover = await memberRecordEvents()
        XCTAssertTrue(leftover.isEmpty, "P3-1：五個來回之內送完")
        let canonical = try await requireServerKid(kid).currentStars
        XCTAssertEqual(canonical, 10 + backlog, "P3-1：canonical＝10＋N")
        let applied = await bulkServerApplied()
        XCTAssertTrue(Set(applied.entries.keys).isSuperset(of: filled.map(\.id)), "P3-1：N 筆都進 A")
        XCTAssertEqual(applied.entries.count, backlog, "P3-1：A 剛好 N 筆")
        XCTAssertEqual(p.member.stars(kid), 10 + backlog, "P3-1：成員本機＝canonical")
        XCTAssertEqual(p.creator.stars(kid), 10 + backlog, "P3-1：建立者本機＝canonical")
        await switchTo(p.member)
        XCTAssertTrue(TimeTravelAdapter.unexplainedChildIds(code: code).isEmpty, "P3-1：沒有 §4.8 旗標")
    }

    // MARK: - 工具：直接讀寫佇列的 JSON（釘住 UserDefaults 上的格式，舊版也解得開）

    private func rawQueue(on device: TimeTravelDevice) async throws -> [[String: Any]] {
        await switchTo(device)
        guard let data = UserDefaults.standard.data(forKey: PendingMemberRecordCleanup.key) else { return [] }
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func seedRawQueue(on device: TimeTravelDevice, _ entries: [[String: String]]) async throws {
        await switchTo(device)
        let stamped = entries.map { entry -> [String: String] in
            var copy = entry
            copy["queuedAt"] = ISO8601DateFormatter().string(from: Date())
            return copy
        }
        let data = try JSONSerialization.data(withJSONObject: stamped)
        UserDefaults.standard.set(data, forKey: PendingMemberRecordCleanup.key)
    }
}
