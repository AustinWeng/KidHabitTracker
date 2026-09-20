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

    // MARK: - 測試世界

    private func makeOutbox() -> StarEventOutbox {
        StarEventOutbox(directory: tempRoot.appendingPathComponent("outbox", isDirectory: true))
    }

    private func makeDeparture(_ gateway: FakeFamilyCloudGateway,
                               outbox: StarEventOutbox? = nil) -> MemberDeparture {
        MemberDeparture(code: code, gateway: gateway,
                        outbox: outbox ?? makeOutbox(), defaults: defaults)
    }

    private func seedMyRecord(_ gateway: FakeFamilyCloudGateway, withContent: Bool) async {
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        record.state = MemberRecordState.active
        record.dataJSON = withContent ? Data("{\"version\":4}".utf8) : nil
        record.contentHash = withContent ? "hash" : nil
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
