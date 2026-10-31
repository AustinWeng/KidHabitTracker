import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.1：§6 啟用時「保留這台多出的星星」。
///
/// 回報情境：成員手機在 1.16 單向期間加的星星只在本機（寫回被拒），升 1.17 後按「我知道了，開始雙向同步」，
/// `applyCanonicalWins` 把星星整筆改成建立者裝置的舊值。修法不改 canonicalWins 的仲裁，而是把多出的差額
/// 記成一筆 `adj:` 事件（id 可重現）跟著啟用事件寫進成員記錄，建立者照一般事件套用；這台立刻重算顯示。
///
/// 用 `FakeFamilyCloudGateway` 把整條路跑完，斷言對外行為：成員記錄上的事件、本機星星、重跑不重複。
@MainActor
final class MemberActivationKeepStarsTests: XCTestCase {

    private let code = "KEEPSTAR01"
    private let creator = "_creator_A"
    private let me = "_member_A"
    private let epoch = "epoch-1"
    private var familyName: String { "family-\(code)" }
    private var memberName: String { "family-\(code)-m-\(me)" }
    private let deviceTag = "aabbccdd"
    private let otherDeviceTag = "11223344"

    private let now = Date(timeIntervalSinceReferenceDate: 780_000_000)
    private var older: Date { now.addingTimeInterval(-7200) }
    private var newer: Date { now.addingTimeInterval(-600) }

    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName: String!
    nonisolated(unsafe) private var tempRoot: URL!
    nonisolated(unsafe) private var outbox: StarEventOutbox!

    override func setUp() async throws {
        suiteName = "MemberActivationKeepStarsTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemberActivationKeepStarsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: tempRoot.appendingPathComponent("outbox", isDirectory: true))
        StarEventRecorder.shared.configure(outbox: outbox, defaults: defaults)
        StarEventRecorder.shared.deactivate(code: code)
    }

    override func tearDown() async throws {
        StarEventRecorder.shared.deactivate(code: code)
        StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard)
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempRoot)
    }

    // MARK: - (a) 保留開：一筆 adj dCur=5 dTot=10，本機立刻是 42／60

    func testKeepOnRecordsTheExtraAsOneAdjustmentAndShowsItRightAway() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (42, 60), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = try await seededGateway(world)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.phase, .locked, "有星星差異 → 要家長 PIN")
        XCTAssertTrue(coordinator.offersKeepLocalStars)
        XCTAssertTrue(coordinator.keepLocalStars, "預設開（建議）")
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.phase, .activated)

        let events = try await recordedEvents(gateway)
        XCTAssertEqual(events.count, 1, "\(events.map(\.src))")
        let keep = try XCTUnwrap(events.first)
        XCTAssertTrue(keep.src.hasPrefix("adj:"), keep.src)
        XCTAssertEqual(keep.child, kid.id)
        XCTAssertEqual(keep.dCur, 5)
        XCTAssertEqual(keep.dTot, 10)
        XCTAssertEqual(keep.ep, epoch, "目前世代：建立者照一般事件套用")
        XCTAssertEqual(keep.by, me)
        XCTAssertFalse(keep.discarded)
        XCTAssertEqual(keep.id, MemberActivationPlanner.keepLocalStarsEventId(
            code: code, me: me, childId: kid.id, epoch: epoch, generation: 1))

        // 啟用完成當下就看得到 42／60（不用等下一輪同步），時鐘照 canonical（§4.3，不會被判成 §4.8 差異）。
        XCTAssertEqual(kid.currentStars, 42)
        XCTAssertEqual(kid.totalStarsEarned, 60)
        XCTAssertEqual(kid.starsUpdatedAt, older)

        // 下一輪同步的 ⑥a 重算（伺服器基準 ＋ 記錄上的事件）算出同一個值——不會又被拉回 37。
        let next = try await nextRoundDisplayValue(gateway, events: events, childId: kid.id)
        XCTAssertEqual(next.currentStars, 42)
        XCTAssertEqual(next.totalStarsEarned, 60)
    }

    // MARK: - (b) 保留關：37／50、沒有事件

    func testKeepOffAlignsToTheFamilyDataWithoutAnyEvent() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (42, 60), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = try await seededGateway(world)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        coordinator.unlock()
        coordinator.keepLocalStars = false
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated)
        let events = try await recordedEvents(gateway)
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(kid.currentStars, 37)
        XCTAssertEqual(kid.totalStarsEarned, 50)
    }

    // MARK: - (c) 這台比較少：不論開關都沒有事件、以家庭資料為準

    func testFewerStarsOnThisDeviceNeverProduceAnEvent() async throws {
        for keep in [true, false] {
            StarEventRecorder.shared.deactivate(code: code)
            try? outbox.clear(code: code)
            let world = try makeWorld([Kid(name: "小倢", local: (30, 50), canonical: (37, 50))])
            let kid = world.kids[0]
            let gateway = try await seededGateway(world)
            let coordinator = makeCoordinator(gateway)

            await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
            XCTAssertEqual(coordinator.report.starDiffs.count, 1)
            XCTAssertFalse(coordinator.offersKeepLocalStars, "沒有多出的星星就不給這個選項")
            coordinator.unlock()
            coordinator.keepLocalStars = keep
            await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

            XCTAssertEqual(coordinator.phase, .activated)
            let events = try await recordedEvents(gateway)
            XCTAssertTrue(events.isEmpty, "keep=\(keep)：只補、絕不扣")
            XCTAssertEqual(kid.currentStars, 37, "keep=\(keep)")
        }
    }

    // MARK: - (d) 重跑啟用不會多出第二筆同 id 事件

    /// 同一個協調器再按一次「開始」（或畫面重進）：事件 id 可重現，記錄上永遠只有一筆。
    func testRunningTheActivationAgainKeepsASingleEvent() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (42, 60), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = try await seededGateway(world)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        let firstEvents = try await recordedEvents(gateway)
        let firstId = try XCTUnwrap(firstEvents.first?.id)
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated)
        // 第二次算出來的內容和記錄上一模一樣時 planner 會略過寫入；不論寫或不寫，伺服器上的記錄都只有這一筆。
        let saves = await gateway.memberSaves
        for save in saves {
            XCTAssertEqual(StarEvent.decodeList(save.starEventsJSON).events.map(\.id), [firstId],
                           "每一次寫入都只帶同一筆（同 id、只有一筆）")
        }
        let stored = await gateway.memberRecords[memberName]
        let events = StarEvent.decodeList(stored?.starEventsJSON).events
        XCTAssertEqual(events.map(\.id), [firstId])
        XCTAssertEqual(events.first?.dCur, 5)
        XCTAssertEqual(kid.currentStars, 42, "不會變成 47")
        XCTAssertEqual(kid.totalStarsEarned, 60)
    }

    /// ④ 寫記錄失敗（本機已經對齊成 37）：保留事件先落在 outbox，下一次自動啟用（報告已經是空的）
    /// 從 outbox 帶上記錄——家長的選擇不會因為一次網路錯誤消失，也不會多一筆。
    func testRecordWriteFailureKeepsTheChoiceForTheNextAttempt() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (42, 60), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = try await seededGateway(world)
        await gateway.setErrorOnce("saveMemberRecord",
                                   FamilyCloudError(code: .networkUnavailable, message: "Fake offline"))
        let first = makeCoordinator(gateway)

        await first.prepare(family: world.family, profiles: world.profiles, context: world.context)
        first.unlock()
        await first.activate(family: world.family, profiles: world.profiles, context: world.context)
        guard case .failed = first.phase else { return XCTFail("④ 失敗要停在 .failed，phase=\(first.phase)") }
        // 1.17.1 第二輪（C）：③ 對齊之後立刻把保留事件加回來（37 ＋ 5），記錄器也已經在記。
        XCTAssertEqual(kid.currentStars, 42, "③ 已經對齊，③b 立刻重算成 canonical ＋ 保留事件")
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "③b 之後就在記事件，不必等 ④")
        let keepId = MemberActivationPlanner.keepLocalStarsEventId(code: code, me: me, childId: kid.id,
                                                                   epoch: epoch, generation: 1)
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [keepId], "保留事件已經落在 outbox")

        let second = makeCoordinator(gateway)
        await second.prepare(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(second.phase, .activated, "本機已經是 canonical → 報告是空的 → 直接啟用")
        let events = try await recordedEvents(gateway)
        XCTAssertEqual(events.map(\.id), [keepId])
        XCTAssertEqual(events.first?.dCur, 5)
        XCTAssertEqual(events.first?.dTot, 10)
        XCTAssertEqual(kid.currentStars, 42)
        XCTAssertEqual(kid.totalStarsEarned, 60)
        // 第二輪（C）：⑤ 不再整檔清空——帶上記錄的那一筆留著，等建立者套用或決定之後照常移除（I5）。
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [keepId])
    }

    // MARK: - 1.17.1 第二輪 C：啟用順序與失敗處理

    /// C 的規格測試：④ 寫記錄失敗之後，記錄器已經在記（③b 啟用），小孩在重試之前又完成一個任務（awardPoints +3）
    /// ＝一筆事件，不是直接改值。重試時淨差額＝45 −（37 ＋ 5 ＋ 3）＝ 0：沒有新的保留事件，記錄上是 K（+5）與賺星事件，
    /// 顯示 45。
    func testStarsEarnedAfterARecordFailureBecomeEventsAndTheRetryAddsNoNewKeep() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (42, 60), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = try await seededGateway(world)
        await gateway.setErrorOnce("saveMemberRecord",
                                   FamilyCloudError(code: .networkUnavailable, message: "Fake offline"))
        let first = makeCoordinator(gateway)
        await first.prepare(family: world.family, profiles: world.profiles, context: world.context)
        first.unlock()
        await first.activate(family: world.family, profiles: world.profiles, context: world.context)
        guard case .failed = first.phase else { return XCTFail("④ 失敗要停在 .failed，phase=\(first.phase)") }
        XCTAssertEqual(kid.currentStars, 42)

        let task = TaskInstance(makeupFor: kid, title: "收玩具", pointValue: 3, date: now)
        world.context.insert(task)
        XCTAssertTrue(PointsService.awardPoints(for: task, child: kid))
        try world.context.save()
        StarEventRecorder.shared.commit()
        XCTAssertEqual(kid.currentStars, 45)
        let keepId = MemberActivationPlanner.keepLocalStarsEventId(code: code, me: me, childId: kid.id,
                                                                   epoch: epoch, generation: 1)
        let committed = outbox.committedEvents(code: code)
        XCTAssertEqual(committed.count, 2, "保留事件 ＋ 賺星事件：\(committed.map(\.src))")
        let earned = try XCTUnwrap(committed.first { $0.id != keepId })
        XCTAssertEqual(earned.dCur, 3)

        let second = makeCoordinator(gateway)
        await second.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(second.report.starDiffs.isEmpty, "淨差額 0：\(second.report.starDiffs)")
        XCTAssertFalse(second.offersKeepLocalStars)
        // 補救任務的實例只在這台（「只有這台有」那一區，和星星無關）：照常要家長看過再開始。
        if second.phase == .locked {
            second.unlock()
            await second.activate(family: world.family, profiles: world.profiles, context: world.context)
        }
        XCTAssertEqual(second.phase, .activated)
        let events = try await recordedEvents(gateway)
        XCTAssertEqual(Set(events.map(\.id)), [keepId, earned.id], "K 與賺星事件；沒有新的保留事件")
        XCTAssertEqual(kid.currentStars, 45)
        XCTAssertEqual(kid.totalStarsEarned, 63)
    }

    /// F11：保留事件寫不進 outbox → 中止啟用、回報錯誤，**本機沒動**（還是 42、沒有對齊）、不寫記錄、不啟用記錄器；
    /// 下一次檢視照樣看得到差額、照樣提供保留。
    func testKeepEventOutboxFailureAbortsBeforeAligning() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (42, 60), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = try await seededGateway(world)
        // outbox 資料夾的位置被一個「檔案」佔住 → 寫入一定失敗。
        let blocked = tempRoot.appendingPathComponent("blocked-outbox")
        try Data("not a directory".utf8).write(to: blocked)
        let broken = MemberActivationCoordinator(
            code: code, gateway: gateway, deviceTag: deviceTag,
            outbox: StarEventOutbox(directory: blocked), defaults: defaults, backupDirectory: backupDirectory,
            appVersion: "1.17.1", now: { [now] in now })

        await broken.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(broken.offersKeepLocalStars)
        broken.unlock()
        await broken.activate(family: world.family, profiles: world.profiles, context: world.context)

        guard case .failed = broken.phase else { return XCTFail("要停在 .failed，phase=\(broken.phase)") }
        XCTAssertEqual(broken.diagnostic, "keep-outbox")
        XCTAssertEqual(kid.currentStars, 42, "③ 沒有做：本機一個位元都沒動")
        XCTAssertEqual(kid.totalStarsEarned, 60)
        let saves = await gateway.memberSaves
        XCTAssertTrue(saves.isEmpty, "不進 ④")
        XCTAssertFalse(StarEventRecorder.shared.isRecording)

        let retry = makeCoordinator(gateway)
        await retry.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(retry.report.starDiffs.first?.keepCurrentDelta, 5, "差額還在")
        XCTAssertTrue(retry.offersKeepLocalStars, "照樣提供保留")
    }

    /// C：成員路線判定「還要檢視」時，只有「③ 已經對齊、以目前世代啟用了記錄器、只差 ④」才繼續記。
    func testRecorderKeepsRecordingOnlyWhileTheCurrentGenerationAwaitsItsRecord() {
        let role = FamilySyncRoute.member.diagnosticName
        let current = MemberSyncState(epoch: epoch, generation: 1, by: me, role: role, activated: true)
        XCTAssertTrue(MemberActivationPlanner.keepsRecordingWhileAwaitingRecord(current, epoch: epoch, generation: 1))
        XCTAssertFalse(MemberActivationPlanner.keepsRecordingWhileAwaitingRecord(nil, epoch: epoch, generation: 1),
                       "從來沒啟用過（第一次、第二台）")
        var off = current
        off.activated = false
        XCTAssertFalse(MemberActivationPlanner.keepsRecordingWhileAwaitingRecord(off, epoch: epoch, generation: 1),
                       "家長按了「暫時不要」")
        XCTAssertFalse(MemberActivationPlanner.keepsRecordingWhileAwaitingRecord(current, epoch: epoch, generation: 2),
                       "換世代之前的舊記錄器")
        XCTAssertFalse(MemberActivationPlanner.keepsRecordingWhileAwaitingRecord(current, epoch: "epoch-2", generation: 1))
        let creator = MemberSyncState(epoch: epoch, generation: 1, by: StarEvent.creatorAuthor,
                                      role: FamilySyncRoute.creator.diagnosticName, activated: true)
        XCTAssertFalse(MemberActivationPlanner.keepsRecordingWhileAwaitingRecord(creator, epoch: epoch, generation: 1))
    }

    // MARK: - Codex 審查修正：重試不覆寫第一次的保留事件

    /// 第一次啟用把 42 對齊成 37、留下 +5／+10 之後 ④ 失敗；小孩又賺了 3 顆（本機 40），家長再進 §6 時
    /// 重新掃描的差額是 +3。保留事件 id 可重現，**不能**把第一次家長同意的 +5 蓋成 +3——沿用既有那一筆、
    /// 不產生新事件；寫上記錄的是 +5，本機重算成 37 ＋ 5。
    func testRetryKeepsTheFirstApprovedKeepEventInsteadOfOverwritingIt() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (40, 53), canonical: (37, 50))])
        let kid = world.kids[0]
        let first = try putFirstAttemptKeepEvent(for: kid.id)
        let gateway = try await seededGateway(world)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        // 1.17.1 第二輪（A）：差額扣掉 outbox 裡已經有的保留事件——開始後是 37 ＋ 5 ＝ 42，本機 40 沒有多出來的：
        // 淨差額 ≤ 0 不列、沒有新的保留，沒有東西要問就直接啟用。（修正前這裡釘的是「本機 − canonical」＝ +3。）
        XCTAssertTrue(coordinator.report.starDiffs.isEmpty, "\(coordinator.report.starDiffs)")
        XCTAssertFalse(coordinator.offersKeepLocalStars)
        if coordinator.phase == .locked { coordinator.unlock() }
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.phase, .activated)
        let events = try await recordedEvents(gateway)
        XCTAssertEqual(events.map(\.id), [first.id], "只有一筆")
        XCTAssertEqual(events.first?.dCur, 5, "帶的是第一次的 +5，不是重算的 +3")
        XCTAssertEqual(events.first?.dTot, 10)
        XCTAssertEqual(kid.currentStars, 42)
        XCTAssertEqual(kid.totalStarsEarned, 60)
    }

    /// 同一個情境、這一次 ④ 又失敗：outbox 裡仍然是那一筆 committed 的 +5，沒有被覆寫、也沒有多一筆。
    func testRetryWithAnotherRecordFailureLeavesTheCommittedKeepEventUntouched() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (40, 53), canonical: (37, 50))])
        let kid = world.kids[0]
        let first = try putFirstAttemptKeepEvent(for: kid.id)
        let gateway = try await seededGateway(world)
        await gateway.setErrorOnce("saveMemberRecord",
                                   FamilyCloudError(code: .networkUnavailable, message: "Fake offline"))
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        // 1.17.1 第二輪（A）：淨差額 40 −（37 ＋ 5）≤ 0 → 報告是空的 → prepare 直接啟用，這一次的 ④ 就是那一次失敗。
        if coordinator.phase == .locked {
            coordinator.unlock()
            await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        }

        guard case .failed = coordinator.phase else { return XCTFail("④ 失敗要停在 .failed，phase=\(coordinator.phase)") }
        let stored = outbox.allEvents(code: code)
        XCTAssertEqual(stored.map(\.event.id), [first.id], "只有一筆")
        XCTAssertEqual(stored.first?.event.dCur, 5)
        XCTAssertEqual(stored.first?.event.dTot, 10)
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [first.id], "仍是 committed")
    }

    // MARK: - 1.17.1 第二輪 A：掃描差額扣掉啟用後仍留在記錄上的自己事件

    /// F3：④ 失敗之後本機已經是 37 ＋ 保留的 5 ＝ 42，小孩又賺了 3 顆（記錄器沒在記的那段）＝ 45。重新掃描的淨差額
    /// 只有真正新增的 3（不是「本機 − canonical」的 8，那會把 outbox 裡的 +5 再算一次）。
    func testRetryScanCountsOnlyTheStarsAddedAfterTheKeepEvent() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (45, 63), canonical: (37, 50))])
        let kid = world.kids[0]
        _ = try putFirstAttemptKeepEvent(for: kid.id)
        let gateway = try await seededGateway(world)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        let diff = try XCTUnwrap(coordinator.report.starDiffs.first)
        XCTAssertEqual(diff.afterStars, 42, "開始後的值＝37 ＋ outbox 裡的保留 5")
        XCTAssertEqual(diff.afterTotal, 60)
        XCTAssertEqual(diff.keepCurrentDelta, 3, "淨差額＝45 − 42")
        XCTAssertEqual(diff.keepTotalDelta, 3, "累積淨差額＝63 − 60")
        XCTAssertTrue(coordinator.offersKeepLocalStars)
    }

    /// F10：同一個 Apple ID 的第二台（§6.4），記錄上已經有第一台的保留事件 K（+5），本機鏡射到 42。
    /// 開始後的值＝37 ＋ 5 ＝ 42，和本機一樣：不列星星差異、不寫「會變成 37 顆」，沒有東西要問就直接啟用。
    func testSecondDeviceWithTheFirstDevicesKeepEventShowsNoStarDiff() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (42, 60), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: world.canonical)
        let firstDevicesKeep = StarEvent.general(
            src: MemberActivationPlanner.keepLocalStarsSource(code: code, me: me, childId: kid.id,
                                                              epoch: epoch, generation: 1),
            child: kid.id, dCur: 5, dTot: 10, ep: epoch, by: me, at: older, now: now)
        await seedMyRecord(gateway,
                           activation: MemberActivation(activatedAt: older, generation: 1,
                                                        reviewedByDevice: [otherDeviceTag]),
                           events: [firstDevicesKeep])
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(coordinator.mode, .secondDevice)
        XCTAssertTrue(coordinator.report.starDiffs.isEmpty, "\(coordinator.report.starDiffs)")
        XCTAssertEqual(coordinator.phase, .activated, "沒有差異：不打擾家長")
        let events = try await recordedEvents(gateway)
        XCTAssertEqual(events.map(\.id), [firstDevicesKeep.id], "沒有多一筆保留事件")
        XCTAssertEqual(kid.currentStars, 42)
        XCTAssertEqual(kid.totalStarsEarned, 60)
    }

    // MARK: - (e) 兩個小孩一多一少：只有多的那位有事件

    func testOnlyTheChildWithExtraStarsGetsAnEvent() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (42, 60), canonical: (37, 50)),
                                   Kid(name: "沛沛", local: (30, 40), canonical: (37, 50))])
        let more = world.kids[0], fewer = world.kids[1]
        let gateway = try await seededGateway(world)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.report.starDiffs.count, 2)
        XCTAssertTrue(coordinator.offersKeepLocalStars)
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        let events = try await recordedEvents(gateway)
        XCTAssertEqual(events.map(\.child), [more.id])
        XCTAssertEqual(events.first?.dCur, 5)
        XCTAssertEqual(events.first?.dTot, 10)
        XCTAssertEqual(more.currentStars, 42)
        XCTAssertEqual(more.totalStarsEarned, 60)
        XCTAssertEqual(fewer.currentStars, 37)
        XCTAssertEqual(fewer.totalStarsEarned, 50)
    }

    // MARK: - §6.4 第二台：淨差額 0 就不給（1.17.1 第二輪 B 起三種檢視都可能給）

    /// 同一個 Apple ID 的第二台（§6.4）：記錄上已經帶著第一台的事件、本機值又是鏡射來的重算值——
    /// 淨差額（本機 − canonical − 留著的事件）是 0：不給保留、不多一筆（B 測試 (3)）。
    func testSecondDeviceIsNotOfferedToKeepStars() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (42, 60), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: world.canonical)
        let firstDevices = StarEvent.general(src: "adj:first-device", child: kid.id, dCur: 5, dTot: 10,
                                             ep: epoch, by: me, at: older, now: now)
        await seedMyRecord(gateway,
                           activation: MemberActivation(activatedAt: older, generation: 1,
                                                        reviewedByDevice: [otherDeviceTag]),
                           events: [firstDevices])
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.mode, .secondDevice)
        XCTAssertFalse(coordinator.offersKeepLocalStars)
        if coordinator.phase == .locked {
            coordinator.unlock()
            await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        }
        let events = try await recordedEvents(gateway)
        XCTAssertEqual(events.map(\.id), [firstDevices.id], "沒有多一筆保留事件")
    }

    // MARK: - 1.17.1 第二輪 B：§6.4／§6.5 也提供保留，淨差額折進新的保留事件

    /// B 測試 (1)：第一次啟用留下的保留事件 K（+5／+10）還沒被建立者套用，Austin 就加了 generation（換世代）。
    /// §6.5：K 是舊世代、會被丟掉，所以淨差額**不扣**它——本機 45 ＝ 37 ＋ K 5 ＋ 換世代前直接改值的 3，
    /// 新的保留事件一筆 +8 把兩者折回；開始後顯示仍是 45。同一個協調器再按一次開始，不多一筆。
    func testGenerationChangeFoldsTheUnappliedKeepEventIntoANewOne() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (45, 63), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: world.canonical, generation: 2, epoch: "epoch-2")
        let oldKeep = StarEvent.general(
            src: MemberActivationPlanner.keepLocalStarsSource(code: code, me: me, childId: kid.id,
                                                              epoch: epoch, generation: 1),
            child: kid.id, dCur: 5, dTot: 10, ep: epoch, by: me, at: older, now: now)
        try outbox.appendPending(oldKeep, code: code, epoch: epoch)
        try outbox.commit(ids: [oldKeep.id], code: code)
        await seedMyRecord(gateway,
                           activation: MemberActivation(activatedAt: older, generation: 1,
                                                        reviewedByDevice: [deviceTag]),
                           events: [oldKeep])
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.mode, .generationChanged)
        XCTAssertTrue(coordinator.offersKeepLocalStars, "§6.5 也給保留（F1）")
        let diff = try XCTUnwrap(coordinator.report.starDiffs.first)
        XCTAssertEqual(diff.keepCurrentDelta, 8, "舊世代的 K 會被丟掉：不扣，效果折進新的一筆")
        XCTAssertEqual(diff.keepTotalDelta, 13)
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.phase, .activated)

        let newKeepId = MemberActivationPlanner.keepLocalStarsEventId(code: code, me: me, childId: kid.id,
                                                                      epoch: "epoch-2", generation: 2)
        let events = try await recordedEvents(gateway)
        XCTAssertEqual(events.map(\.id), [newKeepId], "舊的 K 不送（換世代捨棄），新的一筆帶著全部差額")
        XCTAssertEqual(events.first?.dCur, 8)
        XCTAssertEqual(events.first?.dTot, 13)
        XCTAssertEqual(events.first?.ep, "epoch-2")
        XCTAssertEqual(kid.currentStars, 45, "顯示值不變")
        XCTAssertEqual(kid.totalStarsEarned, 63)

        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        let saves = await gateway.memberSaves
        for save in saves {
            XCTAssertEqual(StarEvent.decodeList(save.starEventsJSON).events.map(\.id), [newKeepId], "重跑不多一筆")
        }
        XCTAssertEqual(kid.currentStars, 45)
    }

    /// 審查 P2-1：§6.5 掃描之後、家長按開始之前，建立者在舊世代卡上對這台的舊保留事件 K 按了［套用］並發布（K 進 A、
    /// canonical 42）。開始之前重讀家庭記錄、重新掃描：K 已經在家庭資料裡，淨差額 0，不再折一筆 K′——canonical 不會變成
    /// 37 ＋ 2K。
    func testCreatorAppliesTheOldKeepEventWhileTheReviewIsOpenSoNothingIsAddedTwice() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (42, 60), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: world.canonical, generation: 2, epoch: "epoch-2")
        let oldKeep = StarEvent.general(
            src: MemberActivationPlanner.keepLocalStarsSource(code: code, me: me, childId: kid.id,
                                                              epoch: epoch, generation: 1),
            child: kid.id, dCur: 5, dTot: 10, ep: epoch, by: me, at: older, now: now)
        try outbox.appendPending(oldKeep, code: code, epoch: epoch)
        try outbox.commit(ids: [oldKeep.id], code: code)
        await seedMyRecord(gateway,
                           activation: MemberActivation(activatedAt: older, generation: 1,
                                                        reviewedByDevice: [deviceTag]),
                           events: [oldKeep])
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.report.starDiffs.first?.keepCurrentDelta, 5, "前置：掃描時 K 還沒被套用，會折進 K′")

        // 家長還停在清單上：建立者在舊世代卡上對 K 按［套用］並發布。
        let afterApply = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        await seedFamily(gateway, canonical: afterApply, generation: 2, epoch: "epoch-2", applied: [oldKeep.id])

        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.phase, .activated)
        XCTAssertTrue(coordinator.report.starDiffs.isEmpty, "重新掃描：K 已經在家庭資料裡，淨差額 0")
        let events = try await recordedEvents(gateway)
        XCTAssertFalse(events.contains { $0.ep == "epoch-2" && $0.src.hasPrefix("adj:") },
                       "沒有新的保留事件 K′：\(events.map(\.src))")
        XCTAssertEqual(kid.currentStars, 42, "canonical 42（＝37 ＋ K），不是 47")
        XCTAssertEqual(kid.totalStarsEarned, 60)
    }

    /// B 測試 (4)：名單 pending 30 天，這台累積了 20 筆一般事件（都沒被套用），然後換世代。§6.5 把它們丟掉，
    /// 星星由一筆保留事件折回總量（+20），不是靜默消失（H1）。
    func testGenerationChangeFoldsEventsAccumulatedWhileTheRosterWasPending() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (57, 70), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: world.canonical, generation: 2, epoch: "epoch-2",
                         rosterStatus: MemberRosterStatus.pending)
        let start = now.addingTimeInterval(-30 * 86_400)
        let pendingEvents = (0 ..< 20).map { day in
            StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 1, dTot: 1, ep: epoch,
                              by: me, at: start.addingTimeInterval(Double(day) * 86_400), now: now)
        }
        for event in pendingEvents { try outbox.appendPending(event, code: code, epoch: epoch) }
        try outbox.commit(ids: Set(pendingEvents.map(\.id)), code: code)
        await seedMyRecord(gateway,
                           activation: MemberActivation(activatedAt: older, generation: 1,
                                                        reviewedByDevice: [deviceTag]),
                           events: pendingEvents)
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.mode, .generationChanged)
        XCTAssertEqual(coordinator.pendingStarEventCount, 20)
        XCTAssertEqual(coordinator.report.starDiffs.first?.keepCurrentDelta, 20)
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        let events = try await recordedEvents(gateway)
        XCTAssertEqual(events.count, 1, "20 筆舊世代事件不送，由一筆保留事件代表")
        XCTAssertEqual(events.first?.dCur, 20)
        XCTAssertEqual(events.first?.dTot, 20)
        XCTAssertEqual(kid.currentStars, 57)
        XCTAssertEqual(kid.totalStarsEarned, 70)
        XCTAssertTrue(Set(outbox.committedEvents(code: code).map(\.id)).isDisjoint(with: Set(pendingEvents.map(\.id))),
                      "被丟掉的舊世代事件從 outbox 移除，不會再被送出（否則建立者那邊會再出一張舊世代卡）")
    }

    /// §6.4 第二台這台**真的**比較多（第一台的 K 之外又多了 3）：給保留，只補淨差額 3，序號避開 K 的 id。
    func testSecondDeviceWithGenuinelyExtraStarsKeepsOnlyTheNetDifference() async throws {
        let world = try makeWorld([Kid(name: "小倢", local: (45, 63), canonical: (37, 50))])
        let kid = world.kids[0]
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: world.canonical)
        let firstDevicesKeep = StarEvent.general(
            src: MemberActivationPlanner.keepLocalStarsSource(code: code, me: me, childId: kid.id,
                                                              epoch: epoch, generation: 1),
            child: kid.id, dCur: 5, dTot: 10, ep: epoch, by: me, at: older, now: now)
        await seedMyRecord(gateway,
                           activation: MemberActivation(activatedAt: older, generation: 1,
                                                        reviewedByDevice: [otherDeviceTag]),
                           events: [firstDevicesKeep])
        let coordinator = makeCoordinator(gateway)

        await coordinator.prepare(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(coordinator.mode, .secondDevice)
        XCTAssertTrue(coordinator.offersKeepLocalStars)
        coordinator.unlock()
        await coordinator.activate(family: world.family, profiles: world.profiles, context: world.context)

        let events = try await recordedEvents(gateway)
        let second = MemberActivationPlanner.keepLocalStarsEventId(code: code, me: me, childId: kid.id,
                                                                   epoch: epoch, generation: 1, index: 1)
        XCTAssertEqual(Set(events.map(\.id)), [firstDevicesKeep.id, second], "第一台那一筆原樣，新的一筆用下一個序號")
        XCTAssertEqual(events.first { $0.id == second }?.dCur, 3)
        XCTAssertEqual(events.first { $0.id == second }?.dTot, 3)
        XCTAssertEqual(kid.currentStars, 45)
        XCTAssertEqual(kid.totalStarsEarned, 63)
    }

    // MARK: - 純函式：事件 id

    func testKeepEventIdIsReproducibleAndScopedPerMemberChildAndGeneration() {
        let kid = UUID(), other = UUID()
        let id = MemberActivationPlanner.keepLocalStarsEventId(code: code, me: me, childId: kid,
                                                               epoch: epoch, generation: 1)
        XCTAssertEqual(id, MemberActivationPlanner.keepLocalStarsEventId(code: code, me: me, childId: kid,
                                                                         epoch: epoch, generation: 1))
        let variants = [
            MemberActivationPlanner.keepLocalStarsEventId(code: code, me: "_member_B", childId: kid,
                                                          epoch: epoch, generation: 1),
            MemberActivationPlanner.keepLocalStarsEventId(code: code, me: me, childId: other,
                                                          epoch: epoch, generation: 1),
            MemberActivationPlanner.keepLocalStarsEventId(code: code, me: me, childId: kid,
                                                          epoch: "epoch-2", generation: 2),
            MemberActivationPlanner.keepLocalStarsEventId(code: "OTHER00001", me: me, childId: kid,
                                                          epoch: epoch, generation: 1),
        ]
        XCTAssertFalse(variants.contains(id))
        XCTAssertEqual(Set(variants).count, variants.count)
        let src = MemberActivationPlanner.keepLocalStarsSource(code: code, me: me, childId: kid,
                                                               epoch: epoch, generation: 1)
        XCTAssertTrue(src.hasPrefix("adj:"))
        XCTAssertFalse(src.contains(code), "成員記錄上看不到家庭代碼")
        XCTAssertFalse(src.contains(me), "也看不到 Apple ID")
    }

    /// 第二輪（B）：已經有同一個 id 的小孩不覆寫那一筆（Codex 審查修正的本意），新的差額改用下一個序號；
    /// 報告上的差額已經是淨差額（扣掉留著的那一筆），所以不會重複加星。其他小孩照常從序號 0 起。
    /// （修正前這一支釘的是「整個小孩略過」：④ 失敗後重試期間多出來的星星因此遺失，F3。）
    func testKeepEventsTakeTheNextFreeIndexWhenTheFirstIdIsTaken() {
        let kept = UUID(), fresh = UUID()
        let report = LegacyChangeReport(starDiffs: [
            StarDiffItem(id: kept, childName: "小倢", localStars: 40, canonicalStars: 37,
                         localTotal: 53, canonicalTotal: 50),
            StarDiffItem(id: fresh, childName: "沛沛", localStars: 12, canonicalStars: 10,
                         localTotal: 12, canonicalTotal: 10),
        ])
        let existing = MemberActivationPlanner.keepLocalStarsEventId(code: code, me: me, childId: kept,
                                                                     epoch: epoch, generation: 1)
        let events = MemberActivationPlanner.keepLocalStarEvents(
            report: report, code: code, me: me, epoch: epoch, generation: 1, now: now,
            alreadyRecorded: [existing])
        let byChild = Dictionary(uniqueKeysWithValues: events.map { ($0.child, $0) })
        XCTAssertEqual(byChild[kept]?.id, MemberActivationPlanner.keepLocalStarsEventId(
            code: code, me: me, childId: kept, epoch: epoch, generation: 1, index: 1))
        XCTAssertEqual(byChild[kept]?.dCur, 3)
        XCTAssertEqual(byChild[fresh]?.id, MemberActivationPlanner.keepLocalStarsEventId(
            code: code, me: me, childId: fresh, epoch: epoch, generation: 1))
        XCTAssertEqual(byChild[fresh]?.dCur, 2)

        // 已經被建立者套用（在 A）的 id 也不能重用——重用的話建立者當成重放直接略過，星星就不見了。
        var applied = AppliedStarEventSet()
        applied.insert(existing, firstSeenDay: ExtDay.day(for: now))
        let afterApplied = MemberActivationPlanner.keepLocalStarEvents(
            report: report, code: code, me: me, epoch: epoch, generation: 1, now: now, applied: applied)
        XCTAssertEqual(afterApplied.first { $0.child == kept }?.id, MemberActivationPlanner.keepLocalStarsEventId(
            code: code, me: me, childId: kept, epoch: epoch, generation: 1, index: 1))
        // 序號 0 沿用 1.17.1 (12) 的名字：已經寫出去的第一筆 id 不變。
        XCTAssertEqual(MemberActivationPlanner.keepLocalStarsEventId(code: code, me: me, childId: kept,
                                                                     epoch: epoch, generation: 1, index: 0),
                       existing)
    }

    // MARK: - 1.17.1 第二輪新字串三語

    func testRound2StringsAreLocalizedInEnglishAndJapanese() throws {
        let keys = [
            "雙向同步暫停中。這台還沒傳回的 %lld 顆星星留在這台；如果建立家庭的裝置在這段期間也改了同一位小孩的星星，重新開啟時以家庭資料為準。",
            "這台有 %lld 筆星星變動還沒傳回去。開著「保留這台多出的星星」時，它們的星星會合併成一筆調整傳回去。",
            "保留星星的紀錄沒有存成功，這台的資料沒有變動。請確認儲存空間後再試一次。",
            "建立家庭的裝置已超過 %lld 天沒同步，這台的 %lld 顆星星要等它打開 App 才會進家庭資料。",
            "建立家庭的裝置已超過 %lld 天沒同步",
            "這台的 %lld 顆星星要等它打開 App 才會進家庭資料。",
            "有 %lld 筆每日完成獎勵超過 7 天還沒合併，建立家庭的裝置打開 App 後仍會照常加進家庭資料。",
        ]
        for lproj in ["en", "ja"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"), lproj)
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
                XCTAssertNotEqual(value, "MISSING", "\(lproj) 缺：\(key)")
                XCTAssertNotEqual(value, key, "\(lproj) 還是中文原文：\(key)")
            }
        }
    }

    // MARK: - 測試世界

    private struct Kid {
        let name: String
        let local: (cur: Int, tot: Int)
        let canonical: (cur: Int, tot: Int)
    }

    private struct World {
        let container: ModelContainer
        let context: ModelContext
        let family: Family
        let kids: [UserProfile]
        let canonical: FamilySnapshotData
        var profiles: [UserProfile] { family.profiles ?? [] }
    }

    private var backupDirectory: URL { tempRoot.appendingPathComponent("backups", isDirectory: true) }

    private func makeCoordinator(_ gateway: FakeFamilyCloudGateway) -> MemberActivationCoordinator {
        MemberActivationCoordinator(
            code: code, gateway: gateway, deviceTag: deviceTag,
            outbox: outbox, defaults: defaults, backupDirectory: backupDirectory,
            appVersion: "1.17.1", now: { [now] in now }
        )
    }

    /// 先把小孩設成 canonical 的星星匯出當家庭資料，再改回這台的值（單向期間這台多加／少了的星星）。
    private func makeWorld(_ kids: [Kid]) throws -> World {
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
        var profiles: [UserProfile] = []
        for kid in kids {
            let child = UserProfile(family: family, name: kid.name, role: .child, avatarName: "figure.child")
            context.insert(child)
            child.updatedAt = older
            child.currentStars = kid.canonical.cur
            child.totalStarsEarned = kid.canonical.tot
            child.starsUpdatedAt = older
            profiles.append(child)
        }
        try context.save()
        let canonical = FamilySnapshotData(from: family, profiles: family.profiles ?? [], hiddenChildIds: [])
        for (child, kid) in zip(profiles, kids) {
            child.currentStars = kid.local.cur
            child.totalStarsEarned = kid.local.tot
            child.starsUpdatedAt = newer
        }
        try context.save()
        return World(container: container, context: context, family: family, kids: profiles, canonical: canonical)
    }

    private func seededGateway(_ world: World) async throws -> FakeFamilyCloudGateway {
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, canonical: world.canonical)
        await seedMyRecord(gateway, activation: nil)
        return gateway
    }

    private func seedFamily(_ gateway: FakeFamilyCloudGateway, canonical: FamilySnapshotData,
                            generation: Int64 = 1, epoch currentEpoch: String? = nil,
                            rosterStatus: String = MemberRosterStatus.active,
                            applied: [UUID] = []) async {
        var extras = FamilyRecordExtras()
        for id in applied { extras.applied.insert(id, firstSeenDay: ExtDay.day(for: now)) }
        extras.syncState = ExtSyncState(on: true, generation: generation, decidedAt: now)
        extras.epoch = currentEpoch ?? epoch
        extras.roster = FamilyRosterPayload(members: [
            FamilyRosterPayload.Member(memberId: me, recordName: memberName,
                                       status: rosterStatus, firstSeenAt: older)
        ])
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
                              events: [StarEvent] = [],
                              epoch recordEpoch: String? = nil) async {
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = recordEpoch ?? epoch
        record.activation = activation?.encoded()
        record.starEventsJSON = events.isEmpty ? nil : StarEvent.encodeList(events, encoder: MemberRecordCoder.encoder)
        record.modificationDate = older
        await gateway.setMemberRecord(record)
    }

    /// 模擬「第一次啟用 ③ 之後留下 +5／+10、④ 失敗」：同一個可重現 id 的保留事件已經 committed 在 outbox。
    private func putFirstAttemptKeepEvent(for childId: UUID) throws -> StarEvent {
        let event = StarEvent.general(
            src: MemberActivationPlanner.keepLocalStarsSource(code: code, me: me, childId: childId,
                                                              epoch: epoch, generation: 1),
            child: childId, dCur: 5, dTot: 10, ep: epoch, by: me, at: older, now: now)
        try outbox.appendPending(event, code: code, epoch: epoch)
        try outbox.commit(ids: [event.id], code: code)
        return event
    }

    /// 最後一次寫進成員記錄的事件（沒寫過或沒有事件 → 空）。
    private func recordedEvents(_ gateway: FakeFamilyCloudGateway) async throws -> [StarEvent] {
        let saves = await gateway.memberSaves
        guard let last = saves.last else { return [] }
        return StarEvent.decodeList(last.starEventsJSON).events
    }

    /// 成員同步 ⑥a 會算出的顯示值：基準＝伺服器記錄、候選＝記錄上的事件（`recalculateLocalStars` 的同一個純函式）。
    private func nextRoundDisplayValue(_ gateway: FakeFamilyCloudGateway, events: [StarEvent],
                                       childId: UUID) async throws -> StarsValue {
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let baseline = try XCTUnwrap(ServerBaseline(serverRecord: record))
        let values = StarEventLedger.displayValues(
            StarApplyInput(base: baseline,
                           candidates: events.map { DatedStarEvent(event: $0, serverSeenAt: min($0.at, now)) },
                           epoch: epoch, now: now, knownChildIds: [childId], clockPolicy: .keepCanonical)
        )
        return try XCTUnwrap(values[childId])
    }
}
