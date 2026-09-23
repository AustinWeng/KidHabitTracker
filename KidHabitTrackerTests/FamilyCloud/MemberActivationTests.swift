import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 5 個 PR：§6 的啟用流程（設計 SYNC_PR5_DESIGN.md §4.2）。
///
/// 用 `FakeFamilyCloudGateway` 把整條路跑完（讀 canonical → 掃描 → 備份 → 對齊 → 寫記錄），
/// 斷言的是對外行為：檔案真的寫出來了、本機真的對齊了、記錄上的欄位對不對、
/// 失敗時本機有沒有被動過。
@MainActor
final class MemberActivationTests: XCTestCase {

    private let code = "ACTIVATE01"
    private let creator = "_creator_A"
    private let me = "_member_A"
    private let epoch = "epoch-1"
    private var familyName: String { "family-\(code)" }
    private var memberName: String { "family-\(code)-m-\(me)" }
    private let deviceTag = "aabbccdd"
    private let otherDeviceTag = "11223344"

    private let now = Date(timeIntervalSinceReferenceDate: 780_000_000)
    private var older: Date { now.addingTimeInterval(-7200) }
    private var newer: Date { now.addingTimeInterval(3600) }

    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName: String!
    nonisolated(unsafe) private var tempRoot: URL!
    nonisolated(unsafe) private var outbox: StarEventOutbox!

    override func setUp() async throws {
        suiteName = "MemberActivationTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemberActivationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: tempRoot.appendingPathComponent("outbox", isDirectory: true))
        // 啟用會走到 `StarEventRecorder.shared`（單例）：先把它的 outbox 與 defaults
        // 指到暫存目錄，測試才不會寫進正式的 Application Support/SyncOutbox。
        StarEventRecorder.shared.configure(outbox: outbox, defaults: defaults)
        StarEventRecorder.shared.deactivate(code: code)
    }

    override func tearDown() async throws {
        StarEventRecorder.shared.deactivate(code: code)
        StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard)
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempRoot)
    }

    // MARK: - 1. 沒有差異：不打擾家長，直接啟用

    func testEmptyReportActivatesWithoutShowingAnything() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try exportLocal(world))
        await seedMyRecord(gateway, activation: nil)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated, "沒有東西要捨棄就不問 PIN、不顯示畫面")
        let saves = await gateway.memberSaves
        XCTAssertEqual(saves.count, 1)
        let activation = try XCTUnwrap(MemberActivation.decode(saves.first?.activation))
        XCTAssertEqual(activation.reviewedByDevice, [deviceTag])
        XCTAssertEqual(saves.first?.epoch, epoch)
        XCTAssertNil(saves.first?.discardedJSON, "沒有捨棄任何東西")
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "啟用之後才開始記事件")
        XCTAssertEqual(PreActivationBackup.files(in: backupDirectory).count, 1, "備份一樣要存")
    }

    // MARK: - 2. 有差異：停在 PIN，PIN 過了才看得到清單

    func testChangesStopAtThePINGateAndNothingIsWrittenBeforeIt() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try canonicalWithoutLocalReward(world))
        await seedMyRecord(gateway, activation: nil)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .locked, "§6.2、F16：每一次進入都要家長 PIN")
        XCTAssertEqual(coordinator.report.localOnly.map(\.title), ["冰淇淋"])
        let saves = await gateway.memberSaves
        XCTAssertTrue(saves.isEmpty, "PIN 之前一個欄位都不寫")
        XCTAssertFalse(StarEventRecorder.shared.isRecording)

        coordinator.unlock()
        XCTAssertEqual(coordinator.phase, .review)
    }

    // MARK: - 3. 開始雙向同步：備份 → 捨棄清單 → 對齊 → 寫記錄

    func testActivateWritesTheBackupAlignsLocallyAndRecordsTheDiscardList() async throws {
        let world = try makeWorld()
        let rewardId = world.localOnlyReward.id
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try canonicalWithoutLocalReward(world))
        await seedMyRecord(gateway, activation: nil)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated)

        // ① 備份：檔名是 <code>-<時間>.json，而且內容是完整的本機快照（沒有剝任何東西）。
        let backups = PreActivationBackup.files(in: backupDirectory)
        XCTAssertEqual(backups.count, 1)
        XCTAssertTrue(try XCTUnwrap(backups.first).lastPathComponent.hasPrefix("\(code)-"))
        let backed = try JSONDecoder.snapshotDecoder.decode(
            FamilySnapshotData.self, from: Data(contentsOf: try XCTUnwrap(backups.first)))
        XCTAssertTrue(backed.rewards.contains { $0.id == rewardId }, "備份要留著即將被捨棄的東西")

        // ② 捨棄清單只收「只有這台有」。
        let saves = await gateway.memberSaves
        let saved = try XCTUnwrap(saves.last)
        let list = DiscardList.decode(saved.discardedJSON)
        XCTAssertEqual(list.entries.map(\.id), [rewardId])
        XCTAssertEqual(list.entries.first?.kind, DiscardedEntry.Kind.reward)

        // ③ 對齊：本機那個獎勵被停用（範本與獎勵照 tombstone 輸家的既有處理方式）。
        let rewards = try world.context.fetch(FetchDescriptor<Reward>())
        XCTAssertEqual(rewards.first { $0.id == rewardId }?.isActive, false)

        // ④ 記錄：activation、epoch 都寫上去了，內容欄位清空（下一輪 performSync 才帶內容）。
        XCTAssertEqual(MemberActivation.decode(saved.activation)?.generation, 1)
        XCTAssertEqual(saved.epoch, epoch)
        XCTAssertNil(saved.dataJSON)
        XCTAssertTrue(saved.clearedFields.contains(MemberRecordDTO.Field.dataJSON), "F14：內容真的清掉")
    }

    /// 設計 §8.2 第 3 條：備份寫不出去 → **整個中止，本機一個位元都不動**。
    func testBackupFailureAbortsBeforeTouchingLocalData() async throws {
        let world = try makeWorld()
        let rewardId = world.localOnlyReward.id
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try canonicalWithoutLocalReward(world))
        await seedMyRecord(gateway, activation: nil)
        // 備份資料夾的位置被一個「檔案」佔住 → 建資料夾一定失敗。
        let blocked = tempRoot.appendingPathComponent("blocked")
        try Data("not a directory".utf8).write(to: blocked)
        let coordinator = makeCoordinator(gateway, backupDirectory: blocked)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        guard case .failed = coordinator.phase else {
            return XCTFail("備份失敗必須停在 .failed，phase=\(coordinator.phase)")
        }
        XCTAssertEqual(coordinator.diagnostic, "backup-directory-unavailable")
        let rewards = try world.context.fetch(FetchDescriptor<Reward>())
        XCTAssertEqual(rewards.first { $0.id == rewardId }?.isActive, true, "本機沒有被動過")
        let saves = await gateway.memberSaves
        XCTAssertTrue(saves.isEmpty, "也沒有寫任何記錄")
        XCTAssertFalse(StarEventRecorder.shared.isRecording)
    }

    // MARK: - 4. 「暫時不要」：維持 1.16

    func testDeclineKeepsTheDeviceOnTheOneWayBehaviour() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try canonicalWithoutLocalReward(world))
        await seedMyRecord(gateway, activation: nil)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        coordinator.unlock()
        coordinator.decline()

        XCTAssertEqual(coordinator.phase, .declined)
        let saves = await gateway.memberSaves
        XCTAssertTrue(saves.isEmpty, "不寫記錄")
        XCTAssertFalse(StarEventRecorder.shared.isRecording, "不記事件")
        XCTAssertEqual(PreActivationBackup.files(in: backupDirectory).count, 0, "什麼都沒做")
    }

    // MARK: - 5. §6.3 只在這台的小孩

    func testLocalOnlyChildSurvivesAndStopsProducingStarEvents() async throws {
        let world = try makeWorld()
        let localKid = UserProfile(family: world.family, name: "小寶", role: .child, avatarName: "figure.child")
        world.context.insert(localKid)
        localKid.updatedAt = newer
        try world.context.save()
        let localKidId = localKid.id

        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try canonicalWithoutLocalReward(world, excludingChild: localKidId))
        await seedMyRecord(gateway, activation: nil)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.report.localOnlyChildren.map(\.title), ["小寶"])
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated)
        // 小孩還在（F16：刪小孩會串聯刪掉日記，快照裡沒有那些東西）。
        let profiles = try world.context.fetch(FetchDescriptor<UserProfile>())
        XCTAssertTrue(profiles.contains { $0.id == localKidId })
        // 清單裡是 profile，永久排除。
        let saves = await gateway.memberSaves
        let saved = try XCTUnwrap(saves.last)
        let list = DiscardList.decode(saved.discardedJSON)
        XCTAssertTrue(list.profileIds.contains(localKidId))
        // 他的星星變動不產生事件（`.notRecording`＝呼叫端照常改星星，1.16 行為）。
        let outcome = StarEventRecorder.shared.record { session in
            StarEvent.general(src: "test", child: localKidId, dCur: 1, dTot: 1,
                              ep: session.epoch, by: session.by)
        }
        XCTAssertEqual(outcome, .notRecording)
        let sharedOutcome = StarEventRecorder.shared.record { session in
            StarEvent.general(src: "test-shared", child: world.child.id, dCur: 1, dTot: 1,
                              ep: session.epoch, by: session.by)
        }
        XCTAssertEqual(sharedOutcome, .recorded, "其他小孩照常記")
    }

    // MARK: - 6. §6.4 同一個 Apple ID 的第二台

    func testSecondDeviceSkipsWhatTheFirstOneAlreadyDiscarded() async throws {
        let world = try makeWorld()
        let rewardId = world.localOnlyReward.id
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try canonicalWithoutLocalReward(world))
        // 第一台已經啟用、也捨棄過這個獎勵；這台不在 reviewedByDevice 裡。
        let onRecord = DiscardList(entries: [
            DiscardedEntry(id: rewardId, kind: DiscardedEntry.Kind.reward, discardedVersion: newer)
        ])
        await seedMyRecord(
            gateway,
            activation: MemberActivation(activatedAt: older, generation: 1, reviewedByDevice: [otherDeviceTag]),
            discarded: onRecord
        )
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.mode, .secondDevice)
        XCTAssertEqual(coordinator.phase, .activated, "沒有新差異就不打擾，直接把自己加進去")
        let saves = await gateway.memberSaves
        let saved = try XCTUnwrap(saves.last)
        let activation = try XCTUnwrap(MemberActivation.decode(saved.activation))
        XCTAssertEqual(Set(activation.reviewedByDevice), [otherDeviceTag, deviceTag], "代號取聯集")
        XCTAssertEqual(activation.activatedAt, older, "沿用第一台的啟用時間")
        XCTAssertEqual(DiscardList.decode(saved.discardedJSON), onRecord, "清單原樣保留")
    }

    // MARK: - 7. §6.5 換世代

    func testGenerationChangeResetsReviewedDevicesAndClearsTheOutbox() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try exportLocal(world), generation: 2)
        await seedMyRecord(
            gateway,
            activation: MemberActivation(activatedAt: older, generation: 1,
                                         reviewedByDevice: [deviceTag, otherDeviceTag])
        )
        let outbox = self.outbox!
        let event = StarEvent.general(src: "old-gen", child: world.child.id, dCur: 3, dTot: 3,
                                      ep: "epoch-0", by: me)
        _ = try outbox.appendPending(event, code: code, epoch: "epoch-0")
        try outbox.commit(ids: [event.id], code: code)
        let coordinator = makeCoordinator(gateway, outbox: outbox)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.mode, .generationChanged)
        XCTAssertEqual(coordinator.pendingStarEventCount, 1)
        XCTAssertEqual(coordinator.phase, .locked, "舊世代還有事件就要告知家長，即使內容沒差異")
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated)
        let saves = await gateway.memberSaves
        let activation = try XCTUnwrap(MemberActivation.decode(saves.last?.activation))
        XCTAssertEqual(activation.generation, 2)
        XCTAssertEqual(activation.reviewedByDevice, [deviceTag], "換世代時代號只留自己（§2.8）")
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "F17：舊世代事件一律不自動套用")
    }

    /// 實測前必修 D：「這台有 N 筆星星變動還沒傳回去」只算**真的還沒有結局**的——建立者已經套用
    /// （在 A）或家長已經決定過（已決定清單）的，在這一頁不算「沒傳回」。全部都有結局、內容也沒差異時，
    /// 連畫面都不用出現（不必為了一行不存在的提示要 PIN）。
    ///
    /// 負向對照（驗收時手動跑）：把 `prepare` 的筆數改回 `outbox.committedEvents(code:).count` →
    /// 這一支必翻紅（N＝3、停在 PIN）。
    func testGenerationChangeCountsOnlyEventsWithoutAnOutcome() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        let applied = StarEvent.general(src: "adj:applied", child: world.child.id, dCur: 3, dTot: 3,
                                        ep: "epoch-0", by: me)
        let decided = StarEvent.general(src: "adj:decided", child: world.child.id, dCur: 2, dTot: 2,
                                        ep: "epoch-0", by: me)
        let unresolved = StarEvent.general(src: "adj:unresolved", child: world.child.id, dCur: 1, dTot: 1,
                                           ep: "epoch-0", by: me)
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: 2, decidedAt: now)
        extras.epoch = epoch
        extras.roster = FamilyRosterPayload(members: [
            FamilyRosterPayload.Member(memberId: me, recordName: memberName,
                                       status: MemberRosterStatus.active, firstSeenAt: older)
        ])
        extras.applied.insert(applied.id, firstSeenDay: ExtDay.day(for: now))
        extras.decided.record(decided.id, .skipped, day: ExtDay.day(for: now))
        await seedFamily(gateway, canonical: try exportLocal(world), extras: extras)
        await seedMyRecord(gateway, activation: MemberActivation(activatedAt: older, generation: 1,
                                                                 reviewedByDevice: [deviceTag]))
        let outbox = self.outbox!
        for event in [applied, decided, unresolved] {
            _ = try outbox.appendPending(event, code: code, epoch: "epoch-0")
        }
        try outbox.commit(ids: [applied.id, decided.id, unresolved.id], code: code)

        let coordinator = makeCoordinator(gateway, outbox: outbox)
        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.mode, .generationChanged)
        XCTAssertEqual(coordinator.pendingStarEventCount, 1, "套用過、決定過的不算「還沒傳回」")
        XCTAssertEqual(coordinator.phase, .locked, "還有 1 筆真的沒傳回：照樣告知家長")

        // 那一筆也有了結局：沒有東西要告知，直接啟用。
        extras.decided.record(unresolved.id, .skipped, day: ExtDay.day(for: now))
        await seedFamily(gateway, canonical: try exportLocal(world), extras: extras)
        let second = makeCoordinator(gateway, outbox: outbox)
        await second.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(second.pendingStarEventCount, 0)
        XCTAssertEqual(second.phase, .activated, "全部都有結局、內容沒差異：不出畫面、不要 PIN")
    }

    // MARK: - 8. 還不能啟用的兩種情況

    func testCreatorNotOn117YetCannotActivate() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: 1, decidedAt: now)
        await seedFamily(gateway, canonical: try exportLocal(world), extras: extras)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        guard case .failed = coordinator.phase else { return XCTFail("phase=\(coordinator.phase)") }
        XCTAssertEqual(coordinator.diagnostic, "not-ready-creator-not-117")
        let saves = await gateway.memberSaves
        XCTAssertTrue(saves.isEmpty)
    }

    func testRemovedMemberCannotActivate() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try exportLocal(world), rosterStatus: MemberRosterStatus.removed)
        await seedMyRecord(gateway, activation: nil)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        guard case .failed = coordinator.phase else { return XCTFail("phase=\(coordinator.phase)") }
        XCTAssertEqual(coordinator.diagnostic, "not-ready-removed", "被移除之後不可再寫入")
        let saves = await gateway.memberSaves
        XCTAssertTrue(saves.isEmpty)
    }

    /// 查不到自己的記錄（離線）時**絕不**猜：不捨棄、不寫記錄。
    func testUndecidedRecordLocationAbortsTheReview() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try canonicalWithoutLocalReward(world))
        await gateway.setErrorAlways("fetchMemberRecords",
                                     FamilyCloudError(code: .networkUnavailable, message: "offline"))
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        guard case .failed = coordinator.phase else { return XCTFail("phase=\(coordinator.phase)") }
        XCTAssertEqual(coordinator.diagnostic, "not-ready-offline")
        let saves = await gateway.memberSaves
        XCTAssertTrue(saves.isEmpty)
    }

    // MARK: - 9. 純函式：mode 與 activation

    func testModeMatchesTheSyncRouteDecision() {
        XCTAssertEqual(MemberActivationPlanner.mode(activation: nil, generation: 1, deviceTag: deviceTag),
                       .firstTime)
        let reviewed = MemberActivation(activatedAt: now, generation: 1, reviewedByDevice: [deviceTag])
        XCTAssertNil(MemberActivationPlanner.mode(activation: reviewed, generation: 1, deviceTag: deviceTag))
        XCTAssertEqual(MemberActivationPlanner.mode(activation: reviewed, generation: 2, deviceTag: deviceTag),
                       .generationChanged)
        let other = MemberActivation(activatedAt: now, generation: 1, reviewedByDevice: [otherDeviceTag])
        XCTAssertEqual(MemberActivationPlanner.mode(activation: other, generation: 1, deviceTag: deviceTag),
                       .secondDevice)
    }

    // MARK: - 10. 備份檔

    func testBackupFileNameAndFsyncWrite() throws {
        let url = try PreActivationBackup.write(Data("{}".utf8), code: code, now: now, in: backupDirectory)

        XCTAssertEqual(url.lastPathComponent, PreActivationBackup.fileName(code: code, now: now))
        XCTAssertTrue(url.lastPathComponent.hasSuffix(".json"))
        XCTAssertEqual(try Data(contentsOf: url), Data("{}".utf8))
        XCTAssertEqual(PreActivationBackup.files(in: backupDirectory), [url])
    }

    // MARK: - 測試世界

    private struct World {
        let container: ModelContainer
        let context: ModelContext
        let family: Family
        let child: UserProfile
        let localOnlyReward: Reward
        var profiles: [UserProfile] { family.profiles ?? [] }
    }

    private var backupDirectory: URL { tempRoot.appendingPathComponent("backups", isDirectory: true) }

    private func makeCoordinator(_ gateway: FakeFamilyCloudGateway,
                                 outbox: StarEventOutbox? = nil,
                                 backupDirectory: URL? = nil) -> MemberActivationCoordinator {
        MemberActivationCoordinator(
            code: code, gateway: gateway, deviceTag: deviceTag,
            outbox: outbox ?? self.outbox, defaults: defaults,
            backupDirectory: backupDirectory ?? self.backupDirectory,
            appVersion: "1.17", now: { [now] in now }
        )
    }

    private func makeWorld() throws -> World {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        context.insert(child)
        child.updatedAt = older
        // 單向期間這台新增的獎勵：canonical 沒有 → 「只有這台有」。
        let reward = Reward(family: family, title: "冰淇淋", iconName: "gift", cost: 10, tier: .small)
        context.insert(reward)
        reward.updatedAt = newer
        try context.save()
        return World(container: container, context: context, family: family,
                     child: child, localOnlyReward: reward)
    }

    private func exportLocal(_ world: World) throws -> FamilySnapshotData {
        FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
    }

    /// 建立者那邊的 canonical：沒有這台新增的獎勵（可選：也沒有只在這台的小孩）。
    private func canonicalWithoutLocalReward(_ world: World,
                                             excludingChild childId: UUID? = nil) throws -> FamilySnapshotData {
        let local = try exportLocal(world)
        let rewardId = world.localOnlyReward.id
        return FamilySnapshotData(
            version: local.version, exportedAt: older, familyName: local.familyName,
            levelDefinitions: local.levelDefinitions,
            taskTemplates: local.taskTemplates,
            rewards: local.rewards.filter { $0.id != rewardId },
            children: local.children.filter { childId == nil || $0.id != childId },
            tombstones: [], instances: local.instances, redemptions: local.redemptions,
            achievements: local.achievements, penalties: local.penalties,
            penaltyCapEnabled: local.penaltyCapEnabled, penaltyCap: local.penaltyCap,
            penaltySettingsUpdatedAt: local.penaltySettingsUpdatedAt,
            travelShareURL: nil, travelShareUpdatedAt: nil,
            travelShareGeneration: nil, travelOwnerRecordName: nil
        )
    }

    private func seedFamily(_ gateway: FakeFamilyCloudGateway,
                            canonical: FamilySnapshotData,
                            rosterStatus: String = MemberRosterStatus.active,
                            generation: Int64 = 1,
                            extras injected: FamilyRecordExtras? = nil) async {
        var extras = FamilyRecordExtras()
        if let injected {
            extras = injected
        } else {
            extras.syncState = ExtSyncState(on: true, generation: generation, decidedAt: now)
            extras.epoch = epoch
            extras.roster = FamilyRosterPayload(members: [
                FamilyRosterPayload.Member(memberId: me, recordName: memberName,
                                           status: rosterStatus, firstSeenAt: older)
            ])
        }
        var fields: [String: FamilyFieldValue] = [
            "familyCode": .string(code),
            "dataJSON": .data((try? JSONEncoder.snapshotEncoder.encode(canonical)) ?? Data()),
            "updatedAt": .date(older),
            "deviceName": .string("_seeded_device")
        ]
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: creator)
    }

    private func seedMyRecord(_ gateway: FakeFamilyCloudGateway,
                              activation: MemberActivation?,
                              discarded: DiscardList = DiscardList()) async {
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.activation = activation?.encoded()
        record.discardedJSON = discarded.isEmpty ? nil : discarded.encoded()
        record.modificationDate = older
        await gateway.setMemberRecord(record)
    }
}
