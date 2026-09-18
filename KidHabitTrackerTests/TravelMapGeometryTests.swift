import XCTest
import MapKit
@testable import KidHabitTracker

/// 1.15 旅行回憶 — 地圖幾何純函數（TravelMapGeometry）與 TravelText.dateRange。
/// `region(fitting:)` 的 minimumSpan 撐開／留白／跨度上限、`clusterPins` 的相鄰格
/// 合併、`contains` 的可視範圍裁切（含跨 ±180°）、日期區間跨年格式。
final class TravelMapGeometryTests: XCTestCase {

    // MARK: region(fitting:)

    func testEmptyCoordinatesFallBackToEastAsia() {
        let region = TravelMapGeometry.region(fitting: [])
        XCTAssertEqual(region.center.latitude, TravelMapGeometry.eastAsia.center.latitude)
        XCTAssertEqual(region.center.longitude, TravelMapGeometry.eastAsia.center.longitude)
        XCTAssertEqual(region.span.latitudeDelta, 46)
    }

    func testSinglePointIsPaddedToMinimumSpan() {
        let region = TravelMapGeometry.region(
            fitting: [CLLocationCoordinate2D(latitude: 26.694, longitude: 127.878)]
        )
        XCTAssertEqual(region.center.latitude, 26.694, accuracy: 1e-9)
        XCTAssertEqual(region.center.longitude, 127.878, accuracy: 1e-9)
        XCTAssertEqual(region.span.latitudeDelta, 1.5, accuracy: 1e-9, "單點也撐到 minimumSpan 看得到周邊")
        XCTAssertEqual(region.span.longitudeDelta, 1.5, accuracy: 1e-9)
    }

    func testBoundingBoxGetsPaddingOnEachSide() {
        // 沖繩 26.2–26.7 / 127.7–127.9 與東京 35.7 / 139.8：bbox 每邊留 30%
        let region = TravelMapGeometry.region(fitting: [
            CLLocationCoordinate2D(latitude: 26.2, longitude: 127.7),
            CLLocationCoordinate2D(latitude: 35.7, longitude: 139.8),
        ])
        XCTAssertEqual(region.center.latitude, (26.2 + 35.7) / 2, accuracy: 1e-9)
        XCTAssertEqual(region.center.longitude, (127.7 + 139.8) / 2, accuracy: 1e-9)
        XCTAssertEqual(region.span.latitudeDelta, (35.7 - 26.2) * 1.6, accuracy: 1e-9)
        XCTAssertEqual(region.span.longitudeDelta, (139.8 - 127.7) * 1.6, accuracy: 1e-9)
    }

    func testSpanIsCappedForAntipodalPoints() {
        let region = TravelMapGeometry.region(fitting: [
            CLLocationCoordinate2D(latitude: -80, longitude: -170),
            CLLocationCoordinate2D(latitude: 80, longitude: 170),
        ])
        XCTAssertEqual(region.span.latitudeDelta, 170)
        XCTAssertEqual(region.span.longitudeDelta, 350)
    }

    func testCustomPaddingAndMinimumSpan() {
        let region = TravelMapGeometry.region(
            fitting: [CLLocationCoordinate2D(latitude: 23.1, longitude: 121.4)],
            paddingFraction: 0.35,
            minimumSpan: 0.3
        )
        XCTAssertEqual(region.span.latitudeDelta, 0.3, accuracy: 1e-9)
    }

    // MARK: clusterCellDegrees

    func testClusterCellIsOneSixthOfVisibleLongitudeSpan() {
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 25, longitude: 121),
            span: MKCoordinateSpan(latitudeDelta: 12, longitudeDelta: 30)
        )
        XCTAssertEqual(TravelMapGeometry.clusterCellDegrees(for: region), 5, accuracy: 1e-9)
        let tiny = MKCoordinateRegion(center: region.center, span: MKCoordinateSpan(latitudeDelta: 0, longitudeDelta: 0))
        XCTAssertEqual(TravelMapGeometry.clusterCellDegrees(for: tiny), 0.0001, "街道層級不會歸零")
    }

    // MARK: clusterPins

    func testAdjacentCellsAcrossGridLineAreMerged() {
        // 安平 120.16° 與三仙台 121.41° 在 5° 網格落在相鄰兩格（120 的兩側），距離 < 0.8 cell 要併
        let anping = UUID(), sanxiantai = UUID()
        let cells = TravelMapGeometry.clusterPins(
            points: [(id: anping, lat: 22.996, lon: 120.160), (id: sanxiantai, lat: 23.123, lon: 121.410)],
            cellDegrees: 5
        )
        XCTAssertEqual(cells.count, 1)
        XCTAssertEqual(Set(cells[0].ids), Set([anping, sanxiantai]))
        XCTAssertEqual(cells[0].lat, (22.996 + 23.123) / 2, accuracy: 1e-9, "質心＝加權平均")
        XCTAssertEqual(cells[0].lon, (120.160 + 121.410) / 2, accuracy: 1e-9)
    }

    func testFarCellsStaySeparate() {
        let okinawa = UUID(), tokyo = UUID()
        let cells = TravelMapGeometry.clusterPins(
            points: [(id: okinawa, lat: 26.5, lon: 127.8), (id: tokyo, lat: 35.7, lon: 139.8)],
            cellDegrees: 5
        )
        XCTAssertEqual(cells.count, 2)
    }

    func testZeroCellDegreesKeepsEveryPoint() {
        let a = UUID(), b = UUID()
        let cells = TravelMapGeometry.clusterPins(
            points: [(id: a, lat: 26.5, lon: 127.8), (id: b, lat: 26.5001, lon: 127.8001)],
            cellDegrees: 0
        )
        XCTAssertEqual(cells.count, 2, "cellDegrees 0 = 不合併")
    }

    // MARK: contains（可視範圍裁切）

    private func region(_ lat: Double, _ lon: Double, latSpan: Double, lonSpan: Double) -> MKCoordinateRegion {
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
            span: MKCoordinateSpan(latitudeDelta: latSpan, longitudeDelta: lonSpan)
        )
    }

    func testContainsIncludesOneExtraScreenOnEachSide() {
        // 可視 10°×10° 中心 (25, 121)，外擴 1 個 span：緯度 25±15、經度 121±15
        let r = region(25, 121, latSpan: 10, lonSpan: 10)
        XCTAssertTrue(TravelMapGeometry.contains(r, latitude: 25, longitude: 121))
        XCTAssertTrue(TravelMapGeometry.contains(r, latitude: 39.9, longitude: 135.9))
        XCTAssertFalse(TravelMapGeometry.contains(r, latitude: 40.1, longitude: 121))
        XCTAssertFalse(TravelMapGeometry.contains(r, latitude: 25, longitude: 136.1))
    }

    func testContainsWithoutPaddingIsTheVisibleBoxOnly() {
        let r = region(25, 121, latSpan: 10, lonSpan: 10)
        XCTAssertTrue(TravelMapGeometry.contains(r, latitude: 29.9, longitude: 125.9, paddingFraction: 0))
        XCTAssertFalse(TravelMapGeometry.contains(r, latitude: 30.1, longitude: 121, paddingFraction: 0))
    }

    func testContainsWrapsAcrossAntimeridian() {
        // 中心 178°E、跨度 6°：外擴後 178±9 → 169…187 ＝ 169…180 與 -180…-173
        let r = region(0, 178, latSpan: 6, lonSpan: 6)
        XCTAssertTrue(TravelMapGeometry.contains(r, latitude: 0, longitude: -175))
        XCTAssertFalse(TravelMapGeometry.contains(r, latitude: 0, longitude: -170))
    }

    func testWorldWideRegionContainsEverything() {
        let r = region(20, 120, latSpan: 80, lonSpan: 130)
        XCTAssertTrue(TravelMapGeometry.contains(r, latitude: -60, longitude: -60))
    }

    // MARK: TravelText.dateRange

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return calendar
    }()

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    func testDateRangeSameDayWritesOnce() {
        let text = TravelText.dateRange(day(2026, 9, 13), day(2026, 9, 13), calendar: calendar)
        XCTAssertFalse(text.contains("–"), "同一天不畫區間：\(text)")
        XCTAssertTrue(text.contains("2026"))
    }

    func testDateRangeSameYearOmitsSecondYear() {
        let text = TravelText.dateRange(day(2026, 8, 8), day(2026, 8, 10), calendar: calendar)
        let parts = text.components(separatedBy: " – ")
        XCTAssertEqual(parts.count, 2, text)
        XCTAssertTrue(parts[0].contains("2026"))
        XCTAssertFalse(parts[1].contains("2026"), "同年結束日不重複年份：\(text)")
    }

    func testDateRangeAcrossYearsKeepsBothYears() {
        let text = TravelText.dateRange(day(2025, 12, 30), day(2026, 1, 2), calendar: calendar)
        let parts = text.components(separatedBy: " – ")
        XCTAssertEqual(parts.count, 2, text)
        XCTAssertTrue(parts[0].contains("2025"))
        XCTAssertTrue(parts[1].contains("2026"), "跨年結束日也帶年：\(text)")
    }

    // MARK: TravelText.dominantAdminArea（旅程貼紙／群集圖釘標籤共用）

    func testDominantAdminAreaPicksMostCommonAndIgnoresEmpty() throws {
        let trip = TravelTrip(familyId: nil, title: "t")
        let a = TravelPlace(trip: trip, name: "a", adminArea: "沖繩縣")
        let b = TravelPlace(trip: trip, name: "b", adminArea: "沖繩縣")
        let c = TravelPlace(trip: trip, name: "c", adminArea: "東京都")
        let d = TravelPlace(trip: trip, name: "d", adminArea: "")
        XCTAssertEqual(TravelText.dominantAdminArea(in: [a, b, c, d]), "沖繩縣")
        XCTAssertNil(TravelText.dominantAdminArea(in: [d]))
        XCTAssertNil(TravelText.dominantAdminArea(in: []))
    }
}
