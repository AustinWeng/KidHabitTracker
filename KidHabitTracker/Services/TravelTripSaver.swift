import Foundation
import SwiftData
import CoreLocation

// MARK: - 旅行回憶：草稿 → SwiftData（背景 ModelActor，1.15）
//
// 新增旅行 sheet 的儲存最多一次寫入 40 筆 TravelPhoto（每筆 0.3–0.6 MB 的
// externalStorage blob，合計 ~20 MB）：SQLite 寫入＋外部 blob 落地＋CloudKit
// 鏡射排程若全在主執行緒做，實機會凍 100–500 ms。這裡把 TravelPlace／
// TravelPhoto 的建立與 save 搬到 @ModelActor 的背景 context；跨界只傳
// Sendable 的草稿值型別與 trip 的 PersistentIdentifier。
//
// 主 context 那邊：呼叫端先把旅行本體（標題／日期／參加者）存好、拿到
// persistentModelID，再交給這裡；背景 save 後 mainContext 會收到同 container
// 的變更合併，@Query／trip.places 自動更新。

enum TravelTripSaverError: Error, Equatable {
    /// 背景 context 找不到這趟旅行（主 context 尚未 save，或已被刪）。
    case tripNotFound
}

@ModelActor
actor TravelTripSaver {

    /// 這次寫入的筆數（UI 不顯示，測試與診斷用）。
    struct Summary: Sendable, Equatable {
        let placeCount: Int
        let photoCount: Int
        /// 這次若補上了封面照片，其 TravelPhoto.id。
        let coverPhotoId: UUID?
    }

    /// 把草稿地點（含照片）寫進 `tripID`（TravelTrip.id）那趟旅行。地點 sortOrder
    /// 接在既有地點之後；旅行沒有封面時用第一張新照片當封面；有寫入才 bump
    /// trip.updatedAt。失敗會 rollback 背景 context 再丟出。
    ///
    /// 用 UUID fetch 而不是 `self[persistentModelID, as:]`：旅行若在主 context
    /// save 之後、背景寫入之前被刪，subscript 會直接 trap（backing data 找不到），
    /// fetch 只會回空陣列 → 丟 tripNotFound。
    func save(tripID: UUID, drafts: [TravelDraftPlace]) throws -> Summary {
        var descriptor = FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == tripID })
        descriptor.fetchLimit = 1
        guard let trip = try modelContext.fetch(descriptor).first else {
            throw TravelTripSaverError.tripNotFound
        }
        var sortOrder = trip.placeCount
        var photoCount = 0
        var firstPhotoID: UUID?
        for draft in drafts {
            let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let place = TravelPlace(
                trip: trip,
                name: trimmedName.isEmpty ? TravelImportService.unnamedPlaceName : trimmedName,
                countryCode: draft.countryCode,
                adminArea: draft.adminArea,
                locality: draft.locality,
                visitedAt: draft.visitedAt,
                sortOrder: sortOrder,
                geocodeStatus: draft.geocodeStatus
            )
            place.setCoordinate(CLLocationCoordinate2D(latitude: draft.latitude, longitude: draft.longitude))
            sortOrder += 1
            modelContext.insert(place)
            for (index, photo) in draft.photos.enumerated() {
                let stored = TravelPhoto(
                    place: place,
                    imageData: photo.compressed,
                    takenAt: photo.takenAtLocal,
                    latitude: photo.latitude,
                    longitude: photo.longitude,
                    sortOrder: index
                )
                modelContext.insert(stored)
                if firstPhotoID == nil { firstPhotoID = stored.id }
                photoCount += 1
            }
        }
        var assignedCover: UUID?
        if trip.coverPhotoId == nil, let firstPhotoID {
            trip.coverPhotoId = firstPhotoID
            assignedCover = firstPhotoID
        }
        if !drafts.isEmpty { trip.updatedAt = Date() }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        // 1.16：存檔成功 → 家庭共享引擎排一輪 push（5 秒 debounce；單元測試與
        // 模擬器在 poke 裡就被擋掉）。
        TravelShareEngine.poke(.localChange)
        return Summary(placeCount: drafts.count, photoCount: photoCount, coverPhotoId: assignedCover)
    }
}
