import Foundation
import SwiftData
import SQLite3

// MARK: - 1.15 → 1.16：主 store 殘留的旅行列搬進 Travel.store（搬遷 PR）
//
// 背景：1.16 PR1 把 TravelTrip／TravelPlace／TravelPhoto 搬到獨立的 Travel.store
// （ModelStoreLayout）。從 1.15 升級的裝置（目前只有 Austin 的 TestFlight iPhone）在
// 主 store KidHabitTracker.store 裡仍留著 1.15 寫入的旅行三表列（含 externalStorage
// 的照片 blob）：正式容器的 FetchDescriptor 只路由到 Travel.store，這些列對 app 不可
// 見，「刪除所有資料」也刪不到（隱私承諾退步）。App Store 使用者從沒有過 1.15，主
// store 的三張表永遠是空的。
//
// ┌ App 啟動 ──────────────────────────────────────────────────────────────────┐
// │ ① 偵測（KidHabitTrackerApp 容器工廠、主執行緒）                              │
// │    sqlite SELECT：三表有列？記一個 Bool。**只有這一步在啟動路徑上**——不開容器、│
// │    不讀 bytes、不留任何跨 process 生命期的狀態（背景推播啟動也會跑工廠，見下）。│
// │ ② 正式容器建立（主 store 13 model ＋ Travel.store 3 model；工廠原本的流程）    │
// │ ③ run（ContentView.onAppear 的背景 Task、引擎 configure 之前）                │
// │    a. 守門：Travel.store 必須真的落在磁碟上（不是工廠 Fallback 2 的記憶體模式）│
// │    b. 讀 metadata（trip id）→ 扣掉 ledger ＋ Travel.store 既有 id             │
// │    c. **逐趟**讀 bytes → 逐趟插進 Travel.store → 逐趟 save → 逐趟記 ledger    │
// │    d. 驗證剛寫入的旅行真的在磁碟上 → 再開暫時容器刪主 store 三表列 → 清 ledger │
// └────────────────────────────────────────────────────────────────────────────┘
//
// 為什麼讀取不在啟動路徑上（反駁式審查 must 2）：project.yml 的
// `UIBackgroundModes: remote-notification`（NSPersistentCloudKitContainer 靜音推播）
// 讓任何背景喚醒都會啟動 process、跑容器工廠，但沒有 scene → ContentView.onAppear
// 不觸發 → 搬遷永遠完成不了。工廠裡若把整批照片 bytes 讀進記憶體，那批 bytes 會掛著
// 整個 process 生命期，而背景 app 的 jetsam 額度遠比前景低；每次靜音推播還重做一次
// 全量讀取，搬遷卻一步都沒往前。所以啟動路徑只留一次 sqlite SELECT，讀取與刪除同生
// 共死地放在 ③。
//
// 為什麼分批（should 3）：stage 舊寫法把每張照片 bytes 讀進 DTO、再整批插進同一個
// context 只 save 一次，尖峰約 2× 總照片位元組（照片 1600px／JPEG 0.7，300 張就是
// 360 MB），撞啟動 watchdog（0x8badf00d）與 jetsam。現在一次只握一趟旅行的 bytes，
// 而且「已經全部搬過、只剩刪除」那條路一個 byte 都不讀。
//
// 為什麼要守門記憶體模式（must 1）：工廠的 Fallback 2（Travel.store 損毀／磁碟滿／
// 權限）會改用 `ModelStoreLayout.travelInMemoryConfiguration()`，容器照樣交給
// ContentView。此時 insert 一定成功（記憶體），若照樣刪掉主 store 舊列，app 一關
// 記憶體 store 就消失，1.15 的旅行與照片**永久沒有復原路徑**——而第一次開 1.16 正是
// Travel.store 從無到有被建立的時刻，磁碟快滿的手機最容易踩。所以 run 開頭直接擋，
// 連插都不插；刪除前再用 sqlite 數一次磁碟上的旅行列確認寫入真的落盤。
//
// 刪舊列的時機——設計 A（同一次啟動、正式容器開著時再開暫時容器刪）而不是 B（記旗標、
// 下次啟動才刪）：使用者第一次開 1.16 就看到舊旅行、主 store 也在同一次啟動清乾淨，
// 「刪除所有資料」的承諾不用再等一次啟動。SQLite WAL 允許同一個檔多條連線（兩個
// NSPersistentStoreCoordinator 同 process 各自一條，等同 app 與 extension 共用 store
// 的常規）；LegacyTravelMigrationTests 實測正式容器在暫時容器刪／讀的同時照常
// fetch／save／重開。刪除失敗不丟出、只記錄：舊列留著，下次啟動 ① 會再偵測到，走
// 「只刪不再插」——A 自然退化成 B。
//
// 刪除失敗不再只印到 Xcode console（should 4）：錯誤寫進 `cleanupErrorKey`，設定頁的
// 同步診斷卡顯示並提供「重試清理」；連續失敗 `maxCleanupAttempts` 次後停止自動重試
// （每次啟動都重跑一次讀取＋刪除沒有意義），改由那顆按鈕手動觸發。
//
// crash-safe 順序（任一時點 crash 重啟都不遺失照片、不重複插入）：
// * c 之前 crash：Travel.store 沒動、主 store 舊列還在 → 下次啟動從頭再跑。
// * c 中途 crash：已 save 的旅行在 Travel.store、也已記進 ledger；下次啟動重算
//   pending 時它們被扣掉，只補沒搬完的那幾趟（比舊寫法更好：中斷只損失當趟未完成的
//   transaction）。
// * d 之前 crash：Travel.store 已有這批旅行 → 下次啟動以 TravelTrip.id ＋ ledger 去重
//   → 全部略過 → 只刪主 store 舊列，一個 byte 都不讀。
// * ledger 補的是「刪除失敗但 app 沒 crash」的窗口：使用者這時在 app 裡刪掉某趟
//   旅行、下次啟動重跑時，該旅行已不在 Travel.store，只靠去重會把它復活；ledger 記
//   得它搬過，照樣略過。刪除成功後 ledger 清掉。
// * 每一步的 save 都是單一 store 的 SQLite transaction（c 只寫 Travel.store、d 只寫
//   主 store）：不會出現半趟旅行。
//
// 沒搬的東西（明講）：主 store 裡沒有旅行的孤兒地點／沒有地點的孤兒照片對 1.15 的
// UI 本來就不可見（旅行→地點→照片導航），d 一併刪掉不複製。主 store 的 ANSCK*
// 鏡射 metadata 可能留下指向已刪列的孤兒列——接受並記錄：1.15 的 CD_TravelTrip／
// Place／Photo 從未部署到 Production、也不在 1.16 鏡射的 configuration 裡，沒有雲端
// 記錄要跟著刪（TRAVEL_SHARE_1.16_SPEC 五「1.15 → 1.16 升級腳本」第 2 步實機核對）。
//
// 截圖模式、單元測試、`-initializeCloudKitSchema` 鉤子都不跑（isEnabledForThisProcess）。

// MARK: - Sendable DTO（暫時容器 → 正式容器之間只傳值型別）

struct LegacyTravelPhoto: Sendable, Equatable {
    var id: UUID
    var imageData: Data?
    var takenAt: Date?
    var latitude: Double?
    var longitude: Double?
    var sortOrder: Int
    var createdAt: Date
    var updatedAt: Date
    /// 1.15 沒有這個欄位（輕量遷移補 nil）；寫入 Travel.store 時有 bytes 的照片以
    /// createdAt 補上，讓引擎與縮圖不會把它當「還沒下載」。
    var imageFetchedAt: Date?
}

struct LegacyTravelPlace: Sendable, Equatable {
    var id: UUID
    var name: String
    var countryCode: String
    var adminArea: String
    var locality: String
    var latitude: Double
    var longitude: Double
    var hasCoordinate: Bool
    var visitedAt: Date
    var sortOrder: Int
    var geocodeStatusRaw: String
    var firstTags: String
    var quote: String
    var createdAt: Date
    var updatedAt: Date
    var photos: [LegacyTravelPhoto]
}

struct LegacyTravelTrip: Sendable, Equatable {
    var id: UUID
    /// 輕量遷移後一律 nil（1.15 的 family 關係欄被拿掉）；寫入時補本機 Family.id。
    var familyId: UUID?
    var title: String
    var startDate: Date
    var endDate: Date
    var note: String
    var participantIds: String
    var coverPhotoId: UUID?
    var createdAt: Date
    var updatedAt: Date
    var places: [LegacyTravelPlace]

    var photoCount: Int { places.reduce(0) { $0 + $1.photos.count } }
}

extension LegacyTravelPhoto {
    init(_ photo: TravelPhoto) {
        id = photo.id
        imageData = photo.imageData
        takenAt = photo.takenAt
        latitude = photo.latitude
        longitude = photo.longitude
        sortOrder = photo.sortOrder
        createdAt = photo.createdAt
        updatedAt = photo.updatedAt
        imageFetchedAt = photo.imageFetchedAt
    }
}

extension LegacyTravelPlace {
    init(_ place: TravelPlace) {
        id = place.id
        name = place.name
        countryCode = place.countryCode
        adminArea = place.adminArea
        locality = place.locality
        latitude = place.latitude
        longitude = place.longitude
        hasCoordinate = place.hasCoordinate
        visitedAt = place.visitedAt
        sortOrder = place.sortOrder
        geocodeStatusRaw = place.geocodeStatusRaw
        firstTags = place.firstTags
        quote = place.quote
        createdAt = place.createdAt
        updatedAt = place.updatedAt
        photos = place.sortedPhotos.map(LegacyTravelPhoto.init)
    }
}

extension LegacyTravelTrip {
    init(_ trip: TravelTrip) {
        id = trip.id
        familyId = trip.familyId
        title = trip.title
        startDate = trip.startDate
        endDate = trip.endDate
        note = trip.note
        participantIds = trip.participantIds
        coverPhotoId = trip.coverPhotoId
        createdAt = trip.createdAt
        updatedAt = trip.updatedAt
        places = trip.sortedPlaces.map(LegacyTravelPlace.init)
    }
}

// MARK: - 搬遷本體

enum LegacyTravelMigration {

    /// 暫時容器的 configuration 名稱。**不能**用 "KidHabitTracker"／"Travel"：SwiftData
    /// 在同一個 process 內以名稱快取 configuration 的 entity 集合，正式容器把
    /// "KidHabitTracker" 綁成 13 個 entity 之後，同名再塞 16 個會炸「Can't assign an
    /// object to a store that does not contain the object's entity」。
    static let sourceConfigurationName = "LegacyTravelMigrationSource"

    /// ledger（UserDefaults）的 key：已寫進 Travel.store、但主 store 舊列還沒刪成功的
    /// trip id 清單（uuidString）。刪成功後移除。
    static let ledgerKey = "LegacyTravelMigrationInsertedTripIDs"

    /// 主 store 舊列刪不掉時的錯誤訊息（設定頁同步診斷卡顯示＋「重試清理」按鈕）。
    /// 實機 TestFlight 沒接 Xcode，只 print 等於沒回報。
    static let cleanupErrorKey = "LegacyTravelMigrationCleanupError"

    /// 刪除連續失敗次數。達到 `maxCleanupAttempts` 後停止自動重試（同一個原因——磁碟
    /// 滿／權限／檔案損毀——每次啟動重試多半仍失敗，卻要付一次讀取成本），改由設定頁
    /// 的按鈕手動觸發。
    static let cleanupFailureCountKey = "LegacyTravelMigrationCleanupFailureCount"
    static let maxCleanupAttempts = 5

    /// 主 store 三張旅行表（偵測與刪除都只看這三張）。
    static let legacyTables = ["ZTRAVELTRIP", "ZTRAVELPLACE", "ZTRAVELPHOTO"]

    struct Counts: Sendable, Equatable {
        var trips = 0
        var places = 0
        var photos = 0
    }

    /// 守門擋下的原因——**什麼都沒動**（沒插、沒刪、沒記 ledger）。
    enum Blocker: String, Sendable, Equatable {
        /// 容器裡沒有名為 `ModelStoreLayout.travelStoreName` 的 configuration（版圖被
        /// 改過？）。
        case travelStoreMissing
        /// Travel.store 退到記憶體模式（工廠 Fallback 2）：插進去的東西關 app 就沒了，
        /// 絕不能刪主 store 舊列。
        case travelStoreInMemory
        /// 容器裡找不到主 store 的 configuration。
        case primaryStoreMissing
        /// 刪除已連續失敗 `maxCleanupAttempts` 次：停止自動重試，等設定頁手動觸發。
        case cleanupRetriesExhausted
    }

    enum Outcome: Sendable, Equatable {
        /// 主 store 沒有殘留列——**App Store 使用者與搬遷完成後的常態**。
        case nothingToMigrate
        /// 守門擋下，什麼都沒動。
        case blocked(Blocker)
        /// 真的跑了（可能只刪不插）。
        case migrated
    }

    struct Summary: Sendable, Equatable {
        var outcome: Outcome = .nothingToMigrate
        /// 這次真的插進 Travel.store 的筆數。
        var inserted = Counts()
        /// 因 Travel.store 已有同 id、或 ledger 記得搬過而略過的旅行數。
        var skippedTrips = 0
        /// 這次真的把照片 bytes 讀進記憶體的旅行數（分批：同一時間只握一趟）。
        /// 「只刪不再插」那條路是 0——一個 byte 都不讀。
        var readTrips = 0
        /// 主 store 刪掉的列數；nil＝這次沒刪（呼叫端要求不刪、或刪除失敗）。
        var deleted: Counts?
        /// 刪除失敗的原因（不丟出：下次啟動會再偵測到舊列、只刪不再插）。
        var deleteError: String?
        /// 刪除連續失敗次數（成功後歸零）。
        var cleanupFailures = 0
    }

    /// 插入已 save，但磁碟上的 Travel.store 沒有對應的旅行列——寧可不刪主 store 舊列。
    struct InsertsDidNotLand: LocalizedError {
        let expected: Int
        let found: Int
        var errorDescription: String? {
            "Travel.store 磁碟上只有 \(found) 趟旅行，少於剛寫入的 \(expected) 趟；不刪主 store 舊列"
        }
    }

    /// App 啟動要不要跑：截圖模式（模擬器示範資料）、單元測試（測試自己用暫存檔跑
    /// 搬遷）、`-initializeCloudKitSchema` 鉤子（印完就 exit）都不跑。
    static var isEnabledForThisProcess: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-screenshotMode") || arguments.contains("-initializeCloudKitSchema") {
            return false
        }
        return !TravelShareEnvironment.isRunningUnitTests
    }

    // MARK: ① 偵測（sqlite 只跑 SELECT，不開容器）

    /// 主 store 檔存在且三張旅行表任一張有列。回 false 的四種情形：
    /// ① 表在但 0 列——**全新安裝與搬遷完成後的常態**。Core Data 用同一份 managed
    ///    object model 開每一個 store，主 store 檔照樣會建出 ZTRAVELTRIP／ZTRAVELPLACE
    ///    ／ZTRAVELPHOTO 三張空表（1.16 乾淨安裝實測），所以「沒有殘留」走的是這條，
    ///    每次啟動仍會開一條 sqlite 連線＋三次 SELECT（極低成本，但不是不開檔）。
    /// ② 表不存在——1.14 以前建的 store 直升 1.16 的**第一次**啟動，此時 Core Data 還
    ///    沒開過這個檔；開過之後就變成 ①。
    /// ③ 檔不存在。④ sqlite 開不起來（本次啟動不搬、下次再試）。
    ///
    /// 連線用 READWRITE（不帶 CREATE）但只跑 SELECT：Core Data 的 store 是 WAL 模式，
    /// -wal／-shm 不在時（乾淨關閉後常見）READONLY 連線在第一句查詢就會回
    /// SQLITE_CANTOPEN「unable to open database file」（模擬器與 sqlite3 CLI 都實測過），
    /// 讀寫連線則會自己建 sidecar——那是 Core Data 接著開檔本來就會做的事。
    static func hasLegacyRows(primaryURL: URL) -> Bool {
        withOpenStore(at: primaryURL) { db in
            for table in legacyTables {
                if stepExists(db, sql: "SELECT 1 FROM \(table) LIMIT 1", table: table) { return true }
            }
            return false
        } ?? false
    }

    /// 直接用 sqlite 數 Travel.store 的旅行列（不開容器）。回 nil＝檔不在或查不到。
    /// 只在「剛插完、要刪主 store 舊列之前」用來確認寫入真的落盤（must 1 的第二層）。
    static func diskTripCount(travelURL: URL) -> Int? {
        withOpenStore(at: travelURL) { db in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM ZTRAVELTRIP", -1, &statement, nil) == SQLITE_OK,
                  let statement else {
                if statement != nil { sqlite3_finalize(statement) }
                return nil
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return Int(sqlite3_column_int64(statement, 0))
        } ?? nil
    }

    private static func withOpenStore<T>(at url: URL, _ body: (OpaquePointer) -> T) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
        guard opened == SQLITE_OK, let db else {
            print("[LegacyTravelMigration] sqlite open failed (\(opened)) for \(url.lastPathComponent)")
            if db != nil { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2_000)
        return body(db)
    }

    private static func stepExists(_ db: OpaquePointer, sql: String, table: String) -> Bool {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else {
            if statement != nil { sqlite3_finalize(statement) }
            // 「no such table」＝這張表不存在（1.14 以前的 store），視為沒有列；
            // 其他錯誤記錄下來、同樣視為沒有列（下次啟動再試）。
            let message = String(cString: sqlite3_errmsg(db))
            if !message.contains("no such table") {
                print("[LegacyTravelMigration] sqlite prepare failed for \(table): \(message)")
            }
            return false
        }
        defer { sqlite3_finalize(statement) }
        let step = sqlite3_step(statement)
        if step == SQLITE_ROW { return true }
        if step != SQLITE_DONE {
            print("[LegacyTravelMigration] sqlite step failed for \(table): \(String(cString: sqlite3_errmsg(db)))")
        }
        return false
    }

    // MARK: 暫時容器

    /// 16 個 model、單一 configuration、cloudKit .none，直接指向主 store 檔。開啟時
    /// Core Data 就地輕量遷移 1.15 schema（TravelTrip 的 ZFAMILY → ZFAMILYID、Family
    /// 加 4 個共享欄、TravelPhoto 加 ZIMAGEFETCHEDAT）；正式容器之後再開同一個檔就
    /// 不需要遷移。**呼叫端要讓容器留在區域變數、用完離開作用域釋放**（PR1 教訓：
    /// `makeContainer().mainContext` 會讓容器立刻消失）。
    static func makeSourceContainer(url: URL) throws -> ModelContainer {
        let schema = ModelStoreLayout.fullSchema()
        let configuration = ModelConfiguration(
            sourceConfigurationName,
            schema: schema,
            url: url,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    // MARK: 讀取（metadata 與單趟 bytes 分開）

    /// 只讀 trip id（依 createdAt 排序）。TravelTrip 的照片是另外兩張表的列，這裡不會
    /// 碰到任何 imageData——是「要不要讀 bytes」的判斷依據。
    static func legacyTripIDs(in source: ModelContainer) throws -> [UUID] {
        try autoreleasepool { () throws -> [UUID] in
            let context = ModelContext(source)
            let descriptor = FetchDescriptor<TravelTrip>(sortBy: [SortDescriptor(\.createdAt)])
            return try context.fetch(descriptor).map(\.id)
        }
    }

    /// 讀**一趟**旅行（含地點與照片 bytes）成 DTO。呼叫端插完就丟，記憶體尖峰是一趟
    /// 旅行的照片，不是整批。
    static func readTrip(_ id: UUID, from source: ModelContainer) throws -> LegacyTravelTrip? {
        try autoreleasepool { () throws -> LegacyTravelTrip? in
            let context = ModelContext(source)
            var descriptor = FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == id })
            descriptor.fetchLimit = 1
            return try context.fetch(descriptor).first.map(LegacyTravelTrip.init)
        }
    }

    // MARK: 容器版圖查詢（守門用）

    static func configuration(named name: String, in container: ModelContainer) -> ModelConfiguration? {
        container.configurations.first { $0.name == name }
    }

    static func travelConfiguration(in container: ModelContainer) -> ModelConfiguration? {
        configuration(named: ModelStoreLayout.travelStoreName, in: container)
    }

    static func primaryStoreURL(in container: ModelContainer) -> URL? {
        configuration(named: ModelStoreLayout.primaryStoreName, in: container)?.url
    }

    // MARK: ③ 主流程

    /// ledger 用的 UserDefaults：App 用 standard；測試傳自己的 suite 名稱（UserDefaults
    /// 不是 Sendable，跨 actor 只傳名稱、在這裡才建）。
    static func ledger(suite: String?) -> UserDefaults {
        suite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    /// 偵測 → 守門 → 逐趟讀取＋寫入 Travel.store → 刪主 store 舊列。插入失敗丟出
    /// （已 save 的旅行留在 Travel.store 與 ledger，什麼都沒刪，下次啟動補完）；
    /// 刪除失敗不丟出、記在 `Summary.deleteError` 與 `cleanupErrorKey`。
    /// `deleteLegacyRows: false` 只給測試模擬「插入成功但刪除前 crash」。
    static func run(
        container: ModelContainer,
        primaryURL: URL,
        ledgerSuite: String? = nil,
        deleteLegacyRows shouldDelete: Bool = true
    ) async throws -> Summary {
        var summary = Summary()
        let defaults = ledger(suite: ledgerSuite)

        // must 1：Travel.store 必須是磁碟上的檔。記憶體模式（工廠 Fallback 2）連插都不插
        // ——插了會成功、接著把主 store 舊列刪掉，關 app 就永久沒了。
        guard let travel = travelConfiguration(in: container) else {
            summary.outcome = .blocked(.travelStoreMissing)
            return summary
        }
        guard !travel.isStoredInMemoryOnly else {
            summary.outcome = .blocked(.travelStoreInMemory)
            return summary
        }
        // should 4：刪除連續失敗太多次就停止自動重試，改由設定頁的「重試清理」觸發。
        let failures = defaults.integer(forKey: cleanupFailureCountKey)
        if shouldDelete, failures >= maxCleanupAttempts {
            summary.outcome = .blocked(.cleanupRetriesExhausted)
            summary.cleanupFailures = failures
            return summary
        }
        guard hasLegacyRows(primaryURL: primaryURL) else { return summary }
        summary.outcome = .migrated

        let remembered = Set((defaults.stringArray(forKey: ledgerKey) ?? []).compactMap(UUID.init(uuidString:)))
        let writer = LegacyTravelMigrationWriter(modelContainer: container)

        // 讀取階段：暫時容器只活在這個 do 區塊裡（刪除階段要重開同名 configuration）。
        do {
            let source = try makeSourceContainer(url: primaryURL)
            // should 3：先只讀 metadata。全部被 ledger／Travel.store 涵蓋時 pending 是空的，
            // 直接走「只刪不再插」的輕量路徑，一個 byte 都不讀。
            let ids = try legacyTripIDs(in: source)
            let existing = try await writer.existingTripIDs()
            let pending = ids.filter { !remembered.contains($0) && !existing.contains($0) }
            summary.skippedTrips = ids.count - pending.count

            // 已經在 Travel.store 裡的（上次啟動插進去、刪除前 crash）同樣算「搬過」：
            // 主 store 舊列刪掉之前 ledger 都要記著，使用者事後在 app 裡刪掉那趟旅行
            // 才不會被下次重跑復活。
            var rememberedNow = remembered.union(ids.filter { existing.contains($0) })
            if !rememberedNow.isEmpty {
                defaults.set(rememberedNow.map(\.uuidString).sorted(), forKey: ledgerKey)
            }
            for id in pending {
                guard let dto = try readTrip(id, from: source) else { continue }
                summary.readTrips += 1
                let inserted = try await writer.insert(dto)
                summary.inserted.trips += inserted.trips
                summary.inserted.places += inserted.places
                summary.inserted.photos += inserted.photos
                if inserted.trips == 0 { summary.skippedTrips += 1 }
                // **save 成功之後**才記 ledger：記早了而中途 crash，下次啟動會把這趟
                // 當成搬過而略過，接著把主 store 舊列刪掉＝資料永久消失。
                rememberedNow.insert(id)
                defaults.set(rememberedNow.map(\.uuidString).sorted(), forKey: ledgerKey)
            }
        }

        guard shouldDelete else { return summary }
        do {
            // must 1 第二層：剛插進去的旅行必須真的在磁碟上的 Travel.store 裡才准刪。
            if summary.inserted.trips > 0 {
                let onDisk = diskTripCount(travelURL: travel.url) ?? 0
                guard onDisk >= summary.inserted.trips else {
                    throw InsertsDidNotLand(expected: summary.inserted.trips, found: onDisk)
                }
            }
            summary.deleted = try Self.deleteLegacyRows(primaryURL: primaryURL)
            defaults.removeObject(forKey: ledgerKey)
            defaults.removeObject(forKey: cleanupErrorKey)
            defaults.removeObject(forKey: cleanupFailureCountKey)
        } catch {
            let message = String(reflecting: error)
            summary.deleteError = message
            let count = defaults.integer(forKey: cleanupFailureCountKey) + 1
            defaults.set(count, forKey: cleanupFailureCountKey)
            defaults.set(message, forKey: cleanupErrorKey)
            summary.cleanupFailures = count
        }
        return summary
    }

    /// 再開一次暫時容器（此時正式容器也開著同一個檔：SQLite WAL 多連線），把主
    /// store 的旅行、地點、照片（含孤兒）全部刪掉並 save。回傳刪前的列數。
    static func deleteLegacyRows(primaryURL: URL) throws -> Counts {
        try autoreleasepool { () throws -> Counts in
            let container = try makeSourceContainer(url: primaryURL)
            let context = ModelContext(container)
            let counts = Counts(
                trips: try context.fetchCount(FetchDescriptor<TravelTrip>()),
                places: try context.fetchCount(FetchDescriptor<TravelPlace>()),
                photos: try context.fetchCount(FetchDescriptor<TravelPhoto>())
            )
            try TravelStore.deleteAllTravelData(in: context)
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
            return counts
        }
    }

    // MARK: - App 接線（KidHabitTrackerApp ↔ ContentView）

    /// ① 啟動時偵測到主 store 有殘留列。**只有一個 Bool**——工廠不讀任何 bytes，
    /// 背景推播啟動也就不會留下整批照片在記憶體裡（must 2）。
    @MainActor private(set) static var launchDetectedLegacyRows = false

    /// 容器工廠在建正式容器之前呼叫。允許做的事只有一件：一次 sqlite SELECT。
    @MainActor
    static func noteLegacyRowsAtLaunch(primaryURL: URL) {
        launchDetectedLegacyRows = hasLegacyRows(primaryURL: primaryURL)
        if launchDetectedLegacyRows {
            print("[LegacyTravelMigration] primary store has legacy travel rows; will migrate after first scene appears")
        }
    }

    /// 取走 ① 的旗標（只取一次：ContentView.onAppear 可能不只觸發一次）。
    @MainActor
    static func consumeLaunchDetection() -> Bool {
        defer { launchDetectedLegacyRows = false }
        return launchDetectedLegacyRows
    }

    /// ContentView 首次出現時（正式容器已就緒）在背景把舊列搬進 Travel.store、刪主
    /// store 舊列。沒偵測到殘留就立刻返回。**不是 @MainActor**：讀 bytes 與寫入都要
    /// 離開主執行緒。
    static func runIfNeeded(container: ModelContainer) async {
        guard isEnabledForThisProcess else { return }
        let hasPendingRows = await MainActor.run { consumeLaunchDetection() }
        guard hasPendingRows else { return }
        guard let primaryURL = primaryStoreURL(in: container) else {
            print("[LegacyTravelMigration] primary configuration not found; skipping")
            return
        }
        do {
            let summary = try await run(container: container, primaryURL: primaryURL)
            log(summary)
        } catch {
            print("[LegacyTravelMigration] insert failed (nothing deleted, will retry next launch): \(String(reflecting: error))")
        }
    }

    /// 設定頁的「重試清理」：清掉失敗計數與錯誤訊息後立刻再跑一次（手動觸發，不受
    /// `maxCleanupAttempts` 限制）。
    @discardableResult
    static func retryCleanup(container: ModelContainer, ledgerSuite: String? = nil) async -> Summary {
        let defaults = ledger(suite: ledgerSuite)
        defaults.removeObject(forKey: cleanupFailureCountKey)
        defaults.removeObject(forKey: cleanupErrorKey)
        guard let primaryURL = primaryStoreURL(in: container) else {
            return Summary(outcome: .blocked(.primaryStoreMissing))
        }
        do {
            let summary = try await run(container: container, primaryURL: primaryURL, ledgerSuite: ledgerSuite)
            log(summary)
            return summary
        } catch {
            let message = String(reflecting: error)
            print("[LegacyTravelMigration] manual retry failed: \(message)")
            defaults.set(message, forKey: cleanupErrorKey)
            return Summary(outcome: .migrated, deleteError: message)
        }
    }

    private static func log(_ summary: Summary) {
        switch summary.outcome {
        case .nothingToMigrate:
            return
        case .blocked(let blocker):
            print("[LegacyTravelMigration] blocked (\(blocker.rawValue)); legacy rows left untouched")
        case .migrated:
            let inserted = "\(summary.inserted.trips)/\(summary.inserted.places)/\(summary.inserted.photos)"
            if let deleted = summary.deleted {
                print("[LegacyTravelMigration] inserted \(inserted) (read \(summary.readTrips) trips), skipped \(summary.skippedTrips) trips, deleted \(deleted.trips)/\(deleted.places)/\(deleted.photos) legacy rows")
            } else {
                print("[LegacyTravelMigration] inserted \(inserted) (read \(summary.readTrips) trips), skipped \(summary.skippedTrips) trips; legacy rows NOT deleted (attempt \(summary.cleanupFailures)/\(maxCleanupAttempts)): \(summary.deleteError ?? "-")")
            }
        }
    }
}

// MARK: - 背景寫入（正式容器的 Travel.store）

@ModelActor
actor LegacyTravelMigrationWriter {

    /// Travel.store 目前已有的旅行 id——與 ledger 一起決定哪幾趟要讀 bytes。
    func existingTripIDs() throws -> Set<UUID> {
        Set(try modelContext.fetch(FetchDescriptor<TravelTrip>()).map(\.id))
    }

    /// 把**一趟**旅行的 DTO 插進 Travel.store（地點／照片跟旅行同一次 save，不會只剩
    /// 半趟）。Travel.store 已有同 id 就整趟略過、回 0。id／createdAt／updatedAt 全部
    /// 沿用舊值（縮圖快取 key、共享引擎的 LWW 時鐘都靠它們）；familyId nil 時補本機
    /// Family.id。失敗 rollback 再丟出。
    func insert(_ dto: LegacyTravelTrip) throws -> LegacyTravelMigration.Counts {
        let tripId = dto.id
        var existing = FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == tripId })
        existing.fetchLimit = 1
        guard try modelContext.fetchCount(existing) == 0 else { return LegacyTravelMigration.Counts() }

        var familyDescriptor = FetchDescriptor<Family>(sortBy: [SortDescriptor(\.createdAt)])
        familyDescriptor.fetchLimit = 1
        let localFamilyId = try modelContext.fetch(familyDescriptor).first?.id

        var counts = LegacyTravelMigration.Counts()
        let trip = TravelTrip(
            familyId: dto.familyId ?? localFamilyId,
            title: dto.title,
            startDate: dto.startDate,
            endDate: dto.endDate,
            note: dto.note
        )
        trip.id = dto.id
        trip.startDate = dto.startDate
        trip.endDate = dto.endDate
        trip.participantIds = dto.participantIds
        trip.coverPhotoId = dto.coverPhotoId
        trip.createdAt = dto.createdAt
        trip.updatedAt = dto.updatedAt
        modelContext.insert(trip)
        counts.trips += 1

        for placeDTO in dto.places {
            let place = TravelPlace(
                trip: trip,
                name: placeDTO.name,
                adminArea: placeDTO.adminArea,
                locality: placeDTO.locality,
                sortOrder: placeDTO.sortOrder,
                quote: placeDTO.quote
            )
            place.id = placeDTO.id
            place.countryCode = placeDTO.countryCode
            place.latitude = placeDTO.latitude
            place.longitude = placeDTO.longitude
            place.hasCoordinate = placeDTO.hasCoordinate
            place.visitedAt = placeDTO.visitedAt
            place.geocodeStatusRaw = placeDTO.geocodeStatusRaw
            place.firstTags = placeDTO.firstTags
            place.createdAt = placeDTO.createdAt
            place.updatedAt = placeDTO.updatedAt
            modelContext.insert(place)
            counts.places += 1

            for photoDTO in placeDTO.photos {
                let photo = TravelPhoto(
                    place: place,
                    imageData: photoDTO.imageData,
                    takenAt: photoDTO.takenAt,
                    latitude: photoDTO.latitude,
                    longitude: photoDTO.longitude,
                    sortOrder: photoDTO.sortOrder
                )
                photo.id = photoDTO.id
                photo.createdAt = photoDTO.createdAt
                photo.updatedAt = photoDTO.updatedAt
                photo.imageFetchedAt = photoDTO.imageFetchedAt
                    ?? (photoDTO.imageData == nil ? nil : photoDTO.createdAt)
                modelContext.insert(photo)
                counts.photos += 1
            }
        }

        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        return counts
    }
}
