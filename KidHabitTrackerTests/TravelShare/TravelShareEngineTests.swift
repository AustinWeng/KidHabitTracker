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
    /// `applyOverrideOnCall`：第幾次 sync 才套 override（1 = 引擎選舉前的預先同步就看到
    /// 別台的 claim；2 = 預先同步沒看到、選舉那次的 conditional save 才輸）。
    /// `uploadResult`：這一輪的 conditional save 有沒有成功（false = 引擎不得宣告 owner）。
    @MainActor
    final class FakeFamilySync: TravelShareFamilySyncing {
        var override: TravelShareFamilyClaim?
        var applyOverrideOnCall = 1
        var uploadResult = true
        var calls = 0

        func syncFamilyAndWait(container: ModelContainer) async -> Bool {
            calls += 1
            guard calls >= applyOverrideOnCall, let override,
                  let family = try? container.mainContext.fetch(FetchDescriptor<Family>()).first else { return uploadResult }
            family.travelShareURL = override.url
            family.travelShareUpdatedAt = override.updatedAt
            family.travelShareGeneration = override.generation
            family.travelOwnerRecordName = override.ownerRecordName
            try? container.mainContext.save()
            return uploadResult
        }
    }

    /// 引擎讀家庭代碼的來源（測試可中途清空，模擬 SettingsView 先清 UserDefaults 再刪 zone）。
    final class CodeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _code: String
        init(_ code: String) { _code = code }
        var code: String {
            get { lock.withLock { _code } }
            set { lock.withLock { _code = newValue } }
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
        let codeBox: CodeBox

        var state: TravelShareState { store.load(familyCode: TravelShareEngineTests.familyCode) }
        /// 驗證讀一律開新 context（不依賴 mainContext 的 merge 時序）。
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
        TravelShareSettings.allowsCellular = false
        TravelShareSettings.isICloudSyncEnabled = true
        // 決策 (a)：引擎在說明卡確認前不跑；測試預設已確認，個別測試再翻回去。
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

    private func makeHarness(localChangeDebounce: TimeInterval = 0) async throws -> Harness {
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
        let codeBox = CodeBox(Self.familyCode)
        let engine = TravelShareEngine(configuration: .init(
            gateway: gateway,
            familySync: familySync,
            stateStore: store,
            status: status,
            isAvailable: { true },
            familyCode: { codeBox.code },
            throttleInterval: 0,
            localChangeDebounce: localChangeDebounce,
            // 假容器是單一 in-memory configuration（沒有名為 Travel 的 store）：關掉 WP3 的
            // Travel.store 守門；守門本身由 TravelShareSafetyTests 用真正的版圖驗。
            requiresPersistentTravelStore: false
        ))
        await engine.configure(container: container)
        return Harness(container: container, gateway: gateway, familySync: familySync, status: status, store: store, engine: engine, family: family, codeBox: codeBox)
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
        XCTAssertEqual(h.familySync.calls, 2, "沒有 claim 時先同步一輪家庭快照；寫完 Family 再走一次 conditional save")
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
        // 預先同步那次還看不到別台的 claim，選舉的 conditional save 才輸。
        h.familySync.applyOverrideOnCall = 2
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
        XCTAssertEqual(Set(gw10), [winnerURL], "WP3：落選前先確認贏家是這個家庭的 zone，再加入")
        let gw11 = await h.gateway.acceptedURLs.isEmpty
        XCTAssertTrue(gw11, "已 accepted 就不用再 accept")
        let state = h.state
        XCTAssertEqual(state.role, .participant)
        XCTAssertEqual(state.zoneID?.ownerName, "_user_B")
        XCTAssertEqual(state.shareURL, winnerURL)
        XCTAssertEqual(h.family.travelShareURL, winnerURL)
        XCTAssertEqual(h.status.role, .participant)
        XCTAssertEqual(h.status.phase, .idle)
        // participant 從共享庫拉／推（join 確認 zone 一次＋pull 一次，都是共享庫）
        let gw12 = await h.gateway.databaseChangesScopes
        XCTAssertFalse(gw12.isEmpty)
        XCTAssertTrue(gw12.allSatisfy { $0 == .sharedDB })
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
        // WP3：本機 cascade 掉的地點／照片也對齊 stamp（雲端的 deleteSelf 已刪），不再推論成「本機刪了」
        let deleted = Set(await h.gateway.deletedIDs)
        XCTAssertTrue(deleted.isEmpty, "遠端刪的旅程與 cascade 的地點／照片都不該再推刪除：\(deleted)")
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

        // WP3：使用者刪除一律走 TravelPhotoRemoval（存檔成功後記進本機刪除清單）
        XCTAssertTrue(try TravelPhotoRemoval.removeTrip(id: seeded.trip.id, in: h.container.mainContext))
        XCTAssertEqual(Set(TravelShareSettings.localDeletions.keys), Set(ids))
        await h.engine.syncNow(reason: .manual)

        let gw22 = await h.gateway.deletedIDs
        XCTAssertEqual(Set(gw22), Set(ids), "本機 cascade 刪掉的三筆都要推刪除")
        XCTAssertTrue(h.state.pushedStamps.isEmpty)
        XCTAssertTrue(h.state.pendingDeletes.isEmpty)
        XCTAssertTrue(TravelShareSettings.localDeletions.isEmpty, "推成功就從清單移除")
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

        try await h.engine.wipeSharedZoneIfOwner(familyCode: Self.familyCode)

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

        try await h.engine.wipeSharedZoneIfOwner(familyCode: Self.familyCode)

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

    // MARK: - 1.16 修正：守門（決策 (a) 說明卡／「啟用 iCloud 同步」主開關）

    func testIntroNotConfirmedBlocksEveryReasonAndNeverTouchesGateway() async throws {
        let h = try await makeHarness()
        try seedLocalTrip(h)
        TravelShareSettings.hasConfirmedIntro = false

        for reason in TravelShareSyncReason.allCases {
            await h.engine.syncNow(reason: reason)
        }

        let calls = await h.gateway.calls
        XCTAssertTrue(calls.isEmpty, "說明卡確認前任何 reason（含 manual／settingsChanged）都不碰 gateway：\(calls)")
        XCTAssertNil(h.family.travelShareURL, "Family 四欄不得被寫")
        XCTAssertNil(h.family.travelOwnerRecordName)
        XCTAssertNil(h.family.travelShareGeneration)
        XCTAssertEqual(h.familySync.calls, 0)
        XCTAssertEqual(h.status.phase, .disabled)
        XCTAssertEqual(h.state, TravelShareState(), "state 檔也不落盤")

        // 「開始共享」之後：同一個 reason 立刻能跑（被擋下的 poke 沒有記進節流時間）
        TravelShareSettings.hasConfirmedIntro = true
        await h.engine.syncNow(reason: .appForeground)
        let ensure = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure, 1)
        XCTAssertEqual(h.status.role, .owner)
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testICloudSyncMasterSwitchOffBlocksEngine() async throws {
        let h = try await makeHarness()
        try seedLocalTrip(h)
        TravelShareSettings.isICloudSyncEnabled = false

        await h.engine.syncNow(reason: .manual)
        await h.engine.syncNow(reason: .localChange)
        await h.engine.syncNow(reason: .appForeground)

        let calls = await h.gateway.calls
        XCTAssertTrue(calls.isEmpty, "主開關關：不建 zone、不上傳")
        XCTAssertEqual(h.status.phase, .disabled)
        XCTAssertNil(h.family.travelShareURL)

        TravelShareSettings.isICloudSyncEnabled = true
        await h.engine.syncNow(reason: .settingsChanged)
        XCTAssertEqual(h.status.role, .owner)
        XCTAssertEqual(h.status.phase, .idle)
    }

    // MARK: - 1.16 修正：選舉先看家庭快照、上傳沒成功不宣告 owner

    func testElectionSyncsFamilyFirstAndJoinsExistingOwnerWithoutCreatingZone() async throws {
        let h = try await makeHarness()
        let ownerURL = "https://www.icloud.com/share/OWNER-B"
        // 第二台冷啟動：本機 Family 還沒 merge 到別台的 claim，第一次家庭同步才看到
        h.familySync.override = TravelShareFamilyClaim(
            url: ownerURL, updatedAt: Date().addingTimeInterval(-60), generation: 0, ownerRecordName: "_user_B"
        )
        h.familySync.applyOverrideOnCall = 1
        await h.gateway.set { $0.metadataStatus = .accepted }

        await h.engine.syncNow(reason: .manual)

        let ensure = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure, 0, "同步後看到別台已是 owner → 直接加入，不建拋棄式 zone")
        let deleted = await h.gateway.deletedZones
        XCTAssertTrue(deleted.isEmpty)
        XCTAssertEqual(h.familySync.calls, 1)
        XCTAssertEqual(h.state.role, .participant)
        XCTAssertEqual(h.state.shareURL, ownerURL)
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testElectionIsNotDeclaredWhenFamilyUploadFails() async throws {
        let h = try await makeHarness()
        h.familySync.uploadResult = false

        await h.engine.syncNow(reason: .manual)

        let ensure = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure, 1)
        XCTAssertEqual(h.state.role, .none, "conditional save 沒過就不宣告 owner")
        XCTAssertNil(h.family.travelShareURL, "本機 Family 的 claim 還原，下輪重新選舉（不會憑本機 claim 直接當 owner）")
        XCTAssertNil(h.family.travelOwnerRecordName)
        XCTAssertEqual(h.status.phase, .waitingForOwner)
        let zoneCalls = await h.gateway.zoneChangesCalls
        XCTAssertTrue(zoneCalls.isEmpty, "沒有角色就不 pull／push")

        h.familySync.uploadResult = true
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertEqual(h.status.phase, .idle)
        let ensure2 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure2, 2, "ensureZoneAndShare 冪等：重選時再叫一次拿同一個 zone")
    }

    // MARK: - 1.16 修正：participant 只在 share 確認不存在時接手

    private func makeParticipant(_ h: Harness, url: String = "https://www.icloud.com/share/OWNER-B") async throws {
        h.family.travelShareURL = url
        h.family.travelShareUpdatedAt = Date()
        h.family.travelShareGeneration = 0
        h.family.travelOwnerRecordName = "_user_B"
        try h.container.mainContext.save()
        await h.gateway.set { $0.metadataStatus = .accepted }
    }

    func testZoneNotFoundRightAfterAcceptWaitsInsteadOfCreatingZone() async throws {
        let h = try await makeHarness()
        try await makeParticipant(h)
        await h.gateway.set {
            $0.metadataStatus = .pending
            $0.zoneChangesErrorOnce = .zoneNotFound   // accept 完成、伺服器還在建 zone
        }

        await h.engine.syncNow(reason: .manual)

        let accepted = await h.gateway.acceptedURLs.count
        XCTAssertEqual(accepted, 1)
        let ensure = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure, 0, "share 還在（metadata 正常）→ 不得接手建 zone")
        XCTAssertEqual(h.status.phase, .waitingForOwner)
        XCTAssertEqual(h.state.role, .none)
        XCTAssertFalse(h.state.removedByOwner, "還沒同步過 zone 就不見＝還在建，不是被移除")
        XCTAssertEqual(h.family.travelShareGeneration, 0)

        // 下一輪 zone 好了：重走 join → 正常
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .participant)
        XCTAssertEqual(h.status.phase, .idle)
        let ensure2 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure2, 0)
    }

    func testJoinWaitsUntilSharedZoneAppearsInDatabaseChanges() async throws {
        let h = try await makeHarness()
        try await makeParticipant(h)
        await h.gateway.set { $0.sharedZoneVisible = false }

        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(h.status.phase, .waitingForOwner)
        XCTAssertEqual(h.state.role, .none)
        let zoneCalls = await h.gateway.zoneChangesCalls
        XCTAssertTrue(zoneCalls.isEmpty, "zone 沒出現在共享庫的 databaseChanges 就不算加入、不拉")

        await h.gateway.set { $0.sharedZoneVisible = true }
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .participant)
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testZoneGoneWhileShareStillExistsMeansRemovedByOwner() async throws {
        let h = try await makeHarness()
        try await makeParticipant(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .participant)
        let zone = try XCTUnwrap(h.state.zoneID)

        // owner 用 removeParticipant 移除我：共享庫回報 zone 被刪，但 share 本身還在
        await h.gateway.set { $0.deletedZonesOnce = [zone] }
        await h.engine.syncNow(reason: .manual)

        let ensure = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure, 0, "share 還在就不是 owner 消失，不得接手")
        XCTAssertTrue(h.state.removedByOwner)
        XCTAssertEqual(h.status.phase, .error(.removedByOwner))
        XCTAssertEqual(h.family.travelShareGeneration, 0, "沒有寫 generation+1 回 Family（owner 不會被反奪權）")
        XCTAssertEqual(h.family.travelOwnerRecordName, "_user_B")

        // 之後的回前景不再自動 join
        let metadataBefore = await h.gateway.metadataURLs.count
        await h.engine.syncNow(reason: .appForeground)
        let metadataAfter = await h.gateway.metadataURLs.count
        XCTAssertEqual(metadataAfter, metadataBefore)
        XCTAssertEqual(h.status.phase, .error(.removedByOwner))

        // 重新輸入家庭代碼（resetState）才重走 join
        await h.engine.resetState()
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .participant)
        XCTAssertFalse(h.state.removedByOwner)
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testTakeoverRequiresShareMissingOnTwoConsecutiveRounds() async throws {
        let h = try await makeHarness()
        try await makeParticipant(h)
        await h.engine.syncNow(reason: .manual)
        let zone = try XCTUnwrap(h.state.zoneID)

        // owner 刪了 zone，share 隨之消失（metadata → unknownItem）
        await h.gateway.set {
            $0.deletedZonesOnce = [zone]
            $0.metadataError = .unknownItem
        }
        await h.engine.syncNow(reason: .manual)
        let ensure1 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure1, 0, "第一輪確認 share 不在：先等一輪")
        XCTAssertEqual(h.status.phase, .waitingForOwner)
        XCTAssertEqual(h.state.ownerMissingStrikes, 1)
        XCTAssertEqual(h.family.travelShareGeneration, 0)

        await h.engine.syncNow(reason: .manual)
        let ensure2 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure2, 1, "連續第二輪仍不在 → 接手")
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertEqual(h.family.travelShareGeneration, 1, "generation+1")
        let me = await h.gateway.me
        XCTAssertEqual(h.family.travelOwnerRecordName, me)
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testOwnerZoneGoneRebuildsInTheSameCall() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.engine.syncNow(reason: .manual)
        let zone = try XCTUnwrap(h.state.zoneID)
        let ensure1 = await h.gateway.ensureZoneCalls

        await h.gateway.set { $0.deletedZonesOnce = [zone] }
        await h.engine.syncNow(reason: .manual)

        let ensure2 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure2, ensure1 + 1, "owner 的 zone 不見：同一次呼叫的 followUp 就重建，不停在「等待另一位家長」")
        XCTAssertEqual(h.state.role, .owner)
        XCTAssertEqual(h.status.phase, .idle)
    }

    // MARK: - 1.16 修正：change tag／已同步不重推／已在雲端的照片不重傳

    func testResetStateThenIdenticalCloudDataOnlyPullsAndDoesNotRepush() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        let saved1 = await h.gateway.savedRecords.count
        XCTAssertEqual(saved1, 3)

        // 重裝／state 檔損毀：state 歸零，但雲端與本機一模一樣
        await h.engine.resetState()
        await h.gateway.queueServerStoreAsZoneChanges()
        await h.engine.syncNow(reason: .manual)

        let saved2 = await h.gateway.savedRecords.count
        XCTAssertEqual(saved2, 3, "相等的記錄只對齊 stamp，不重推、不重傳 asset")
        let overwrites = await h.gateway.overwriteSaves
        XCTAssertTrue(overwrites.isEmpty)
        XCTAssertEqual(h.state.pushedStamps.count, 3)
        XCTAssertEqual(h.state.systemFields.count, 3, "pull 到的 change tag 也存下")
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testPushCarriesStoredChangeTagsAndUpdatesThem() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        let tripID = seeded.trip.id.uuidString
        await h.engine.syncNow(reason: .manual)
        let tag1 = try XCTUnwrap(h.state.systemFields[tripID])
        let serverTag = await h.gateway.serverSystemFields[tripID]
        XCTAssertEqual(tag1, serverTag, "saveResults 回來的 change tag 存進 state")

        seeded.trip.title = "改過"
        seeded.trip.updatedAt = Date()
        try h.container.mainContext.save()
        await h.engine.syncNow(reason: .manual)

        let passed = await h.gateway.modifySystemFields.last?[tripID]
        XCTAssertEqual(passed, tag1, "重推時帶上次的 tag（.ifServerRecordUnchanged 才不會撞自己的舊版）")
        let tag2 = try XCTUnwrap(h.state.systemFields[tripID])
        XCTAssertNotEqual(tag2, tag1, "存成功後換成新 tag")
    }

    func testConflictWithEqualUpdatedAtOnlyAlignsStamp() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        let tripID = seeded.trip.id.uuidString
        let server = TravelShareCodec.dto(from: seeded.trip, familyCode: Self.familyCode)   // 同 updatedAt
        await h.gateway.set { $0.conflictServerRecords[tripID] = .trip(server) }

        await h.engine.syncNow(reason: .manual)

        let overwrites = await h.gateway.overwriteSaves
        XCTAssertTrue(overwrites.isEmpty, "相等＝已同步，不覆寫（沒有 change tag 的重推撞到自己的舊版）")
        XCTAssertEqual(h.state.pushedStamps[tripID], seeded.trip.updatedAt)
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testPhotoAlreadyInCloudIsPushedWithoutAssetOnUpdate() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)

        // 重排照片（updatedAt bump）：只推 metadata，不重傳 asset
        seeded.photo.sortOrder = 3
        seeded.photo.updatedAt = Date()
        try h.container.mainContext.save()
        await h.engine.syncNow(reason: .manual)

        let saved = await h.gateway.savedRecords
        XCTAssertEqual(saved.count, 4)
        guard case .photo(let again)? = saved.last else { return XCTFail("最後一筆應是照片") }
        XCTAssertEqual(again.id, seeded.photo.id.uuidString)
        XCTAssertTrue(again.hasImage, "hasImage 維持 true")
        XCTAssertNil(again.assetFileURL, "已在雲端的照片不帶 image 欄位（伺服器保留 asset）")
        XCTAssertEqual(again.sortOrder, 3)
    }

    func testMetadataOnlyPhotoIsNotPushedBeforeAssetArrives() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let trip = remoteTrip()
        let place = remotePlace(tripId: trip.id)
        let photo = remotePhoto(placeId: place.id)
        await h.gateway.set {
            $0.pendingZoneRecords = [.trip(trip), .place(place), .photo(photo)]
            $0.downloadError = .network
        }
        await h.engine.syncNow(reason: .manual)

        // 使用者在 asset 還沒到之前重排這張照片
        let context = h.container.mainContext
        let local = try XCTUnwrap(context.fetch(FetchDescriptor<TravelPhoto>()).first)
        local.sortOrder = 5
        local.updatedAt = Date()
        try context.save()
        await h.engine.syncNow(reason: .manual)

        let saved = await h.gateway.savedRecords
        XCTAssertTrue(saved.isEmpty, "asset 未到的照片不推（不能把 hasImage=false 蓋上去）")
        XCTAssertEqual(h.state.pendingAssetDownloads, [photo.id])
        XCTAssertEqual(h.status.phase, .idle)
    }

    // MARK: - 1.16 修正：token 失效後全量重抓補算遠端刪除

    func testExpiredTokenFullFetchAppliesMissingRecordsAsRemoteDeletions() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.pushedStamps.count, 3)

        // 對方刪了整趟旅行、我方 token 過期：全量重抓的清單裡沒有這三筆
        await h.gateway.set {
            $0.zoneChangesErrorOnce = .changeTokenExpired
            $0.serverStore = [:]
        }
        await h.engine.syncNow(reason: .manual)

        let context = h.verifyContext()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 0, "遠端刪除套用進本機")
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 0)
        XCTAssertTrue(h.state.pushedStamps.isEmpty)
        let saved = await h.gateway.savedRecords.count
        XCTAssertEqual(saved, 3, "本機殭屍沒有被當新增推回雲端")
        let deleted = await h.gateway.deletedIDs
        XCTAssertTrue(deleted.isEmpty, "也不會對早已不在的記錄再送刪除")
        XCTAssertEqual(h.status.phase, .idle)
    }

    // MARK: - 1.16 修正：行動網路政策也管上傳

    func testCellularPolicyBlocksPhotoUploadWithoutFailingTheCycle() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        try seedLocalTrip(h)
        TravelShareSettings.allowsCellular = false
        await h.gateway.set { $0.photoBatchErrorWhenCellularDisallowed = .network }

        await h.engine.syncNow(reason: .manual)

        let flags = await h.gateway.modifyAllowsCellular
        XCTAssertEqual(flags, [true, false], "metadata 批次不限；照片批次帶設定值")
        let saved = await h.gateway.savedRecords.map(\.recordType)
        XCTAssertEqual(saved, ["TravelTrip", "TravelPlace"], "照片留到有 Wi-Fi 那輪")
        XCTAssertEqual(h.status.phase, .idle, "被行動網路政策擋下不算同步失敗")
        XCTAssertTrue(h.status.isWaitingForWiFi)
        XCTAssertEqual(h.status.pendingUploadCount, 1, "待上傳張數＝照片數")
        XCTAssertEqual(h.state.pushedStamps.count, 2)

        // 使用者允許行動網路：照片上傳
        TravelShareSettings.allowsCellular = true
        await h.engine.syncNow(reason: .settingsChanged)
        let flags2 = await h.gateway.modifyAllowsCellular
        XCTAssertEqual(flags2.last, true)
        let saved2 = await h.gateway.savedRecords.count
        XCTAssertEqual(saved2, 3)
        XCTAssertFalse(h.status.isWaitingForWiFi)
        XCTAssertEqual(h.status.pendingUploadCount, 0)
        XCTAssertEqual(h.state.pushedStamps.count, 3)
    }

    // MARK: - 1.16 修正：resetState／wipe 期間的那一輪不得寫雲端

    func testResetStateDuringPullAbortsCycleWithoutPushingDeletes() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        let seeded = try seedLocalTrip(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.pushedStamps.count, 3)

        let container = h.container
        let engine = h.engine
        let tripID = seeded.trip.id
        // pull 途中：使用者「刪除所有資料」→ 本機旅行清空＋resetState
        await h.gateway.set {
            $0.onZoneChanges = {
                await MainActor.run {
                    let descriptor = FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == tripID })
                    if let trip = try? container.mainContext.fetch(descriptor).first {
                        container.mainContext.delete(trip)
                        try? container.mainContext.save()
                    }
                }
                await engine.resetState()
            }
        }
        await h.engine.syncNow(reason: .manual)

        let deleted = await h.gateway.deletedIDs
        XCTAssertTrue(deleted.isEmpty, "作廢的那一輪不能把「本機空了」推成雲端整批刪除")
        let modifyCalls = await h.gateway.modifyCalls
        XCTAssertEqual(modifyCalls, 2, "只有第一輪的兩批（metadata＋照片）")
        XCTAssertEqual(h.state, TravelShareState(), "作廢的 state 不落盤（不會把 removeAll 掉的檔案寫回來）")
        XCTAssertEqual(h.status.role, .none)
    }

    func testWipeSharedZoneUsesGivenFamilyCodeAndKeepsStateOnFailure() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .owner)

        // SettingsView.deleteAllData 先清掉 UserDefaults 的 familyCode 才刪 zone
        h.codeBox.code = ""
        await h.gateway.set { $0.deleteZoneError = .network }
        do {
            try await h.engine.wipeSharedZoneIfOwner(familyCode: Self.familyCode)
            XCTFail("刪 zone 失敗要丟出讓 SettingsView 阻止本機刪除")
        } catch let error as TravelShareError {
            XCTAssertEqual(error, .network)
        }
        let attempts = await h.gateway.deletedZones.count
        XCTAssertEqual(attempts, 1, "用傳進來的家庭代碼載到 owner state → 真的去刪 zone")
        XCTAssertEqual(h.state.role, .owner, "失敗時 state 檔保留給「重試」")
        XCTAssertNotNil(h.state.zoneID)
        XCTAssertTrue(TravelShareSettings.pendingZoneWipes.isEmpty, "設定頁路徑失敗不排待清單（家庭可能還在用）")

        await h.gateway.set { $0.deleteZoneError = nil }
        try await h.engine.wipeSharedZoneIfOwner(familyCode: Self.familyCode)
        let attempts2 = await h.gateway.deletedZones.count
        XCTAssertEqual(attempts2, 2)
        XCTAssertEqual(h.state, TravelShareState())
        XCTAssertEqual(h.status.role, .none)
    }

    // MARK: - 修正：遠端刪除（tombstone）時 zone 沒刪成 → 待清單，回前景重試

    func testRemoteDeleteWipeFailureQueuesZoneAndRetryDeletesItLater() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .owner)
        let zoneID = try XCTUnwrap(h.state.zoneID)

        // tombstone 路徑：本機資料與代碼已清，刪 zone 離線失敗
        h.codeBox.code = ""
        await h.gateway.set { $0.deleteZoneError = .network }
        do {
            try await h.engine.wipeSharedZoneIfOwner(familyCode: Self.familyCode, deferOnFailure: true)
            XCTFail("失敗仍要丟出（呼叫端只記錄）")
        } catch let error as TravelShareError {
            XCTAssertEqual(error, .network)
        }
        let shareURL = await h.gateway.shareURL
        let me = await h.gateway.me
        XCTAssertEqual(
            TravelShareSettings.pendingZoneWipes,
            [TravelSharePendingZoneWipe(familyCode: Self.familyCode, zoneID: zoneID, shareURL: shareURL, userRecordName: me)],
            "zoneID 直接進待清單，之後不需要 state 檔；WP3 另記 share URL 與 Apple ID（重試前確認還是同一個 zone）"
        )
        // KidHabitTrackerApp 接著 resetState：state 檔沒了，待清單還在
        await h.engine.resetState()
        XCTAssertEqual(h.state, TravelShareState())
        XCTAssertEqual(TravelShareSettings.pendingZoneWipes.count, 1)

        // 還是離線：留著
        await h.engine.retryPendingZoneWipes()
        let attemptsOffline = await h.gateway.deletedZones.count
        XCTAssertEqual(attemptsOffline, 2)
        XCTAssertEqual(TravelShareSettings.pendingZoneWipes.count, 1)

        // 回前景、網路恢復：刪成功 → 移出待清單
        await h.gateway.set { $0.deleteZoneError = nil }
        await h.engine.retryPendingZoneWipes()
        let deleted = await h.gateway.deletedZones
        XCTAssertEqual(deleted.count, 3)
        XCTAssertEqual(deleted.last?.zoneID, zoneID)
        XCTAssertEqual(deleted.last?.scope, .privateDB)
        XCTAssertTrue(TravelShareSettings.pendingZoneWipes.isEmpty)

        // 清單空了就不再碰 gateway
        await h.engine.retryPendingZoneWipes()
        let afterEmpty = await h.gateway.deletedZones.count
        XCTAssertEqual(afterEmpty, 3)
    }

    func testRetryPendingZoneWipeTreatsZoneAlreadyGoneAsDone() async throws {
        TravelShareSettings.pendingZoneWipes = [
            TravelSharePendingZoneWipe(familyCode: "OLD1", zoneID: TravelShareZoneID(zoneName: "TravelShare-OLD1", ownerName: "_me")),
        ]
        let h = try await makeHarness()
        await h.gateway.set { $0.deleteZoneError = .zoneNotFound }
        await h.engine.retryPendingZoneWipes()
        let attempts = await h.gateway.deletedZones.count
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(TravelShareSettings.pendingZoneWipes.isEmpty, "zone 已不在 → 視為清完")
    }

    // MARK: - 1.16 修正：換 iCloud 帳號／localChange 計時器

    func testAccountChangeInvalidatesStateAndRejoinsAsNewIdentity() async throws {
        let h = try await makeHarness()
        try await makeMeOwner(h)
        await h.engine.syncNow(reason: .manual)
        XCTAssertEqual(h.state.role, .owner)
        let ensure1 = await h.gateway.ensureZoneCalls

        // 換了 iCloud 帳號：Family 說 owner 是舊帳號（不是我了）
        await h.gateway.set {
            $0.me = "_user_NEW"
            $0.metadataStatus = .accepted
        }
        await h.engine.syncNow(reason: .manual)

        XCTAssertEqual(h.state.role, .participant, "舊 state 作廢，以新身分依 Family 的 claim 加入")
        let ensure2 = await h.gateway.ensureZoneCalls
        XCTAssertEqual(ensure2, ensure1, "不在新帳號的私有庫建空 zone")
        let deleted = await h.gateway.deletedZones
        XCTAssertTrue(deleted.isEmpty, "舊帳號的 zone 不是新帳號能刪的")
        XCTAssertEqual(h.family.travelShareGeneration, 0, "沒有 bump generation 把全家指到錯的 zone")
        XCTAssertEqual(h.status.phase, .idle)
    }

    func testLocalChangeDebounceCoalescesAndRunsOnce() async throws {
        let h = try await makeHarness(localChangeDebounce: 0.05)
        try await makeMeOwner(h)
        try seedLocalTrip(h)

        // 兩次連續存檔：只重置計時器，時間到跑一輪（不 await）
        await h.engine.syncNow(reason: .localChange)
        await h.engine.syncNow(reason: .localChange)
        let immediately = await h.gateway.modifyCalls
        XCTAssertEqual(immediately, 0, "debounce 期間還沒跑")

        var waited: TimeInterval = 0
        while h.status.lastSyncAt == nil, waited < 3 {
            try await Task.sleep(for: .milliseconds(20))
            waited += 0.02
        }
        XCTAssertNotNil(h.status.lastSyncAt, "計時器到期後那一輪要跑完")
        let modifyCalls = await h.gateway.modifyCalls
        XCTAssertEqual(modifyCalls, 2, "只跑一輪（metadata＋照片兩批）")
        XCTAssertEqual(h.status.phase, .idle)
        XCTAssertEqual(h.state.pushedStamps.count, 3)
    }
}
