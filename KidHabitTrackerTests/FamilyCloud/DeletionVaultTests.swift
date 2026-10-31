import XCTest
@testable import KidHabitTracker

/// 1.17 第 6b 個 PR：`DeletionVault`（規格 §2.6、§5.3；SYNC_PR6B_DESIGN.md §5）。
///
/// | 規則 | 這裡的測試 |
/// |---|---|
/// | 檔名 `<yyyyMMddTHHmmssZ>-<kind>-<entityId>.json`、`vaultRef ＝ "<device>|<檔名>"`、解析可逆 | `testFileNameAndRefAreDeterministicAndParseable` |
/// | 寫入與讀回；`vaultRef` 指到別台讀不到 | `testSaveLoadAndDeviceGate` |
/// | 切片：小孩＝完整 ChildSnap ＋ 他的實例／兌換／約定／徽章，星星改寫成 canonical；其他小孩不進 | `testChildSliceCarriesHisDependantsAndCanonicalStars` |
/// | 切片：模板／獎勵／等級／約定各只放那一筆；指派／成長放在殼層小孩裡 | `testEverySingleEntityKindSlicesToJustThatEntity`、`testAssignmentAndGrowthSliceIntoAShellChild` |
/// | 切片找不到實體 → nil | `testSliceOfAMissingEntityIsNil` |
/// | 批次寫入回傳每一筆的 vaultRef，小孩的 canonicalStars 來自 B | `testSaveDetectedDeletionsReturnsARefPerEntry` |
/// | 1.17.2 L4 後半：preRound 切不到就從 fallback（canonical）切；兩邊都有以 preRound 為準 | `testSaveFallsBackToTheCanonicalSliceWhenThePreRoundLacksTheEntity` |
/// | 30 天修剪；`childIds(within:)` 只算沒過期的小孩 | `testPruneAndChildIdsHonourTheThirtyDayLifetime` |
/// | 同名重寫（按［刪除］）保持檔名＝vaultRef 不變 | `testRewritingTheSameEntityKeepsTheFileName` |
/// | `clear(code)` 只清那個代碼 | `testClearRemovesOnlyThatFamilysFolder` |
final class DeletionVaultTests: XCTestCase {

    private let code = "TESTCODE01"
    private let other = "OTHERCODE9"
    private let device = "_this_device"
    /// 2026-09-22T00:00:00Z（整秒）。
    private let t0 = Date(timeIntervalSince1970: 1_790_035_200)
    private var directory: URL!
    private var vault: DeletionVault!

    private let childA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let childB = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
    private let assignmentA = UUID(uuidString: "A55A55A5-0000-0000-0000-000000000011")!
    private let assignmentB = UUID(uuidString: "B55B55B5-0000-0000-0000-000000000012")!
    private let growthA = UUID(uuidString: "6A6A6A6A-0000-0000-0000-000000000021")!
    private let templateId = UUID(uuidString: "7E7E7E7E-0000-0000-0000-000000000031")!
    private let rewardId = UUID(uuidString: "4E4E4E4E-0000-0000-0000-000000000041")!
    private let levelId = UUID(uuidString: "1E1E1E1E-0000-0000-0000-000000000051")!
    private let penaltyA = UUID(uuidString: "9E9E9E9E-0000-0000-0000-000000000061")!
    private let penaltyB = UUID(uuidString: "9E9E9E9E-0000-0000-0000-000000000062")!

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeletionVaultTests-\(UUID().uuidString)", isDirectory: true)
        vault = DeletionVault(directory: directory)
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - 建構工具

    private func child(_ id: UUID, name: String, stars: Int, assignment: UUID, growth: UUID? = nil) -> FamilySnapshotData.ChildSnap {
        FamilySnapshotData.ChildSnap(
            id: id, name: name, avatarName: "bear",
            currentStars: stars, totalStarsEarned: stars + 10, currentStreak: 2, longestStreak: 3,
            assignments: [FamilySnapshotData.AssignmentSnap(id: assignment, templateId: templateId, templateTitle: "刷牙",
                                                            recurrenceRule: "daily", isActive: true, updatedAt: t0)],
            updatedAt: t0, streakUpdatedAt: t0, starsUpdatedAt: at(-100),
            lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
            bonusHistory: nil, birthDate: nil, gender: "girl",
            growthRecords: growth.map { [FamilySnapshotData.GrowthSnap(id: $0, date: at(-86_400), heightCm: 120,
                                                                          weightKg: 22, note: nil, updatedAt: t0)] })
    }

    /// 兩個小孩、每種實體各一，相依資料分屬兩個小孩。
    private func snapshot() -> FamilySnapshotData {
        FamilySnapshotData(
            version: 4, exportedAt: t0, familyName: "測試家庭",
            levelDefinitions: [FamilySnapshotData.LevelSnap(id: levelId, order: 1, name: "小種子",
                                                            requiredStars: 0, iconName: "leaf", updatedAt: t0)],
            taskTemplates: [FamilySnapshotData.TemplateSnap(id: templateId, title: "刷牙", taskDescription: nil,
                                                            iconName: "tooth", category: "hygiene", difficulty: "easy",
                                                            pointValue: 1, requiresProof: false, sortOrder: 0, updatedAt: t0)],
            rewards: [FamilySnapshotData.RewardSnap(id: rewardId, title: "看卡通", iconName: "tv", cost: 5,
                                                    tier: "small", rewardDescription: nil, sortOrder: 0, updatedAt: t0)],
            children: [child(childA, name: "小倢", stars: 20, assignment: assignmentA, growth: growthA),
                       child(childB, name: "沛沛", stars: 7, assignment: assignmentB)],
            tombstones: [FamilySnapshotData.TombstoneSnap(id: UUID(), kind: "reward", deletedAt: at(-5))],
            instances: [
                FamilySnapshotData.InstanceSnap(id: UUID(), assignmentId: assignmentA, date: at(-3_600), status: "approved",
                                                pointsAwarded: 1, submittedAt: at(-3_000), reviewedAt: at(-2_000), updatedAt: at(-2_000)),
                FamilySnapshotData.InstanceSnap(id: UUID(), assignmentId: nil, date: at(-3_600), status: "pending",
                                                pointsAwarded: 0, submittedAt: nil, reviewedAt: nil, updatedAt: at(-3_600),
                                                isMakeup: true, makeupTitle: "補救", makeupPointValue: 1, childId: childA),
                FamilySnapshotData.InstanceSnap(id: UUID(), assignmentId: assignmentB, date: at(-3_600), status: "pending",
                                                pointsAwarded: 0, submittedAt: nil, reviewedAt: nil, updatedAt: at(-3_600))
            ],
            redemptions: [
                FamilySnapshotData.RedemptionSnap(id: UUID(), childId: childA, rewardId: rewardId, rewardTitle: "看卡通",
                                                  pointsSpent: 5, status: "approved", requestedAt: at(-500), decidedAt: at(-400), updatedAt: at(-400)),
                FamilySnapshotData.RedemptionSnap(id: UUID(), childId: childB, rewardId: rewardId, rewardTitle: "看卡通",
                                                  pointsSpent: 5, status: "pending", requestedAt: at(-500), decidedAt: nil, updatedAt: at(-500))
            ],
            achievements: [FamilySnapshotData.AchievementSnap(id: UUID(), childId: childA, badgeId: "first", earnedAt: at(-900)),
                           FamilySnapshotData.AchievementSnap(id: UUID(), childId: childB, badgeId: "first", earnedAt: at(-900))],
            penalties: [FamilySnapshotData.PenaltySnap(id: penaltyA, childId: childA, reason: "晚睡", stars: 2, redeemedStars: 0,
                                                       makeupInstanceId: nil, makeupTitle: nil, status: "active", createdAt: at(-700), updatedAt: t0),
                        FamilySnapshotData.PenaltySnap(id: penaltyB, childId: childB, reason: "打架", stars: 3, redeemedStars: 0,
                                                       makeupInstanceId: nil, makeupTitle: nil, status: "active", createdAt: at(-700), updatedAt: t0)],
            penaltyCapEnabled: true, penaltyCap: 5, penaltySettingsUpdatedAt: t0,
            travelShareURL: "https://example.invalid/share", travelShareUpdatedAt: t0, travelShareGeneration: 3,
            travelOwnerRecordName: "_owner")
    }

    private func detected(_ kind: Tombstone.Kind, id: UUID, title: String, deletedAt: Date? = nil) -> DetectedDeletion {
        DetectedDeletion(candidate: CandidateTombstone(id: id, kind: kind.rawValue, deletedAt: deletedAt ?? at(10),
                                                       memberId: "_m1"),
                         title: title, byMemberId: "_m1", entityClock: t0)
    }

    private func file(kind: String = "template", id: UUID? = nil, deletedAt: Date? = nil,
                      payload: FamilySnapshotData? = nil) -> VaultFile {
        VaultFile(kind: kind, entityId: (id ?? templateId).uuidString, deletedAt: deletedAt ?? at(10),
                  title: "刷牙", byMemberId: "_m1", byLabel: "媽媽的 iPhone", savedAt: at(20), device: device,
                  payload: payload ?? VaultPayloadBuilder.slice(snapshot(), kind: .template, entityId: templateId)!)
    }

    // MARK: - 檔名與 vaultRef

    func testFileNameAndRefAreDeterministicAndParseable() throws {
        let name = DeletionVault.fileName(kind: "profile", entityId: childA.uuidString.lowercased(), deletedAt: at(61.9))
        XCTAssertEqual(name, "20260922T000101Z-profile-AAAAAAAA-0000-0000-0000-000000000001.json",
                       "UTC、整秒、id 大寫")
        let entry = try XCTUnwrap(DeletionVault.entry(fromFileName: name))
        XCTAssertEqual(entry.kind, "profile")
        XCTAssertEqual(entry.entityId, childA.uuidString)
        XCTAssertEqual(entry.deletedAt, at(61), "解回來是整秒")
        XCTAssertEqual(entry.key, DeletionKey(entityId: childA.uuidString, kind: "profile", deletedAt: at(61.9)))
        XCTAssertNil(DeletionVault.entry(fromFileName: "notes.txt"))
        XCTAssertNil(DeletionVault.entry(fromFileName: "garbage-profile-x.json"))
        XCTAssertNil(DeletionVault.entry(fromFileName: "20260922T000101Z-profile-.json"))

        let ref = DeletionVault.ref(device: device, fileName: name)
        XCTAssertEqual(ref, "\(device)|\(name)")
        let parsed = try XCTUnwrap(DeletionVault.parse(ref: ref))
        XCTAssertEqual(parsed.device, device)
        XCTAssertEqual(parsed.fileName, name)
        XCTAssertNil(DeletionVault.parse(ref: "no-bar"))
        XCTAssertNil(DeletionVault.parse(ref: "|x.json"))
        // 裝置名稱本身含 "|" 也解得開（取最後一個）。
        let odd = try XCTUnwrap(DeletionVault.parse(ref: "a|b|\(name)"))
        XCTAssertEqual(odd.device, "a|b")
    }

    // MARK: - 寫入與讀回

    func testSaveLoadAndDeviceGate() throws {
        XCTAssertFalse(vault.exists(code: code))
        let saved = file()
        let name = try XCTUnwrap(vault.save(saved, code: code))
        XCTAssertEqual(name, saved.fileName)
        XCTAssertTrue(vault.exists(code: code))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.directory(code: code).appendingPathComponent(name + ".tmp").path),
                       "原子寫入不留 .tmp")

        let loaded = try XCTUnwrap(vault.load(fileName: name, code: code))
        XCTAssertEqual(loaded.kind, "template")
        XCTAssertEqual(loaded.entityId, templateId.uuidString)
        XCTAssertEqual(loaded.deletedAt, at(10))
        XCTAssertEqual(loaded.title, "刷牙")
        XCTAssertEqual(loaded.byLabel, "媽媽的 iPhone")
        XCTAssertEqual(loaded.device, device)
        XCTAssertEqual(loaded.payload.taskTemplates.first?.id, templateId)
        XCTAssertNil(loaded.canonicalStars)

        let ref = DeletionVault.ref(device: device, fileName: name)
        XCTAssertNotNil(vault.load(ref: ref, code: code, device: device))
        XCTAssertNil(vault.load(ref: ref, code: code, device: "_another_device"), "別台的 ref 讀不到（清單只能顯示存在哪一台）")
        XCTAssertNil(vault.load(ref: ref, code: other, device: device), "別的代碼沒有")
        XCTAssertNil(vault.load(fileName: "../\(name)", code: code), "不吃路徑")
        XCTAssertEqual(vault.entries(code: code), [DeletionVault.Entry(fileName: name, kind: "template",
                                                                       entityId: templateId.uuidString, deletedAt: at(10))])
        XCTAssertEqual(vault.latestEntry(kind: "template", entityId: templateId.uuidString.lowercased(), code: code)?.fileName, name)
        XCTAssertNil(vault.latestEntry(kind: "reward", entityId: templateId.uuidString, code: code))
    }

    // MARK: - 切片

    func testChildSliceCarriesHisDependantsAndCanonicalStars() throws {
        let canonical = StarsValue(currentStars: 15, totalStarsEarned: 25, starsUpdatedAt: at(-300))
        let payload = try XCTUnwrap(VaultPayloadBuilder.slice(snapshot(), kind: .profile, entityId: childA, canonicalStars: canonical))

        XCTAssertEqual(payload.children.count, 1, "只有這個小孩")
        let kid = try XCTUnwrap(payload.children.first)
        XCTAssertEqual(kid.id, childA)
        XCTAssertEqual(kid.name, "小倢")
        XCTAssertEqual(kid.currentStars, 15, "星星改寫成 canonical，不是本機的 20")
        XCTAssertEqual(kid.totalStarsEarned, 25)
        XCTAssertEqual(kid.starsUpdatedAt, at(-300))
        XCTAssertEqual(kid.assignments.map(\.id), [assignmentA], "完整 ChildSnap：指派")
        XCTAssertEqual(kid.growthRecords?.map(\.id), [growthA], "完整 ChildSnap：成長紀錄")
        XCTAssertEqual(kid.updatedAt, t0)
        XCTAssertEqual(kid.gender, "girl")
        XCTAssertEqual(payload.instances?.count, 2, "他的指派的實例 ＋ 他的補救實例；沛沛的不進")
        XCTAssertTrue(payload.instances?.allSatisfy { $0.assignmentId == assignmentA || $0.childId == childA } ?? false)
        XCTAssertEqual(payload.redemptions?.map(\.childId), [childA])
        XCTAssertEqual(payload.achievements?.map(\.childId), [childA])
        XCTAssertEqual(payload.penalties?.map(\.id), [penaltyA])
        XCTAssertTrue(payload.taskTemplates.isEmpty)
        XCTAssertTrue(payload.rewards.isEmpty)
        XCTAssertTrue(payload.levelDefinitions.isEmpty)
        XCTAssertNil(payload.tombstones, "切片不帶標記")
        XCTAssertNil(payload.travelShareURL, "不帶旅行四欄")
        XCTAssertNil(payload.penaltySettingsUpdatedAt)
        XCTAssertEqual(payload.familyName, "測試家庭")

        // 拿不到 canonical：保留本機值、時鐘設 distantPast（復原時輸給任何一邊）。
        let fallback = try XCTUnwrap(VaultPayloadBuilder.slice(snapshot(), kind: .profile, entityId: childB, canonicalStars: nil))
        XCTAssertEqual(fallback.children.first?.currentStars, 7)
        XCTAssertEqual(fallback.children.first?.starsUpdatedAt, .distantPast)
        XCTAssertEqual(fallback.instances?.count, 1)
        XCTAssertEqual(fallback.penalties?.map(\.id), [penaltyB])
    }

    func testEverySingleEntityKindSlicesToJustThatEntity() throws {
        let snap = snapshot()
        let template = try XCTUnwrap(VaultPayloadBuilder.slice(snap, kind: .template, entityId: templateId))
        XCTAssertEqual(template.taskTemplates.map(\.id), [templateId])
        XCTAssertTrue(template.children.isEmpty && template.rewards.isEmpty && template.levelDefinitions.isEmpty)
        XCTAssertNil(template.instances)
        let reward = try XCTUnwrap(VaultPayloadBuilder.slice(snap, kind: .reward, entityId: rewardId))
        XCTAssertEqual(reward.rewards.map(\.id), [rewardId])
        XCTAssertTrue(reward.taskTemplates.isEmpty)
        let level = try XCTUnwrap(VaultPayloadBuilder.slice(snap, kind: .level, entityId: levelId))
        XCTAssertEqual(level.levelDefinitions.map(\.id), [levelId])
        let penalty = try XCTUnwrap(VaultPayloadBuilder.slice(snap, kind: .penalty, entityId: penaltyB))
        XCTAssertEqual(penalty.penalties?.map(\.id), [penaltyB])
        XCTAssertTrue(penalty.children.isEmpty, "約定的殼不帶小孩")
        // 經 JSON 一來一回仍然解得開（vault 檔就是這樣存的）。
        let data = try JSONEncoder.snapshotEncoder.encode(penalty)
        let back = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
        XCTAssertEqual(back.penalties?.first?.reason, "打架")
    }

    func testAssignmentAndGrowthSliceIntoAShellChild() throws {
        let snap = snapshot()
        let assignment = try XCTUnwrap(VaultPayloadBuilder.slice(snap, kind: .assignment, entityId: assignmentB))
        XCTAssertEqual(assignment.children.count, 1)
        let shell = try XCTUnwrap(assignment.children.first)
        XCTAssertEqual(shell.id, childB, "放在他所屬的小孩殼裡")
        XCTAssertEqual(shell.name, "沛沛")
        XCTAssertEqual(shell.assignments.map(\.id), [assignmentB], "只含那一筆")
        XCTAssertNil(shell.growthRecords)
        XCTAssertNil(shell.updatedAt, "殼層：其他欄位全部輸給本機")
        XCTAssertEqual(shell.starsUpdatedAt, .distantPast)
        XCTAssertEqual(shell.currentStars, 0)
        XCTAssertNil(shell.gender)
        XCTAssertNil(assignment.instances, "殼層不帶實例")

        let growth = try XCTUnwrap(VaultPayloadBuilder.slice(snap, kind: .growth, entityId: growthA))
        let growthShell = try XCTUnwrap(growth.children.first)
        XCTAssertEqual(growthShell.id, childA)
        XCTAssertTrue(growthShell.assignments.isEmpty)
        XCTAssertEqual(growthShell.growthRecords?.map(\.id), [growthA])
        XCTAssertNil(growthShell.updatedAt)
    }

    func testSliceOfAMissingEntityIsNil() {
        let snap = snapshot()
        XCTAssertNil(VaultPayloadBuilder.slice(snap, kind: .template, entityId: UUID()))
        XCTAssertNil(VaultPayloadBuilder.slice(snap, kind: .profile, entityId: UUID()))
        XCTAssertNil(VaultPayloadBuilder.slice(snap, kind: .assignment, entityId: growthA), "kind 對不上也是 nil")
        XCTAssertNil(VaultPayloadBuilder.slice(snap, kind: .growth, entityId: assignmentA))
        XCTAssertNil(VaultPayloadBuilder.slice(snap, kind: .penalty, entityId: childA))
    }

    // MARK: - 批次寫入（偵測那一輪）

    func testSaveDetectedDeletionsReturnsARefPerEntry() throws {
        let deletions = [detected(.template, id: templateId, title: "刷牙"),
                         detected(.profile, id: childA, title: "小倢", deletedAt: at(30.4)),
                         detected(.growth, id: UUID(), title: "找不到的")]
        let baseline: [UUID: StarsValue] = [childA: StarsValue(currentStars: 15, totalStarsEarned: 25, starsUpdatedAt: at(-300))]
        let refs = vault.save(deletions, from: snapshot(), canonicalStars: baseline,
                              byLabel: { $0 == "_m1" ? "媽媽的 iPhone" : nil },
                              code: code, device: device, now: at(40))

        XCTAssertEqual(refs.count, 2, "找不到實體的那一筆沒有檔")
        let templateRef = try XCTUnwrap(refs[deletions[0].key])
        XCTAssertEqual(templateRef, "\(device)|\(DeletionVault.fileName(kind: "template", entityId: templateId.uuidString, deletedAt: at(10)))")
        let childRef = try XCTUnwrap(refs[deletions[1].key])
        let childFile = try XCTUnwrap(vault.load(ref: childRef, code: code, device: device))
        XCTAssertEqual(childFile.deletedAt, at(30), "整秒")
        XCTAssertEqual(childFile.title, "小倢")
        XCTAssertEqual(childFile.byLabel, "媽媽的 iPhone")
        XCTAssertEqual(childFile.savedAt, at(40))
        XCTAssertEqual(childFile.canonicalStars, StarsWrittenEntry(currentStars: 15, totalStarsEarned: 25, starsUpdatedAt: at(-300)),
                       "小孩的 canonicalStars ＝ B[X]")
        XCTAssertEqual(childFile.payload.children.first?.currentStars, 15)
        XCTAssertEqual(vault.entries(code: code).count, 2)
        XCTAssertEqual(vault.childIds(code: code, now: at(40)), [childA])
        XCTAssertTrue(vault.save([], from: snapshot(), canonicalStars: [:], byLabel: { _ in nil },
                                 code: code, device: device, now: at(40)).isEmpty)
    }

    /// 1.17.2 L4 後半：偵測到的實體只在 canonical（preRound 沒有：同一個 Apple ID 的另一台新建、還沒鏡射過來）→
    /// 改從 `fallback`（＝這一輪的 canonical）切，照樣存得出檔、拿得到 ref。少一筆 ref 會讓那一輪中止，而且每一輪都中止。
    /// 兩邊都有時以 preRound 為準；兩邊都沒有才沒有檔。
    func testSaveFallsBackToTheCanonicalSliceWhenThePreRoundLacksTheEntity() throws {
        let empty = FamilySnapshotData.tombstonesOnly([], exportedAt: t0)
        let deletions = [detected(.template, id: templateId, title: "刷牙"),
                         detected(.profile, id: childA, title: "小倢")]
        let baseline: [UUID: StarsValue] = [childA: StarsValue(currentStars: 15, totalStarsEarned: 25, starsUpdatedAt: at(-300))]
        XCTAssertTrue(vault.save(deletions, from: empty, canonicalStars: baseline, byLabel: { _ in nil },
                                 code: code, device: device, now: at(40)).isEmpty, "前置：沒有後備就切不到")
        let refs = vault.save(deletions, from: empty, fallback: snapshot(), canonicalStars: baseline,
                              byLabel: { _ in nil }, code: code, device: device, now: at(40))
        XCTAssertEqual(refs.count, 2, "preRound 沒有、canonical 有 → 從 canonical 切")
        let templateFile = try XCTUnwrap(refs[deletions[0].key].flatMap { vault.load(ref: $0, code: code, device: device) })
        XCTAssertEqual(templateFile.payload.taskTemplates.map(\.id), [templateId])
        let childFile = try XCTUnwrap(refs[deletions[1].key].flatMap { vault.load(ref: $0, code: code, device: device) })
        XCTAssertEqual(childFile.payload.children.map(\.id), [childA])
        XCTAssertEqual(childFile.payload.children.first?.currentStars, 15, "小孩的星星仍改寫成 B[X]")

        // 兩邊都有：preRound 優先。
        let renamed = VaultPayloadBuilder.shell(snapshot(), taskTemplates: [
            FamilySnapshotData.TemplateSnap(id: templateId, title: "刷牙（雲端）", taskDescription: nil, iconName: "tooth",
                                            category: "hygiene", difficulty: "easy", pointValue: 1, requiresProof: false,
                                            sortOrder: 0, updatedAt: at(5))])
        let both = vault.save([deletions[0]], from: snapshot(), fallback: renamed, canonicalStars: [:],
                              byLabel: { _ in nil }, code: code, device: device, now: at(50))
        let bothFile = try XCTUnwrap(both[deletions[0].key].flatMap { vault.load(ref: $0, code: code, device: device) })
        XCTAssertEqual(bothFile.payload.taskTemplates.first?.title, "刷牙", "preRound 有就用 preRound 的")

        // 兩邊都沒有 → 沒有檔。
        let missing = detected(.reward, id: UUID(), title: "找不到的")
        XCTAssertTrue(vault.save([missing], from: empty, fallback: empty, canonicalStars: [:], byLabel: { _ in nil },
                                 code: code, device: device, now: at(60)).isEmpty)
    }

    // MARK: - 壽命

    func testPruneAndChildIdsHonourTheThirtyDayLifetime() throws {
        let fresh = file(kind: "profile", id: childA, deletedAt: at(-29 * 86_400),
                         payload: VaultPayloadBuilder.slice(snapshot(), kind: .profile, entityId: childA)!)
        let stale = file(kind: "profile", id: childB, deletedAt: at(-31 * 86_400),
                         payload: VaultPayloadBuilder.slice(snapshot(), kind: .profile, entityId: childB)!)
        let staleTemplate = file(deletedAt: at(-31 * 86_400))
        for item in [fresh, stale, staleTemplate] { XCTAssertNotNil(vault.save(item, code: code)) }
        // 名字解不開的檔案：看檔內的 deletedAt。
        let oddName = vault.directory(code: code).appendingPathComponent("odd.json")
        try JSONEncoder.snapshotEncoder.encode(staleTemplate).write(to: oddName)
        // 連內容都解不開的：看修改時間（剛寫的 → 不算過期）。
        let junk = vault.directory(code: code).appendingPathComponent("junk.json")
        try Data("{".utf8).write(to: junk)

        XCTAssertEqual(vault.childIds(code: code, now: t0), [childA], "過期的小孩不算 parked")
        XCTAssertEqual(vault.childIds(code: code, now: at(2 * 86_400)), [], "第 31 天：小倢也過期了")

        XCTAssertEqual(vault.prune(code: code, now: t0), 3, "沛沛、模板、odd.json")
        XCTAssertEqual(vault.entries(code: code).map(\.entityId), [childA.uuidString])
        XCTAssertTrue(FileManager.default.fileExists(atPath: junk.path), "解不開但剛寫的檔案留著")
        XCTAssertEqual(vault.prune(code: code, now: t0), 0, "再修剪一次沒有東西")
        XCTAssertEqual(vault.prune(code: other, now: t0), 0, "沒有目錄也不會炸")
        XCTAssertEqual(vault.prune(code: code, now: at(2 * 86_400)), 1, "小倢過期")
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.directory(code: code).appendingPathComponent(fresh.fileName).path))
    }

    func testRewritingTheSameEntityKeepsTheFileName() throws {
        let first = file(kind: "profile", id: childA, deletedAt: at(10),
                         payload: VaultPayloadBuilder.slice(snapshot(), kind: .profile, entityId: childA)!)
        let name = try XCTUnwrap(vault.save(first, code: code))
        var rewritten = first
        rewritten.savedAt = at(90_000)
        rewritten.canonicalStars = StarsWrittenEntry(currentStars: 33, totalStarsEarned: 44, starsUpdatedAt: at(80_000))
        XCTAssertEqual(vault.save(rewritten, code: code), name, "同一個實體同一個時間 → 同一個檔名（vaultRef 不變）")
        XCTAssertEqual(vault.entries(code: code).count, 1)
        let loaded = try XCTUnwrap(vault.load(fileName: name, code: code))
        XCTAssertEqual(loaded.savedAt, at(90_000))
        XCTAssertEqual(loaded.canonicalStars?.currentStars, 33)
    }

    // MARK: - 清除

    func testClearRemovesOnlyThatFamilysFolder() {
        XCTAssertNotNil(vault.save(file(), code: code))
        XCTAssertNotNil(vault.save(file(), code: other))
        vault.clear(code: code)
        XCTAssertFalse(vault.exists(code: code))
        XCTAssertTrue(vault.entries(code: code).isEmpty)
        XCTAssertTrue(vault.exists(code: other), "別的代碼不動")
        XCTAssertEqual(vault.entries(code: other).count, 1)
        vault.clear(code: code)   // 目錄不在：什麼都不做、不 crash
        vault.clear(code: "")
        XCTAssertTrue(vault.exists(code: other))
        // 目錄的位置被檔案佔住：寫不進去回 nil，不 crash。
        let blocked = DeletionVault(directory: directory.appendingPathComponent("blocked"))
        try? Data("x".utf8).write(to: directory.appendingPathComponent("blocked"))
        XCTAssertNil(blocked.save(file(), code: code))
        XCTAssertEqual(DeletionVault.sibling(of: directory).directory.lastPathComponent, "DeletionVault")
    }
}
