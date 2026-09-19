import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.16.0 (1) TestFlight 閃退回歸：時間軸旅程卡的封面解析（TravelCoverResolver）。
///
/// 舊寫法在「沒有封面（coverPhotoId nil 或對不到照片）」時跑
/// `#Predicate { $0.place?.trip?.id == tripID }`：SwiftData 把兩層 optional chaining
/// 轉成 `TERNARY(place != nil, place.trip, nil).id`，Core Data 在 SQLite store 上丟
/// NSInvalidArgumentException「Unsupported function expression」——Objective-C 例外
/// `try?` 攔不住、XCTest 也攔不住，整個程序直接 abort（示範資料 4 趟都沒設封面，
/// 一打開時間軸就閃退）。
///
/// 這裡全走磁碟上的暫存 SQLite（正式版圖：主 store＋Travel store，cloudKitDatabase
/// .none），跟 App 走同一條 SQL 轉譯路徑。每題都在**新的 ModelContext** 上解析，
/// 關係是從 SQLite fault 回來的，不是剛 insert 的記憶體物件。
/// 修正前這個 class 的第一題就讓測試程序中止（見 commit 訊息）；修正後全綠。
@MainActor
final class TravelCoverResolverTests: XCTestCase {

    /// 同 TravelStoreSplitTests：nonisolated 的 setUp／tearDown 與 @MainActor 測試本體
    /// 不會同時跑；每個測試各自一個暫存目錄。
    nonisolated(unsafe) private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TravelCoverResolverTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// 正式版圖（主 store 13 model ＋ Travel store 3 model），兩個都是磁碟 SQLite。
    private func makeContainer() throws -> ModelContainer {
        try ModelStoreLayout.makeContainer(
            primary: ModelStoreLayout.primaryConfiguration(url: tempDir.appendingPathComponent("KidHabitTracker.store")),
            travel: ModelStoreLayout.travelConfiguration(url: tempDir.appendingPathComponent("Travel.store"))
        )
    }

    private func day(_ dayOfMonth: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2025, month: 7, day: dayOfMonth))!
    }

    @discardableResult
    private func addPlace(
        to trip: TravelTrip, name: String, visited: Date, sortOrder: Int, in context: ModelContext
    ) -> TravelPlace {
        let place = TravelPlace(trip: trip, name: name, countryCode: "JP", visitedAt: visited, sortOrder: sortOrder)
        context.insert(place)
        return place
    }

    @discardableResult
    private func addPhoto(
        to place: TravelPlace, sortOrder: Int, takenAt: Date?, withImage: Bool = true, in context: ModelContext
    ) -> TravelPhoto {
        let photo = TravelPhoto(
            place: place, imageData: withImage ? Data([0xFF, 0xD8, UInt8(sortOrder)]) : nil,
            takenAt: takenAt, sortOrder: sortOrder
        )
        context.insert(photo)
        return photo
    }

    /// 在新的 context 上重抓旅程再解析（關係從 SQLite fault 回來）。
    private func resolveFresh(tripID: UUID, container: ModelContainer) throws -> TravelCoverResolver.Cover? {
        let fresh = ModelContext(container)
        let descriptor = FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == tripID })
        let trip = try XCTUnwrap(try fresh.fetch(descriptor).first)
        return TravelCoverResolver.resolve(for: trip, in: fresh)
    }

    // MARK: 閃退情境：沒有封面

    /// 示範資料／舊版搬遷來的旅行：coverPhotoId nil → 退回「第一個地點的第一張」
    /// （地點依 visitedAt／sortOrder、照片依 sortOrder／takenAt，與 TravelTripSaver
    /// 自動補封面、TravelPhotoRemoval 重算封面同口徑）。
    /// 故意讓較晚的地點先 insert、且它的照片 sortOrder 0：只看照片 sortOrder 的
    /// 全域排序會挑錯地點。
    func testTripWithoutCoverFallsBackToFirstPhotoOfFirstPlace() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "沖繩親子遊", startDate: day(21), endDate: day(22))
        context.insert(trip)
        let later = addPlace(to: trip, name: "萬座毛", visited: day(22), sortOrder: 0, in: context)
        addPhoto(to: later, sortOrder: 0, takenAt: day(22), in: context)
        let earlier = addPlace(to: trip, name: "美麗海水族館", visited: day(21), sortOrder: 1, in: context)
        addPhoto(to: earlier, sortOrder: 2, takenAt: day(21), in: context)
        let expected = addPhoto(to: earlier, sortOrder: 1, takenAt: day(21).addingTimeInterval(7200), in: context)
        XCTAssertNil(trip.coverPhotoId)
        try context.save()

        let cover = try XCTUnwrap(try resolveFresh(tripID: trip.id, container: container))
        XCTAssertEqual(cover.id, expected.id)
        XCTAssertEqual(cover.id, TravelPhotoRemoval.firstPhotoID(in: trip, excludingPhotoIDs: [], excludingPlaceID: nil))
    }

    /// coverPhotoId 指到已不存在的照片（照片被刪、另一位家長的照片還沒同步到）→ 同樣退回第一張。
    func testDanglingCoverIDFallsBackToFirstPhoto() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "花蓮", startDate: day(3))
        context.insert(trip)
        let place = addPlace(to: trip, name: "七星潭", visited: day(3), sortOrder: 0, in: context)
        let first = addPhoto(to: place, sortOrder: 0, takenAt: day(3), in: context)
        addPhoto(to: place, sortOrder: 1, takenAt: day(3).addingTimeInterval(60), in: context)
        trip.coverPhotoId = UUID()
        try context.save()

        let cover = try XCTUnwrap(try resolveFresh(tripID: trip.id, container: container))
        XCTAssertEqual(cover.id, first.id)
    }

    /// 地點全刪光（旅程保留、時間軸顯示「還沒有地點」）→ 沒有封面、不閃退。
    func testTripWithoutPlacesHasNoCover() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "地點刪光的旅行", startDate: day(5))
        context.insert(trip)
        try context.save()

        XCTAssertNil(try resolveFresh(tripID: trip.id, container: container))
    }

    /// 前面的地點沒有照片 → 跳到第一個有照片的地點。
    func testSkipsPlacesWithoutPhotos() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "台南", startDate: day(10), endDate: day(11))
        context.insert(trip)
        addPlace(to: trip, name: "赤崁樓", visited: day(10), sortOrder: 0, in: context)
        let second = addPlace(to: trip, name: "安平古堡", visited: day(11), sortOrder: 0, in: context)
        let expected = addPhoto(to: second, sortOrder: 0, takenAt: day(11), in: context)
        try context.save()

        let cover = try XCTUnwrap(try resolveFresh(tripID: trip.id, container: container))
        XCTAssertEqual(cover.id, expected.id)
    }

    /// 備援只看這一趟：別趟有照片不會被借來當封面。
    func testFallbackIsScopedToTheTrip() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let empty = TravelTrip(familyId: nil, title: "沒有照片", startDate: day(1))
        context.insert(empty)
        addPlace(to: empty, name: "只有地點", visited: day(1), sortOrder: 0, in: context)
        let other = TravelTrip(familyId: nil, title: "有照片", startDate: day(2))
        context.insert(other)
        let otherPlace = addPlace(to: other, name: "別趟", visited: day(2), sortOrder: 0, in: context)
        let otherPhoto = addPhoto(to: otherPlace, sortOrder: 0, takenAt: day(2), in: context)
        try context.save()

        XCTAssertNil(try resolveFresh(tripID: empty.id, container: container))
        XCTAssertEqual(try resolveFresh(tripID: other.id, container: container)?.id, otherPhoto.id)
    }

    // MARK: 有封面

    /// coverPhotoId 優先：指到第二個地點的照片就用那張，不被備援蓋掉。
    func testExplicitCoverWins() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "京都", startDate: day(14), endDate: day(15))
        context.insert(trip)
        let first = addPlace(to: trip, name: "伏見稻荷", visited: day(14), sortOrder: 0, in: context)
        addPhoto(to: first, sortOrder: 0, takenAt: day(14), in: context)
        let second = addPlace(to: trip, name: "嵐山", visited: day(15), sortOrder: 0, in: context)
        let chosen = addPhoto(to: second, sortOrder: 3, takenAt: day(15), in: context)
        trip.coverPhotoId = chosen.id
        try context.save()

        let cover = try XCTUnwrap(try resolveFresh(tripID: trip.id, container: container))
        XCTAssertEqual(cover.id, chosen.id)
    }

    /// 縮圖 key 需要的欄位原樣帶出；家庭共享 metadata-only 照片（還沒下載 bytes）
    /// imageFetchedAt 是 nil，一樣當得了封面（縮圖先顯示底色，下載完 key 換新）。
    func testCoverCarriesThumbnailKeyFields() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let trip = TravelTrip(familyId: nil, title: "宜蘭", startDate: day(8))
        context.insert(trip)
        let place = addPlace(to: trip, name: "礁溪", visited: day(8), sortOrder: 0, in: context)
        let pending = addPhoto(to: place, sortOrder: 0, takenAt: nil, withImage: false, in: context)
        let stamp = Date(timeIntervalSince1970: 1_750_000_000)
        pending.updatedAt = stamp
        try context.save()

        let cover = try XCTUnwrap(try resolveFresh(tripID: trip.id, container: container))
        XCTAssertEqual(cover, TravelCoverResolver.Cover(id: pending.id, updatedAt: stamp, imageFetchedAt: nil))
    }
}
