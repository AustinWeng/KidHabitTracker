import XCTest
import ImageIO
import UIKit
import UniformTypeIdentifiers
@testable import KidHabitTracker

/// 1.15 旅行回憶 — 照片 EXIF 讀取（TravelPhotoMetadata）：
/// 用 CGImageDestination 產帶 GPS＋EXIF 的 JPEG，驗座標正負、當地日期字面、
/// 時區偏移（明寫／推算）、無 GPS 回 nil、壓縮後 metadata 清空。
@MainActor
final class TravelPhotoMetadataTests: XCTestCase {

    // MARK: - fixtures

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
    private func makeJPEG(gps: [String: Any]? = nil, exif: [String: Any]? = nil, tiff: [String: Any]? = nil) throws -> Data {
        let cgImage = try makeCGImage()
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        )
        var properties: [String: Any] = [:]
        if let gps { properties[kCGImagePropertyGPSDictionary as String] = gps }
        if let exif { properties[kCGImagePropertyExifDictionary as String] = exif }
        if let tiff { properties[kCGImagePropertyTIFFDictionary as String] = tiff }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// 沖繩美麗海水族館（spec 樣本）：北緯 26.694／東經 127.878，
    /// 當地 2025-07-21 12:15（+09:00）＝ UTC 03:15。
    private var okinawaGPS: [String: Any] {
        [
            kCGImagePropertyGPSLatitude as String: 26.694,
            kCGImagePropertyGPSLatitudeRef as String: "N",
            kCGImagePropertyGPSLongitude as String: 127.878,
            kCGImagePropertyGPSLongitudeRef as String: "E",
            kCGImagePropertyGPSDateStamp as String: "2025:07:21",
            kCGImagePropertyGPSTimeStamp as String: "03:15:00",
        ]
    }

    private var okinawaExif: [String: Any] {
        [
            kCGImagePropertyExifDateTimeOriginal as String: "2025:07:21 12:15:00",
            kCGImagePropertyExifOffsetTimeOriginal as String: "+09:00",
        ]
    }

    private func utcDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Date {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(identifier: "UTC")
        comps.year = y; comps.month = mo; comps.day = d
        comps.hour = h; comps.minute = mi; comps.second = s
        return comps.date!
    }

    // MARK: - 座標＋時間

    func testExtractReadsCoordinateLocalDateAndExplicitOffset() throws {
        let jpeg = try makeJPEG(gps: okinawaGPS, exif: okinawaExif)
        let result = try XCTUnwrap(TravelPhotoMetadata.extract(from: jpeg))

        XCTAssertEqual(try XCTUnwrap(result.latitude), 26.694, accuracy: 0.0005)
        XCTAssertEqual(try XCTUnwrap(result.longitude), 127.878, accuracy: 0.0005)
        XCTAssertTrue(result.hasCoordinate)
        XCTAssertEqual(try XCTUnwrap(result.coordinate).latitude, 26.694, accuracy: 0.0005)

        // 當地牆鐘字面：以 UTC 保存、不換算 → 12:15Z
        XCTAssertEqual(result.takenAtLocal, utcDate(2025, 7, 21, 12, 15, 0))
        XCTAssertEqual(result.localDateString, "2025-07-21")
        // GPS 衛星時間
        XCTAssertEqual(result.utcTimestamp, utcDate(2025, 7, 21, 3, 15, 0))
        // OffsetTimeOriginal 明寫 +09:00
        XCTAssertEqual(result.offsetMinutes, 540)
    }

    func testExtractInfersOffsetFromGPSWhenOffsetTagMissing() throws {
        let exif = [kCGImagePropertyExifDateTimeOriginal as String: "2025:07:21 12:15:00"]
        let jpeg = try makeJPEG(gps: okinawaGPS, exif: exif)
        let result = try XCTUnwrap(TravelPhotoMetadata.extract(from: jpeg))
        XCTAssertEqual(result.offsetMinutes, 540, "12:15 當地 − 03:15 UTC ＝ +9 小時")
        XCTAssertEqual(result.localDateString, "2025-07-21")
    }

    func testSouthernAndWesternHemispheresAreNegative() throws {
        // 雪梨歌劇院附近：南緯 33.857、東經 151.215；里約：南緯 22.95、西經 43.21
        let gpsSydney: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: 33.857,
            kCGImagePropertyGPSLatitudeRef as String: "S",
            kCGImagePropertyGPSLongitude as String: 151.215,
            kCGImagePropertyGPSLongitudeRef as String: "E",
        ]
        let sydney = try XCTUnwrap(TravelPhotoMetadata.extract(from: makeJPEG(gps: gpsSydney)))
        XCTAssertEqual(try XCTUnwrap(sydney.latitude), -33.857, accuracy: 0.0005)
        XCTAssertEqual(try XCTUnwrap(sydney.longitude), 151.215, accuracy: 0.0005)

        let gpsRio: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: 22.95,
            kCGImagePropertyGPSLatitudeRef as String: "S",
            kCGImagePropertyGPSLongitude as String: 43.21,
            kCGImagePropertyGPSLongitudeRef as String: "W",
        ]
        let rio = try XCTUnwrap(TravelPhotoMetadata.extract(from: makeJPEG(gps: gpsRio)))
        XCTAssertEqual(try XCTUnwrap(rio.latitude), -22.95, accuracy: 0.0005)
        XCTAssertEqual(try XCTUnwrap(rio.longitude), -43.21, accuracy: 0.0005)
        // 只有 GPS 沒有 EXIF 日期：時間欄位 nil，但不是 empty
        XCTAssertNil(rio.takenAtLocal)
        XCTAssertNil(rio.localDateString)
        XCTAssertNil(rio.offsetMinutes)
    }

    // MARK: - 沒 metadata 的情況

    func testPlainJPEGWithoutGPSReturnsNil() throws {
        let cgImage = try makeCGImage()
        let plain = try XCTUnwrap(UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.8))
        XCTAssertNil(TravelPhotoMetadata.extract(from: plain), "沒 GPS 也沒拍攝時間 → nil")
        XCTAssertNil(TravelPhotoMetadata.extract(from: Data()))
        XCTAssertNil(TravelPhotoMetadata.extract(from: Data(repeating: 0x5A, count: 512)), "不是圖")
    }

    func testDateOnlyPhotoKeepsDateButNoCoordinate() throws {
        let jpeg = try makeJPEG(exif: okinawaExif)
        let result = try XCTUnwrap(TravelPhotoMetadata.extract(from: jpeg), "有日期就有用（可手動放地點）")
        XCTAssertFalse(result.hasCoordinate)
        XCTAssertNil(result.coordinate)
        XCTAssertEqual(result.localDateString, "2025-07-21")
        XCTAssertEqual(result.offsetMinutes, 540)
    }

    // MARK: - 拍攝時間備援鏈：DateTimeOriginal → DateTimeDigitized → TIFF DateTime

    func testDateTimeDigitizedIsUsedWhenOriginalMissing() throws {
        let jpeg = try makeJPEG(exif: [kCGImagePropertyExifDateTimeDigitized as String: "2025:07:22 09:30:00"])
        let result = try XCTUnwrap(TravelPhotoMetadata.extract(from: jpeg))
        XCTAssertEqual(result.localDateString, "2025-07-22")
        XCTAssertEqual(result.takenAtLocal, TravelPhotoMetadata.parseExifWallClock("2025:07:22 09:30:00"))
    }

    func testTIFFDateTimeIsLastResort() throws {
        // ImageIO 寫 JPEG 時，TIFF 字典只有 DateTime 會被整個丟掉；帶 Make 才會落地。
        let jpeg = try makeJPEG(tiff: [
            kCGImagePropertyTIFFDateTime as String: "2025:07:23 18:05:00",
            kCGImagePropertyTIFFMake as String: "TestCam",
        ])
        let result = try XCTUnwrap(TravelPhotoMetadata.extract(from: jpeg), "只有 TIFF DateTime 也算有拍攝時間")
        XCTAssertEqual(result.localDateString, "2025-07-23")
        XCTAssertFalse(result.hasCoordinate)
    }

    func testDateTimeOriginalWinsOverFallbacks() throws {
        let jpeg = try makeJPEG(
            exif: [
                kCGImagePropertyExifDateTimeOriginal as String: "2025:07:21 12:15:00",
                kCGImagePropertyExifDateTimeDigitized as String: "2025:07:22 09:30:00",
            ],
            tiff: [
                kCGImagePropertyTIFFDateTime as String: "2025:07:23 18:05:00",
                kCGImagePropertyTIFFMake as String: "TestCam",
            ]
        )
        let result = try XCTUnwrap(TravelPhotoMetadata.extract(from: jpeg))
        XCTAssertEqual(result.localDateString, "2025-07-21")
    }

    /// 入庫壓縮（DiaryPhotoCompressor：ImageIO 縮圖 → UIImage.jpegData）會把 EXIF 全丟。
    /// 這是刻意的（存進 SwiftData 的照片不帶座標），但也代表 metadata 一定要在
    /// 壓縮**之前**從原始 bytes 讀。
    func testCompressedPhotoLosesMetadata() throws {
        let original = try makeJPEG(gps: okinawaGPS, exif: okinawaExif)
        XCTAssertNotNil(TravelPhotoMetadata.extract(from: original))
        let compressed = try XCTUnwrap(DiaryPhotoCompressor.compressedPhotoData(from: original))
        XCTAssertNil(TravelPhotoMetadata.extract(from: compressed), "壓縮後 GPS／EXIF 應清空")
    }

    // MARK: - 純解析小工具

    func testOffsetLiteralParsing() {
        XCTAssertEqual(TravelPhotoMetadata.parseOffsetMinutes("+09:00"), 540)
        XCTAssertEqual(TravelPhotoMetadata.parseOffsetMinutes("+08:00"), 480)
        XCTAssertEqual(TravelPhotoMetadata.parseOffsetMinutes("-05:30"), -330)
        XCTAssertEqual(TravelPhotoMetadata.parseOffsetMinutes("Z"), 0)
        XCTAssertNil(TravelPhotoMetadata.parseOffsetMinutes("0900"))
        XCTAssertNil(TravelPhotoMetadata.parseOffsetMinutes("+25:00"))
        XCTAssertNil(TravelPhotoMetadata.parseOffsetMinutes(""))
    }

    func testWallClockAndGPSTimestampParsing() {
        XCTAssertEqual(TravelPhotoMetadata.parseExifWallClock("2025:07:21 12:15:00"), utcDate(2025, 7, 21, 12, 15, 0))
        XCTAssertNil(TravelPhotoMetadata.parseExifWallClock("    :  :     :  :  "), "相機空值")
        XCTAssertNil(TravelPhotoMetadata.parseExifWallClock("2025-07-21"))
        XCTAssertEqual(
            TravelPhotoMetadata.parseGPSTimestamp(dateStamp: "2025:07:21", timeStamp: "03:15:00.00"),
            utcDate(2025, 7, 21, 3, 15, 0), "小數秒要能吃"
        )
        XCTAssertNil(TravelPhotoMetadata.parseGPSTimestamp(dateStamp: "2025:07:21", timeStamp: "03:15"))
    }

    func testInferredOffsetRoundsToQuarterHourAndRejectsGarbage() {
        let utc = utcDate(2025, 7, 21, 3, 15, 0)
        // 相機時鐘慢了 40 秒：仍應推成 +540
        XCTAssertEqual(TravelPhotoMetadata.inferOffsetMinutes(local: utcDate(2025, 7, 21, 12, 14, 20), utc: utc), 540)
        // 印度 +05:30
        XCTAssertEqual(TravelPhotoMetadata.inferOffsetMinutes(local: utcDate(2025, 7, 21, 8, 45, 0), utc: utc), 330)
        // 差了三天：資料異常 → nil
        XCTAssertNil(TravelPhotoMetadata.inferOffsetMinutes(local: utcDate(2025, 7, 24, 3, 15, 0), utc: utc))
    }
}
