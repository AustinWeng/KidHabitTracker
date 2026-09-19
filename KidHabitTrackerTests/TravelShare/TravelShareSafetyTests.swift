import XCTest
import SwiftData
@testable import KidHabitTracker

/// WP3（同步安全稽核 travel A1–A14、mirror A1／A5／A10；FAMILY_DELETE_1.16_SPEC 第十六節）：
/// 旅行共享引擎的防護。每條稽核的重現資料都在這裡跑一次，確認修正後不再發生。
/// 公開庫 FamilySync 的 _icloud 是 Write 還是 Create 與這些路徑無關（旅行共享走第二個容器的
/// 私有庫／共享庫）；A6 的 owner 資格讓兩種權限下的行為一致（只有建立者的 Apple ID 建 zone）。
@MainActor
final class TravelShareSafetyTests: XCTestCase {

    nonisolated private static let familyCode = "TEST123456"
    nonisolated private static let otherCode = "OTHERCODE1"

    /// `override`：第 `applyOverrideOnCall` 次（含）之後的家庭同步把 Family 四欄改成它（模擬
    /// conditional save 後 merge 進來的贏家）。
    @MainActor
    final class FakeFamilySync: TravelShareFamilySyncing {
        var calls = 0
        var uploadResult = true
        var override: TravelShareFamilyClaim?
        var applyOverrideOnCall = 1
        func syncFamilyAndWait(container: ModelContainer) async -> Bool {
            calls += 1
            if calls >= applyOverrideOnCall, let override,
               let family = try? container.mainContext.fetch(FetchDescriptor<Family>()).first {
                family.travelShareURL = override.url
                family.travelShareUpdatedAt = override.updatedAt
                family.travelShareGeneration = override.generation
                family.travelOwnerRecordName = override.ownerRecordName
                try? container.mainContext.save()
            }
            return uploadResult
        }
    }

    final class Box<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: Value
        init(_ value: Value) { _value = value }
        var value: Value {
            get { lock.withLock { _value } }
            set { lock.withLock { _value = newValue } }
        }
    }

    private struct Harness {
        let container: ModelContainer
        let gateway: FakeTravelShareGateway
        let familySync: FakeFamilySync
        let status: TravelShareStatus
        let store: TravelShareStateStore
        let engine: TravelShareEngine
        let family: Family
        let code: Box<String>
        let eligibility: Box<TravelShareOwnerEligibility>

        var state: TravelShareState { store.load(familyCode: TravelShareSafetyTests.familyCode) }
        func verifyContext() -> ModelContext { ModelContext(container) }
    }

    private var tempDirs: [URL] = []
    private var savedDefaults: [String: Any?] = [:]
    private static let defaultsKeys = [
        TravelShareSettings.enabledKey, TravelShareSettings.allowsCellularKey,
        TravelShareSettings.iCloudSyncKey, TravelShareSettings.introShownKey,
        TravelShareSettings.pendingZoneWipesKey, TravelShareSettings.localDeletionsKey,
    ]

    override func setUp() async throws {
        for key in Self.defaultsKeys {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
        }
        TravelShareSettings.isEnabled = true
        TravelShareSettings.allowsCellular = true
        TravelShareSettings.isICloudSyncEnabled = true
        TravelShareSettings.hasConfirmedIntro = true
        TravelShareSettings.pendingZoneWipes = []
        TravelShareSettings.clearLocalDeletions()
    }

    override func tearDown() async throws {
        for key in Self.defaultsKeys {
            if let value = savedDefaults[key] ?? nil {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
    }

    private func newTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TravelShareSafetyTests-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private static func inMemoryContainer() throws -> ModelContainer {
        try ModelContainer(
            for: Schema(ModelStoreLayout.allModelTypes),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
    }

    private func makeHarness(
        container providedContainer: ModelContainer? = nil,
        requiresPersistentTravelStore: Bool = false,
        stateStore providedStore: TravelShareStateStore? = nil,
        gateway providedGateway: FakeTravelShareGateway? = nil
    ) async throws -> Harness {
        let container = try providedContainer ?? Self.inMemoryContainer()
        let family: Family
        if let existing = try container.mainContext.fetch(FetchDescriptor<Family>()).first {
            family = existing
        } else {
            family = Family(name: "測試家庭", parentPIN: "0000")
            container.mainContext.insert(family)
            try container.mainContext.save()
        }
        let store = try providedStore ?? TravelShareStateStore(directory: newTempDir("state"))
        let gateway = providedGateway ?? FakeTravelShareGateway()
        let familySync = FakeFamilySync()
        let status = TravelShareStatus()
        let code = Box(Self.familyCode)
        let eligibility = Box(TravelShareOwnerEligibility.eligible)
        let engine = TravelShareEngine(configuration: .init(
            gateway: gateway,
            familySync: familySync,
            stateStore: store,
            status: status,
            isAvailable: { true },
            familyCode: { code.value },
            throttleInterval: 0,
            localChangeDebounce: 0,
            ownerEligibility: { _ in eligibility.value },
            requiresPersistentTravelStore: requiresPersistentTravelStore
        ))
        await engine.configure(container: container)
        return Harness(
            container: container, gateway: gateway, familySync: familySync, status: status, store: store,
            engine: engine, family: family, code: code, eligibility: eligibility
        )
    }

    private func day(_ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2025, month: 7, day: d))!
    }

    @discardableResult
    private func seedLocalTrip(
        _ h: Harness, familyId: UUID?? = nil, title: String = "沖繩親子遊", imageData: Data? = Data([0xFF, 0xD8, 0x01])
    ) throws -> (trip: TravelTrip, place: TravelPlace, photo: TravelPhoto) {
        let context = h.container.mainContext
        let trip = TravelTrip(familyId: familyId ?? h.family.id, title: title, startDate: day(20), endDate: day(24))
        context.insert(trip)
        let place = TravelPlace(trip: trip, name: "美麗海水族館", countryCode: "JP", latitude: 26.694, longitude: 127.878, visitedAt: day(21), geocodeStatus: .done)
        context.insert(place)
        let photo = TravelPhoto(place: place, imageData: imageData, takenAt: day(21), sortOrder: 0)
        context.insert(photo)
        try context.save()
        return (trip, place, photo)
    }

    private func makeMeOwner(_ h: Harness) async throws {
        h.family.travelShareURL = await h.gateway.shareURL
        h.family.travelShareUpdatedAt = Date()
        h.family.travelShareGeneration = 0
        h.family.travelOwnerRecordName = await h.gateway.me
        try h.container.mainContext.save()
    }

    private func setClaim(_ h: Harness, url: String?, owner: String?, generation: Int?) throws {
        h.family.travelShareURL = url
        h.family.travelShareUpdatedAt = url == nil ? nil : Date()
        h.family.travelShareGeneration = generation
        h.family.travelOwnerRecordName = owner
        try h.container.mainContext.save()
    }

    private func counts(_ context: ModelContext) throws -> (trips: Int, places: Int, photos: Int) {
        (try context.fetchCount(FetchDescriptor<TravelTrip>()),
         try context.fetchCount(FetchDescriptor<TravelPlace>()),
         try context.fetchCount(FetchDescriptor<TravelPhoto>()))
    }

    // MARK: - A1／mirror A1：Travel.store 退到記憶體模式時引擎完全不動

    func testFallbackInMemoryTravelStoreBlocksEveryCloudCall() async throws {
        let dir = try newTempDir("fallback2")
        let container = try ModelStoreLayout.makeContainer(
            primary: ModelStoreLayout.primaryConfiguration(url: dir.appendingPathComponent("KidHabitTracker.store")),
            travel: ModelStoreLayout.travelInMemoryConfiguration()
        )
        XCTAssertEqual(TravelStoreHealth.of(container), .inMemory)
        let h = try await makeHarness(container: container, requiresPersistentTravelStore: true)
        try await makeMeOwner(h)
        // 上一次正常啟動留下的 state：owner、推過三筆
        var previous = TravelShareState()
        previous.role = .owner
        previous.zoneID = await h.gateway.ownerZoneID(familyCode: Self.familyCode)
        previous.shareURL = await h.gateway.shareURL
        previous.userRecordName = await h.gateway.me
        for id in ["trip", "place", "photo"] { previous.markPushed(id: id, type: "TravelTrip", updatedAt: day(1)) }
        try h.store.save(previous, familyCode: Self.familyCode)
        TravelShareSettings.pendingZoneWipes = [
            TravelSharePendingZoneWipe(familyCode: "OLD1", zoneID: TravelShareZoneID(zoneName: "TravelShare-OLD1", ownerName: "__defaultOwner__")),
        ]

        for reason in TravelShareSyncReason.allCases {
            await h.engine.syncNow(reason: reason)
        }
        await h.engine.retryPendingZoneWipes()

        let calls = await h.gateway.calls
        XCTAssertTrue(calls.isEmpty, "記憶體模式：不拉、不推、不刪 zone、不重試待清單：\(calls)")
        XCTAssertEqual(h.status.phase, .error(.travelStoreUnavailable))
        XCTAssertEqual(h.state, previous, "state 檔原封不動（之後 Travel.store 恢復照常接續）")
        XCTAssertEqual(TravelShareSettings.pendingZoneWipes.count, 1)
    }

    func testHealthyDiskLayoutPassesTheTravelStoreGate() async throws {
        let dir = try newTempDir("healthy")
        let container = try ModelStoreLayout.makeContainer(
            primary: ModelStoreLayout.primaryConfiguration(url: dir.appendingPathComponent("KidHabitTracker.store")),
            travel: ModelStoreLayout.travelConfiguration(url: dir.appendingPathComponent("Travel.store"))
        )
        XCTAssertEqual(TravelStoreHealth.of(container), .persistent)
        let h = try await makeHarness(container: container, requiresPersistentTravelStore: true)

        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(h.state.role, .owner)
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testContainerWithoutNamedTravelStoreIsTreatedAsUnsafe() throws {
        XCTAssertEqual(TravelStoreHealth.of(try Self.inMemoryContainer()), .missing)
    }

    /// 稽核重現：Travel.store 是空的（記憶體模式守門被繞過、或清除後重開成全新空檔）而 state 檔還記著
    /// 推過的每一筆 → 以前 push 把整個共享區域刪光；現在一筆都不刪，下一輪全量重抓把雲端版本拉回本機。
    func testEmptyTravelStoreWithSurvivingStateRefetchesInsteadOfDeletingEverything() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.pushedStamps.count, 3)

        let container2 = try Self.inMemoryContainer()
        let family2 = Family(name: "測試家庭", parentPIN: "0000")
        family2.travelShareURL = h.family.travelShareURL
        family2.travelShareUpdatedAt = h.family.travelShareUpdatedAt
        family2.travelShareGeneration = h.family.travelShareGeneration
        family2.travelOwnerRecordName = h.family.travelOwnerRecordName
        container2.mainContext.insert(family2)
        try container2.mainContext.save()
        let h2 = try await makeHarness(container: container2, stateStore: h.store, gateway: h.gateway)

        await h2.engine.syncNow(reason: .appForeground)

        let deleted = await h.gateway.deletedIDs
        XCTAssertTrue(deleted.isEmpty, "本機空了不是使用者刪的，不能刪共享區域：\(deleted)")
        let remaining = await h.gateway.serverStore.count
        XCTAssertEqual(remaining, 3)
        XCTAssertTrue(h2.state.pushedStamps.isEmpty, "沒有刪除意圖的遺失：stamp 拿掉")
        XCTAssertNil(h2.state.zoneChangeToken, "下一輪全量重抓")

        await h.gateway.queueServerStoreAsZoneChanges()
        await h2.engine.syncNow(reason: .manual)
        let restored = try counts(h2.verifyContext())
        XCTAssertEqual(restored.trips, 1, "雲端版本拉回本機")
        XCTAssertEqual(restored.places, 1)
        XCTAssertEqual(restored.photos, 1)
        XCTAssertEqual(try h2.verifyContext().fetch(FetchDescriptor<TravelTrip>()).first?.id, seeded.trip.id)
        let deletedAfter = await h.gateway.deletedIDs
        XCTAssertTrue(deletedAfter.isEmpty)
    }

    // MARK: - A1(3)：使用者刪除記進本機刪除清單

    func testRemovalHelpersRecordExplicitDeletionsAfterSaving() throws {
        let container = try Self.inMemoryContainer()
        let context = container.mainContext
        let family = Family(name: "f", parentPIN: "0000")
        context.insert(family)
        let trip = TravelTrip(familyId: family.id, title: "t", startDate: day(1), endDate: day(2))
        context.insert(trip)
        let placeA = TravelPlace(trip: trip, name: "A", countryCode: "JP", latitude: 1, longitude: 2, visitedAt: day(1), geocodeStatus: .done)
        let placeB = TravelPlace(trip: trip, name: "B", countryCode: "JP", latitude: 1, longitude: 2, visitedAt: day(1), geocodeStatus: .done)
        context.insert(placeA)
        context.insert(placeB)
        let photoA1 = TravelPhoto(place: placeA, imageData: Data([1]))
        let photoA2 = TravelPhoto(place: placeA, imageData: Data([2]))
        let photoB = TravelPhoto(place: placeB, imageData: Data([3]))
        [photoA1, photoA2, photoB].forEach(context.insert)
        try context.save()
        let ids = (trip: trip.id, a: placeA.id, b: placeB.id, a1: photoA1.id, a2: photoA2.id, bPhoto: photoB.id)

        try TravelPhotoRemoval.removePhoto(photoA1, in: context)
        XCTAssertEqual(TravelShareSettings.localDeletions[ids.a1.uuidString]?.recordType, TravelShareCodec.photoType)

        try TravelPhotoRemoval.removePlace(placeA, in: context)
        XCTAssertEqual(TravelShareSettings.localDeletions[ids.a.uuidString]?.recordType, TravelShareCodec.placeType)
        XCTAssertEqual(TravelShareSettings.localDeletions[ids.a2.uuidString]?.recordType, TravelShareCodec.photoType,
                       "地點 cascade 的照片一起記")

        XCTAssertTrue(try TravelPhotoRemoval.removeTrip(id: ids.trip, in: context))
        let ledger = TravelShareSettings.localDeletions
        XCTAssertEqual(ledger[ids.trip.uuidString]?.recordType, TravelShareCodec.tripType)
        XCTAssertEqual(ledger[ids.b.uuidString]?.recordType, TravelShareCodec.placeType)
        XCTAssertEqual(ledger[ids.bPhoto.uuidString]?.recordType, TravelShareCodec.photoType)
        XCTAssertFalse(try TravelPhotoRemoval.removeTrip(id: ids.trip, in: context), "已經不在 → 什麼都不做")

        // 清單會修剪過期項目
        TravelShareSettings.clearLocalDeletions()
        TravelShareSettings.recordLocalDeletions([TravelShareDeletion(id: "old", recordType: "TravelTrip")],
                                                 at: Date().addingTimeInterval(-TravelShareSettings.localDeletionRetention - 60))
        TravelShareSettings.recordLocalDeletions([TravelShareDeletion(id: "new", recordType: "TravelTrip")])
        XCTAssertEqual(Set(TravelShareSettings.localDeletions.keys), ["new"])
    }

    // MARK: - A13：離線刪除後換 zone，刪除照樣推進新的 zone

    func testOfflineDeletionSurvivesZoneSwitchAndIsPushedIntoTheNewZone() async throws {
        let h = try await makeHarness()
        try setClaim(h, url: "https://www.icloud.com/share/OWNER-B", owner: "_user_B", generation: 0)
        let tripDTO = TravelTripDTO(
            id: UUID().uuidString, familyCode: Self.familyCode, title: "遠端旅行", startDate: day(1), endDate: day(3), note: "",
            participantIds: "", coverPhotoId: nil, createdAt: day(1), updatedAt: day(2), schemaVersion: TravelShareSchema.version
        )
        await h.gateway.set {
            $0.metadataStatus = .accepted
            $0.pendingZoneRecords = [.trip(tripDTO)]
        }
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .participant)
        XCTAssertEqual(try counts(h.verifyContext()).trips, 1)

        // 離線刪掉：推送失敗
        XCTAssertTrue(try TravelPhotoRemoval.removeTrip(id: try XCTUnwrap(UUID(uuidString: tripDTO.id)), in: h.container.mainContext))
        await h.gateway.set { $0.modifyError = .network }
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.status.phase, .error(.network))
        XCTAssertNotNil(TravelShareSettings.localDeletions[tripDTO.id])

        // owner 重建了 zone（同一個家庭、新的 share URL），並把它本機的這趟旅行重推進新 zone
        try setClaim(h, url: "https://www.icloud.com/share/OWNER-B2", owner: "_user_B", generation: 1)
        await h.gateway.set {
            $0.modifyError = nil
            $0.pendingZoneRecords = [.trip(tripDTO)]
        }
        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(h.state.shareURL, "https://www.icloud.com/share/OWNER-B2")
        XCTAssertEqual(try counts(h.verifyContext()).trips, 0, "刪掉的旅行沒有被新 zone 救回來")
        let deleted = await h.gateway.deletedIDs
        XCTAssertTrue(deleted.contains(tripDTO.id), "刪除推進新的 zone")
        XCTAssertTrue(TravelShareSettings.localDeletions.isEmpty)
    }

    // MARK: - A2／mirror A5：待清單不刪重新加入後的 zone

    func testPendingWipeNeverDeletesTheZoneAfterRejoiningTheSameCode() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .owner)

        h.code.value = ""
        await h.gateway.set { $0.deleteZoneError = .network }
        do { try await h.engine.wipeSharedZoneIfOwner(familyCode: Self.familyCode, deferOnFailure: true) } catch {}
        await h.engine.resetState()
        let queued = try XCTUnwrap(TravelShareSettings.pendingZoneWipes.first)
        let shareURL = await h.gateway.shareURL
        let me = await h.gateway.me
        XCTAssertEqual(queued.shareURL, shareURL, "排入時記下 share URL")
        XCTAssertEqual(queued.userRecordName, me, "與 Apple ID")

        // 重新加入同一個代碼，又成為 owner
        h.code.value = Self.familyCode
        await h.gateway.set { $0.deleteZoneError = nil }
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertTrue(TravelShareSettings.pendingZoneWipes.isEmpty, "重開同代碼的 zone 前把舊項目作廢")
        let before = await h.gateway.deletedZones.count

        await h.engine.retryPendingZoneWipes()
        let after = await h.gateway.deletedZones.count
        XCTAssertEqual(after, before, "正在用的 zone 沒被刪")
        XCTAssertEqual(h.state.role, .owner)
    }

    func testRetryDropsEntryForTheCodeThisDeviceIsUsing() async throws {
        let h = try await makeHarness()
        TravelShareSettings.pendingZoneWipes = [
            TravelSharePendingZoneWipe(familyCode: Self.familyCode, zoneID: TravelShareZoneID(zoneName: "TravelShare-\(Self.familyCode)", ownerName: "__defaultOwner__")),
        ]
        await h.engine.retryPendingZoneWipes()
        let deleted = await h.gateway.deletedZones
        XCTAssertTrue(deleted.isEmpty)
        XCTAssertTrue(TravelShareSettings.pendingZoneWipes.isEmpty)
    }

    func testRetryOnlyDeletesTheZoneWhoseShareStillMatches() async throws {
        let h = try await makeHarness()
        let recreated = TravelShareZoneID(zoneName: "TravelShare-OLD1", ownerName: "__defaultOwner__")
        let same = TravelShareZoneID(zoneName: "TravelShare-OLD2", ownerName: "__defaultOwner__")
        let gone = TravelShareZoneID(zoneName: "TravelShare-OLD3", ownerName: "__defaultOwner__")
        let otherAccount = TravelShareZoneID(zoneName: "TravelShare-OLD4", ownerName: "__defaultOwner__")
        let me = await h.gateway.me
        await h.gateway.set {
            $0.ownedZones = [
                "TravelShare-OLD1": "https://share/NEW-1",
                "TravelShare-OLD2": "https://share/OLD-2",
                "TravelShare-OLD4": "https://share/OLD-4",
            ]
        }
        TravelShareSettings.pendingZoneWipes = [
            TravelSharePendingZoneWipe(familyCode: "OLD1", zoneID: recreated, shareURL: "https://share/OLD-1", userRecordName: me),
            TravelSharePendingZoneWipe(familyCode: "OLD2", zoneID: same, shareURL: "https://share/OLD-2", userRecordName: me),
            TravelSharePendingZoneWipe(familyCode: "OLD3", zoneID: gone, shareURL: "https://share/OLD-3", userRecordName: me),
            TravelSharePendingZoneWipe(familyCode: "OLD4", zoneID: otherAccount, shareURL: "https://share/OLD-4", userRecordName: "_someone_else"),
        ]

        await h.engine.retryPendingZoneWipes()

        let deleted = await h.gateway.deletedZones.map(\.zoneID)
        XCTAssertEqual(deleted, [same], "只刪 share 還是當初那個的 zone")
        XCTAssertEqual(TravelShareSettings.pendingZoneWipes.map(\.familyCode), ["OLD4"],
                       "重建過／已不在的移出；換了 Apple ID 的留著等切回原帳號")
    }

    func testLegacyPendingEntryWithoutShareURLStillRetries() async throws {
        TravelShareSettings.pendingZoneWipes = [
            TravelSharePendingZoneWipe(familyCode: "OLD1", zoneID: TravelShareZoneID(zoneName: "TravelShare-OLD1", ownerName: "__defaultOwner__")),
        ]
        let h = try await makeHarness()
        await h.engine.retryPendingZoneWipes()
        let deleted = await h.gateway.deletedZones.count
        XCTAssertEqual(deleted, 1, "1.16.0 (1) 排進來的舊項目（代碼不是目前在用的）照舊重試")
        XCTAssertTrue(TravelShareSettings.pendingZoneWipes.isEmpty)
    }

    func testPendingWipeRecordsShareURLAndDecodesLegacyEntries() throws {
        let legacyJSON = #"[{"familyCode":"OLD1","zoneID":{"zoneName":"TravelShare-OLD1","ownerName":"__defaultOwner__"}}]"#
        let legacy = try JSONDecoder().decode([TravelSharePendingZoneWipe].self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.first?.familyCode, "OLD1")
        XCTAssertNil(legacy.first?.shareURL)
        XCTAssertNil(legacy.first?.userRecordName)
    }

    // MARK: - A3：同一個 Apple ID 的 claim 換了不刪 zone、不互搶

    /// 稽核重現：同 Apple ID 的另一台在別的代碼當 owner，claim 經鏡射寫進這個 Family。
    func testOwnerKeepsItsZoneWhenMirroredClaimPointsToAnotherCodesZone() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        let live = try XCTUnwrap(h.state.zoneID)
        let ensure1 = await h.gateway.ensureZoneCalls
        let otherURL = "https://www.icloud.com/share/ZONE-OF-OTHER-CODE"
        await h.gateway.set { $0.zoneNameByURL[otherURL] = "TravelShare-\(Self.otherCode)" }
        try setClaim(h, url: otherURL, owner: await h.gateway.me, generation: 1)

        await h.engine.syncNow(reason: .manual)
        await h.engine.syncNow(reason: .manual)

        let deleted = await h.gateway.deletedZones
        XCTAssertTrue(deleted.isEmpty, "同一個 Apple ID 的 claim：絕不刪 zone")
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertEqual(h.state.zoneID, live)
        XCTAssertEqual(h.family.travelShareGeneration, 1, "不搶回 claim（兩台互相改寫會讓全家一直換 zone）")
        XCTAssertEqual(h.family.travelShareURL, otherURL)
        let ensure2 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure2, ensure1)
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testOwnerKeepsItsZoneWhenTheClaimIsCleared() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.engine.syncNow(reason: .manual)
        let live = try XCTUnwrap(h.state.zoneID)
        try setClaim(h, url: nil, owner: nil, generation: nil)

        await h.engine.syncNow(reason: .manual)

        let deleted = await h.gateway.deletedZones
        XCTAssertTrue(deleted.isEmpty, "claim 被另一台清掉（家庭快照 merge 會補回）不是刪 zone 的理由")
        XCTAssertEqual(h.state.zoneID, live)
        XCTAssertEqual(h.state.role, .owner)
    }

    func testFreshDeviceWaitsWhenSameAppleIDOwnsAnotherCodesZone() async throws {
        let h = try await makeHarness()
        let otherURL = "https://www.icloud.com/share/ZONE-OF-OTHER-CODE"
        await h.gateway.set { $0.zoneNameByURL[otherURL] = "TravelShare-\(Self.otherCode)" }
        try setClaim(h, url: otherURL, owner: await h.gateway.me, generation: 3)

        await h.engine.syncNow(reason: .manual)

        let ensure = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure, 0, "不在這個代碼上另建 zone、改寫 claim")
        XCTAssertEqual(h.state.role, .none)
        XCTAssertEqual(h.status.phase, .waitingForOwner)
        XCTAssertEqual(h.family.travelShareURL, otherURL)
        XCTAssertEqual(h.family.travelShareGeneration, 3)
    }

    func testOwnerFollowsItsOwnZoneWhenAnotherDeviceRecreatedTheShare() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        let live = try XCTUnwrap(h.state.zoneID)
        // 同 Apple ID 的另一台重建了這個 zone 的 share（同一個私有庫、同一個 zone）
        let newURL = "https://www.icloud.com/share/FAKE-A2"
        await h.gateway.set {
            $0.shareURL = newURL
            $0.ownedZones[live.zoneName] = newURL
        }
        try setClaim(h, url: newURL, owner: await h.gateway.me, generation: 1)

        await h.engine.syncNow(reason: .manual)

        let deleted = await h.gateway.deletedZones
        XCTAssertTrue(deleted.isEmpty)
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertEqual(h.state.zoneID, live)
        XCTAssertEqual(h.state.shareURL, newURL)
        XCTAssertEqual(h.family.travelShareGeneration, 1)
    }

    // MARK: - A4：別的家庭代碼的共享一律不加入

    func testJoinNeverAcceptsAShareOfAnotherFamilyCode() async throws {
        let h = try await makeHarness()
        try seedLocalTrip(h)
        let otherURL = "https://www.icloud.com/share/OLD-FAMILY-ZONE"
        await h.gateway.set {
            $0.zoneNameByURL[otherURL] = "TravelShare-\(Self.otherCode)"
            $0.metadataStatus = .pending
        }
        try setClaim(h, url: otherURL, owner: "_user_OLD", generation: 0)

        await h.engine.syncNow(reason: .manual)

        let accepted = await h.gateway.acceptedURLs
        XCTAssertTrue(accepted.isEmpty, "別家的 share 不 accept")
        let saved = await h.gateway.savedRecords
        XCTAssertTrue(saved.isEmpty, "這個家庭的旅行不推進別家的 zone")
        XCTAssertEqual(h.state.role, .none)
        XCTAssertEqual(h.status.phase, .waitingForOwner)
    }

    func testOwnerIgnoresAnotherAppleIDsClaimForAnotherFamily() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.engine.syncNow(reason: .manual)
        let live = try XCTUnwrap(h.state.zoneID)
        let otherURL = "https://www.icloud.com/share/OLD-FAMILY-ZONE"
        await h.gateway.set {
            $0.zoneNameByURL[otherURL] = "TravelShare-\(Self.otherCode)"
            $0.metadataStatus = .accepted
        }
        try setClaim(h, url: otherURL, owner: "_user_OLD", generation: 5)

        await h.engine.syncNow(reason: .manual)

        let deleted = await h.gateway.deletedZones
        XCTAssertTrue(deleted.isEmpty, "別家的 claim 不是這個家庭的選舉結果：不刪自己的 zone")
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertEqual(h.state.zoneID, live)
    }

    func testParticipantStaysInItsZoneWhenClaimPointsToAnotherFamily() async throws {
        let h = try await makeHarness()
        try setClaim(h, url: "https://www.icloud.com/share/OWNER-B", owner: "_user_B", generation: 0)
        await h.gateway.set { $0.metadataStatus = .accepted }
        await h.engine.syncNow(reason: .manual)
        let zone = try XCTUnwrap(h.state.zoneID)
        XCTAssertEqual(h.state.role, .participant)

        let otherURL = "https://www.icloud.com/share/OLD-FAMILY-ZONE"
        await h.gateway.set { $0.zoneNameByURL[otherURL] = "TravelShare-\(Self.otherCode)" }
        try setClaim(h, url: otherURL, owner: "_user_OLD", generation: 9)
        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(h.state.role, .participant)
        XCTAssertEqual(h.state.zoneID, zone, "留在這個家庭的 zone（不重設、不跟到別家）")
        XCTAssertEqual(h.state.shareURL, "https://www.icloud.com/share/OWNER-B")
    }

    /// 選舉的 conditional save 之後 merge 進來的是別家的 claim：不刪自己剛建（或原本就有）的 zone、不加入。
    func testElectionLostToAnotherFamilysClaimKeepsTheZoneAndDoesNotJoin() async throws {
        let h = try await makeHarness()
        let otherURL = "https://www.icloud.com/share/OLD-FAMILY-ZONE"
        await h.gateway.set {
            $0.zoneNameByURL[otherURL] = "TravelShare-\(Self.otherCode)"
            $0.metadataStatus = .pending
        }
        h.familySync.override = TravelShareFamilyClaim(url: otherURL, updatedAt: day(1), generation: 0, ownerRecordName: "_user_OLD")
        h.familySync.applyOverrideOnCall = 2

        await h.engine.syncNow(reason: .manual)

        let deleted = await h.gateway.deletedZones
        XCTAssertTrue(deleted.isEmpty, "別家的 claim 贏了 merge 不算落選：不刪 zone")
        let accepted = await h.gateway.acceptedURLs
        XCTAssertTrue(accepted.isEmpty)
        XCTAssertEqual(h.status.phase, .waitingForOwner)
    }

    func testSettingsJoinTakesTheJoinedFamilysClaimAndClearsPendingWipes() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let applyImport = try XCTUnwrap(settings.range(of: "private func applyImport("))
        let rest = settings[applyImport.upperBound...]
        let override = try XCTUnwrap(rest.range(of: "currentFamily.travelShareURL = snapshot.travelShareURL"),
                                     "加入代碼：旅行共享 claim 以對方快照為準")
        let owner = try XCTUnwrap(rest.range(of: "currentFamily.travelOwnerRecordName = snapshot.travelOwnerRecordName"))
        let commit = try XCTUnwrap(rest.range(of: "familyCode = code"))
        XCTAssertLessThan(override.lowerBound, commit.lowerBound)
        XCTAssertLessThan(owner.lowerBound, commit.lowerBound)
        XCTAssertTrue(rest.contains("TravelShareSettings.removePendingZoneWipe(familyCode: code)"))
        let onboarding = try source("KidHabitTracker/Views/Launch/ProfilePickerView.swift")
        XCTAssertTrue(onboarding.contains("TravelShareSettings.removePendingZoneWipe(familyCode: code)"))
    }

    // MARK: - A6：只有建立家庭的 Apple ID 建共享區域

    func testNonCreatorNeverCreatesTheSharedZone() async throws {
        let h = try await makeHarness()
        try seedLocalTrip(h)
        h.eligibility.value = .notCreator

        await h.engine.syncNow(reason: .manual)

        let ensure = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure, 0)
        XCTAssertNil(h.family.travelShareURL, "Family 的 claim 不寫")
        XCTAssertEqual(h.state.role, .none)
        XCTAssertEqual(h.status.phase, .waitingForOwner)
        let saved = await h.gateway.savedRecords
        XCTAssertTrue(saved.isEmpty)
    }

    func testUnknownEligibilityWaitsThenElectsOnceConfirmed() async throws {
        let h = try await makeHarness()
        h.eligibility.value = .unknown
        await h.engine.syncNow(reason: .manual)
        let ensure1 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure1, 0)
        XCTAssertEqual(h.status.phase, .waitingForOwner)

        h.eligibility.value = .eligible
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testNonCreatorParticipantDoesNotTakeOverWhenTheShareDisappears() async throws {
        let h = try await makeHarness()
        try setClaim(h, url: "https://www.icloud.com/share/OWNER-B", owner: "_user_B", generation: 0)
        await h.gateway.set { $0.metadataStatus = .accepted }
        h.eligibility.value = .notCreator
        await h.engine.syncNow(reason: .manual)
        let zone = try XCTUnwrap(h.state.zoneID)

        await h.gateway.set {
            $0.deletedZonesOnce = [zone]
            $0.metadataError = .unknownItem
        }
        await h.engine.syncNow(reason: .manual)
        await h.engine.syncNow(reason: .manual)
        await h.engine.syncNow(reason: .manual)

        let ensure = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure, 0, "不是建立者：連續多輪 share 不在也不接手")
        XCTAssertEqual(h.family.travelShareGeneration, 0)
        XCTAssertEqual(h.status.phase, .waitingForOwner)
    }

    func testOwnerEligibilityFollowsThePinnedCreatorRelation() {
        XCTAssertEqual(TravelShareOwnerEligibility(.sameAsCreator), .eligible)
        XCTAssertEqual(TravelShareOwnerEligibility(.differentFromCreator), .notCreator)
        XCTAssertEqual(TravelShareOwnerEligibility(.unknown), .unknown)
    }

    // MARK: - A7：沒下載完的照片不推成沒圖；缺圖由有 bytes 的裝置補傳

    /// 稽核重現：換 zone 後 stamps 清空，本機只有 metadata 的照片以前會被推成 hasImage=false。
    func testMetadataOnlyPhotoIsNeverPushedIntoAFreshZone() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h, imageData: nil)
        XCTAssertNil(seeded.photo.imageFetchedAt)

        await h.engine.syncNow(reason: .manual)

        let photos = await h.gateway.savedRecords.filter { $0.recordType == TravelShareCodec.photoType }
        XCTAssertTrue(photos.isEmpty, "沒有 bytes 的照片不推（由有照片的裝置負責）")
        let saved = await h.gateway.savedRecords.map(\.recordType)
        XCTAssertEqual(saved, [TravelShareCodec.tripType, TravelShareCodec.placeType])
        XCTAssertTrue(h.state.pendingDeletes.isEmpty)
    }

    /// 稽核重現：上傳者撞到別台先寫的 hasImage=false、updatedAt 相等的記錄 → 以前 alreadyInSync、永遠不補傳。
    func testEqualTimestampConflictUploadsTheMissingAsset() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        let server = TravelPhotoDTO(
            id: seeded.photo.id.uuidString, placeId: seeded.place.id.uuidString, hasImage: false, assetFileURL: nil,
            takenAt: seeded.photo.takenAt, latitude: nil, longitude: nil, sortOrder: 0,
            createdAt: seeded.photo.createdAt, updatedAt: seeded.photo.updatedAt, schemaVersion: TravelShareSchema.version
        )
        await h.gateway.set { $0.conflictServerRecords = [server.id: .photo(server)] }

        await h.engine.syncNow(reason: .manual)

        let overwrites = await h.gateway.overwriteSaves
        guard case .photo(let pushed)? = overwrites.first else { return XCTFail("應覆寫照片：\(overwrites)") }
        XCTAssertEqual(pushed.id, server.id)
        XCTAssertTrue(pushed.hasImage)
        XCTAssertNotNil(pushed.assetFileURL, "帶 asset 覆寫")
        let staged = await h.gateway.stagedAssetExisted[server.id]
        XCTAssertEqual(staged, true)
        XCTAssertEqual(h.state.pushedStamps[server.id], seeded.photo.updatedAt)
    }

    func testPulledRecordWithoutAssetIsReuploadedFromTheDeviceWithBytes() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        let savedBefore = await h.gateway.savedRecords.count

        // 另一台（舊版）把這張照片以 hasImage=false 寫回雲端（同 updatedAt）
        let broken = TravelPhotoDTO(
            id: seeded.photo.id.uuidString, placeId: seeded.place.id.uuidString, hasImage: false, assetFileURL: nil,
            takenAt: seeded.photo.takenAt, latitude: nil, longitude: nil, sortOrder: 0,
            createdAt: seeded.photo.createdAt, updatedAt: seeded.photo.updatedAt, schemaVersion: TravelShareSchema.version
        )
        await h.gateway.set { $0.pendingZoneRecords = [.photo(broken)] }
        await h.engine.syncNow(reason: .manual)

        let saved = await h.gateway.savedRecords
        XCTAssertEqual(saved.count, savedBefore + 1)
        guard case .photo(let again)? = saved.last else { return XCTFail("應重推照片") }
        XCTAssertTrue(again.hasImage)
        XCTAssertNotNil(again.assetFileURL, "以第一次推的方式帶 asset")
        XCTAssertNotNil(h.state.pushedStamps[broken.id])
    }

    // MARK: - A9：使用者在「設定」App 刪了 zone → 不自動重建

    func testUserPurgedZoneStopsTheOwnerUntilTheUserAsks() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        let zone = try XCTUnwrap(h.state.zoneID)
        let ensure1 = await h.gateway.ensureZoneCalls
        let saved1 = await h.gateway.savedRecords.count

        await h.gateway.set { $0.purgedZonesOnce = [zone] }
        await h.engine.syncNow(reason: .appForeground)

        XCTAssertEqual(h.status.phase, .error(.zoneDeletedByUser))
        XCTAssertTrue(h.state.userDeletedZone)
        XCTAssertEqual(h.state.role, .none)
        for reason in [TravelShareSyncReason.appForeground, .travelPageOpened, .localChange, .settingsChanged] {
            await h.engine.syncNow(reason: reason)
        }
        let ensure2 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure2, ensure1, "不自動重建")
        let saved2 = await h.gateway.savedRecords.count
        XCTAssertEqual(saved2, saved1, "不自動重新上傳")
        XCTAssertEqual(h.status.phase, .error(.zoneDeletedByUser))

        // 使用者按「重新同步」
        await h.engine.syncNow(reason: .manual)
        let flags = await h.gateway.ensureZoneRecreateFlags
        XCTAssertEqual(flags.last, true)
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertFalse(h.state.userDeletedZone)
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testUserDeletedZoneFoundWhileReopeningIsNotRecreatedSilently() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.gateway.set { $0.userDeletedZoneNames = ["TravelShare-\(Self.familyCode)"] }

        await h.engine.syncNow(reason: .appForeground)

        XCTAssertEqual(h.status.phase, .error(.zoneDeletedByUser))
        XCTAssertTrue(h.state.userDeletedZone)
        let flags1 = await h.gateway.ensureZoneRecreateFlags
        XCTAssertEqual(flags1, [false])

        // 使用者重新打開共享開關 = 明確同意
        await h.engine.setEnabled(true)
        let flags2 = await h.gateway.ensureZoneRecreateFlags
        XCTAssertEqual(flags2.last, true)
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertEqual(h.status.phase, .idle)
    }

    /// 還沒偵測到就按「重新同步」：先顯示說明（不重建），看過說明再按一次才重建。
    func testManualSyncShowsTheExplanationBeforeRecreatingAUserDeletedZone() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.gateway.set { $0.userDeletedZoneNames = ["TravelShare-\(Self.familyCode)"] }

        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.status.phase, .error(.zoneDeletedByUser))
        let flags1 = await h.gateway.ensureZoneRecreateFlags
        XCTAssertEqual(flags1, [false])

        await h.engine.syncNow(reason: .manual)
        let flags2 = await h.gateway.ensureZoneRecreateFlags
        XCTAssertEqual(flags2, [false, true])
        XCTAssertEqual(h.state.role, .owner)
    }

    func testUserDeletedZoneMapsToItsOwnError() {
        XCTAssertEqual(TravelShareEngine.map(.userDeletedZone, role: .owner), .zoneDeletedByUser)
        XCTAssertEqual(TravelShareEngine.map(.userDeletedZone, role: .participant), .zoneMissing)
        XCTAssertEqual(CloudKitTravelShareGateway.severity(.userDeletedZone), CloudKitTravelShareGateway.severity(.zoneNotFound))
    }

    // MARK: - A10：只推目前家庭的旅行

    func testTripsOfAnotherFamilyStayLocalAndAreNotPushed() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let mine = try seedLocalTrip(h, title: "這個家庭")
        let legacy = try seedLocalTrip(h, familyId: .some(nil), title: "沒掛家庭的舊旅行")
        let foreign = try seedLocalTrip(h, familyId: .some(UUID()), title: "舊家庭的旅行")

        await h.engine.syncNow(reason: .manual)

        let savedIDs = Set(await h.gateway.savedRecords.map(\.id))
        XCTAssertTrue(savedIDs.isSuperset(of: [mine.trip.id.uuidString, mine.place.id.uuidString, mine.photo.id.uuidString]))
        XCTAssertTrue(savedIDs.isSuperset(of: [legacy.trip.id.uuidString, legacy.photo.id.uuidString]), "familyId 為 nil 算目前家庭")
        XCTAssertTrue(savedIDs.isDisjoint(with: [foreign.trip.id.uuidString, foreign.place.id.uuidString, foreign.photo.id.uuidString]),
                      "舊家庭的旅行（含另一位家長拍的照片）不上傳到新家庭")
        XCTAssertEqual(try counts(h.verifyContext()).trips, 3, "舊家庭的旅行留在本機")
        let deleted = await h.gateway.deletedIDs
        XCTAssertTrue(deleted.isEmpty)
    }

    func testSnapshotMarksForeignTripsAndTheirDescendants() async throws {
        let h = try await makeHarness()
        let foreign = try seedLocalTrip(h, familyId: .some(UUID()))
        let mine = try seedLocalTrip(h)
        let actor = TravelShareModelActor(modelContainer: h.container)
        let snapshot = try await actor.snapshot(familyCode: Self.familyCode)
        XCTAssertEqual(snapshot.foreignIDs, [foreign.trip.id.uuidString, foreign.place.id.uuidString, foreign.photo.id.uuidString])
        XCTAssertFalse(snapshot.foreignIDs.contains(mine.trip.id.uuidString))
    }

    // MARK: - A12：換了 Apple ID 先作廢 state，之後才可能刪 zone

    func testStateWrittenByAnotherAppleIDIsDiscardedBeforeAnyZoneDeletion() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.userRecordName, "_user_A")

        // App 重開（記憶體裡的帳號快取沒了）之前換了 Apple ID
        await h.gateway.set {
            $0.me = "_user_NEW"
            $0.metadataStatus = .accepted
        }
        let h2 = try await makeHarness(container: h.container, stateStore: h.store, gateway: h.gateway)
        await h2.engine.syncNow(reason: .manual)

        let deleted = await h.gateway.deletedZones
        XCTAssertTrue(deleted.isEmpty, "舊帳號的 owner state 不能對新帳號同名的 zone 下 deleteZone")
        XCTAssertEqual(h2.state.userRecordName, "_user_NEW")
        XCTAssertEqual(h2.state.role, .participant)
    }

    func testWipeDoesNotDeleteTheSameNamedZoneOfAnotherAppleID() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .owner)
        await h.gateway.set { $0.me = "_user_NEW" }

        try await h.engine.wipeSharedZoneIfOwner(familyCode: Self.familyCode)

        let deleted = await h.gateway.deletedZones
        XCTAssertTrue(deleted.isEmpty)
        XCTAssertEqual(h.state, TravelShareState())
    }

    func testStateDecodesWithoutNewFields() throws {
        let json = #"{"role":"owner","pushedStamps":{}}"#
        let state = try JSONDecoder().decode(TravelShareState.self, from: Data(json.utf8))
        XCTAssertEqual(state.role, .owner)
        XCTAssertNil(state.userRecordName)
        XCTAssertFalse(state.userDeletedZone)
    }

    // MARK: - A14：全量重抓時解不開／沒抓成的記錄不當成遠端刪除

    func testFullFetchKeepsRecordsThatCouldNotBeDecoded() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        let tripDTO = TravelShareCodec.dto(from: seeded.trip, familyCode: Self.familyCode)
        let placeDTO = try XCTUnwrap(TravelShareCodec.dto(from: seeded.place))
        let photoID = seeded.photo.id.uuidString

        await h.gateway.set {
            $0.zoneChangesErrorOnce = .changeTokenExpired
            $0.pendingZoneRecords = [.trip(tripDTO), .place(placeDTO)]
            $0.undecodableIDsOnce = [photoID]
        }
        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(try counts(h.verifyContext()).photos, 1, "解不開的記錄還在伺服器上，本機副本不刪")
        XCTAssertNotNil(h.state.pushedStamps[seeded.photo.id.uuidString])
    }

    func testUnavailableRecordsHoldBackTheChangeTokens() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        let zoneToken = try XCTUnwrap(h.state.zoneChangeToken)
        let dbToken = try XCTUnwrap(h.state.dbChangeToken)

        await h.gateway.set { $0.unavailableIDsOnce = ["something"] }
        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(h.state.zoneChangeToken, zoneToken, "有記錄沒抓成：token 不前進，下輪重抓")
        XCTAssertEqual(h.state.dbChangeToken, dbToken)
        XCTAssertEqual(h.state.tokenHoldRounds, 1)
        XCTAssertEqual(h.status.phase, .idle)

        // 永久失敗的單筆：連續 maxTokenHoldRounds 輪之後照樣前進
        for _ in 0..<TravelShareEngine.maxTokenHoldRounds {
            await h.gateway.set { $0.unavailableIDsOnce = ["something"] }
            await h.engine.syncNow(reason: .manual)
        }
        XCTAssertNotEqual(h.state.zoneChangeToken, zoneToken)
        XCTAssertEqual(h.state.tokenHoldRounds, 0)
    }

    // MARK: - 清除這台／容器工廠／遠端清空順序

    func testDeviceWipeAlsoRemovesTravelShareStateAndDeletionLedger() throws {
        let dir = try newTempDir("wipe")
        let suiteName = "TravelShareSafetyTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let stateDir = dir.appendingPathComponent("TravelShare", isDirectory: true)
        let store = TravelShareStateStore(directory: stateDir)
        var state = TravelShareState()
        state.markPushed(id: "x", type: "TravelTrip", updatedAt: Date())
        try store.save(state, familyCode: Self.familyCode)
        defaults.set(Data("{}".utf8), forKey: TravelShareSettings.localDeletionsKey)

        DeviceLocalWipe.arm(in: defaults)
        XCTAssertNil(defaults.object(forKey: TravelShareSettings.localDeletionsKey))
        defaults.set(Data("{}".utf8), forKey: TravelShareSettings.localDeletionsKey)
        let outcome = DeviceLocalWipe.performIfPending(
            primaryURL: dir.appendingPathComponent("KidHabitTracker.store"),
            travelURL: dir.appendingPathComponent("Travel.store"),
            travelShareStateDirectory: stateDir,
            defaults: defaults
        )

        guard case .wiped = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir.path), "state 檔跟著 Travel.store 一起刪")
        XCTAssertNil(defaults.object(forKey: TravelShareSettings.localDeletionsKey))
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertTrue(app.contains("travelShareStateDirectory: TravelShareStateStore.default().directory"))
    }

    func testFactoryKeepsMirroringWhenOnlyTheTravelStoreFails() throws {
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        let first = try XCTUnwrap(app.range(of: "try ModelContainer(for: schema, configurations: [primary, travel])"))
        let mirroredInMemory = try XCTUnwrap(app.range(of: "configurations: [primary, ModelStoreLayout.travelInMemoryConfiguration()]"),
                                             "mirror A10：只有 Travel.store 壞掉時主 store 照樣鏡射")
        let localFallback = try XCTUnwrap(app.range(of: "return try ModelContainer(for: schema, configurations: [local, travel])"))
        XCTAssertLessThan(first.lowerBound, mirroredInMemory.lowerBound)
        XCTAssertLessThan(mirroredInMemory.lowerBound, localFallback.lowerBound)
        let block = app[first.upperBound..<localFallback.lowerBound]
        XCTAssertTrue(block.contains("if cloudKitRequested {"), "iCloud 同步關著時不必多試一次")
        XCTAssertTrue(block.contains("UserDefaults.standard.set(true, forKey: ICloudImportGate.mirroringActiveKey)"))
    }

    /// 稽核 travel A11：遠端觸發的自動清空已由 WP1 移除；設定頁的本機刪除先清代碼再刪資料。
    func testLocalDeletionClearsTheFamilyCodeBeforeDeletingTravelData() throws {
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertFalse(app.contains("wipeAllLocalDataDueToRemoteDelete"), "遠端刪除不再自動清空（WP1）")
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let start = try XCTUnwrap(settings.range(of: "private func deleteLocalData() -> Bool {"))
        let rest = settings[start.upperBound...]
        let clearCode = try XCTUnwrap(rest.range(of: "UserDefaults.standard.removeObject(forKey: \"familyCode\")"))
        let deleteTravel = try XCTUnwrap(rest.range(of: "try TravelStore.deleteAllTravelData(in: modelContext)"))
        XCTAssertLessThan(clearCode.lowerBound, deleteTravel.lowerBound)
    }

    func testTripDeletionPathsGoThroughTheLedger() throws {
        let detail = try source("KidHabitTracker/Views/Parent/Travel/TravelTripDetailView.swift")
        XCTAssertTrue(detail.contains("TravelPhotoRemoval.removeTrip(id: tripID, in: modelContext)"))
        XCTAssertFalse(detail.contains("modelContext.delete(trip)"), "刪旅行一律走 removeTrip（記進本機刪除清單）")
        let form = try source("KidHabitTracker/Views/Parent/Travel/TravelTripFormSheet.swift")
        XCTAssertFalse(form.contains("modelContext.delete(target)"))
        XCTAssertTrue(form.contains("TravelPhotoRemoval.removeTrip(id: target.id, in: modelContext)"))
    }

    // MARK: - helper

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent(relativePath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }
}
