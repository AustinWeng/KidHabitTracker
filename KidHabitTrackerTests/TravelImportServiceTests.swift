import XCTest
import ImageIO
import UIKit
import UniformTypeIdentifiers
@testable import KidHabitTracker

/// 1.15 旅行回憶 — 照片匯入服務（TravelImportService）：
/// 假照片來源（CGImageDestination 產帶 GPS／EXIF 的 JPEG）＋假 geocoder，
/// 驗同日同地三張聚成一個地點、沒 GPS 進 unlocated、loadData nil 計 skipped、
/// 壓縮後 EXIF 清空、geocoder 失敗 →「未命名地點」＋ .failed、locale 對應表。
@MainActor
final class TravelImportServiceTests: XCTestCase {

    // MARK: - fixtures

    private struct FakeSource: TravelPhotoSource {
        let data: Data?
        let error: Error?

        init(_ data: Data?) {
            self.data = data
            self.error = nil
        }

        init(error: Error) {
            self.data = nil
            self.error = error
        }

        func loadData() async throws -> Data? {
            if let error { throw error }
            return data
        }
    }

    private struct FakeError: Error {}

    /// 假 geocoder：固定結果或固定丟錯；記錄呼叫次數與座標（actor，Sendable）。
    private actor FakeGeocoder: TravelReverseGeocoding {
        struct Call: Sendable {
            let latitude: Double
            let longitude: Double
            let localeIdentifier: String
        }

        private(set) var calls: [Call] = []
        private let result: TravelPlaceInfo?

        init(result: TravelPlaceInfo?) {
            self.result = result
        }

        func reverseGeocode(latitude: Double, longitude: Double, locale: Locale) async throws -> TravelPlaceInfo {
            calls.append(Call(latitude: latitude, longitude: longitude, localeIdentifier: locale.identifier))
            guard let result else { throw TravelGeocoderError.noResult }
            return result
        }
    }

    /// scale=1 的小圖 CGImage。
    private func makeCGImage(width: Int = 64, height: Int = 48) throws -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: height)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        return try XCTUnwrap(image.cgImage)
    }

    /// 帶指定 metadata 的 JPEG bytes。
    private func makeJPEG(gps: [String: Any]? = nil, exif: [String: Any]? = nil) throws -> Data {
        let cgImage = try makeCGImage()
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        )
        var properties: [String: Any] = [:]
        if let gps { properties[kCGImagePropertyGPSDictionary as String] = gps }
        if let exif { properties[kCGImagePropertyExifDictionary as String] = exif }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// 沖繩美麗海水族館一帶（±0.0005° ≈ 55 m，同一天三張）。
    private func okinawaGPS(latitude: Double, longitude: Double) -> [String: Any] {
        [
            kCGImagePropertyGPSLatitude as String: latitude,
            kCGImagePropertyGPSLatitudeRef as String: "N",
            kCGImagePropertyGPSLongitude as String: longitude,
            kCGImagePropertyGPSLongitudeRef as String: "E",
        ]
    }

    private func exif(time: String) -> [String: Any] {
        [
            kCGImagePropertyExifDateTimeOriginal as String: "2025:07:21 \(time)",
            kCGImagePropertyExifOffsetTimeOriginal as String: "+09:00",
        ]
    }

    private let churaumi = TravelPlaceInfo(name: "美麗海水族館", countryCode: "jp", adminArea: "沖繩縣", locality: "本部町")

    private func makeSources() throws -> [any TravelPhotoSource] {
        [
            FakeSource(try makeJPEG(gps: okinawaGPS(latitude: 26.6940, longitude: 127.8780), exif: exif(time: "12:15:00"))),
            FakeSource(try makeJPEG(gps: okinawaGPS(latitude: 26.6945, longitude: 127.8785), exif: exif(time: "11:05:00"))),
            FakeSource(try makeJPEG(gps: okinawaGPS(latitude: 26.6935, longitude: 127.8775), exif: exif(time: "13:40:00"))),
            // 有日期沒 GPS → unlocated
            FakeSource(try makeJPEG(exif: exif(time: "15:00:00"))),
            // loadData 回 nil → skipped
            FakeSource(nil),
        ]
    }

    // MARK: - 主流程

    func testImportGroupsSameDayPhotosIntoOnePlace() async throws {
        let geocoder = FakeGeocoder(result: churaumi)
        let service = TravelImportService(geocoder: geocoder, locale: Locale(identifier: "zh_TW"))
        let sources = try makeSources()

        var progressCalls: [(Int, Int)] = []
        let result = await service.importPhotos(sources) { current, total in
            progressCalls.append((current, total))
        }

        XCTAssertEqual(result.places.count, 1, "同日、彼此 < 2 km 的三張聚成一個地點")
        XCTAssertEqual(result.unlocated.count, 1, "沒 GPS 的那張進 unlocated")
        XCTAssertEqual(result.skipped, 1, "loadData 回 nil 計 skipped")

        let place = try XCTUnwrap(result.places.first)
        XCTAssertEqual(place.photos.count, 3)
        XCTAssertEqual(place.name, "美麗海水族館", "地名來自假 geocoder")
        XCTAssertEqual(place.countryCode, "JP", "國碼大寫")
        XCTAssertEqual(place.adminArea, "沖繩縣")
        XCTAssertEqual(place.locality, "本部町")
        XCTAssertEqual(place.geocodeStatus, .done)
        XCTAssertEqual(place.latitude, 26.694, accuracy: 0.001, "質心")
        XCTAssertEqual(place.longitude, 127.878, accuracy: 0.001)

        // visitedAt ＝ 當地日期 2025-07-21 的 00:00（Calendar.current）
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: place.visitedAt)
        XCTAssertEqual(comps.year, 2025)
        XCTAssertEqual(comps.month, 7)
        XCTAssertEqual(comps.day, 21)
        XCTAssertEqual(comps.hour, 0)
        XCTAssertEqual(comps.minute, 0)

        // 照片依拍攝時間排（11:05 → 12:15 → 13:40）
        let times = place.photos.compactMap(\.takenAtLocal)
        XCTAssertEqual(times.count, 3)
        XCTAssertEqual(times, times.sorted())
        XCTAssertEqual(place.photos.first?.localDateString, "2025-07-21")
        XCTAssertNotNil(place.photos.first?.latitude)

        // 進度：五張各回呼一次，1…5／5
        XCTAssertEqual(progressCalls.map(\.0), [1, 2, 3, 4, 5])
        XCTAssertTrue(progressCalls.allSatisfy { $0.1 == 5 })

        // 每個 cluster 只查一次地名，用指定 locale 與質心
        let calls = await geocoder.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.localeIdentifier, "zh_TW")
        XCTAssertEqual(try XCTUnwrap(calls.first?.latitude), 26.694, accuracy: 0.001)
    }

    func testCompressedPhotosCarryNoMetadata() async throws {
        let service = TravelImportService(geocoder: FakeGeocoder(result: churaumi), locale: Locale(identifier: "zh_TW"))
        let result = await service.importPhotos(try makeSources()) { _, _ in }

        let allPhotos = result.places.flatMap(\.photos) + result.unlocated
        XCTAssertEqual(allPhotos.count, 4)
        for photo in allPhotos {
            XCTAssertFalse(photo.compressed.isEmpty)
            XCTAssertNil(TravelPhotoMetadata.extract(from: photo.compressed), "壓縮後 GPS／EXIF 應清空")
            XCTAssertNotNil(UIImage(data: photo.compressed), "壓縮結果仍是可解碼的 JPEG")
        }
        // 但 metadata 已在壓縮前讀進欄位
        let unlocated = try XCTUnwrap(result.unlocated.first)
        XCTAssertNil(unlocated.latitude)
        XCTAssertNil(unlocated.longitude)
        XCTAssertEqual(unlocated.localDateString, "2025-07-21")
        XCTAssertNotNil(unlocated.takenAtLocal)
    }

    func testGeocoderFailureYieldsUnnamedFailedPlace() async throws {
        let service = TravelImportService(geocoder: FakeGeocoder(result: nil), locale: Locale(identifier: "ja_JP"))
        let result = await service.importPhotos(try makeSources()) { _, _ in }

        let place = try XCTUnwrap(result.places.first)
        XCTAssertEqual(place.name, TravelImportService.unnamedPlaceName)
        XCTAssertEqual(place.name, String(localized: "未命名地點"))
        XCTAssertEqual(place.geocodeStatus, .failed)
        XCTAssertEqual(place.countryCode, "")
        XCTAssertEqual(place.photos.count, 3, "查不到地名不影響照片歸組")
        XCTAssertEqual(place.latitude, 26.694, accuracy: 0.001, "座標照留，之後可重試")
    }

    func testPhotoWithoutAnyMetadataStillImportsAsUnlocated() async throws {
        // 純 JPEG（沒 GPS、沒日期）→ TravelPhotoMetadata 回 nil，但照片本身要留下來讓家長手動放
        let plain = try XCTUnwrap(UIImage(cgImage: try makeCGImage()).jpegData(compressionQuality: 0.8))
        let notAnImage = Data(repeating: 0x5A, count: 512)
        let service = TravelImportService(geocoder: FakeGeocoder(result: churaumi), locale: Locale(identifier: "en_US"))
        let result = await service.importPhotos([
            FakeSource(plain),
            FakeSource(notAnImage),
            FakeSource(Data()),
            FakeSource(error: FakeError()),
        ]) { _, _ in }

        XCTAssertEqual(result.places.count, 0)
        XCTAssertEqual(result.unlocated.count, 1, "沒 metadata 的照片進 unlocated")
        XCTAssertNil(result.unlocated.first?.localDateString)
        XCTAssertEqual(result.skipped, 3, "不是圖、空 Data、loadData 丟錯都計 skipped")
    }

    func testEmptyInput() async {
        let service = TravelImportService(geocoder: FakeGeocoder(result: churaumi), locale: Locale(identifier: "en_US"))
        var called = false
        let result = await service.importPhotos([]) { _, _ in called = true }
        XCTAssertTrue(result.places.isEmpty)
        XCTAssertTrue(result.unlocated.isEmpty)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertFalse(called)
    }

    // MARK: - Locale 對應表

    func testPreferredLocaleMapping() {
        XCTAssertEqual(TravelImportService.locale(forLocalization: "zh-Hant").identifier, "zh_TW")
        XCTAssertEqual(TravelImportService.locale(forLocalization: "zh-Hant-TW").identifier, "zh_TW")
        XCTAssertEqual(TravelImportService.locale(forLocalization: "zh").identifier, "zh_TW")
        XCTAssertEqual(TravelImportService.locale(forLocalization: "ja").identifier, "ja_JP")
        XCTAssertEqual(TravelImportService.locale(forLocalization: "ja-JP").identifier, "ja_JP")
        XCTAssertEqual(TravelImportService.locale(forLocalization: "en").identifier, "en_US")
        XCTAssertEqual(TravelImportService.locale(forLocalization: "fr").identifier, "en_US")
        XCTAssertEqual(TravelImportService.locale(forLocalization: nil).identifier, "en_US")
        XCTAssertEqual(TravelImportService.locale(forLocalization: "").identifier, "en_US")
        // 正式入口走 Bundle.main，一定落在三者之一
        XCTAssertTrue(["zh_TW", "ja_JP", "en_US"].contains(TravelImportService.preferredLocale().identifier))
    }

    // MARK: - 純函數

    func testVisitedDateParsesLocalDateString() {
        let date = TravelImportService.visitedDate(localDateString: "2026-08-09", fallback: nil)
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour], from: date)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 8)
        XCTAssertEqual(comps.day, 9)
        XCTAssertEqual(comps.hour, 0)

        // 解析不到 → 退回 fallback 的 startOfDay
        let fallback = Calendar.current.date(from: DateComponents(year: 2025, month: 1, day: 2, hour: 15))!
        let fromFallback = TravelImportService.visitedDate(localDateString: "bogus", fallback: fallback)
        XCTAssertEqual(fromFallback, Calendar.current.startOfDay(for: fallback))
        let fromNilString = TravelImportService.visitedDate(localDateString: nil, fallback: fallback)
        XCTAssertEqual(fromNilString, Calendar.current.startOfDay(for: fallback))
    }

    func testSortedByTakenAtKeepsUndatedLast() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        func photo(_ offset: TimeInterval?) -> TravelDraftPhoto {
            TravelDraftPhoto(id: UUID(), compressed: Data(), takenAtLocal: offset.map { base.addingTimeInterval($0) },
                             localDateString: nil, latitude: nil, longitude: nil)
        }
        let input = [photo(nil), photo(300), photo(60), photo(nil)]
        let sorted = TravelImportService.sortedByTakenAt(input)
        XCTAssertEqual(sorted.map(\.id), [input[2].id, input[1].id, input[0].id, input[3].id])
    }
}
