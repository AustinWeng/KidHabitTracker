import XCTest
@testable import KidHabitTracker

/// 1.17 第 4 個 PR：§11.2 的性質測試入口。
///
/// **預設跑幾個：2,000 個**（種子 1...2000），也就是規格 §12 第 4 列的驗收標準本身，
/// 不藏在環境變數後面。每個序列 50 到 200 步，其中約 30% 是「乾淨序列」（§11.2 (e) 零容忍）。
/// 實測約 **43 秒**（iPhone 17 Pro 模擬器；實測前必修第三輪加了開關關閉那一輪的 1.16 上傳、出處與 minBuild，之前 25 秒），
/// 設計 §5.4 的門檻是 60 秒，所以不需要分批。**每個種子都跑完才計數**（第二輪以前第三個失敗就停，負向對照的
/// 紅燈數被截在 3）；完整重播資料只印前三個，每個紅燈序列另印一行第一個失敗。
///
/// 本機想快一點迭代時 `TEST_RUNNER_STAR_PROPERTY_QUICK=1` 改跑前 250 個（約 3 秒）；
/// 那是完整 2,000 個的前綴，不是另一批種子。驗收範圍以外的種子用
/// `TEST_RUNNER_STAR_PROPERTY_RANGE=2001-22000`（`testStarProperty_exploreRange`，沒設就略過）。
///
/// **失敗怎麼重播：** 失敗的完整動作序列走 `print`（XCTFail 的訊息會被截斷），
/// 在 xcodebuild 的 log 裡找 `===== 性質測試失敗 =====`。單獨重跑一個種子：
///
/// ```
/// TEST_RUNNER_STAR_PROPERTY_SEED=1234 xcodebuild test \
///   -only-testing:KidHabitTrackerTests/StarSimulatorTests/testStarProperty_replaySingleSeed …
/// ```
///
/// **`TEST_RUNNER_` 前綴不能省。** xcodebuild 只會把 `TEST_RUNNER_<NAME>` 這種變數
/// 去掉前綴之後傳進測試行程；直接寫 `STAR_PROPERTY_SEED=1234 xcodebuild …` 只會設到
/// xcodebuild 自己身上，測試讀不到，會安靜地跑成種子 1 然後通過——看起來像「重播不出來」。
final class StarSimulatorTests: XCTestCase {

    /// `TEST_RUNNER_STAR_PROPERTY_QUICK=1`（xcodebuild）或 `STAR_PROPERTY_QUICK=1`（Xcode 內）。
    private static var quickRequested: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["STAR_PROPERTY_QUICK"] == "1" || env["TEST_RUNNER_STAR_PROPERTY_QUICK"] == "1"
    }

    private static let quickSequenceCount = 250
    /// 規格 §12 第 4 列的驗收標準。
    private static let acceptanceSequenceCount = 2_000

    // MARK: - 主要入口

    /// 規格 §12 第 4 列的驗收標準：2,000 個隨機序列全數通過。
    func testStarProperty_twoThousandSequences() {
        let quick = Self.quickRequested
        let count = quick ? Self.quickSequenceCount : Self.acceptanceSequenceCount
        runSequences(seeds: 1 ... UInt64(count),
                     label: quick ? "快速模式（前 250 個序列）" : "驗收用的 2,000 個序列")
    }

    /// 只跑乾淨序列（§11.2 (e)）：沒有 1.16、沒有換世代、沒有舊版重建、沒有刪小孩、
    /// 沒有跨時區、沒有家長略過，而且扣星先看全家預算所以不會夾到 0。
    /// **對 (a) 零容忍**：canonical 必須等於使用者動作的總和，一顆不差。
    func testStarProperty_cleanSequencesAreExact() {
        var checked = 0
        var seed: UInt64 = 1
        var failures: [String] = []
        while checked < 120 && seed < 500 {
            defer { seed += 1 }
            let config = SimConfig.random(seed: seed)
            guard config.clean else { continue }
            checked += 1
            let result = StarSimulator(config: config).run()
            if !result.passed {
                print("\n===== 乾淨序列失敗 =====\n" + result.report() + "\n===== 失敗結束 =====\n")
                failures.append("種子 \(seed)：\(result.failures.first ?? "")")
            }
            if failures.count >= 3 { break }
        }
        XCTAssertGreaterThanOrEqual(checked, 60, "乾淨序列取樣太少，比例設定可能壞了")
        XCTAssertTrue(failures.isEmpty, "乾淨序列出現例外或對不上帳：\n\n" + failures.joined(separator: "\n\n"))
    }

    /// 重播單一種子。搭配 `STAR_PROPERTY_SEED=<數字>` 使用；沒設就跑種子 1 並印出完整序列。
    func testStarProperty_replaySingleSeed() {
        let raw = ProcessInfo.processInfo.environment["STAR_PROPERTY_SEED"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_STAR_PROPERTY_SEED"]
        let seed = UInt64(raw ?? "1") ?? 1
        print("[§11.2] 重播種子 \(seed)")
        let result = StarSimulator(seed: seed).run()
        if !result.passed {
            print("\n===== 性質測試失敗 =====\n" + result.report() + "\n===== 失敗結束 =====\n")
            XCTFail("種子 \(seed) 失敗：\(result.failures.first ?? "")")
        }
    }

    /// 驗收範圍以外的種子（排查用，預設不跑）：`TEST_RUNNER_STAR_PROPERTY_RANGE=2001-12000`。
    /// 和驗收用的 2,000 個序列走同一個 `runSequences`（同樣全部跑完才計數、印前三個完整重播）。
    func testStarProperty_exploreRange() throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["STAR_PROPERTY_RANGE"] ?? env["TEST_RUNNER_STAR_PROPERTY_RANGE"] else {
            throw XCTSkip("沒有設 STAR_PROPERTY_RANGE（排查用，驗收只看 1…2000）")
        }
        let parts = raw.split(separator: "-").compactMap { UInt64($0) }
        guard parts.count == 2, parts[0] <= parts[1] else {
            return XCTFail("STAR_PROPERTY_RANGE 要寫成「起-迄」，例如 2001-12000")
        }
        runSequences(seeds: parts[0] ... parts[1], label: "排查用的種子 \(parts[0])…\(parts[1])")
    }

    // MARK: - 手寫情境：標準答案用手算，不靠隨機序列碰運氣

    /// §4.2「同一個 id、兩台 δ 不同」：以**第一個被套用的** δ 為準，第二筆什麼都不做。
    /// 隨機序列裡這一條只在「第一筆已經進 A」之後才製造（否則哪一筆先套用會變成不確定），
    /// 所以這裡另外用手寫情境把兩種順序都釘住。
    func testSameSourceDifferentDelta_firstAppliedWins() {
        let child = UUID()
        let assignment = UUID()
        let day = "20260921"
        let src = StarEventSource.taskAward(assignmentId: assignment, day: day)
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let base = baseline(child: child, current: 10, total: 10)

        let deviceA = StarEvent.general(src: src, child: child, dCur: 5, dTot: 5, ep: "E1", by: "creator",
                                        at: now, now: now)
        let deviceB = StarEvent.general(src: src, child: child, dCur: 8, dTot: 8, ep: "E1", by: "member-1",
                                        at: now.addingTimeInterval(60), now: now.addingTimeInterval(60))
        XCTAssertEqual(deviceA.id, deviceB.id, "同一個 src 必須得到同一個事件 id")

        // A 先送到：套用 +5。
        let first = StarEventLedger.apply(input(base: base, events: [(deviceA, now)], child: child, now: now))
        XCTAssertEqual(first.values[child]?.currentStars, 15)

        // B 之後才送到：id 已在 A，δ=8 完全不生效。
        var applied = AppliedStarEventSet()
        for (id, day) in first.newlyApplied { applied.insert(id, firstSeenDay: day) }
        let second = StarEventLedger.apply(input(base: baseline(child: child, current: 15, total: 15),
                                                 events: [(deviceB, now.addingTimeInterval(120))],
                                                 child: child, now: now.addingTimeInterval(120), applied: applied))
        XCTAssertEqual(second.values[child]?.currentStars, 15, "第二台的 δ 不可以再加一次")
        XCTAssertEqual(second.skippedAlreadyApplied.count, 1)
    }

    /// §4.5：同一批裡出現兩份同 id、不同 δ 的事件，只會有一份生效（不是兩份相加）。
    func testSameSourceDifferentDelta_sameBatchAppliesOnce() {
        let child = UUID()
        let src = StarEventSource.taskAward(assignmentId: UUID(), day: "20260921")
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let a = StarEvent.general(src: src, child: child, dCur: 5, dTot: 5, ep: "E1", by: "creator", at: now, now: now)
        let b = StarEvent.general(src: src, child: child, dCur: 8, dTot: 8, ep: "E1", by: "member-1", at: now, now: now)

        let result = StarEventLedger.apply(input(base: baseline(child: child, current: 0, total: 0),
                                                 events: [(a, now), (b, now)], child: child, now: now))
        let value = result.values[child]?.currentStars ?? -1
        XCTAssertTrue(value == 5 || value == 8, "同一個 id 只能套用一次，實際 \(value)")
        XCTAssertEqual(result.skippedDuplicateInBatch.count, 1)
        XCTAssertEqual(result.appliedOrder.count, 1)
    }

    // MARK: - 工具

    private func runSequences(seeds: ClosedRange<UInt64>, label: String) {
        var failures: [String] = []
        /// 紅燈的種子（**全部跑完才計數**）。以前第三個失敗就 `break`，負向對照的「只有 3 個失敗」
        /// 其實是這個上限——驗收讀成「對 C 項不敏感」。現在每個種子都跑，完整重播資料仍然只印前三個。
        var failedSeeds: [UInt64] = []
        /// 每一條不變式各紅了幾個序列（取每個序列第一個失敗訊息的標籤，例如 "(P2)"、"(a)"）。
        var failedByInvariant: [String: Int] = [:]
        /// 每個紅燈序列的第一個失敗（一行、截短），負向對照與排查用。
        var failureLines: [String] = []
        var total = SimStats()
        var cleanCount = 0
        let started = Date()
        for seed in seeds {
            let simulator = StarSimulator(seed: seed)
            let result = simulator.run()
            total.add(result.stats)
            if result.config.clean { cleanCount += 1 }
            if !result.passed {
                failedSeeds.append(seed)
                let first = result.failures.first ?? ""
                failedByInvariant[Self.invariantTag(of: first), default: 0] += 1
                if failureLines.count < 40 { failureLines.append("    種子 \(seed)：\(first.prefix(360))") }
                if failures.count < 3 {
                    // XCTFail 的訊息會被截斷，完整重播序列走 print（進 xcodebuild 的 log）。
                    print("\n===== 性質測試失敗 =====\n" + result.report() + "\n===== 失敗結束 =====\n")
                    failures.append("種子 \(seed)：\(first)")
                }
            }
        }
        let elapsed = Date().timeIntervalSince(started)
        let byInvariant = failedByInvariant.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: " ")
        print("""
        [§11.2 紅燈] \(label)：\(failedSeeds.count) / \(seeds.count) 個序列失敗（\(byInvariant.isEmpty ? "無" : byInvariant)）
          失敗種子（前 80 個）：\(failedSeeds.prefix(80).map(String.init).joined(separator: " "))
        """ + (failureLines.isEmpty ? "" : "\n" + failureLines.joined(separator: "\n")))
        print("""
        [§11.2 性質測試] \(label)：\(seeds.count) 個序列、\(String(format: "%.1f", elapsed)) 秒
          乾淨序列 \(cleanCount) 個（\(seeds.count == 0 ? 0 : cleanCount * 100 / seeds.count)%）
          使用者動作 \(total.starActions)、事件 \(total.events)、建立者套用 \(total.applies) 次
          條件寫入衝突 \(total.conflicts)、夾到 0 \(total.clamps)、1.16 寫回 \(total.legacyWrites)
          換世代 \(total.generationFlips)、舊版重建 \(total.extrasLosses)、家長確認 \(total.parentDecisions)
          §4.8 無法解釋差異 \(total.unexplainedDiffs)（收斂後仍留著的純顯示落差 \(total.staleClockDiffs)）
          小孩被刪而保留的事件 \(total.heldEvents)
          延遲刪除掛號 \(total.heldChildDeletes)、vault 復原 \(total.vaultRestores)
          配對群組 \(total.pairGroups) 個（有退回的 \(total.pairGroupsWithCredits)）：全部套用 \(total.groupsAll)、全部不套用 \(total.groupsNothing)
          配對規則衍生的略過 \(total.pairedSkips)、退回等扣星 \(total.pairedWaits) 次
          三條修法走到的次數：(a) 退回跟著同一輪收下／核准的扣星跨世代套用 \(total.creditsFollowingDebitAcrossGenerations)、(b) 扣星跟著先生效的退回套用 \(total.debitsFollowingAppliedCredit)、(c) 成員 §6.5 捨棄的扣星以略過結案 \(total.discardedDebitsSkipped)
          §6.5／§6.4 檢視 \(total.memberReviews) 次（捨棄扣星 \(total.reviewDiscardedDebits) 筆）
          F25（§4.9 已知例外：建立者的舊世代退回、扣星更早就扣過，家長略過；待 Austin 決定）放行 \(total.lwwProtectedCredits) 筆
          配對排程：兌換後立刻拒絕 \(total.scheduleRedeemDeny)、扣星延遲上傳 \(total.scheduleDelayedDebit)、約定補救與撤銷 \(total.schedulePenaltyPair)、家長交錯按 \(total.scheduleParentAlternate)、§6.5 換世代檢視 \(total.scheduleReview)
          開關關閉那一輪照 1.16 上傳：關開關 \(total.switchOffs) 次、寫「關」的那一輪 \(total.offRounds)（outbox 還有沒發布的事件 \(total.offRoundsWithPending)）、建立者 1.16 上傳 \(total.legacyUploads) 次
          結算記進 A \(total.settledEvents) 筆、改寫上傳 \(total.settlementRewrites) 個小孩；效果照 1.16 進了家庭資料、沒結算 \(total.absorbedUnsettled) 筆；結算的數字碰巧對上別的東西 \(total.settlementCoincidences) 次
          重開防護擋下 \(total.reopenBlocked) 次、重開（換世代）\(total.reopens) 次、關閉中加 generation \(total.generationBumpsWhileOff) 次、成員強制開啟照成員路線同步 \(total.memberForcedOnRounds) 輪（其中記錄關閉之後還沒換過世代 \(total.memberForcedOnWhileClosedSameEpoch) 輪）
          低於 minBuild 的建立者 1.16 上傳 \(total.minBuildUploads) 次（整次結算 \(total.minBuildSettledUploads)、留給 §4.7 \(total.minBuildLeftToLegacy)）
          1.16 最後寫入者勝的落差：上傳值比出處多 \(total.lwwDriftMore)、少 \(total.lwwDriftLess) 個小孩（F27）
          F27（§9 已知限制）放行：同一組結局不同 淨少 \(total.f27Lose)／淨多 \(total.f27More)；沒結算的舊世代扣退跟著配對再套用一次 扣星（淨少）\(total.f27FollowLose)／退回（淨多）\(total.f27FollowMore)；記錄仍是開、結算碰巧對上而在同一個世代再套用 \(total.f27CoincidenceReapplies)
          家長刻意再套用 \(total.deliberateReapplies)（同一組跟著再套用 \(total.deliberateGroupReapplies)）；淨額 0 的整組一起再套用 \(total.groupNetZeroReapplies)；同一個 id 兩個 Apple ID 都做過、不記吸收 \(total.ambiguousDuplicates)
          排程：關開關那一輪 outbox 還有事件 \(total.scheduleOffRound)、minBuild 調高那一輪 outbox 還有事件 \(total.scheduleMinBuild)
          F27 (e)：同一批裡同一個還沒有結局的退回有成員的一份、也有建立者在最後一次關閉之前記的一份 \(total.f27eBatches) 次（其中建立者那一份的效果已經照 1.16 進了家庭資料 \(total.f27eUploaded) 次）
        """)
        XCTAssertTrue(failedSeeds.isEmpty,
                      "\(label)有 \(failedSeeds.count) 個序列失敗（\(byInvariant)），前三個：\n\n"
                      + failures.joined(separator: "\n\n"))
        // 三條修法都真的被走到（不是因為序列從來不製造那種順序才通過）。
        if seeds.count >= Self.acceptanceSequenceCount {
            XCTAssertGreaterThan(total.creditsFollowingDebitAcrossGenerations, 0, "隨機序列沒有走到「退回跟著同一輪收下／核准的扣星跨世代套用」")
            XCTAssertGreaterThan(total.debitsFollowingAppliedCredit, 0, "隨機序列沒有走到「扣星跟著先生效的退回套用」")
            XCTAssertGreaterThan(total.discardedDebitsSkipped, 0, "隨機序列沒有走到「成員 §6.5 捨棄的扣星以略過結案」")
            // 實測前必修第三輪（驗收建議二）：關閉那一輪照 1.16 上傳、結算、沒結算的效果、重開防護、minBuild 都真的被走到。
            XCTAssertGreaterThan(total.offRoundsWithPending, 0, "隨機序列沒有走到「寫出關的那一輪 outbox 還有沒發布的事件」")
            XCTAssertGreaterThan(total.settledEvents, 0, "隨機序列沒有走到「1.16 上傳時結算記進 A」")
            XCTAssertGreaterThan(total.absorbedUnsettled, 0, "隨機序列沒有走到「效果照 1.16 進了家庭資料、沒結算」（F27）")
            XCTAssertGreaterThan(total.reopenBlocked, 0, "隨機序列沒有走到「沒加 generation 就重開、被擋下」")
            XCTAssertGreaterThan(total.reopens, 0, "隨機序列沒有走到「加了 generation 之後重開」")
            XCTAssertGreaterThan(total.memberForcedOnRounds, 0, "隨機序列沒有走到「成員在記錄是關的時候強制開啟」")
            // 規格 §13 第 6 項：重開防護只擋建立者（`overrideReopenBlocked` 的 `isCreatorDevice`）。只看上一條不夠——拿掉「只擋
            // 建立者」時它只會變少（關閉之後換過世代的那幾輪本來就不擋），這一條才會掉到 0。
            XCTAssertGreaterThan(total.memberForcedOnWhileClosedSameEpoch, 0,
                                 "隨機序列沒有走到「記錄是關、關閉之後還沒換過世代時，成員強制開啟照成員路線」（重開防護只擋建立者）")
            XCTAssertGreaterThan(total.minBuildSettledUploads, 0, "隨機序列沒有走到「低於 minBuild 的上傳完全交代得出來、結算」")
            // 規格 §9 F27 (e)：同一批裡同一個還沒有結局的退回有成員的一份、也有建立者在最後一次關閉之前記的一份（那條規則的輸入）。
            XCTAssertGreaterThan(total.f27eBatches, 0, "隨機序列沒有走到「建立者在關閉之前記的退回與成員的一份同一批」（F27 (e)）")
        }
    }

    /// 失敗訊息開頭的不變式標籤（"(a)"、"(P2)"…）；沒有括號標籤的歸成「其他」。
    static func invariantTag(of failure: String) -> String {
        guard let open = failure.firstIndex(of: "("),
              let close = failure[open...].firstIndex(of: ")"),
              failure.distance(from: failure.startIndex, to: open) < 12 else { return "其他" }
        return String(failure[open ... close])
    }

    private func baseline(child: UUID, current: Int, total: Int) -> ServerBaseline {
        let snap = FamilySnapshotData.ChildSnap(
            id: child, name: "小孩", avatarName: "bear",
            currentStars: current, totalStarsEarned: total,
            currentStreak: 0, longestStreak: 0, assignments: [],
            updatedAt: nil, streakUpdatedAt: nil, starsUpdatedAt: nil,
            lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
            bonusHistory: nil, birthDate: nil, gender: nil, growthRecords: nil)
        let snapshot = FamilySnapshotData(
            version: 4, exportedAt: Date(timeIntervalSince1970: 1_789_000_000), familyName: "手寫情境",
            levelDefinitions: [], taskTemplates: [], rewards: [], children: [snap],
            tombstones: nil, instances: nil, redemptions: nil, achievements: nil, penalties: nil,
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil,
            travelShareGeneration: nil, travelOwnerRecordName: nil)
        var record = FamilyRecordDTO(recordName: "family-SIMCODE01")
        record.dataJSON = try! JSONEncoder.snapshotEncoder.encode(snapshot)
        return ServerBaseline(serverRecord: record)!
    }

    private func input(base: ServerBaseline, events: [(StarEvent, Date)], child: UUID, now: Date,
                       applied: AppliedStarEventSet = AppliedStarEventSet()) -> StarApplyInput {
        StarApplyInput(
            base: base,
            candidates: events.map { DatedStarEvent(event: $0.0, serverSeenAt: $0.1) },
            applied: applied,
            epoch: "E1",
            now: now,
            knownChildIds: [child],
            calendar: StarSimulator.utcCalendar)
    }
}
