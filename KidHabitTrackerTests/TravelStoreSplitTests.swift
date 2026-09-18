import XCTest
import SwiftData
import SQLite3
@testable import KidHabitTracker

/// 1.16 PR1：旅行三個 model 搬到獨立的 Travel store（ModelStoreLayout）。
///
/// 1. 雙 configuration 容器開得起來，家庭資料落在主 store、旅行資料落在
///    Travel store（直接看兩個 SQLite 檔的資料表），且 mainContext 讀得到兩邊。
/// 2. 1.15 的單一 store（主 store 檔裡有 ZTRAVELTRIP 等資料表與列）用新的
///    雙 configuration 開啟不會炸：家庭資料完好、Travel store 從零開始（PR1
///    不搬遷），之後照常寫入。兩題：
///    2a 用新版 schema 合成的單一 store——只覆蓋「configuration 成員變動」；
///    2b **1.15.0 (2) build 真的產生的 KidHabitTracker.store fixture**（1.15 的
///       entity 版本：TravelTrip 有 family 關係、Family 有 trips 與沒有 4 個共享欄，
///       且含 NSPersistentCloudKitContainer 的 ANSCK* 鏡射 metadata 表）——覆蓋
///       真正會出事的輕量遷移路徑（就地換欄、舊列保留）。
/// 3. 刪家庭不 cascade 到旅行（不同 store），刪除路徑要手動
///    TravelStore.deleteAllTravelData（旅行→地點→照片＋孤兒）。
/// 4. Travel.store 損毀：檔案模式開不起來，App 工廠最後一道 fallback（Travel
///    改記憶體模式）開得起來、家庭資料完好。
///
/// 全部走磁碟上的暫存檔（不是 in-memory）——split 與升級都是檔案層級的行為。
/// 這裡只以 cloudKitDatabase .none 開舊 store。.automatic 的升級另外在 iPhone 17
/// 模擬器以 1.15 build 種資料後覆蓋安裝 1.16 build＋`-forceCloudKitOnSimulator`
/// 驗過一次：NSPersistentCloudKitContainer 初始化＋就地遷移正常、無 init error；
/// 但模擬器沒有 iCloud 帳號，鏡射**匯入**遇到私有庫既有 CD_TravelTrip 紀錄的行為
/// 仍零證據，留給 1.15→1.16 升級實機腳本（TRAVEL_SHARE_1.16_SPEC 五）。
@MainActor
final class TravelStoreSplitTests: XCTestCase {

    /// setUpWithError／tearDownWithError 是 nonisolated 的 XCTest override，
    /// 與 @MainActor 的測試本體不會同時跑；nonisolated(unsafe) 讓 Swift 6 嚴格
    /// 併發不誤報（每個測試各自一個暫存目錄）。
    nonisolated(unsafe) private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TravelStoreSplitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private var primaryURL: URL { tempDir.appendingPathComponent("KidHabitTracker.store") }
    private var travelURL: URL { tempDir.appendingPathComponent("Travel.store") }

    /// 正式版圖：主 store（13 個 model）＋ Travel store（3 個 model）。
    private func makeSplitContainer() throws -> ModelContainer {
        try ModelStoreLayout.makeContainer(
            primary: ModelStoreLayout.primaryConfiguration(url: primaryURL),
            travel: ModelStoreLayout.travelConfiguration(url: travelURL)
        )
    }

    /// 「1.15 版圖」的合成版：16 個 model 全部塞在主 store 一個檔（旅行資料表也在
    /// 裡面）。注意這用的是**新版** schema（TravelTrip 已是 familyId、Family 已有
    /// 4 個共享欄），entity 版本 hash 與 1.16 相同，所以只驗到 configuration 成員
    /// 變動這一層，不會觸發輕量遷移；真正的 1.15 schema 見 fixture 題 2b。
    /// configuration 名稱刻意不用 "KidHabitTracker"：SwiftData 在同一個 process
    /// 內以名稱快取 managed object model 的 configuration（entity 集合），前面的
    /// 測試已把 "KidHabitTracker" 綁成 13 個 entity，這裡再用同名塞 16 個會炸
    /// 「Can't assign an object to a store that does not contain the object's
    /// entity」。檔案內容（16 張表＋metadata）與名稱無關，升級情境不受影響。
    private func makeLegacySingleStoreContainer() throws -> ModelContainer {
        let legacy = ModelConfiguration(
            "LegacySingleStore",
            schema: ModelStoreLayout.fullSchema(),
            url: primaryURL,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: ModelStoreLayout.fullSchema(), configurations: [legacy])
    }

    private func day(_ year: Int, _ month: Int, _ dayOfMonth: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: dayOfMonth))!
    }

    /// 家庭＋兩個小孩＋一趟旅行（一個地點、兩張照片），存檔後回傳 family id 與 trip id。
    @discardableResult
    private func seed(in context: ModelContext, tripTitle: String = "沖繩親子遊") throws -> (familyId: UUID, tripId: UUID) {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let jie = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "face.smiling")
        let pei = UserProfile(family: family, name: "沛沛", role: .child, avatarName: "star.circle.fill")
        context.insert(jie)
        context.insert(pei)
        let trip = TravelTrip(
            familyId: family.id, title: tripTitle,
            startDate: day(2025, 7, 20), endDate: day(2025, 7, 24),
            participantIds: [jie.id, pei.id]
        )
        context.insert(trip)
        let place = TravelPlace(
            trip: trip, name: "美麗海水族館", countryCode: "JP",
            adminArea: "沖繩縣", locality: "本部町",
            latitude: 26.694, longitude: 127.878,
            visitedAt: day(2025, 7, 21), geocodeStatus: .done
        )
        context.insert(place)
        for k in 0..<2 {
            context.insert(TravelPhoto(
                place: place, imageData: Data([0xFF, 0xD8, UInt8(k)]),
                takenAt: day(2025, 7, 21), latitude: 26.694, longitude: 127.878, sortOrder: k
            ))
        }
        try context.save()
        return (family.id, trip.id)
    }

    // MARK: SQLite 直讀（不經 SwiftData，確認資料真的落在哪個檔）

    private struct SQLiteReadError: Error, CustomStringConvertible {
        let stage: String
        let code: Int32
        let file: String
        var description: String { "SQLite \(stage) 失敗 code=\(code)：\(file)" }
    }

    /// 執行單欄查詢、回傳每列第一欄的字串。Core Data 的連線可能還在關閉／
    /// checkpoint（WAL 上鎖），所以 open 與 prepare 遇到 BUSY／LOCKED 都會短暫
    /// 重試，並設 busy timeout——這是測試輔助的穩定性，不是被測邏輯。
    private func firstColumn(_ sql: String, in url: URL) throws -> [String] {
        var db: OpaquePointer?
        var openCode: Int32 = SQLITE_OK
        for _ in 0..<40 {
            openCode = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
            if openCode == SQLITE_OK, db != nil { break }
            if db != nil { sqlite3_close(db); db = nil }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard openCode == SQLITE_OK, let db else {
            throw SQLiteReadError(stage: "open", code: openCode, file: url.lastPathComponent)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 3_000)

        var stmt: OpaquePointer?
        var prepareCode: Int32 = SQLITE_OK
        for _ in 0..<40 {
            prepareCode = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
            if prepareCode == SQLITE_OK { break }
            if stmt != nil { sqlite3_finalize(stmt); stmt = nil }
            guard prepareCode == SQLITE_BUSY || prepareCode == SQLITE_LOCKED else { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard prepareCode == SQLITE_OK, let stmt else {
            throw SQLiteReadError(stage: "prepare(\(sql))", code: prepareCode, file: url.lastPathComponent)
        }
        defer { sqlite3_finalize(stmt) }

        var values: [String] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                if let cString = sqlite3_column_text(stmt, 0) {
                    values.append(String(cString: cString))
                }
                continue
            }
            guard step == SQLITE_DONE else {
                throw SQLiteReadError(stage: "step(\(sql))", code: step, file: url.lastPathComponent)
            }
            break
        }
        return values
    }

    /// 資料表名稱集合。
    private func tableNames(in url: URL) throws -> Set<String> {
        Set(try firstColumn("SELECT name FROM sqlite_master WHERE type = 'table'", in: url))
    }

    /// 資料表列數（表不存在回 nil）。
    private func rowCount(_ table: String, in url: URL) throws -> Int? {
        guard try tableNames(in: url).contains(table) else { return nil }
        return try firstColumn("SELECT count(*) FROM \(table)", in: url).first.flatMap(Int.init)
    }

    /// 資料表欄位名稱集合。
    private func columnNames(_ table: String, in url: URL) throws -> Set<String> {
        Set(try firstColumn("SELECT name FROM pragma_table_info('\(table)')", in: url))
    }

    private static let travelTables: Set<String> = ["ZTRAVELTRIP", "ZTRAVELPLACE", "ZTRAVELPHOTO"]

    /// 1.15.0 (2) build（commit aeb5f5f）在 iPhone 17 模擬器以
    /// `-screenshotMode -screenshotRole=parent -screenshotTab=travel -forceCloudKitOnSimulator`
    /// 種完 demo 資料後 checkpoint 的 KidHabitTracker.store（project.yml 以
    /// buildPhase: resources 複製進測試 bundle）。內容：1 個家庭「我的家庭」、3 個
    /// profile、4 趟旅行／8 個地點／11 張照片；ZTRAVELTRIP 是 1.15 schema（有
    /// ZFAMILY 關係欄、沒有 ZFAMILYID）、ZFAMILY 沒有 4 個共享欄；因為是以
    /// .automatic 建的，含 18 張 ANSCK* 鏡射 metadata 表——與 TestFlight 實機主 store
    /// 同一種版圖（只差鏡射沒真的跑過，所以 ANSCKRECORDMETADATA 是空的）。
    private static let legacyFixtureName = "KidHabitTracker-1.15"
    private static let legacyFixtureCounts = (families: 1, profiles: 3, trips: 4, places: 8, photos: 11)

    private func copyLegacyFixtureToPrimaryURL() throws {
        let bundle = Bundle(for: TravelStoreSplitTests.self)
        let source = try XCTUnwrap(
            bundle.url(forResource: Self.legacyFixtureName, withExtension: "store"),
            "測試 bundle 缺 \(Self.legacyFixtureName).store——project.yml 的 Fixtures resources 沒進來"
        )
        try FileManager.default.copyItem(at: source, to: primaryURL)
    }

    // MARK: 1. 雙 configuration 容器：開得起來、資料落在正確的檔

    func testSplitContainerOpensAndRoutesTravelModelsToTravelStore() throws {
        let container = try makeSplitContainer()
        let context = container.mainContext
        let ids = try seed(in: context)

        // mainContext 橫跨兩個 store：家庭與旅行都讀得到，familyId 值拷貝正確
        XCTAssertEqual(try context.fetch(FetchDescriptor<Family>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<UserProfile>()).count, 2)
        let trips = try context.fetch(FetchDescriptor<TravelTrip>())
        XCTAssertEqual(trips.count, 1)
        XCTAssertEqual(trips.first?.familyId, ids.familyId)
        XCTAssertEqual(trips.first?.placeCount, 1)
        XCTAssertEqual(trips.first?.photoCount, 2)
        XCTAssertEqual(trips.first?.sortedPlaces.first?.photos?.count, 2)

        // 兩個檔都存在
        XCTAssertTrue(FileManager.default.fileExists(atPath: primaryURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: travelURL.path))

        // 注意：Core Data 會在每個 SQLite 檔建出容器 schema 全部 entity 的資料表
        // （模擬器實測兩個檔都有 16 張表），configuration 只決定「資料列」寫進哪個
        // 檔。所以這裡驗的是列數：家庭列只在主 store、旅行列只在 Travel store。
        let travelTables = try tableNames(in: travelURL)
        XCTAssertTrue(Self.travelTables.isSubset(of: travelTables), "Travel store 缺表：\(Self.travelTables.subtracting(travelTables))")
        XCTAssertEqual(try rowCount("ZTRAVELTRIP", in: travelURL), 1)
        XCTAssertEqual(try rowCount("ZTRAVELPLACE", in: travelURL), 1)
        XCTAssertEqual(try rowCount("ZTRAVELPHOTO", in: travelURL), 2)
        XCTAssertEqual(try rowCount("ZFAMILY", in: travelURL) ?? 0, 0, "家庭列不該進 Travel store")
        XCTAssertEqual(try rowCount("ZUSERPROFILE", in: travelURL) ?? 0, 0)

        XCTAssertEqual(try rowCount("ZFAMILY", in: primaryURL), 1)
        XCTAssertEqual(try rowCount("ZUSERPROFILE", in: primaryURL), 2)
        for table in Self.travelTables {
            XCTAssertEqual(try rowCount(table, in: primaryURL) ?? 0, 0, "旅行列不該進主 store：\(table)")
        }
    }

    func testSplitContainerReopensBothStoresWithDataIntact() throws {
        var ids: (familyId: UUID, tripId: UUID)?
        try autoreleasepool {
            let container = try makeSplitContainer()
            ids = try seed(in: container.mainContext)
        }
        let expected = try XCTUnwrap(ids)

        // 第二次開同兩個檔（app 重啟）：兩邊資料都還在
        let container = try makeSplitContainer()
        let context = container.mainContext
        let families = try context.fetch(FetchDescriptor<Family>())
        XCTAssertEqual(families.map(\.id), [expected.familyId])
        let trips = try context.fetch(FetchDescriptor<TravelTrip>())
        XCTAssertEqual(trips.map(\.id), [expected.tripId])
        XCTAssertEqual(trips.first?.familyId, expected.familyId)
        XCTAssertEqual(trips.first?.photoCount, 2)
    }

    // MARK: 2a. 單一 store 殘留旅行表（新版 schema 合成）→ 新雙 configuration 開啟不炸

    func testLegacySingleStoreWithTravelRowsOpensUnderSplitLayout() throws {
        // 先用「1.15 版圖」（單一 store，但 schema 是新版）把家庭＋旅行全部寫進主
        // store 一個檔——只驗 configuration 成員變動；真 1.15 schema 見 2b。
        var legacyIds: (familyId: UUID, tripId: UUID)?
        try autoreleasepool {
            let legacy = try makeLegacySingleStoreContainer()
            legacyIds = try seed(in: legacy.mainContext, tripTitle: "舊版旅行")
        }
        let expected = try XCTUnwrap(legacyIds)
        // fixture 確認：主 store 檔真的有旅行表與列（不然這題沒在測東西）
        XCTAssertEqual(try rowCount("ZTRAVELTRIP", in: primaryURL), 1)
        XCTAssertEqual(try rowCount("ZTRAVELPHOTO", in: primaryURL), 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: travelURL.path))

        // 用新版圖開同一個主 store 檔＋全新的 Travel store 檔：不能 throw
        let container: ModelContainer
        do {
            container = try makeSplitContainer()
        } catch {
            XCTFail("舊 1.15 store 用雙 configuration 開啟失敗：\(String(reflecting: error))")
            return
        }
        let context = container.mainContext

        // 家庭資料完好
        let families = try context.fetch(FetchDescriptor<Family>())
        XCTAssertEqual(families.map(\.id), [expected.familyId])
        XCTAssertEqual(families.first?.name, "測試家庭")
        XCTAssertEqual(try context.fetch(FetchDescriptor<UserProfile>()).count, 2)

        // PR1 不搬遷：Travel store 從零開始（舊旅行不會出現在 @Query）
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: travelURL.path))

        // 升級後照常寫入新旅行，落在 Travel store
        let trip = TravelTrip(familyId: expected.familyId, title: "升級後的旅行", startDate: day(2026, 9, 13))
        context.insert(trip)
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).map(\.title), ["升級後的旅行"])
        XCTAssertEqual(try rowCount("ZTRAVELTRIP", in: travelURL), 1)
        XCTAssertEqual(try rowCount("ZFAMILY", in: primaryURL), 1)
        // 主 store 裡的舊旅行列原封不動——沒有被新旅行覆蓋，也沒有被遷移吃掉。
        // 這是 PR1「不搬、不刪」的現況而不是設計：app 看不到它、「刪除所有資料」
        // 也刪不到它（TravelStore.deleteAllTravelData 只路由到 Travel store），
        // 搬遷 PR 的待辦是複製到 Travel store 後把主 store 舊列（含照片 blob）清掉。
        XCTAssertEqual(try rowCount("ZTRAVELTRIP", in: primaryURL), 1)
        XCTAssertEqual(try rowCount("ZTRAVELPHOTO", in: primaryURL), 2)
    }

    // MARK: 2b. 真正的 1.15 store fixture → 就地輕量遷移、舊列保留、家庭完好

    func testReal115StoreFixtureMigratesInPlaceUnderSplitLayout() throws {
        try copyLegacyFixtureToPrimaryURL()
        let expected = Self.legacyFixtureCounts

        // fixture 自我檢查：真的是 1.15 的 schema＋鏡射表＋旅行列（不然這題沒在測東西）
        XCTAssertEqual(try rowCount("ZFAMILY", in: primaryURL), expected.families)
        XCTAssertEqual(try rowCount("ZTRAVELTRIP", in: primaryURL), expected.trips)
        XCTAssertEqual(try rowCount("ZTRAVELPLACE", in: primaryURL), expected.places)
        XCTAssertEqual(try rowCount("ZTRAVELPHOTO", in: primaryURL), expected.photos)
        let tripColumnsBefore = try columnNames("ZTRAVELTRIP", in: primaryURL)
        XCTAssertTrue(tripColumnsBefore.contains("ZFAMILY"), "fixture 的 TravelTrip 應是 1.15 的 family 關係")
        XCTAssertFalse(tripColumnsBefore.contains("ZFAMILYID"))
        let familyColumnsBefore = try columnNames("ZFAMILY", in: primaryURL)
        XCTAssertFalse(familyColumnsBefore.contains("ZTRAVELSHAREURL"))
        XCTAssertTrue(try tableNames(in: primaryURL).contains("ANSCKRECORDMETADATA"), "fixture 應含 NSPersistentCloudKitContainer 的鏡射 metadata 表")
        XCTAssertFalse(FileManager.default.fileExists(atPath: travelURL.path))

        // 用 1.16 版圖開同一個檔：不能 throw（輕量遷移在這裡發生）
        let container: ModelContainer
        do {
            container = try makeSplitContainer()
        } catch {
            XCTFail("真實 1.15 store 用雙 configuration 開啟失敗：\(String(reflecting: error))")
            return
        }
        let context = container.mainContext

        // 家庭資料完好，新欄位讀出來是 nil
        let families = try context.fetch(FetchDescriptor<Family>())
        XCTAssertEqual(families.count, expected.families)
        XCTAssertEqual(families.first?.name, "我的家庭")
        XCTAssertNil(families.first?.travelShareURL)
        XCTAssertNil(families.first?.travelShareUpdatedAt)
        XCTAssertNil(families.first?.travelShareGeneration)
        XCTAssertNil(families.first?.travelOwnerRecordName)
        XCTAssertEqual(try context.fetch(FetchDescriptor<UserProfile>()).count, expected.profiles)
        XCTAssertEqual(families.first?.profiles?.count, expected.profiles)

        // PR1 不搬遷：舊旅行對 SwiftData 不可見，Travel store 從零開始
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: travelURL.path))

        // 主 store 被就地輕量遷移：TravelTrip 換欄（ZFAMILY → ZFAMILYID）、Family 加
        // 4 欄，舊旅行列與照片列全部保留（搬遷 PR 之前它們就留在這裡）
        let tripColumnsAfter = try columnNames("ZTRAVELTRIP", in: primaryURL)
        XCTAssertTrue(tripColumnsAfter.contains("ZFAMILYID"), "TravelTrip 應遷移出 familyId 欄")
        XCTAssertFalse(tripColumnsAfter.contains("ZFAMILY"), "TravelTrip 的 family 關係欄應被移除")
        let familyColumnsAfter = try columnNames("ZFAMILY", in: primaryURL)
        for column in ["ZTRAVELSHAREURL", "ZTRAVELSHAREUPDATEDAT", "ZTRAVELSHAREGENERATION", "ZTRAVELOWNERRECORDNAME"] {
            XCTAssertTrue(familyColumnsAfter.contains(column), "Family 缺欄位 \(column)")
        }
        XCTAssertEqual(try rowCount("ZTRAVELTRIP", in: primaryURL), expected.trips)
        XCTAssertEqual(try rowCount("ZTRAVELPLACE", in: primaryURL), expected.places)
        XCTAssertEqual(try rowCount("ZTRAVELPHOTO", in: primaryURL), expected.photos)
        XCTAssertTrue(try tableNames(in: primaryURL).contains("ANSCKRECORDMETADATA"), "鏡射 metadata 表不該被遷移吃掉")

        // 升級後照常寫入：新旅行落在 Travel store，Family 的新欄位寫得進主 store
        let family = try XCTUnwrap(families.first)
        context.insert(TravelTrip(familyId: family.id, title: "升級後的旅行", startDate: day(2026, 9, 18)))
        family.travelShareGeneration = 1
        family.travelShareURL = "https://www.icloud.com/share/UPGRADED"
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).map(\.title), ["升級後的旅行"])
        XCTAssertEqual(try rowCount("ZTRAVELTRIP", in: travelURL), 1)
        XCTAssertEqual(try rowCount("ZTRAVELTRIP", in: primaryURL), expected.trips)
        XCTAssertEqual(try firstColumn("SELECT ZTRAVELSHAREGENERATION FROM ZFAMILY", in: primaryURL), ["1"])
    }

    // MARK: 3. 刪家庭不 cascade → 手動清除旅行

    func testDeletingFamilyKeepsTripsUntilExplicitTravelWipe() throws {
        let container = try makeSplitContainer()
        let context = container.mainContext
        try seed(in: context)
        // 再放一個孤兒地點與一張孤兒照片（模擬半途失敗留下的殘骸）
        context.insert(TravelPlace(trip: nil, name: "孤兒地點"))
        context.insert(TravelPhoto(place: nil, imageData: Data([0x00])))
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 3)

        // 刪家庭（cascade 到 profiles 等主 store 的東西），旅行原封不動
        for family in try context.fetch(FetchDescriptor<Family>()) { context.delete(family) }
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<Family>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<UserProfile>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 3)

        // 刪除路徑要自己清 Travel store：旅行→地點→照片，孤兒一起掃掉
        try TravelStore.deleteAllTravelData(in: context)
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 0)
        XCTAssertEqual(try rowCount("ZTRAVELTRIP", in: travelURL), 0)
        XCTAssertEqual(try rowCount("ZTRAVELPLACE", in: travelURL), 0)
        XCTAssertEqual(try rowCount("ZTRAVELPHOTO", in: travelURL), 0)

        // 冪等：空的 Travel store 再清一次不 throw
        XCTAssertNoThrow(try TravelStore.deleteAllTravelData(in: context))
        XCTAssertNoThrow(try context.save())
    }

    // MARK: 4. Travel.store 損毀 → 檔案模式開不起來、記憶體模式的 fallback 開得起來

    func testCorruptTravelStoreFailsButInMemoryTravelFallbackOpens() throws {
        // 先正常種一次（主 store 有家庭、Travel store 有旅行），再把 Travel.store 換成垃圾
        try autoreleasepool {
            let container = try makeSplitContainer()
            try seed(in: container.mainContext)
        }
        try Data("這不是 SQLite 檔".utf8).write(to: travelURL)
        for sidecar in ["Travel.store-wal", "Travel.store-shm"] {
            try? FileManager.default.removeItem(at: tempDir.appendingPathComponent(sidecar))
        }

        // 檔案模式（App 工廠的第二次嘗試）：應該 throw，而不是默默把檔案重建
        XCTAssertThrowsError(try makeSplitContainer())
        XCTAssertEqual(try Data(contentsOf: travelURL), Data("這不是 SQLite 檔".utf8), "開啟失敗不該動到使用者的檔案")

        // App 工廠第三次嘗試：Travel 改記憶體模式 → 家庭資料照常開、旅行為空
        let container = try ModelStoreLayout.makeContainer(
            primary: ModelStoreLayout.primaryConfiguration(url: primaryURL),
            travel: ModelStoreLayout.travelInMemoryConfiguration()
        )
        let context = container.mainContext
        XCTAssertEqual(try context.fetch(FetchDescriptor<Family>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<UserProfile>()).count, 2)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 0)

        // 記憶體模式本次啟動照常可寫（不落盤）
        context.insert(TravelTrip(familyId: nil, title: "記憶體旅行", startDate: day(2026, 9, 18)))
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).map(\.title), ["記憶體旅行"])
        XCTAssertEqual(try Data(contentsOf: travelURL), Data("這不是 SQLite 檔".utf8))
    }
}
