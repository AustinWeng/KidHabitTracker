import XCTest
@testable import KidHabitTracker

/// 1.17 第 6b 個 PR：(h) 刪除偵測的純函式（規格 §3.2 步驟 4(h)、§5.1；SYNC_PR6B_DESIGN.md §3、§9）。
///
/// 全部是純值運算：沒有 gateway、沒有 SwiftData、沒有檔案。
///
/// | 規則 | 這裡的測試 |
/// |---|---|
/// | (A) 真的會殺掉 preRound 裡的實體：七種 kind、整秒、標記贏平手（同 `killingTombstone`） | `testEveryKindIsNewOnlyWhenTheTombstoneWouldKillThePreRoundEntity` |
/// | (A) 找不到實體（已退休／已刪／parked）→ 不是新刪除 | `testTombstoneForAnEntityAbsentFromThePreRoundIsNotNew` |
/// | (A) 小孩用 childActivityClock，含這台的日記時鐘（漏傳＝假橫幅） | `testChildClockIncludesThisDevicesDiaryActivity`、`testChildClockIncludesSubmissionsGrowthAndRedemptions` |
/// | 偵測器與合併對七種 kind 的判死一致 | `testDetectorAndMergeAgreeOnEveryKind` |
/// | (B) journal ∪ 記錄上的紀錄 ∪ 延遲清單以精確鍵（整秒）擋 | `testAlreadyJournaledLoggedOrHeldKeysAreNotNew` |
/// | (B) DecidedDeletions 以 (id, kind) 配對、5 分鐘容許（P3 快錶爬升） | `testDecidedDeletionWithinTheToleranceWindowIsNotNew`、`testASecondDeletionAfterTheToleranceWindowIsNew`、`testDecisionCarriedOnTheRecordIsHonoured` |
/// | 多位成員帶同一筆標記 → 一筆、取最新 | `testTheSameTombstoneFromSeveralMembersYieldsOneDetectionWithTheNewestTime` |
/// | 摘要：標題、成員、整秒的 deletedAt | `testLogEntryCarriesTitleMemberAndAWholeSecondDeletedAt` |
/// | 1.17.2 L4 後半：preRound ∪ canonical、時鐘取本機／canonical／合併鏈成員三者最大值、標題優先本機、日記只算本機 | `testCanonicalEditedAfterTheTombstoneIsNotANewDeletion`、`testEntityOnlyOnCanonicalThatTheTombstoneKillsIsANewDeletion`、`testAnotherMembersNewerCopyKeepsTheEntityAndTitlesPreferTheLocalCopy`、`testChildDiaryClockCountsOnlyOnThePreRoundCopy`、`testLegacySignatureForwardsWithoutCanonicalOrMembers`、`testEntityThisDeviceAlreadyDeletedIsNotAMembersNewDeletion` |
final class CreatorDeletionDetectorTests: XCTestCase {

    private let m1 = "_m1"
    private let m2 = "_m2"
    /// 整秒起算：線上格式是 ISO8601，只到秒。
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let detector = CreatorDeletionDetector()

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func id(_ seed: String) -> UUID {
        let bytes = Array(seed.utf8.prefix(16)) + Array(repeating: UInt8(0), count: 16)
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    // MARK: - 建構工具

    private var childId: UUID { id("child") }
    private var assignmentId: UUID { id("assignment") }
    private var growthId: UUID { id("growth") }
    private var templateId: UUID { id("template") }
    private var rewardId: UUID { id("reward") }
    private var levelId: UUID { id("level") }
    private var penaltyId: UUID { id("penalty") }

    /// 每種 kind 一個實體、時鐘都是 `clock`。
    private func preRound(clock: Date,
                          childClock: Date? = nil,
                          instances: [FamilySnapshotData.InstanceSnap]? = nil,
                          redemptions: [FamilySnapshotData.RedemptionSnap]? = nil,
                          tombstones: [FamilySnapshotData.TombstoneSnap]? = nil,
                          includeTemplate: Bool = true) -> FamilySnapshotData {
        let child = FamilySnapshotData.ChildSnap(
            id: childId, name: "小倢", avatarName: "bear",
            currentStars: 3, totalStarsEarned: 5, currentStreak: 1, longestStreak: 2,
            assignments: [FamilySnapshotData.AssignmentSnap(id: assignmentId, templateId: templateId,
                                                            templateTitle: "刷牙", recurrenceRule: "daily",
                                                            isActive: true, updatedAt: clock)],
            updatedAt: childClock ?? clock, streakUpdatedAt: nil, starsUpdatedAt: nil,
            lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
            bonusHistory: nil, birthDate: nil, gender: nil,
            growthRecords: [FamilySnapshotData.GrowthSnap(id: growthId, date: at(-86_400), heightCm: 120,
                                                          weightKg: 22, note: nil, updatedAt: clock)])
        return FamilySnapshotData(
            version: 4, exportedAt: t0, familyName: "測試家庭",
            levelDefinitions: [FamilySnapshotData.LevelSnap(id: levelId, order: 1, name: "小種子",
                                                            requiredStars: 0, iconName: "leaf", updatedAt: clock)],
            taskTemplates: includeTemplate
                ? [FamilySnapshotData.TemplateSnap(id: templateId, title: "刷牙", taskDescription: nil,
                                                   iconName: "tooth", category: "hygiene", difficulty: "easy",
                                                   pointValue: 1, requiresProof: false, sortOrder: 0, updatedAt: clock)]
                : [],
            rewards: [FamilySnapshotData.RewardSnap(id: rewardId, title: "看卡通", iconName: "tv", cost: 5,
                                                    tier: "small", rewardDescription: nil, sortOrder: 0, updatedAt: clock)],
            children: [child],
            tombstones: tombstones, instances: instances, redemptions: redemptions, achievements: nil,
            penalties: [FamilySnapshotData.PenaltySnap(id: penaltyId, childId: childId, reason: "晚睡", stars: 2,
                                                       redeemedStars: 0, makeupInstanceId: nil, makeupTitle: nil,
                                                       status: "active", createdAt: at(-3_600), updatedAt: clock)],
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil, travelOwnerRecordName: nil)
    }

    private func entityId(of kind: Tombstone.Kind) -> UUID {
        switch kind {
        case .template: return templateId
        case .reward: return rewardId
        case .profile: return childId
        case .assignment: return assignmentId
        case .level: return levelId
        case .growth: return growthId
        case .penalty: return penaltyId
        }
    }

    private func candidate(_ kind: Tombstone.Kind, deletedAt: Date, member: String? = nil) -> CandidateTombstone {
        CandidateTombstone(id: entityId(of: kind), kind: kind.rawValue, deletedAt: deletedAt, memberId: member ?? m1)
    }

    private func detect(_ candidates: [CandidateTombstone],
                        in snapshot: FamilySnapshotData,
                        known: KnownDeletions = KnownDeletions(),
                        localActivity: [UUID: Date] = [:]) -> [DetectedDeletion] {
        detector.newDeletions(from: candidates, preRound: snapshot, known: known,
                              localActivity: localActivity, now: t0)
    }

    private let allKinds: [Tombstone.Kind] = [.template, .reward, .profile, .assignment, .level, .growth, .penalty]

    // MARK: - (A) 真的會殺掉本輪前的實體

    /// 七種 kind：標記晚於實體時鐘 → 新刪除；早於 → 不是；**同一秒 → 是**（整秒比較、標記贏平手，
    /// 和 `SnapshotMergeService.killingTombstone` 同一條規則）；帶毫秒的標記只比整秒。
    func testEveryKindIsNewOnlyWhenTheTombstoneWouldKillThePreRoundEntity() {
        let snapshot = preRound(clock: t0)
        for kind in allKinds {
            XCTAssertEqual(detect([candidate(kind, deletedAt: at(10))], in: snapshot).count, 1, "\(kind)：標記較新 → 新刪除")
            XCTAssertEqual(detect([candidate(kind, deletedAt: at(-10))], in: snapshot).count, 0, "\(kind)：實體較新 → 不是")
            XCTAssertEqual(detect([candidate(kind, deletedAt: t0)], in: snapshot).count, 1, "\(kind)：同一秒標記贏")
            XCTAssertEqual(detect([candidate(kind, deletedAt: at(0.4))], in: snapshot).count, 1,
                           "\(kind)：整秒相同（毫秒不算）→ 標記贏")
            XCTAssertEqual(detect([candidate(kind, deletedAt: at(-0.4))], in: snapshot).count, 0,
                           "\(kind)：向下取整後早一秒 → 實體較新（和 killingTombstone 同一個取整方向）")
            let detected = try? XCTUnwrap(detect([candidate(kind, deletedAt: at(10))], in: snapshot).first)
            XCTAssertEqual(detected?.entityClock, t0, "\(kind)：實體時鐘從 preRound 取")
            XCTAssertEqual(detected?.kind, kind.rawValue)
            XCTAssertEqual(detected?.id, entityId(of: kind))
        }
    }

    /// 實體不在 preRound（已退休的模板不匯出、已 park 的小孩被 hiddenChildIds 排除、已經刪掉）→ 沒有東西可失去。
    /// 1.17.1 第二輪 M14：本機 store 是空的而 canonical 有內容 → 這一輪只讀不發布；兩邊都空、或本機有內容 → 照常。
    func testReadOnlyFirstRoundOnlyWhenTheLocalStoreIsEmptyAndCanonicalIsNot() {
        let empty = FamilySnapshotData.tombstonesOnly([], exportedAt: t0)
        let populated = preRound(clock: t0)
        XCTAssertTrue(CreatorDeletionDetector.readOnlyFirstRound(preRound: empty, canonical: populated))
        XCTAssertFalse(CreatorDeletionDetector.readOnlyFirstRound(preRound: populated, canonical: populated))
        XCTAssertFalse(CreatorDeletionDetector.readOnlyFirstRound(preRound: empty, canonical: empty), "新家庭：沒有東西會被誤刪")
        XCTAssertFalse(CreatorDeletionDetector.readOnlyFirstRound(preRound: populated, canonical: empty))
    }

    func testTombstoneForAnEntityAbsentFromThePreRoundIsNotNew() {
        let snapshot = preRound(clock: t0, includeTemplate: false)
        XCTAssertTrue(detect([candidate(.template, deletedAt: at(10))], in: snapshot).isEmpty)
        XCTAssertTrue(detect([CandidateTombstone(id: id("nobody"), kind: "profile", deletedAt: at(10), memberId: m1)],
                             in: snapshot).isEmpty)
        XCTAssertTrue(detect([CandidateTombstone(id: templateId, kind: "unknown-kind", deletedAt: at(10), memberId: m1)],
                             in: snapshot).isEmpty, "不認識的 kind 不記")
    }

    /// 小孩的時鐘含這台的日記（快照帶不到）：只有日記有活動的小孩，合併會留下他，偵測器也不能記成刪除。
    /// 負向對照：不傳 `localActivity` 就會被記成新刪除（＝假橫幅），證明這個輸入不是裝飾。
    func testChildClockIncludesThisDevicesDiaryActivity() {
        let snapshot = preRound(clock: at(-1_000))
        let tombstone = candidate(.profile, deletedAt: t0)
        XCTAssertTrue(detect([tombstone], in: snapshot, localActivity: [childId: at(100)]).isEmpty,
                      "日記比標記新 → 小孩活著 → 不是新刪除")
        XCTAssertEqual(detect([tombstone], in: snapshot, localActivity: [:]).count, 1, "負向對照：漏傳日記時鐘就誤記")
        XCTAssertEqual(detect([tombstone], in: snapshot, localActivity: [childId: at(-100)]).count, 1,
                       "日記也比標記舊 → 真的會被殺 → 新刪除")
    }

    /// 同合併規則 2：交任務／審核、成長紀錄、兌換都算小孩的活動；每天自動產生的 instance.updatedAt 不算。
    func testChildClockIncludesSubmissionsGrowthAndRedemptions() {
        let tombstone = candidate(.profile, deletedAt: t0)
        let submitted = preRound(clock: at(-1_000), instances: [
            FamilySnapshotData.InstanceSnap(id: id("inst"), assignmentId: assignmentId, date: at(-500), status: "submitted",
                                            pointsAwarded: 0, submittedAt: at(50), reviewedAt: nil, updatedAt: at(50))
        ])
        XCTAssertTrue(detect([tombstone], in: submitted).isEmpty, "交任務比標記新 → 活著")
        let onlyScheduler = preRound(clock: at(-1_000), instances: [
            FamilySnapshotData.InstanceSnap(id: id("inst"), assignmentId: assignmentId, date: at(-500), status: "pending",
                                            pointsAwarded: 0, submittedAt: nil, reviewedAt: nil, updatedAt: at(50))
        ])
        XCTAssertEqual(detect([tombstone], in: onlyScheduler).count, 1, "排程器自己寫的 instance.updatedAt 不算活動")
        let redeemed = preRound(clock: at(-1_000), redemptions: [
            FamilySnapshotData.RedemptionSnap(id: id("rdm"), childId: childId, rewardId: rewardId, rewardTitle: "看卡通",
                                              pointsSpent: 5, status: "approved", requestedAt: at(20), decidedAt: at(30),
                                              updatedAt: at(30))
        ])
        XCTAssertTrue(detect([tombstone], in: redeemed).isEmpty, "兌換比標記新 → 活著")
    }

    /// 七種 kind、殺得掉／殺不掉兩組、小孩另加「只有日記有活動」：偵測器非空 ⇔ 合併的對應 delete*／deactivate*
    /// 集合非空。偵測器如果和合併判死不一致，不是漏記（F3）就是假橫幅。
    func testDetectorAndMergeAgreeOnEveryKind() {
        func mergeKills(_ kind: Tombstone.Kind, deletedAt: Date, local: FamilySnapshotData,
                        localActivity: [UUID: Date]) -> Bool {
            let remote = FamilySnapshotData(
                version: 4, exportedAt: t0, familyName: "成員家庭",
                levelDefinitions: [], taskTemplates: [], rewards: [], children: [],
                tombstones: [FamilySnapshotData.TombstoneSnap(id: entityId(of: kind), kind: kind.rawValue, deletedAt: deletedAt)],
                instances: nil, redemptions: nil, achievements: nil, penalties: nil,
                penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
                travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil, travelOwnerRecordName: nil)
            let resolution = SnapshotMergeService.merge(local: local, remote: remote, localActivity: localActivity)
            switch kind {
            case .template: return !resolution.deactivateTemplateIds.isEmpty
            case .reward: return !resolution.deactivateRewardIds.isEmpty
            case .profile: return !resolution.deleteProfileIds.isEmpty
            case .assignment: return !resolution.deactivateAssignmentIds.isEmpty
            case .level: return !resolution.deleteLevelIds.isEmpty
            case .growth: return !resolution.deleteGrowthRecordIds.isEmpty
            case .penalty: return !resolution.deletePenaltyIds.isEmpty
            }
        }
        let local = preRound(clock: t0)
        for kind in allKinds {
            for deletedAt in [at(30), at(-30), t0] {
                let detected = !detect([candidate(kind, deletedAt: deletedAt)], in: local).isEmpty
                let killed = mergeKills(kind, deletedAt: deletedAt, local: local, localActivity: [:])
                XCTAssertEqual(detected, killed, "\(kind) @\(deletedAt.timeIntervalSince(t0))s：偵測器與合併要一致")
            }
        }
        // 小孩：只有日記有活動——兩邊都拿到日記時鐘就一致（都活著）；兩邊都沒拿到也一致（都判死）。
        let quiet = preRound(clock: at(-1_000))
        let diary: [UUID: Date] = [childId: at(100)]
        XCTAssertEqual(!detect([candidate(.profile, deletedAt: t0)], in: quiet, localActivity: diary).isEmpty,
                       mergeKills(.profile, deletedAt: t0, local: quiet, localActivity: diary))
        XCTAssertFalse(mergeKills(.profile, deletedAt: t0, local: quiet, localActivity: diary), "合併：日記讓他活著")
        XCTAssertEqual(!detect([candidate(.profile, deletedAt: t0)], in: quiet, localActivity: [:]).isEmpty,
                       mergeKills(.profile, deletedAt: t0, local: quiet, localActivity: [:]))
        XCTAssertTrue(mergeKills(.profile, deletedAt: t0, local: quiet, localActivity: [:]), "合併：沒有日記時鐘就判死")
    }

    // MARK: - (B) 沒有被知道過

    /// 精確鍵 (id, kind, 整秒)：journal（本機還沒發布的）、記錄上的紀錄（別台記過的）、延遲清單（本機 ∪ 記錄）
    /// 各擋一次；鍵的整秒要對得上，毫秒不同也算同一筆；不同秒就是另一筆。
    func testAlreadyJournaledLoggedOrHeldKeysAreNotNew() {
        let snapshot = preRound(clock: at(-100))
        let template = candidate(.template, deletedAt: at(10.3))
        let child = candidate(.profile, deletedAt: at(10))
        let entry = DeletionLogEntry(kind: "template", entityId: templateId.uuidString.lowercased(), deletedAt: at(10.9))

        XCTAssertTrue(detect([template], in: snapshot, known: KnownDeletions(journal: [entry])).isEmpty, "journal 擋")
        XCTAssertTrue(detect([template], in: snapshot, known: KnownDeletions(logged: [entry])).isEmpty, "記錄上的紀錄擋")
        let held = HeldTombstone(childId: childId, tombstoneAt: at(10.2), heldUntil: at(86_400))
        XCTAssertTrue(detect([child], in: snapshot, known: KnownDeletions(held: [held])).isEmpty, "延遲清單擋")
        XCTAssertEqual(detect([template, child], in: snapshot, known: KnownDeletions()).count, 2, "什麼都不知道 → 兩筆都新")
        XCTAssertEqual(detect([candidate(.template, deletedAt: at(11))], in: snapshot,
                              known: KnownDeletions(journal: [entry])).count, 1, "下一秒的標記是另一筆")
        XCTAssertEqual(detect([template], in: snapshot,
                              known: KnownDeletions(journal: [DeletionLogEntry(kind: "reward", entityId: templateId.uuidString,
                                                                               deletedAt: at(10))])).count, 1,
                       "kind 不同就不是同一筆")
    }

    /// DecidedDeletions：(id, kind) 配對，`deletedAt` 在「決定時的標記 ＋ 5 分鐘」內都算同一筆——
    /// 快錶成員每次重寫記錄，同一筆標記經 (e) 夾限後往上爬（P3）：爬 1、2、3、4 分鐘都只算一筆。
    func testDecidedDeletionWithinTheToleranceWindowIsNotNew() {
        let snapshot = preRound(clock: at(-100))   // 家長［保留］之後成員又重寫記錄：標記比實體新，(A) 為真
        let decided = DecidedDeletion(entityId: childId.uuidString, kind: "profile", deletedAt: t0,
                                      decision: .kept, decidedAt: at(5))
        for minutes in [0.0, 1, 2, 3, 4, 5] {
            let climbing = candidate(.profile, deletedAt: at(minutes * 60))
            XCTAssertTrue(detect([climbing], in: snapshot, known: KnownDeletions(decided: [decided])).isEmpty,
                          "爬升 \(minutes) 分鐘：仍是決定過的那一筆")
        }
        XCTAssertTrue(detect([candidate(.profile, deletedAt: at(-30))], in: snapshot,
                             known: KnownDeletions(decided: [decided])).isEmpty, "比決定時的標記早也算")
    }

    /// 超出容許窗（家長［保留］超過 5 分鐘後成員真的又刪了一次）→ 是新刪除；不同 kind／id 的決定不算。
    func testASecondDeletionAfterTheToleranceWindowIsNew() {
        let snapshot = preRound(clock: at(-100))
        let decided = DecidedDeletion(entityId: childId.uuidString, kind: "profile", deletedAt: t0,
                                      decision: .kept, decidedAt: at(5))
        XCTAssertEqual(detect([candidate(.profile, deletedAt: at(301))], in: snapshot,
                              known: KnownDeletions(decided: [decided])).count, 1, "5 分鐘又 1 秒 → 新刪除")
        let otherKind = DecidedDeletion(entityId: templateId.uuidString, kind: "reward", deletedAt: t0,
                                        decision: .kept, decidedAt: at(5))
        XCTAssertEqual(detect([candidate(.template, deletedAt: at(10))], in: snapshot,
                              known: KnownDeletions(decided: [otherKind])).count, 1, "別的 kind 的決定不算")
    }

    /// 別台建立者裝置做的決定跟著記錄來（`extDeletionLogJSON` 的 `decision`）：這台也視為已決定，含容許窗。
    func testDecisionCarriedOnTheRecordIsHonoured() {
        let snapshot = preRound(clock: at(-100))
        let logged = DeletionLogEntry(kind: "template", entityId: templateId.uuidString, deletedAt: t0,
                                      publishedAt: at(3), decision: DeletionDecision.restored.rawValue)
        XCTAssertTrue(detect([candidate(.template, deletedAt: at(120))], in: snapshot,
                             known: KnownDeletions(logged: [logged])).isEmpty, "記錄上 restored、2 分鐘內 → 不是新刪除")
        let undecided = DeletionLogEntry(kind: "template", entityId: templateId.uuidString, deletedAt: t0, publishedAt: at(3))
        XCTAssertEqual(detect([candidate(.template, deletedAt: at(120))], in: snapshot,
                              known: KnownDeletions(logged: [undecided])).count, 1,
                       "沒有決定的紀錄只擋精確鍵，不給容許窗")
    }

    // MARK: - 候選的合併與摘要

    /// 兩位成員都帶同一個 (id, kind)（一位從 canonical 繼承、一位真的刪）→ 一筆，取 `deletedAt` 最新那一筆與它的成員。
    func testTheSameTombstoneFromSeveralMembersYieldsOneDetectionWithTheNewestTime() {
        let snapshot = preRound(clock: t0)
        let older = candidate(.reward, deletedAt: at(10), member: m1)
        let newer = candidate(.reward, deletedAt: at(20), member: m2)
        let detected = detect([older, newer], in: snapshot)
        XCTAssertEqual(detected.count, 1)
        XCTAssertEqual(detected.first?.candidate, newer)
        XCTAssertEqual(detected.first?.byMemberId, m2)
        // 同時間：以 memberId 排序取決定性的那一位。
        let tie = detect([candidate(.reward, deletedAt: at(10), member: m2), candidate(.reward, deletedAt: at(10), member: m1)],
                         in: snapshot)
        XCTAssertEqual(tie.first?.byMemberId, m1)
        // 順序照第一次出現（＝疊合順序）。
        let ordered = detect([candidate(.level, deletedAt: at(10)), candidate(.reward, deletedAt: at(10)),
                              candidate(.level, deletedAt: at(30))], in: snapshot)
        XCTAssertEqual(ordered.map(\.kind), ["level", "reward"])
        XCTAssertEqual(ordered.first?.candidate.deletedAt, at(30))
    }

    /// 摘要：標題（實體標題／小孩名字）、成員 id、名單暱稱、`deletedAt` 取整秒（鍵穩定，設計 §4.3）。
    func testLogEntryCarriesTitleMemberAndAWholeSecondDeletedAt() throws {
        let snapshot = preRound(clock: t0)
        let detected = detect([candidate(.template, deletedAt: at(10.7)), candidate(.profile, deletedAt: at(10.7)),
                               candidate(.assignment, deletedAt: at(10.7)), candidate(.growth, deletedAt: at(10.7)),
                               candidate(.penalty, deletedAt: at(10.7)), candidate(.level, deletedAt: at(10.7)),
                               candidate(.reward, deletedAt: at(10.7))], in: snapshot)
        let byKind = Dictionary(uniqueKeysWithValues: detected.map { ($0.kind, $0) })
        XCTAssertEqual(byKind["template"]?.title, "刷牙")
        XCTAssertEqual(byKind["profile"]?.title, "小倢")
        XCTAssertEqual(byKind["assignment"]?.title, "刷牙｜小倢")
        XCTAssertEqual(byKind["growth"]?.title?.hasPrefix("小倢｜"), true)
        XCTAssertEqual(byKind["penalty"]?.title, "晚睡")
        XCTAssertEqual(byKind["level"]?.title, "小種子")
        XCTAssertEqual(byKind["reward"]?.title, "看卡通")

        let entry = try XCTUnwrap(byKind["template"]).logEntry(byLabel: "媽媽的 iPhone")
        XCTAssertEqual(entry.kind, "template")
        XCTAssertEqual(entry.entityId, templateId.uuidString)
        XCTAssertEqual(entry.deletedAt, at(10), "整秒")
        XCTAssertEqual(entry.title, "刷牙")
        XCTAssertEqual(entry.byMemberId, m1)
        XCTAssertEqual(entry.byLabel, "媽媽的 iPhone")
        XCTAssertNil(entry.decision)
        XCTAssertNil(entry.publishedAt, "publishedAt 由 planner 在寫出時填")
        XCTAssertEqual(entry.key, DeletionKey(byKind["template"]!.candidate), "摘要的鍵＝候選的鍵")
        XCTAssertTrue(byKind["profile"]!.isChild)
        XCTAssertFalse(byKind["template"]!.isChild)
    }

    // MARK: - §5.4 延遲（6b 後段）：已知集合的延遲清單也吃容許窗

    /// 延遲中的小孩，成員（快錶）重寫記錄讓同一筆標記爬升 3 分鐘 → 仍算同一筆（不再延遲一次、不多一筆摘要）；
    /// 超過 5 分鐘 → 新的刪除。
    func testHeldChildWithinTheToleranceWindowIsKnown() {
        let held = HeldTombstone(childId: childId, tombstoneAt: at(100), heldUntil: at(100 + 86_400))
        let known = KnownDeletions(held: [held])
        XCTAssertTrue(detect([candidate(.profile, deletedAt: at(100))], in: preRound(clock: t0), known: known).isEmpty)
        XCTAssertTrue(detect([candidate(.profile, deletedAt: at(280))], in: preRound(clock: t0), known: known).isEmpty, "爬升 3 分鐘")
        XCTAssertTrue(detect([candidate(.profile, deletedAt: at(400))], in: preRound(clock: t0), known: known).isEmpty, "剛好 5 分鐘")
        XCTAssertEqual(detect([candidate(.profile, deletedAt: at(401))], in: preRound(clock: t0), known: known).count, 1, "超過 5 分鐘：新的")
        XCTAssertEqual(detect([candidate(.template, deletedAt: at(100))], in: preRound(clock: t0), known: known).count, 1,
                       "延遲清單只擋小孩")
    }

    // MARK: - HeldDeletionPolicy（設計 §6.2）

    /// 小孩且時數 > 0 → held（tombstoneAt 取整秒、帶暱稱）；非小孩、時數 0 → immediate。
    /// 1.17.1 第二輪（M5）：heldUntil 改從**建立者偵測到的時間**起算——這支測試原本釘的是「從標記時間起算、
    /// 收到時已過期 → immediate」，T1 的 iPad 幾週後才開時延遲形同失效。
    func testSplitHoldsOnlyChildrenAndOnlyWhileTheHoldIsStillAhead() {
        let child = DetectedDeletion(candidate: candidate(.profile, deletedAt: at(-3_600.6)), title: "小倢",
                                     byMemberId: m1, entityClock: t0)
        let template = DetectedDeletion(candidate: candidate(.template, deletedAt: at(-3_600)), title: "刷牙",
                                        byMemberId: m1, entityClock: t0)
        let label: (String) -> String? = { $0 == self.m1 ? "媽媽的 iPhone" : nil }

        let split = HeldDeletionPolicy.split([child, template], hours: 24, now: t0, byLabel: label)
        XCTAssertEqual(split.immediate, [template], "非小孩立即")
        XCTAssertEqual(split.held.count, 1)
        let held = split.held[0]
        XCTAssertEqual(held.childId, childId)
        XCTAssertEqual(held.tombstoneAt, at(-3_601), "整秒")
        XCTAssertEqual(held.heldUntil, DeletionKey.wholeSecond(t0).addingTimeInterval(86_400),
                       "從偵測時間起算（M5），不是從標記時間")
        XCTAssertEqual(held.byMemberId, m1)
        XCTAssertEqual(held.byLabel, "媽媽的 iPhone")

        XCTAssertEqual(HeldDeletionPolicy.split([child, template], hours: 0, now: t0, byLabel: label).immediate, [child, template],
                       "時數 0：全部立即")
        XCTAssertTrue(HeldDeletionPolicy.split([child], hours: 0, now: t0, byLabel: label).held.isEmpty)
        // M5：標記 3 天前寫的（成員 iPad 幾天後才上傳）、時數 24 → 照樣延遲 24 小時，從現在起算；
        // tombstoneAt 仍是成員原始標記（摘要的鍵、決定配對靠它）。
        let stale = DetectedDeletion(candidate: candidate(.profile, deletedAt: at(-3 * 86_400)), title: "小倢",
                                     byMemberId: m1, entityClock: t0)
        let late = HeldDeletionPolicy.split([stale], hours: 24, now: t0, byLabel: label)
        XCTAssertTrue(late.immediate.isEmpty, "以前收到時已過期 → 立即硬刪；現在家長仍有完整 24 小時可以撤銷")
        XCTAssertEqual(late.held.first?.tombstoneAt, at(-3 * 86_400))
        XCTAssertEqual(late.held.first?.heldUntil, DeletionKey.wholeSecond(t0).addingTimeInterval(86_400))
        // 剛好 24 小時前的標記：一樣從現在起算。
        let edge = DetectedDeletion(candidate: candidate(.profile, deletedAt: at(-86_400)), title: "小倢",
                                    byMemberId: m1, entityClock: t0)
        XCTAssertEqual(HeldDeletionPolicy.split([edge], hours: 24, now: t0, byLabel: label).held.count, 1)
        // 標記在未來（快錶成員，已夾到 ≤ 記錄時間＋5 分鐘）：取較晚的那一個起算。
        let ahead = DetectedDeletion(candidate: candidate(.profile, deletedAt: at(240)), title: "小倢",
                                     byMemberId: m1, entityClock: t0)
        XCTAssertEqual(HeldDeletionPolicy.split([ahead], hours: 24, now: t0, byLabel: label).held.first?.heldUntil,
                       at(240 + 86_400))
        XCTAssertEqual(HeldDeletionPolicy.defaultHours, 24)
    }

    // MARK: - HeldTombstoneFilter：剝除（設計 §6.2、P3）

    /// 鏈裡的**成員**快照移除 (a) 延遲中小孩的 profile 標記、(b) 已決定（5 分鐘容許）的標記；canonical（第一折）
    /// 不動；其他標記與內容一字不改。
    func testStripRemovesHeldAndDecidedTombstonesFromMemberFoldsOnly() throws {
        let otherChild = id("other-child")
        let heldTombstone = FamilySnapshotData.TombstoneSnap(id: childId, kind: "profile", deletedAt: at(100))
        let decidedTombstone = FamilySnapshotData.TombstoneSnap(id: templateId, kind: "template", deletedAt: at(250))
        let laterTombstone = FamilySnapshotData.TombstoneSnap(id: templateId, kind: "template", deletedAt: at(401))
        let untouched = FamilySnapshotData.TombstoneSnap(id: otherChild, kind: "profile", deletedAt: at(100))
        let sameIdOtherKind = FamilySnapshotData.TombstoneSnap(id: childId, kind: "growth", deletedAt: at(100))
        let canonical = preRound(clock: t0, tombstones: [heldTombstone, decidedTombstone])
        let member = preRound(clock: t0, tombstones: [heldTombstone, decidedTombstone, laterTombstone, untouched, sameIdOtherKind])
        let decided = [DecidedDeletion(entityId: templateId.uuidString, kind: "template", deletedAt: at(100),
                                       decision: .kept, decidedAt: at(120))]

        let stripped = HeldTombstoneFilter.strip([canonical, member], heldChildIds: [childId], decided: decided)
        XCTAssertEqual(stripped.count, 2)
        XCTAssertEqual(stripped[0].tombstones?.count, 2, "canonical 那一折不動")
        let memberTombstones = try XCTUnwrap(stripped[1].tombstones)
        XCTAssertEqual(memberTombstones.map(\.id), [laterTombstone.id, untouched.id, sameIdOtherKind.id],
                       "延遲中的 profile 標記與 5 分鐘內的已決定標記被拿掉；超過容許窗的、別的小孩、同 id 別種類留著")
        XCTAssertEqual(memberTombstones[0].deletedAt, at(401))
        XCTAssertEqual(stripped[1].children.count, member.children.count, "內容不動")
        XCTAssertEqual(stripped[1].taskTemplates.count, member.taskTemplates.count)
        XCTAssertEqual(stripped[1].familyName, member.familyName)
        // 沒有東西要剝：原樣回傳。
        let same = HeldTombstoneFilter.strip([canonical, member], heldChildIds: [], decided: [])
        XCTAssertEqual(same[1].tombstones?.count, 5)
        // `canonicalFirst: false`：每一折都剝。
        let all = HeldTombstoneFilter.strip([canonical, member], canonicalFirst: false, heldChildIds: [childId], decided: decided)
        XCTAssertEqual(all[0].tombstones?.count, 0)
        XCTAssertTrue(HeldTombstoneFilter.shouldStrip(heldTombstone, heldChildIds: [childId], decided: []))
        XCTAssertFalse(HeldTombstoneFilter.shouldStrip(untouched, heldChildIds: [childId], decided: []))
        XCTAssertTrue(HeldTombstoneFilter.shouldStrip(decidedTombstone, heldChildIds: [], decided: decided))
        XCTAssertFalse(HeldTombstoneFilter.shouldStrip(laterTombstone, heldChildIds: [], decided: decided))
    }

    // MARK: - HeldTombstoneFilter：以記錄重建（設計 §6.3）

    func testReconcileFollowsTheRecordAndKeepsUnpublishedLocalEntries() throws {
        let fromRecord = HeldTombstone(childId: id("c-record"), tombstoneAt: at(0), heldUntil: at(86_400), byLabel: "媽媽")
        let both = HeldTombstone(childId: id("c-both"), tombstoneAt: at(0), heldUntil: at(90_000))
        var bothLocal = both
        bothLocal.heldUntil = at(80_000)
        let unpublished = HeldTombstone(childId: id("c-unpublished"), tombstoneAt: at(10), heldUntil: at(86_410))
        let staleLocal = HeldTombstone(childId: id("c-stale"), tombstoneAt: at(20), heldUntil: at(86_420))
        let revokedElsewhere = HeldTombstone(childId: id("c-revoked"), tombstoneAt: at(30), heldUntil: at(86_430))
        let decidedHere = HeldTombstone(childId: id("c-decided"), tombstoneAt: at(40), heldUntil: at(86_440))
        let due = HeldTombstone(childId: id("c-due"), tombstoneAt: at(-90_000), heldUntil: at(-3_600))
        let revokedLog = DeletionLogEntry(kind: "profile", entityId: revokedElsewhere.childId.uuidString, deletedAt: at(30),
                                          publishedAt: at(60), decision: DeletionDecision.revoked.rawValue)
        let keptDecision = DecidedDeletion(entityId: decidedHere.childId.uuidString, kind: "profile", deletedAt: at(40),
                                           decision: .kept, decidedAt: at(50))

        let result = HeldTombstoneFilter.reconcile(
            record: [fromRecord, both, decidedHere, due],
            recordUnknown: false,
            local: [bothLocal, unpublished, staleLocal, revokedElsewhere],
            unpublishedKeys: [DeletionKey(unpublished)],
            decisions: [keptDecision],
            logged: [revokedLog],
            now: t0)

        XCTAssertEqual(result.held.map(\.childId), [fromRecord.childId, both.childId, due.childId, unpublished.childId])
        XCTAssertEqual(result.held[0].byLabel, "媽媽", "記錄上有、本機沒有 → 加進本機")
        XCTAssertEqual(result.held[1].heldUntil, at(80_000), "兩邊都有 → 取較早的到期時間")
        XCTAssertEqual(result.due.map(\.childId), [due.childId], "到期的分出來")
        XCTAssertEqual(result.remaining.map(\.childId), [fromRecord.childId, both.childId, unpublished.childId])
        XCTAssertFalse(result.held.contains { $0.childId == staleLocal.childId }, "本機有、記錄與 journal 都沒有 → 別台處理過了 → 丟")
        XCTAssertFalse(result.held.contains { $0.childId == decidedHere.childId }, "本機已決定（保留）→ 記錄上的也擋掉")
        XCTAssertFalse(result.held.contains { $0.childId == revokedElsewhere.childId })
        XCTAssertEqual(result.newDecisions, [DecidedDeletion(revokedLog)!], "別台撤銷的補進本機 decisions")

        // 記錄解不開：以本機為準、不補決定、不因為記錄沒有就丟。
        let unknown = HeldTombstoneFilter.reconcile(record: [], recordUnknown: true, local: [staleLocal, due],
                                                    unpublishedKeys: [], decisions: [], logged: [revokedLog], now: t0)
        XCTAssertEqual(unknown.held.map(\.childId), [staleLocal.childId, due.childId])
        XCTAssertEqual(unknown.due.map(\.childId), [due.childId])
        XCTAssertTrue(unknown.newDecisions.isEmpty)
        // 已經在本機 decisions 的撤銷不重複補。
        let already = HeldTombstoneFilter.reconcile(record: [], recordUnknown: false, local: [revokedElsewhere],
                                                    unpublishedKeys: [], decisions: [DecidedDeletion(revokedLog)!],
                                                    logged: [revokedLog], now: t0)
        XCTAssertTrue(already.newDecisions.isEmpty)
        XCTAssertTrue(already.held.isEmpty)
        // 保留之後成員超過 5 分鐘又刪一次（新的延遲）：決定擋不住它。
        let again = HeldTombstone(childId: decidedHere.childId, tombstoneAt: at(40 + 301), heldUntil: at(86_741))
        let fresh = HeldTombstoneFilter.reconcile(record: [again], recordUnknown: false, local: [],
                                                  unpublishedKeys: [], decisions: [keptDecision], logged: [], now: t0)
        XCTAssertEqual(fresh.held, [again])
    }

    // MARK: - 到期的合成快照（設計 §6.4）

    /// 只有標記的一折：合併時只會殺掉那個小孩（規則 2），其他實體、家庭名稱、旅行欄位一字不動；
    /// 時間戳重蓋成 max(tombstoneAt, now)。
    func testTombstonesOnlyFoldKillsJustTheChild() {
        let due = HeldTombstone(childId: childId, tombstoneAt: at(-90_000), heldUntil: at(-3_600))
        let restamped = HeldTombstoneFilter.restamped([due], now: at(-100))
        XCTAssertEqual(restamped.map(\.deletedAt), [at(-100)], "now 比標記新 → 用 now")
        XCTAssertEqual(HeldTombstoneFilter.restamped([due], now: at(-100_000)).map(\.deletedAt), [at(-90_000)], "標記較新就用標記")
        XCTAssertEqual(restamped.first?.kind, "profile")

        let fold = FamilySnapshotData.tombstonesOnly(restamped, exportedAt: at(-100))
        XCTAssertEqual(fold.familyName, "")
        XCTAssertTrue(fold.children.isEmpty && fold.taskTemplates.isEmpty && fold.rewards.isEmpty && fold.levelDefinitions.isEmpty)
        XCTAssertNil(fold.instances)
        XCTAssertNil(fold.penalties)

        // 小孩的活動時鐘在 now 之前（延遲期間有活動：-200）→ 重蓋後的標記（-100）仍然殺得掉。
        let local = preRound(clock: at(-500), childClock: at(-200))
        let resolution = SnapshotMergeService.merge(local: local, remote: fold)
        XCTAssertEqual(resolution.deleteProfileIds, [childId], "只有那個小孩判死")
        XCTAssertTrue(resolution.merged.children.isEmpty)
        XCTAssertEqual(resolution.merged.taskTemplates.count, 1, "模板不動")
        XCTAssertEqual(resolution.merged.rewards.count, 1)
        XCTAssertEqual(resolution.merged.levelDefinitions.count, 1)
        XCTAssertEqual(resolution.merged.penalties?.count, 1)
        XCTAssertEqual(resolution.merged.familyName, "測試家庭", "空名字輸給本機")
        XCTAssertTrue(resolution.deactivateTemplateIds.isEmpty && resolution.deleteLevelIds.isEmpty)
        XCTAssertEqual(resolution.merged.tombstones?.map(\.id), [childId], "標記併進來（發布到 canonical）")
        // 沿用原始時間戳的話，延遲期間的活動會把刪除靜默作廢——這就是要重蓋的原因。
        let original = FamilySnapshotData.tombstonesOnly([FamilySnapshotData.TombstoneSnap(id: childId, kind: "profile",
                                                                                            deletedAt: at(-90_000))],
                                                         exportedAt: at(-100))
        XCTAssertTrue(SnapshotMergeService.merge(local: local, remote: original).deleteProfileIds.isEmpty)
        // 空鏈與 replacingTombstones。
        XCTAssertEqual(local.replacingTombstones([]).tombstones?.count, 0)
        XCTAssertEqual(local.replacingTombstones([]).children.count, 1)
    }

    // MARK: - 1.17.2 L4 後半：preRound ∪ canonical，時鐘取三者最大值

    /// 只有一個範本的快照（canonical／另一位成員的快照）。
    private func templateSnapshot(title: String, clock: Date) -> FamilySnapshotData {
        FamilySnapshotData(
            version: 4, exportedAt: t0, familyName: "測試家庭",
            levelDefinitions: [],
            taskTemplates: [FamilySnapshotData.TemplateSnap(id: templateId, title: title, taskDescription: nil,
                                                            iconName: "tooth", category: "hygiene", difficulty: "easy",
                                                            pointValue: 1, requiresProof: false, sortOrder: 0, updatedAt: clock)],
            rewards: [], children: [],
            tombstones: nil, instances: nil, redemptions: nil, achievements: nil, penalties: nil,
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil, travelOwnerRecordName: nil)
    }

    private func detect(_ candidates: [CandidateTombstone],
                        preRound: FamilySnapshotData,
                        canonical: FamilySnapshotData?,
                        members: [FamilySnapshotData] = [],
                        localActivity: [UUID: Date] = [:]) -> [DetectedDeletion] {
        detector.newDeletions(from: candidates, preRound: preRound, canonical: canonical, memberSnapshots: members,
                              known: KnownDeletions(), localActivity: localActivity, now: t0)
    }

    /// 假刪除：成員 10:00 刪 T；同一個 Apple ID 的另一台建立者 10:05 改了 T 並發布（canonical 的 T 是 10:05、沒有標記）；
    /// 這台的 preRound 還是 09:00 的舊版。合併鏈 `[canonical T@10:05] + [成員標記 10:00]` 裡 T 存活（規則 2），
    /// 偵測器也不能記成新刪除。負向對照：舊簽名（只看 preRound）同一個輸入會記一筆（＝修法前的假橫幅、假 vault）。
    func testCanonicalEditedAfterTheTombstoneIsNotANewDeletion() {
        let pre = preRound(clock: at(-3_600))                       // 09:00
        let canonical = templateSnapshot(title: "刷牙（改）", clock: at(300))   // 10:05
        let tombstone = candidate(.template, deletedAt: t0)        // 10:00
        XCTAssertTrue(detect([tombstone], preRound: pre, canonical: canonical).isEmpty,
                      "canonical 的 T 比標記新 → 合併後 T 活著 → 不是新刪除")
        XCTAssertEqual(detect([tombstone], in: pre).count, 1, "負向對照：只看 preRound 會誤記一筆")
    }

    /// 漏掉的真刪除：另一台建立者新建 T2 並發布，成員拿到後刪掉；這台的 preRound 沒有 T2（還沒鏡射過來）。
    /// 合併鏈裡 canonical 先帶進 T2、成員的標記再殺掉他 → 是新刪除，標題取 canonical 的。修法前：找不到實體 → 不記（F3）。
    func testEntityOnlyOnCanonicalThatTheTombstoneKillsIsANewDeletion() throws {
        let pre = preRound(clock: at(-3_600), includeTemplate: false)
        let canonical = templateSnapshot(title: "新範本", clock: at(-3_600))
        let tombstone = candidate(.template, deletedAt: t0)
        let detected = try XCTUnwrap(detect([tombstone], preRound: pre, canonical: canonical).first)
        XCTAssertEqual(detected.title, "新範本", "標題取自 canonical")
        XCTAssertEqual(detected.entityClock, at(-3_600))
        XCTAssertTrue(detect([tombstone], in: pre).isEmpty, "負向對照：只看 preRound 會漏掉")
        XCTAssertTrue(detect([tombstone], preRound: pre, canonical: nil).isEmpty, "preRound 與 canonical 都沒有 → 沒有東西可失去")
    }

    /// 只在 canonical 有、但這台自己已經刪了（本機快照帶著這台的標記、還沒發布）：成員的標記沒有讓任何東西多消失，
    /// 不算成員發起的新刪除。本機的標記比 canonical 的實體舊（實體之後又被改過）就不算數，照常偵測。
    func testEntityThisDeviceAlreadyDeletedIsNotAMembersNewDeletion() {
        let tombstone = candidate(.template, deletedAt: t0)
        let canonical = templateSnapshot(title: "刷牙", clock: at(-3_600))
        let ownMark = preRound(clock: at(-3_600), tombstones: [FamilySnapshotData.TombstoneSnap(id: templateId, kind: "template",
                                                                                                deletedAt: at(-60))],
                               includeTemplate: false)
        XCTAssertTrue(detect([tombstone], preRound: ownMark, canonical: canonical).isEmpty, "這台自己已經刪了 → 不記")
        let staleMark = preRound(clock: at(-3_600), tombstones: [FamilySnapshotData.TombstoneSnap(id: templateId, kind: "template",
                                                                                                  deletedAt: at(-7_200))],
                                 includeTemplate: false)
        XCTAssertEqual(detect([tombstone], preRound: staleMark, canonical: canonical).count, 1,
                       "本機的標記比 canonical 的實體舊 → 實體會復活 → 成員的標記才是殺掉它的那一筆")
    }

    /// 合併鏈上另一位成員的快照比標記新（他之後又改過 T）→ 合併時 T 復活，偵測器也不記。
    /// 兩邊都比標記舊時照記，標題優先取本機的、時鐘取最大值。
    func testAnotherMembersNewerCopyKeepsTheEntityAndTitlesPreferTheLocalCopy() throws {
        let pre = preRound(clock: at(-3_600))
        let canonical = templateSnapshot(title: "刷牙（雲端）", clock: at(-3_600))
        let newerElsewhere = templateSnapshot(title: "刷牙（另一位成員）", clock: at(300))
        let tombstone = candidate(.template, deletedAt: t0)
        XCTAssertTrue(detect([tombstone], preRound: pre, canonical: canonical, members: [newerElsewhere]).isEmpty,
                      "另一位成員的版本比標記新 → 不記")
        let olderElsewhere = templateSnapshot(title: "刷牙（另一位成員）", clock: at(-60))
        let detected = try XCTUnwrap(detect([tombstone], preRound: pre, canonical: canonical, members: [olderElsewhere]).first)
        XCTAssertEqual(detected.title, "刷牙", "標題優先取本機")
        XCTAssertEqual(detected.entityClock, at(-60), "時鐘取三者最大值")
    }

    /// 小孩：日記時鐘只在 preRound 那一份計入（快照帶不到日記）。preRound 有日記活動 10:05、canonical 的小孩 09:00、
    /// 標記 10:00 → 不記；拿掉日記就記。canonical 的小孩比標記新（另一台改過）也不記。
    func testChildDiaryClockCountsOnlyOnThePreRoundCopy() {
        let pre = preRound(clock: at(-3_600))
        let canonicalOld = preRound(clock: at(-3_600))
        let tombstone = candidate(.profile, deletedAt: t0)
        XCTAssertTrue(detect([tombstone], preRound: pre, canonical: canonicalOld, localActivity: [childId: at(300)]).isEmpty,
                      "本機日記比標記新 → 小孩活著")
        XCTAssertEqual(detect([tombstone], preRound: pre, canonical: canonicalOld).count, 1, "沒有日記 → 真的會被殺")
        let canonicalNewer = preRound(clock: at(-3_600), childClock: at(300))
        XCTAssertTrue(detect([tombstone], preRound: pre, canonical: canonicalNewer).isEmpty,
                      "canonical 的小孩比標記新 → 合併後活著")
    }

    /// 舊簽名（`canonical: nil, memberSnapshots: []`）＝修法前的行為：`NoOpDeletionDetector` 兩種簽名都一筆不回。
    func testLegacySignatureForwardsWithoutCanonicalOrMembers() {
        let pre = preRound(clock: t0)
        let tombstone = candidate(.reward, deletedAt: at(10))
        XCTAssertEqual(detect([tombstone], in: pre), detect([tombstone], preRound: pre, canonical: nil))
        XCTAssertTrue(NoOpDeletionDetector().newDeletions(from: [tombstone], preRound: pre, canonical: pre,
                                                          memberSnapshots: [pre], known: KnownDeletions(),
                                                          localActivity: [:], now: t0).isEmpty)
    }
}
