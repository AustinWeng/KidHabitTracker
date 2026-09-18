import XCTest
import SwiftData
import SQLite3
@testable import KidHabitTracker

/// 獨立驗證員自己寫的重現測試（不信修正員的斷言，全部用自己的 raw sqlite 讀取）。
/// IV1 守門前提：容器的 configurations 真的把 in-memory 旗標與名稱帶回來。
/// IV2 must 1 重現：Fallback 2 版圖跑完整搬遷，主 store 的照片 bytes 逐張不變。
/// IV3 連續三次 Fallback 2 啟動仍安全，之後 Travel.store 正常時資料完整搬到。
/// IV4 must 2：啟動路徑不讀 bytes（記憶體 delta 與整批讀取自我校準比較）。
@MainActor
final class IndependentMustVerificationTests: XCTestCase {

    nonisolated(unsafe) private var tempDir: URL!
    nonisolated(unsafe) private var suiteName: String!
    nonisolated(unsafe) private var suite: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("IV-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "IV-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        suite?.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempDir)
    }

    private var primaryURL: URL { tempDir.appendingPathComponent("KidHabitTracker.store") }
    private var travelURL: URL { tempDir.appendingPathComponent("Travel.store") }
    private var primaryExternalDir: URL {
        tempDir.appendingPathComponent(".KidHabitTracker_SUPPORT/_EXTERNAL_DATA", isDirectory: true)
    }

    // MARK: - 自己的 raw sqlite（不用 SQLiteTestInspector）

    private func withDB<T>(_ url: URL, _ body: (OpaquePointer) throws -> T) throws -> T {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
        guard rc == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            throw NSError(domain: "IV", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: "open \(url.lastPathComponent) rc=\(rc)"])
        }
        defer { sqlite3_close(db) }
        return try body(db)
    }

    private func count(_ table: String, in url: URL) throws -> Int {
        guard FileManager.default.fileExists(atPath: url.path) else { return -1 }
        return try withDB(url) { db in
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM \(table)", -1, &stmt, nil) == SQLITE_OK, let stmt else {
                if stmt != nil { sqlite3_finalize(stmt) }
                return -2
            }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return -3 }
            return Int(sqlite3_column_int64(stmt, 0))
        }
    }

    private struct Rows: Equatable, CustomStringConvertible {
        var trips = 0, places = 0, photos = 0
        var description: String { "trips=\(trips) places=\(places) photos=\(photos)" }
    }

    private func rows(in url: URL) throws -> Rows {
        Rows(trips: try count("ZTRAVELTRIP", in: url),
             places: try count("ZTRAVELPLACE", in: url),
             photos: try count("ZTRAVELPHOTO", in: url))
    }

    /// ZID(uuid blob) → 照片 bytes（inline blob，剝掉 Core Data 的 1 byte 標記）。
    private func photoBytes(in url: URL) throws -> [UUID: Data] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try withDB(url) { db in
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT ZID, ZIMAGEDATA FROM ZTRAVELPHOTO", -1, &stmt, nil) == SQLITE_OK,
                  let stmt else {
                if stmt != nil { sqlite3_finalize(stmt) }
                return [:]
            }
            defer { sqlite3_finalize(stmt) }
            var out: [UUID: Data] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard sqlite3_column_bytes(stmt, 0) == 16, let idPtr = sqlite3_column_blob(stmt, 0) else { continue }
                let id = UUID(uuid: idPtr.load(as: uuid_t.self))
                let n = Int(sqlite3_column_bytes(stmt, 1))
                if n > 1, let blob = sqlite3_column_blob(stmt, 1) {
                    out[id] = Data(bytes: blob, count: n).dropFirst()
                } else {
                    out[id] = Data()
                }
            }
            return out
        }
    }

    private func columns(_ table: String, in url: URL) throws -> Set<String> {
        try withDB(url) { db in
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT name FROM pragma_table_info('\(table)')", -1, &stmt, nil) == SQLITE_OK,
                  let stmt else {
                if stmt != nil { sqlite3_finalize(stmt) }
                return []
            }
            defer { sqlite3_finalize(stmt) }
            var names: Set<String> = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { names.insert(String(cString: c)) }
            }
            return names
        }
    }

    private func externalFileCount(_ dir: URL) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.count
    }

    // MARK: - 版圖

    private func makeHealthyContainer() throws -> ModelContainer {
        try ModelStoreLayout.makeContainer(
            primary: ModelStoreLayout.primaryConfiguration(url: primaryURL),
            travel: ModelStoreLayout.travelConfiguration(url: travelURL)
        )
    }

    /// 工廠 Fallback 2 的實際版圖。
    private func makeFallback2Container() throws -> ModelContainer {
        try ModelStoreLayout.makeContainer(
            primary: ModelStoreLayout.primaryConfiguration(url: primaryURL),
            travel: ModelStoreLayout.travelInMemoryConfiguration()
        )
    }

    private static let fixtureCounts = Rows(trips: 4, places: 8, photos: 11)

    @discardableResult
    private func copyFixture() throws -> URL {
        let bundle = Bundle(for: IndependentMustVerificationTests.self)
        let src = try XCTUnwrap(bundle.url(forResource: "KidHabitTracker-1.15", withExtension: "store"))
        try FileManager.default.copyItem(at: src, to: primaryURL)
        return src
    }

    // MARK: - IV1：守門的前提本身成立嗎

    func test_IV1_containerConfigurationsRoundTripNameAndInMemoryFlag() throws {
        let fallback2 = try makeFallback2Container()
        XCTAssertEqual(fallback2.configurations.count, 2)
        let travelConfigs = fallback2.configurations.filter { $0.name == ModelStoreLayout.travelStoreName }
        XCTAssertEqual(travelConfigs.count, 1, "守門靠名稱比對；名稱對不上守門就完全失效")
        XCTAssertTrue(try XCTUnwrap(travelConfigs.first).isStoredInMemoryOnly,
                      "SwiftData 沒把 isStoredInMemoryOnly 帶回來的話守門形同虛設")
        let gate = try XCTUnwrap(LegacyTravelMigration.travelConfiguration(in: fallback2))
        XCTAssertTrue(gate.isStoredInMemoryOnly)
        XCTAssertEqual(LegacyTravelMigration.primaryStoreURL(in: fallback2), primaryURL)

        let healthy = try makeHealthyContainer()
        let healthyTravel = try XCTUnwrap(LegacyTravelMigration.travelConfiguration(in: healthy))
        XCTAssertFalse(healthyTravel.isStoredInMemoryOnly, "磁碟版圖不能被誤判成記憶體而永遠不搬")
        XCTAssertEqual(healthyTravel.url, travelURL)
    }

    // MARK: - IV2：must 1 重現——照片 bytes 逐張不變

    func test_IV2_fallback2LeavesEveryLegacyPhotoByteIntactAndLaterMigratesThem() async throws {
        try copyFixture()
        let before = try rows(in: primaryURL)
        let bytesBefore = try photoBytes(in: primaryURL)
        XCTAssertEqual(before, Self.fixtureCounts, "fixture 前提")
        XCTAssertEqual(bytesBefore.count, 11)
        XCTAssertTrue(bytesBefore.values.allSatisfy { $0.count > 100 }, "fixture 照片要有真的 bytes")

        let container = try makeFallback2Container()
        // 正式容器（主 store 13 個 model）開檔時本身就會把 1.15 的 ZFAMILY 就地輕量遷移
        // 成 ZFAMILYID——真實 App 也一樣（TravelStoreSplitTests 有記錄），與搬遷無關。
        // 所以欄位快照要在「容器建好之後」取，才量得到搬遷程式自己有沒有再動 schema；
        // 「沒開暫時容器讀資料」的直接證據是下面的 readTrips == 0。
        let columnsBefore = try columns("ZTRAVELTRIP", in: primaryURL)
        XCTAssertEqual(try rows(in: primaryURL), before, "正式容器開檔（輕量遷移）不能動到列")
        XCTAssertEqual(try photoBytes(in: primaryURL), bytesBefore, "正式容器開檔不能動到照片 bytes")
        let summary = try await LegacyTravelMigration.run(
            container: container, primaryURL: primaryURL, ledgerSuite: suiteName
        )

        XCTAssertEqual(summary.outcome, .blocked(.travelStoreInMemory))
        XCTAssertEqual(summary.inserted, LegacyTravelMigration.Counts())
        XCTAssertEqual(summary.readTrips, 0)
        XCTAssertNil(summary.deleted)
        XCTAssertNil(summary.deleteError)

        XCTAssertEqual(try rows(in: primaryURL), before, "主 store 舊列必須一列不少")
        XCTAssertEqual(try photoBytes(in: primaryURL), bytesBefore, "照片 bytes 必須逐張不變")
        XCTAssertEqual(try columns("ZTRAVELTRIP", in: primaryURL), columnsBefore,
                       "搬遷被守門擋下後不該再動主 store 的 schema")
        XCTAssertEqual(externalFileCount(primaryExternalDir), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: travelURL.path), "不該建出 Travel.store")
        XCTAssertNil(suite.stringArray(forKey: LegacyTravelMigration.ledgerKey), "沒搬成不該記 ledger")
        XCTAssertEqual(suite.integer(forKey: LegacyTravelMigration.cleanupFailureCountKey), 0,
                       "守門不是刪除失敗，不該累積失敗次數而把手動重試逼出來")
        XCTAssertNil(suite.string(forKey: LegacyTravelMigration.cleanupErrorKey))
        XCTAssertEqual(try container.mainContext.fetch(FetchDescriptor<TravelTrip>()).count, 0,
                       "連插都不該插進記憶體 store")

        // 下一次啟動 Travel.store 正常：同一份舊列照樣完整搬過去，bytes 逐張相等
        let healthy = try makeHealthyContainer()
        let retry = try await LegacyTravelMigration.run(
            container: healthy, primaryURL: primaryURL, ledgerSuite: suiteName
        )
        XCTAssertEqual(retry.outcome, .migrated)
        XCTAssertEqual(retry.inserted, LegacyTravelMigration.Counts(trips: 4, places: 8, photos: 11))
        XCTAssertEqual(retry.deleted, LegacyTravelMigration.Counts(trips: 4, places: 8, photos: 11))
        XCTAssertEqual(try rows(in: travelURL), Self.fixtureCounts)
        XCTAssertEqual(try photoBytes(in: travelURL), bytesBefore, "搬過去的照片 bytes 要與原始逐張相等")
        XCTAssertEqual(try rows(in: primaryURL), Rows(trips: 0, places: 0, photos: 0))
    }

    // MARK: - IV3：連續三次 Fallback 2 啟動

    func test_IV3_repeatedFallback2LaunchesNeverLoseData() async throws {
        try copyFixture()
        let bytesBefore = try photoBytes(in: primaryURL)

        for launch in 1...3 {
            let container = try makeFallback2Container()
            let summary = try await LegacyTravelMigration.run(
                container: container, primaryURL: primaryURL, ledgerSuite: suiteName
            )
            XCTAssertEqual(summary.outcome, .blocked(.travelStoreInMemory), "第 \(launch) 次啟動")
            XCTAssertEqual(try rows(in: primaryURL), Self.fixtureCounts, "第 \(launch) 次啟動後舊列必須還在")
            XCTAssertEqual(try photoBytes(in: primaryURL), bytesBefore, "第 \(launch) 次啟動後 bytes 必須不變")
        }

        let healthy = try makeHealthyContainer()
        let done = try await LegacyTravelMigration.run(
            container: healthy, primaryURL: primaryURL, ledgerSuite: suiteName
        )
        XCTAssertEqual(done.inserted, LegacyTravelMigration.Counts(trips: 4, places: 8, photos: 11))
        XCTAssertEqual(try photoBytes(in: travelURL), bytesBefore)
    }

    // MARK: - IV4：must 2——啟動路徑不讀 bytes

    private func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.resident_size : 0
    }

    /// 建一個約 12 MB 照片的 1.15 式主 store（16 model 同一個檔）。
    private func seedBigLegacyStore(url: URL, trips: Int, photosPerTrip: Int, photoBytes: Int) throws {
        let schema = ModelStoreLayout.fullSchema()
        let config = ModelConfiguration("IndependentVerifierSeed", schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        let blob = Data(repeating: 0x5A, count: photoBytes)
        for t in 0..<trips {
            let trip = TravelTrip(familyId: UUID(), title: "T\(t)", startDate: .now, endDate: .now, note: "")
            context.insert(trip)
            let place = TravelPlace(trip: trip, name: "P\(t)", adminArea: "", locality: "", sortOrder: 0, quote: "")
            context.insert(place)
            for p in 0..<photosPerTrip {
                let photo = TravelPhoto(place: place, imageData: blob, takenAt: nil,
                                        latitude: nil, longitude: nil, sortOrder: p)
                context.insert(photo)
            }
        }
        try context.save()
    }

    func test_IV4_launchDetectionReadsNoPhotoBytes() throws {
        try copyFixture()
        let bytesBefore = try photoBytes(in: primaryURL)
        let columnsBefore = try columns("ZTRAVELTRIP", in: primaryURL)
        XCTAssertTrue(columnsBefore.contains("ZFAMILY"), "fixture 應是未遷移的 1.15 schema")

        LegacyTravelMigration.noteLegacyRowsAtLaunch(primaryURL: primaryURL)

        XCTAssertTrue(LegacyTravelMigration.launchDetectedLegacyRows)
        XCTAssertTrue(type(of: LegacyTravelMigration.launchDetectedLegacyRows) == Bool.self,
                      "啟動路徑留下的跨 process 生命期狀態只能是一個 Bool")
        XCTAssertEqual(try columns("ZTRAVELTRIP", in: primaryURL), columnsBefore,
                       "偵測不該開任何 ModelContainer（開了就會就地遷移 schema）")
        XCTAssertEqual(try rows(in: primaryURL), Self.fixtureCounts)
        XCTAssertEqual(try photoBytes(in: primaryURL), bytesBefore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: travelURL.path))

        XCTAssertTrue(LegacyTravelMigration.consumeLaunchDetection())
        XCTAssertFalse(LegacyTravelMigration.consumeLaunchDetection(), "旗標只能取走一次")

        LegacyTravelMigration.noteLegacyRowsAtLaunch(primaryURL: tempDir.appendingPathComponent("None.store"))
        XCTAssertFalse(LegacyTravelMigration.launchDetectedLegacyRows)
    }

    /// 自我校準的記憶體比較：整批讀取會長多少 resident，啟動路徑就該遠低於它。
    func test_IV4b_launchDetectionMemoryIsNegligibleVersusFullRead() throws {
        let bigURL = tempDir.appendingPathComponent("Big.store")
        try seedBigLegacyStore(url: bigURL, trips: 6, photosPerTrip: 4, photoBytes: 500_000) // ~12 MB

        _ = residentBytes()
        let beforeDetect = residentBytes()
        for _ in 0..<5 {
            LegacyTravelMigration.noteLegacyRowsAtLaunch(primaryURL: bigURL)
        }
        XCTAssertTrue(LegacyTravelMigration.launchDetectedLegacyRows)
        let detectDelta = Int64(residentBytes()) - Int64(beforeDetect)

        let beforeRead = residentBytes()
        var held: [LegacyTravelTrip] = []
        do {
            let source = try LegacyTravelMigration.makeSourceContainer(url: bigURL)
            for id in try LegacyTravelMigration.legacyTripIDs(in: source) {
                if let dto = try LegacyTravelMigration.readTrip(id, from: source) { held.append(dto) }
            }
        }
        let readDelta = Int64(residentBytes()) - Int64(beforeRead)
        XCTAssertEqual(held.reduce(0) { $0 + $1.photoCount }, 24)

        print("[IV] detectDelta=\(detectDelta) readDelta=\(readDelta)")
        try XCTSkipIf(readDelta < 4_000_000, "整批讀取的 resident 成長量測不出來（配置器噪音），這次不比較")
        XCTAssertLessThan(detectDelta, readDelta / 4,
                          "啟動路徑的記憶體成長應遠低於整批讀取（must 2：工廠不該讀 bytes）")
        held.removeAll()
    }
}
