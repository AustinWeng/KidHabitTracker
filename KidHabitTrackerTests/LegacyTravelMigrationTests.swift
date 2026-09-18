import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.16 搬遷 PR：LegacyTravelMigration——1.15 升級裝置在主 store 殘留的旅行三表列
/// （含 externalStorage 照片 blob）搬進 Travel.store，搬完刪掉主 store 舊列。
///
/// 1. 真實 1.15.0 (2) fixture 整段搬遷：Travel.store 拿到相同筆數、每個欄位與照片
///    bytes 逐張相等、主 store 三表清空、其餘 13 表列數不變、正式容器在刪除後照常
///    寫入並能重開（設計 A：正式容器開著時再開暫時容器刪舊列）。
/// 2. 合成大照片：> 1 MB 走 externalStorage 的照片 bytes 相等、主 store 的外部檔被清。
/// 3. 冪等：搬完再偵測＝沒有殘留；再跑一次什麼都不做。
/// 4. 中斷：插入成功但刪除前 crash → 第二次啟動只刪不再插、**一個 byte 都不讀**；
///    刪除失敗後使用者刪掉的旅行靠 ledger 不復活。
/// 5. 沒有殘留（全新安裝／1.16 新家庭／1.14 以前的 store）什麼都不做、不開暫時容器；
///    單元測試 process 裡 App 層守門為關。
/// 6. 「刪除所有資料」在搬遷後真的清空 Travel.store（含外部檔）與主 store。
/// 7. must 1：Travel.store 退到記憶體模式（工廠 Fallback 2）時連插都不插、絕不刪舊列。
/// 8. must 2：啟動路徑只做偵測，不開容器、不讀照片 bytes。
/// 9. should 4：刪除連續失敗達上限後停止自動重試，設定頁的「重試清理」能接手。
/// 10. should 5：刪除進行中，正式容器對主 store 的 save 不會被鎖住而失敗。
/// 11. nit 6：真實升級路徑——主 store 已被 1.16 build 開過（就地遷移完、旅行列還在）。
///
/// 全部走磁碟上的暫存檔、cloudKitDatabase .none；ledger 用獨立的 UserDefaults suite。
@MainActor
final class LegacyTravelMigrationTests: XCTestCase {

    nonisolated(unsafe) private var tempDir: URL!
    nonisolated(unsafe) private var ledgerSuite: String!
    nonisolated(unsafe) private var ledger: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LegacyTravelMigrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ledgerSuite = "LegacyTravelMigrationTests-\(UUID().uuidString)"
        ledger = try XCTUnwrap(UserDefaults(suiteName: ledgerSuite))
    }

    override func tearDownWithError() throws {
        ledger?.removePersistentDomain(forName: ledgerSuite)
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - 路徑與容器

    private var primaryURL: URL { tempDir.appendingPathComponent("KidHabitTracker.store") }
    private var travelURL: URL { tempDir.appendingPathComponent("Travel.store") }
    /// Core Data externalStorage 的外部檔目錄：<store 同目錄>/.<store 名>_SUPPORT/_EXTERNAL_DATA。
    private var primaryExternalDir: URL {
        tempDir.appendingPathComponent(".KidHabitTracker_SUPPORT/_EXTERNAL_DATA", isDirectory: true)
    }
    private var travelExternalDir: URL {
        tempDir.appendingPathComponent(".Travel_SUPPORT/_EXTERNAL_DATA", isDirectory: true)
    }

    private func externalFileCount(_ directory: URL) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .count
    }

    /// 正式版圖：主 store（13 個 model）＋ Travel store（3 個 model）。
    private func makeSplitContainer() throws -> ModelContainer {
        try ModelStoreLayout.makeContainer(
            primary: ModelStoreLayout.primaryConfiguration(url: primaryURL),
            travel: ModelStoreLayout.travelConfiguration(url: travelURL)
        )
    }

    /// 工廠 Fallback 2 的版圖：主 store 正常、Travel.store 退到記憶體模式。
    private func makeInMemoryTravelContainer() throws -> ModelContainer {
        try ModelStoreLayout.makeContainer(
            primary: ModelStoreLayout.primaryConfiguration(url: primaryURL),
            travel: ModelStoreLayout.travelInMemoryConfiguration()
        )
    }

    /// 「舊式」主 store：16 個 model 全在一個檔（新版 schema）。名稱不能與正式的
    /// "KidHabitTracker" 或搬遷程式的暫時容器相同（SwiftData 同 process 以名稱快取
    /// configuration 的 entity 集合，見 TravelStoreSplitTests）。
    private func makeSyntheticLegacyContainer() throws -> ModelContainer {
        let schema = ModelStoreLayout.fullSchema()
        let legacy = ModelConfiguration(
            "LegacyTravelMigrationTestsSeed", schema: schema, url: primaryURL, cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [legacy])
    }

    private func day(_ year: Int, _ month: Int, _ dayOfMonth: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: dayOfMonth))!
    }

    // MARK: - fixture

    /// 1.15.0 (2) build 產生的真實主 store（TravelStoreSplitTests 同一個 fixture）：
    /// 1 家庭／3 profile／4 旅行／8 地點／11 張照片（全部 inline blob，約 32 KB）。
    private static let fixtureName = "KidHabitTracker-1.15"
    private static let fixtureCounts = LegacyTravelMigration.Counts(trips: 4, places: 8, photos: 11)
    private static let fixtureProfiles = 3
    /// 主 store 其餘 13 張家庭資料表（搬遷不該動到）。
    private static let familyTables = [
        "ZFAMILY", "ZUSERPROFILE", "ZTASKTEMPLATE", "ZTASKASSIGNMENT", "ZTASKINSTANCE",
        "ZREWARD", "ZREWARDREDEMPTION", "ZSTREAKRECORD", "ZACHIEVEMENT", "ZLEVELDEFINITION",
        "ZGROWTHRECORD", "ZPENALTYRECORD", "ZDIARYENTRY",
    ]

    /// 複製 fixture 到 primaryURL；回傳 bundle 裡的原檔 URL（唯讀，拿原始照片 bytes 用）。
    @discardableResult
    private func copyFixtureToPrimaryURL() throws -> URL {
        let bundle = Bundle(for: LegacyTravelMigrationTests.self)
        let source = try XCTUnwrap(
            bundle.url(forResource: Self.fixtureName, withExtension: "store"),
            "測試 bundle 缺 \(Self.fixtureName).store——project.yml 的 Fixtures resources 沒進來"
        )
        try FileManager.default.copyItem(at: source, to: primaryURL)
        return source
    }

    private func travelRowCounts(in url: URL) throws -> LegacyTravelMigration.Counts {
        LegacyTravelMigration.Counts(
            trips: try SQLiteTestInspector.rowCount("ZTRAVELTRIP", in: url) ?? 0,
            places: try SQLiteTestInspector.rowCount("ZTRAVELPLACE", in: url) ?? 0,
            photos: try SQLiteTestInspector.rowCount("ZTRAVELPHOTO", in: url) ?? 0
        )
    }

    /// 測試專用：把主 store 殘留的旅行全部讀成 DTO（欄位逐一比對用）。正式路徑不這麼
    /// 做——`run` 是逐趟讀、逐趟插，尖峰只握一趟旅行的照片 bytes。
    private func readAllLegacyTrips() throws -> [LegacyTravelTrip] {
        let source = try LegacyTravelMigration.makeSourceContainer(url: primaryURL)
        let ids = try LegacyTravelMigration.legacyTripIDs(in: source)
        return try ids.compactMap { try LegacyTravelMigration.readTrip($0, from: source) }
    }

    /// 開一次正式容器就釋放——模擬「已經裝過 1.16 build」：主 store 被 13-entity
    /// configuration 就地輕量遷移過，旅行列仍在。
    private func openAndReleaseSplitContainer() throws {
        try autoreleasepool {
            _ = try makeSplitContainer()
        }
    }

    /// 搬進 Travel.store 之後應該長的樣子：familyId 補成本機家庭、有 bytes 的照片
    /// imageFetchedAt 補成 createdAt，其餘欄位（含照片 bytes）原封不動。
    private func expectedAfterMigration(_ dto: LegacyTravelTrip, familyId: UUID?) -> LegacyTravelTrip {
        var trip = dto
        trip.familyId = dto.familyId ?? familyId
        trip.places = dto.places.map { place in
            var copy = place
            copy.photos = place.photos.map { photo in
                var photoCopy = photo
                photoCopy.imageFetchedAt = photo.imageFetchedAt ?? (photo.imageData == nil ? nil : photo.createdAt)
                return photoCopy
            }
            return copy
        }
        return trip
    }

    /// 1.5 MB 的固定內容（不用亂數，重跑可比對）。
    private static func patternData(count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { buffer in
            for index in 0..<count {
                buffer[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7)
            }
        }
        return data
    }

    private struct SyntheticSeed {
        let familyId: UUID
        let tripId: UUID
        let bigPhotoId: UUID
        let smallPhotoId: UUID
    }

    /// 合成「舊式」主 store：家庭＋一趟旅行＋一個地點＋一張 > 1 MB 照片（externalStorage）
    /// ＋一張小照片。容器在這裡就釋放。
    private func seedSyntheticLegacyStore(big: Data, small: Data) throws -> SyntheticSeed {
        try autoreleasepool {
            let legacy = try makeSyntheticLegacyContainer()
            let context = legacy.mainContext
            let family = Family(name: "測試家庭", parentPIN: "0000")
            context.insert(family)
            let trip = TravelTrip(
                familyId: family.id, title: "大照片旅行",
                startDate: day(2025, 7, 20), endDate: day(2025, 7, 21)
            )
            context.insert(trip)
            let place = TravelPlace(
                trip: trip, name: "美麗海水族館", countryCode: "JP",
                adminArea: "沖繩縣", locality: "本部町",
                latitude: 26.694, longitude: 127.878,
                visitedAt: day(2025, 7, 21), geocodeStatus: .done,
                firstTags: ["第一次看鯨鯊"], quote: "鯨鯊好大"
            )
            context.insert(place)
            let bigPhoto = TravelPhoto(
                place: place, imageData: big, takenAt: day(2025, 7, 21),
                latitude: 26.694, longitude: 127.878, sortOrder: 0
            )
            let smallPhoto = TravelPhoto(place: place, imageData: small, sortOrder: 1)
            context.insert(bigPhoto)
            context.insert(smallPhoto)
            trip.coverPhotoId = bigPhoto.id
            try context.save()
            return SyntheticSeed(familyId: family.id, tripId: trip.id, bigPhotoId: bigPhoto.id, smallPhotoId: smallPhoto.id)
        }
    }

    // MARK: 1. 真實 1.15 fixture：整段搬遷

    func testRealFixtureMigratesAllRowsAndClearsPrimaryStore() async throws {
        let fixture = try copyFixtureToPrimaryURL()
        let originalBlobs = try SQLiteTestInspector.inlinePhotoBlobs(in: fixture)
        XCTAssertEqual(originalBlobs.count, Self.fixtureCounts.photos)
        XCTAssertTrue(originalBlobs.values.allSatisfy { $0.count > 1_000 }, "fixture 的照片應是 inline blob")
        let familyCountsBefore = try Self.familyTables.map { try SQLiteTestInspector.rowCount($0, in: primaryURL) }
        let titlesBefore = try SQLiteTestInspector.firstColumn("SELECT ZTITLE FROM ZTRAVELTRIP", in: primaryURL)
        let placeNamesBefore = try SQLiteTestInspector.firstColumn("SELECT ZNAME FROM ZTRAVELPLACE", in: primaryURL)
        XCTAssertEqual(try travelRowCounts(in: primaryURL), Self.fixtureCounts)

        // 讀取（暫時容器就地遷移＋讀成 DTO，只讀不刪）
        let trips = try readAllLegacyTrips()
        XCTAssertEqual(trips.count, Self.fixtureCounts.trips)
        XCTAssertEqual(trips.reduce(0) { $0 + $1.places.count }, Self.fixtureCounts.places)
        XCTAssertEqual(trips.reduce(0) { $0 + $1.photoCount }, Self.fixtureCounts.photos)
        XCTAssertEqual(trips.map(\.title).sorted(), titlesBefore.sorted())
        XCTAssertEqual(trips.flatMap { $0.places.map(\.name) }.sorted(), placeNamesBefore.sorted())
        XCTAssertTrue(trips.allSatisfy { $0.familyId == nil }, "1.15 的 family 關係遷移後 familyId 應為 nil")
        for photo in trips.flatMap({ $0.places.flatMap(\.photos) }) {
            XCTAssertEqual(photo.imageData, originalBlobs[photo.id], "DTO 的照片 bytes 應與 fixture 的 blob 相同")
            XCTAssertNil(photo.imageFetchedAt, "1.15 沒有 imageFetchedAt")
        }
        XCTAssertTrue(try SQLiteTestInspector.columnNames("ZTRAVELTRIP", in: primaryURL).contains("ZFAMILYID"), "暫時容器應已就地輕量遷移")
        XCTAssertEqual(try travelRowCounts(in: primaryURL), Self.fixtureCounts, "讀取只讀不刪")
        XCTAssertFalse(FileManager.default.fileExists(atPath: travelURL.path))

        // 正式容器 → 逐趟寫入 Travel.store → 正式容器開著時刪主 store 舊列
        let familyId = try await migrateWithLiveContainerAndVerify(trips, originalBlobs: originalBlobs)

        // 主 store：三表清空、家庭 13 表列數不變、鏡射 metadata 表還在
        XCTAssertEqual(try travelRowCounts(in: primaryURL), LegacyTravelMigration.Counts())
        let familyCountsAfter = try Self.familyTables.map { try SQLiteTestInspector.rowCount($0, in: primaryURL) }
        XCTAssertEqual(familyCountsAfter, familyCountsBefore)
        XCTAssertTrue(try SQLiteTestInspector.tableNames(in: primaryURL).contains("ANSCKRECORDMETADATA"))
        // Travel.store：列數對
        XCTAssertEqual(try travelRowCounts(in: travelURL), LegacyTravelMigration.Counts(trips: 5, places: 8, photos: 11), "4 趟舊旅行＋1 趟搬遷後新增")

        // 正式容器釋放後再開（app 重啟）：兩邊資料都在
        try autoreleasepool {
            let container = try makeSplitContainer()
            let context = container.mainContext
            XCTAssertEqual(try context.fetch(FetchDescriptor<Family>()).map(\.id), [familyId])
            XCTAssertEqual(try context.fetch(FetchDescriptor<UserProfile>()).count, Self.fixtureProfiles)
            XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 5)
            XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 8)
            let photos = try context.fetch(FetchDescriptor<TravelPhoto>())
            XCTAssertEqual(photos.count, 11)
            for photo in photos {
                XCTAssertEqual(photo.imageData, originalBlobs[photo.id])
            }
        }
        // 再偵測：主 store 沒殘留
        XCTAssertFalse(LegacyTravelMigration.hasLegacyRows(primaryURL: primaryURL))
    }

    /// 搬遷本體，正式容器是區域變數（回傳後釋放）。回傳本機 Family.id。
    private func migrateWithLiveContainerAndVerify(
        _ trips: [LegacyTravelTrip], originalBlobs: [UUID: Data]
    ) async throws -> UUID {
        let container = try makeSplitContainer()
        let context = container.mainContext
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 0, "寫入前 Travel.store 是空的")
        let family = try XCTUnwrap(try context.fetch(FetchDescriptor<Family>()).first)
        XCTAssertEqual(family.name, "我的家庭")

        let summary = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )
        XCTAssertEqual(summary.outcome, .migrated)
        XCTAssertEqual(summary.inserted, Self.fixtureCounts)
        XCTAssertEqual(summary.skippedTrips, 0)
        XCTAssertEqual(summary.readTrips, Self.fixtureCounts.trips, "逐趟讀：一次只握一趟旅行的照片 bytes")
        XCTAssertEqual(summary.deleted, Self.fixtureCounts)
        XCTAssertNil(summary.deleteError)
        XCTAssertNil(ledger.stringArray(forKey: LegacyTravelMigration.ledgerKey), "刪成功後 ledger 應清掉")
        XCTAssertNil(ledger.string(forKey: LegacyTravelMigration.cleanupErrorKey))

        // mainContext 看得到搬進來的旅行；每個欄位（含照片 bytes）逐一相等，familyId 補成本機家庭
        let migrated = try context.fetch(FetchDescriptor<TravelTrip>())
        XCTAssertEqual(migrated.count, Self.fixtureCounts.trips)
        for dto in trips {
            let trip = try XCTUnwrap(migrated.first { $0.id == dto.id }, "缺旅行 \(dto.title)")
            XCTAssertEqual(LegacyTravelTrip(trip), expectedAfterMigration(dto, familyId: family.id), "旅行 \(dto.title) 欄位不符")
        }
        let photos = try context.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertEqual(photos.count, Self.fixtureCounts.photos)
        for photo in photos {
            XCTAssertEqual(photo.imageData, originalBlobs[photo.id], "照片 \(photo.id) bytes 不符")
            XCTAssertEqual(photo.imageFetchedAt, photo.createdAt)
            XCTAssertNotNil(photo.place?.trip)
        }
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, Self.fixtureCounts.places)

        // 正式容器在暫時容器刪完舊列後照常工作：新旅行落 Travel.store、家庭欄位寫得進主 store
        context.insert(TravelTrip(familyId: family.id, title: "搬遷後新增", startDate: day(2026, 9, 18)))
        family.travelShareGeneration = 1
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 5)
        XCTAssertEqual(try SQLiteTestInspector.firstColumn("SELECT ZTRAVELSHAREGENERATION FROM ZFAMILY", in: primaryURL), ["1"])
        XCTAssertEqual(try SQLiteTestInspector.rowCount("ZTRAVELTRIP", in: travelURL), 5)
        XCTAssertEqual(try SQLiteTestInspector.rowCount("ZTRAVELTRIP", in: primaryURL), 0)
        return family.id
    }

    // MARK: 2. 合成大照片：externalStorage 的 bytes 相等、外部檔被清

    func testSyntheticLargePhotoMigratesExternalStorageBytesAndClearsExternalFile() async throws {
        let big = Self.patternData(count: 1_500_000)
        let small = Data([0xFF, 0xD8, 0x01])
        let seed = try seedSyntheticLegacyStore(big: big, small: small)
        XCTAssertEqual(try travelRowCounts(in: primaryURL), LegacyTravelMigration.Counts(trips: 1, places: 1, photos: 2))
        XCTAssertGreaterThanOrEqual(externalFileCount(primaryExternalDir), 1, "> 1 MB 的照片應走 externalStorage 外部檔")
        let inline = try SQLiteTestInspector.inlinePhotoBlobs(in: primaryURL)
        XCTAssertEqual(inline[seed.smallPhotoId], small, "小照片 inline")
        XCTAssertNotEqual(inline[seed.bigPhotoId]?.count, big.count, "大照片在 sqlite 裡是外部參照，不是 bytes")

        let trips = try readAllLegacyTrips()
        XCTAssertEqual(trips.map(\.id), [seed.tripId])
        XCTAssertEqual(trips.first?.familyId, seed.familyId, "合成 store 已是新版 schema，familyId 原值保留")
        let stagedPhotos = try XCTUnwrap(trips.first?.places.first?.photos)
        XCTAssertEqual(stagedPhotos.first { $0.id == seed.bigPhotoId }?.imageData, big)
        XCTAssertEqual(stagedPhotos.first { $0.id == seed.smallPhotoId }?.imageData, small)

        let container = try makeSplitContainer()
        let context = container.mainContext
        let summary = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )
        XCTAssertEqual(summary.inserted, LegacyTravelMigration.Counts(trips: 1, places: 1, photos: 2))
        XCTAssertEqual(summary.deleted, LegacyTravelMigration.Counts(trips: 1, places: 1, photos: 2))
        XCTAssertNil(summary.deleteError)

        let migratedPhotos = try context.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertEqual(migratedPhotos.count, 2)
        XCTAssertEqual(migratedPhotos.first { $0.id == seed.bigPhotoId }?.imageData, big)
        XCTAssertEqual(migratedPhotos.first { $0.id == seed.smallPhotoId }?.imageData, small)
        let migratedTrip = try XCTUnwrap(try context.fetch(FetchDescriptor<TravelTrip>()).first)
        XCTAssertEqual(migratedTrip.id, seed.tripId)
        XCTAssertEqual(migratedTrip.familyId, seed.familyId)
        XCTAssertEqual(migratedTrip.coverPhotoId, seed.bigPhotoId)
        XCTAssertEqual(migratedTrip.sortedPlaces.first?.firstTagList, ["第一次看鯨鯊"])
        XCTAssertEqual(migratedTrip.sortedPlaces.first?.quote, "鯨鯊好大")
        XCTAssertEqual(migratedTrip.sortedPlaces.first?.geocodeStatus, .done)
        XCTAssertEqual(migratedTrip.sortedPlaces.first?.coordinate?.latitude, 26.694)

        // 大照片在 Travel.store 也走外部檔；主 store 的舊列歸零、外部檔隨刪除被清
        XCTAssertGreaterThanOrEqual(externalFileCount(travelExternalDir), 1)
        XCTAssertEqual(try travelRowCounts(in: primaryURL), LegacyTravelMigration.Counts())
        XCTAssertEqual(externalFileCount(primaryExternalDir), 0, "主 store 舊照片的外部檔應隨列刪除被 Core Data 清掉")
        XCTAssertEqual(try SQLiteTestInspector.rowCount("ZFAMILY", in: primaryURL), 1)
    }

    // MARK: 3. 冪等

    func testMigrationIsIdempotentAcrossRepeatedRuns() async throws {
        try copyFixtureToPrimaryURL()
        let container = try makeSplitContainer()
        let context = container.mainContext
        let first = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )
        XCTAssertEqual(first.inserted, Self.fixtureCounts)
        XCTAssertEqual(first.readTrips, Self.fixtureCounts.trips)
        XCTAssertEqual(first.deleted, Self.fixtureCounts)

        // 再偵測：主 store 沒殘留 → 什麼都不做（不開暫時容器、不讀 bytes）
        XCTAssertFalse(LegacyTravelMigration.hasLegacyRows(primaryURL: primaryURL))
        let second = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )
        XCTAssertEqual(second.outcome, .nothingToMigrate)
        XCTAssertEqual(second.inserted, LegacyTravelMigration.Counts())
        XCTAssertEqual(second.readTrips, 0)
        XCTAssertNil(second.deleted)
        XCTAssertNil(second.deleteError)
        XCTAssertNil(ledger.stringArray(forKey: LegacyTravelMigration.ledgerKey))

        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, Self.fixtureCounts.trips)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, Self.fixtureCounts.places)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, Self.fixtureCounts.photos)
        XCTAssertEqual(try travelRowCounts(in: travelURL), Self.fixtureCounts)
        XCTAssertEqual(try travelRowCounts(in: primaryURL), LegacyTravelMigration.Counts())
    }

    // MARK: 4. 中斷：插入成功但刪除前 crash

    func testCrashAfterInsertBeforeDeleteOnlyDeletesOnRelaunch() async throws {
        try copyFixtureToPrimaryURL()
        let tripIDs = Set(try readAllLegacyTrips().map(\.id))

        // 第一次啟動：Travel.store save 成功、刪主 store 舊列之前 crash
        try await firstLaunchWithoutDelete()
        XCTAssertEqual(
            Set(ledger.stringArray(forKey: LegacyTravelMigration.ledgerKey) ?? []),
            Set(tripIDs.map(\.uuidString)),
            "save 成功後 ledger 應記下這批 id"
        )
        XCTAssertEqual(try travelRowCounts(in: primaryURL), Self.fixtureCounts, "crash 前沒刪：主 store 舊列還在")
        XCTAssertEqual(try travelRowCounts(in: travelURL), Self.fixtureCounts)

        // 第二次啟動：偵測到舊列 → 全部已搬過 → **一個 byte 都不讀** → 只刪
        let container = try makeSplitContainer()
        let summary = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )
        XCTAssertEqual(summary.inserted, LegacyTravelMigration.Counts(), "第二次啟動不再插")
        XCTAssertEqual(summary.skippedTrips, Self.fixtureCounts.trips)
        XCTAssertEqual(summary.readTrips, 0, "已經全部搬過就走輕量路徑，不讀任何照片 bytes")
        XCTAssertEqual(summary.deleted, Self.fixtureCounts)
        XCTAssertNil(summary.deleteError)
        XCTAssertNil(ledger.stringArray(forKey: LegacyTravelMigration.ledgerKey))
        XCTAssertEqual(try travelRowCounts(in: primaryURL), LegacyTravelMigration.Counts())
        XCTAssertEqual(try travelRowCounts(in: travelURL), Self.fixtureCounts)
        let context = container.mainContext
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, Self.fixtureCounts.trips)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, Self.fixtureCounts.photos)
    }

    /// 第一次啟動（正式容器是區域變數、回傳後釋放＝process 結束）。
    private func firstLaunchWithoutDelete() async throws {
        let container = try makeSplitContainer()
        let summary = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite, deleteLegacyRows: false
        )
        XCTAssertEqual(summary.inserted, Self.fixtureCounts)
        XCTAssertNil(summary.deleted)
        XCTAssertNil(summary.deleteError)
        XCTAssertEqual(try container.mainContext.fetch(FetchDescriptor<TravelTrip>()).count, Self.fixtureCounts.trips)
    }

    func testLedgerKeepsTripDeletedAfterFailedCleanupFromResurrecting() async throws {
        try copyFixtureToPrimaryURL()

        // 第一次啟動：插入成功、刪主 store 舊列失敗但 app 繼續跑，使用者刪掉一趟旅行
        let removedId = try await firstLaunchWithoutDeleteThenUserDeletesOneTrip()
        XCTAssertEqual(try travelRowCounts(in: primaryURL), Self.fixtureCounts)

        // 下次啟動：主 store 那 4 趟（含被刪的那趟）都在 ledger 裡 → 不復活、也不重讀
        let container = try makeSplitContainer()
        let summary = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )
        XCTAssertEqual(summary.inserted, LegacyTravelMigration.Counts())
        XCTAssertEqual(summary.skippedTrips, Self.fixtureCounts.trips)
        XCTAssertEqual(summary.readTrips, 0)
        XCTAssertEqual(summary.deleted, Self.fixtureCounts)
        let remainingIds = Set(try container.mainContext.fetch(FetchDescriptor<TravelTrip>()).map(\.id))
        XCTAssertEqual(remainingIds.count, Self.fixtureCounts.trips - 1)
        XCTAssertFalse(remainingIds.contains(removedId), "使用者刪掉的旅行不能被搬遷復活")
        XCTAssertEqual(try travelRowCounts(in: primaryURL), LegacyTravelMigration.Counts())
        XCTAssertNil(ledger.stringArray(forKey: LegacyTravelMigration.ledgerKey))
    }

    private func firstLaunchWithoutDeleteThenUserDeletesOneTrip() async throws -> UUID {
        let container = try makeSplitContainer()
        _ = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite, deleteLegacyRows: false
        )
        let context = container.mainContext
        let victim = try XCTUnwrap(try context.fetch(FetchDescriptor<TravelTrip>()).first)
        let removedId = victim.id
        context.delete(victim)
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, Self.fixtureCounts.trips - 1)
        return removedId
    }

    // MARK: 5. 沒有殘留：什麼都不做、不開暫時容器

    func testNoLegacyRowsDoesNothingAndOpensNoContainer() async throws {
        // (a) 全新安裝：主 store 檔不存在 → 偵測不做事、也不建檔
        XCTAssertFalse(LegacyTravelMigration.hasLegacyRows(primaryURL: primaryURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: primaryURL.path), "偵測不能建出檔案")
        XCTAssertFalse(FileManager.default.fileExists(atPath: primaryURL.path + "-wal"))

        // (b) 1.16 全新家庭用了一陣子：主 store 的旅行表存在但空、Travel.store 有資料 → 不做
        try await runOnFreshInstallStore()

        // (c) 1.14 以前建的 store 直升 1.16（沒有旅行表）：prepare 失敗視為沒有列
        for sidecar in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: primaryURL.path + sidecar)
        }
        try autoreleasepool {
            let schema = ModelStoreLayout.primarySchema()
            let configuration = ModelConfiguration(
                "LegacyTravelMigrationTestsPre115", schema: schema, url: primaryURL, cloudKitDatabase: .none
            )
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let context = container.mainContext
            context.insert(Family(name: "舊家庭", parentPIN: "0000"))
            try context.save()
        }
        XCTAssertFalse(try SQLiteTestInspector.tableNames(in: primaryURL).contains("ZTRAVELTRIP"))
        XCTAssertFalse(LegacyTravelMigration.hasLegacyRows(primaryURL: primaryURL))

        // App 層守門：單元測試 process 裡不跑（截圖模式與 -initializeCloudKitSchema 同理）
        XCTAssertFalse(LegacyTravelMigration.isEnabledForThisProcess)
        // App 傳給偵測的就是正式主 store 的路徑
        let url = ModelStoreLayout.primaryConfiguration(cloudKitDatabase: .none).url
        XCTAssertEqual(url.lastPathComponent, "KidHabitTracker.store")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Application Support")
    }

    /// (b) 的本體：容器在這個函式結束時釋放，(c) 才能安全砍掉 store 檔。
    private func runOnFreshInstallStore() async throws {
        let container = try makeSplitContainer()
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        context.insert(TravelTrip(familyId: family.id, title: "新旅行", startDate: day(2026, 9, 18)))
        try context.save()

        XCTAssertEqual(try SQLiteTestInspector.rowCount("ZTRAVELTRIP", in: primaryURL) ?? 0, 0)
        XCTAssertEqual(try SQLiteTestInspector.rowCount("ZTRAVELTRIP", in: travelURL), 1)
        XCTAssertFalse(LegacyTravelMigration.hasLegacyRows(primaryURL: primaryURL))

        let summary = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )
        XCTAssertEqual(summary.outcome, .nothingToMigrate)
        XCTAssertEqual(summary.readTrips, 0)
        XCTAssertNil(summary.deleted)
        XCTAssertEqual(try SQLiteTestInspector.rowCount("ZTRAVELTRIP", in: travelURL), 1, "Travel.store 不受影響")
        XCTAssertNil(ledger.stringArray(forKey: LegacyTravelMigration.ledgerKey))
    }

    // MARK: 6. 「刪除所有資料」在搬遷後真的清空 Travel.store（含外部檔）與主 store

    func testDeleteAllDataAfterMigrationClearsTravelStoreAndExternalFiles() async throws {
        let big = Self.patternData(count: 1_200_000)
        let seed = try seedSyntheticLegacyStore(big: big, small: Data([0x00, 0x01]))
        let container = try makeSplitContainer()
        let context = container.mainContext
        let summary = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )
        XCTAssertEqual(summary.inserted, LegacyTravelMigration.Counts(trips: 1, places: 1, photos: 2))
        XCTAssertEqual(summary.deleted, LegacyTravelMigration.Counts(trips: 1, places: 1, photos: 2))
        XCTAssertGreaterThanOrEqual(externalFileCount(travelExternalDir), 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).map(\.id), [seed.tripId])

        // SettingsView.deleteLocalData 的本機段：刪家庭＋TravelStore.deleteAllTravelData，同一次 save
        for family in try context.fetch(FetchDescriptor<Family>()) { context.delete(family) }
        try TravelStore.deleteAllTravelData(in: context)
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<Family>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 0)
        XCTAssertEqual(try travelRowCounts(in: travelURL), LegacyTravelMigration.Counts())
        XCTAssertEqual(try travelRowCounts(in: primaryURL), LegacyTravelMigration.Counts(), "主 store 舊列早在搬遷時清掉")
        XCTAssertEqual(try SQLiteTestInspector.rowCount("ZFAMILY", in: primaryURL), 0)
        XCTAssertEqual(externalFileCount(travelExternalDir), 0, "Travel.store 的外部照片檔應隨刪除被清")
        XCTAssertEqual(externalFileCount(primaryExternalDir), 0)
        XCTAssertFalse(LegacyTravelMigration.hasLegacyRows(primaryURL: primaryURL))
    }

    // MARK: 7. must 1：Travel.store 退到記憶體模式時絕不能刪主 store 舊列

    /// 工廠 Fallback 2（Travel.store 損毀／磁碟滿／權限）會把 travel configuration 換成
    /// `travelInMemoryConfiguration()`，容器照樣交給 ContentView。搬遷若照跑：insert 進
    /// 記憶體 store 一定成功（磁碟滿也會成功）→ 刪掉主 store 三表列（externalStorage
    /// 外部檔由 Core Data 一併刪）→ app 一關記憶體 store 消失 → 1.15 的旅行與照片
    /// **永久沒有復原路徑**。第一次開 1.16 正是 Travel.store 從無到有被建立的時刻，
    /// 磁碟快滿的手機最容易踩。這題鎖住「記憶體模式什麼都不做」。
    func testInMemoryTravelStoreNeverDeletesLegacyRows() async throws {
        try copyFixtureToPrimaryURL()
        let container = try makeInMemoryTravelContainer()

        let summary = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )

        XCTAssertEqual(summary.outcome, .blocked(.travelStoreInMemory))
        XCTAssertEqual(summary.inserted, LegacyTravelMigration.Counts(), "記憶體模式不該插入")
        XCTAssertEqual(summary.readTrips, 0, "連讀都不該讀")
        XCTAssertNil(summary.deleted, "記憶體模式不該刪主 store 舊列")
        XCTAssertEqual(
            try travelRowCounts(in: primaryURL), Self.fixtureCounts,
            "1.15 的旅行與照片必須原封不動留在主 store（下次啟動 Travel.store 正常時再搬）"
        )
        XCTAssertEqual(externalFileCount(primaryExternalDir), 0)
        XCTAssertNil(ledger.stringArray(forKey: LegacyTravelMigration.ledgerKey), "沒搬成就不該記 ledger")
        XCTAssertEqual(try container.mainContext.fetch(FetchDescriptor<TravelTrip>()).count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: travelURL.path), "不該建出 Travel.store")

        // 下一次啟動 Travel.store 正常：同一份舊列照樣搬得乾淨
        let healthy = try makeSplitContainer()
        let retry = try await LegacyTravelMigration.run(
            container: healthy, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )
        XCTAssertEqual(retry.inserted, Self.fixtureCounts)
        XCTAssertEqual(retry.deleted, Self.fixtureCounts)
        XCTAssertEqual(try travelRowCounts(in: travelURL), Self.fixtureCounts)
    }

    // MARK: 8. must 2：啟動路徑只做偵測，不開容器、不讀照片 bytes

    /// project.yml 的 `UIBackgroundModes: remote-notification` 讓靜音推播也會啟動
    /// process、跑容器工廠，但沒有 scene → ContentView.onAppear 不觸發 → 搬遷永遠
    /// 完成不了。工廠裡若讀取，整批照片 bytes 會掛在記憶體整個 process 生命期
    /// （背景的 jetsam 額度遠低於前景），而且每次靜音推播重做一次全量讀取。
    /// 這題鎖住「啟動路徑＝一次 sqlite SELECT」：偵測之後主 store 仍是未遷移的
    /// 1.15 schema（＝沒有開過任何 ModelContainer），旗標也只能被取走一次。
    func testLaunchPathOnlyDetectsAndReadsNoPhotoBytes() throws {
        try copyFixtureToPrimaryURL()
        XCTAssertTrue(
            try SQLiteTestInspector.columnNames("ZTRAVELTRIP", in: primaryURL).contains("ZFAMILY"),
            "fixture 應是未遷移的 1.15 schema"
        )

        LegacyTravelMigration.noteLegacyRowsAtLaunch(primaryURL: primaryURL)

        XCTAssertTrue(LegacyTravelMigration.launchDetectedLegacyRows, "偵測到殘留")
        let columns = try SQLiteTestInspector.columnNames("ZTRAVELTRIP", in: primaryURL)
        XCTAssertTrue(columns.contains("ZFAMILY"), "啟動路徑不該開暫時容器（開了就會就地輕量遷移）")
        XCTAssertFalse(columns.contains("ZFAMILYID"), "啟動路徑不該開暫時容器")
        XCTAssertEqual(try travelRowCounts(in: primaryURL), Self.fixtureCounts, "偵測只讀不寫")

        // 旗標只能被取走一次：onAppear 觸發兩次不會重跑搬遷
        XCTAssertTrue(LegacyTravelMigration.consumeLaunchDetection())
        XCTAssertFalse(LegacyTravelMigration.consumeLaunchDetection())
        XCTAssertFalse(LegacyTravelMigration.launchDetectedLegacyRows)

        // 沒有殘留的裝置（App Store 使用者）：旗標為 false
        LegacyTravelMigration.noteLegacyRowsAtLaunch(primaryURL: tempDir.appendingPathComponent("NotThere.store"))
        XCTAssertFalse(LegacyTravelMigration.launchDetectedLegacyRows)
    }

    // MARK: 9. should 4：刪除連續失敗達上限後停止自動重試，設定頁能手動接手

    func testCleanupRetryCapStopsAutoRetryAndManualRetryResumes() async throws {
        try copyFixtureToPrimaryURL()
        // 實機成因：磁碟滿／權限／檔案損毀讓 deleteLegacyRows 一直失敗。每次啟動重跑
        // 一次全量搬遷沒有意義，只是重複付讀取成本。
        ledger.set(LegacyTravelMigration.maxCleanupAttempts, forKey: LegacyTravelMigration.cleanupFailureCountKey)
        ledger.set("模擬的刪除失敗", forKey: LegacyTravelMigration.cleanupErrorKey)

        let container = try makeSplitContainer()
        let blocked = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )
        XCTAssertEqual(blocked.outcome, .blocked(.cleanupRetriesExhausted))
        XCTAssertEqual(blocked.cleanupFailures, LegacyTravelMigration.maxCleanupAttempts)
        XCTAssertEqual(blocked.readTrips, 0, "停止自動重試之後不該再付一次讀取成本")
        XCTAssertEqual(try travelRowCounts(in: primaryURL), Self.fixtureCounts, "舊列留著等手動重試")
        XCTAssertEqual(try container.mainContext.fetch(FetchDescriptor<TravelTrip>()).count, 0)
        XCTAssertEqual(ledger.string(forKey: LegacyTravelMigration.cleanupErrorKey), "模擬的刪除失敗")

        // 設定頁「重試清理」：清掉計數與錯誤後立刻再跑一次，這次整段搬完
        let retried = await LegacyTravelMigration.retryCleanup(container: container, ledgerSuite: ledgerSuite)
        XCTAssertEqual(retried.outcome, .migrated)
        XCTAssertEqual(retried.inserted, Self.fixtureCounts)
        XCTAssertEqual(retried.readTrips, Self.fixtureCounts.trips)
        XCTAssertEqual(retried.deleted, Self.fixtureCounts)
        XCTAssertNil(ledger.string(forKey: LegacyTravelMigration.cleanupErrorKey), "成功後診斷卡的錯誤要消失")
        XCTAssertEqual(ledger.integer(forKey: LegacyTravelMigration.cleanupFailureCountKey), 0)
        XCTAssertEqual(try travelRowCounts(in: primaryURL), LegacyTravelMigration.Counts())
        XCTAssertEqual(try travelRowCounts(in: travelURL), Self.fixtureCounts)
    }

    // MARK: 10. should 5：刪除進行中，正式容器對主 store 的 save 不會失敗

    /// deleteLegacyRows 在正式容器開著時開第二個 coordinator 寫同一個檔。App 裡的
    /// `try modelContext.save()` 幾乎都是 catch 後顯示錯誤、不重試（任務打勾、設定頁
    /// 刪除），使用者剛好在那幾秒操作就可能吃到一次存檔失敗。這題在刪除進行中對正式
    /// 容器狂 save 家庭資料，證實 SQLite WAL 下兩條連線不會互相踢掉。
    func testPrimaryContainerSavesDuringLegacyRowDeletion() async throws {
        try copyFixtureToPrimaryURL()
        let container = try makeSplitContainer()
        let context = container.mainContext
        let family = try XCTUnwrap(try context.fetch(FetchDescriptor<Family>()).first)
        let url = primaryURL

        let deletion = Task.detached(priority: .userInitiated) {
            try LegacyTravelMigration.deleteLegacyRows(primaryURL: url)
        }
        // 刪除進行中（也涵蓋刪除剛結束）對主 store 連續寫入：任何一次拋錯都會讓測試失敗
        for generation in 1...200 {
            family.travelShareGeneration = generation
            try context.save()
        }
        let counts = try await deletion.value

        XCTAssertEqual(counts, Self.fixtureCounts)
        XCTAssertEqual(try travelRowCounts(in: primaryURL), LegacyTravelMigration.Counts())
        XCTAssertEqual(family.travelShareGeneration, 200)
        XCTAssertEqual(
            try SQLiteTestInspector.firstColumn("SELECT ZTRAVELSHAREGENERATION FROM ZFAMILY", in: primaryURL), ["200"]
        )
        // 刪除結束後正式容器照常讀寫
        context.insert(TravelTrip(familyId: family.id, title: "刪除後新增", startDate: day(2026, 9, 18)))
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 1)
    }

    // MARK: 11. nit 6：真實升級路徑——主 store 已被 1.16 build 開過

    /// Austin 的手機已裝過 PR1–PR3 build：主 store 早被 13-entity configuration 就地
    /// 遷移過（ZFAMILY → ZFAMILYID）、旅行列仍在（TravelStoreSplitTests 就是這個狀態）。
    /// 第 1 題是從沒被 1.16 開過的 1.15 fixture 起跑，這題補真實升級路徑，結果要一樣。
    func testMigrationFromStoreAlreadyOpenedBy116Build() async throws {
        let fixture = try copyFixtureToPrimaryURL()
        let originalBlobs = try SQLiteTestInspector.inlinePhotoBlobs(in: fixture)
        let familyCountsBefore = try Self.familyTables.map { try SQLiteTestInspector.rowCount($0, in: primaryURL) }

        try openAndReleaseSplitContainer()
        let columns = try SQLiteTestInspector.columnNames("ZTRAVELTRIP", in: primaryURL)
        XCTAssertTrue(columns.contains("ZFAMILYID"), "1.16 build 開過之後應已就地輕量遷移")
        XCTAssertFalse(columns.contains("ZFAMILY"))
        XCTAssertEqual(try travelRowCounts(in: primaryURL), Self.fixtureCounts, "就地遷移保留舊列")
        XCTAssertTrue(FileManager.default.fileExists(atPath: travelURL.path), "1.16 build 已建出 Travel.store")
        XCTAssertTrue(LegacyTravelMigration.hasLegacyRows(primaryURL: primaryURL))

        let container = try makeSplitContainer()
        let context = container.mainContext
        let family = try XCTUnwrap(try context.fetch(FetchDescriptor<Family>()).first)
        let summary = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite
        )

        XCTAssertEqual(summary.outcome, .migrated)
        XCTAssertEqual(summary.inserted, Self.fixtureCounts, "筆數與第 1 題相同")
        XCTAssertEqual(summary.readTrips, Self.fixtureCounts.trips)
        XCTAssertEqual(summary.skippedTrips, 0)
        XCTAssertEqual(summary.deleted, Self.fixtureCounts)
        XCTAssertNil(summary.deleteError)

        let trips = try context.fetch(FetchDescriptor<TravelTrip>())
        XCTAssertEqual(trips.count, Self.fixtureCounts.trips)
        XCTAssertTrue(trips.allSatisfy { $0.familyId == family.id }, "familyId 補成本機家庭")
        let photos = try context.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertEqual(photos.count, Self.fixtureCounts.photos)
        for photo in photos {
            XCTAssertEqual(photo.imageData, originalBlobs[photo.id], "照片 bytes 與第 1 題相同")
            XCTAssertEqual(photo.imageFetchedAt, photo.createdAt)
        }
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, Self.fixtureCounts.places)
        XCTAssertEqual(try travelRowCounts(in: travelURL), Self.fixtureCounts)
        XCTAssertEqual(try travelRowCounts(in: primaryURL), LegacyTravelMigration.Counts())
        XCTAssertEqual(
            try Self.familyTables.map { try SQLiteTestInspector.rowCount($0, in: primaryURL) },
            familyCountsBefore, "家庭 13 表列數不變"
        )
        XCTAssertFalse(LegacyTravelMigration.hasLegacyRows(primaryURL: primaryURL))
    }
}
