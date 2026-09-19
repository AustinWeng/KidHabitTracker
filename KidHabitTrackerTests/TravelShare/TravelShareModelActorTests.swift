import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.16 PR2 修正：背景 ModelActor 套用遠端刪除後，主 context 手上的舊物件失效——
/// UI 端一律先用 id 重抓（TravelPhotoRemoval.placeExists／photoExists／tripExists）再寫；
/// apply 回傳被刪的 UUID（含 cascade）給引擎發佈。另驗 stageAsset／applyDownloadedAsset
/// 走臨時 context（回傳下載前的縮圖 key）與 imageFetchedAt 分批回填。
@MainActor
final class TravelShareModelActorTests: XCTestCase {

    private func makeContainer() throws -> (ModelContainer, Family) {
        let schema = Schema(ModelStoreLayout.allModelTypes)
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let family = Family(name: "測試家庭", parentPIN: "0000")
        container.mainContext.insert(family)
        try container.mainContext.save()
        return (container, family)
    }

    private func day(_ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2025, month: 7, day: d))!
    }

    func testRemoteDeletionInvalidatesMainContextObjectsAndReportsCascadedUUIDs() async throws {
        let (container, family) = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: family.id, title: "沖繩", startDate: day(20), endDate: day(24))
        context.insert(trip)
        let place = TravelPlace(trip: trip, name: "水族館", countryCode: "JP", latitude: 26.6, longitude: 127.8, visitedAt: day(21), geocodeStatus: .done)
        context.insert(place)
        let photo = TravelPhoto(place: place, imageData: Data([0xFF, 0xD8, 0x01]), takenAt: day(21), sortOrder: 0)
        context.insert(photo)
        try context.save()
        let placeID = place.id
        let photoID = photo.id
        let tripID = trip.id
        XCTAssertTrue(TravelPhotoRemoval.placeExists(placeID, in: context))
        XCTAssertTrue(TravelPhotoRemoval.photoExists(photoID, in: context))
        XCTAssertTrue(TravelPhotoRemoval.tripExists(tripID, in: context))

        // 另一位家長刪了整趟旅行：背景 actor 套用（主 context 還握著 trip／place／photo）
        let actor = TravelShareModelActor(modelContainer: container)
        var plan = TravelSharePullPlan()
        plan.deletes = [TravelShareDeletion(id: tripID.uuidString, recordType: "TravelTrip")]
        let result = try await actor.apply(plan)

        XCTAssertEqual(result.deletedIDs, [tripID.uuidString])
        XCTAssertEqual(Set(result.deletedUUIDs), [tripID, placeID, photoID], "cascade 掉的地點／照片也要回報給畫面")
        XCTAssertEqual(result.evictedThumbnailKeys.count, 1)

        // 主 context：用 id 重抓一律拿不到（UI 寫入前的守門），不碰失效物件
        XCTAssertFalse(TravelPhotoRemoval.placeExists(placeID, in: context))
        XCTAssertFalse(TravelPhotoRemoval.photoExists(photoID, in: context))
        XCTAssertFalse(TravelPhotoRemoval.tripExists(tripID, in: context))
        let verify = ModelContext(container)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<TravelTrip>()), 0)
        XCTAssertEqual(try verify.fetchCount(FetchDescriptor<TravelPhoto>()), 0)

        // 已失效的物件交給 TravelPhotoRemoval：不 trap、不寫、回傳空
        XCTAssertEqual(try TravelPhotoRemoval.removePlaces([place], in: context), [])
        _ = try TravelPhotoRemoval.removePhoto(photo, in: context)
    }

    func testDownloadedAssetReturnsPreviousKeyAndDoesNotBumpUpdatedAt() async throws {
        let (container, family) = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: family.id, title: "東京", startDate: day(1), endDate: day(3))
        context.insert(trip)
        let place = TravelPlace(trip: trip, name: "淺草", countryCode: "JP", latitude: 35.7, longitude: 139.8, visitedAt: day(2), geocodeStatus: .done)
        context.insert(place)
        let photo = TravelPhoto(place: place, imageData: nil, takenAt: day(2), sortOrder: 0)   // metadata-only
        context.insert(photo)
        try context.save()
        let updatedAt = photo.updatedAt
        let photoID = photo.id
        XCTAssertNil(photo.imageFetchedAt)
        let expectedOldKey = TravelThumbnailCache.key(id: photoID, updatedAt: updatedAt, imageFetchedAt: nil)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8, 0xAA]).write(to: file)
        let actor = TravelShareModelActor(modelContainer: container)
        let key = try await actor.applyDownloadedAsset(photoID: photoID.uuidString, fileURL: file)

        XCTAssertEqual(key, expectedOldKey, "回傳下載前的 key（清 metadata-only 時期的標記）")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "用完刪檔")
        let verify = ModelContext(container)
        let saved = try XCTUnwrap(verify.fetch(FetchDescriptor<TravelPhoto>()).first)
        XCTAssertEqual(saved.imageData, Data([0xFF, 0xD8, 0xAA]))
        XCTAssertNotNil(saved.imageFetchedAt)
        XCTAssertEqual(saved.updatedAt, updatedAt, "下載不 bump LWW 時鐘")
        XCTAssertNotEqual(
            TravelThumbnailCache.key(id: photoID, updatedAt: saved.updatedAt, imageFetchedAt: saved.imageFetchedAt),
            expectedOldKey, "下載後 key 換新，UI 的 .task(id:) 會重跑"
        )
    }

    func testSnapshotBackfillsImageFetchedAtInBatchesWithoutTouchingMetadataOnlyPhotos() async throws {
        let (container, family) = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: family.id, title: "回填", startDate: day(1), endDate: day(3))
        context.insert(trip)
        let place = TravelPlace(trip: trip, name: "p", countryCode: "JP", latitude: 0, longitude: 0, visitedAt: day(2), geocodeStatus: .done)
        context.insert(place)
        // 60 張「1.16 前」的照片（有 bytes、imageFetchedAt nil）＋ 3 張 metadata-only
        for i in 0..<60 {
            let photo = TravelPhoto(place: place, imageData: Data([0xFF, UInt8(i)]), takenAt: nil, sortOrder: i)
            photo.imageFetchedAt = nil
            context.insert(photo)
        }
        for i in 0..<3 {
            let photo = TravelPhoto(place: place, imageData: nil, takenAt: nil, sortOrder: 100 + i)
            context.insert(photo)
        }
        try context.save()

        let actor = TravelShareModelActor(modelContainer: container)
        let snapshot = try await actor.snapshot(familyCode: "TEST")

        XCTAssertEqual(snapshot.photos.count, 63)
        XCTAssertEqual(snapshot.photos.filter(\.hasImage).count, 60, "有 bytes 的全部回填成 hasImage")
        let verify = ModelContext(container)
        let photos = try verify.fetch(FetchDescriptor<TravelPhoto>())
        XCTAssertEqual(photos.filter { $0.imageFetchedAt != nil }.count, 60)
        XCTAssertEqual(photos.filter { $0.imageFetchedAt == nil }.count, 3, "metadata-only 的留 nil")
    }
}
