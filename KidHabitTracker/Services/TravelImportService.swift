import Foundation
import PhotosUI
import SwiftUI

// MARK: - 旅行回憶：照片匯入服務（1.15）
//
// 「選照片」→ 逐張讀原始 bytes → 讀 EXIF（**壓縮前**）→ 背景壓縮（1600px JPEG）
// → 同日＋2 km 聚類 → 每個 cluster 反向地理編碼 → 回一批**草稿**（值型別，
// 還沒進 SwiftData），讓 TravelTripFormSheet 給家長改名／換地點後再一次寫入。
//
// 併發規則（Swift 6）：class 本身 @MainActor 只做協調與回報進度；讀 EXIF、
// 壓縮、聚類全部在 `Task.detached` 裡跑，跨界只傳 Sendable 值。
// 隱私鐵則：只讀使用者親手選進來的那幾張照片，不需要定位／相簿權限。

/// 一張已壓縮、已讀好 metadata 的草稿照片。
struct TravelDraftPhoto: Identifiable, Sendable {
    let id: UUID
    /// DiaryPhotoCompressor 口徑的 JPEG（長邊 ≤ 1600px，EXIF 已剝掉）。
    var compressed: Data
    /// 拍攝當地牆鐘時間（TravelPhotoMetadata 口徑：以 UTC 字面保存）。
    var takenAtLocal: Date?
    /// 拍攝當地日期 "yyyy-MM-dd"。
    var localDateString: String?
    var latitude: Double?
    var longitude: Double?
}

/// 一個聚類出來的草稿地點（家長可改名、可換地點）。
struct TravelDraftPlace: Identifiable, Sendable {
    let id: UUID
    var name: String
    var countryCode: String
    var adminArea: String
    var locality: String
    var latitude: Double
    var longitude: Double
    /// 造訪日（當地日期的 00:00，Calendar.current）。
    var visitedAt: Date
    var photos: [TravelDraftPhoto]
    var geocodeStatus: TravelGeocodeStatus
}

struct TravelImportResult: Sendable {
    var places: [TravelDraftPlace]
    /// 有照片但沒有座標（沒 GPS 或沒任何 EXIF）——UI 讓家長手動選地點。
    var unlocated: [TravelDraftPhoto]
    /// 讀不到（loadData 失敗／nil）或不是圖片的張數。
    var skipped: Int
}

/// 照片來源抽象：正式用 PhotosPickerItem 包裝，測試注入假資料。
protocol TravelPhotoSource: Sendable {
    func loadData() async throws -> Data?
}

/// PhotosPicker 選到的一張照片。
struct TravelPickerPhotoSource: TravelPhotoSource {
    let item: PhotosPickerItem

    init(_ item: PhotosPickerItem) {
        self.item = item
    }

    func loadData() async throws -> Data? {
        try await item.loadTransferable(type: Data.self)
    }
}

/// 讓正式的節流／快取閘門直接當 `TravelReverseGeocoding` 注入（測試換假的）。
extension TravelGeocoder: TravelReverseGeocoding {
    func reverseGeocode(latitude: Double, longitude: Double, locale: Locale) async throws -> TravelPlaceInfo {
        try await lookup(latitude: latitude, longitude: longitude, locale: locale)
    }
}

@MainActor
final class TravelImportService {

    /// 反向地理編碼失敗（離線、限流）時的地名。（nonisolated：背景 ModelActor
    /// 的 TravelTripSaver 也要用。）
    nonisolated static var unnamedPlaceName: String { String(localized: "未命名地點") }

    private let geocoder: any TravelReverseGeocoding
    private let locale: Locale

    init(geocoder: any TravelReverseGeocoding = TravelGeocoder.shared,
         locale: Locale = TravelImportService.preferredLocale()) {
        self.geocoder = geocoder
        self.locale = locale
    }

    // MARK: - Locale

    /// 地名要用 app 的語言查：Bundle.main.preferredLocalizations.first →
    /// zh → zh_TW、ja → ja_JP、其他 en_US。
    static func preferredLocale() -> Locale {
        locale(forLocalization: Bundle.main.preferredLocalizations.first)
    }

    /// 純函數版（測試對應表）。
    nonisolated static func locale(forLocalization localization: String?) -> Locale {
        let tag = (localization ?? "").lowercased()
        if tag.hasPrefix("zh") { return Locale(identifier: "zh_TW") }
        if tag.hasPrefix("ja") { return Locale(identifier: "ja_JP") }
        return Locale(identifier: "en_US")
    }

    // MARK: - 主流程

    /// 逐張處理；`progress(k, n)` 在開始處理第 k 張（1-based）時回呼，UI 顯示「第 k／n 張」。
    /// 照片讀完後進入反向地理編碼（序列＋0.6 s 節流，cluster 多時會等好幾秒），
    /// `geocodeProgress(k, m)` 在開始查第 k 個地點（1-based）時回呼，UI 可顯示
    /// 「正在找第 k／m 個地方的名字…」免得看起來像卡住。
    func importPhotos(
        _ sources: [any TravelPhotoSource],
        progress: @escaping @MainActor (Int, Int) -> Void,
        geocodeProgress: (@MainActor (Int, Int) -> Void)? = nil
    ) async -> TravelImportResult {
        let total = sources.count
        var photos: [TravelDraftPhoto] = []
        var skipped = 0

        for (index, source) in sources.enumerated() {
            progress(index + 1, total)
            guard let raw = try? await source.loadData(), !raw.isEmpty else {
                skipped += 1
                continue
            }
            guard let draft = await Self.processPhoto(raw) else {
                skipped += 1
                continue
            }
            photos.append(draft)
        }

        let grouped = await Self.groupPhotos(photos)
        let byID = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var places: [TravelDraftPlace] = []
        let clusterCount = grouped.clusters.count
        for (clusterIndex, cluster) in grouped.clusters.enumerated() {
            geocodeProgress?(clusterIndex + 1, clusterCount)
            let clusterPhotos = cluster.itemIds.compactMap { byID[$0] }
            let visitedAt = Self.visitedDate(
                localDateString: cluster.localDate,
                fallback: clusterPhotos.first?.takenAtLocal
            )
            var place = TravelDraftPlace(
                id: UUID(),
                name: Self.unnamedPlaceName,
                countryCode: "",
                adminArea: "",
                locality: "",
                latitude: cluster.centroidLatitude,
                longitude: cluster.centroidLongitude,
                visitedAt: visitedAt,
                photos: clusterPhotos,
                geocodeStatus: .failed
            )
            if let info = try? await geocoder.reverseGeocode(
                latitude: cluster.centroidLatitude,
                longitude: cluster.centroidLongitude,
                locale: locale
            ) {
                let name = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
                place.name = name.isEmpty ? Self.unnamedPlaceName : name
                place.countryCode = info.countryCode
                place.adminArea = info.adminArea
                place.locality = info.locality
                place.geocodeStatus = .done
            }
            places.append(place)
        }

        let unlocated = grouped.unlocated.compactMap { byID[$0] }
        return TravelImportResult(places: places, unlocated: unlocated, skipped: skipped)
    }

    // MARK: - 背景工作（只回傳 Sendable 值）

    /// 讀 EXIF（原始 bytes）→ 壓縮。不是圖片（壓不出來）回 nil。
    nonisolated static func processPhoto(_ raw: Data) async -> TravelDraftPhoto? {
        await Task.detached(priority: .userInitiated) {
            let metadata = TravelPhotoMetadata.extract(from: raw)
            guard let compressed = DiaryPhotoCompressor.compressedPhotoData(from: raw) else { return nil }
            return TravelDraftPhoto(
                id: UUID(),
                compressed: compressed,
                takenAtLocal: metadata?.takenAtLocal,
                localDateString: metadata?.localDateString,
                latitude: metadata?.latitude,
                longitude: metadata?.longitude
            )
        }.value
    }

    /// 先按拍攝時間排（沒時間的排最後、保輸入順序），再同日＋2 km 聚類。
    nonisolated static func groupPhotos(_ photos: [TravelDraftPhoto]) async -> TravelPlaceClustering.Result {
        await Task.detached(priority: .userInitiated) {
            let sorted = sortedByTakenAt(photos)
            let items = sorted.map {
                TravelPlaceClustering.Item(
                    id: $0.id,
                    latitude: $0.latitude,
                    longitude: $0.longitude,
                    localDate: $0.localDateString
                )
            }
            return TravelPlaceClustering.cluster(items)
        }.value
    }

    /// 穩定排序：有拍攝時間的按時間，沒有的排最後（保持輸入順序）。
    nonisolated static func sortedByTakenAt(_ photos: [TravelDraftPhoto]) -> [TravelDraftPhoto] {
        photos.enumerated().sorted { a, b in
            switch (a.element.takenAtLocal, b.element.takenAtLocal) {
            case let (ta?, tb?) where ta != tb: return ta < tb
            case (nil, .some): return false
            case (.some, nil): return true
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// "yyyy-MM-dd" → 該日 00:00（Calendar.current）；解析不到就退回照片的
    /// 拍攝牆鐘日（同樣取 startOfDay），再退回今天。
    nonisolated static func visitedDate(localDateString: String?, fallback: Date?, calendar: Calendar = .current) -> Date {
        if let localDateString {
            let parts = localDateString.split(separator: "-").compactMap { Int($0) }
            if parts.count == 3,
               let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) {
                return calendar.startOfDay(for: date)
            }
        }
        return calendar.startOfDay(for: fallback ?? Date())
    }
}
