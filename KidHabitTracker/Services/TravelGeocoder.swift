import Foundation
import CoreLocation

// MARK: - 旅行回憶：反向地理編碼（1.15）

/// 一個地點的地名資訊（存進 TravelPlace 的四個欄位）。
struct TravelPlaceInfo: Sendable, Equatable {
    /// 地點名（景點／街道／城市，看 placemark 給什麼）。
    var name: String
    /// ISO 3166-1 alpha-2 大寫（"JP"／"TW"）；查不到為 ""。
    var countryCode: String
    /// 一級行政區（沖繩縣／台東縣）。
    var adminArea: String
    /// 市鎮（那霸市／成功鎮）。
    var locality: String

    init(name: String, countryCode: String, adminArea: String, locality: String) {
        self.name = name
        self.countryCode = countryCode.uppercased()
        self.adminArea = adminArea
        self.locality = locality
    }
}

/// CLPlacemark 的欄位子集（值型別，讓 fallback 鏈可以離線單元測試）。
struct TravelPlacemarkFields: Sendable, Equatable {
    var name: String?
    var locality: String?
    var subAdministrativeArea: String?
    var administrativeArea: String?
    var country: String?
    var isoCountryCode: String?

    init(name: String? = nil, locality: String? = nil, subAdministrativeArea: String? = nil,
         administrativeArea: String? = nil, country: String? = nil, isoCountryCode: String? = nil) {
        self.name = name
        self.locality = locality
        self.subAdministrativeArea = subAdministrativeArea
        self.administrativeArea = administrativeArea
        self.country = country
        self.isoCountryCode = isoCountryCode
    }

    init(placemark: CLPlacemark) {
        self.init(
            name: placemark.name,
            locality: placemark.locality,
            subAdministrativeArea: placemark.subAdministrativeArea,
            administrativeArea: placemark.administrativeArea,
            country: placemark.country,
            isoCountryCode: placemark.isoCountryCode
        )
    }
}

extension TravelPlaceInfo {
    /// Fallback 鏈（spec）：
    /// * name ← name ?? locality ?? subAdministrativeArea ?? administrativeArea ?? country
    /// * locality ← locality ?? subAdministrativeArea ?? administrativeArea
    /// * adminArea ← administrativeArea
    /// * countryCode ← isoCountryCode（大寫）
    /// 空字串視同 nil，往下找。
    init(fields: TravelPlacemarkFields) {
        func nonEmpty(_ s: String?) -> String? {
            guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        let locality = nonEmpty(fields.locality)
            ?? nonEmpty(fields.subAdministrativeArea)
            ?? nonEmpty(fields.administrativeArea)
        let name = nonEmpty(fields.name)
            ?? locality
            ?? nonEmpty(fields.country)
        self.init(
            name: name ?? "",
            countryCode: nonEmpty(fields.isoCountryCode) ?? "",
            adminArea: nonEmpty(fields.administrativeArea) ?? "",
            locality: locality ?? ""
        )
    }
}

/// 反向地理編碼後端（測試注入假實作；正式用 `CLReverseGeocodingBackend`）。
protocol TravelReverseGeocoding: Sendable {
    func reverseGeocode(latitude: Double, longitude: Double, locale: Locale) async throws -> TravelPlaceInfo
}

enum TravelGeocoderError: Error, Equatable {
    /// 後端回了空陣列。
    case noResult
    /// 座標超出範圍。
    case invalidCoordinate
}

/// 正式後端：CLGeocoder。
///
/// 為什麼不用 iOS 26 的 MKReverseGeocodingRequest：deployment target 是 iOS 17，
/// CLGeocoder 在 17–27 全部可用；MKReverseGeocodingRequest 的 MKMapItem 拿
/// ISO 國碼的路徑在 26 SDK 還不穩定，而我們最需要的就是國碼。
/// `reverseGeocodeLocation(_:preferredLocale:)` 自 iOS 26 起標 deprecated，
/// 編譯會有一則警告——刻意保留，等 iOS 26 成為最低版本再換。
struct CLReverseGeocodingBackend: TravelReverseGeocoding {
    func reverseGeocode(latitude: Double, longitude: Double, locale: Locale) async throws -> TravelPlaceInfo {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        let geocoder = CLGeocoder()
        let placemarks = try await geocoder.reverseGeocodeLocation(location, preferredLocale: locale)
        guard let placemark = placemarks.first else { throw TravelGeocoderError.noResult }
        return TravelPlaceInfo(fields: TravelPlacemarkFields(placemark: placemark))
    }
}

/// 反向地理編碼的節流＋快取閘門。
///
/// * **一次一個請求**：後端呼叫串成一條鏈，前一個沒回來下一個不出發
///   （CLGeocoder 同時多發會直接丟 error）。
/// * **間隔 ≥ minimumInterval（預設 0.6 秒）**：Apple 的配額很小，匯入一趟 30 張
///   照片聚成 6 個地點也只發 6 次、每次間隔 0.6 秒。
/// * **記憶體快取**：座標四捨五入到 3 位小數（≈110 m）當 key，同一地點的多張
///   照片只查一次；同 key 同時進來的請求共用同一個 in-flight Task。
/// 失敗不快取（下次再試），呼叫端把 TravelPlace.geocodeStatus 標 failed。
actor TravelGeocoder {

    /// 正式單例（CLGeocoder 後端）。
    static let shared = TravelGeocoder()

    private let backend: any TravelReverseGeocoding
    private let minimumInterval: TimeInterval

    private var cache: [String: TravelPlaceInfo] = [:]
    private var inFlight: [String: Task<TravelPlaceInfo, Error>] = [:]
    /// 序列鏈的尾巴：新請求先等它結束。
    private var tail: Task<Void, Never>?
    /// 上一次後端「出發」的時間，節流用。
    private var lastDispatchAt: Date?

    init(backend: any TravelReverseGeocoding = CLReverseGeocodingBackend(),
         minimumInterval: TimeInterval = 0.6) {
        self.backend = backend
        self.minimumInterval = max(0, minimumInterval)
    }

    /// 快取 key：3 位小數（0.001° ≈ 110 m），不同座標的同一景點會命中同一格。
    nonisolated static func cacheKey(latitude: Double, longitude: Double) -> String {
        let lat = (latitude * 1_000).rounded() / 1_000
        let lon = (longitude * 1_000).rounded() / 1_000
        return String(format: "%.3f,%.3f", lat, lon)
    }

    /// 查地名。快取命中立即回；否則排進序列鏈、遵守節流後呼叫後端。
    func lookup(latitude: Double, longitude: Double, locale: Locale = .current) async throws -> TravelPlaceInfo {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw TravelGeocoderError.invalidCoordinate
        }
        let key = Self.cacheKey(latitude: latitude, longitude: longitude)
        if let hit = cache[key] { return hit }
        if let running = inFlight[key] { return try await running.value }

        let previous = tail
        let request = Task<TravelPlaceInfo, Error> {
            await previous?.value
            return try await self.performThrottled(key: key, latitude: latitude, longitude: longitude, locale: locale)
        }
        inFlight[key] = request
        tail = Task { _ = try? await request.value }
        defer { inFlight[key] = nil }
        return try await request.value
    }

    /// 已快取的筆數（測試／診斷）。
    var cachedCount: Int { cache.count }

    /// 清空快取（測試）。
    func removeAllCached() { cache.removeAll() }

    // MARK: - private

    private func performThrottled(key: String, latitude: Double, longitude: Double, locale: Locale) async throws -> TravelPlaceInfo {
        // 排隊期間可能已被同 key 的前一個請求填好。
        if let hit = cache[key] { return hit }
        if let last = lastDispatchAt {
            let wait = minimumInterval - Date().timeIntervalSince(last)
            if wait > 0 {
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
        lastDispatchAt = Date()
        let info = try await backend.reverseGeocode(latitude: latitude, longitude: longitude, locale: locale)
        cache[key] = info
        return info
    }
}
