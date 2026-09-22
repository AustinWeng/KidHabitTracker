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

        MemberDeparture.clearLocalSyncState(code: "", outbox: outbox, creatorStore: creatorStore, defaults: defaults)
        XCTAssertNotNil(creatorStore.loadMirror(code: other), "空代碼什麼都不做")
        // 再清一次已經空的代碼：沒有檔案也不會炸。
        MemberDeparture.clearLocalSyncState(code: code, outbox: outbox, creatorStore: creatorStore, defaults: defaults)
        XCTAssertNil(creatorStore.loadMirror(code: code))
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
