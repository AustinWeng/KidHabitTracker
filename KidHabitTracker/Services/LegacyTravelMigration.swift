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
// store 的三張表永遠是空的——偵測只用 sqlite 查一次「有沒有列」（只跑 SELECT），成本接近 0，
// 不會開任何暫時容器。
//
// ┌ App 啟動 ──────────────────────────────────────────────────────────────────┐
// │ ① stage（KidHabitTrackerApp 容器工廠、正式容器建立**之前**、主執行緒）        │
// │    sqlite SELECT：三表有列？ ──沒有──▶ 什麼都不做（App Store 使用者永遠走這條）│
// │        │ 有                                                                │
// │        ▼                                                                   │
// │    暫時 ModelContainer（16 個 model、單一 configuration、cloudKit .none）開主 │
// │    store → Core Data 就地輕量遷移（1.15 的 family 關係 → familyId、Photo 加  │
// │    imageFetchedAt）→ 讀成 Sendable DTO（含照片 bytes）→ 釋放暫時容器          │
// │ ② 正式容器建立（主 store 13 model ＋ Travel.store 3 model；工廠原本的流程）    │
// │ ③ complete（ContentView.onAppear 的 Task、背景、引擎 configure 之前）         │
// │    a. ModelActor 把 DTO 插進 Travel.store（以 TravelTrip.id 去重）→ save      │
// │    b. ledger（UserDefaults）記下這批 trip id                                 │
// │    c. 再開一次暫時容器刪掉主 store 三表列（含照片 blob）→ save → 清 ledger    │
// └────────────────────────────────────────────────────────────────────────────┘
//
// 刪舊列的時機——設計 A（同一次啟動、正式容器開著時再開暫時容器刪）而不是 B（記旗標、
// 下次啟動才刪）：使用者第一次開 1.16 就看到舊旅行、主 store 也在同一次啟動清乾淨，
// 「刪除所有資料」的承諾不用再等一次啟動。SQLite WAL 允許同一個檔多條連線（兩個
// NSPersistentStoreCoordinator 同 process 各自一條，等同 app 與 extension 共用 store
// 的常規）；LegacyTravelMigrationTests 實測正式容器在暫時容器刪完後照常 fetch／save／
// 重開。c 失敗（例如 SQLITE_BUSY）不丟出、只記錄：舊列留著，下次啟動 ① 會再偵測到，
// 走「只刪不再插」——A 自然退化成 B。
//
// crash-safe 順序（任一時點 crash 重啟都不遺失照片、不重複插入）：
// * a 之前 crash：Travel.store 沒動、主 store 舊列還在 → 下次啟動從頭再跑。
// * a 之後 c 之前 crash：Travel.store 已有這批旅行 → 下次啟動重讀 DTO（多花一次讀）、
//   以 TravelTrip.id 去重 → 全部略過 → 只刪主 store 舊列。
// * b 的 ledger 補的是「c 失敗但 app 沒 crash」的窗口：使用者這時在 app 裡刪掉某趟
//   旅行、下次啟動重跑時，該旅行已不在 Travel.store，只靠去重會把它復活；ledger 記
//   得它搬過，照樣略過。c 成功後 ledger 清掉。
// * 每一步的 save 都是單一 store 的 SQLite transaction（a 只寫 Travel.store、c 只寫
//   主 store）：不會出現半批。
//
// 沒搬的東西（明講）：主 store 裡沒有旅行的孤兒地點／沒有地點的孤兒照片對 1.15 的
// UI 本來就不可見（旅行→地點→照片導航），c 一併刪掉不複製。主 store 的 ANSCK*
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

    /// 主 store 三張旅行表（偵測與刪除都只看這三張）。
    static let legacyTables = ["ZTRAVELTRIP", "ZTRAVELPLACE", "ZTRAVELPHOTO"]

    enum StageOutcome: Sendable, Equatable {
        /// 主 store 不存在、沒有旅行表、或三表都沒有列——**沒有**開暫時容器。
        case nothingToMigrate
        /// 主 store 有殘留列，已讀成 DTO（可能是空陣列：只剩孤兒地點／照片時）。
        case staged([LegacyTravelTrip])
    }

    struct Counts: Sendable, Equatable {
        var trips = 0
        var places = 0
        var photos = 0
    }

    struct Summary: Sendable, Equatable {
        /// 這次真的插進 Travel.store 的筆數。
        var inserted = Counts()
        /// 因 Travel.store 已有同 id、或 ledger 記得搬過而略過的旅行數。
        var skippedTrips = 0
        /// 主 store 刪掉的列數；nil＝這次沒刪（呼叫端要求不刪、或刪除失敗）。
        var deleted: Counts?
        /// 刪除失敗的原因（不丟出：下次啟動會再偵測到舊列、只刪不再插）。
        var deleteError: String?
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
        guard FileManager.default.fileExists(atPath: primaryURL.path) else { return false }
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(primaryURL.path, &db, SQLITE_OPEN_READWRITE, nil)
        guard opened == SQLITE_OK, let db else {
            print("[LegacyTravelMigration] sqlite open failed (\(opened)); skipping this launch")
            if db != nil { sqlite3_close(db) }
            return false
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2_000)

        for table in legacyTables {
            var statement: OpaquePointer?
            let prepared = sqlite3_prepare_v2(db, "SELECT 1 FROM \(table) LIMIT 1", -1, &statement, nil)
            guard prepared == SQLITE_OK, let statement else {
                if statement != nil { sqlite3_finalize(statement) }
                // 「no such table」＝這張表不存在（1.14 以前的 store），視為沒有列；
                // 其他錯誤記錄下來、同樣視為沒有列（下次啟動再試）。
                let message = String(cString: sqlite3_errmsg(db))
                if !message.contains("no such table") {
                    print("[LegacyTravelMigration] sqlite prepare failed for \(table): \(message)")
                }
                continue
            }
            defer { sqlite3_finalize(statement) }
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW { return true }
            if step != SQLITE_DONE {
                print("[LegacyTravelMigration] sqlite step failed for \(table): \(String(cString: sqlite3_errmsg(db)))")
            }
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

    // MARK: ① 讀取（正式容器建立之前）

    /// 偵測 → 有殘留才開暫時容器 → 讀成 DTO → 釋放容器。同步、可能花幾百毫秒（照片
    /// bytes 全部進記憶體：每張 0.3–0.6 MB）；只有從 1.15 升級的裝置第一次開 1.16
    /// 會走到這裡。
    static func stage(primaryURL: URL) throws -> StageOutcome {
        guard hasLegacyRows(primaryURL: primaryURL) else { return .nothingToMigrate }
        let trips = try autoreleasepool { () throws -> [LegacyTravelTrip] in
            let container = try makeSourceContainer(url: primaryURL)
            let context = ModelContext(container)
            let descriptor = FetchDescriptor<TravelTrip>(sortBy: [SortDescriptor(\.createdAt)])
            return try context.fetch(descriptor).map(LegacyTravelTrip.init)
        }
        return .staged(trips)
    }

    // MARK: ③ 寫入 Travel.store → 刪主 store 舊列

    /// ledger 用的 UserDefaults：App 用 standard；測試傳自己的 suite 名稱（UserDefaults
    /// 不是 Sendable，跨 actor 只傳名稱、在這裡才建）。
    static func ledger(suite: String?) -> UserDefaults {
        suite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    /// `trips` 插進 `container` 的 Travel.store（去重）→ ledger → 刪主 store 舊列。
    /// 插入失敗直接丟出（什麼都沒刪，下次啟動從頭再跑）；刪除失敗不丟出、記在
    /// `Summary.deleteError`。`deleteLegacyRows: false` 只給測試模擬「插入成功但刪除
    /// 前 crash」。
    static func complete(
        _ trips: [LegacyTravelTrip],
        container: ModelContainer,
        primaryURL: URL,
        ledgerSuite: String? = nil,
        deleteLegacyRows: Bool = true
    ) async throws -> Summary {
        let ledger = Self.ledger(suite: ledgerSuite)
        let remembered = Set((ledger.stringArray(forKey: ledgerKey) ?? []).compactMap(UUID.init(uuidString:)))
        let writer = LegacyTravelMigrationWriter(modelContainer: container)
        let insertion = try await writer.insert(trips, skipping: remembered)
        var summary = Summary(inserted: insertion.inserted, skippedTrips: insertion.skippedTrips)

        // Travel.store 已 save 成功 → 記下這批 id（含這次略過的：它們同樣已在 Travel.store
        // 或早就記在 ledger），主 store 舊列刪掉之前都留著。
        let rememberedNow = remembered.union(trips.map(\.id))
        ledger.set(rememberedNow.map(\.uuidString).sorted(), forKey: ledgerKey)

        guard deleteLegacyRows else { return summary }
        do {
            summary.deleted = try Self.deleteLegacyRows(primaryURL: primaryURL)
            ledger.removeObject(forKey: ledgerKey)
        } catch {
            summary.deleteError = String(reflecting: error)
        }
        return summary
    }

    /// 再開一次暫時容器（此時正式容器通常也開著同一個檔：SQLite WAL 多連線），把主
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

    struct StagedBatch: Sendable {
        let primaryURL: URL
        let trips: [LegacyTravelTrip]
    }

    /// ① 讀出來、還沒寫進正式容器的批次；ContentView 首次出現時取走。
    @MainActor static var staged: StagedBatch?

    /// 容器工廠在建正式容器之前呼叫。任何錯誤都吞掉並記錄——正式容器照常開（主
    /// store 的輕量遷移在那裡也會做），下次啟動再試。
    @MainActor
    static func stageForLaunch(primaryURL: URL) {
        do {
            switch try stage(primaryURL: primaryURL) {
            case .nothingToMigrate:
                staged = nil
            case .staged(let trips):
                staged = StagedBatch(primaryURL: primaryURL, trips: trips)
                let places = trips.reduce(0) { $0 + $1.places.count }
                print("[LegacyTravelMigration] staged \(trips.count) trips / \(places) places / \(trips.reduce(0) { $0 + $1.photoCount }) photos from primary store")
            }
        } catch {
            staged = nil
            print("[LegacyTravelMigration] stage failed (will retry next launch): \(String(reflecting: error))")
        }
    }

    /// ContentView 首次出現時（正式容器已就緒）把 ① 的批次寫進 Travel.store、刪主
    /// store 舊列。沒有批次就立刻返回。
    @MainActor
    static func completeStagedIfNeeded(container: ModelContainer) async {
        guard let batch = staged else { return }
        staged = nil
        do {
            let summary = try await complete(batch.trips, container: container, primaryURL: batch.primaryURL)
            if let deleted = summary.deleted {
                print("[LegacyTravelMigration] inserted \(summary.inserted.trips)/\(summary.inserted.places)/\(summary.inserted.photos), skipped \(summary.skippedTrips) trips, deleted \(deleted.trips)/\(deleted.places)/\(deleted.photos) legacy rows")
            } else {
                print("[LegacyTravelMigration] inserted \(summary.inserted.trips)/\(summary.inserted.places)/\(summary.inserted.photos), skipped \(summary.skippedTrips) trips; legacy rows NOT deleted (retry next launch): \(summary.deleteError ?? "-")")
            }
        } catch {
            print("[LegacyTravelMigration] insert failed (nothing deleted, will retry next launch): \(String(reflecting: error))")
        }
    }
}

// MARK: - 背景寫入（正式容器的 Travel.store）

@ModelActor
actor LegacyTravelMigrationWriter {

    struct Insertion: Sendable, Equatable {
        var inserted = LegacyTravelMigration.Counts()
        var skippedTrips = 0
    }

    /// 把 DTO 插進 Travel.store：Travel.store 已有同 id 的旅行、或 `skipping` 記得搬過
    /// 的旅行整趟略過（地點／照片跟旅行同一次 save 進來，不會只剩半趟）。id／
    /// createdAt／updatedAt 全部沿用舊值（縮圖快取 key、共享引擎的 LWW 時鐘都靠它們）；
    /// familyId nil 時補本機 Family.id。有插入才 save；失敗 rollback 再丟出。
    func insert(_ trips: [LegacyTravelTrip], skipping remembered: Set<UUID>) throws -> Insertion {
        var familyDescriptor = FetchDescriptor<Family>(sortBy: [SortDescriptor(\.createdAt)])
        familyDescriptor.fetchLimit = 1
        let localFamilyId = try modelContext.fetch(familyDescriptor).first?.id
        let existing = Set(try modelContext.fetch(FetchDescriptor<TravelTrip>()).map(\.id))

        var result = Insertion()
        for dto in trips {
            if existing.contains(dto.id) || remembered.contains(dto.id) {
                result.skippedTrips += 1
                continue
            }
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
            result.inserted.trips += 1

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
                result.inserted.places += 1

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
                    result.inserted.photos += 1
                }
            }
        }

        guard result.inserted.trips > 0 else { return result }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        return result
    }
}
