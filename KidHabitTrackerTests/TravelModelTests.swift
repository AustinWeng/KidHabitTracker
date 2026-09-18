import XCTest
import SwiftData
import CoreLocation
import UIKit
@testable import KidHabitTracker

/// 1.15 旅行回憶：資料模型測試（TravelTrip／TravelPlace／TravelPhoto）——
/// CRUD 與反向關係、刪旅行 cascade 到地點與照片、刪家庭不 cascade 到旅行
/// （1.16 PR1：旅行改存 familyId、住獨立 store）、刪小孩不連帶刪旅行、
/// participantIds helper（去重／略過非法片段／過濾不存在的 profile）、
/// sortedPlaces 三鍵排序穩定、countryCodes 去重、日期正規化、
/// geocodeStatus raw 字串往返。In-memory SwiftData，不碰 CloudKit。
@MainActor
final class TravelModelTests: XCTestCase {

    private let calendar = Calendar.current

    /// 容器必須留在區域變數，否則 context 失去 container 會 trap（同 GrowthMathTests）。
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        return try ModelContainer(for: schema,
                                  configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }

    /// 絕對日期（不相對今天）。
    private func day(_ year: Int, _ month: Int, _ dayOfMonth: Int, hour: Int = 0, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: dayOfMonth, hour: hour, minute: minute))!
    }

    private struct Seed {
        let family: Family
        let jie: UserProfile
        let pei: UserProfile
    }

    private func seedFamily(in context: ModelContext) throws -> Seed {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let jie = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "face.smiling")
        let pei = UserProfile(family: family, name: "沛沛", role: .child, avatarName: "star.circle.fill")
        context.insert(jie)
        context.insert(pei)
        try context.save()
        return Seed(family: family, jie: jie, pei: pei)
    }

    @discardableResult
    private func addPlace(
        to trip: TravelTrip,
        name: String,
        country: String = "JP",
        visited: Date,
        sortOrder: Int = 0,
        photos: Int = 0,
        in context: ModelContext
    ) -> TravelPlace {
        let place = TravelPlace(
            trip: trip, name: name, countryCode: country,
            latitude: 26.694, longitude: 127.878,
            visitedAt: visited, sortOrder: sortOrder, geocodeStatus: .done
        )
        context.insert(place)
        for k in 0..<photos {
            let photo = TravelPhoto(
                place: place, imageData: Data([0xFF, UInt8(k)]),
                takenAt: visited, latitude: 26.694, longitude: 127.878, sortOrder: k
            )
            context.insert(photo)
        }
        return place
    }

    // MARK: CRUD

    func testInsertFetchUpdateDelete() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let seed = try seedFamily(in: context)

        let trip = TravelTrip(
            familyId: seed.family.id, title: "沖繩親子遊",
            startDate: day(2025, 7, 20), endDate: day(2025, 7, 24),
            note: "第一次帶兩個小孩出國", participantIds: [seed.jie.id, seed.pei.id]
        )
        context.insert(trip)
        let place = addPlace(to: trip, name: "美麗海水族館", visited: day(2025, 7, 21), photos: 2, in: context)
        place.quote = "阿倢說鯨鯊像一台公車！"
        place.setFirstTags(["第一次看鯨鯊"])
        try context.save()

        // Fetch
        let trips = try context.fetch(FetchDescriptor<TravelTrip>())
        XCTAssertEqual(trips.count, 1)
        XCTAssertEqual(trips[0].title, "沖繩親子遊")
        XCTAssertEqual(trips[0].note, "第一次帶兩個小孩出國")
        XCTAssertEqual(trips[0].startDate, day(2025, 7, 20))
        XCTAssertEqual(trips[0].endDate, day(2025, 7, 24))
        XCTAssertEqual(trips[0].familyId, seed.family.id)
        XCTAssertEqual(trips[0].participantUUIDs, [seed.jie.id, seed.pei.id])
        XCTAssertNil(trips[0].coverPhotoId)
        XCTAssertEqual(trips[0].placeCount, 1)
        XCTAssertEqual(trips[0].sortedPlaces.first?.name, "美麗海水族館")
        XCTAssertEqual(trips[0].sortedPlaces.first?.quote, "阿倢說鯨鯊像一台公車！")
        XCTAssertEqual(trips[0].sortedPlaces.first?.firstTagList, ["第一次看鯨鯊"])
        XCTAssertEqual(trips[0].sortedPlaces.first?.geocodeStatus, .done)
        XCTAssertEqual(trips[0].sortedPlaces.first?.photos?.count, 2)

        // 家庭 → 旅行改用 familyId 過濾（1.16 PR1 沒有 family 關係）；照片回到地點與旅行
        let familyID = seed.family.id
        let byFamily = try context.fetch(FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.familyId == familyID }))
        XCTAssertEqual(byFamily.count, 1)
        let photos = try context.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertEqual(photos.count, 2)
        XCTAssertEqual(photos[0].place?.id, place.id)
        XCTAssertEqual(photos[0].place?.trip?.id, trip.id)
        XCTAssertEqual(photos[0].coordinate?.latitude, 26.694)
        XCTAssertEqual(photos[0].takenAt, day(2025, 7, 21))

        // Update
        trips[0].title = "沖繩五日"
        trips[0].coverPhotoId = photos[0].id
        trips[0].updatedAt = Date()
        try context.save()
        let updated = try context.fetch(FetchDescriptor<TravelTrip>())[0]
        XCTAssertEqual(updated.title, "沖繩五日")
        XCTAssertEqual(updated.coverPhotoId, photos[0].id)

        // Delete
        context.delete(updated)
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 0)
    }

    // MARK: Cascade

    func testDeletingTripCascadesToPlacesAndPhotos() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let seed = try seedFamily(in: context)

        let okinawa = TravelTrip(familyId: seed.family.id, title: "沖繩", startDate: day(2025, 7, 20), endDate: day(2025, 7, 24))
        let tokyo = TravelTrip(familyId: seed.family.id, title: "東京", startDate: day(2026, 3, 28), endDate: day(2026, 4, 2))
        context.insert(okinawa)
        context.insert(tokyo)
        addPlace(to: okinawa, name: "美麗海水族館", visited: day(2025, 7, 21), photos: 2, in: context)
        addPlace(to: okinawa, name: "萬座毛", visited: day(2025, 7, 22), sortOrder: 1, photos: 1, in: context)
        addPlace(to: tokyo, name: "淺草寺", visited: day(2026, 3, 29), photos: 1, in: context)
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 3)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 4)

        context.delete(okinawa)
        try context.save()

        // 只有沖繩的地點與照片跟著消失，東京的原封不動
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).map(\.title), ["東京"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).map(\.name), ["淺草寺"])
        let photos = try context.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertEqual(photos.count, 1)
        XCTAssertEqual(photos[0].place?.name, "淺草寺")
    }

    func testDeletingFamilyDoesNotCascadeToTripsUntilExplicitWipe() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let seed = try seedFamily(in: context)
        let trip = TravelTrip(familyId: seed.family.id, title: "回阿嬤家", startDate: day(2026, 9, 13))
        context.insert(trip)
        addPlace(to: trip, name: "台南安平", country: "TW", visited: day(2026, 9, 13), photos: 1, in: context)
        try context.save()

        // 1.16 PR1：旅行沒有 family 關係，刪家庭不會 cascade——旅行原封不動
        context.delete(seed.family)
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<Family>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 1)

        // 刪除路徑要明確呼叫 TravelStore.deleteAllTravelData（旅行→地點→照片）
        try TravelStore.deleteAllTravelData(in: context)
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelTrip>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 0)
    }

    func testDeletingChildKeepsTripAndFiltersParticipant() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let seed = try seedFamily(in: context)
        let trip = TravelTrip(
            familyId: seed.family.id, title: "台東暑假",
            startDate: day(2026, 8, 8), endDate: day(2026, 8, 10),
            participantIds: [seed.jie.id, seed.pei.id]
        )
        context.insert(trip)
        addPlace(to: trip, name: "三仙台", country: "TW", visited: day(2026, 8, 9), photos: 1, in: context)
        try context.save()

        let peiId = seed.pei.id
        context.delete(seed.pei)
        try context.save()

        // 旅行是全家的回憶：刪小孩不連帶刪旅行／地點／照片
        let trips = try context.fetch(FetchDescriptor<TravelTrip>())
        XCTAssertEqual(trips.count, 1)
        XCTAssertEqual(trips[0].placeCount, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPhoto>()).count, 1)
        // raw 串保留（不因刪人而改寫），讀取端用 participantProfiles 過濾
        XCTAssertEqual(trips[0].participantUUIDs, [seed.jie.id, peiId])
        let profiles = try context.fetch(FetchDescriptor<UserProfile>())
        XCTAssertEqual(trips[0].participantProfiles(from: profiles).map(\.id), [seed.jie.id])
    }

    // MARK: participantIds helper

    func testParticipantHelpersDedupeAndSkipGarbage() {
        let trip = TravelTrip(familyId: nil)
        XCTAssertEqual(trip.participantIds, "")
        XCTAssertTrue(trip.participantUUIDs.isEmpty)

        let a = UUID(), b = UUID()
        trip.setParticipants([a, b, a])
        XCTAssertEqual(trip.participantUUIDs, [a, b])
        XCTAssertEqual(trip.participantIds, "\(a.uuidString),\(b.uuidString)")

        // 非法片段略過、空白 trim、空片段略過、重複去掉
        trip.participantIds = " \(a.uuidString) ,not-a-uuid,,\(b.uuidString),\(a.uuidString)"
        XCTAssertEqual(trip.participantUUIDs, [a, b])

        // 同內容不 bump updatedAt；內容變了才 bump
        trip.setParticipants([a, b])
        let stamp = trip.updatedAt
        trip.setParticipants([a, b])
        XCTAssertEqual(trip.updatedAt, stamp)
        trip.setParticipants([b])
        XCTAssertGreaterThanOrEqual(trip.updatedAt, stamp)
        XCTAssertEqual(trip.participantUUIDs, [b])

        trip.setParticipants([])
        XCTAssertEqual(trip.participantIds, "")
    }

    func testParticipantProfilesFiltersMissingAndKeepsOrder() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let seed = try seedFamily(in: context)
        let ghost = UUID()
        let trip = TravelTrip(
            familyId: seed.family.id, title: "x", startDate: day(2026, 1, 1),
            participantIds: [ghost, seed.pei.id, seed.jie.id]
        )
        context.insert(trip)
        try context.save()

        let profiles = try context.fetch(FetchDescriptor<UserProfile>())
        // 幽靈 id 濾掉、順序照 participantIds（不是照 profiles 的 fetch 順序）
        XCTAssertEqual(trip.participantProfiles(from: profiles).map(\.id), [seed.pei.id, seed.jie.id])
        XCTAssertTrue(trip.participantProfiles(from: []).isEmpty)
    }

    // MARK: sortedPlaces / countryCodes

    func testSortedPlacesOrderIsStable() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let seed = try seedFamily(in: context)
        let trip = TravelTrip(familyId: seed.family.id, title: "東京春假", startDate: day(2026, 3, 28), endDate: day(2026, 4, 2))
        context.insert(trip)

        // 故意亂序插入：後一天 sortOrder 0、同一天 sortOrder 1、同一天同 sortOrder 兩個
        let d1 = day(2026, 3, 29), d2 = day(2026, 3, 30)
        let late = addPlace(to: trip, name: "上野動物園", visited: d2, sortOrder: 0, in: context)
        let second = addPlace(to: trip, name: "晴空塔", visited: d1, sortOrder: 1, in: context)
        let tieA = addPlace(to: trip, name: "淺草寺", visited: d1, sortOrder: 0, in: context)
        let tieB = addPlace(to: trip, name: "雷門", visited: d1, sortOrder: 0, in: context)
        try context.save()

        let tieOrder = [tieA, tieB].sorted { $0.id.uuidString < $1.id.uuidString }.map(\.id)
        let expected = tieOrder + [second.id, late.id]
        // 連跑多次結果一致（不依賴 places 陣列的回傳順序）
        for _ in 0..<5 {
            XCTAssertEqual(trip.sortedPlaces.map(\.id), expected)
        }
        // 重新 fetch 後仍同序
        let fetched = try context.fetch(FetchDescriptor<TravelTrip>())[0]
        XCTAssertEqual(fetched.sortedPlaces.map(\.id), expected)
        XCTAssertEqual(fetched.placeCount, 4)
    }

    func testCountryCodesDeduplicatedInVisitOrder() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let seed = try seedFamily(in: context)
        let trip = TravelTrip(familyId: seed.family.id, title: "混搭", startDate: day(2025, 7, 20), endDate: day(2026, 9, 13))
        context.insert(trip)
        // 亂序插入；小寫 / 帶空白會被 init 正規化成大寫；空字串略過
        addPlace(to: trip, name: "台南安平", country: "TW", visited: day(2026, 9, 13), in: context)
        addPlace(to: trip, name: "三仙台", country: "tw", visited: day(2026, 8, 9), in: context)
        addPlace(to: trip, name: "不知道哪", country: "", visited: day(2026, 8, 1), in: context)
        addPlace(to: trip, name: "萬座毛", country: " jp ", visited: day(2025, 7, 22), in: context)
        addPlace(to: trip, name: "美麗海水族館", country: "JP", visited: day(2025, 7, 21), in: context)
        try context.save()

        XCTAssertEqual(trip.countryCodes, ["JP", "TW"])
        XCTAssertEqual(trip.placeCount, 5)

        // 沒有地點 → 空陣列
        let empty = TravelTrip(familyId: nil)
        XCTAssertTrue(empty.countryCodes.isEmpty)
        XCTAssertEqual(empty.placeCount, 0)
        XCTAssertTrue(empty.sortedPlaces.isEmpty)
    }

    // MARK: 日期正規化 / 座標 / 狀態

    func testDatesNormalizedToStartOfDayAndEndClamped() {
        let trip = TravelTrip(familyId: nil, startDate: day(2025, 7, 20, hour: 15, minute: 30), endDate: day(2025, 7, 18, hour: 9))
        XCTAssertEqual(trip.startDate, day(2025, 7, 20))
        // end < start → clamp 到 start
        XCTAssertEqual(trip.endDate, day(2025, 7, 20))

        // 沒給 endDate = 單日旅行
        let single = TravelTrip(familyId: nil, startDate: day(2026, 9, 13, hour: 8))
        XCTAssertEqual(single.endDate, day(2026, 9, 13))

        let place = TravelPlace(trip: nil, visitedAt: day(2025, 7, 21, hour: 23, minute: 59))
        XCTAssertEqual(place.visitedAt, day(2025, 7, 21))
    }

    func testGeocodeStatusRawRoundTrip() {
        let place = TravelPlace(trip: nil)
        XCTAssertEqual(place.geocodeStatusRaw, "pending")
        XCTAssertEqual(place.geocodeStatus, .pending)

        for status in TravelGeocodeStatus.allCases {
            place.geocodeStatus = status
            XCTAssertEqual(place.geocodeStatusRaw, status.rawValue)
            XCTAssertEqual(place.geocodeStatus, status)
        }

        // 未來新值不炸：讀成 pending
        place.geocodeStatusRaw = "some-future-status"
        XCTAssertEqual(place.geocodeStatus, .pending)
    }

    func testCoordinateFlagAndDisplayRegion() {
        let none = TravelPlace(trip: nil, adminArea: "沖繩縣")
        XCTAssertFalse(none.hasCoordinate)
        XCTAssertNil(none.coordinate)
        XCTAssertEqual(none.displayRegion, "沖繩縣")

        let some = TravelPlace(
            trip: nil, countryCode: " jp ", adminArea: "沖繩縣", locality: "本部町",
            latitude: 26.694, longitude: 127.878
        )
        XCTAssertTrue(some.hasCoordinate)
        XCTAssertEqual(some.coordinate?.latitude, 26.694)
        XCTAssertEqual(some.coordinate?.longitude, 127.878)
        XCTAssertEqual(some.countryCode, "JP")
        XCTAssertEqual(some.displayRegion, "本部町")

        some.setCoordinate(nil)
        XCTAssertFalse(some.hasCoordinate)
        XCTAssertNil(some.coordinate)
        XCTAssertEqual(some.latitude, 0)

        some.setCoordinate(CLLocationCoordinate2D(latitude: -33.87, longitude: 151.21))
        XCTAssertTrue(some.hasCoordinate)
        XCTAssertEqual(some.coordinate?.latitude, -33.87)
        XCTAssertEqual(some.coordinate?.longitude, 151.21)

        // 只給一半座標 = 沒座標
        let half = TravelPlace(trip: nil, latitude: 26.694)
        XCTAssertFalse(half.hasCoordinate)
        XCTAssertNil(half.coordinate)
    }

    func testFirstTagsRoundTrip() {
        let place = TravelPlace(trip: nil, firstTags: [" 第一次看鯨鯊 ", "", "第一次搭飛機", "第一次看鯨鯊"])
        XCTAssertEqual(place.firstTags, "第一次看鯨鯊,第一次搭飛機")
        XCTAssertEqual(place.firstTagList, ["第一次看鯨鯊", "第一次搭飛機"])

        place.firstTags = "a, ,b,,a"
        XCTAssertEqual(place.firstTagList, ["a", "b"])

        place.setFirstTags([])
        XCTAssertEqual(place.firstTags, "")
        XCTAssertTrue(place.firstTagList.isEmpty)
    }

    func testSortedPhotosOrder() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let seed = try seedFamily(in: context)
        let trip = TravelTrip(familyId: seed.family.id, title: "沖繩", startDate: day(2025, 7, 20))
        context.insert(trip)
        let place = addPlace(to: trip, name: "美麗海水族館", visited: day(2025, 7, 21), in: context)

        let p1 = TravelPhoto(place: place, takenAt: day(2025, 7, 21, hour: 10), sortOrder: 1)
        let p0Noon = TravelPhoto(place: place, takenAt: day(2025, 7, 21, hour: 12), sortOrder: 0)
        let p0Morning = TravelPhoto(place: place, takenAt: day(2025, 7, 21, hour: 9), sortOrder: 0)
        let p0NoTime = TravelPhoto(place: place, takenAt: nil, sortOrder: 0)
        for p in [p1, p0Noon, p0Morning, p0NoTime] { context.insert(p) }
        try context.save()

        // sortOrder 先、再 takenAt（nil 排最後）
        XCTAssertEqual(place.sortedPhotos.map(\.id), [p0Morning.id, p0Noon.id, p0NoTime.id, p1.id])
        XCTAssertNil(p0NoTime.coordinate)
    }

    // MARK: 示範資料

    /// 截圖模式的旅行示範照片是依地點畫的插畫明信片：1200×900 px JPEG、
    /// 每個地點都不一樣；有兩張照片的地點第二張換構圖（seed 出來的 11 張全不同），
    /// 不再是同一張漸層色塊。
    func testDemoPostcardsAreDistinctIllustrations() throws {
        var blobs = Set<Data>()
        for postcard in DataSeeder.DemoPostcard.allCases {
            let data = try XCTUnwrap(DataSeeder.demoPostcardData(postcard, variant: 0))
            let image = try XCTUnwrap(UIImage(data: data))
            XCTAssertEqual(image.size.width * image.scale, 1200)
            XCTAssertEqual(image.size.height * image.scale, 900)
            blobs.insert(data)
        }
        XCTAssertEqual(blobs.count, DataSeeder.DemoPostcard.allCases.count)

        let container = try makeContainer()
        let context = ModelContext(container)
        DataSeeder.seedScreenshotDemoData(in: context)
        let photos = try context.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertEqual(Set(photos.compactMap(\.imageData)).count, photos.count)
    }

    func testScreenshotDemoDataSeedsFourTrips() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        DataSeeder.seedScreenshotDemoData(in: context)

        let trips = try context.fetch(FetchDescriptor<TravelTrip>())
        XCTAssertEqual(trips.count, 4)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 8)
        let photos = try context.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertEqual(photos.count, 11)
        XCTAssertTrue(photos.allSatisfy { ($0.imageData?.count ?? 0) > 0 && $0.coordinate != nil && $0.takenAt != nil })

        // 每趟都掛在同一個 demo 家庭（familyId 值拷貝）、阿倢＋沛沛都是參與者（家庭層級，不做比較）
        let family = try XCTUnwrap(try context.fetch(FetchDescriptor<Family>()).first)
        let familyID = family.id
        let byFamily = try context.fetch(FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.familyId == familyID }))
        XCTAssertEqual(byFamily.count, 4)
        let profiles = try context.fetch(FetchDescriptor<UserProfile>())
        for trip in trips {
            XCTAssertEqual(trip.familyId, family.id)
            XCTAssertEqual(trip.participantUUIDs.count, 2)
            XCTAssertEqual(
                trip.participantProfiles(from: profiles).map(\.name),
                [DataSeeder.demoElderChildName, DataSeeder.demoYoungerChildName]
            )
            XCTAssertGreaterThanOrEqual(trip.endDate, trip.startDate)
            XCTAssertFalse(trip.title.isEmpty)
            for place in trip.sortedPlaces {
                XCTAssertTrue(place.hasCoordinate)
                XCTAssertEqual(place.geocodeStatus, .done)
                XCTAssertTrue(["JP", "TW"].contains(place.countryCode))
                XCTAssertFalse(place.displayRegion.isEmpty)
                XCTAssertGreaterThanOrEqual(place.visitedAt, trip.startDate)
                XCTAssertLessThanOrEqual(place.visitedAt, trip.endDate)
            }
        }

        // 沖繩（絕對日期 2025-07-20～24）：3 個地點、第一站帶「第一次」標籤＋一句話＋2 張照片
        let okinawa = try XCTUnwrap(trips.first { $0.startDate == day(2025, 7, 20) })
        XCTAssertEqual(okinawa.endDate, day(2025, 7, 24))
        XCTAssertEqual(okinawa.placeCount, 3)
        XCTAssertEqual(okinawa.countryCodes, ["JP"])
        let aquarium = try XCTUnwrap(okinawa.sortedPlaces.first)
        XCTAssertEqual(aquarium.visitedAt, day(2025, 7, 21))
        XCTAssertEqual(aquarium.firstTagList.count, 1)
        XCTAssertFalse(aquarium.quote.isEmpty)
        XCTAssertEqual(aquarium.sortedPhotos.count, 2)
        XCTAssertEqual(aquarium.coordinate?.latitude, 26.694)

        // 單日旅行：回阿嬤家 2026-09-13
        let grandma = try XCTUnwrap(trips.first { $0.startDate == day(2026, 9, 13) })
        XCTAssertEqual(grandma.endDate, grandma.startDate)
        XCTAssertEqual(grandma.countryCodes, ["TW"])
        XCTAssertEqual(grandma.placeCount, 1)
    }
}
