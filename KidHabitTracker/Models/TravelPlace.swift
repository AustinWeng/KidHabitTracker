import Foundation
import CoreLocation
import SwiftData

/// 1.15 旅行回憶：旅行中的一個地點（地名＋行政區＋座標＋當地日期＋
/// 「第一次」標籤＋一句話回憶＋照片）。同步鐵則見 TravelTrip.swift 檔頭
/// —— 只走私有庫鏡射，絕不進家庭公有快照。
///
/// CloudKit 鐵則：全欄位 optional 或帶 default、關係 optional。
/// 座標拆 latitude／longitude 兩個 Double ＋ hasCoordinate 旗標，
/// 不存 transformable struct（CloudKit 相容性）。
@Model
final class TravelPlace {
    var id: UUID = UUID()
    var trip: TravelTrip?
    var name: String = ""
    /// ISO 3166-1 alpha-2，一律大寫（init 正規化）；"" = 未知。
    var countryCode: String = ""
    /// 一級行政區（縣／都道府縣／州）。
    var adminArea: String = ""
    /// 市鎮（locality）；空則 UI 用 `displayRegion` 退回 adminArea。
    var locality: String = ""
    var latitude: Double = 0
    var longitude: Double = 0
    var hasCoordinate: Bool = false
    /// 造訪的當地日期（startOfDay）。
    var visitedAt: Date = Date()
    /// 同一天多個地點時的手動排序。
    var sortOrder: Int = 0
    /// 反向地理編碼狀態 raw 字串（`TravelGeocodeStatus`）。存 raw 以免
    /// 未來新值弄壞舊列 decode（同 DiaryEntry.mood 慣例）。
    var geocodeStatusRaw: String = "pending"
    /// 「第一次」標籤逗號串（例：「第一次看鯨鯊,第一次搭飛機」）。
    var firstTags: String = ""
    /// 一句話回憶。
    var quote: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \TravelPhoto.place)
    var photos: [TravelPhoto]? = nil

    /// Typed view over `geocodeStatusRaw`；未知 raw 值視為 pending。
    @Transient
    var geocodeStatus: TravelGeocodeStatus {
        get { TravelGeocodeStatus(rawValue: geocodeStatusRaw) ?? .pending }
        set { geocodeStatusRaw = newValue.rawValue }
    }

    /// 座標；hasCoordinate 為 false 時回 nil（避免 (0, 0) 幾內亞灣假座標）。
    var coordinate: CLLocationCoordinate2D? {
        guard hasCoordinate else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// 顯示用行政區：locality 空則退回 adminArea。
    var displayRegion: String {
        locality.isEmpty ? adminArea : locality
    }

    /// 「第一次」標籤陣列視圖（trim、去空、去重）。
    var firstTagList: [String] {
        TravelPlace.decodeTags(firstTags)
    }

    /// 照片依 sortOrder → takenAt → id 排序。
    var sortedPhotos: [TravelPhoto] {
        (photos ?? []).sorted { a, b in
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            let ta = a.takenAt ?? .distantFuture
            let tb = b.takenAt ?? .distantFuture
            if ta != tb { return ta < tb }
            return a.id.uuidString < b.id.uuidString
        }
    }

    init(
        trip: TravelTrip?,
        name: String = "",
        countryCode: String = "",
        adminArea: String = "",
        locality: String = "",
        latitude: Double? = nil,
        longitude: Double? = nil,
        visitedAt: Date = Date(),
        sortOrder: Int = 0,
        geocodeStatus: TravelGeocodeStatus = .pending,
        firstTags: [String] = [],
        quote: String = ""
    ) {
        self.id = UUID()
        self.trip = trip
        self.name = name
        self.countryCode = TravelPlace.normalizeCountryCode(countryCode)
        self.adminArea = adminArea
        self.locality = locality
        if let latitude, let longitude {
            self.latitude = latitude
            self.longitude = longitude
            self.hasCoordinate = true
        } else {
            self.latitude = 0
            self.longitude = 0
            self.hasCoordinate = false
        }
        self.visitedAt = Calendar.current.startOfDay(for: visitedAt)
        self.sortOrder = sortOrder
        self.geocodeStatusRaw = geocodeStatus.rawValue
        self.firstTags = TravelPlace.encodeTags(firstTags)
        self.quote = quote
        self.createdAt = Date()
        self.updatedAt = Date()
    }

    /// 設定／清除座標（nil = 清除）。
    func setCoordinate(_ coordinate: CLLocationCoordinate2D?) {
        if let coordinate {
            latitude = coordinate.latitude
            longitude = coordinate.longitude
            hasCoordinate = true
        } else {
            latitude = 0
            longitude = 0
            hasCoordinate = false
        }
    }

    /// 覆寫「第一次」標籤（trim、去空、去重、保序）。
    func setFirstTags(_ tags: [String]) {
        firstTags = TravelPlace.encodeTags(tags)
    }

    static func normalizeCountryCode(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    static func encodeTags(_ tags: [String]) -> String {
        var seen = Set<String>()
        return tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: ",")
    }

    static func decodeTags(_ raw: String) -> [String] {
        var seen = Set<String>()
        return raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// 地點的反向地理編碼狀態。raw value 即 `TravelPlace.geocodeStatusRaw` 存的字串。
enum TravelGeocodeStatus: String, Codable, CaseIterable {
    /// 還沒查（或排隊中）。
    case pending
    /// 已由 TravelGeocoder 自動填好地名／行政區。
    case done
    /// 使用者手動輸入或改過地名，之後不再自動覆寫。
    case manual
    /// 查詢失敗（離線、限流等），可重試。
    case failed
}
