import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.15 旅行回憶 — TravelTripSaver（背景 ModelActor）：草稿地點／照片寫進既有
/// 旅行、sortOrder 接在既有地點之後、封面只在沒設時補上、找不到旅行丟錯、
/// 主 context 讀得到背景寫的資料。In-memory SwiftData，不碰 CloudKit。
@MainActor
final class TravelTripSaverTests: XCTestCase {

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

    private func draftPlace(name: String, photos: Int, day: Int) -> TravelDraftPlace {
        let visited = Calendar.current.date(from: DateComponents(year: 2025, month: 7, day: day))!
        return TravelDraftPlace(
            id: UUID(),
            name: name,
            countryCode: "jp",
            adminArea: "沖繩縣",
            locality: "本部町",
            latitude: 26.694,
            longitude: 127.878,
            visitedAt: visited,
            photos: (0..<photos).map { k in
                TravelDraftPhoto(
                    id: UUID(),
                    compressed: Data([0xFF, 0xD8, UInt8(k)]),
                    takenAtLocal: visited.addingTimeInterval(Double(k) * 3600),
                    localDateString: String(format: "2025-07-%02d", day),
                    latitude: 26.694,
                    longitude: 127.878
                )
            },
            geocodeStatus: .done
        )
    }

    func testSavesPlacesAndPhotosVisibleFromMainContext() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let trip = TravelTrip(familyId: family.id, title: "沖繩親子遊")
        context.insert(trip)
        try context.save()

        let saver = TravelTripSaver(modelContainer: container)
        let summary = try await saver.save(
            tripID: trip.id,
            drafts: [draftPlace(name: "美麗海水族館", photos: 2, day: 21), draftPlace(name: "  ", photos: 1, day: 22)]
        )
        XCTAssertEqual(summary.placeCount, 2)
        XCTAssertEqual(summary.photoCount, 3)
        XCTAssertNotNil(summary.coverPhotoId, "旅行沒封面 → 第一張新照片當封面")

        // 主 context 用新的 fetch 讀（不依賴 merge 時序）。
        let tripID = trip.id
        let fetched = try context.fetch(FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == tripID }))
        XCTAssertEqual(fetched.count, 1)
        let places = try context.fetch(FetchDescriptor<TravelPlace>()).sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(places.count, 2)
        XCTAssertEqual(places[0].name, "美麗海水族館")
        XCTAssertEqual(places[0].countryCode, "JP", "國碼正規化大寫")
        XCTAssertTrue(places[0].hasCoordinate)
        XCTAssertEqual(places[0].sortedPhotos.count, 2)
        XCTAssertEqual(places[1].name, TravelImportService.unnamedPlaceName, "空白地名退回「未命名地點」")
        XCTAssertEqual(places[1].sortedPhotos.count, 1)
        let photos = try context.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertEqual(photos.count, 3)
        XCTAssertEqual(fetched[0].coverPhotoId, summary.coverPhotoId)
    }

    func testSortOrderContinuesAfterExistingPlacesAndCoverIsKept() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "既有旅行")
        context.insert(trip)
        let existing = TravelPlace(trip: trip, name: "舊地點", sortOrder: 0)
        context.insert(existing)
        let existingPhoto = TravelPhoto(place: existing, imageData: Data([1]))
        context.insert(existingPhoto)
        trip.coverPhotoId = existingPhoto.id
        try context.save()

        let saver = TravelTripSaver(modelContainer: container)
        let summary = try await saver.save(tripID: trip.id, drafts: [draftPlace(name: "新地點", photos: 1, day: 23)])
        XCTAssertNil(summary.coverPhotoId, "已有封面就不動")

        let places = try context.fetch(FetchDescriptor<TravelPlace>())
        let added = try XCTUnwrap(places.first { $0.name == "新地點" })
        XCTAssertEqual(added.sortOrder, 1, "接在既有地點之後")
        let refreshed = try context.fetch(FetchDescriptor<TravelTrip>()).first
        XCTAssertEqual(refreshed?.coverPhotoId, existingPhoto.id)
    }

    func testEmptyDraftsDoNotBumpUpdatedAt() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "空")
        context.insert(trip)
        try context.save()
        let before = trip.updatedAt

        let saver = TravelTripSaver(modelContainer: container)
        let summary = try await saver.save(tripID: trip.id, drafts: [])
        XCTAssertEqual(summary, TravelTripSaver.Summary(placeCount: 0, photoCount: 0, coverPhotoId: nil))
        let refreshed = try context.fetch(FetchDescriptor<TravelTrip>()).first
        XCTAssertEqual(refreshed?.updatedAt, before)
    }

    func testDeletedTripThrowsInsteadOfTrapping() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "會被刪")
        context.insert(trip)
        try context.save()
        let id = trip.id
        context.delete(trip)
        try context.save()

        // 主 context 存好 → 背景寫入前旅行被刪：用 UUID fetch 回空 → tripNotFound
        //（若改回 self[persistentModelID, as:] 這裡會 fatal error，不是丟錯）。
        let saver = TravelTripSaver(modelContainer: container)
        do {
            _ = try await saver.save(tripID: id, drafts: [draftPlace(name: "x", photos: 0, day: 1)])
            XCTFail("旅行已刪應丟錯")
        } catch let error as TravelTripSaverError {
            XCTAssertEqual(error, .tripNotFound)
        }
        XCTAssertEqual(try context.fetch(FetchDescriptor<TravelPlace>()).count, 0, "失敗不留半套資料")
    }
}
