import CloudKit
import XCTest
@testable import KidHabitTracker

/// 1.17 第 5 個 PR：§3.5 的離開／清除與記錄清理（設計 SYNC_PR5_DESIGN.md §7）。
///
/// 三件事要釘住：
/// 1. 記錄**先清空內容再刪**（F14：刪不掉時不能把家庭資料留在公開庫）；
/// 2. 刪不掉就進 `PendingMemberRecordCleanup`（跨家庭保留，下次開 App 重試）；
/// 3. 還沒傳回去的星星變動要算得出來，而且**離線時寧可多報一筆**。
@MainActor
final class MemberDepartureTests: XCTestCase {

    /// 1.17.1 第二輪 L5：「這個家庭已被刪除」頁講出這台還沒合併進家庭資料的星星變動筆數（outbox 的 committed；
    /// pending 還沒落地、過期的已經提示過，都不算）。0 筆不顯示。
    /// 1.17.2（P3-11）：這台沒有建立者鏡像（成員裝置）＝拿不到 A／已決定，committed 可能含已經套用、只是還沒被 prune
    /// 的事件 → 筆數是上限，文案改成「最多 N 筆」（以前這裡釘的是確切的「還有 N 筆」）。
    func testFamilyDeletedPageCountsUnmergedStarEvents() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyDeletedUnmerged-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outbox = StarEventOutbox(directory: directory)
        let code = "DELETEDFAM1"
        XCTAssertEqual(FamilyDeletedView.unmergedStarEvents(code: code, outbox: outbox), .zero)
        XCTAssertNil(FamilyDeletedView.unmergedStarEventsText(.zero), "開關從沒開過的家庭：不多一行")

        let child = UUID()
        let a = StarEvent.general(src: "adj:a", child: child, dCur: 2, dTot: 2, ep: "ep", by: "_m")
        let b = StarEvent.general(src: "adj:b", child: child, dCur: 3, dTot: 3, ep: "ep", by: "_m")
        let pending = StarEvent.general(src: "adj:c", child: child, dCur: 1, dTot: 1, ep: "ep", by: "_m")
        for event in [a, b, pending] { try outbox.appendPending(event, code: code, epoch: "ep") }
        try outbox.commit(ids: [a.id, b.id], code: code)

        let upperBound = FamilyDeletedView.UnmergedStarEvents(count: 2, isUpperBound: true)
        XCTAssertEqual(FamilyDeletedView.unmergedStarEvents(code: code, outbox: outbox), upperBound)
        XCTAssertEqual(FamilyDeletedView.unmergedStarEventsText(upperBound),
                       String(localized: "這台最多還有 2 筆星星變動沒能合併進家庭資料（有些可能已經合併、只是這台還沒收到確認），家庭已被刪除，不會再合併；匯出的家庭資料是這台目前的星星（已含這些變動）。"))
        XCTAssertEqual(FamilyDeletedView.unmergedStarEvents(code: "", outbox: outbox), .zero)
    }

    /// 1.17.2（P3-11）：這台走過建立者路線（有 `AppliedMirror`）＝有 extras：扣掉已套用（A）與已決定的，
    /// 剩下的是確切筆數（「還有 N 筆」）；全部都有結局就不多一行。新文案三語齊全。
    func testFamilyDeletedPageSubtractsWhatTheCreatorMirrorAlreadyResolved() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyDeletedMirror-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outbox = StarEventOutbox(directory: directory)
        let creatorStore = CreatorSyncStore(directory: directory)
        let code = "DELETEDFAM2"
        let child = UUID()
        let applied = StarEvent.general(src: "adj:applied", child: child, dCur: 2, dTot: 2, ep: "ep", by: StarEvent.creatorAuthor)
        let skipped = StarEvent.general(src: "adj:skipped", child: child, dCur: 3, dTot: 3, ep: "ep", by: StarEvent.creatorAuthor)
        let pendingOne = StarEvent.general(src: "adj:open", child: child, dCur: 1, dTot: 1, ep: "ep", by: StarEvent.creatorAuthor)
        for event in [applied, skipped, pendingOne] { try outbox.appendPending(event, code: code, epoch: "ep") }
        try outbox.commit(ids: [applied.id, skipped.id, pendingOne.id], code: code)

        var appliedSet = AppliedStarEventSet()
        appliedSet.insert(applied.id, firstSeenDay: ExtDay.day(for: now))
        var decidedSet = DecidedStarEventSet()
        decidedSet.record(skipped.id, .skipped, day: ExtDay.day(for: now))
        XCTAssertTrue(creatorStore.saveMirror(AppliedMirror(epoch: "ep", applied: appliedSet, decided: decidedSet,
                                                            savedAt: now), code: code))

        let exact = FamilyDeletedView.UnmergedStarEvents(count: 1, isUpperBound: false)
        XCTAssertEqual(FamilyDeletedView.unmergedStarEvents(code: code, outbox: outbox, creatorStore: creatorStore), exact,
                       "已套用與已決定的扣掉，只剩 1 筆")
        XCTAssertEqual(FamilyDeletedView.unmergedStarEvents(code: code, outbox: outbox), exact,
                       "正式路徑：鏡像和 outbox 在同一個目錄")
        XCTAssertEqual(FamilyDeletedView.unmergedStarEventsText(exact),
                       String(localized: "這台還有 1 筆星星變動沒能合併進家庭資料，家庭已被刪除，不會再合併；匯出的家庭資料是這台目前的星星（已含這些變動）。"))

        appliedSet.insert(pendingOne.id, firstSeenDay: ExtDay.day(for: now))
        XCTAssertTrue(creatorStore.saveMirror(AppliedMirror(epoch: "ep", applied: appliedSet, decided: decidedSet,
                                                            savedAt: now), code: code))
        let allResolved = FamilyDeletedView.unmergedStarEvents(code: code, outbox: outbox, creatorStore: creatorStore)
        XCTAssertEqual(allResolved, FamilyDeletedView.UnmergedStarEvents(count: 0, isUpperBound: false))
        XCTAssertNil(FamilyDeletedView.unmergedStarEventsText(allResolved), "全部都有結局：不多一行")

        let key = "這台最多還有 %lld 筆星星變動沒能合併進家庭資料（有些可能已經合併、只是這台還沒收到確認），家庭已被刪除，不會再合併；匯出的家庭資料是這台目前的星星（已含這些變動）。"
        for lproj in ["en", "ja"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"), lproj)
            let bundle = try XCTUnwrap(Bundle(path: path))
            let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
            XCTAssertNotEqual(value, "MISSING", "\(lproj) 缺")
            XCTAssertNotEqual(value, key, "\(lproj) 還是中文原文")
        }
    }

    private let code = "LEAVE00001"
    private let me = "_member_A"
    private let creator = "_creator_A"
    private var familyName: String { "family-\(code)" }
    private var memberName: String { "family-\(code)-m-\(me)" }

    private let now = Date(timeIntervalSinceReferenceDate: 780_000_000)

    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName: String!
    nonisolated(unsafe) private var tempRoot: URL!

    override func setUpWithError() throws {
        suiteName = "MemberDepartureTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemberDepartureTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        StarEventRecorder.shared.deactivate(code: code)
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempRoot)
    }

    // MARK: - 1. 只有成員路線才多做事

    func testIsMemberRouteIsFalseUntilTheMemberRouteHasRun() {
        XCTAssertFalse(MemberDeparture.isMemberRoute(code: code, defaults: defaults),
                       "開關關閉時 MemberSyncState 從來沒被寫過")
        MemberSyncState(epoch: "e", generation: 1, by: me,
                        role: FamilySyncRoute.member.diagnosticName, activated: true)
            .save(code: code, in: defaults)
        XCTAssertTrue(MemberDeparture.isMemberRoute(code: code, defaults: defaults))

        MemberSyncState(epoch: "e", generation: 1, by: StarEvent.creatorAuthor,
                        role: FamilySyncRoute.creator.diagnosticName, activated: true)
            .save(code: code, in: defaults)
        XCTAssertFalse(MemberDeparture.isMemberRoute(code: code, defaults: defaults),
                       "建立者路線不走成員的離開流程")
    }

    // MARK: - 2. 記錄先清空內容、再刪

    func testRetireClearsTheContentBeforeDeletingTheRecord() async throws {
        let gateway = FakeFamilyCloudGateway()
        await seedMyRecord(gateway, withContent: true)
        let departure = makeDeparture(gateway)

        let removed = await departure.retire()

        XCTAssertTrue(removed)
        let saves = await gateway.memberSaves
        let farewell = try XCTUnwrap(saves.last)
        XCTAssertEqual(farewell.state, MemberRecordState.left)
        XCTAssertNil(farewell.dataJSON)
        XCTAssertTrue(farewell.clearedFields.contains(MemberRecordDTO.Field.dataJSON), "F14")
        XCTAssertTrue(farewell.clearedFields.contains(MemberRecordDTO.Field.starEventsJSON))
        let deleted = await gateway.deletedNames
        XCTAssertEqual(deleted, [memberName], "清空之後才刪")
        XCTAssertTrue(PendingMemberRecordCleanup.entries(in: defaults).isEmpty)
    }

    func testDeleteFailureKeepsTheRecordNameInTheRetryQueue() async throws {
        let gateway = FakeFamilyCloudGateway()
        await seedMyRecord(gateway, withContent: true)
        await gateway.setErrorAlways("deleteRecord",
                                     FamilyCloudError(code: .networkUnavailable, message: "offline"))
        let departure = makeDeparture(gateway)

        let removed = await departure.retire(now: now)

        XCTAssertFalse(removed)
        XCTAssertEqual(PendingMemberRecordCleanup.entries(now: now, in: defaults).map(\.recordName),
                       [memberName], "刪不掉就排進重試佇列（跨家庭保留）")
        // 內容還是先清掉了：刪不掉也不能把 200–300 KB 的家庭資料留在公開庫。
        let saves = await gateway.memberSaves
        XCTAssertTrue(try XCTUnwrap(saves.last).clearedFields.contains(MemberRecordDTO.Field.dataJSON))
    }

    /// 拿不到身分時**不猜記錄名字**：猜錯的名字會在下一輪被 unknownItem 當成「清乾淨了」。
    func testUnknownIdentityDoesNotQueueAGuessedName() async throws {
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(nil)
        let departure = makeDeparture(gateway)

        let removed = await departure.retire(now: now)

        XCTAssertFalse(removed)
        XCTAssertTrue(PendingMemberRecordCleanup.entries(now: now, in: defaults).isEmpty)
        let deleted = await gateway.deletedNames
        XCTAssertTrue(deleted.isEmpty)
    }

    // MARK: - 2b. 1.17.3 P2-1：同一個 Apple ID 還有別台時只摘自己的代號

    /// `retire()` 預設走 `.detaching`：記錄上還有同一個 Apple ID 另一台的代號 → 不刪、只摘掉這台的代號並清掉 dataJSON；
    /// 本機（outbox、`MemberSyncState`、記錄器）照樣清，和最後一台離開一樣。
    func testRetireByDefaultKeepsTheRecordForASiblingButStillClearsThisDevice() async throws {
        let gateway = FakeFamilyCloudGateway()
        await seedMyRecord(gateway, withContent: true, tags: ["tag-sibling", myTag])
        let outbox = makeOutbox()
        let event = StarEvent.general(src: "x", child: UUID(), dCur: 1, dTot: 1, ep: "e", by: me)
        _ = try outbox.appendPending(event, code: code, epoch: "e")
        try outbox.commit(ids: [event.id], code: code)
        MemberSyncState(epoch: "e", generation: 1, by: me,
                        role: FamilySyncRoute.member.diagnosticName, activated: true)
            .save(code: code, in: defaults)

        let done = await makeDeparture(gateway, outbox: outbox).retire(now: now)

        XCTAssertTrue(done, "這台的部分收乾淨了")
        let deleted = await gateway.deletedNames
        XCTAssertTrue(deleted.isEmpty, "還有別台在用：不刪")
        let stored = await gateway.memberRecords[memberName]
        let record = try XCTUnwrap(stored, "記錄留給同一個 Apple ID 的另一台")
        XCTAssertEqual(MemberActivation.decode(record.activation)?.reviewedByDevice, ["tag-sibling"], "只摘自己的代號")
        XCTAssertNil(record.dataJSON, "F14：家庭資料內容清掉")
        XCTAssertEqual(record.state, MemberRecordState.active, "state 不變")
        XCTAssertTrue(PendingMemberRecordCleanup.entries(now: now, in: defaults).isEmpty)
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "本機照樣清")
        XCTAssertNil(MemberSyncState.load(code: code, in: defaults))
        XCTAssertFalse(StarEventRecorder.shared.isRecording)
    }

    /// D4：服務建的 departure 用服務自己的 outbox 與代號（以前固定用 `.default()`、也不知道這台的代號）。
    func testServiceDepartureUsesTheServicesOutboxAndDeviceTag() throws {
        let outbox = makeOutbox()
        let service = CloudKitSyncService(gateway: FakeFamilyCloudGateway(), outbox: outbox)
        let departure = service.makeDeparture(code: code)
        XCTAssertEqual(departure.outbox.directory, outbox.directory, "盤點與清除看的是服務正在用的那一份")
        XCTAssertEqual(departure.deviceTag, service.memberDeviceTag, "只摘這台的代號")
        XCTAssertEqual(departure.code, code)
    }

    // MARK: - 3. 清掉本機的成員狀態

    func testRetireStopsRecordingAndClearsTheLocalMemberState() async throws {
        let gateway = FakeFamilyCloudGateway()
        await seedMyRecord(gateway, withContent: true)
        let outbox = makeOutbox()
        let event = StarEvent.general(src: "x", child: UUID(), dCur: 1, dTot: 1, ep: "e", by: me)
        _ = try outbox.appendPending(event, code: code, epoch: "e")
        try outbox.commit(ids: [event.id], code: code)
        MemberSyncState(epoch: "e", generation: 1, by: me,
                        role: FamilySyncRoute.member.diagnosticName, activated: true)
            .save(code: code, in: defaults)

        await makeDeparture(gateway, outbox: outbox).retire()

        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "事件已經沒有管道送得出去")
        XCTAssertNil(MemberSyncState.load(code: code, in: defaults))
        XCTAssertFalse(StarEventRecorder.shared.isRecording)
    }

    // MARK: - 4. 還沒傳回去的星星變動

    func testUnsentCountSubtractsWhatTheCreatorAlreadyApplied() async throws {
        let outbox = makeOutbox()
        let applied = StarEvent.general(src: "a", child: UUID(), dCur: 1, dTot: 1, ep: "e", by: me)
        let pending = StarEvent.general(src: "b", child: UUID(), dCur: 2, dTot: 2, ep: "e", by: me)
        for event in [applied, pending] {
            _ = try outbox.appendPending(event, code: code, epoch: "e")
            try outbox.commit(ids: [event.id], code: code)
        }
        var extras = FamilyRecordExtras()
        extras.applied.insert(applied.id, firstSeenDay: ExtDay.day(for: now))
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, extras: extras)

        let readiness = await makeDeparture(gateway, outbox: outbox).readiness()

        XCTAssertEqual(readiness.unsentStarEvents, 1)
        XCTAssertTrue(readiness.needsConfirmation, "§3.5：要家長確認才繼續")
    }

    func testOfflineCountsEveryCommittedEvent() async throws {
        let outbox = makeOutbox()
        let event = StarEvent.general(src: "a", child: UUID(), dCur: 1, dTot: 1, ep: "e", by: me)
        _ = try outbox.appendPending(event, code: code, epoch: "e")
        try outbox.commit(ids: [event.id], code: code)
        let gateway = FakeFamilyCloudGateway()   // 伺服器上根本沒有 family-<code>

        let readiness = await makeDeparture(gateway, outbox: outbox).readiness()

        XCTAssertEqual(readiness.unsentStarEvents, 1,
                       "讀不到 canonical 時不減任何一筆——寧可多問一次家長")
    }

    func testNothingToSendNeedsNoConfirmation() async throws {
        let readiness = await makeDeparture(FakeFamilyCloudGateway(), outbox: makeOutbox()).readiness()

        XCTAssertEqual(readiness.unsentStarEvents, 0)
        XCTAssertFalse(readiness.needsConfirmation)
    }

    /// ①：離開前先跑一次同步，送出去之後就不必再問家長。
    func testPrepareRunsTheSyncFirst() async throws {
        let outbox = makeOutbox()
        let event = StarEvent.general(src: "a", child: UUID(), dCur: 1, dTot: 1, ep: "e", by: me)
        _ = try outbox.appendPending(event, code: code, epoch: "e")
        try outbox.commit(ids: [event.id], code: code)
        let gateway = FakeFamilyCloudGateway()
        await seedFamily(gateway, extras: FamilyRecordExtras())
        let departure = makeDeparture(gateway, outbox: outbox)

        var syncRan = false
        let readiness = await departure.prepare {
            // 正式路徑是 `syncAndWait`：送出去之後建立者會把事件記進 extras.applied。
            syncRan = true
            var extras = FamilyRecordExtras()
            extras.applied.insert(event.id, firstSeenDay: ExtDay.day(for: self.now))
            await self.seedFamily(gateway, extras: extras)
        }

        XCTAssertTrue(syncRan, "②之前一定先做①")
        XCTAssertEqual(readiness.unsentStarEvents, 0)
    }

    // MARK: - 5. 本機同步狀態的清除（1.17 第 6a 個 PR 驗收必修 4）

    /// `retire` 之後 outbox、`<code>.creator.json`（AppliedMirror／舊世代決定）、`MemberSyncState`
    /// 全部不在。少清建立者檔的後果：同一個代碼重建家庭時 §4.6 把上一個世代的 A 聯集回去，
    /// 那批 id 從此被當成已套用，對應的星星永遠不會再套用（F2）。
    func testRetireClearsTheCreatorSyncStoreFileTogetherWithTheOutbox() async throws {
        let outbox = makeOutbox()
        let event = StarEvent.general(src: "a", child: UUID(), dCur: 1, dTot: 1, ep: "e", by: me)
        _ = try outbox.appendPending(event, code: code, epoch: "e")
        try outbox.commit(ids: [event.id], code: code)
        let creatorStore = CreatorSyncStore(directory: outbox.directory)
        XCTAssertTrue(creatorStore.saveMirror(AppliedMirror(epoch: "e", savedAt: now), code: code))
        XCTAssertTrue(creatorStore.recordDecision([UUID()], decision: .applied, code: code, epoch: "e"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: creatorStore.fileURL(code: code).path))
        // 6b：`<code>.deletions.json`（PendingPublishJournal／DecidedDeletions）也在同一個目錄。
        let deletionStore = CreatorDeletionStore(directory: outbox.directory)
        XCTAssertTrue(deletionStore.record([DeletionLogEntry(kind: "template", entityId: UUID().uuidString, deletedAt: now)],
                                           code: code))
        XCTAssertTrue(deletionStore.exists(code: code))
        // 6b：`DeletionVault/<code>/` 也在同一棵樹下。
        let vault = DeletionVault.sibling(of: outbox.directory)
        XCTAssertNotNil(vault.save(VaultFile(kind: "template", entityId: UUID().uuidString, deletedAt: now, savedAt: now,
                                             device: "_d", payload: FamilySnapshotData.tombstonesOnly([], exportedAt: now)),
                                   code: code))
        XCTAssertTrue(vault.exists(code: code))
        MemberSyncState(epoch: "e", generation: 1, by: me,
                        role: FamilySyncRoute.member.diagnosticName, activated: true)
            .save(code: code, in: defaults)
        let gateway = FakeFamilyCloudGateway()
        await seedMyRecord(gateway, withContent: true)

        _ = await makeDeparture(gateway, outbox: outbox).retire()

        XCTAssertFalse(FileManager.default.fileExists(atPath: creatorStore.fileURL(code: code).path),
                       "<code>.creator.json 要和 outbox 一起清")
        XCTAssertFalse(deletionStore.exists(code: code), "<code>.deletions.json 要和 outbox 一起清（6b）")
        XCTAssertTrue(deletionStore.entries(code: code).isEmpty)
        XCTAssertFalse(vault.exists(code: code), "DeletionVault/<code>/ 要和 outbox 一起清（6b）")
        XCTAssertNil(creatorStore.loadMirror(code: code))
        XCTAssertTrue(creatorStore.loadApprovals(code: code, epoch: "e").isEmpty)
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty)
        XCTAssertNil(MemberSyncState.load(code: code, in: defaults))
    }

    /// 三條路共用的清除函式本身：只清這個代碼的，別的代碼一格不動；空代碼什麼都不做；
    /// 檔案本來就不在（開關從沒開過的家庭）也不會炸。
    func testClearLocalSyncStateOnlyTouchesTheGivenCode() throws {
        let outbox = makeOutbox()
        let creatorStore = CreatorSyncStore(directory: outbox.directory)
        let other = "OTHER00002"
        for c in [code, other] {
            let event = StarEvent.general(src: "a-\(c)", child: UUID(), dCur: 1, dTot: 1, ep: "e", by: me)
            _ = try outbox.appendPending(event, code: c, epoch: "e")
            try outbox.commit(ids: [event.id], code: c)
            XCTAssertTrue(creatorStore.saveMirror(AppliedMirror(epoch: "e", savedAt: now), code: c))
            MemberSyncState(epoch: "e", generation: 1, by: StarEvent.creatorAuthor,
                            role: FamilySyncRoute.creator.diagnosticName, activated: true)
                .save(code: c, in: defaults)
            // F30：開關關閉期間擋住「拒絕」的持久清單也是這個代碼的本機同步狀態。
            RedemptionDenyHold.replace([UUID()], code: c, in: defaults)
            // 1.17.1 第二輪審查（P3-5）：建立者量到的時鐘偏差。
            CreatorClockSkew.note(600, code: c, in: defaults)
        }

        let vault = DeletionVault.sibling(of: outbox.directory)
        for c in [code, other] {
            XCTAssertNotNil(vault.save(VaultFile(kind: "reward", entityId: UUID().uuidString, deletedAt: now, savedAt: now,
                                                 device: "_d", payload: FamilySnapshotData.tombstonesOnly([], exportedAt: now)),
                                       code: c))
        }

        MemberDeparture.clearLocalSyncState(code: code, outbox: outbox, creatorStore: creatorStore, defaults: defaults)

        XCTAssertNil(creatorStore.loadMirror(code: code))
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty)
        XCTAssertNil(MemberSyncState.load(code: code, in: defaults))
        XCTAssertFalse(vault.exists(code: code), "vault 不另傳也清得到（永遠在 outbox 目錄底下）")
        XCTAssertTrue(vault.exists(code: other), "別的代碼的 vault 不動")
        XCTAssertNotNil(creatorStore.loadMirror(code: other), "別的代碼不動")
        XCTAssertEqual(outbox.committedEvents(code: other).count, 1)
        XCTAssertNotNil(MemberSyncState.load(code: other, in: defaults))
        XCTAssertTrue(RedemptionDenyHold.load(code: code, in: defaults).isEmpty, "F30 的持久清單跟著清")
        XCTAssertEqual(RedemptionDenyHold.load(code: other, in: defaults).count, 1, "別的代碼的清單不動")
        XCTAssertEqual(CreatorClockSkew.load(code: code, in: defaults), 0, "P3-5：時鐘偏差跟著清")
        XCTAssertEqual(CreatorClockSkew.load(code: other, in: defaults), 600, "別的代碼的偏差不動")

        MemberDeparture.clearLocalSyncState(code: "", outbox: outbox, creatorStore: creatorStore, defaults: defaults)
        XCTAssertNotNil(creatorStore.loadMirror(code: other), "空代碼什麼都不做")
        // 再清一次已經空的代碼：沒有檔案也不會炸。
        MemberDeparture.clearLocalSyncState(code: code, outbox: outbox, creatorStore: creatorStore, defaults: defaults)
        XCTAssertNil(creatorStore.loadMirror(code: code))
    }

    // MARK: - 1.17.1 第二輪（H3）：建立者裝置「只清除這台」先送、再盤點

    /// 純函式：outbox 還有沒發布的星星變動、或 journal 還有沒寫進記錄的刪除紀錄 → 回報筆數、要確認；都沒有 → 不擋。
    func testCreatorReadinessReportsWhatIsStillUnpublished() throws {
        let event = StarEvent.general(src: StarEventSource.adjustment(), child: UUID(), dCur: 5, dTot: 5,
                                      ep: "e", by: StarEvent.creatorAuthor)
        let entry = DeletionLogEntry(kind: "profile", entityId: UUID().uuidString, deletedAt: now, title: "小倢",
                                     decision: DeletionDecision.deleted.rawValue)
        let pending = MemberDeparture.creatorReadiness(outboxEvents: [event, event], journal: [entry])
        XCTAssertEqual(pending.unpublishedStarEvents, 2)
        XCTAssertEqual(pending.unpublishedDeletionEntries, 1)
        XCTAssertTrue(pending.needsConfirmation)
        XCTAssertTrue(MemberDeparture.creatorReadiness(outboxEvents: [], journal: [entry]).needsConfirmation,
                      "只有刪除紀錄沒發布也要問")
        XCTAssertFalse(MemberDeparture.creatorReadiness(outboxEvents: [], journal: []).needsConfirmation)

        // 正式路徑：讀這台的 outbox（committed）與 `<code>.deletions.json`。
        let outbox = makeOutbox()
        let deletionStore = CreatorDeletionStore(directory: outbox.directory)
        _ = try outbox.appendPending(event, code: code, epoch: "e")
        try outbox.commit(ids: [event.id], code: code)
        XCTAssertTrue(deletionStore.record([entry], code: code))
        let onDisk = MemberDeparture.creatorReadiness(code: code, outbox: outbox, deletionStore: deletionStore)
        XCTAssertEqual(onDisk, MemberDeparture.CreatorReadiness(unpublishedStarEvents: 1, unpublishedDeletionEntries: 1))

        // 判定只認建立者路線寫過的 MemberSyncState（開關關閉時恆為 false）。
        XCTAssertFalse(MemberDeparture.isCreatorRoute(code: code, defaults: defaults))
        MemberSyncState(epoch: "e", generation: 1, by: StarEvent.creatorAuthor,
                        role: FamilySyncRoute.creator.diagnosticName, activated: true).save(code: code, in: defaults)
        XCTAssertTrue(MemberDeparture.isCreatorRoute(code: code, defaults: defaults))
        XCTAssertFalse(MemberDeparture.isMemberRoute(code: code, defaults: defaults))
    }

    /// 接線：建立者分支先 `syncAndWait`、再盤點，有剩就出確認（「仍要清除」才繼續），之後才 arm。
    /// 1.17.3（審查 P3-7）：分支的進入條件從 `isCreatorRoute`（要 activated）改成 `hasCreatorRole`（只看 role），
    /// 盤點帶 `countsOutbox`——這支釘的分支字串正是這次要反轉的行為，所以跟著改；順序（送 → 盤點 → 問 → arm）不變。
    func testCreatorClearThisDeviceSyncsAndAsksBeforeWiping() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let armBody = try body(of: "private func armDeferredDeviceWipe()", in: settings)
        let branch = try XCTUnwrap(armBody.range(of: "MemberDeparture.hasCreatorRole(code: familyCode)"))
        let tail = armBody[branch.lowerBound...]
        let sync = try XCTUnwrap(tail.range(of: "syncService.syncAndWait("))
        let count = try XCTUnwrap(tail.range(of: "MemberDeparture.creatorReadiness(code: code, countsOutbox: countsOutbox)"))
        let ask = try XCTUnwrap(tail.range(of: "creatorUnpublished = readiness"))
        let arm = try XCTUnwrap(tail.range(of: "DeviceLocalWipe.armClearingLocalState()"))
        XCTAssertLessThan(sync.lowerBound, count.lowerBound, "先送一次再盤點")
        XCTAssertLessThan(count.lowerBound, ask.lowerBound)
        XCTAssertLessThan(ask.lowerBound, arm.lowerBound, "有剩就先問，不直接清")
        XCTAssertTrue(settings.contains(".alert(\"還有變動沒有發布給家庭\""))
    }

    /// 1.17.2（P3-8）：「還原這份備份的星星」記下的已還原 id 是全域 key、以前永遠不清。「只清除這台」與刪除整個家庭
    /// （`clearLocalSyncState`）時一併清掉——同一處也刪掉這個代碼的啟用前備份，留著的 id 已經沒有備份對得上。
    func testClearLocalSyncStateForgetsRestoredBackupEventIds() throws {
        let outbox = makeOutbox()
        let backups = tempRoot.appendingPathComponent("PreActivationBackup", isDirectory: true)
        let ids: Set<UUID> = [PreActivationStarRestore.restoreEventId(backupName: "\(code)-1.json", childId: UUID()),
                              PreActivationStarRestore.restoreEventId(backupName: "\(code)-1.json", childId: UUID())]
        PreActivationStarRestore.noteRestored(ids, in: defaults)
        XCTAssertEqual(PreActivationStarRestore.restoredEventIds(in: defaults), ids, "前置")

        MemberDeparture.clearLocalSyncState(code: "", outbox: outbox, backupDirectory: backups, defaults: defaults)
        XCTAssertEqual(PreActivationStarRestore.restoredEventIds(in: defaults), ids, "空代碼什麼都不做")

        MemberDeparture.clearLocalSyncState(code: code, outbox: outbox,
                                            creatorStore: CreatorSyncStore(directory: outbox.directory),
                                            backupDirectory: backups, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: PreActivationStarRestore.restoredKey), "清除之後 key 不在")
        XCTAssertTrue(PreActivationStarRestore.restoredEventIds(in: defaults).isEmpty)
    }

    /// 1.17.2（P3-8）：離開家庭（成員路線 `retire()`）也一併清掉。
    func testRetireForgetsRestoredBackupEventIds() async throws {
        let gateway = FakeFamilyCloudGateway()
        await seedMyRecord(gateway, withContent: true)
        PreActivationStarRestore.noteRestored([PreActivationStarRestore.restoreEventId(backupName: "\(code)-1.json",
                                                                                     childId: UUID())],
                                              in: defaults)
        XCTAssertFalse(PreActivationStarRestore.restoredEventIds(in: defaults).isEmpty, "前置")

        let removed = await makeDeparture(gateway).retire()

        XCTAssertTrue(removed)
        XCTAssertNil(defaults.object(forKey: PreActivationStarRestore.restoredKey), "離開之後 key 不在")
    }

    /// 1.17.2（P3-7）：開關開過再關——`StarEventRecorder.deactivate` 只把 `activated` 翻成 false，
    /// `MemberSyncState` 還在、role 仍是 creator。以前 `isCreatorRoute` 照樣是 true，「只清除這台」把效果已經照 1.16
    /// 上傳過的 outbox 事件算成「沒發布」多問一次；現在關閉期間是 false，outbox 不算、不為它多問。
    /// （1.17.3 審查 P3-7：journal 仍會盤點，見 `testCreatorClearStillCountsTheJournalWhileTheSwitchIsOff`。）
    func testIsCreatorRouteIsFalseWhileTheSwitchIsOffSoClearingDoesNotAskAgain() throws {
        let outbox = makeOutbox()
        let deletionStore = CreatorDeletionStore(directory: outbox.directory)
        StarEventRecorder.shared.configure(outbox: outbox, defaults: defaults)
        defer { StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard) }
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: "e", by: StarEvent.creatorAuthor),
                                          generation: 1, role: FamilySyncRoute.creator.diagnosticName)
        XCTAssertTrue(MemberDeparture.isCreatorRoute(code: code, defaults: defaults), "開關打開：建立者雙向路線")

        // 開啟期間記下、還沒發布的一筆；接著開關關閉（`CloudKitSyncService` 的 .legacy 分支：只 deactivate、不刪東西）。
        let event = StarEvent.general(src: StarEventSource.adjustment(), child: UUID(), dCur: 5, dTot: 5,
                                      ep: "e", by: StarEvent.creatorAuthor)
        _ = try outbox.appendPending(event, code: code, epoch: "e")
        try outbox.commit(ids: [event.id], code: code)
        StarEventRecorder.shared.deactivate(code: code)

        let state = try XCTUnwrap(MemberSyncState.load(code: code, in: defaults), "前置：key 還在")
        XCTAssertEqual(state.role, FamilySyncRoute.creator.diagnosticName, "前置：role 仍是 creator")
        XCTAssertFalse(state.activated)
        XCTAssertEqual(MemberDeparture.creatorReadiness(code: code, outbox: outbox, deletionStore: deletionStore)
                        .unpublishedStarEvents, 1, "前置：outbox 裡那一筆還在（效果已經照 1.16 上傳）")
        XCTAssertFalse(MemberDeparture.isCreatorRoute(code: code, defaults: defaults),
                       "關閉期間 outbox 不算：「只清除這台」不為它多問")
        XCTAssertFalse(MemberDeparture.isMemberRoute(code: code, defaults: defaults))

        // 重新打開（下一輪 `activateCreatorRecorder`）→ 又是建立者雙向路線。
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: "e", by: StarEvent.creatorAuthor),
                                          generation: 2, role: FamilySyncRoute.creator.diagnosticName)
        XCTAssertTrue(MemberDeparture.isCreatorRoute(code: code, defaults: defaults))
    }

    /// 1.17.2（P3-7）接線：建立者分支送完一輪之後**再判一次**——這一輪才看到開關關閉（記錄器剛停用、已照 1.16 上傳）
    /// 就不算 outbox。
    /// 1.17.3（審查 P3-7）：再判的結果只決定**要不要算 outbox**（`countsOutbox`），journal 一律盤點；分支本身不再用
    /// `isCreatorRoute` 擋。這支以前釘的是「再判通過才盤點（整個不盤點）」，正是這次要反轉的行為，所以跟著改。
    func testCreatorClearThisDeviceRechecksTheRouteAfterSyncing() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let armBody = try body(of: "private func armDeferredDeviceWipe()", in: settings)
        XCTAssertNil(armBody.range(of: "MemberDeparture.isCreatorRoute(code: familyCode)"),
                     "P3-7：分支不看 activated（關閉期間 journal 仍要盤點）")
        let branch = try XCTUnwrap(armBody.range(of: "MemberDeparture.hasCreatorRole(code: familyCode)"))
        let tail = armBody[branch.upperBound...]
        let sync = try XCTUnwrap(tail.range(of: "syncService.syncAndWait("))
        let recheck = try XCTUnwrap(tail.range(of: "let countsOutbox = MemberDeparture.isCreatorRoute(code: code)"))
        let count = try XCTUnwrap(tail.range(of: "MemberDeparture.creatorReadiness(code: code, countsOutbox: countsOutbox)"))
        XCTAssertLessThan(sync.lowerBound, recheck.lowerBound, "送完一輪才再判")
        XCTAssertLessThan(recheck.lowerBound, count.lowerBound, "再判的結果決定盤點要不要算 outbox")
    }

    /// 1.17.3（審查 P3-7）：開關開過再關（`activated` 是 false）——outbox 不算（效果已經照 1.16 上傳），但 journal 裡開著時
    /// 偵測到、還沒寫進 `extDeletionLogJSON` 的刪除紀錄照樣盤點、要家長確認：state-only 發布只帶記錄上既有的刪除紀錄，
    /// 關閉期間沒有任何一條路送得出去。journal 空的時候關閉期間不問；開關從沒開過（沒有 key）時兩個判定都是 false（1.16）。
    func testCreatorClearStillCountsTheJournalWhileTheSwitchIsOff() throws {
        let outbox = makeOutbox()
        let deletionStore = CreatorDeletionStore(directory: outbox.directory)
        StarEventRecorder.shared.configure(outbox: outbox, defaults: defaults)
        defer { StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard) }
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: "e", by: StarEvent.creatorAuthor),
                                          generation: 1, role: FamilySyncRoute.creator.diagnosticName)
        // 開著時：記下一筆星星變動、偵測到一筆刪除，都還沒發布；接著開關關閉（.legacy 分支只 deactivate）。
        let event = StarEvent.general(src: StarEventSource.adjustment(), child: UUID(), dCur: 5, dTot: 5,
                                      ep: "e", by: StarEvent.creatorAuthor)
        _ = try outbox.appendPending(event, code: code, epoch: "e")
        try outbox.commit(ids: [event.id], code: code)
        let entry = DeletionLogEntry(kind: "profile", entityId: UUID().uuidString, deletedAt: now, title: "小倢",
                                     decision: DeletionDecision.deleted.rawValue)
        XCTAssertTrue(deletionStore.record([entry], code: code))
        StarEventRecorder.shared.deactivate(code: code)

        XCTAssertFalse(MemberDeparture.isCreatorRoute(code: code, defaults: defaults), "前置：關閉期間 outbox 不算")
        XCTAssertTrue(MemberDeparture.hasCreatorRole(code: code, defaults: defaults),
                      "P3-7：關閉期間照樣走建立者的清除分支（要盤點 journal）")
        XCTAssertFalse(MemberDeparture.isMemberRoute(code: code, defaults: defaults))
        let paused = MemberDeparture.creatorReadiness(
            code: code, outbox: outbox, deletionStore: deletionStore,
            countsOutbox: MemberDeparture.isCreatorRoute(code: code, defaults: defaults))
        XCTAssertEqual(paused, MemberDeparture.CreatorReadiness(unpublishedStarEvents: 0, unpublishedDeletionEntries: 1),
                       "P3-7：outbox 不算（已照 1.16 上傳），journal 的一筆照算")
        XCTAssertTrue(paused.needsConfirmation, "P3-7：關閉期間有沒發布的刪除紀錄，清除前要問")

        deletionStore.clear([entry], code: code)
        XCTAssertFalse(MemberDeparture.creatorReadiness(code: code, outbox: outbox, deletionStore: deletionStore,
                                                        countsOutbox: false).needsConfirmation,
                       "journal 空了：關閉期間不問（outbox 那一筆不算）")

        // 重新打開（activated）：兩邊都算。
        XCTAssertTrue(deletionStore.record([entry], code: code))
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: "e", by: StarEvent.creatorAuthor),
                                          generation: 2, role: FamilySyncRoute.creator.diagnosticName)
        XCTAssertEqual(MemberDeparture.creatorReadiness(
                           code: code, outbox: outbox, deletionStore: deletionStore,
                           countsOutbox: MemberDeparture.isCreatorRoute(code: code, defaults: defaults)),
                       MemberDeparture.CreatorReadiness(unpublishedStarEvents: 1, unpublishedDeletionEntries: 1))

        // 開關從沒開過＝沒有這個 key：兩個判定都是 false，走和 1.16 逐字相同的清除。
        StarEventRecorder.shared.deactivate(code: code)
        MemberSyncState.clear(code: code, in: defaults)
        XCTAssertFalse(MemberDeparture.hasCreatorRole(code: code, defaults: defaults))
        XCTAssertFalse(MemberDeparture.isCreatorRoute(code: code, defaults: defaults))
        XCTAssertFalse(MemberDeparture.hasCreatorRole(code: "", defaults: defaults))
    }

    /// 1.17.1 第二輪（M13）：清除也刪 §6 啟用前的備份（明文完整家庭資料）——只刪這個代碼的。
    func testClearLocalSyncStateDeletesThisCodesPreActivationBackups() throws {
        let outbox = makeOutbox()
        let backups = tempRoot.appendingPathComponent("PreActivationBackup", isDirectory: true)
        let mine = try PreActivationBackup.write(Data("{}".utf8), code: code, now: now, in: backups)
        let mineLater = try PreActivationBackup.write(Data("{}".utf8), code: code, now: now.addingTimeInterval(60), in: backups)
        let others = try PreActivationBackup.write(Data("{}".utf8), code: "OTHER00002", now: now, in: backups)
        XCTAssertEqual(PreActivationBackup.files(in: backups).count, 3)

        MemberDeparture.clearLocalSyncState(code: code, outbox: outbox,
                                            creatorStore: CreatorSyncStore(directory: outbox.directory),
                                            backupDirectory: backups, defaults: defaults)

        XCTAssertFalse(FileManager.default.fileExists(atPath: mine.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mineLater.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: others.path), "別的代碼的備份不動")
        XCTAssertEqual(PreActivationBackup.clear(code: "", in: backups), 0, "空代碼什麼都不刪")
    }

    /// 三條路都要經過同一個清除函式（UI 無法單元測試，用原始碼比對釘住）：
    /// `retire()`（成員路線的離開／只清這台）、`DeviceLocalWipe.armClearingLocalState()`（建立者與
    /// 1.16 路線的只清這台／離開，含「已被刪除」頁的清除）、`SettingsView.deleteLocalData()`
    /// （刪除整個家庭）。
    func testAllThreeDeparturePathsClearTheLocalSyncState() throws {
        let departure = try source("KidHabitTracker/Services/FamilyCloud/MemberDeparture.swift")
        XCTAssertTrue(try body(of: "func retire(", in: departure).contains("Self.clearLocalSyncState(code: code"))

        let wipe = try source("KidHabitTracker/Services/DeviceLocalWipe.swift")
        let armBody = try body(of: "static func armClearingLocalState()", in: wipe)
        let clearAt = try XCTUnwrap(armBody.range(of: "MemberDeparture.clearLocalSyncState(code: code)"))
        let armAt = try XCTUnwrap(armBody.range(of: "\n        arm()"))
        XCTAssertLessThan(clearAt.lowerBound, armAt.lowerBound, "要在 arm() 清掉家庭代碼之前清")

        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let deleteBody = try body(of: "private func deleteLocalData()", in: settings)
        let clearInDelete = try XCTUnwrap(deleteBody.range(of: "MemberDeparture.clearLocalSyncState(code: code)"))
        let journalClear = try XCTUnwrap(deleteBody.range(of: "WholeFamilyDeletionJournal.clear()"))
        XCTAssertLessThan(clearInDelete.lowerBound, journalClear.lowerBound,
                          "代碼從進行中紀錄拿，要在它被清掉之前")
        // 建立者的「只清除這台／離開」（非成員路線那一支）與「已被刪除」頁的清除都走 armClearingLocalState。
        XCTAssertTrue(try body(of: "private func armDeferredDeviceWipe()", in: settings)
            .contains("DeviceLocalWipe.armClearingLocalState()"))
        let deleted = try source("KidHabitTracker/Views/Launch/FamilyDeletedView.swift")
        XCTAssertTrue(try body(of: "private func clearThisDevice()", in: deleted)
            .contains("DeviceLocalWipe.armClearingLocalState()"))
    }

    /// PR7 驗收必修 2：清理佇列在 App 冷啟動與每次回前景各試一次，**不依賴家庭代碼**
    /// （離開家庭之後代碼已清、同步那一輪根本不跑）。App 的生命週期無法單元測試，用原始碼比對釘住：
    /// 冷啟動那一處在 `init()`（`var body` 之前），回前景那一處在 `scenePhase == .active` 的區塊裡、
    /// 而且不包在 `families.first` 裡（離開之後這台可能已經沒有家庭）。
    /// 行為本身（沒有代碼也刪得掉）在 `MemberRouteTests.testCleanupQueueIsRetriedEvenWithoutAFamilyCode`。
    ///
    /// 負向對照（驗收時手動跑）：拿掉任何一個呼叫點 → 必翻紅。
    func testCleanupQueueIsRetriedAtLaunchAndOnEveryForegroundWithoutAFamily() throws {
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        let call = "await CloudKitSyncService.shared.retryPendingMemberRecordCleanup()"
        XCTAssertEqual(app.components(separatedBy: call).count - 1, 2, "冷啟動＋回前景各一處")
        let first = try XCTUnwrap(app.range(of: call))
        let sceneBody = try XCTUnwrap(app.range(of: "var body: some Scene {"))
        XCTAssertLessThan(first.lowerBound, sceneBody.lowerBound, "冷啟動那一處在 init()")
        let active = try XCTUnwrap(app.range(of: "if phase == .active, !isHaltedForRelaunch {"))
        let second = try XCTUnwrap(app.range(of: call, range: first.upperBound..<app.endIndex))
        XCTAssertLessThan(active.lowerBound, second.lowerBound, "回前景那一處在 scenePhase == .active 裡")
        let familyGate = try XCTUnwrap(app.range(of: "if let family = families.primary {",
                                                 range: active.upperBound..<app.endIndex))
        XCTAssertLessThan(second.lowerBound, familyGate.lowerBound, "不包在 families.primary（1.17.3 以前是 families.first）裡")

        let service = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        let retry = try body(of: "func retryPendingMemberRecordCleanup()", in: service)
        XCTAssertFalse(retry.contains("familyCode"), "不看家庭代碼")
        XCTAssertTrue(retry.contains("PendingMemberRecordCleanup.entries().isEmpty"),
                      "佇列空的時候只有一次 UserDefaults 讀取（開關從沒開過的家庭永遠是空的）")
        XCTAssertTrue(retry.contains("Self.isICloudSignedIn"), "沒登入 iCloud 不碰 CKContainer")
    }

    /// 隱私頁的清理文案要和實作一致（PR7 驗收必修 2 的附帶問題）：重試在「開啟或回到 App」、
    /// 最多保留天數就是佇列的 `retentionDays`；舊的「下次開啟 App 重試」（當時根本不會重試）不能再出現。
    func testPrivacyPageDescribesTheActualRetryBehaviour() throws {
        let page = try source("KidHabitTracker/Views/Parent/FamilySyncPrivacyView.swift")
        XCTAssertTrue(page.contains("之後每次開啟或回到 App 都會再試，最多 \(PendingMemberRecordCleanup.retentionDays) 天（需要登入 iCloud）"))
        XCTAssertFalse(page.contains("離線時會在下次開啟 App 重試"))
    }

    /// PR7 修正輪新增／改寫的文案三語齊全（編進 App bundle 的 en／ja 表查得到，不是退回 key 本身）。
    func testPR7FixStringsAreLocalizedInEnglishAndJapanese() throws {
        // 1.17.3（P2-1 D6）：隱私頁「離開家庭或清除這台裝置時…」那一句改寫成新字串（舊 key 已移除），
        // 新句子的三語在 `testDepartureStringsAreLocalizedInEnglishAndJapanese`。
        let keys = [
            "這台分辨不出這個差異來自哪裡，為了不重複加星，只能以家庭資料為準；需要的話可到「設定 → 小孩管理」點這個小孩，按「校正星星」調整。",
            "雙向同步暫停中。",
            "雙向同步暫停中，有 %lld 筆星星變動暫停傳回。",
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

    /// 1.17.3（P2-1 D6）：隱私頁照實寫「同一個 Apple ID 還有其他裝置時只移除這台的紀錄」，三語齊全。
    func testDepartureStringsAreLocalizedInEnglishAndJapanese() throws {
        let page = try source("KidHabitTracker/Views/Parent/FamilySyncPrivacyView.swift")
        XCTAssertTrue(page.contains("同一個 Apple ID 還有其他裝置在同步時，只移除這台的紀錄並清掉家庭資料內容，記錄留給那幾台繼續使用"))
        let keys = [
            "離開家庭或清除這台裝置時，會刪除自己留在雲端的同步資料；同一個 Apple ID 還有其他裝置在同步時，只移除這台的紀錄並清掉家庭資料內容，記錄留給那幾台繼續使用。當下離線刪不掉的，之後每次開啟或回到 App 都會再試，最多 180 天（需要登入 iCloud）。",
        ]
        for lproj in ["en", "ja", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"), lproj)
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
                XCTAssertNotEqual(value, "MISSING", "\(lproj) 缺：\(key)")
                if lproj != "zh-Hant" { XCTAssertNotEqual(value, key, "\(lproj) 還是中文原文：\(key)") }
            }
        }
    }

    /// 1.17.3（審查 P3-7 的文案）：「離開／只清除這台」的兩個確認框在雙向同步暫停中（開關關閉）時不說「先連上網路再試」
    /// （那時送不出去），改說要等雙向同步恢復；平常照舊。新的兩句三語齊全；設定頁兩個分支都在問之前記下是不是暫停中。
    func testDepartureConfirmationSaysToWaitForTwoWaySyncWhilePaused() throws {
        let online = TwoWaySyncNoticeText.memberDepartureUnsent(3, paused: false)
        XCTAssertEqual(online, String(localized: "這台還有 3 筆星星變動沒有傳回家庭，清除之後就送不出去了。要先連上網路再試一次嗎？"))
        let paused = TwoWaySyncNoticeText.memberDepartureUnsent(3, paused: true)
        XCTAssertEqual(paused, String(localized: "這台還有 3 筆星星變動沒有傳回家庭。雙向同步暫停中，要等它恢復才傳得回去；清除之後就送不出去了。"))
        let readiness = MemberDeparture.CreatorReadiness(unpublishedStarEvents: 0, unpublishedDeletionEntries: 2)
        XCTAssertEqual(TwoWaySyncNoticeText.creatorDepartureUnpublished(readiness, paused: true),
                       String(localized: "這台還有 2 筆刪除紀錄還沒發布給家庭。雙向同步暫停中，要等它恢復才發布得出去；清除之後就送不出去了。"))
        XCTAssertEqual(TwoWaySyncNoticeText.creatorDepartureUnpublished(readiness, paused: false),
                       String(localized: "這台還有 0 筆星星變動、2 筆刪除紀錄還沒發布給家庭，清除之後就送不出去了。要先連上網路再試一次嗎？"))
        XCTAssertFalse(paused.contains("連上網路"))

        let keys = ["這台還有 %lld 筆星星變動沒有傳回家庭。雙向同步暫停中，要等它恢復才傳得回去；清除之後就送不出去了。",
                    "這台還有 %lld 筆刪除紀錄還沒發布給家庭。雙向同步暫停中，要等它恢復才發布得出去；清除之後就送不出去了。"]
        for lproj in ["en", "ja", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"), lproj)
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
                XCTAssertNotEqual(value, "MISSING", "\(lproj) 缺：\(key)")
                XCTAssertTrue(value.contains("lld"), "\(lproj) 參數還在：\(value)")
                if lproj != "zh-Hant" { XCTAssertNotEqual(value, key, "\(lproj) 還是中文原文") }
            }
        }

        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let armBody = try body(of: "private func armDeferredDeviceWipe()", in: settings)
        let memberPaused = try XCTUnwrap(armBody.range(of: "departureWhileTwoWayPaused = syncService.memberPausedStarEvents != nil"))
        let memberAsk = try XCTUnwrap(armBody.range(of: "unsentStarEvents = readiness.unsentStarEvents"))
        XCTAssertLessThan(memberPaused.lowerBound, memberAsk.lowerBound, "成員分支：問之前記下是不是暫停中")
        let creatorPaused = try XCTUnwrap(armBody.range(
            of: "departureWhileTwoWayPaused = !countsOutbox && syncService.twoWaySyncRoute != .creator"))
        let creatorAsk = try XCTUnwrap(armBody.range(of: "creatorUnpublished = readiness"))
        XCTAssertLessThan(creatorPaused.lowerBound, creatorAsk.lowerBound, "建立者分支：問之前記下是不是暫停中")
        XCTAssertTrue(settings.contains("TwoWaySyncNoticeText.memberDepartureUnsent(unsentStarEvents ?? 0, paused: departureWhileTwoWayPaused)"))
        XCTAssertTrue(settings.contains("TwoWaySyncNoticeText.creatorDepartureUnpublished(readiness, paused: departureWhileTwoWayPaused)"))
    }

    // MARK: - 測試世界

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    /// 從 `marker` 起、到下一個同層成員宣告為止的原始碼片段。
    private func body(of marker: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: marker), marker)
        let rest = text[start.upperBound...]
        let ends = ["\n    private func ", "\n    static func ", "\n    func ", "\n    /// ",
                    "\n    @MainActor\n", "\n    @discardableResult\n", "\n    // MARK: "]
            .compactMap { rest.range(of: $0)?.lowerBound }
        return String(rest[..<(ends.min() ?? rest.endIndex)])
    }

    /// 1.17.4 審查 P3-2：同 Apple ID 加入的等待、學到的 ≤1.7 識別碼、重複資料的合併日誌也是這台的本機狀態，
    /// 離開／只清除這台／刪除整個家庭時一起清（別的代碼學到的識別碼不動）。
    func testClearLocalSyncStateClearsDuplicateGuardState() throws {
        let outbox = makeOutbox()
        let journalDirectory = tempRoot.appendingPathComponent("DuplicateMerge", isDirectory: true)
        try FileManager.default.createDirectory(at: journalDirectory, withIntermediateDirectories: true)
        let journal = DuplicateMergeJournal.url(in: journalDirectory)
        try Data("{}".utf8).write(to: journal)
        let snapshot = FamilySnapshotData(from: Family(name: "F", parentPIN: "0000"), profiles: [], hiddenChildIds: [])
        PendingSameAppleIDJoin(code: code, snapshot: snapshot).save(in: defaults)
        let learned = LegacyAlertMimic.Learned(deviceName: "legacy", learnedAt: now, lastSeenAt: now)
        LegacyAlertMimic.save(learned, code: code, in: defaults)
        LegacyAlertMimic.save(learned, code: "OTHER00009", in: defaults)

        MemberDeparture.clearLocalSyncState(code: code, outbox: outbox,
                                            creatorStore: CreatorSyncStore(directory: outbox.directory),
                                            mergeJournalDirectory: journalDirectory, defaults: defaults)

        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path), "合併日誌跟著清")
        XCTAssertNil(PendingSameAppleIDJoin.load(in: defaults), "同 Apple ID 加入的等待跟著清")
        XCTAssertNil(LegacyAlertMimic.load(code: code, in: defaults), "這個代碼學到的 ≤1.7 識別碼跟著清")
        XCTAssertNotNil(LegacyAlertMimic.load(code: "OTHER00009", in: defaults), "別的代碼不動")
    }

    private func makeOutbox() -> StarEventOutbox {
        StarEventOutbox(directory: tempRoot.appendingPathComponent("outbox", isDirectory: true))
    }

    /// 1.17.3（P2-1 D4）：這台的代號（`MemberDeparture` 現在一定要帶）。
    private let myTag = "tag-mine"

    private func makeDeparture(_ gateway: FakeFamilyCloudGateway,
                               outbox: StarEventOutbox? = nil) -> MemberDeparture {
        MemberDeparture(code: code, gateway: gateway,
                        outbox: outbox ?? makeOutbox(), deviceTag: myTag, defaults: defaults)
    }

    /// `tags`：記錄上 activation 的裝置代號（nil＝沒有 activation，和 1.17.3 以前的種法相同）。
    private func seedMyRecord(_ gateway: FakeFamilyCloudGateway, withContent: Bool, tags: [String]? = nil) async {
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        record.state = MemberRecordState.active
        record.dataJSON = withContent ? Data("{\"version\":4}".utf8) : nil
        record.contentHash = withContent ? "hash" : nil
        record.activation = tags.map { MemberActivation(activatedAt: now, generation: 1, reviewedByDevice: $0).encoded() }
            ?? nil
        record.modificationDate = now
        await gateway.setMemberRecord(record)
    }

    private func seedFamily(_ gateway: FakeFamilyCloudGateway, extras: FamilyRecordExtras) async {
        var fields: [String: FamilyFieldValue] = [
            "familyCode": .string(code),
            "updatedAt": .date(now),
            "deviceName": .string("_seeded_device")
        ]
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: creator)
    }
}
