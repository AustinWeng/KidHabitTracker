import XCTest
import CoreLocation
@testable import KidHabitTracker

/// 1.15 旅行回憶 — 反向地理編碼閘門（TravelGeocoder）：
/// 注入假後端，驗快取命中（同座標只呼叫一次）、同 key 併發共用一次呼叫、
/// 一次一個＋節流、失敗不快取，以及 placemark 欄位 fallback 鏈（純函數）。
@MainActor
final class TravelGeocoderTests: XCTestCase {

    /// 假後端：記錄每次呼叫（座標、locale、時間），可設定固定結果或丟錯。
    private actor FakeBackend: TravelReverseGeocoding {
        struct Call: Sendable {
            let latitude: Double
            let longitude: Double
            let localeIdentifier: String
            let at: Date
        }

        private(set) var calls: [Call] = []
        private(set) var maxConcurrent = 0
        private var active = 0
        var result: TravelPlaceInfo
        var errorToThrow: TravelGeocoderError?
        /// 模擬網路延遲（讓併發真的有機會重疊）。
        var latency: TimeInterval = 0.01

        init(result: TravelPlaceInfo) {
            self.result = result
        }

        func setError(_ error: TravelGeocoderError?) { errorToThrow = error }
        func setLatency(_ seconds: TimeInterval) { latency = seconds }

        func reverseGeocode(latitude: Double, longitude: Double, locale: Locale) async throws -> TravelPlaceInfo {
            active += 1
            maxConcurrent = max(maxConcurrent, active)
            calls.append(Call(latitude: latitude, longitude: longitude, localeIdentifier: locale.identifier, at: Date()))
            defer { active -= 1 }
            if latency > 0 {
                try await Task.sleep(nanoseconds: UInt64(latency * 1_000_000_000))
            }
            if let errorToThrow { throw errorToThrow }
            return result
        }
    }

    private let okinawa = TravelPlaceInfo(name: "沖縄美ら海水族館", countryCode: "JP", adminArea: "沖縄県", locality: "本部町")
    private let locale = Locale(identifier: "zh-Hant-TW")

    // MARK: - 快取

    func testSameCoordinateHitsBackendOnlyOnce() async throws {
        let backend = FakeBackend(result: okinawa)
        let geocoder = TravelGeocoder(backend: backend, minimumInterval: 0)

        let first = try await geocoder.lookup(latitude: 26.694, longitude: 127.878, locale: locale)
        let second = try await geocoder.lookup(latitude: 26.694, longitude: 127.878, locale: locale)
        // 3 位小數內的鄰近座標命中同一格
        let nearby = try await geocoder.lookup(latitude: 26.6941, longitude: 127.8779, locale: locale)

        XCTAssertEqual(first, okinawa)
        XCTAssertEqual(second, okinawa)
        XCTAssertEqual(nearby, okinawa)
        let calls = await backend.calls
        XCTAssertEqual(calls.count, 1, "同座標／鄰近座標只呼叫後端一次")
        XCTAssertEqual(calls[0].localeIdentifier, "zh-Hant-TW")
        let cached = await geocoder.cachedCount
        XCTAssertEqual(cached, 1)

        // 座標差超過 0.001° 是另一格
        _ = try await geocoder.lookup(latitude: 26.505, longitude: 127.851, locale: locale)
        let callsAfter = await backend.calls.count
        XCTAssertEqual(callsAfter, 2)
    }

    func testConcurrentLookupsForSameKeyShareOneBackendCall() async throws {
        let backend = FakeBackend(result: okinawa)
        await backend.setLatency(0.05)
        let geocoder = TravelGeocoder(backend: backend, minimumInterval: 0)
        let locale = self.locale

        let results = try await withThrowingTaskGroup(of: TravelPlaceInfo.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await geocoder.lookup(latitude: 26.694, longitude: 127.878, locale: locale)
                }
            }
            var out: [TravelPlaceInfo] = []
            for try await r in group { out.append(r) }
            return out
        }
        XCTAssertEqual(results.count, 5)
        XCTAssertTrue(results.allSatisfy { $0 == okinawa })
        let calls = await backend.calls.count
        XCTAssertEqual(calls, 1, "5 個併發同 key 請求共用一次後端呼叫")
    }

    // MARK: - 一次一個＋節流

    func testDistinctKeysAreSerializedAndThrottled() async throws {
        let backend = FakeBackend(result: okinawa)
        await backend.setLatency(0.01)
        let interval: TimeInterval = 0.08
        let geocoder = TravelGeocoder(backend: backend, minimumInterval: interval)
        let locale = self.locale
        let coordinates: [(Double, Double)] = [(26.694, 127.878), (26.505, 127.851), (26.215, 127.687)]

        let started = Date()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (lat, lon) in coordinates {
                group.addTask { _ = try await geocoder.lookup(latitude: lat, longitude: lon, locale: locale) }
            }
            try await group.waitForAll()
        }
        let elapsed = Date().timeIntervalSince(started)

        let calls = await backend.calls
        let maxConcurrent = await backend.maxConcurrent
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(maxConcurrent, 1, "後端同時最多一個請求")
        // 三次出發彼此間隔 ≥ interval（留 10 ms 時鐘誤差）
        let gaps = zip(calls.dropFirst(), calls).map { $0.at.timeIntervalSince($1.at) }
        for gap in gaps {
            XCTAssertGreaterThanOrEqual(gap, interval - 0.01, "節流間隔不足：\(gap)")
        }
        XCTAssertGreaterThanOrEqual(elapsed, interval * 2 - 0.02, "三個請求至少要等兩個間隔")
    }

    // MARK: - 失敗與參數檢查

    func testFailureIsNotCachedAndRetriesNextTime() async throws {
        let backend = FakeBackend(result: okinawa)
        await backend.setError(.noResult)
        let geocoder = TravelGeocoder(backend: backend, minimumInterval: 0)

        do {
            _ = try await geocoder.lookup(latitude: 26.694, longitude: 127.878, locale: locale)
            XCTFail("應丟出 noResult")
        } catch let error as TravelGeocoderError {
            XCTAssertEqual(error, .noResult)
        }
        let cachedAfterFailure = await geocoder.cachedCount
        XCTAssertEqual(cachedAfterFailure, 0, "失敗不快取")

        await backend.setError(nil)
        let info = try await geocoder.lookup(latitude: 26.694, longitude: 127.878, locale: locale)
        XCTAssertEqual(info, okinawa)
        let calls = await backend.calls.count
        XCTAssertEqual(calls, 2, "失敗後下一次要重打")
    }

    func testInvalidCoordinateThrowsWithoutCallingBackend() async throws {
        let backend = FakeBackend(result: okinawa)
        let geocoder = TravelGeocoder(backend: backend, minimumInterval: 0)
        do {
            _ = try await geocoder.lookup(latitude: 91, longitude: 0, locale: locale)
            XCTFail("緯度 91 應丟 invalidCoordinate")
        } catch let error as TravelGeocoderError {
            XCTAssertEqual(error, .invalidCoordinate)
        }
        let calls = await backend.calls.count
        XCTAssertEqual(calls, 0)
    }

    func testCacheKeyRoundsToThreeDecimals() {
        XCTAssertEqual(TravelGeocoder.cacheKey(latitude: 26.694, longitude: 127.878), "26.694,127.878")
        XCTAssertEqual(TravelGeocoder.cacheKey(latitude: 26.6941, longitude: 127.8779), "26.694,127.878")
        XCTAssertEqual(TravelGeocoder.cacheKey(latitude: -33.8568, longitude: 151.2153), "-33.857,151.215")
        XCTAssertNotEqual(TravelGeocoder.cacheKey(latitude: 26.694, longitude: 127.878),
                          TravelGeocoder.cacheKey(latitude: 26.695, longitude: 127.878))
    }

    // MARK: - fallback 鏈（純函數）

    func testPlacemarkFallbackChain() {
        // 全欄位齊：name 用 placemark.name
        let full = TravelPlaceInfo(fields: TravelPlacemarkFields(
            name: "沖縄美ら海水族館", locality: "本部町", subAdministrativeArea: "国頭郡",
            administrativeArea: "沖縄県", country: "日本", isoCountryCode: "jp"))
        XCTAssertEqual(full, TravelPlaceInfo(name: "沖縄美ら海水族館", countryCode: "JP", adminArea: "沖縄県", locality: "本部町"))
        XCTAssertEqual(full.countryCode, "JP", "ISO 國碼大寫")

        // 沒 name、沒 locality → name 與 locality 都退到 subAdministrativeArea
        let noName = TravelPlaceInfo(fields: TravelPlacemarkFields(
            name: nil, locality: nil, subAdministrativeArea: "国頭郡",
            administrativeArea: "沖縄県", country: "日本", isoCountryCode: "JP"))
        XCTAssertEqual(noName.name, "国頭郡")
        XCTAssertEqual(noName.locality, "国頭郡")
        XCTAssertEqual(noName.adminArea, "沖縄県")

        // 只有 administrativeArea → name／locality 都是它
        let onlyAdmin = TravelPlaceInfo(fields: TravelPlacemarkFields(administrativeArea: "台東縣", country: "台灣", isoCountryCode: "TW"))
        XCTAssertEqual(onlyAdmin.name, "台東縣")
        XCTAssertEqual(onlyAdmin.locality, "台東縣")
        XCTAssertEqual(onlyAdmin.adminArea, "台東縣")

        // 只有 country → name 是國名、locality／adminArea 空
        let onlyCountry = TravelPlaceInfo(fields: TravelPlacemarkFields(country: "日本", isoCountryCode: "JP"))
        XCTAssertEqual(onlyCountry, TravelPlaceInfo(name: "日本", countryCode: "JP", adminArea: "", locality: ""))

        // 空字串視同 nil
        let blanks = TravelPlaceInfo(fields: TravelPlacemarkFields(name: "  ", locality: "", subAdministrativeArea: "成功鎮", isoCountryCode: ""))
        XCTAssertEqual(blanks.name, "成功鎮")
        XCTAssertEqual(blanks.countryCode, "")

        // 什麼都沒有 → 全空（不 crash）
        XCTAssertEqual(TravelPlaceInfo(fields: TravelPlacemarkFields()), TravelPlaceInfo(name: "", countryCode: "", adminArea: "", locality: ""))
    }
}
