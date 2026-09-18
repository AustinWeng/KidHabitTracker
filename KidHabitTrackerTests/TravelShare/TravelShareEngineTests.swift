import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.16 PR2：TravelShareEngine 用 FakeTravelShareGateway＋假家庭快照同步＋in-memory
/// 雙 store 容器跑完整輪（不碰 CloudKit）。驗：owner 選舉成功／落選、participant
/// pending→accept、pull upsert 進 Travel store、push 後 stamps、serverRecordChanged
/// 仲裁（兩個方向）、quotaExceeded 停止自動重試、schemaNewer 忽略、刪除 cascade
/// （遠端刪旅行→本機三層都刪；本機刪旅行→雲端三筆都刪）、asset 下載落地。
@MainActor
final class TravelShareEngineTests: XCTestCase {

    nonisolated private static let familyCode = "TEST123456"

    /// 「別台先贏」的假家庭同步：sync 時把 Family 四欄改成 override（模擬 conditional
    /// save 後 merge 進來的贏家），或什麼都不做（= 我贏）。
    @MainActor
    final class FakeFamilySync: TravelShareFamilySyncing {
        var override: TravelShareFamilyClaim?
        var calls = 0

        func syncFamilyAndWait(container: ModelContainer) async {
            calls += 1
            guard let override, let family = try? container.mainContext.fetch(FetchDescriptor<Family>()).first else { return }
            family.travelShareURL = override.url
            family.travelShareUpdatedAt = override.updatedAt
            family.travelShareGeneration = override.generation
            family.travelOwnerRecordName = override.ownerRecordName
            try? container.mainContext.save()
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

        var state: TravelShareState { store.load(familyCode: TravelShareEngineTests.familyCode) }
        /// 驗證讀一律開新 context（不依賴 mainContext 的 merge 時序）。
        func verifyContext() -> ModelContext { ModelContext(container) }
    }

    private var tempDirs: [URL] = []
    private var savedEnabled: Any?

    override func setUp() async throws {
        savedEnabled = UserDefaults.standard.object(forKey: TravelShareSettings.enabledKey)
        TravelShareSettings.isEnabled = true
    }

    override func tearDown() async throws {
        if let savedEnabled {
            UserDefaults.standard.set(savedEnabled, forKey: TravelShareSettings.enabledKey)
        } else {
            UserDefaults.standard.removeObject(forKey: TravelShareSettings.enabledKey)
        }
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
    }

    private func makeHarness() async throws -> Harness {
        let schema = Schema(ModelStoreLayout.allModelTypes)
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let family = Family(name: "測試家庭", parentPIN: "0000")
        container.mainContext.insert(family)
        try container.mainContext.save()

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TravelShareEngineTests-\(UUID().uuidString)", isDirectory: true)
        tempDirs.append(dir)
        let store = TravelShareStateStore(directory: dir)
        let gateway = FakeTravelShareGateway()
        let familySync = FakeFamilySync()
        let status = TravelShareStatus()
        let engine = TravelShareEngine(configuration: .init(
            gateway: gateway,
            familySync: familySync,
            stateStore: store,
            status: status,
            isAvailable: { true },
            familyCode: { Self.familyCode },
            throttleInterval: 0,
            localChangeDebounce: 0
        ))
        await engine.configure(container: container)
        return Harness(container: container, gateway: gateway, familySync: familySync, status: status, store: store, engine: engine, family: family)
    }

    private func day(_ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2025, month: 7, day: d))!
    }

    /// 本機種一趟旅行（一個地點、一張有 imageData 的照片）。
    @discardableResult
    private func seedLocalTrip(_ h: Harness, title: String = "沖繩親子遊") throws -> (trip: TravelTrip, place: TravelPlace, photo: TravelPhoto) {
        let context = h.container.mainContext
        let trip = TravelTrip(familyId: h.family.id, title: title, startDate: day(20), endDate: day(24))
        context.insert(trip)
        let place = TravelPlace(trip: trip, name: "美麗海水族館", countryCode: "JP", latitude: 26.694, longitude: 127.878, visitedAt: day(21), geocodeStatus: .done)
        context.insert(place)
        let photo = TravelPhoto(place: place, imageData: Data([0xFF, 0xD8, 0x01]), takenAt: day(21), sortOrder: 0)
        context.insert(photo)
        trip.coverPhotoId = photo.id
        try context.save()
        return (trip, place, photo)
    }

    /// 把本機設成「我是 owner」（Family 四欄＝我），跳過選舉。
    private func makeMeOwner(_ h: Harness) async throws {
        h.family.travelShareURL = await h.gateway.shareURL
        h.family.travelShareUpdatedAt = Date()
        h.family.travelShareGeneration = 0
        h.family.travelOwnerRecordName = await h.gateway.me
        try h.container.mainContext.save()
    }

    private func remoteTrip(id: String = UUID().uuidString, title: String = "遠端旅行", updatedAt: Date = Date(), schemaVersion: Int = TravelShareSchema.version) -> TravelTripDTO {
        TravelTripDTO(
            id: id, familyCode: Self.familyCode, title: title, startDate: day(1), endDate: day(3), note: "",
            participantIds: "", coverPhotoId: nil, createdAt: day(1), updatedAt: updatedAt, schemaVersion: schemaVersion
        )
    }

    private func remotePlace(id: String = UUID().uuidString, tripId: String, updatedAt: Date = Date()) -> TravelPlaceDTO {
        TravelPlaceDTO(
            id: id, tripId: tripId, name: "遠端地點", countryCode: "JP", adminArea: "沖繩縣", locality: "那霸市",
            latitude: 26.2, longitude: 127.7, hasCoordinate: true, visitedAt: day(2), sortOrder: 0, geocodeStatus: "done",
            firstTags: "第一次", quote: "好玩", createdAt: day(1), updatedAt: updatedAt, schemaVersion: TravelShareSchema.version
        )
    }

    private func remotePhoto(id: String = UUID().uuidString, placeId: String, hasImage: Bool = true, updatedAt: Date = Date()) -> TravelPhotoDTO {
        TravelPhotoDTO(
            id: id, placeId: placeId, hasImage: hasImage, assetFileURL: nil, takenAt: day(2), latitude: nil, longitude: nil,
            sortOrder: 0, createdAt: day(1), updatedAt: updatedAt, schemaVersion: TravelShareSchema.version
        )
    }

    // MARK: - owner 選舉

    func testOwnerElectionSucceedsWhenFamilyHasNoShareURL() async throws {
        let h = try await makeHarness()
        XCTAssertNil(h.family.travelShareURL)

        await h.engine.syncNow(reason: .manual)

        let gw1 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(gw1, 1)
        XCTAssertEqual(h.familySync.calls, 1, "寫完 Family 要走 CloudKitSyncService 的 conditional save")
        let gw2 = await h.gateway.shareURL
        XCTAssertEqual(h.family.travelShareURL, gw2)
        let gw3 = await h.gateway.me
        XCTAssertEqual(h.family.travelOwnerRecordName, gw3)
        XCTAssertEqual(h.family.travelShareGeneration, 0)
        XCTAssertNotNil(h.family.travelShareUpdatedAt)
        let state = h.state
        XCTAssertEqual(state.role, .owner)
        let gw4 = await h.gateway.ownerZoneID(familyCode: Self.familyCode)
        XCTAssertEqual(state.zoneID, gw4)
        let gw5 = await h.gateway.shareURL
        XCTAssertEqual(state.shareURL, gw5)
        XCTAssertEqual(h.status.role, .owner)
        XCTAssertEqual(h.status.phase, .idle)
        XCTAssertNotNil(h.status.lastSyncAt)
        // owner 從私有庫拉
        let gw6 = await h.gateway.databaseChangesScopes
        XCTAssertEqual(gw6, [.privateDB])
        let gw7 = await h.gateway.deletedZones.isEmpty
        XCTAssertTrue(gw7)
    }

    func testOwnerElectionLostDeletesOwnZoneAndJoinsAsParticipant() async throws {
        let h = try await makeHarness()
        let winnerURL = "https://www.icloud.com/share/WINNER-B"
        h.familySync.override = TravelShareFamilyClaim(
            url: winnerURL, updatedAt: Date().addingTimeInterval(-60), generation: 0, ownerRecordName: "_user_B"
        )
        await h.gateway.set { $0.metadataStatus = .accepted }

        await h.engine.syncNow(reason: .manual)

        let gw8 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(gw8, 1)
        let deleted = await h.gateway.deletedZones
        XCTAssertEqual(deleted.count, 1, "落選要刪自己剛建的 zone")
        XCTAssertEqual(deleted.first?.scope, .privateDB)
        let gw9 = await h.gateway.ownerZoneID(familyCode: Self.familyCode)
        XCTAssertEqual(deleted.first?.zoneID, gw9)
        let gw10 = await h.gateway.metadataURLs
        XCTAssertEqual(gw10, [winnerURL])
        let gw11 = await h.gateway.acceptedURLs.isEmpty
        XCTAssertTrue(gw11, "已 accepted 就不用再 accept")
        let state = h.state
        XCTAssertEqual(state.role, .participant)
        XCTAssertEqual(state.zoneID?.ownerName, "_user_B")
        XCTAssertEqual(state.shareURL, winnerURL)
        XCTAssertEqual(h.family.travelShareURL, winnerURL)
        XCTAssertEqual(h.status.role, .participant)
        XCTAssertEqual(h.status.phase, .idle)
        // participant 從共享庫拉／推
        let gw12 = await h.gateway.databaseChangesScopes
        XCTAssertEqual(gw12, [.sharedDB])
    }

    // MARK: - participant

    func testParticipantPendingShareGetsAccepted() async throws {
        let h = try await makeHarness()
        let ownerURL = "https://www.icloud.com/share/OWNER-B"
        h.family.travelShareURL = ownerURL
        h.family.travelShareUpdatedAt = Date()
        h.family.travelShareGeneration = 0
        h.family.travelOwnerRecordName = "_user_B"
        try h.container.mainContext.save()
        await h.gateway.set { $0.metadataStatus = .pending }

        await h.engine.syncNow(reason: .manual)

        let gw13 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(gw13, 0, "有 URL 且 owner 不是我 → 不建 zone")
        XCTAssertEqual(h.familySync.calls, 0)
        let gw14 = await h.gateway.acceptedURLs
        XCTAssertEqual(gw14, [ownerURL])
        XCTAssertEqual(h.state.role, .participant)
        XCTAssertEqual(h.state.zoneID?.ownerName, "_user_B")
        XCTAssertEqual(h.status.phase, .idle)
        let zoneCalls = await h.gateway.zoneChangesCalls
        XCTAssertEqual(zoneCalls.map(\.scope), [.sharedDB])
        XCTAssertEqual(zoneCalls.first?.desiredKeys, TravelShareCodec.desiredKeysWithoutAsset, "pull 只拉 metadata、排除 asset")
    }

    func testParticipantWaitsWhenVerificationPending() async throws {
        let h = try await makeHarness()
        h.family.travelShareURL = "https://www.icloud.com/share/OWNER-B"
        h.family.travelShareGeneration = 0
        h.family.travelOwnerRecordName = "_user_B"
        try h.container.mainContext.save()
        await h.gateway.set { $0.metadataError = .participantMayNeedVerification }

        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(h.status.phase, .waitingForOwner)
        XCTAssertEqual(h.state.role, .none)
        let gw15 = await h.gateway.zoneChangesCalls.isEmpty
        XCTAssertTrue(gw15)
    }

    // MARK: - pull

    func testPullUpsertsRemoteRecordsIntoTravelStoreAndDownloadsAsset() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let trip = remoteTrip(title: "東京")
        let place = remotePlace(tripId: trip.id)
        let photo = remotePhoto(placeId: place.id)
        let bytes = Data([0xFF, 0xD8, 0xAA, 0xBB])
        await h.gateway.set {
            $0.pendingZoneRecords = [.photo(photo), .place(place), .trip(trip)]   // 亂序也要能套
            $0.assetBytes[photo.id] = bytes
        }

        await h.engine.syncNow(reason: .manual)

        let context = h.verifyContext()
        let trips = try context.fetch(FetchDescriptor<TravelTrip>())
        XCTAssertEqual(trips.map(\.title), ["東京"])
        XCTAssertEqual(trips.first?.id.uuidString, trip.id)
        XCTAssertEqual(trips.first?.familyId, h.family.id, "遠端旅行掛到本機 Family.id")
        XCTAssertEqual(trips.first?.updatedAt, trip.updatedAt)
        let places = try context.fetch(FetchDescriptor<TravelPlace>())
        XCTAssertEqual(places.map(\.name), ["遠端地點"])
        XCTAssertEqual(places.first?.trip?.id.uuidString, trip.id)
        XCTAssertEqual(places.first?.firstTagList, ["第一次"])
        XCTAssertTrue(places.first?.hasCoordinate ?? false)
        let photos = try context.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertEqual(photos.count, 1)
        XCTAssertEqual(photos.first?.place?.id.uuidString, place.id)
        // asset 同一輪下載落地：imageData 有了、imageFetchedAt 有了、updatedAt 沒動
        let gw16 = await h.gateway.downloadRequests
        XCTAssertEqual(gw16, [[photo.id]])
        XCTAssertEqual(photos.first?.imageData, bytes)
        XCTAssertNotNil(photos.first?.imageFetchedAt)
        XCTAssertEqual(photos.first?.updatedAt, photo.updatedAt)
        XCTAssertTrue(h.state.pendingAssetDownloads.isEmpty)
        XCTAssertEqual(h.status.pendingDownloadCount, 0)
        // 套用進來的記錄 stamp 對齊 → 不回推
        XCTAssertEqual(h.state.pushedStamps[trip.id], trip.updatedAt)
        XCTAssertEqual(h.state.pushedStamps[photo.id], photo.updatedAt)
        let gw17 = await h.gateway.savedRecords.isEmpty
        XCTAssertTrue(gw17, "剛 pull 進來的不該回推")
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testPullKeepsPendingDownloadWhenAssetFetchFails() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let trip = remoteTrip()
        let place = remotePlace(tripId: trip.id)
        let photo = remotePhoto(placeId: place.id)
        await h.gateway.set {
            $0.pendingZoneRecords = [.trip(trip), .place(place), .photo(photo)]
            $0.downloadError = .network   // 只限 Wi-Fi／離線
        }

        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(h.state.pendingAssetDownloads, [photo.id])
        XCTAssertEqual(h.status.pendingDownloadCount, 1)
        XCTAssertEqual(h.status.phase, .idle, "asset 抓不到不算同步失敗")
        let context = h.verifyContext()
        let photos = try context.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertNil(photos.first?.imageFetchedAt)
    }

    func testPullIgnoresNewerSchemaRecordsAndReportsIt() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let future = remoteTrip(title: "未來", schemaVersion: TravelShareSchema.version + 1)
        await h.gateway.set { $0.pendingZoneRecords = [.trip(future)] }

        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(try h.verifyContext().fetch(FetchDescriptor<TravelTrip>()).count, 0)
        XCTAssertNil(h.state.pushedStamps[future.id])
        XCTAssertEqual(h.status.phase, .error(.schemaNewer))
        let gw18 = await h.gateway.savedRecords.isEmpty
        XCTAssertTrue(gw18)
    }

    func testRemoteDeletionOfTripCascadesLocally() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        let tripID = seeded.trip.id.uuidString
        // 先推上去（stamps 有三筆）
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.pushedStamps.count, 3)
        // 遠端刪了旅行（CloudKit deleteSelf 會連帶回報三筆 deletion；這裡只回旅行也要 cascade）
        await h.gateway.set { $0.pendingZoneDeletions = [TravelShareDeletion(id: tripID, recordType: "TravelTrip")] }

        await h.engine.syncNow(reason: .manual)

        let context = h.verifyContext()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 0)
        XCTAssertNil(h.state.pushedStamps[tripID])
        // 本機沒了但 place／photo 的 stamps 還在 → 這一輪的 push 會送刪除（雲端早已 cascade，unknownItem 視為成功）
        let deleted = Set(await h.gateway.deletedIDs)
        XCTAssertTrue(deleted.contains(seeded.place.id.uuidString))
        XCTAssertTrue(deleted.contains(seeded.photo.id.uuidString))
        XCTAssertFalse(deleted.contains(tripID), "旅行本身是遠端刪的，不該再推一次刪除")
        XCTAssertTrue(h.state.pushedStamps.isEmpty)
        XCTAssertEqual(h.status.phase, .idle)
    }

    // MARK: - push

    func testPushUploadsLocalRecordsWithAssetAndUpdatesStamps() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)

        await h.engine.syncNow(reason: .manual)

        let saved = await h.gateway.savedRecords
        XCTAssertEqual(saved.map(\.recordType), ["TravelTrip", "TravelPlace", "TravelPhoto"], "trips → places → photos")
        let gw19 = await h.gateway.modifyScopes
        // 分批：trips＋places 一批、照片（帶 asset）一批 → 兩次 modify，都打私有庫
        XCTAssertEqual(gw19, [.privateDB, .privateDB])
        guard case .photo(let photoDTO)? = saved.last else { return XCTFail("最後一筆應是照片") }
        XCTAssertTrue(photoDTO.hasImage)
        XCTAssertNotNil(photoDTO.assetFileURL)
        let gw20 = await h.gateway.stagedAssetExisted[photoDTO.id]
        XCTAssertEqual(gw20, true, "上傳時暫存檔要存在")
        XCTAssertFalse(FileManager.default.fileExists(atPath: photoDTO.assetFileURL!.path), "上傳後暫存檔要清掉")
        let state = h.state
        XCTAssertEqual(state.pushedStamps[seeded.trip.id.uuidString], seeded.trip.updatedAt)
        XCTAssertEqual(state.pushedStamps[seeded.place.id.uuidString], seeded.place.updatedAt)
        XCTAssertEqual(state.pushedStamps[seeded.photo.id.uuidString], seeded.photo.updatedAt)
        XCTAssertEqual(state.recordTypes[seeded.trip.id.uuidString], "TravelTrip")
        XCTAssertEqual(h.status.pendingUploadCount, 0)
        XCTAssertEqual(h.status.phase, .idle)

        // 第二輪：沒改 → 不重推
        await h.engine.syncNow(reason: .manual)
        let gw21 = await h.gateway.savedRecords.count
        XCTAssertEqual(gw21, 3)

        // 改標題 → 只重推旅行
        seeded.trip.title = "改過的標題"
        seeded.trip.updatedAt = Date()
        try h.container.mainContext.save()
        await h.engine.syncNow(reason: .manual)
        let saved2 = await h.gateway.savedRecords
        XCTAssertEqual(saved2.count, 4)
        guard case .trip(let tripDTO)? = saved2.last else { return XCTFail("應是旅行") }
        XCTAssertEqual(tripDTO.title, "改過的標題")
        XCTAssertEqual(h.state.pushedStamps[seeded.trip.id.uuidString], seeded.trip.updatedAt)
    }

    func testLocalTripDeletionPushesDeletesForWholeSubtree() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        let ids = [seeded.trip.id.uuidString, seeded.place.id.uuidString, seeded.photo.id.uuidString]
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(Set(h.state.pushedStamps.keys), Set(ids))

        h.container.mainContext.delete(seeded.trip)
        try h.container.mainContext.save()
        await h.engine.syncNow(reason: .manual)

        let gw22 = await h.gateway.deletedIDs
        XCTAssertEqual(Set(gw22), Set(ids), "本機 cascade 刪掉的三筆都要推刪除")
        XCTAssertTrue(h.state.pushedStamps.isEmpty)
        XCTAssertTrue(h.state.pendingDeletes.isEmpty)
        let gw23 = await h.gateway.serverStore.isEmpty
        XCTAssertTrue(gw23)
    }

    // MARK: - serverRecordChanged 仲裁

    func testConflictAppliesServerWhenServerIsNewer() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        let tripID = seeded.trip.id.uuidString
        var server = TravelShareCodec.dto(from: seeded.trip, familyCode: Self.familyCode)
        server.title = "Server 版"
        server.updatedAt = seeded.trip.updatedAt.addingTimeInterval(100)
        let serverDTO = server
        await h.gateway.set { $0.conflictServerRecords[tripID] = .trip(serverDTO) }

        await h.engine.syncNow(reason: .manual)

        let context = h.verifyContext()
        let trip = try XCTUnwrap(context.fetch(FetchDescriptor<TravelTrip>()).first)
        XCTAssertEqual(trip.title, "Server 版")
        XCTAssertEqual(trip.updatedAt, server.updatedAt)
        XCTAssertEqual(h.state.pushedStamps[tripID], server.updatedAt)
        let gw24 = await h.gateway.overwriteSaves.isEmpty
        XCTAssertTrue(gw24, "server 較新不該覆寫")
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testConflictOverwritesServerWhenLocalIsNewer() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        let tripID = seeded.trip.id.uuidString
        var server = TravelShareCodec.dto(from: seeded.trip, familyCode: Self.familyCode)
        server.title = "舊的 server 版"
        server.updatedAt = seeded.trip.updatedAt.addingTimeInterval(-100)
        let serverDTO = server
        await h.gateway.set { $0.conflictServerRecords[tripID] = .trip(serverDTO) }

        await h.engine.syncNow(reason: .manual)

        let overwrites = await h.gateway.overwriteSaves
        XCTAssertEqual(overwrites.map(\.id), [tripID])
        guard case .trip(let pushed)? = overwrites.first else { return XCTFail("應是旅行") }
        XCTAssertEqual(pushed.title, "沖繩親子遊")
        XCTAssertEqual(h.state.pushedStamps[tripID], seeded.trip.updatedAt)
        let context = h.verifyContext()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).first?.title, "沖繩親子遊")
        XCTAssertEqual(h.status.phase, .idle)
    }

    // MARK: - quota

    func testQuotaExceededHaltsAutomaticRetriesUntilManual() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        try seedLocalTrip(h)
        await h.gateway.set { $0.modifyError = .quotaExceeded }

        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.status.phase, .error(.myQuotaExceeded), "owner 自己的空間滿了")
        let gw25 = await h.gateway.modifyCalls
        XCTAssertEqual(gw25, 1)
        XCTAssertTrue(h.state.haltedByQuota)
        XCTAssertTrue(h.state.pushedStamps.isEmpty)

        // 回前景／進旅行頁／本機存檔：不自動重試
        await h.engine.syncNow(reason: .appForeground)
        await h.engine.syncNow(reason: .travelPageOpened)
        await h.engine.syncNow(reason: .localChange)
        let gw26 = await h.gateway.modifyCalls
        XCTAssertEqual(gw26, 1)
        XCTAssertEqual(h.status.phase, .error(.myQuotaExceeded))

        // 使用者清理後手動重試 → 再跑
        await h.gateway.set { $0.modifyError = nil }
        await h.engine.syncNow(reason: .manual)
        let gw27 = await h.gateway.modifyCalls
        // 重試那輪：metadata 一批＋照片一批 → 1（失敗那次）＋2
        XCTAssertEqual(gw27, 3)
        XCTAssertFalse(h.state.haltedByQuota)
        XCTAssertEqual(h.status.phase, .idle)
        XCTAssertEqual(h.state.pushedStamps.count, 3)
    }

    func testParticipantQuotaErrorBlamesOwner() async throws {
        let h = try await makeHarness()
        h.family.travelShareURL = "https://www.icloud.com/share/OWNER-B"
        h.family.travelShareGeneration = 0
        h.family.travelOwnerRecordName = "_user_B"
        try h.container.mainContext.save()
        try seedLocalTrip(h)
        await h.gateway.set {
            $0.metadataStatus = .accepted
            $0.modifyError = .quotaExceeded
        }

        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(h.status.role, .participant)
        XCTAssertEqual(h.status.phase, .error(.ownerQuotaExceeded))
    }

    // MARK: - 開關／狀態

    func testDisabledSwitchSkipsCloudEntirely() async throws {
        let h = try await makeHarness()
        try seedLocalTrip(h)
        await h.engine.setEnabled(false)
        XCTAssertEqual(h.status.phase, .disabled)

        await h.engine.syncNow(reason: .manual)
        let gw28 = await h.gateway.calls.isEmpty
        XCTAssertTrue(gw28)
        XCTAssertEqual(h.status.phase, .disabled)

        await h.engine.setEnabled(true)
        XCTAssertEqual(h.status.role, .owner)
        XCTAssertEqual(h.status.phase, .idle)
        let gw29 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(gw29, 1)
    }

    func testResetStateClearsFileAndStatus() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertEqual(h.state.pushedStamps.count, 3)

        await h.engine.resetState()

        XCTAssertEqual(h.state, TravelShareState())
        XCTAssertEqual(h.status.role, .none)
        XCTAssertEqual(h.status.phase, .idle)
        XCTAssertNil(h.status.lastSyncAt)
        // 換家庭代碼後下一輪：本機旅行全部以新增重推
        await h.engine.syncNow(reason: .manual)
        let gw30 = await h.gateway.savedRecords.count
        XCTAssertEqual(gw30, 6)
    }

    func testWipeSharedZoneIfOwnerDeletesPrivateZoneThenResets() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .owner)

        try await h.engine.wipeSharedZoneIfOwner()

        let deleted = await h.gateway.deletedZones
        XCTAssertEqual(deleted.count, 1)
        XCTAssertEqual(deleted.first?.scope, .privateDB)
        XCTAssertEqual(h.state, TravelShareState())
        XCTAssertEqual(h.status.role, .none)
    }

    func testWipeSharedZoneAsParticipantOnlyResets() async throws {
        let h = try await makeHarness()
        h.family.travelShareURL = "https://www.icloud.com/share/OWNER-B"
        h.family.travelShareGeneration = 0
        h.family.travelOwnerRecordName = "_user_B"
        try h.container.mainContext.save()
        await h.gateway.set { $0.metadataStatus = .accepted }
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .participant)

        try await h.engine.wipeSharedZoneIfOwner()

        let gw31 = await h.gateway.deletedZones.isEmpty
        XCTAssertTrue(gw31, "participant 不刪 owner 的 zone")
        XCTAssertEqual(h.state, TravelShareState())
    }

    func testParticipantsAndRemoveParticipantGoThroughGateway() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.engine.syncNow(reason: .manual)
        let list = [
            TravelShareParticipant(id: "_user_A", isOwner: true, isMe: true, acceptanceStatus: "accepted", permission: "readWrite"),
            TravelShareParticipant(id: "_user_B", isOwner: false, isMe: false, acceptanceStatus: "accepted", permission: "readWrite"),
        ]
        await h.gateway.set { $0.participantList = list }

        let participants = await h.engine.participants()
        XCTAssertEqual(participants, list)
        XCTAssertEqual(h.status.participantCount, 2)

        try await h.engine.removeParticipant(id: "_user_B")
        let gw32 = await h.gateway.removedParticipants
        XCTAssertEqual(gw32, ["_user_B"])
    }
}
