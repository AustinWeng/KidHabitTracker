import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.4 審查補修（`review_1.17.4_opus.md`）的情境測試：骨架同 `TimeTravelDuplicateChildScenarioTests`
/// （`bringUpWithIPad`：建立者 C＋同一個 Apple ID 的 iPad I 用代碼加入）。
@MainActor
final class TimeTravelDuplicateReviewScenarioTests: TimeTravelSyncHarness {

    /// 舊版寫入（G20 `writeLegacyV3`）會讓 3a 學到舊版識別碼（`LegacyAlertMimic.<code>`）：每台各自的 key，測試結束
    /// 由骨架還原，不漏到之後跑的類別（審查補修後全量發現：漏到 `TimeTravelCreatorSiblingScenarioTests`）。
    override var perDeviceKeys: [String] {
        super.perDeviceKeys + [LegacyAlertMimic.key(code: code)]
    }

    /// P1-1／P2-2：I 上「加入時建的那一列」先插入、鏡射來的原列後到（輸家列在 store 裡排在前面）。第一階段之後，
    /// 用 `currentProfile.id` 解析小孩一定落在保留列；家長端清單同一個小孩 id 只有一列。
    func testP1_afterPhaseOneChildScreensResolveTheKeeper() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try mirror(p.creator, into: ipad, scope: .full)
        let loser = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.family === joined })
        let outcome = try await mergeDuplicates(on: ipad)
        let keeper = try XCTUnwrap(outcome.replacement(for: loser))

        let all = try ipad.context.fetch(FetchDescriptor<UserProfile>())
        // 小孩模式：appState.currentProfile 可能還是輸家列（合併前選的），畫面只拿 id 再查一次。
        XCTAssertTrue([loser, keeper].liveRow(id: loser.id) === keeper, "輸家列排在前面也解析到保留列")
        XCTAssertTrue(all.liveRow(id: kid) === keeper, "store 順序下也解析到保留列")
        let child = try XCTUnwrap(all.liveRow(id: kid))
        XCTAssertFalse((child.assignments ?? []).isEmpty, "今天頁有指派（不是空白）")
        XCTAssertEqual(child.currentStars, keeper.currentStars)
        // 家長端清單：小孩 id 不重複。
        let ids = all.liveChildren.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "清單上同一個小孩只有一列")
        XCTAssertTrue(all.liveChildren.contains { $0 === keeper })
        XCTAssertFalse(all.liveChildren.contains { $0 === loser })
    }

    /// P2-1：輸家 Family 底下有一筆旅行。第二階段刪掉那個 Family 之後，旅行仍是目前家庭的（還會推送）。
    func testP2_1_travelOnTheLoserFamilyStaysShared() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        try mirror(p.creator, into: ipad, scope: .full)
        let trip = TravelTrip(familyId: joined.id, title: "墾丁")
        ipad.context.insert(trip)
        try ipad.context.save()

        try await mergeDuplicates(on: ipad)
        try await finishMergePhaseTwo(on: ipad)
        XCTAssertFalse(families(of: ipad).contains { $0.id == joined.id }, "前置：輸家 Family 已刪")
        XCTAssertEqual(trip.familyId, p.creator.family.id, "旅行改掛保留 Family")
        let snapshot = try await TravelShareModelActor(modelContainer: ipad.container).snapshot(familyCode: code)
        XCTAssertFalse(snapshot.foreignIDs.contains(trip.id.uuidString), "不會被判成別的家庭的旅行")
    }

    /// P3-1：日誌遺失（寫入失敗、store 重建）時，孤兒列偵測得到，第二階段（開啟時）收得掉。
    func testP3_1_orphanWithoutJournalIsDetectedAndCollected() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try mirror(p.creator, into: ipad, scope: .full)
        let loser = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.family === joined })
        try await mergeDuplicates(on: ipad)
        let dir = mergeDirectory(of: ipad)
        DuplicateMergeJournal.clear(directory: dir)

        let scan = DuplicateFamilyDetector.scan(families: families(of: ipad))
        XCTAssertTrue(scan.orphanRows.contains { $0 === loser }, "孤兒列偵測得到")
        enablePhaseTwoForTest()
        let result = DuplicateMergePhaseTwo.runIfDue(context: ipad.context, mirroringActive: true, directory: dir)
        XCTAssertTrue(result.ran)
        XCTAssertEqual(rows(of: kid, on: ipad).count, 1, "孤兒列收掉了")
        XCTAssertTrue(DuplicateFamilyDetector.scan(families: families(of: ipad)).orphanRows.isEmpty)
    }

    /// P3-5：iPad 自己 outbox 裡的事件記在輸家列上、輸家列的星星時鐘最新 → 預設星星取輸家列；建立者路線下一輪
    /// canonical＝保留值＋那一筆、沒有 §4.8 卡、A 只多那一筆（不重複套用）。
    func testP3_5_localEventOnTheLoserRowIsNotLostOrDoubled() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try await roundWithFamily(ipad, pick: .primary, "I 加入後第一輪（記錄器啟用）")
        try mirror(p.creator, into: ipad, scope: .full)
        let loser = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.family === joined })
        await switchTo(ipad)
        let outboxBefore = Set(ipad.outbox.committedEvents(code: code).map(\.id))
        XCTAssertTrue(PointsService.adjustStars(child: loser, dCur: 2))
        try ipad.context.save()
        StarEventRecorder.shared.commit()
        let mine = ipad.outbox.committedEvents(code: code).filter { !outboxBefore.contains($0.id) }
        XCTAssertEqual(mine.count, 1, "前置：事件記在 iPad 的 outbox")
        let appliedBefore = Set(await serverApplied().entries.keys)

        try await mergeDuplicates(on: ipad)
        let keeper = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.family != nil })
        XCTAssertEqual(keeper.currentStars, 12, "預設星星取時鐘最新的輸家列（10＋2）")
        try await roundWithFamily(ipad, pick: .primary, "合併後 I（建立者路線）一輪")
        XCTAssertNil(ipad.service.syncError, ipad.service.syncError ?? "")
        let canonical = try await requireServerKid(kid)
        XCTAssertEqual(canonical.currentStars, 12, "canonical＝10＋2（沒有丟、沒有加兩次）")
        XCTAssertEqual(keeper.currentStars, 12)
        XCTAssertTrue(TimeTravelAdapter.unexplainedChildIds(code: code).isEmpty, "沒有 §4.8 卡")
        let appliedAfter = Set(await serverApplied().entries.keys)
        XCTAssertEqual(appliedAfter.subtracting(appliedBefore), Set(mine.map(\.id)), "A 只多那一筆")
    }

    /// P3-10：合併前同一個指派同一天有兩筆 id 不同的實例（兩台各自排程產生的），合併後依排程器的同日去重
    /// 規則收成一筆（進度深的留下；還沒動過的才刪）。
    func testP3_10_sameAssignmentSameDayInstancesCollapse() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        let kid = p.seed.kidId
        try mirror(p.creator, into: ipad, scope: .full)
        let loser = try XCTUnwrap(rows(of: kid, on: ipad).first { $0.family === joined })
        let la1 = try XCTUnwrap(loser.assignments?.first { $0.template?.id == p.seed.template1 })
        // 輸家列上：今天同一個指派多一筆不同 id、還沒動過的實例。
        let extra = TaskInstance(assignment: la1, date: Calendar.current.startOfDay(for: Date()))
        ipad.context.insert(extra)
        try ipad.context.save()

        let outcome = try await mergeDuplicates(on: ipad)
        let keeper = try XCTUnwrap(outcome.replacement(for: loser))
        let a1 = try XCTUnwrap(keeper.assignments?.first { $0.template?.id == p.seed.template1 })
        let today = (a1.instances ?? []).filter { Calendar.current.isDateInToday($0.date) && !$0.isDeleted }
        XCTAssertEqual(today.count, 1, "同一個指派今天只剩一筆")
    }

    /// P3-10：只存在 Family、不進快照的設定（全勤獎勵）合併時，非預設值勝，不會因為主家庭換人就悄悄關掉。
    func testP3_10_familyOnlySettingsSurviveTheMerge() async throws {
        let (p, ipad, joined) = try await bringUpWithIPad()
        joined.dailyCompletionBonusEnabled = true
        joined.dailyCompletionBonusStars = 3
        try ipad.context.save()
        try mirror(p.creator, into: ipad, scope: .full)
        let keeperFamily = try XCTUnwrap(families(of: ipad).first { $0.id == p.creator.family.id })
        XCTAssertFalse(keeperFamily.dailyCompletionBonusEnabled, "前置：保留 Family 是預設（關）")

        try await mergeDuplicates(on: ipad)
        XCTAssertTrue(keeperFamily.dailyCompletionBonusEnabled, "全勤獎勵開著的那一份勝")
        XCTAssertEqual(keeperFamily.dailyCompletionBonusStars, 3)
    }
}
