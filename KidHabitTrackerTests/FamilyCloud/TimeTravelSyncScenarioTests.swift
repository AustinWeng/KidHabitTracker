import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.1 第二輪：需要「時間流逝」才看得到的星星遺失（審查報告 `review_sync_topology.md` §3、`review_sync_versions_clock.md` §3）。
/// 既有測試全是同一天內的連續操作；這裡用 `TimeTravelSyncHarness` 讓建立者隔幾天、幾十天才開，或中途換世代、關開關、時鐘偏差。
///
/// **這些測試釘的是目標行為**（規格 `IMPL_BRIEF_1.17.1_round2.md` A–E、H、I）：在修復前的 60a2566 上應該紅，
/// 修復合併後轉綠，之後當迴歸防線。每支測試名帶發現編號。
///
/// | 發現 | 情境 | 測試 |
/// |---|---|---|
/// | B1 | T1：成員第 1 天全勤 +2，建立者第 8 天才讀 | `testB1_T1_dailyBonusReadByTheCreatorOnDay8StillCounts` |
/// | H1／F1 | T1：第一次啟用保留 K、名單 pending 30 天累積 20 筆、換世代 → §6.5 | `testH1_F1_T1_pendingThirtyDaysThenGenerationBump_everyStarSurvives` |
/// | F2／M2 | T1：建立者 91 天不開、第 120 天才開 | `testF2_M2_T1_creatorAwayNinetyOneDays_memberStillShowsKeptStars` |
/// | F3 | §6 ③ 對齊後 ④ 寫記錄失敗、小孩再賺、家長重試 | `testF3_recordWriteFailsThenChildEarnsThenRetry_keepsEveryStar` |
/// | F4 | 建立者時鐘快 10 分鐘：成員加星在 ③ 不被蓋回；兄弟裝置鏡射仍上 §4.8 | `testF4_fastCreatorClock_memberStarSurvivesTheMergeStep`、`testF4_fastCreatorClock_siblingMirroredStarsStillRaiseTheUnexplainedFlag` |
/// | F8 | 保留 K 後開關關閉那一輪、重開＋換世代 | `testF8_switchOffThenReopenWithNewGeneration_keptStarsSurvive` |
/// | H2 | 建立者自刪小孩（42 顆）→ 成員［保留］→ 建立者合併，兩種拓撲 | `testH2_T1_…`、`testH2_T2_…` |
/// | F10 | 同 Apple ID 第二台（記錄上已有 K、本機鏡射 42） | `testF10_sameAppleIDSecondDevice_doesNotListKeptStarsAsADifference` |
@MainActor
final class TimeTravelSyncScenarioTests: TimeTravelSyncHarness {

    // MARK: - B1：全勤事件 7 天後不再靜默消失

    /// T1：iPad 建立、手機加入；家庭開每日完成獎勵（+2）。手機第 1 天全勤（家長在手機核准兩個任務），iPad 第 8 天才開。
    /// 目標（規格 H）：超過暫存器 7 天窗口的 bonusSet 當一般事件套用——canonical 含 +2，手機第 8 天顯示也仍含 +2。
    /// 修復前：`StarEventLedger.apply` 把 day < cutoff 的 bonusSet 丟進 `staleBonus`，兩端（建立者套用、成員顯示）都掉。
    func testB1_T1_dailyBonusReadByTheCreatorOnDay8StillCounts() async throws {
        try await runDailyBonusScenario(creatorOpensOnDay: 8, tag: "B1")
    }

    /// 對照組（修復前就該綠，證明紅的是時間不是劇本）：同一個劇本，iPad 第 3 天就開（還在 7 天窗口內）。
    func testControl_T1_dailyBonusReadWithinTheRegisterWindowCounts() async throws {
        try await runDailyBonusScenario(creatorOpensOnDay: 3, tag: "對照")
    }

    private func runDailyBonusScenario(creatorOpensOnDay day: Double, tag: String) async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        try await enableDailyBonus(on: p.member, stars: 2, kid: kid)
        let base = try await requireServerKid(kid)

        // 第 1 天：手機上兩個任務都交、家長在手機核准 → 第二個核准觸發全勤。
        try await advanceTo(day: 1)
        let first = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        let second = try await completeTask(p.seed.instance2, kid: kid, on: p.member)
        let events = first.events + second.events
        let bonus = events.filter(TimeTravelAdapter.isDailyBonus)
        XCTAssertEqual(bonus.count, 1, "前置：全勤記一筆 bonusSet（\(events.map(\.src))）")
        XCTAssertEqual(bonus.first?.amount, 2, "前置：全勤 +2")
        let gained = first.delta + second.delta
        let gainedTotal = events.filter { !TimeTravelAdapter.isDailyBonus($0) }.reduce(0) { $0 + $1.dTot } + 2
        let expected = base.currentStars + gained
        XCTAssertEqual(gained, events.filter { !TimeTravelAdapter.isDailyBonus($0) }.reduce(0) { $0 + $1.dCur } + 2,
                       "前置：本機加的＝兩個任務＋全勤 2")
        try await memberRound(p, "\(tag)-1 第 1 天手機送出事件")
        XCTAssertEqual(p.member.stars(kid), expected, "前置：第 1 天手機顯示含全勤")

        // 手機照常一輪（iPad 還沒開）。
        try await memberRound(p, at: day, "\(tag)-2 第 \(Int(day)) 天手機一輪（iPad 還沒開）")
        XCTAssertEqual(p.member.stars(kid), expected,
                       "\(tag)：第 \(Int(day)) 天手機顯示值仍含全勤 +2（暫存器窗口外的 bonusSet 不可在成員顯示裡靜默掉）")

        // iPad 終於開，合併手機的事件。
        try await creatorRound(p, at: day, "\(tag)-3 第 \(Int(day)) 天 iPad 合併")
        let merged = try await requireServerKid(kid)
        XCTAssertEqual(merged.currentStars, expected,
                       "\(tag)：canonical 含第 1 天的全勤 +2（建立者第 \(Int(day)) 天才讀也要套用）")
        XCTAssertEqual(merged.totalStarsEarned, base.totalStarsEarned + gainedTotal, "\(tag)：累積星星同樣含 +2")

        // 收斂：再各一輪，不掉、不重複。
        try await memberRound(p, "\(tag)-4 手機拿到合併結果")
        try await creatorRound(p, "\(tag)-5 iPad 再一輪")
        try await memberRound(p, "\(tag)-6 手機再一輪")
        let final = try await requireServerKid(kid)
        XCTAssertEqual(final.currentStars, expected, "\(tag)：不重複套用")
        XCTAssertEqual(p.member.stars(kid), expected, "\(tag)：手機最終＝canonical")
        XCTAssertEqual(p.creator.stars(kid), expected, "\(tag)：iPad 最終＝canonical")
    }

    // MARK: - 骨架自我檢查（修復前就該綠）

    /// `advance(days:)` 真的把 outbox 事件的 `at`、全勤 src 日期、伺服器上記錄的時間往回推，而且不動事件 id。
    func testHarness_advanceAgesOutboxRecordAndBonusDay() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        try await enableDailyBonus(on: p.member, stars: 2, kid: kid)
        try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        try await completeTask(p.seed.instance2, kid: kid, on: p.member)
        try await memberRound(p, "骨架-1 手機送出")
        let outboxBefore = p.member.outbox.committedEvents(code: code)
        let recordBefore = await memberRecordEvents()
        let modifiedBeforeRaw = await gateway.memberRecords[memberRecordName]?.modificationDate
        let modifiedBefore = try XCTUnwrap(modifiedBeforeRaw)
        XCTAssertFalse(outboxBefore.isEmpty, "前置：outbox 有事件")

        try await advance(days: 10)
        XCTAssertEqual(day, 10, accuracy: 0.0001)
        let outboxAfter = p.member.outbox.committedEvents(code: code)
        let recordAfter = await memberRecordEvents()
        let modifiedAfterRaw = await gateway.memberRecords[memberRecordName]?.modificationDate
        let modifiedAfter = try XCTUnwrap(modifiedAfterRaw)
        XCTAssertEqual(outboxAfter.map(\.id), outboxBefore.map(\.id), "id 不變")
        XCTAssertEqual(Set(recordAfter.map(\.id)), Set(recordBefore.map(\.id)), "記錄上的事件 id 不變")
        for (before, after) in zip(outboxBefore, outboxAfter) {
            XCTAssertEqual(before.at.timeIntervalSince(after.at), 10 * 86_400, accuracy: 1, "outbox 的 at 往回推 10 天")
            XCTAssertEqual(before.dCur, after.dCur)
            if TimeTravelAdapter.isDailyBonus(before) {
                XCTAssertNotEqual(before.src, after.src, "全勤 src 的日期跟著推")
                XCTAssertEqual(after.src, TimeTravelAdapter.aged(before, by: 10 * 86_400).src)
            } else {
                XCTAssertEqual(before.src, after.src, "一般事件 src 不動（id 由它決定）")
            }
        }
        XCTAssertEqual(modifiedBefore.timeIntervalSince(modifiedAfter), 10 * 86_400, accuracy: 1,
                       "成員記錄的伺服器時間往回推 10 天")
    }

    // MARK: - H1／F1：名單 pending 30 天後換世代，保留的星星與期間的事件都不丟

    /// T1：手機單向期間多 5 顆，第一次啟用選保留（K＝+5）；iPad 不開、名單 pending 30 天，手機期間再校正 20 次 +1；
    /// 第 30 天 Austin 加 generation（runbook §7.4 的例行動作）→ 手機 §6.5。
    /// 目標（規格 B）：§6.5 也提供保留，差額＝本機 − canonical − 啟用後仍留在記錄上的自己事件 → 一筆新世代保留事件把 25 顆折回；
    /// 手機顯示值不變（62），重跑 §6.5 不多一筆；iPad 允許並合併後 canonical＝37＋5＋20。
    /// 修復前：`offersKeepLocalStars` 只在 firstTime，`activationEvents` 丟掉舊世代一般事件，canonicalWins 對齊回 37。
    func testH1_F1_T1_pendingThirtyDaysThenGenerationBump_everyStarSurvives() async throws {
        let p = try await stageA(kidStars: 37)
        let kid = p.seed.kidId
        try await starsWithoutEvent(5, kid: kid, on: p.member)          // 1.16 單向期間多的 5 顆
        let first = try await activateMember(p, keep: true)
        XCTAssertTrue(first.offeredKeep, "前置：第一次啟用提供保留")
        XCTAssertEqual(p.member.stars(kid), 42, "前置：保留後手機 42")

        // 名單 pending 30 天：iPad 不開；手機每 1.5 天校正一次 +1、跑一輪。
        for index in 1...20 {
            try await advanceTo(day: Double(index) * 1.5)
            let added = try await adjust(1, kid: kid, on: p.member)
            XCTAssertEqual(added.count, 1, "前置：第 \(index) 次校正記一筆事件")
            try await memberRound(p, "H1-\(index) 手機（pending）")
        }
        XCTAssertEqual(p.member.service.memberRosterStatus, MemberRosterStatus.pending, "前置：名單仍 pending")
        XCTAssertEqual(p.member.stars(kid), 62, "前置：pending 期間顯示＝canonical 37＋K 5＋20")
        let pendingEvents = await memberRecordEvents()
        XCTAssertEqual(pendingEvents.filter { $0.by == memberId && $0.child == kid }.count, 21,
                       "前置：記錄上是 K＋20 筆，全部還沒套用")

        // 第 30 天：加 generation（開著換世代），iPad 開一次（換 epoch；手機仍 pending，不合併）。
        setConfig(on: true, generation: 2)
        try await creatorRound(p, at: 30, "H1-G1 iPad 換世代")
        let newEpoch = try await serverEpoch()
        let canonicalAtBump = try await serverKid(kid)?.currentStars
        XCTAssertEqual(canonicalAtBump, 37, "前置：canonical 還沒有手機的任何一顆")
        try await memberRound(p, "H1-G2 手機看到新世代")
        XCTAssertTrue(p.member.service.memberNeedsActivationReview, "前置：§6.5 要檢視")

        let review = try await memberActivation(on: p.member, expecting: .generationChanged, keep: true)
        XCTAssertEqual(review.phase, .activated, "§6.5 完成（\(review.diagnostic ?? "-")）")
        XCTAssertEqual(p.member.stars(kid), 62, "H1／F1：§6.5 之後手機顯示值不變（不被對齊回 37）")
        let afterReview = await memberRecordEvents()
        let carried = afterReview.filter { $0.by == memberId && $0.child == kid && $0.ep == newEpoch }
        XCTAssertEqual(carried.reduce(0) { $0 + $1.dCur }, 25,
                       "H1／F1：新世代記錄上自己的事件把 K＋20 筆（25 顆）折回（\(carried.map(\.src))）")

        // 重跑 §6.5（畫面重進／再按一次）：不多一筆。
        let idsBefore = Set(afterReview.map(\.id))
        _ = try await memberActivation(on: p.member, expecting: nil, keep: true)
        let idsAfterRerun = Set(await memberRecordEvents().map(\.id))
        XCTAssertEqual(idsAfterRerun, idsBefore, "H1／F1：重跑 §6.5 記錄上的事件不變")
        try await memberRound(p, "H1-G3 手機啟用後一輪")
        XCTAssertEqual(p.member.stars(kid), 62, "H1／F1：啟用後一輪仍 62")

        // 第 31 天：iPad 允許手機並合併 → canonical＝使用者動作加總。
        try await approveMember(p, at: 31)
        let canonicalAfterMerge = try await serverKid(kid)?.currentStars
        XCTAssertEqual(canonicalAfterMerge, 62,
                       "H1／F1：建立者套用後 canonical＝37＋保留 5＋20 次校正")
        try await memberRound(p, "H1-G4 手機拿到合併結果")
        XCTAssertEqual(p.member.stars(kid), 62, "H1／F1：手機最終 62")
    }

    // MARK: - F2／M2：建立者 91 天不開

    /// T1：手機第一次啟用保留 K＝+5，同一天家長在手機核准一個任務（事件 E）；iPad 91 天不開，手機每月跑一輪。
    /// 目標（規格 D）：成員顯示值對「自己尚未有結局」的事件不套 90 天窗口——第 91 天手機仍顯示 37＋5＋E；
    /// 第 120 天 iPad 開、允許並合併 → canonical 含 K 與 E；「沒能傳回」提示不把 K 當遺失。
    /// 修復前：`recalculateLocalStars` 用 `min(at, now)` 計齡，第 91 天 K、E 都判過期，手機掉回 37（之後建立者照套又回來）。
    func testF2_M2_T1_creatorAwayNinetyOneDays_memberStillShowsKeptStars() async throws {
        let p = try await stageA(kidStars: 37)
        let kid = p.seed.kidId
        try await starsWithoutEvent(5, kid: kid, on: p.member)
        try await activateMember(p, keep: true)
        XCTAssertEqual(p.member.stars(kid), 42, "前置：保留後手機 42")
        let kept = await memberRecordEvents().filter { TimeTravelAdapter.isAdjustment($0) && $0.by == memberId }
        XCTAssertEqual(kept.map(\.dCur), [5], "前置：記錄上一筆保留事件 K＝+5")

        let earned = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        XCTAssertGreaterThan(earned.delta, 0)
        XCTAssertFalse(earned.events.isEmpty, "前置：啟用後的核准是事件 E")
        try await memberRound(p, "F2-0 第 0 天手機送出 E")
        let expected = 42 + earned.delta
        XCTAssertEqual(p.member.stars(kid), expected, "前置：第 0 天手機＝37＋K＋E")

        // iPad 不開；手機第 31、62 天各跑一輪（記錄超過 30 天會強制重寫一次）。
        try await memberRound(p, at: 31, "F2-1 第 31 天手機")
        try await memberRound(p, at: 62, "F2-2 第 62 天手機")
        XCTAssertEqual(p.member.stars(kid), expected, "前置：第 62 天手機仍含 K 與 E")
        try await memberRound(p, at: 91, "F2-3 第 91 天手機")
        XCTAssertEqual(p.member.stars(kid), expected,
                       "F2：建立者 91 天沒開，手機顯示值仍含 K 與 E（自己尚未有結局的事件不套 90 天窗口）")
        let expired = TimeTravelAdapter.expiredOutboxEventIds(p.member.outbox, code: code)
        XCTAssertFalse(kept.contains { expired.contains($0.id) }, "F2／M2：「沒能傳回」不把保留事件 K 當遺失")
        let onRecord = Set(await memberRecordEvents().map(\.id))
        XCTAssertTrue(onRecord.isSuperset(of: Set((kept + earned.events).map(\.id))),
                      "F2：K 與 E 仍在成員記錄上（等建立者）")

        // 第 120 天：iPad 開，允許手機並合併。
        try await approveMember(p, at: 120)
        let canonicalOnDay120 = try await serverKid(kid)?.currentStars
        XCTAssertEqual(canonicalOnDay120, expected, "F2：第 120 天 canonical 含 K 與 E")
        try await memberRound(p, "F2-4 手機拿到合併結果")
        XCTAssertEqual(p.member.stars(kid), expected, "F2：手機最終＝canonical")
    }

    // MARK: - F3：④ 寫記錄失敗之後小孩又賺星，家長重試

    /// canonical 37、手機單向期間 42。第一次啟用選保留：③ 對齊、K＝+5 進 outbox，④ 寫成員記錄失敗；
    /// 小孩接著在手機完成任務、家長核准（awardPoints）；家長再進 §6 重試。
    /// 目標（規格 A、C）：③b 之後立刻顯示 42 並啟用記錄器，新賺的是事件；重試只把真正新增的差額當差額 →
    /// 最終 37＋5＋新賺的，記錄上是 K 與賺星事件、沒有第二筆保留；建立者合併後 canonical 相同。
    /// 修復前：記錄器停用 → 賺星直接改值、沒有事件；重試沿用既有 K、③ 再對齊回 37 → 最終 42，新賺的永久遺失。
    func testF3_recordWriteFailsThenChildEarnsThenRetry_keepsEveryStar() async throws {
        let p = try await stageA(kidStars: 37)
        let kid = p.seed.kidId
        try await starsWithoutEvent(5, kid: kid, on: p.member)
        try await memberRound(p, "F3-0 手機第一輪（停在 §6）")
        XCTAssertTrue(p.member.service.memberNeedsActivationReview, "前置：等 §6")

        await gateway.setErrorOnce("saveMemberRecord", FamilyCloudError(code: .networkUnavailable, message: "Fake offline"))
        let failed = try await memberActivation(on: p.member, expecting: .firstTime, keep: true)
        guard case .failed = failed.phase else {
            return XCTFail("前置：④ 失敗要停在 .failed，phase=\(failed.phase)")
        }
        XCTAssertTrue(failed.offeredKeep, "前置：第一次啟用提供保留")

        // 小孩接著在手機完成任務、家長核准（沒有中間的同步）。
        let earned = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        XCTAssertGreaterThan(earned.delta, 0, "前置：小孩有賺到星")
        XCTAssertFalse(earned.events.isEmpty, "F3：④ 失敗之後、重試之前新賺的星星要是事件（③b 之後就啟用記錄器）")

        let retry = try await memberActivation(on: p.member, expecting: .firstTime, keep: true)
        XCTAssertEqual(retry.phase, .activated, "重試完成（\(retry.diagnostic ?? "-")）")
        let expected = 37 + 5 + earned.delta
        XCTAssertEqual(p.member.stars(kid), expected, "F3：重試後顯示＝37＋保留 5＋新賺的")
        let mine = await memberRecordEvents().filter { $0.by == memberId && $0.child == kid }
        let keeps = mine.filter(TimeTravelAdapter.isAdjustment)
        XCTAssertEqual(keeps.map(\.dCur), [5], "F3：只有一筆保留事件、仍是家長第一次同意的 +5（\(mine.map(\.src))）")
        XCTAssertEqual(mine.filter(TimeTravelAdapter.isTaskAward).reduce(0) { $0 + $1.dCur }, earned.delta,
                       "F3：新賺的星星以事件跟著送出")

        try await memberRound(p, "F3-1 手機啟用後一輪")
        XCTAssertEqual(p.member.stars(kid), expected, "F3：下一輪不變")
        try await approveMember(p)
        let canonicalAfterMerge = try await serverKid(kid)?.currentStars
        XCTAssertEqual(canonicalAfterMerge, expected, "F3：建立者合併後 canonical＝37＋5＋新賺的")
        XCTAssertEqual(p.member.stars(kid), expected, "F3：手機最終＝canonical")
    }

    // MARK: - F4：建立者時鐘快 10 分鐘

    /// 建立者（iPad）時鐘比伺服器快 10 分鐘，手機和伺服器同步。iPad 核准任務 2 並發布（canonical 星星時鐘由 iPad 推），
    /// 手機（還沒同步到）家長核准任務 1，接著跑一輪。
    /// 目標（規格 E）：canonical 星星時鐘改用伺服器時間前推 → 手機 ③ 合併 canonical 時本機剛加的星不被蓋回
    /// （③ 與 ⑥a 之間有 `locateMine` 的 await，家長在這段空檔看到的數字、再按的加扣都以它為準）。
    /// 修復前：canonical 時鐘＝iPad 的 now（在手機的未來）→ ③ 最後寫入者勝把本機蓋回，要到 ⑥a 才補回。
    func testF4_fastCreatorClock_memberStarSurvivesTheMergeStep() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        await setServerLag(600)
        try await advance(minutes: 5)                 // 上一次發布是 5 分鐘前（伺服器時間）
        let base = try await requireServerKid(kid).currentStars

        let creatorAward = try await completeTask(p.seed.instance2, kid: kid, on: p.creator)
        try await creatorRound(p, "F4a-1 iPad（快 10 分鐘）核准任務 2 並發布")
        let canonicalAfterCreator = try await serverKid(kid)?.currentStars
        XCTAssertEqual(canonicalAfterCreator, base + creatorAward.delta, "前置：canonical 含任務 2")

        let memberAward = try await completeTask(p.seed.instance1, kid: kid, on: p.member)
        try await shiftLocalClock(of: p.member, kid: kid, by: -600)   // 手機時鐘＝伺服器時鐘
        XCTAssertEqual(p.member.stars(kid), base + memberAward.delta, "前置：手機本機先加任務 1")

        let seen = SeenStars()
        let member = p.member
        await hooked.setMemberFetchHook { _ in
            if seen.value == nil { seen.value = member.stars(kid) }
        }
        try await memberRound(p, "F4a-2 手機一輪")
        await hooked.setMemberFetchHook(nil)
        XCTAssertNotNil(seen.value, "前置：成員路線有讀自己的成員記錄（③ 之後的 await）")
        XCTAssertEqual(seen.value, base + memberAward.delta,
                       "F4：③ 合併 canonical 之後本機剛加的星不被蓋回（canonical 時鐘不可在成員的未來）")
        XCTAssertEqual(p.member.stars(kid), base + memberAward.delta + creatorAward.delta,
                       "一輪結束：canonical＋自己還沒套用的事件")

        try await creatorRound(p, "F4a-3 iPad 套用手機的核准")
        try await memberRound(p, "F4a-4 手機再一輪")
        let canonicalFinal = try await serverKid(kid)?.currentStars
        XCTAssertEqual(canonicalFinal, base + memberAward.delta + creatorAward.delta)
        XCTAssertEqual(p.member.stars(kid), base + memberAward.delta + creatorAward.delta)
    }

    /// 同上的時鐘偏差。手機同步到 canonical 之後，同一個 Apple ID 的 1.16 兄弟裝置加了 4 顆（沒有事件），經私有庫鏡射進手機
    /// （兄弟裝置時鐘＝手機時鐘）。
    /// 目標（規格 E）：③ 不把鏡射來的 4 顆蓋掉；⑥a 判成「無法解釋的差異」（§4.8 旗標，寬限後出卡），這一輪不覆蓋。
    /// 修復前：canonical 時鐘在手機的未來 → ③ 直接蓋掉、`isUnexplained` 要求本機時鐘較新也永遠不成立 → 4 顆靜默消失。
    func testF4_fastCreatorClock_siblingMirroredStarsStillRaiseTheUnexplainedFlag() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        await setServerLag(600)
        try await advance(minutes: 5)

        try await completeTask(p.seed.instance2, kid: kid, on: p.creator)
        try await creatorRound(p, "F4b-1 iPad（快 10 分鐘）核准並發布")
        try await memberRound(p, "F4b-2 手機同步到 canonical")
        let synced = try await requireServerKid(kid).currentStars
        XCTAssertEqual(p.member.stars(kid), synced, "前置：手機＝canonical")

        try await starsWithoutEvent(4, kid: kid, on: p.member, clock: Date().addingTimeInterval(-600))
        try await memberRound(p, "F4b-3 手機一輪（鏡射來的 +4）")
        XCTAssertEqual(p.member.stars(kid), synced + 4, "F4：鏡射來的 4 顆不被這一輪蓋掉")
        await switchTo(p.member)
        XCTAssertTrue(TimeTravelAdapter.unexplainedChildIds(code: code).contains(kid),
                      "F4：兄弟裝置鏡射的差異仍記成 §4.8 旗標（之後出確認卡）")
    }

    // MARK: - F8：開關關閉那一輪、重開＋換世代

    /// 手機第一次啟用保留 K（42＝37＋5），iPad 還沒合併（名單 pending）。Austin 關掉遠端開關 → iPad 寫出「關」→ 手機那一輪；
    /// 之後 generation 加 1 重開 → 手機 §6.5 → iPad 允許並合併。
    /// 目標（規格 B）：關掉那一輪不退掉自己尚未有結局的事件（顯示仍 42）；重開換世代時以保留事件折回 → 不丟；canonical 42。
    /// 修復前：`restoreMemberStarsAfterSwitchOff` 把出處＝自己的 K 整個退回 37；§6.5 不給保留、舊世代 K 被丟。
    func testF8_switchOffThenReopenWithNewGeneration_keptStarsSurvive() async throws {
        let p = try await stageA(kidStars: 37)
        let kid = p.seed.kidId
        try await starsWithoutEvent(5, kid: kid, on: p.member)
        try await activateMember(p, keep: true)
        XCTAssertEqual(p.member.stars(kid), 42, "前置：保留後手機 42")

        setConfig(on: false, generation: 1)
        try await creatorRound(p, "F8-1 iPad 寫出「關」")
        try await memberRound(p, "F8-2 手機看到開關關閉")
        XCTAssertNil(p.member.service.twoWaySyncRoute, "前置：手機回到 1.16 路線")
        XCTAssertEqual(p.member.stars(kid), 42, "F8：開關關閉那一輪手機顯示仍 42（自己尚未有結局的保留事件不退）")

        setConfig(on: true, generation: 2)
        try await creatorRound(p, at: 2, "F8-3 iPad 寫出「開」（換世代）")
        try await creatorRound(p, "F8-4 iPad 建立者路線")
        try await memberRound(p, "F8-5 手機看到新世代")
        XCTAssertTrue(p.member.service.memberNeedsActivationReview, "前置：§6.5 要檢視")
        let review = try await memberActivation(on: p.member, expecting: .generationChanged, keep: true)
        XCTAssertEqual(review.phase, .activated, "§6.5 完成（\(review.diagnostic ?? "-")）")
        XCTAssertEqual(p.member.stars(kid), 42, "F8：重開＋換世代之後手機仍 42")
        try await memberRound(p, "F8-6 手機啟用後一輪")

        try await approveMember(p, at: 3)
        let canonicalAfterMerge = try await serverKid(kid)?.currentStars
        XCTAssertEqual(canonicalAfterMerge, 42, "F8：建立者合併後 canonical 42")
        XCTAssertEqual(p.member.stars(kid), 42, "F8：手機最終 42")
    }

    // MARK: - H2：建立者自刪小孩 → 成員［保留］→ 建立者合併

    /// T1：iPad（建立者）刪了小孩（42 顆）並發布；手機當天看到「另一台裝置刪除了」卡、按［保留］；手機天天用，
    /// 第 5 天小孩又交了一個任務（成員記錄重寫）；iPad 第 5 天才開、合併。
    /// 目標（規格 I）：小孩復活時星星不可歸零——canonical 該小孩 42。
    /// 修復前（審查描述）：建立者自刪不經 vault／journal／parked，(g) 本機沒有這小孩 → 星星中和成 0，續帶也不含他 → 復活但 0 顆。
    func testH2_T1_creatorDeletesChildMemberKeepsIt_canonicalKeeps42() async throws {
        try await runCreatorDeletesMemberKeeps(.t1CreatorRarelyOpens, memberSeesOnDay: 0, creatorMergesOnDay: 5)
    }

    /// T2：手機（建立者）刪了小孩（42 顆）並發布；iPad（成員）第 10 天才開、看到卡片按［保留］；手機當天就合併。
    func testH2_T2_creatorDeletesChildMemberKeepsIt_canonicalKeeps42() async throws {
        try await runCreatorDeletesMemberKeeps(.t2MemberRarelyOpens, memberSeesOnDay: 10, creatorMergesOnDay: 10)
    }

    private func runCreatorDeletesMemberKeeps(_ topology: TimeTravelTopology, memberSeesOnDay: Double,
                                              creatorMergesOnDay: Double) async throws {
        let label = topology.rawValue
        let p = try await bringUp(kidStars: 42)
        let kid = p.seed.kidId
        XCTAssertEqual(p.member.stars(kid), 42, "前置：兩台都是 42")

        try await deleteChildOnCreator(kid, on: p.creator)
        try await creatorRound(p, "H2-\(label)-1 建立者自刪小孩並發布")
        let afterDeletion = try await serverKid(kid)
        XCTAssertNil(afterDeletion, "前置：canonical 沒有這個小孩")

        try await memberRound(p, at: memberSeesOnDay, "H2-\(label)-2 成員看到刪除")
        await switchTo(p.member)
        XCTAssertTrue(TimeTravelAdapter.pendingRemoteChildDeletions().contains(kid),
                      "前置：成員端出現「另一台裝置刪除了」卡（兩段式）")
        try await keepRemotelyDeletedChild(kid, on: p.member)
        try await memberRound(p, "H2-\(label)-3 成員寫回保留的小孩")
        XCTAssertEqual(p.member.stars(kid), 42, "前置：成員本機仍 42")

        if creatorMergesOnDay > day {
            // 手機（成員）天天用：建立者合併那一天小孩又交了一個任務，成員記錄重寫（伺服器時間是當天）。
            // 不重寫的話，骨架把成員記錄的伺服器時間推回幾天，建立者 (e) 夾限會把成員快照的時鐘夾到那一天，
            // 輸給建立者本機沒推的刪除標記——那是骨架的人工現象，不是這個發現（見 TimeTravelHarness 檔頭）。
            try await advanceTo(day: creatorMergesOnDay)
            try await submit(p.seed.instance1, on: p.member)
            try await memberRound(p, "H2-\(label)-3b 成員當天又交任務（記錄重寫）")
        }
        try await creatorRound(p, "H2-\(label)-4 建立者合併")
        let revived = try await serverKid(kid)
        XCTAssertNotNil(revived, "H2（\(label)）：小孩復活")
        XCTAssertEqual(revived?.currentStars, 42, "H2（\(label)）：canonical 該小孩 42 顆（不是 0）")
        XCTAssertEqual(revived?.totalStarsEarned, 42, "H2（\(label)）：累積星星也是 42")
        XCTAssertEqual(p.creator.stars(kid), 42, "H2（\(label)）：建立者本機 42")
        try await memberRound(p, "H2-\(label)-5 成員拿到合併結果")
        XCTAssertEqual(p.member.stars(kid), 42, "H2（\(label)）：成員最終 42")
    }

    // MARK: - F10：同 Apple ID 第二台

    /// 手機第一次啟用保留 K（記錄上 +5），同一個 Apple ID 的第二台經私有庫鏡射到 42，接著在第二台做 §6.4 檢視。
    /// 目標（規格 A）：掃描差額扣掉記錄上會留著的自己事件（K）→ 第二台不列星星差異（或差額 0），畫面不寫「會變成 37 顆」；
    /// 記錄上不多事件、第二台最後仍 42。
    /// 修復前：掃描列「這台 42、家庭 37」，結果正確但文案把家長嚇到。
    func testF10_sameAppleIDSecondDevice_doesNotListKeptStarsAsADifference() async throws {
        let p = try await stageA(kidStars: 37)
        let kid = p.seed.kidId
        try await starsWithoutEvent(5, kid: kid, on: p.member)
        try await activateMember(p, keep: true)
        XCTAssertEqual(p.member.stars(kid), 42, "前置：第一台 42")
        let recordBefore = Set(await memberRecordEvents().map(\.id))
        XCTAssertEqual(recordBefore.count, 1, "前置：記錄上一筆 K")

        let sibling = try await joinSiblingOfMember(mirrorOf: p.member, seed: p.seed)
        XCTAssertEqual(sibling.stars(kid), 42, "前置：第二台鏡射到 42")
        let review = try await memberActivation(on: sibling, expecting: .secondDevice, keep: true,
                                                deviceTag: "f10second")
        let delta = review.starDiffKeepDelta[kid]
        XCTAssertTrue(delta == nil || delta == 0,
                      "F10：第二台不把第一台已保留的星星列成差異（列出的差額＝\(delta.map(String.init) ?? "nil")）")
        XCTAssertEqual(review.phase, .activated, "§6.4 完成（\(review.diagnostic ?? "-")）")
        let recordAfter = Set(await memberRecordEvents().map(\.id))
        XCTAssertEqual(recordAfter, recordBefore, "F10：記錄上不多保留事件")
        XCTAssertEqual(sibling.stars(kid), 42, "F10：第二台最後仍 42")
    }
}

/// F4 觀察點把 ③ 之後那一刻的本機星星記在這裡（@MainActor 的盒子，閉包可以安全地寫）。
@MainActor
private final class SeenStars {
    var value: Int?
}
