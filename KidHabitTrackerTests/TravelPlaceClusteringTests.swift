import XCTest
@testable import KidHabitTracker

/// 1.15 旅行回憶 — 照片聚類（TravelPlaceClustering，純函數）：
/// 同日 ≤2 km 歸一個地點、跨日分開、沒座標進 unlocated、single-linkage 串接、
/// 地圖網格合併。
@MainActor
final class TravelPlaceClusteringTests: XCTestCase {

    private typealias Item = TravelPlaceClustering.Item

    // 美麗海水族館一帶（沖繩）
    private let aquarium = (lat: 26.694, lon: 127.878)

    private func item(_ lat: Double?, _ lon: Double?, _ date: String?, id: UUID = UUID()) -> Item {
        Item(id: id, latitude: lat, longitude: lon, localDate: date)
    }

    // MARK: - cluster

    func testThreePhotosWithinOneKilometerOnSameDayFormOneCluster() {
        // 0.005° 緯度 ≈ 550 m；三張都在 1 km 內
        let a = item(aquarium.lat, aquarium.lon, "2025-07-21")
        let b = item(aquarium.lat + 0.005, aquarium.lon, "2025-07-21")
        let c = item(aquarium.lat, aquarium.lon + 0.005, "2025-07-21")
        let result = TravelPlaceClustering.cluster([a, b, c])

        XCTAssertEqual(result.clusters.count, 1)
        XCTAssertTrue(result.unlocated.isEmpty)
        let cluster = result.clusters[0]
        XCTAssertEqual(cluster.itemIds, [a.id, b.id, c.id], "依輸入順序")
        XCTAssertEqual(cluster.localDate, "2025-07-21")
        XCTAssertEqual(cluster.centroidLatitude, aquarium.lat + 0.005 / 3, accuracy: 1e-9)
        XCTAssertEqual(cluster.centroidLongitude, aquarium.lon + 0.005 / 3, accuracy: 1e-9)
    }

    func testSamePlaceOnDifferentDaysSplitsIntoTwoClusters() {
        let day1 = item(aquarium.lat, aquarium.lon, "2025-07-21")
        let day2 = item(aquarium.lat, aquarium.lon, "2025-07-22")
        let day1b = item(aquarium.lat + 0.001, aquarium.lon, "2025-07-21")
        let result = TravelPlaceClustering.cluster([day2, day1, day1b])

        XCTAssertEqual(result.clusters.count, 2)
        // 依日期排序：07-21 先
        XCTAssertEqual(result.clusters[0].localDate, "2025-07-21")
        XCTAssertEqual(Set(result.clusters[0].itemIds), Set([day1.id, day1b.id]))
        XCTAssertEqual(result.clusters[1].localDate, "2025-07-22")
        XCTAssertEqual(result.clusters[1].itemIds, [day2.id])
    }

    func testPhotosWithoutCoordinatesGoToUnlocated() {
        let located = item(aquarium.lat, aquarium.lon, "2025-07-21")
        let noCoord = item(nil, nil, "2025-07-21")
        let halfCoord = item(aquarium.lat, nil, "2025-07-21")
        let result = TravelPlaceClustering.cluster([noCoord, located, halfCoord])

        XCTAssertEqual(result.clusters.count, 1)
        XCTAssertEqual(result.clusters[0].itemIds, [located.id])
        XCTAssertEqual(result.unlocated, [noCoord.id, halfCoord.id], "依輸入順序")

        let none = TravelPlaceClustering.cluster([noCoord])
        XCTAssertTrue(none.clusters.isEmpty)
        XCTAssertEqual(none.unlocated, [noCoord.id])
        XCTAssertEqual(TravelPlaceClustering.cluster([]), TravelPlaceClustering.Result(clusters: [], unlocated: []))
    }

    func testFarApartOnSameDaySplitsButLargerRadiusMerges() {
        // 淺草寺 ↔ 上野動物園 ≈ 2.3 km
        let sensoji = item(35.7148, 139.7967, "2026-03-29")
        let ueno = item(35.7166, 139.7714, "2026-03-29")
        let distance = TravelPlaceClustering.distanceMeters(lat1: 35.7148, lon1: 139.7967, lat2: 35.7166, lon2: 139.7714)
        XCTAssertGreaterThan(distance, 2_000)
        XCTAssertLessThan(distance, 3_000)

        XCTAssertEqual(TravelPlaceClustering.cluster([sensoji, ueno]).clusters.count, 2, "預設 2 km：分開")
        XCTAssertEqual(TravelPlaceClustering.cluster([sensoji, ueno], maxDistanceMeters: 3_000).clusters.count, 1)
    }

    func testSingleLinkageChainsThroughIntermediatePhoto() {
        // A–B 1.5 km、B–C 1.5 km、A–C 3 km：沿街走拍 → 一個地點
        let base = 26.694
        let a = item(base, 127.878, "2025-07-21")
        let b = item(base + 0.0135, 127.878, "2025-07-21")      // ≈1.5 km
        let c = item(base + 0.0270, 127.878, "2025-07-21")      // ≈3.0 km from a
        XCTAssertLessThan(TravelPlaceClustering.distanceMeters(lat1: base, lon1: 127.878, lat2: base + 0.0135, lon2: 127.878), 2_000)
        XCTAssertGreaterThan(TravelPlaceClustering.distanceMeters(lat1: base, lon1: 127.878, lat2: base + 0.0270, lon2: 127.878), 2_000)

        let result = TravelPlaceClustering.cluster([c, a, b])
        XCTAssertEqual(result.clusters.count, 1)
        XCTAssertEqual(Set(result.clusters[0].itemIds), Set([a.id, b.id, c.id]))
    }

    func testPhotosWithoutLocalDateClusterTogetherAndSortLast() {
        let dated = item(aquarium.lat, aquarium.lon, "2025-07-21")
        let undated1 = item(aquarium.lat, aquarium.lon, nil)
        let undated2 = item(aquarium.lat + 0.001, aquarium.lon, nil)
        let result = TravelPlaceClustering.cluster([undated1, dated, undated2])
        XCTAssertEqual(result.clusters.count, 2)
        XCTAssertEqual(result.clusters[0].localDate, "2025-07-21")
        XCTAssertNil(result.clusters[1].localDate)
        XCTAssertEqual(result.clusters[1].itemIds, [undated1.id, undated2.id])
    }

    // MARK: - gridClusters

    func testGridClustersMergePointsInSameCell() {
        let a = UUID(), b = UUID(), c = UUID()
        let points = [
            (id: a, lat: 26.6941, lon: 127.8781),
            (id: b, lat: 26.6949, lon: 127.8789),   // 同一格（0.01°）
            (id: c, lat: 35.7148, lon: 139.7967),   // 東京，另一格
        ]
        let cells = TravelPlaceClustering.gridClusters(points: points, cellDegrees: 0.01)
        XCTAssertEqual(cells.count, 2)
        // 依（緯度列、經度欄）排序：沖繩先
        XCTAssertEqual(Set(cells[0].ids), Set([a, b]))
        XCTAssertEqual(cells[0].lat, (26.6941 + 26.6949) / 2, accuracy: 1e-9)
        XCTAssertEqual(cells[0].lon, (127.8781 + 127.8789) / 2, accuracy: 1e-9)
        XCTAssertEqual(cells[1].ids, [c])

        // 格子放大到 10°：全部合成一格
        XCTAssertEqual(TravelPlaceClustering.gridClusters(points: points, cellDegrees: 20).count, 1)
        // cellDegrees ≤ 0：不合併
        XCTAssertEqual(TravelPlaceClustering.gridClusters(points: points, cellDegrees: 0).count, 3)
        XCTAssertTrue(TravelPlaceClustering.gridClusters(points: [], cellDegrees: 0.01).isEmpty)
    }

    // MARK: - distance

    func testHaversineDistanceSanity() {
        XCTAssertEqual(TravelPlaceClustering.distanceMeters(lat1: 0, lon1: 0, lat2: 0, lon2: 1), 111_195, accuracy: 50)
        XCTAssertEqual(TravelPlaceClustering.distanceMeters(lat1: 26.694, lon1: 127.878, lat2: 26.694, lon2: 127.878), 0)
        // 台北 101 ↔ 東京鐵塔 ≈ 2,100 km
        let taipeiTokyo = TravelPlaceClustering.distanceMeters(lat1: 25.0340, lon1: 121.5645, lat2: 35.6586, lon2: 139.7454)
        XCTAssertEqual(taipeiTokyo, 2_100_000, accuracy: 30_000)
    }
}
