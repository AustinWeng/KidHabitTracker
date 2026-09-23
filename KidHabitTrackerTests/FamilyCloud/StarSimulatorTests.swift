import XCTest
@testable import KidHabitTracker

/// 1.17 第 4 個 PR：§11.2 的性質測試入口。
///
/// **預設跑幾個：2,000 個**（種子 1...2000），也就是規格 §12 第 4 列的驗收標準本身，
/// 不藏在環境變數後面。每個序列 50 到 200 步，其中約 30% 是「乾淨序列」（§11.2 (e) 零容忍）。
/// 實測 **10.4 秒**（iPhone 17 Pro 模擬器），設計 §5.4 的門檻是 60 秒，所以不需要分批。
///
/// 本機想快一點迭代時 `TEST_RUNNER_STAR_PROPERTY_QUICK=1` 改跑前 250 個（約 1.3 秒）；
/// 那是完整 2,000 個的前綴，不是另一批種子。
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
        var total = SimStats()
        var cleanCount = 0
        var residualSeeds = 0
        let started = Date()
        for seed in seeds {
            let simulator = StarSimulator(seed: seed)
            let result = simulator.run()
            total.add(result.stats)
            if result.config.clean { cleanCount += 1 }
            if result.stats.creditsAppliedBeforeDebitSkip > 0 { residualSeeds += 1 }
            if !result.passed {
                // XCTFail 的訊息會被截斷，完整重播序列走 print（進 xcodebuild 的 log）。
                print("\n===== 性質測試失敗 =====\n" + result.report() + "\n===== 失敗結束 =====\n")
                failures.append("種子 \(seed)：\(result.failures.first ?? "")")
                if failures.count >= 3 { break }   // 印三個就夠讀了
            }
        }
        let elapsed = Date().timeIntervalSince(started)
        print("""
        [§11.2 性質測試] \(label)：\(seeds.count) 個序列、\(String(format: "%.1f", elapsed)) 秒
          乾淨序列 \(cleanCount) 個（\(seeds.count == 0 ? 0 : cleanCount * 100 / seeds.count)%）
          使用者動作 \(total.starActions)、事件 \(total.events)、建立者套用 \(total.applies) 次
          條件寫入衝突 \(total.conflicts)、夾到 0 \(total.clamps)、1.16 寫回 \(total.legacyWrites)
          換世代 \(total.generationFlips)、舊版重建 \(total.extrasLosses)、家長確認 \(total.parentDecisions)
          §4.8 無法解釋差異 \(total.unexplainedDiffs)（收斂後仍留著的純顯示落差 \(total.staleClockDiffs)）
          小孩被刪而保留的事件 \(total.heldEvents)
          延遲刪除掛號 \(total.heldChildDeletes)、vault 復原 \(total.vaultRestores)
          退回跟著扣星略過 \(total.pairedSkips)、退回等扣星 \(total.pairedWaits) 次
          退回早於扣星略過（已知殘留）\(total.creditsAppliedBeforeDebitSkip) 筆、出現在 \(residualSeeds) 個序列
        """)
        XCTAssertTrue(failures.isEmpty, "\(label)有 \(failures.count) 個失敗：\n\n" + failures.joined(separator: "\n\n"))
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
