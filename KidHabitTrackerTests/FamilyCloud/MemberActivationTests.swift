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

    /// 實測前必修 C 第二輪的補充：§6.3 只在這台的小孩不同步（啟用之後記錄器也不替他記事件），所以啟用時寫進
    /// 成員記錄的事件裡**沒有**指到他的——不論目前世代或舊世代、扣星或其他。送出去的話建立者那邊沒有這個小孩，
    /// 事件只會以 heldForMissingChild 一直留在記錄上；舊世代的扣星還會被記成一筆沒有意義的略過。
    /// 畫面上的 N 照樣算進它們（它們確實不會補送）。
    ///
    /// 負向對照：`activationEvents` 拿掉 `excludedChildIds` 那一道 → 記錄上多出小寶的兩筆；
    /// `discardedEventCount` 拿掉 `excludedChildIds` 那一道 → N 從 2 變 1。兩種都讓這一支翻紅。
    func testLocalOnlyChildsEventsAreNotCarriedOntoTheRecord() async throws {
        let world = try makeWorld()
        let localKid = UserProfile(family: world.family, name: "小寶", role: .child, avatarName: "figure.child")
        world.context.insert(localKid)
        localKid.updatedAt = newer
        try world.context.save()
        let localKidId = localKid.id

        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try canonicalWithoutLocalReward(world, excludingChild: localKidId))
        await seedMyRecord(gateway, activation: nil)
        let localNow = memberEvent("adj:local-now", localKidId, 2, ep: epoch)
        let localOldSpend = memberEvent(StarEventSource.rewardSpend(redemptionId: UUID()), localKidId, -3,
                                        ep: "epoch-0")
        let sharedNow = memberEvent("adj:shared-now", world.child.id, 1, ep: epoch)
        try putInOutbox([localNow, localOldSpend, sharedNow], ep: epoch)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.report.localOnlyChildren.map(\.title), ["小寶"])
        XCTAssertEqual(coordinator.pendingStarEventCount, 2,
                       "小寶的兩筆不會送出，算進 N；另一個小孩目前世代的那一筆照常送出，不算")
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.phase, .activated)

        let saves = await gateway.memberSaves
        let events = StarEvent.decodeList(try XCTUnwrap(saves.last).starEventsJSON).events
        XCTAssertEqual(events.map(\.id), [sharedNow.id], "只在這台的小孩的事件一筆都不送")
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

    // MARK: - 7b. 實測前必修 C 第二輪（殘留二）：§6.5 捨棄時留下配對資訊

    /// §6.5 換世代啟用：舊世代的**扣星**不再丟掉，帶著捨棄標記（`discarded`）寫進成員記錄——建立者以略過結案，
    /// 家長之後按「拒絕」記的退回跟著略過（兌換內容已經合併進家庭資料，也不會淨多星）；舊世代的**退回**原樣留著
    /// （跟著扣星走）；其他舊世代事件照舊不送（畫面上的 N 只算真的被捨棄的）。outbox 照舊清空。
    ///
    /// 後半段把寫出去的記錄直接餵給建立者的帳本：捨棄的扣星以略過結案；建立者之後才記的退回（家長在建立者手機
    /// 按「拒絕」）也被略過——淨額 0。修正前（`events: []`）記錄上沒有扣星，退回找不到配對就照常退，淨多 4。
    ///
    /// 負向對照：`MemberActivationPlanner.activationEvents` 改成回空陣列（＝修正前）→ 這一支必紅。
    func testGenerationChangeKeepsOldDebitsMarkedDiscardedAndOldCreditsInTheRecord() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try exportLocal(world), generation: 2)
        await seedMyRecord(gateway, activation: MemberActivation(activatedAt: older, generation: 1,
                                                                 reviewedByDevice: [deviceTag]))
        let redemption = UUID()
        let otherRedemption = UUID()
        let oldSpend = memberEvent(StarEventSource.rewardSpend(redemptionId: redemption), world.child.id, -4, ep: "epoch-0")
        let oldRefund = memberEvent(StarEventSource.rewardRefund(redemptionId: otherRedemption), world.child.id, 3,
                                    ep: "epoch-0")
        let oldAward = memberEvent("adj:old-award", world.child.id, 2, ep: "epoch-0")
        try putInOutbox([oldSpend, oldRefund, oldAward], ep: "epoch-0")
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.mode, .generationChanged)
        XCTAssertEqual(coordinator.pendingStarEventCount, 2,
                       "真的會被捨棄的：扣星（以略過結案）與其他事件；退回會照常送出、跟著它的扣星走")
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.phase, .activated)

        let saves = await gateway.memberSaves
        let saved = try XCTUnwrap(saves.last)
        let events = StarEvent.decodeList(saved.starEventsJSON).events
        XCTAssertEqual(Set(events.map(\.id)), [oldSpend.id, oldRefund.id], "扣星與退回留下，其他舊世代事件不送")
        XCTAssertEqual(events.first { $0.id == oldSpend.id }?.discarded, true, "扣星帶著捨棄標記")
        XCTAssertEqual(events.first { $0.id == oldRefund.id }?.discarded, false, "退回原樣")
        // 1.17.1 第二輪（C）：⑤ 不再整檔清空——捨棄的那一筆（其他舊世代事件）移除，帶上記錄的兩筆留著，
        // 等建立者給了結局之後照常移除（記錄與 outbox 是同一批；記錄上那一份帶著捨棄標記、優先）。
        XCTAssertEqual(Set(outbox.committedEvents(code: code).map(\.id)), [oldSpend.id, oldRefund.id])
        XCTAssertEqual(saved.state, MemberRecordState.active, "有事件就不是 idle，建立者才會讀到它們")

        // 建立者那一側：家長之後在建立者手機按「拒絕」這筆兌換（退回是建立者記的、目前世代）。
        let creatorRefund = StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: redemption),
                                              child: world.child.id, dCur: 4, dTot: 0, ep: epoch,
                                              by: StarEvent.creatorAuthor, at: now, now: now)
        var baseRecord = FamilyRecordDTO(recordName: familyName)
        baseRecord.dataJSON = try JSONEncoder.snapshotEncoder.encode(try exportLocal(world))
        let base = try XCTUnwrap(ServerBaseline(serverRecord: baseRecord))
        let before = base.values[world.child.id]?.currentStars ?? -1
        let result = StarEventLedger.apply(StarApplyInput(
            base: base,
            candidates: events.map { DatedStarEvent(event: $0, serverSeenAt: now) }
                + [DatedStarEvent(event: creatorRefund, serverSeenAt: now)],
            epoch: epoch, now: now, knownChildIds: [world.child.id]))
        XCTAssertEqual(result.skippedDiscardedByMember.map(\.id), [oldSpend.id])
        XCTAssertEqual(result.skippedWithPairedDebit.map(\.id), [creatorRefund.id], "退回跟著捨棄的扣星略過")
        XCTAssertEqual(result.values[world.child.id]?.currentStars, before + 3,
                       "兌換＋拒絕淨額 0；另一筆舊兌換的退回（扣星早就直接進了家庭資料）照常退 3")
    }

    /// §6.4 同一個 Apple ID 的第二台（換世代之後第一台已經啟用、寫了目前世代的事件）：這台的檢視寫記錄時，
    /// 記錄上第一台已經送出的事件**留著**（修正前 `events: []` 會一起清掉——它們在第一台的 outbox 還在、
    /// 下一輪會補回，但第一台 §6.5 留下的捨棄扣星只在記錄上，清掉就回到殘留二）；這台自己的舊世代扣星加上標記。
    func testSecondDeviceReviewKeepsTheFirstDevicesEventsOnTheRecord() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try exportLocal(world), generation: 2)
        let firstDevicesCurrent = memberEvent("adj:first-device", world.child.id, 1, ep: epoch)
        let firstDevicesDiscard = memberEvent(StarEventSource.penaltyApply(penaltyId: UUID()), world.child.id, -2,
                                              ep: "epoch-0").markedDiscarded()
        await seedMyRecord(gateway,
                           activation: MemberActivation(activatedAt: older, generation: 2,
                                                        reviewedByDevice: [otherDeviceTag]),
                           events: [firstDevicesCurrent, firstDevicesDiscard])
        let mySpend = memberEvent(StarEventSource.rewardSpend(redemptionId: UUID()), world.child.id, -5, ep: "epoch-0")
        try putInOutbox([mySpend], ep: "epoch-0")
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.mode, .secondDevice)
        if coordinator.phase == .locked {
            coordinator.unlock()
            await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        }
        XCTAssertEqual(coordinator.phase, .activated)

        let saves = await gateway.memberSaves
        let events = StarEvent.decodeList(try XCTUnwrap(saves.last).starEventsJSON).events
        XCTAssertEqual(Set(events.map(\.id)), [firstDevicesCurrent.id, firstDevicesDiscard.id, mySpend.id])
        XCTAssertEqual(events.first { $0.id == firstDevicesCurrent.id }?.discarded, false, "目前世代的事件原樣")
        XCTAssertEqual(events.first { $0.id == firstDevicesDiscard.id }?.discarded, true)
        XCTAssertEqual(events.first { $0.id == mySpend.id }?.discarded, true)
    }

    // MARK: - 7c. 1.17.3（審查 P3-1）：§6 啟用寫入也開上傳視窗

    /// outbox 有 5,000 筆目前世代事件（整批超過 1 MB；測試的 memberId 短，一筆約 220 B）：§6 寫一窗（≤ 事件預算）、啟用照樣完成；沒送出的一筆都不從 outbox
    /// 移除（不是捨棄）；本機＝canonical＋完整的 4,500 筆；§6 不記 upAt（只有成員路線對記錄上的事件補記）。
    /// 修正前：§6 整批寫 → `limitExceeded` → `record-too-large`、畫面停在失敗，每次重試都一樣。
    func testActivationWithMoreThanAWindowWritesAWindowAndKeepsTheRest() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try exportLocal(world))
        await seedMyRecord(gateway, activation: nil)
        let backlog = bulkEvents(count: 5_000, child: world.child.id)
        let fullBytes = try XCTUnwrap(StarEvent.encodeList(backlog, encoder: MemberRecordCoder.encoder)).count
        XCTAssertGreaterThan(fullBytes, FamilySnapshotSizeCheck.recordLimitBytes, "前置：整批超過 1 MB")
        try bulkPutInOutbox(backlog)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated, "§6 照樣完成（\(coordinator.diagnostic ?? "-")）")
        let stored = await gateway.memberRecords[memberName]
        let record = try XCTUnwrap(stored)
        let json = try XCTUnwrap(record.starEventsJSON, "寫上去一窗")
        XCTAssertLessThanOrEqual(json.count, MemberRecordPlanner.uploadEventBytesCap, "事件 JSON ≤ 預算")
        let onRecord = StarEvent.decodeList(json).events
        XCTAssertFalse(onRecord.isEmpty)
        XCTAssertLessThan(onRecord.count, backlog.count, "一窗送不完")
        XCTAssertEqual(outbox.committedEvents(code: code).count, backlog.count, "沒送出的留在 outbox（不是捨棄，F2）")
        XCTAssertEqual(world.child.currentStars, backlog.count, "本機＝canonical（0）＋完整的 5,000 筆")
        XCTAssertTrue(outbox.allEvents(code: code).allSatisfy { $0.upAt == nil }, "§6 不記 upAt")
    }

    /// 同上，再加一筆舊世代、非配對的事件：只有它被移出 outbox（規則捨棄的）；被視窗延後的一筆都不少。
    /// `dropped` 改用「寫上去的 ∪ outbox」重算出的完整集合扣——以前用「寫上去的」扣，開了視窗就會把延後的當成捨棄。
    func testDeferredActivationEventsAreNotTreatedAsDiscarded() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try exportLocal(world))
        await seedMyRecord(gateway, activation: nil)
        let backlog = bulkEvents(count: 5_000, child: world.child.id)
        let oldOne = memberEvent("adj:old-generation", world.child.id, 2, ep: "epoch-0")
        try bulkPutInOutbox(backlog + [oldOne])
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated, "\(coordinator.diagnostic ?? "-")")
        let remaining = Set(outbox.committedEvents(code: code).map(\.id))
        XCTAssertEqual(remaining, Set(backlog.map(\.id)), "只有舊世代、非配對的那一筆被移出")
    }

    /// 舊世代的扣星（`rdm:x:spend`）是最新的一筆、排在視窗最後：它帶著捨棄標記、和退回一起**一定**寫上記錄。
    /// outbox 裡那一份沒有標記（標記是 `activationEvents` 當場加的），延後的話之後會以沒標記的舊世代扣星送出，
    /// 建立者改成上卡等確認（語意改變）。
    func testDiscardMarkedOldDebitIsAlwaysOnTheActivationRecord() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try exportLocal(world))
        await seedMyRecord(gateway, activation: nil)
        let backlog = bulkEvents(count: 5_000, child: world.child.id)
        let redemption = UUID()
        let spend = StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption), child: world.child.id,
                                      dCur: -4, dTot: 0, ep: "epoch-0", by: me, at: now, now: now)
        let refund = StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: redemption), child: world.child.id,
                                       dCur: 4, dTot: 0, ep: "epoch-0", by: me, at: now, now: now)
        try bulkPutInOutbox(backlog + [spend, refund])
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated, "\(coordinator.diagnostic ?? "-")")
        let stored = await gateway.memberRecords[memberName]
        let onRecord = StarEvent.decodeList(try XCTUnwrap(stored).starEventsJSON).events
        XCTAssertLessThan(onRecord.count, backlog.count + 2, "前置：視窗有延後東西")
        XCTAssertEqual(onRecord.first { $0.id == spend.id }?.discarded, true, "捨棄標記的扣星一定在記錄上")
        XCTAssertNotNil(onRecord.first { $0.id == refund.id }, "它的退回同進")
    }

    /// 第一次寫入 `serverRecordChanged`：較新的記錄上多了同一個 Apple ID 另一台的兩筆事件。重試照「另一台的 ∪ 這台的
    /// 4,500 筆」重算顯示，outbox 一筆不少。
    func testActivationConflictRetryRecomputesTheFullSet() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: try canonicalWithoutLocalReward(world))
        await seedMyRecord(gateway, activation: nil)
        let backlog = bulkEvents(count: 5_000, child: world.child.id)
        try bulkPutInOutbox(backlog)
        let coordinator = makeCoordinator(gateway)
        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.phase, .locked, "前置：有東西要捨棄（只有這台有的獎勵），停在 PIN")

        // 掃描之後、按下開始之前，同一個 Apple ID 的另一台寫了兩筆事件。
        let siblingEvents = [memberEvent("adj:sibling-1", world.child.id, 1, ep: epoch),
                             memberEvent("adj:sibling-2", world.child.id, 1, ep: epoch)]
        let current = await gateway.memberRecords[memberName]
        var newer = try XCTUnwrap(current)
        newer.starEventsJSON = StarEvent.encodeList(siblingEvents, encoder: MemberRecordCoder.encoder)
        newer.recordChangeTag = "sibling-wrote"
        await gateway.setMemberRecord(newer)

        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated, "\(coordinator.diagnostic ?? "-")")
        let stored = await gateway.memberRecords[memberName]
        let onRecord = Set(StarEvent.decodeList(try XCTUnwrap(stored).starEventsJSON).events.map(\.id))
        XCTAssertTrue(onRecord.isSuperset(of: siblingEvents.map(\.id)), "另一台的事件留在記錄上")
        XCTAssertEqual(outbox.committedEvents(code: code).count, backlog.count, "outbox 一筆不少")
        XCTAssertEqual(world.child.currentStars, backlog.count + siblingEvents.count,
                       "顯示＝canonical＋另一台的 2 筆＋這台完整的 5,000 筆")
    }

    // MARK: - 7d. 1.17.3（審查 P2-A）：§6 衝突重試以重讀到的 activation 為底

    /// §6.4 第二台（B3）的畫面開著時，同一個 Apple ID 的另一台改了記錄上的代號清單；按下開始、寫入衝突、重讀之後：
    /// (a) B2 剛「只清除這台」摘掉自己 → 寫上去的也沒有 B2（以前沿用掃描那一版，把 B2 寫回去，之後最後一台離開只摘自己、
    /// 留下帶事件的孤兒記錄）；(b) B4 剛完成 §6.4 → 寫上去的保留 B4（以前把它拿掉，B4 下一輪被迫重檢視）。
    func testActivationConflictRetryRebuildsTheReviewedDevicesFromTheFresherRecord() async throws {
        let cases: [(label: String, scanned: [String], fresher: [String])] = [
            ("兄弟剛離開", [otherDeviceTag, "tag-b2"], [otherDeviceTag]),
            ("兄弟剛加入", [otherDeviceTag], [otherDeviceTag, "tag-b4"]),
        ]
        for testCase in cases {
            let world = try makeWorld()
            let gateway = FakeFamilyCloudGateway()
            await seedFamily(gateway, canonical: try canonicalWithoutLocalReward(world))
            await seedMyRecord(gateway, activation: MemberActivation(activatedAt: older, generation: 1,
                                                                     reviewedByDevice: testCase.scanned.sorted()))
            let coordinator = makeCoordinator(gateway)
            await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
            XCTAssertEqual(coordinator.mode, .secondDevice, "前置（\(testCase.label)）")
            XCTAssertEqual(coordinator.phase, .locked, "前置（\(testCase.label)）：有東西要捨棄，停在 PIN")

            // 畫面開著的期間，另一台改了記錄上的代號清單（新的 recordChangeTag：這台按開始時的條件寫入會衝突）。
            let current = await gateway.memberRecords[memberName]
            var newer = try XCTUnwrap(current)
            newer.activation = MemberActivation(activatedAt: older, generation: 1,
                                                reviewedByDevice: testCase.fresher.sorted()).encoded()
            newer.recordChangeTag = "sibling-wrote"
            await gateway.setMemberRecord(newer)

            coordinator.unlock()
            await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

            XCTAssertEqual(coordinator.phase, .activated, "\(testCase.label)：\(coordinator.diagnostic ?? "-")")
            let writes = await gateway.callCount("saveMemberRecord")
            XCTAssertEqual(writes, 2, "前置（\(testCase.label)）：第一次衝突、重讀之後再寫")
            let stored = await gateway.memberRecords[memberName]
            let activation = try XCTUnwrap(MemberActivation.decode(stored?.activation))
            XCTAssertEqual(activation.reviewedByDevice, (testCase.fresher + [deviceTag]).sorted(),
                           "P2-A（\(testCase.label)）：照重讀到的那一版加上這台")
            XCTAssertEqual(activation.activatedAt, older, "沿用記錄上的 activatedAt")
            XCTAssertEqual(activation.generation, 1)
        }
    }

    /// 純函式：重讀到的那一版是這一代 → 加上這台；沒有 activation 或不是這一代 → 這一代只有這台。成員路線版本只在
    /// 那一版仍是這一代、仍有這台的代號時才用它，否則 nil（這一輪不寫）。
    func testConflictRetryActivationHelpers() {
        let fresher = MemberActivation(activatedAt: older, generation: 2, reviewedByDevice: ["b1", "b3"])
        XCTAssertEqual(MemberActivationPlanner.activationForConflictRetry(fresher: fresher, deviceTag: "me",
                                                                          generation: 2, now: now),
                       MemberActivation(activatedAt: older, generation: 2, reviewedByDevice: ["b1", "b3", "me"]))
        XCTAssertEqual(MemberActivationPlanner.activationForConflictRetry(fresher: nil, deviceTag: "me",
                                                                          generation: 2, now: now),
                       MemberActivation(activatedAt: now, generation: 2, reviewedByDevice: ["me"]))
        XCTAssertEqual(MemberActivationPlanner.activationForConflictRetry(fresher: fresher, deviceTag: "me",
                                                                          generation: 3, now: now),
                       MemberActivation(activatedAt: now, generation: 3, reviewedByDevice: ["me"]),
                       "換世代：舊世代的代號不帶過來")

        let mine = MemberActivation(activatedAt: older, generation: 2, reviewedByDevice: ["b3", "me"])
        XCTAssertEqual(MemberActivationPlanner.memberRouteActivationForConflictRetry(fresher: mine, generation: 2,
                                                                                     deviceTag: "me"), mine)
        XCTAssertNil(MemberActivationPlanner.memberRouteActivationForConflictRetry(fresher: fresher, generation: 2,
                                                                                   deviceTag: "me"), "沒有這台的代號")
        XCTAssertNil(MemberActivationPlanner.memberRouteActivationForConflictRetry(fresher: mine, generation: 3,
                                                                                   deviceTag: "me"), "不是這一代")
        XCTAssertNil(MemberActivationPlanner.memberRouteActivationForConflictRetry(fresher: nil, generation: 2,
                                                                                   deviceTag: "me"), "記錄不見了")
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
                              discarded: DiscardList = DiscardList(),
                              events: [StarEvent] = []) async {
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.activation = activation?.encoded()
        record.discardedJSON = discarded.isEmpty ? nil : discarded.encoded()
        record.starEventsJSON = events.isEmpty ? nil : StarEvent.encodeList(events, encoder: MemberRecordCoder.encoder)
        record.modificationDate = older
        await gateway.setMemberRecord(record)
    }

    private func memberEvent(_ src: String, _ child: UUID, _ delta: Int, ep: String) -> StarEvent {
        StarEvent.general(src: src, child: child, dCur: delta, dTot: max(delta, 0), ep: ep, by: me,
                          at: older, now: now)
    }

    /// 1.17.3（P3-1）：`count` 筆目前世代的 `adj:` +1，`at` 由舊到新每分鐘一筆（全部早於 `older`）。
    private func bulkEvents(count: Int, child: UUID) -> [StarEvent] {
        (0..<count).map { index in
            StarEvent.general(src: StarEventSource.adjustment(), child: child, dCur: 1, dTot: 1, ep: epoch, by: me,
                              at: older.addingTimeInterval(-Double(count - index) * 60), now: now)
        }
    }

    /// 一次寫進 outbox 熱檔（committed）：逐筆 `appendPending` 是每筆整檔重寫，幾千筆太慢。
    private func bulkPutInOutbox(_ events: [StarEvent]) throws {
        var file = StarEventOutboxFile(code: code, epoch: epoch)
        file.events = events.map { StoredStarEvent(event: $0, st: .committed) }
        try FileManager.default.createDirectory(at: outbox.directory, withIntermediateDirectories: true)
        try StarEventOutbox.writeAtomicallyWithFsync(try StarEventOutbox.encoder.encode(file),
                                                     to: outbox.fileURL(code: code))
    }

    private func putInOutbox(_ events: [StarEvent], ep: String) throws {
        for event in events { _ = try outbox.appendPending(event, code: code, epoch: ep) }
        try outbox.commit(ids: Set(events.map(\.id)), code: code)
    }
}
