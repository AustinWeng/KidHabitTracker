import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.15.1 旅行回憶：移除單張照片／刪除地點（TravelPhotoRemoval，地點卡與旅程
/// 詳情共用）與新增旅行草稿的純函數移除（TravelDraftEditing）。
/// SwiftData in-memory、cloudKitDatabase .none；主 context 不碰 imageData。
@MainActor
final class TravelPhotoRemovalTests: XCTestCase {

    /// 容器必須留在區域變數，否則 context 失去 container 會 trap（同 TravelModelTests）。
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

    private func day(_ dayOfMonth: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2025, month: 7, day: dayOfMonth))!
    }

    /// 旅行＋兩個地點（美麗海 3 張／萬座毛 2 張），封面＝美麗海第一張。
    private struct Seed {
        let trip: TravelTrip
        let first: TravelPlace
        let second: TravelPlace
    }

    private func seedTrip(in context: ModelContext) throws -> Seed {
        let trip = TravelTrip(familyId: nil, title: "沖繩親子遊", startDate: day(21), endDate: day(22))
        context.insert(trip)
        let first = addPlace(to: trip, name: "美麗海水族館", visited: day(21), sortOrder: 0, photos: 3, in: context)
        let second = addPlace(to: trip, name: "萬座毛", visited: day(22), sortOrder: 1, photos: 2, in: context)
        trip.coverPhotoId = first.sortedPhotos[0].id
        try context.save()
        return Seed(trip: trip, first: first, second: second)
    }

    @discardableResult
    private func addPlace(
        to trip: TravelTrip, name: String, visited: Date, sortOrder: Int, photos: Int, in context: ModelContext
    ) -> TravelPlace {
        let place = TravelPlace(
            trip: trip, name: name, countryCode: "JP",
            latitude: 26.694, longitude: 127.878,
            visitedAt: visited, sortOrder: sortOrder, geocodeStatus: .done
        )
        context.insert(place)
        for k in 0..<photos {
            let photo = TravelPhoto(
                place: place, imageData: Data([0xFF, 0xD8, UInt8(k)]),
                takenAt: visited.addingTimeInterval(Double(k) * 3600), sortOrder: k
            )
            context.insert(photo)
        }
        return place
    }

    private func photoCount(in context: ModelContext) throws -> Int {
        try context.fetchCount(FetchDescriptor<TravelPhoto>())
    }

    // MARK: removePhoto

    func testRemovePhotoDecrementsCountAndBumpsUpdatedAt() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let seed = try seedTrip(in: context)
        let victim = seed.first.sortedPhotos[1]
        let victimID = victim.id
        // updatedAt 先壓到遠古再 save：移除後必須「嚴格大於」，等於就代表漏了 bump
        // （旅程卡封面 key、迷你地圖快照 key 都吃 updatedAt）。
        seed.first.updatedAt = .distantPast
        seed.trip.updatedAt = .distantPast
        try context.save()
        let coverBefore = seed.trip.coverPhotoId

        let key = try TravelPhotoRemoval.removePhoto(victim, in: context)

        XCTAssertEqual(try photoCount(in: context), 4, "五張移除一張 → 四張")
        XCTAssertEqual(seed.first.sortedPhotos.count, 2)
        XCTAssertFalse(seed.first.sortedPhotos.contains { $0.id == victimID })
        XCTAssertGreaterThan(seed.first.updatedAt, Date.distantPast, "place.updatedAt 有 bump")
        XCTAssertGreaterThan(seed.trip.updatedAt, Date.distantPast, "trip.updatedAt 有 bump")
        XCTAssertEqual(seed.trip.coverPhotoId, coverBefore, "移除的不是封面 → 封面不動")
        XCTAssertTrue(key.hasPrefix(victimID.uuidString), "回傳的縮圖 key 以照片 id 開頭")
    }

    func testRemovingCoverPhotoReassignsToRemainingFirstPhoto() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let seed = try seedTrip(in: context)
        let cover = seed.first.sortedPhotos[0]
        XCTAssertEqual(seed.trip.coverPhotoId, cover.id)
        let expectedNext = seed.first.sortedPhotos[1].id

        try TravelPhotoRemoval.removePhoto(cover, in: context)

        XCTAssertEqual(seed.trip.coverPhotoId, expectedNext, "封面被移除 → 改指旅程剩餘的第一張（同地點第二張）")
        XCTAssertEqual(try photoCount(in: context), 4)
    }

    func testRemovingCoverWhenPlaceHasNoMorePhotosFallsToNextPlace() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "單張封面")
        context.insert(trip)
        let onlyOne = addPlace(to: trip, name: "只有一張", visited: day(21), sortOrder: 0, photos: 1, in: context)
        let later = addPlace(to: trip, name: "後一天", visited: day(22), sortOrder: 1, photos: 2, in: context)
        let cover = onlyOne.sortedPhotos[0]
        trip.coverPhotoId = cover.id
        try context.save()

        try TravelPhotoRemoval.removePhoto(cover, in: context)

        XCTAssertEqual(trip.coverPhotoId, later.sortedPhotos[0].id, "同地點沒照片了 → 下一個地點的第一張")
        XCTAssertEqual(onlyOne.sortedPhotos.count, 0, "地點保留、只是沒照片")
        XCTAssertEqual(trip.placeCount, 2)
    }

    func testRemovingLastPhotoThatIsCoverSetsCoverNil() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "最後一張")
        context.insert(trip)
        let place = addPlace(to: trip, name: "只有一張", visited: day(21), sortOrder: 0, photos: 1, in: context)
        let cover = place.sortedPhotos[0]
        trip.coverPhotoId = cover.id
        try context.save()

        try TravelPhotoRemoval.removePhoto(cover, in: context)

        XCTAssertNil(trip.coverPhotoId, "旅程沒有任何照片了 → 封面 nil")
        XCTAssertEqual(try photoCount(in: context), 0)
        XCTAssertEqual(trip.placeCount, 1, "地點仍在")
    }

    // MARK: removePlace

    func testRemovePlaceKeepsTripCascadesPhotosAndUpdatesCover() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let seed = try seedTrip(in: context)
        let tripID = seed.trip.id
        let expectedCover = seed.second.sortedPhotos[0].id
        seed.trip.updatedAt = .distantPast
        try context.save()

        let keys = try TravelPhotoRemoval.removePlace(seed.first, in: context)

        XCTAssertEqual(keys.count, 3, "回傳被移除三張照片的縮圖 key")
        let trips = try context.fetch(FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == tripID }))
        XCTAssertEqual(trips.count, 1, "旅程仍在")
        XCTAssertEqual(trips[0].placeCount, 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TravelPlace>()), 1)
        XCTAssertEqual(try photoCount(in: context), 2, "cascade 刪掉該地點的三張照片")
        XCTAssertEqual(trips[0].coverPhotoId, expectedCover, "封面在被刪的地點 → 改指剩餘地點的第一張")
        XCTAssertGreaterThan(trips[0].updatedAt, Date.distantPast, "trip.updatedAt 有 bump")
    }

    /// 多個地點一次刪（左滑 IndexSet／日後多選）：全部 delete、單次 save、封面改指
    /// 剩餘地點、updatedAt 有 bump。
    func testRemovePlacesBatchDeletesAllAndReassignsCoverToSurvivor() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let seed = try seedTrip(in: context)
        let survivor = addPlace(to: seed.trip, name: "首里城", visited: day(23), sortOrder: 2, photos: 1, in: context)
        seed.trip.updatedAt = .distantPast
        try context.save()
        let expectedCover = survivor.sortedPhotos[0].id
        let tripID = seed.trip.id

        let keys = try TravelPhotoRemoval.removePlaces([seed.first, seed.second], in: context)

        XCTAssertEqual(keys.count, 5, "美麗海 3 張＋萬座毛 2 張的縮圖 key")
        let trips = try context.fetch(FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == tripID }))
        XCTAssertEqual(trips.count, 1, "旅程仍在")
        XCTAssertEqual(trips[0].placeCount, 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TravelPlace>()), 1)
        XCTAssertEqual(try photoCount(in: context), 1)
        XCTAssertEqual(trips[0].coverPhotoId, expectedCover, "封面在被刪的地點 → 改指唯一剩下的地點的第一張")
        XCTAssertGreaterThan(trips[0].updatedAt, Date.distantPast, "trip.updatedAt 有 bump")
    }

    func testRemovePlacesEmptyIsNoOp() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let seed = try seedTrip(in: context)
        seed.trip.updatedAt = .distantPast
        try context.save()

        let keys = try TravelPhotoRemoval.removePlaces([], in: context)

        XCTAssertTrue(keys.isEmpty)
        XCTAssertEqual(try photoCount(in: context), 5, "什麼都沒刪")
        XCTAssertEqual(seed.trip.updatedAt, Date.distantPast, "沒動就不 bump")
    }

    func testRemovePlaceLeavesCoverAloneWhenCoverElsewhere() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let seed = try seedTrip(in: context)
        let coverBefore = seed.trip.coverPhotoId

        try TravelPhotoRemoval.removePlace(seed.second, in: context)

        XCTAssertEqual(seed.trip.coverPhotoId, coverBefore, "封面不在被刪的地點 → 不動")
        XCTAssertEqual(seed.trip.placeCount, 1)
        XCTAssertEqual(try photoCount(in: context), 3)
    }

    func testRemovingLastPlaceKeepsEmptyTripWithNilCover() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "只有一個地點")
        context.insert(trip)
        let place = addPlace(to: trip, name: "唯一", visited: day(21), sortOrder: 0, photos: 2, in: context)
        trip.coverPhotoId = place.sortedPhotos[0].id
        try context.save()
        let tripID = trip.id

        try TravelPhotoRemoval.removePlace(place, in: context)

        let trips = try context.fetch(FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == tripID }))
        XCTAssertEqual(trips.count, 1, "刪掉最後一個地點旅程保留")
        XCTAssertEqual(trips[0].placeCount, 0)
        XCTAssertNil(trips[0].coverPhotoId)
        XCTAssertEqual(try photoCount(in: context), 0)
    }

    // MARK: 縮圖快取 remove(key:)

    func testThumbnailCacheRemoveKeyDeletesFiles() throws {
        let key = "removal-test-\(UUID().uuidString)"
        let directory = TravelThumbnailCache.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let imageURL = directory.appendingPathComponent(key).appendingPathExtension("jpg")
        let markerURL = directory.appendingPathComponent(key).appendingPathExtension("nophoto")
        try Data([0x01]).write(to: imageURL)
        FileManager.default.createFile(atPath: markerURL.path, contents: nil)
        XCTAssertTrue(FileManager.default.fileExists(atPath: imageURL.path))

        TravelThumbnailCache.remove(key: key)

        XCTAssertFalse(FileManager.default.fileExists(atPath: imageURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
        // cachedOnDisk 回 UIImage??：外層 nil＝磁碟沒紀錄（XCTAssertNil 會把雙層 Optional
        // 隱式轉成 Any? 而出 warning，改用 == nil 比對外層）。
        let onDisk = TravelThumbnailCache.cachedOnDisk(key)
        XCTAssertTrue(onDisk == nil, "磁碟沒紀錄 → nil（要重新產生）")
    }

    // MARK: TravelDraftEditing（純函數）

    private func draftPhoto(_ k: Int, located: Bool = true) -> TravelDraftPhoto {
        TravelDraftPhoto(
            id: UUID(),
            compressed: Data([0xFF, 0xD8, UInt8(k)]),
            takenAtLocal: day(21).addingTimeInterval(Double(k) * 3600),
            localDateString: "2025-07-21",
            latitude: located ? 26.694 : nil,
            longitude: located ? 127.878 : nil
        )
    }

    private func draftPlace(name: String, photos: [TravelDraftPhoto]) -> TravelDraftPlace {
        TravelDraftPlace(
            id: UUID(), name: name, countryCode: "JP", adminArea: "沖繩縣", locality: "本部町",
            latitude: 26.694, longitude: 127.878, visitedAt: day(21), photos: photos, geocodeStatus: .done
        )
    }

    private func makeDraft() -> TravelImportResult {
        TravelImportResult(
            places: [
                draftPlace(name: "美麗海水族館", photos: [draftPhoto(0), draftPhoto(1), draftPhoto(2)]),
                draftPlace(name: "萬座毛", photos: [draftPhoto(3)]),
            ],
            unlocated: [draftPhoto(4, located: false), draftPhoto(5, located: false)],
            skipped: 1
        )
    }

    func testDraftRemovePhotoFromPlaceKeepsOthersAndCounts() {
        let draft = makeDraft()
        XCTAssertEqual(TravelDraftEditing.photoCount(of: draft), 6)
        let victim = draft.places[0].photos[1].id

        let next = TravelDraftEditing.removePhoto(id: victim, from: draft)

        XCTAssertEqual(next.places.count, 2)
        XCTAssertEqual(next.places[0].photos.count, 2)
        XCTAssertFalse(next.places[0].photos.contains { $0.id == victim })
        XCTAssertEqual(next.places[0].photos.map(\.id), [draft.places[0].photos[0].id, draft.places[0].photos[2].id], "保順序")
        XCTAssertEqual(next.unlocated.count, 2)
        XCTAssertEqual(next.skipped, 1, "skipped 不動")
        XCTAssertEqual(TravelDraftEditing.photoCount(of: next), 5)
        XCTAssertEqual(draft.places[0].photos.count, 3, "純函數：原值不變")
    }

    func testDraftRemoveLastPhotoOfPlaceRemovesThePlace() {
        let draft = makeDraft()
        let only = draft.places[1].photos[0].id

        let next = TravelDraftEditing.removePhoto(id: only, from: draft)

        XCTAssertEqual(next.places.count, 1, "萬座毛最後一張被移掉 → 地點一併消失")
        XCTAssertEqual(next.places[0].name, "美麗海水族館")
        XCTAssertEqual(TravelDraftEditing.photoCount(of: next), 5)
    }

    func testDraftRemovePhotoFromUnlocated() {
        let draft = makeDraft()
        let victim = draft.unlocated[0].id

        let next = TravelDraftEditing.removePhoto(id: victim, from: draft)

        XCTAssertEqual(next.unlocated.count, 1)
        XCTAssertEqual(next.unlocated[0].id, draft.unlocated[1].id)
        XCTAssertEqual(next.places.count, 2, "地點不動")
        XCTAssertEqual(TravelDraftEditing.photoCount(of: next), 5)
    }

    func testDraftRemovePhotoUnknownIDIsNoOp() {
        let draft = makeDraft()
        let next = TravelDraftEditing.removePhoto(id: UUID(), from: draft)
        XCTAssertEqual(next.places.map(\.id), draft.places.map(\.id))
        XCTAssertEqual(next.unlocated.map(\.id), draft.unlocated.map(\.id))
        XCTAssertEqual(TravelDraftEditing.photoCount(of: next), 6)
    }

    func testDraftRemovePlaceDropsItsPhotosAndCanReachEmpty() {
        let draft = makeDraft()

        let afterFirst = TravelDraftEditing.removePlace(id: draft.places[0].id, from: draft)
        XCTAssertEqual(afterFirst.places.count, 1)
        XCTAssertEqual(afterFirst.places[0].name, "萬座毛")
        XCTAssertEqual(TravelDraftEditing.photoCount(of: afterFirst), 3, "三張跟著地點走，沒位置的兩張留著")

        let afterBoth = TravelDraftEditing.removePlace(id: afterFirst.places[0].id, from: afterFirst)
        XCTAssertTrue(afterBoth.places.isEmpty, "移到 0 個地點（UI 停用儲存並提示「再選幾張有位置的照片…」）")
        XCTAssertEqual(afterBoth.unlocated.count, 2)
        XCTAssertEqual(TravelDraftEditing.photoCount(of: afterBoth), 2)

        let unknown = TravelDraftEditing.removePlace(id: UUID(), from: draft)
        XCTAssertEqual(unknown.places.count, 2, "找不到 → 原樣")
    }
}
