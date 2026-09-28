import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 5b 個 PR：`SnapshotMergeService` 的 `.canonicalWins` 模式
/// （規格 §6.2 第 3 步、§6.3 只存在這台的小孩、§9 的 F16）。
///
/// 四條硬規則各自有測試：
/// 1. 任務實例永不刪（`merged.instances` 一定蓋過 `local.instances` 的每一個 id）；
/// 2. 兩邊都有的實例，狀態／點數／時間戳退回 canonical；
/// 3. `merged.tombstones` 只取 canonical 的那一份（不聯集），本機標記因此消失，
///    這台在單向期間刪掉的實體才能從 canonical 重建；
/// 4. `deleteProfileIds` 恆為空集合，只存在這台的小孩連同他的子樹原樣保留。
///
/// 另外釘死 `hasLocalOnlyContent == false`（本機投降，沒有東西要推上去），
/// 以及 `.standard` 模式的回歸鎖：預設模式的行為一個字都不能變。
@MainActor
final class CanonicalWinsTests: XCTestCase {

    // 整秒起算、一小時前（在 180 天的標記保留期內）。
    private let now = Date(timeIntervalSinceReferenceDate:
                            (Date().timeIntervalSinceReferenceDate - 3600).rounded(.down))
    private var older: Date { now.addingTimeInterval(-3600) }
    private var newer: Date { now.addingTimeInterval(1800) }

    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName: String!

    override func setUpWithError() throws {
        suiteName = "CanonicalWinsTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - Fixtures（純函式測試用）

    private func makeSnap(
        familyName: String = "測試家庭",
        levels: [FamilySnapshotData.LevelSnap] = [],
        templates: [FamilySnapshotData.TemplateSnap] = [],
        rewards: [FamilySnapshotData.RewardSnap] = [],
        children: [FamilySnapshotData.ChildSnap] = [],
        tombstones: [FamilySnapshotData.TombstoneSnap]? = nil,
        instances: [FamilySnapshotData.InstanceSnap]? = nil,
        redemptions: [FamilySnapshotData.RedemptionSnap]? = nil,
        achievements: [FamilySnapshotData.AchievementSnap]? = nil,
        penalties: [FamilySnapshotData.PenaltySnap]? = nil,
        penaltyCapEnabled: Bool? = nil,
        penaltyCap: Int? = nil,
        penaltySettingsUpdatedAt: Date? = nil,
        travelShareURL: String? = nil,
        travelShareUpdatedAt: Date? = nil,
        travelShareGeneration: Int? = nil,
        travelOwnerRecordName: String? = nil
    ) -> FamilySnapshotData {
        FamilySnapshotData(
            version: 4, exportedAt: Date(), familyName: familyName,
            levelDefinitions: levels, taskTemplates: templates, rewards: rewards,
            children: children, tombstones: tombstones, instances: instances,
            redemptions: redemptions, achievements: achievements, penalties: penalties,
            penaltyCapEnabled: penaltyCapEnabled, penaltyCap: penaltyCap,
            penaltySettingsUpdatedAt: penaltySettingsUpdatedAt,
            travelShareURL: travelShareURL, travelShareUpdatedAt: travelShareUpdatedAt,
            travelShareGeneration: travelShareGeneration,
            travelOwnerRecordName: travelOwnerRecordName
        )
    }

    private func level(_ id: UUID, _ name: String, order: Int = 0) -> FamilySnapshotData.LevelSnap {
        .init(id: id, order: order, name: name, requiredStars: 0, iconName: "leaf", updatedAt: older)
    }

    private func template(_ id: UUID, _ title: String, updatedAt: Date?) -> FamilySnapshotData.TemplateSnap {
        .init(id: id, title: title, taskDescription: nil, iconName: "circle",
              category: "chores", difficulty: "easy", pointValue: 1,
              requiresProof: false, sortOrder: 0, updatedAt: updatedAt)
    }

    private func reward(_ id: UUID, _ title: String, updatedAt: Date?) -> FamilySnapshotData.RewardSnap {
        .init(id: id, title: title, iconName: "gift", cost: 10, tier: "small",
              rewardDescription: nil, sortOrder: 0, updatedAt: updatedAt)
    }

    private func child(
        _ id: UUID, _ name: String, stars: Int = 3, total: Int = 10,
        updatedAt: Date?, starsUpdatedAt: Date? = nil,
        assignments: [FamilySnapshotData.AssignmentSnap] = [],
        growth: [FamilySnapshotData.GrowthSnap]? = nil
    ) -> FamilySnapshotData.ChildSnap {
        .init(id: id, name: name, avatarName: "figure.child", currentStars: stars,
              totalStarsEarned: total, currentStreak: 0, longestStreak: 0,
              assignments: assignments, updatedAt: updatedAt, streakUpdatedAt: nil,
              starsUpdatedAt: starsUpdatedAt, lastCompletedDate: nil,
              lastDailyBonusDate: nil, lastDailyBonusAmount: nil, bonusHistory: nil,
              birthDate: nil, gender: nil, growthRecords: growth)
    }

    private func assignment(
        _ id: UUID, templateId: UUID?, title: String, updatedAt: Date?, isActive: Bool = true
    ) -> FamilySnapshotData.AssignmentSnap {
        .init(id: id, templateId: templateId, templateTitle: title,
              recurrenceRule: "daily", isActive: isActive, updatedAt: updatedAt)
    }

    private func growth(_ id: UUID, height: Double, updatedAt: Date?) -> FamilySnapshotData.GrowthSnap {
        .init(id: id, date: now.startOfDay, heightCm: height, weightKg: nil, note: nil, updatedAt: updatedAt)
    }

    private func inst(
        _ id: UUID, assignment: UUID?, _ status: String, points: Int = 0,
        submittedAt: Date? = nil, reviewedAt: Date? = nil, updatedAt: Date?,
        date: Date? = nil
    ) -> FamilySnapshotData.InstanceSnap {
        .init(id: id, assignmentId: assignment, date: date ?? now.startOfDay, status: status,
              pointsAwarded: points, submittedAt: submittedAt, reviewedAt: reviewedAt,
              updatedAt: updatedAt)
    }

    private func redemption(
        _ id: UUID, childId: UUID?, rewardId: UUID? = nil, status: String = "requested",
        decidedAt: Date? = nil, updatedAt: Date?
    ) -> FamilySnapshotData.RedemptionSnap {
        .init(id: id, childId: childId, rewardId: rewardId, rewardTitle: "冰淇淋",
              pointsSpent: 10, status: status, requestedAt: older,
              decidedAt: decidedAt, updatedAt: updatedAt)
    }

    private func penalty(_ id: UUID, childId: UUID?, updatedAt: Date?) -> FamilySnapshotData.PenaltySnap {
        .init(id: id, childId: childId, reason: "沒收拾玩具", stars: 2, redeemedStars: 0,
              makeupInstanceId: nil, makeupTitle: nil, status: "active",
              createdAt: older, updatedAt: updatedAt)
    }

    private func achievement(_ id: UUID, childId: UUID?) -> FamilySnapshotData.AchievementSnap {
        .init(id: id, childId: childId, badgeId: "first_star", earnedAt: older)
    }

    private func tomb(_ id: UUID, _ kind: Tombstone.Kind, at date: Date) -> FamilySnapshotData.TombstoneSnap {
        .init(id: id, kind: kind.rawValue, deletedAt: date)
    }

    private func tombKeys(_ snapshot: FamilySnapshotData) -> Set<String> {
        Set((snapshot.tombstones ?? []).map { "\($0.id.uuidString)|\($0.kind)" })
    }

    private func canonicalWins(
        local: FamilySnapshotData, canonical: FamilySnapshotData
    ) -> MergeResolution {
        SnapshotMergeService.merge(local: local, remote: canonical, mode: .canonicalWins)
    }

    // MARK: - 規則 1：任務實例永不刪

    func testCanonicalWinsKeepsEveryLocalInstance() {
        // `localOnly` 用另一個指派：canonical 連 (assignmentId, 日期) 都配不到它，
        // 才是真的「只有這台有」。同一個指派同一天的那種，配得到，走下一條測試。
        let aid = UUID(), otherAid = UUID(), shared = UUID(), localOnly = UUID(), makeupId = UUID(), kid = UUID()
        let makeup = FamilySnapshotData.InstanceSnap(
            id: makeupId, assignmentId: nil, date: now.startOfDay, status: "submitted",
            pointsAwarded: 0, submittedAt: newer, reviewedAt: nil, updatedAt: newer,
            isMakeup: true, makeupTitle: "補救", makeupPointValue: 2, childId: kid
        )
        let local = makeSnap(
            children: [child(kid, "哥哥", updatedAt: older)],
            instances: [
                inst(shared, assignment: aid, "approved", points: 3,
                     submittedAt: older, reviewedAt: newer, updatedAt: newer),
                inst(localOnly, assignment: otherAid, "submitted", submittedAt: newer, updatedAt: newer),
                makeup,
            ]
        )
        let canonical = makeSnap(
            children: [child(kid, "哥哥", updatedAt: older)],
            instances: [inst(shared, assignment: aid, "pending", updatedAt: older)]
        )

        let res = canonicalWins(local: local, canonical: canonical)

        let ids = Set((res.merged.instances ?? []).map(\.id))
        XCTAssertTrue(ids.isSuperset(of: [shared, localOnly, makeupId]),
                      "規則 1：canonical 沒有的本機實例也一定留在 merged 裡（apply 是 upsert-only）")
        let kept = res.merged.instances?.first { $0.id == localOnly }
        XCTAssertEqual(kept?.status, "submitted", "只有這台有的實例原樣保留，由呼叫端列入捨棄清單")
        XCTAssertEqual(res.merged.instances?.first { $0.id == makeupId }?.isMakeup, true,
                       "補救任務（1.9）也一樣不刪")
    }

    // MARK: - 規則 2：兩邊都有的實例退回 canonical

    func testCanonicalWinsRollsInstanceStateBackToCanonical() {
        let aid = UUID(), iid = UUID()
        // 這台在單向期間把任務審核通過了；canonical 上它還停在「已送出」。
        let local = makeSnap(instances: [
            inst(iid, assignment: aid, "approved", points: 5,
                 submittedAt: older, reviewedAt: newer, updatedAt: newer),
        ])
        let canonical = makeSnap(instances: [
            inst(iid, assignment: aid, "submitted", points: 0, submittedAt: older, updatedAt: older),
        ])

        let res = canonicalWins(local: local, canonical: canonical)

        let merged = res.merged.instances?.first { $0.id == iid }
        XCTAssertEqual(merged?.status, "submitted", "規則 2：狀態退回 canonical")
        XCTAssertEqual(merged?.pointsAwarded, 0)
        XCTAssertNil(merged?.reviewedAt, "審核時間一起退回")
        XCTAssertEqual(merged?.updatedAt, older, "時間戳也取 canonical，下一輪不會又贏回去")
    }

    /// 規則 2 的常見情境（§6.1「實例以 (assignmentId, 日期) 對應，不只看 id」）：
    /// 排程器每台各自用新 UUID 產生當天的實例，所以「兩邊 id 不同、slot 相同」才是
    /// 單向期間的預設情況。只比 id 的話，§6.2 畫面答應家長的「這些修改會從這台移除」
    /// 在最常見的情境不會兌現，這一版還會在下一輪被上傳回雲端。
    func testCanonicalWinsRollsBackTheSlotMatchedInstanceThatHasADifferentId() {
        let aid = UUID(), localId = UUID(), canonicalId = UUID()
        let local = makeSnap(instances: [
            inst(localId, assignment: aid, "approved", points: 5,
                 submittedAt: older, reviewedAt: newer, updatedAt: newer),
        ])
        let canonical = makeSnap(instances: [
            inst(canonicalId, assignment: aid, "pending", points: 0, updatedAt: older),
        ])

        let res = canonicalWins(local: local, canonical: canonical)

        let rolled = res.merged.instances?.first { $0.id == localId }
        XCTAssertNotNil(rolled, "規則 1：本機那一列一定還在（`apply` 是 upsert-only，靠 id 尋址）")
        XCTAssertEqual(rolled?.status, "pending", "同一天同一個指派＝同一筆，狀態退回 canonical")
        XCTAssertEqual(rolled?.pointsAwarded, 0)
        XCTAssertNil(rolled?.reviewedAt)
        XCTAssertEqual(rolled?.updatedAt, older)
        XCTAssertEqual(rolled?.assignmentId, aid, "身分欄位留本機的，`apply` 才找得到那一列")
    }

    /// 「畫面上答應的」和「真的動資料的」必須是同一套規則（§6.1／§6.2）：
    /// 掃描器把它列進「這台改過」（＝畫面上寫「這些修改會從這台移除」），
    /// canonicalWins 就一定要真的把它退回去。兩邊各寫一份配對規則的話，這一條會紅。
    func testTheScannerPromiseAndTheMergeAgreeOnSlotMatchedInstances() {
        let aid = UUID(), localId = UUID(), canonicalId = UUID()
        let local = makeSnap(instances: [
            inst(localId, assignment: aid, "approved", points: 5,
                 submittedAt: older, reviewedAt: newer, updatedAt: newer),
        ])
        let canonical = makeSnap(instances: [
            inst(canonicalId, assignment: aid, "pending", points: 0, updatedAt: older),
        ])

        let report = LegacyChangeScanner.scan(local: local, canonical: canonical,
                                              pendingSchedulerInstanceIds: [], now: now)
        XCTAssertEqual(report.locallyEdited.map(\.id), [localId],
                       "掃描器：同一天同一個指派＝同一筆，歸「這台改過」")
        XCTAssertTrue(report.localOnly.isEmpty)

        let merged = canonicalWins(local: local, canonical: canonical)
            .merged.instances?.first { $0.id == localId }
        XCTAssertEqual(merged?.status, "pending", "合併：畫面答應會移除的那個狀態真的被退回")
    }

    /// 補做任務沒有指派可以對應（`assignmentId` 為 nil），只能靠 id——不能因為
    /// 「slot 都算不出來」就被誤配到別人身上。
    func testMakeupInstancesNeverPairByDayAlone() {
        let kid = UUID(), localId = UUID(), canonicalId = UUID()
        let makeup = { (id: UUID, status: String) in
            FamilySnapshotData.InstanceSnap(
                id: id, assignmentId: nil, date: self.now.startOfDay, status: status,
                pointsAwarded: 0, submittedAt: self.newer, reviewedAt: nil, updatedAt: self.newer,
                isMakeup: true, makeupTitle: "補救", makeupPointValue: 2, childId: kid
            )
        }
        let local = makeSnap(children: [child(kid, "哥哥", updatedAt: older)],
                             instances: [makeup(localId, "submitted")])
        let canonical = makeSnap(children: [child(kid, "哥哥", updatedAt: older)],
                                 instances: [makeup(canonicalId, "pending")])

        let res = canonicalWins(local: local, canonical: canonical)

        XCTAssertEqual(res.merged.instances?.first { $0.id == localId }?.status, "submitted",
                       "補做任務配不到 slot，原樣保留（由呼叫端列入捨棄清單）")
    }

    /// §6.1 配對規則的**整張矩陣**，而且每一格都拿掃描器的承諾去對照合併結果。
    ///
    /// 既有測試只各自釘住一格：`LegacyChangeScannerTests` 的
    /// `testAdvancedInstanceMatchesCanonicalBySlotNotOnlyById` 是「不同 id、同 slot」
    /// 但只看掃描器，`testCanonicalWinsRollsBackTheAlreadyPairedInstance` 是「同 id」
    /// 但只看合併——兩邊各用一份配對規則時，中間那幾格不會有任何測試紅。
    ///
    /// 這裡五格一次跑完，並且斷言**兩個集合相等**：
    ///   掃描器歸「這台改過」（§6.2 畫面寫「這些修改會從這台移除」）
    ///   ＝ 合併真的退回 canonical 的那些 id。
    func testInstancePairingMatrixAgreesBetweenTheScannerAndTheMerge() {
        let kid = UUID()
        let sameIdAssignment = UUID(), slotAssignment = UUID(), otherDayAssignment = UUID()
        let localAssignment = UUID(), canonicalAssignment = UUID()
        let yesterday = now.startOfDay.addingTimeInterval(-86_400)

        // ① 同 id、同 slot；② 不同 id、同 slot（排程器每台各自產生當天的實例）；
        // ③ 同一個指派、不同天；④ 同一天、不同指派；⑤ 補做任務（沒有指派）、同一天。
        let sameId = UUID()
        let slotLocal = UUID(), slotCanonical = UUID()
        let otherDay = UUID()
        let otherAssignment = UUID()
        let makeupLocal = UUID(), makeupCanonical = UUID()

        func makeup(_ id: UUID, _ status: String) -> FamilySnapshotData.InstanceSnap {
            .init(id: id, assignmentId: nil, date: now.startOfDay, status: status,
                  pointsAwarded: 0, submittedAt: newer, reviewedAt: nil, updatedAt: newer,
                  isMakeup: true, makeupTitle: "補救", makeupPointValue: 2, childId: kid)
        }
        func advanced(_ id: UUID, _ assignmentId: UUID, on date: Date? = nil)
        -> FamilySnapshotData.InstanceSnap {
            inst(id, assignment: assignmentId, "approved", points: 5,
                 submittedAt: older, reviewedAt: newer, updatedAt: newer, date: date)
        }

        let local = makeSnap(children: [child(kid, "哥哥", updatedAt: older)], instances: [
            advanced(sameId, sameIdAssignment),
            advanced(slotLocal, slotAssignment),
            advanced(otherDay, otherDayAssignment, on: yesterday),
            advanced(otherAssignment, localAssignment),
            makeup(makeupLocal, "submitted"),
        ])
        let canonical = makeSnap(children: [child(kid, "哥哥", updatedAt: older)], instances: [
            inst(sameId, assignment: sameIdAssignment, "pending", updatedAt: older),
            inst(slotCanonical, assignment: slotAssignment, "pending", updatedAt: older),
            inst(UUID(), assignment: otherDayAssignment, "pending", updatedAt: older),
            inst(UUID(), assignment: canonicalAssignment, "pending", updatedAt: older),
            makeup(makeupCanonical, "pending"),
        ])

        let report = LegacyChangeScanner.scan(local: local, canonical: canonical,
                                              pendingSchedulerInstanceIds: [], now: now)
        let merged = canonicalWins(local: local, canonical: canonical).merged
        let mergedById = Dictionary((merged.instances ?? []).map { ($0.id, $0) },
                                    uniquingKeysWith: { first, _ in first })

        // 規則 1：本機每一列都還在（`apply` 以 id 尋址，掉一個就等於那一列被捨棄的狀態留著）。
        XCTAssertTrue(Set((local.instances ?? []).map(\.id)).subtracting(mergedById.keys).isEmpty,
                      "規則 1：實例永不刪")

        // 合併真的退回 canonical 的那些（狀態欄位變了）。
        var rolledBack: Set<UUID> = []
        for snap in local.instances ?? [] {
            guard let after = mergedById[snap.id] else { continue }
            if after.status != snap.status || after.pointsAwarded != snap.pointsAwarded
                || after.reviewedAt != snap.reviewedAt || after.updatedAt != snap.updatedAt {
                rolledBack.insert(snap.id)
            }
        }
        let promisedRemoved = Set(report.locallyEdited
            .filter { $0.kind == DiscardedEntry.Kind.instance }.map(\.id))
        let promisedKept = Set(report.localOnly
            .filter { $0.kind == DiscardedEntry.Kind.instance }.map(\.id))

        XCTAssertEqual(rolledBack, promisedRemoved,
                       "畫面答應會從這台移除的 ＝ 合併真的退回的，兩邊用同一份配對規則才會相等")
        XCTAssertEqual(promisedRemoved, [sameId, slotLocal],
                       "① 同 id 與 ② 同 slot 都算同一筆；③④⑤ 不算")
        XCTAssertEqual(promisedKept, [otherDay, otherAssignment, makeupLocal],
                       "③ 不同天、④ 不同指派、⑤ 補做任務：canonical 沒有這一筆")
        XCTAssertTrue(promisedKept.intersection(rolledBack).isEmpty,
                      "「只有這台有」的不可以被動到（它靠捨棄清單擋上傳，不是靠改狀態）")

        // 每一格的結果各自講清楚，失敗時看得出是哪一格。
        XCTAssertEqual(mergedById[sameId]?.status, "pending", "①")
        XCTAssertEqual(mergedById[slotLocal]?.status, "pending", "②：同一天同一個指派＝同一筆")
        XCTAssertEqual(mergedById[slotLocal]?.assignmentId, slotAssignment, "②：身分欄位留本機的")
        XCTAssertNil(mergedById[slotLocal]?.reviewedAt, "②：狀態欄位整組退回")
        XCTAssertEqual(mergedById[otherDay]?.status, "approved", "③：不同天不是同一筆")
        XCTAssertEqual(mergedById[otherDay]?.pointsAwarded, 5)
        XCTAssertEqual(mergedById[otherAssignment]?.status, "approved", "④：不同指派不是同一筆")
        XCTAssertEqual(mergedById[makeupLocal]?.status, "submitted", "⑤：補做任務只能靠 id")
        XCTAssertNotNil(mergedById[slotCanonical], "canonical 那一列照樣在 merged 裡")
        XCTAssertNotNil(mergedById[makeupCanonical])
    }

    /// 同一條規則的性質測試版（§11.2 的作法，`SplitMix64` 同一支可重現亂數）：
    /// 200 組隨機的 (canonical, 本機) 實例集合，每一組都驗三件事——
    ///   1. 規則 1：本機每一個 id 都還在 `merged`（`apply` 以 id 尋址）；
    ///   2. 配得到 counterpart 的：狀態欄位 ＝ canonical，身分欄位（id／指派／日期）＝ 本機；
    ///   3. 配不到的：整列原封不動，而且掃描器一定把它歸「只有這台有」。
    ///
    /// 矩陣測試釘的是五個具名的格子，這一條擋的是「還有沒有第六格沒想到」。
    func testInstancePairingPropertyHoldsAcrossRandomSnapshots() {
        let kid = UUID()
        let assignments = (0 ..< 3).map { _ in UUID() }
        let days = [now.startOfDay, now.startOfDay.addingTimeInterval(-86_400)]
        let statuses = ["pending", "submitted", "approved", "rejected"]
        var rng = SplitMix64(seed: 0x5B_0091)

        func make(id: UUID, assignment: UUID?, day: Date, status: String,
                  points: Int) -> FamilySnapshotData.InstanceSnap {
            .init(id: id, assignmentId: assignment, date: day, status: status,
                  pointsAwarded: points,
                  submittedAt: status == "pending" ? nil : older,
                  reviewedAt: status == "approved" || status == "rejected" ? newer : nil,
                  updatedAt: status == "pending" ? older : newer,
                  isMakeup: assignment == nil, makeupTitle: assignment == nil ? "補救" : nil,
                  makeupPointValue: assignment == nil ? 2 : nil,
                  childId: assignment == nil ? kid : nil)
        }

        for round in 1 ... 200 {
            var canonicalInstances: [FamilySnapshotData.InstanceSnap] = []
            for _ in 0 ... rng.int(0 ... 3) {
                let hasAssignment = rng.chance(75)
                canonicalInstances.append(make(
                    id: rng.uuid(),
                    assignment: hasAssignment ? rng.pick(assignments) : nil,
                    day: rng.pick(days), status: rng.pick(statuses), points: rng.int(0 ... 3)))
            }
            var localInstances: [FamilySnapshotData.InstanceSnap] = []
            for _ in 0 ... rng.int(0 ... 3) {
                let reuse = !canonicalInstances.isEmpty
                let source = reuse ? rng.pick(canonicalInstances) : nil
                let roll = rng.int(1 ... 100)
                let id: UUID
                let assignment: UUID?
                let day: Date
                if let source, roll <= 30 {                 // 同 id（同一台產生的那一列）
                    id = source.id; assignment = source.assignmentId; day = source.date
                } else if let source, roll <= 70 {          // 不同 id、同 slot（排程器各自產生）
                    id = rng.uuid(); assignment = source.assignmentId; day = source.date
                } else {                                     // 隨機（可能配得到、也可能配不到）
                    id = rng.uuid()
                    assignment = rng.chance(75) ? rng.pick(assignments) : nil
                    day = rng.pick(days)
                }
                localInstances.append(make(id: id, assignment: assignment, day: day,
                                           status: rng.pick(statuses), points: rng.int(0 ... 3)))
            }

            let local = makeSnap(children: [child(kid, "哥哥", updatedAt: older)],
                                 instances: localInstances)
            let canonical = makeSnap(children: [child(kid, "哥哥", updatedAt: older)],
                                     instances: canonicalInstances)
            let resolution = canonicalWins(local: local, canonical: canonical)
            let mergedList = resolution.merged.instances ?? []
            let mergedById = Dictionary(mergedList.map { ($0.id, $0) },
                                        uniquingKeysWith: { first, _ in first })
            let report = LegacyChangeScanner.scan(local: local, canonical: canonical,
                                                  pendingSchedulerInstanceIds: [], now: now)
            let localOnlyIds = Set(report.localOnly
                .filter { $0.kind == DiscardedEntry.Kind.instance }.map(\.id))
            let index = SnapshotMergeService.CanonicalInstanceIndex(canonicalInstances)

            let where_ = "第 \(round) 組"
            XCTAssertEqual(mergedList.count, mergedById.count, "\(where_)：merged 不該出現重複 id")
            XCTAssertTrue(resolution.deleteProfileIds.isEmpty, "\(where_)：F16")
            XCTAssertFalse(resolution.hasLocalOnlyContent, "\(where_)：本機投降，沒有東西要推上去")

            for snap in localInstances {
                guard let after = mergedById[snap.id] else {
                    XCTFail("\(where_)：規則 1 破了，本機那一列不見了")
                    continue
                }
                let advanced = !(snap.status == "pending" && snap.submittedAt == nil
                                 && snap.reviewedAt == nil && snap.pointsAwarded == 0)
                guard let counterpart = index.counterpart(of: snap) else {
                    XCTAssertEqual(after.status, snap.status, "\(where_)：配不到就原樣保留")
                    XCTAssertEqual(after.pointsAwarded, snap.pointsAwarded, "\(where_)")
                    XCTAssertEqual(after.reviewedAt, snap.reviewedAt, "\(where_)")
                    XCTAssertEqual(after.updatedAt, snap.updatedAt, "\(where_)")
                    if advanced {
                        XCTAssertTrue(localOnlyIds.contains(snap.id),
                                      "\(where_)：合併說「只有這台有」，掃描器也必須這樣告訴家長")
                    }
                    continue
                }
                XCTAssertEqual(after.status, counterpart.status, "\(where_)：狀態退回 canonical")
                XCTAssertEqual(after.pointsAwarded, counterpart.pointsAwarded, "\(where_)")
                XCTAssertEqual(after.reviewedAt, counterpart.reviewedAt, "\(where_)")
                XCTAssertEqual(after.updatedAt, counterpart.updatedAt, "\(where_)")
                XCTAssertFalse(localOnlyIds.contains(snap.id),
                               "\(where_)：配得到就不是「只有這台有」")
                if counterpart.id != snap.id {
                    XCTAssertEqual(after.id, snap.id, "\(where_)：身分欄位留本機的，apply 才找得到那一列")
                    XCTAssertEqual(after.assignmentId, snap.assignmentId, "\(where_)")
                    XCTAssertEqual(after.date, snap.date, "\(where_)")
                }
            }
        }
    }

    // MARK: - 規則 3：標記只取 canonical 的那一份

    func testCanonicalWinsDropsLocalTombstonesAndRebuildsWhatThisDeviceDeleted() {
        let deletedHere = UUID()      // 這台在單向期間刪掉的獎勵，canonical 還活著
        let deletedThere = UUID()     // canonical 自己的標記
        let local = makeSnap(rewards: [], tombstones: [tomb(deletedHere, .reward, at: now)])
        let canonical = makeSnap(
            rewards: [reward(deletedHere, "冰淇淋", updatedAt: older)],
            tombstones: [tomb(deletedThere, .template, at: now)]
        )

        let res = canonicalWins(local: local, canonical: canonical)

        XCTAssertEqual(tombKeys(res.merged), ["\(deletedThere.uuidString)|template"],
                       "規則 3：不聯集，本機那筆標記消失")
        XCTAssertTrue(res.merged.rewards.contains { $0.id == deletedHere },
                      "這台刪掉的實體從 canonical 重建")
        XCTAssertTrue(res.deactivateRewardIds.isEmpty, "重建回來的獎勵不可以又被停用")
    }

    /// 回歸鎖：預設模式仍然聯集兩邊的標記，而且本機獨有的標記算成「要推回去」。
    func testStandardMergeStillUnionsTombstonesAndReportsLocalOnlyContent() {
        let deletedHere = UUID(), deletedThere = UUID()
        let local = makeSnap(rewards: [], tombstones: [tomb(deletedHere, .reward, at: now)])
        let remote = makeSnap(
            rewards: [reward(deletedHere, "冰淇淋", updatedAt: older)],
            tombstones: [tomb(deletedThere, .template, at: now)]
        )

        let res = SnapshotMergeService.merge(local: local, remote: remote)

        XCTAssertEqual(tombKeys(res.merged),
                       ["\(deletedHere.uuidString)|reward", "\(deletedThere.uuidString)|template"])
        XCTAssertFalse(res.merged.rewards.contains { $0.id == deletedHere },
                       "標記照常殺掉遠端那個獎勵（本機沒有這一列，所以停用集合是空的）")
        XCTAssertTrue(res.hasLocalOnlyContent, "本機獨有的標記要推回去")
    }

    // MARK: - 規則 4：小孩不在自動移除範圍（§6.3、F16）

    func testCanonicalWinsNeverSentencesAChild() {
        let stays = UUID(), onlyHere = UUID()
        let local = makeSnap(children: [
            child(stays, "哥哥", updatedAt: older),
            child(onlyHere, "小寶", updatedAt: newer),
        ])
        let canonical = makeSnap(children: [child(stays, "哥哥", updatedAt: older)])

        let res = canonicalWins(local: local, canonical: canonical)

        XCTAssertTrue(res.deleteProfileIds.isEmpty, "F16：deleteProfileIds 是字面常數空集合")
        XCTAssertEqual(Set(res.merged.children.compactMap(\.id)), [stays, onlyHere],
                       "§6.3：只在這台的小孩留著，不送出、也不移除")
    }

    /// §6.3：只存在這台的小孩，整棵子樹都不碰——指派不停用、成長紀錄不刪、
    /// 約定與兌換不刪（挖空他的歷史等於部分刪除）。
    func testLocalOnlyChildKeepsHisWholeSubtree() {
        let kid = UUID(), other = UUID()
        let aid = UUID(), gid = UUID(), rid = UUID(), pid = UUID(), bid = UUID()
        let tid = UUID()
        let local = makeSnap(
            templates: [template(tid, "刷牙", updatedAt: older)],
            children: [
                child(other, "哥哥", updatedAt: older),
                child(kid, "小寶", updatedAt: newer,
                      assignments: [assignment(aid, templateId: tid, title: "刷牙", updatedAt: newer)],
                      growth: [growth(gid, height: 98, updatedAt: newer)]),
            ],
            redemptions: [redemption(rid, childId: kid, updatedAt: newer)],
            achievements: [achievement(bid, childId: kid)],
            penalties: [penalty(pid, childId: kid, updatedAt: newer)]
        )
        let canonical = makeSnap(
            templates: [template(tid, "刷牙", updatedAt: older)],
            children: [child(other, "哥哥", updatedAt: older)]
        )

        let res = canonicalWins(local: local, canonical: canonical)

        XCTAssertTrue(res.deactivateAssignmentIds.isEmpty, "他的指派不停用")
        XCTAssertTrue(res.deleteGrowthRecordIds.isEmpty, "他的成長紀錄不刪")
        XCTAssertTrue(res.deleteRedemptionIds.isEmpty, "他的兌換不刪")
        XCTAssertTrue(res.deletePenaltyIds.isEmpty, "他的約定不刪")
        let merged = res.merged.children.first { $0.id == kid }
        XCTAssertEqual(merged?.assignments.compactMap(\.id), [aid])
        XCTAssertEqual(merged?.growthRecords?.map(\.id), [gid])
        XCTAssertEqual(res.merged.redemptions?.map(\.id), [rid])
        XCTAssertEqual(res.merged.penalties?.map(\.id), [pid])
        XCTAssertEqual(res.merged.achievements?.map(\.id), [bid])
    }

    /// 兩邊都有的小孩：整筆取 canonical——星星群組跟著 canonical，本機多出來的
    /// 指派停用、成長紀錄硬刪。
    func testSharedChildTakesCanonicalStarsAndRetiresLocalOnlyRows() {
        let kid = UUID(), tid = UUID()
        let keptAssignment = UUID(), localAssignment = UUID()
        let keptGrowth = UUID(), localGrowth = UUID()
        let local = makeSnap(
            templates: [template(tid, "刷牙", updatedAt: older)],
            children: [child(kid, "哥哥", stars: 42, total: 80, updatedAt: newer, starsUpdatedAt: newer,
                             assignments: [
                                assignment(keptAssignment, templateId: tid, title: "刷牙", updatedAt: older),
                                assignment(localAssignment, templateId: tid, title: "收玩具", updatedAt: newer),
                             ],
                             growth: [growth(keptGrowth, height: 120, updatedAt: older),
                                      growth(localGrowth, height: 121, updatedAt: newer)])]
        )
        let canonical = makeSnap(
            templates: [template(tid, "刷牙", updatedAt: older)],
            children: [child(kid, "哥哥", stars: 37, total: 75, updatedAt: older, starsUpdatedAt: older,
                             assignments: [assignment(keptAssignment, templateId: tid, title: "刷牙", updatedAt: older)],
                             growth: [growth(keptGrowth, height: 120, updatedAt: older)])]
        )

        let res = canonicalWins(local: local, canonical: canonical)

        let merged = res.merged.children.first { $0.id == kid }
        XCTAssertEqual(merged?.currentStars, 37, "星星退回 canonical（§6.2 第 3 步）")
        XCTAssertEqual(merged?.totalStarsEarned, 75)
        XCTAssertEqual(merged?.starsUpdatedAt, older, "星星的 clock 也跟著 canonical")
        XCTAssertEqual(merged?.assignments.compactMap(\.id), [keptAssignment])
        XCTAssertEqual(res.deactivateAssignmentIds, [localAssignment])
        XCTAssertEqual(res.deleteGrowthRecordIds, [localGrowth])
        XCTAssertTrue(res.deleteProfileIds.isEmpty)
    }

    // MARK: - 只有這台有的共用實體：停用或硬刪

    func testLocalOnlyCatalogEntitiesAreRetiredOrDeleted() {
        let kid = UUID()
        let keptTemplate = UUID(), localTemplate = UUID()
        let keptReward = UUID(), localReward = UUID()
        let keptLevel = UUID(), localLevel = UUID()
        let keptRedemption = UUID(), localRedemption = UUID()
        let keptPenalty = UUID(), localPenalty = UUID()
        let local = makeSnap(
            levels: [level(keptLevel, "小種子"), level(localLevel, "小樹", order: 1)],
            templates: [template(keptTemplate, "刷牙", updatedAt: older),
                        template(localTemplate, "收玩具", updatedAt: newer)],
            rewards: [reward(keptReward, "公園", updatedAt: older),
                      reward(localReward, "冰淇淋", updatedAt: newer)],
            children: [child(kid, "哥哥", updatedAt: older)],
            redemptions: [redemption(keptRedemption, childId: kid, updatedAt: older),
                          redemption(localRedemption, childId: kid, updatedAt: newer)],
            penalties: [penalty(keptPenalty, childId: kid, updatedAt: older),
                        penalty(localPenalty, childId: kid, updatedAt: newer)]
        )
        let canonical = makeSnap(
            levels: [level(keptLevel, "小種子")],
            templates: [template(keptTemplate, "刷牙", updatedAt: older)],
            rewards: [reward(keptReward, "公園", updatedAt: older)],
            children: [child(kid, "哥哥", updatedAt: older)],
            redemptions: [redemption(keptRedemption, childId: kid, updatedAt: older)],
            penalties: [penalty(keptPenalty, childId: kid, updatedAt: older)]
        )

        let res = canonicalWins(local: local, canonical: canonical)

        XCTAssertEqual(res.deactivateTemplateIds, [localTemplate])
        XCTAssertEqual(res.deactivateRewardIds, [localReward])
        XCTAssertEqual(res.deleteLevelIds, [localLevel])
        XCTAssertEqual(res.deleteRedemptionIds, [localRedemption])
        XCTAssertEqual(res.deletePenaltyIds, [localPenalty])
        XCTAssertEqual(res.merged.taskTemplates.compactMap(\.id), [keptTemplate])
        XCTAssertEqual(res.merged.rewards.compactMap(\.id), [keptReward])
        XCTAssertEqual(res.merged.redemptions?.map(\.id), [keptRedemption])
    }

    // MARK: - hasLocalOnlyContent 恆為 false

    func testCanonicalWinsNeverAsksTheCallerToUpload() {
        let kid = UUID()
        let local = makeSnap(
            templates: [template(UUID(), "收玩具", updatedAt: newer)],
            children: [child(kid, "小寶", updatedAt: newer)],
            tombstones: [tomb(UUID(), .reward, at: now)],
            instances: [inst(UUID(), assignment: UUID(), "submitted", submittedAt: newer, updatedAt: newer)],
            penaltyCapEnabled: true, penaltyCap: 3, penaltySettingsUpdatedAt: newer,
            travelShareURL: "https://www.icloud.com/share/local",
            travelShareUpdatedAt: newer, travelShareGeneration: 9,
            travelOwnerRecordName: "_local_owner"
        )
        let canonical = makeSnap()

        let res = canonicalWins(local: local, canonical: canonical)

        XCTAssertFalse(res.hasLocalOnlyContent,
                       "本機向 canonical 投降，沒有任何東西要推上去（否則等於把剛捨棄的修改又送出去）")
    }

    // MARK: - 家庭層級的欄位一律取 canonical

    func testFamilyScalarsComeFromCanonical() {
        let local = makeSnap(
            familyName: "本機改過的名字",
            penaltyCapEnabled: true, penaltyCap: 9, penaltySettingsUpdatedAt: newer,
            travelShareURL: "https://www.icloud.com/share/local",
            travelShareUpdatedAt: newer, travelShareGeneration: 9,
            travelOwnerRecordName: "_local_owner"
        )
        let canonical = makeSnap(
            familyName: "家庭資料的名字",
            penaltyCapEnabled: false, penaltyCap: 2, penaltySettingsUpdatedAt: older,
            travelShareURL: "https://www.icloud.com/share/canonical",
            travelShareUpdatedAt: older, travelShareGeneration: 1,
            travelOwnerRecordName: "_creator"
        )

        let res = canonicalWins(local: local, canonical: canonical)

        XCTAssertEqual(res.merged.familyName, "家庭資料的名字")
        XCTAssertEqual(res.merged.penaltyCapEnabled, false)
        XCTAssertEqual(res.merged.penaltyCap, 2)
        XCTAssertEqual(res.merged.penaltySettingsUpdatedAt, older)
        XCTAssertEqual(res.merged.travelShareURL, "https://www.icloud.com/share/canonical")
        XCTAssertEqual(res.merged.travelShareGeneration, 1)
        XCTAssertEqual(res.merged.travelOwnerRecordName, "_creator")
    }

    // MARK: - .standard 的回歸鎖

    /// `deleteRedemptionIds` 是 5b 新增的欄位：只有 canonicalWins 會填。
    /// 標準模式沒有兌換的 tombstone kind，永遠算不出輸家。
    func testStandardModeNeverFillsDeleteRedemptionIds() {
        let kid = UUID(), localRedemption = UUID(), sharedRedemption = UUID()
        let local = makeSnap(
            children: [child(kid, "哥哥", updatedAt: older)],
            redemptions: [redemption(sharedRedemption, childId: kid, updatedAt: older),
                          redemption(localRedemption, childId: kid, updatedAt: newer)]
        )
        let remote = makeSnap(
            children: [child(kid, "哥哥", updatedAt: older)],
            redemptions: [redemption(sharedRedemption, childId: kid, updatedAt: older)]
        )

        let res = SnapshotMergeService.merge(local: local, remote: remote)

        XCTAssertTrue(res.deleteRedemptionIds.isEmpty, "標準模式恆為空集合")
        XCTAssertEqual(Set((res.merged.redemptions ?? []).map(\.id)), [sharedRedemption, localRedemption],
                       "標準模式照舊保留本機獨有的兌換")
        XCTAssertTrue(res.hasLocalOnlyContent)
    }

    /// 不帶 `mode` 的呼叫（所有既有呼叫點）＝ `.standard`。
    func testOmittingTheModeIsStandard() {
        let kid = UUID(), tid = UUID()
        let local = makeSnap(templates: [template(tid, "本機新標題", updatedAt: newer)],
                             children: [child(kid, "哥哥", stars: 42, updatedAt: newer)],
                             tombstones: [tomb(UUID(), .reward, at: now)])
        let remote = makeSnap(templates: [template(tid, "遠端舊標題", updatedAt: older)],
                              children: [child(kid, "哥哥", stars: 37, updatedAt: older)])

        let implicit = SnapshotMergeService.merge(local: local, remote: remote)
        let explicitStandard = SnapshotMergeService.merge(local: local, remote: remote, mode: .standard)

        XCTAssertEqual(implicit.merged.taskTemplates.map(\.title),
                       explicitStandard.merged.taskTemplates.map(\.title))
        XCTAssertEqual(implicit.merged.taskTemplates.first?.title, "本機新標題", "1.16 的仲裁沒有變")
        XCTAssertEqual(implicit.merged.children.first?.currentStars, 42)
        XCTAssertEqual(implicit.hasLocalOnlyContent, explicitStandard.hasLocalOnlyContent)
        XCTAssertEqual(tombKeys(implicit.merged), tombKeys(explicitStandard.merged))
    }

    // MARK: - applyCanonicalWins（in-memory store）

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        return try ModelContainer(for: schema,
                                  configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }

    private struct Home {
        let family: Family
        let shared: UserProfile      // 兩邊都有的小孩
        let onlyHere: UserProfile    // 只存在這台的小孩（§6.3）
        let diary: DiaryEntry
        let sharedTemplate: TaskTemplate
        let sharedAssignment: TaskAssignment
        let rolledBack: TaskInstance   // canonical 也有 → 狀態退回
        let localOnlyInstance: TaskInstance
        let localOnlyReward: Reward
        let localOnlyRedemption: RewardRedemption
        let deletedHereRewardId: UUID  // 這台刪掉、canonical 還活著的獎勵
    }

    private func makeHome(in context: ModelContext) throws -> Home {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let shared = UserProfile(family: family, name: "哥哥", role: .child, avatarName: "figure.child")
        let onlyHere = UserProfile(family: family, name: "小寶", role: .child, avatarName: "figure.child")
        for p in [shared, onlyHere] { context.insert(p) }
        shared.updatedAt = older
        shared.currentStars = 42
        shared.totalStarsEarned = 80
        shared.starsUpdatedAt = newer
        onlyHere.updatedAt = newer

        let diary = DiaryEntry(child: onlyHere, text: "今天去公園", audioData: Data([1, 2, 3]), audioDuration: 3)
        context.insert(diary)

        let sharedTemplate = TaskTemplate(family: family, title: "刷牙", iconName: "circle",
                                          category: .hygiene, difficulty: .easy)
        context.insert(sharedTemplate)
        sharedTemplate.updatedAt = older
        let sharedAssignment = TaskAssignment(template: sharedTemplate, assignedTo: shared, recurrenceRule: .daily)
        context.insert(sharedAssignment)
        sharedAssignment.updatedAt = older

        // 單向期間這台把昨天的任務審核通過了；canonical 上它還停在「已送出」。
        let rolledBack = TaskInstance(assignment: sharedAssignment, date: now.startOfDay.addingTimeInterval(-86_400))
        context.insert(rolledBack)
        rolledBack.status = .approved
        rolledBack.pointsAwarded = 5
        rolledBack.submittedAt = older
        rolledBack.reviewedAt = newer
        rolledBack.updatedAt = newer

        // 單向期間這台自己產生、canonical 沒有的實例（已推進狀態）。
        let localOnlyInstance = TaskInstance(assignment: sharedAssignment,
                                             date: now.startOfDay.addingTimeInterval(-172_800))
        context.insert(localOnlyInstance)
        localOnlyInstance.status = .submitted
        localOnlyInstance.submittedAt = newer
        localOnlyInstance.updatedAt = newer

        // 單向期間這台新增的獎勵，以及用它換的兌換紀錄。
        let localOnlyReward = Reward(family: family, title: "冰淇淋", iconName: "gift", cost: 10, tier: .small)
        context.insert(localOnlyReward)
        localOnlyReward.updatedAt = newer
        let localOnlyRedemption = RewardRedemption(reward: localOnlyReward, redeemedBy: shared)
        context.insert(localOnlyRedemption)
        localOnlyRedemption.requestedAt = older
        localOnlyRedemption.updatedAt = newer

        // 單向期間這台刪掉的獎勵：本機只剩標記，canonical 上還活著。
        let deletedHereRewardId = UUID()
        family.appendTombstone(id: deletedHereRewardId, kind: .reward, deletedAt: now)

        try context.save()
        return Home(family: family, shared: shared, onlyHere: onlyHere, diary: diary,
                    sharedTemplate: sharedTemplate, sharedAssignment: sharedAssignment,
                    rolledBack: rolledBack, localOnlyInstance: localOnlyInstance,
                    localOnlyReward: localOnlyReward, localOnlyRedemption: localOnlyRedemption,
                    deletedHereRewardId: deletedHereRewardId)
    }

    /// 建立者那邊的 canonical：沒有小寶、沒有本機新增的獎勵與兌換，
    /// 被這台審核過的實例還停在「已送出」，而且這台刪掉的獎勵還活著。
    private func canonicalSnapshot(for home: Home) throws -> FamilySnapshotData {
        let localExport = FamilySnapshotData(from: home.family,
                                             profiles: home.family.profiles ?? [],
                                             hiddenChildIds: [])
        let sharedChild = try XCTUnwrap(localExport.children.first { $0.id == home.shared.id })
        let canonicalChild = child(
            home.shared.id, "哥哥", stars: 37, total: 75, updatedAt: older, starsUpdatedAt: older,
            assignments: sharedChild.assignments,
            growth: nil
        )
        return makeSnap(
            templates: localExport.taskTemplates.filter { $0.id == home.sharedTemplate.id },
            rewards: [reward(home.deletedHereRewardId, "公園野餐", updatedAt: older)],
            children: [canonicalChild],
            tombstones: [],
            instances: [inst(home.rolledBack.id, assignment: home.sharedAssignment.id, "submitted",
                             submittedAt: older, updatedAt: older)],
            redemptions: []
        )
    }

    func testApplyCanonicalWinsAlignsTheStoreWithoutLosingLocalHistory() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        let rolledBackId = home.rolledBack.id
        let localOnlyInstanceId = home.localOnlyInstance.id
        let canonical = try canonicalSnapshot(for: home)

        try SnapshotMergeService.applyCanonicalWins(canonical, to: home.family,
                                                    context: context, pendingDefaults: defaults)

        let instances = try context.fetch(FetchDescriptor<TaskInstance>())
        let rolledBack = try XCTUnwrap(instances.first { $0.id == rolledBackId })
        XCTAssertEqual(rolledBack.status, .submitted, "規則 2：審核結果退回 canonical")
        XCTAssertEqual(rolledBack.pointsAwarded, 0)
        XCTAssertNil(rolledBack.reviewedAt)
        XCTAssertTrue(instances.contains { $0.id == localOnlyInstanceId },
                      "規則 1：只有這台有的實例不刪")

        // 規則 3：本機標記消失，被這台刪掉的獎勵從 canonical 重建。
        XCTAssertTrue(home.family.tombstones.isEmpty, "本機標記整組換成 canonical 的（這裡是空的）")
        let rewards = try context.fetch(FetchDescriptor<Reward>())
        let rebuilt = try XCTUnwrap(rewards.first { $0.id == home.deletedHereRewardId })
        XCTAssertTrue(rebuilt.isActive)
        XCTAssertEqual(rebuilt.title, "公園野餐")
        XCTAssertFalse(home.localOnlyReward.isActive, "單向期間新增的獎勵改成停用")

        // §6.2：兌換硬刪（5b 新增的 deleteRedemptionIds）。
        XCTAssertTrue(try context.fetch(FetchDescriptor<RewardRedemption>()).isEmpty,
                      "只有這台有的兌換被刪掉")

        // 規則 4／F16：小孩一個都沒掉，日記還在。
        let children = try context.fetch(FetchDescriptor<UserProfile>()).filter { $0.role == .child }
        XCTAssertEqual(Set(children.map(\.id)), [home.shared.id, home.onlyHere.id])
        XCTAssertEqual(try context.fetch(FetchDescriptor<DiaryEntry>()).count, 1, "只在這台的小孩的日記還在")
        XCTAssertEqual(home.shared.currentStars, 37, "星星退回 canonical")
        XCTAssertEqual(home.shared.totalStarsEarned, 75)
    }

    /// 等家長決定刪除的小孩（`PendingChildDeletions`）：canonicalWins 不寫這份清單，
    /// 也不可以因為他被 park 就在 `apply` 裡多建一列同名的小孩。
    func testApplyCanonicalWinsLeavesPendingChildDeletionsAloneAndCreatesNoDuplicate() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let home = try makeHome(in: context)
        PendingChildDeletions.replace(with: [home.shared.id], in: defaults)

        // canonical 上這個小孩還在（其他裝置保留了他）。
        try SnapshotMergeService.applyCanonicalWins(try canonicalSnapshot(for: home), to: home.family,
                                                    context: context, pendingDefaults: defaults)

        let children = try context.fetch(FetchDescriptor<UserProfile>()).filter { $0.role == .child }
        XCTAssertEqual(children.count, 2, "不可以多出一列重複的小孩")
        XCTAssertEqual(PendingChildDeletions.ids(in: defaults), [home.shared.id],
                       "canonicalWins 不碰待決定清單（那是 mergeRemote 的工作）")
    }
}
