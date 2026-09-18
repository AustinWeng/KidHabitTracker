import Foundation
import SwiftData

// MARK: - 旅行回憶：移除單張照片／刪除地點（1.15.1）
//
// 地點卡（照片格 ×／contextMenu、全螢幕看圖、「刪除這個地點」）與旅程詳情
// （照片列 contextMenu、左滑刪地點）共用同一支：先算替代封面（只讀 id／
// sortOrder／takenAt，還沒 delete 所以不會碰到已刪 model）→ 刪 model → bump
// place／trip.updatedAt（旅程卡封面 key、迷你地圖快照 key 都吃它）→ save
// （失敗 rollback 再丟出，UI 顯示「移除失敗」）→ 縮圖快取把該 key 的檔案掃掉。
//
// 鐵則：主 context 從頭到尾不碰 imageData；封面重算只讀 sortOrder／takenAt／id。
// 刪掉旅程最後一個地點時旅程保留（時間軸卡顯示「還沒有地點」），不連帶刪旅行。

@MainActor
enum TravelPhotoRemoval {

    /// 移除一張照片。回傳被移除照片的縮圖快取 key（測試與診斷用）。
    /// 1.16：另一位家長可能已經在背景把這張刪掉（引擎的 ModelActor 刪的，主 context 的
    /// 物件失效但 isDeleted 不會變 true）——先用 id 重抓一次，抓不到就什麼都不做。
    @discardableResult
    static func removePhoto(_ photo: TravelPhoto, in context: ModelContext) throws -> String {
        let photoID = photo.id
        guard photoExists(photoID, in: context) else {
            return TravelThumbnailCache.key(id: photoID, updatedAt: .distantPast, imageFetchedAt: nil)
        }
        let key = TravelThumbnailCache.key(id: photo.id, updatedAt: photo.updatedAt, imageFetchedAt: photo.imageFetchedAt)
        let place = photo.place
        let trip = place?.trip
        let now = Date()

        // 替代封面在 delete 之前算好：此時關係陣列還完整，不用靠 SwiftData
        // 「刪除後 inverse 何時更新」的時序（1.13 日記刪照片的教訓）。
        // 外層 nil＝封面不是這張、不用動；內層 nil＝旅程沒有其他照片了。
        var replacementCover: UUID?? = nil
        if let trip, trip.coverPhotoId == photoID {
            replacementCover = .some(firstPhotoID(in: trip, excludingPhotoIDs: [photoID], excludingPlaceID: nil))
        }

        context.delete(photo)
        place?.updatedAt = now
        if let trip {
            trip.updatedAt = now
            if let replacementCover {
                trip.coverPhotoId = replacementCover
            }
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        evictThumbnails([key])
        TravelShareEngine.poke(.localChange)
        return key
    }

    /// 刪除一個地點（cascade 連帶刪照片）。回傳被移除照片的縮圖快取 key 們。
    @discardableResult
    static func removePlace(_ place: TravelPlace, in context: ModelContext) throws -> [String] {
        try removePlaces([place], in: context)
    }

    /// 一次刪除多個地點（左滑／多選共用）：全部 delete → bump 一次 trip.updatedAt
    /// → 單次 save。要嘛全成功、要嘛 rollback 全復原，不會留下半刪狀態。
    /// 地點可以分屬不同旅程（各自重算封面）。回傳所有被移除照片的縮圖快取 key。
    @discardableResult
    static func removePlaces(_ places: [TravelPlace], in context: ModelContext) throws -> [String] {
        // 1.16：遠端已刪的地點（背景 ModelActor 刪掉、主 context 物件失效）不再碰。
        let places = places.filter { placeExists($0.id, in: context) }
        guard !places.isEmpty else { return [] }
        let victimPlaceIDs = Set(places.map(\.id))
        var keys: [String] = []
        var victimPhotoIDsByTrip: [UUID: Set<UUID>] = [:]
        var trips: [UUID: TravelTrip] = [:]
        for place in places {
            let photos = place.photos ?? []
            keys += photos.map { TravelThumbnailCache.key(id: $0.id, updatedAt: $0.updatedAt, imageFetchedAt: $0.imageFetchedAt) }
            if let trip = place.trip {
                trips[trip.id] = trip
                victimPhotoIDsByTrip[trip.id, default: []].formUnion(photos.map(\.id))
            }
        }

        // 替代封面先算好（同 removePhoto：delete 之前關係陣列還完整）。
        var replacementCovers: [UUID: UUID?] = [:]
        for (tripID, trip) in trips {
            let victimPhotoIDs = victimPhotoIDsByTrip[tripID] ?? []
            if let cover = trip.coverPhotoId, victimPhotoIDs.contains(cover) {
                replacementCovers[tripID] = firstPhotoID(
                    in: trip, excludingPhotoIDs: victimPhotoIDs, excludingPlaceIDs: victimPlaceIDs
                )
            }
        }

        for place in places {
            context.delete(place)
        }
        let now = Date()
        for (tripID, trip) in trips {
            trip.updatedAt = now
            if let replacement = replacementCovers[tripID] {
                trip.coverPhotoId = replacement
            }
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        evictThumbnails(keys)
        TravelShareEngine.poke(.localChange)
        return keys
    }

    /// 主 context 用 id 重抓（fetchCount，不 fault 物件）：另一位家長刪掉、引擎在背景
    /// 套用後，主 context 手上的舊物件會失效，寫欄位／delete 在 iOS 18+ 會 trap。
    static func placeExists(_ id: UUID, in context: ModelContext) -> Bool {
        let descriptor = FetchDescriptor<TravelPlace>(predicate: #Predicate { $0.id == id })
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0
    }

    static func photoExists(_ id: UUID, in context: ModelContext) -> Bool {
        let descriptor = FetchDescriptor<TravelPhoto>(predicate: #Predicate { $0.id == id })
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0
    }

    static func tripExists(_ id: UUID, in context: ModelContext) -> Bool {
        let descriptor = FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == id })
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0
    }

    /// 旅程「剩餘」的第一張照片（地點依 visitedAt／sortOrder、照片依 sortOrder／
    /// takenAt，與 TravelTripSaver 補封面時同口徑）。呼叫端在 delete 之前算；
    /// 仍用 id 明確排除被刪的地點／照片，不靠 SwiftData 的時序。
    /// nonisolated（1.16 PR2）：家庭共享引擎在背景 ModelActor 套用遠端刪除時重用
    /// 同一支重算封面——只讀傳入 model 的欄位，呼叫端負責在持有該 model 的
    /// context／actor 上呼叫。
    nonisolated static func firstPhotoID(
        in trip: TravelTrip,
        excludingPhotoIDs: Set<UUID>,
        excludingPlaceID: UUID?
    ) -> UUID? {
        firstPhotoID(
            in: trip,
            excludingPhotoIDs: excludingPhotoIDs,
            excludingPlaceIDs: excludingPlaceID.map { [$0] } ?? []
        )
    }

    nonisolated static func firstPhotoID(
        in trip: TravelTrip,
        excludingPhotoIDs: Set<UUID>,
        excludingPlaceIDs: Set<UUID>
    ) -> UUID? {
        firstPhoto(in: trip, excludingPhotoIDs: excludingPhotoIDs, excludingPlaceIDs: excludingPlaceIDs)?.id
    }

    /// 同 firstPhotoID，回傳照片本身（時間軸封面備援要它的 updatedAt／imageFetchedAt
    /// 當縮圖 key，見 TravelCoverResolver）。記憶體內走 trip.places → photos，
    /// 不用跨兩層 optional 關聯的 #Predicate（SQLite store 會丟 ObjC 例外閃退）。
    /// lazy：逐一走地點、找到第一張就停，不把整趟照片都讀進來排序。
    nonisolated static func firstPhoto(
        in trip: TravelTrip,
        excludingPhotoIDs: Set<UUID> = [],
        excludingPlaceIDs: Set<UUID> = []
    ) -> TravelPhoto? {
        trip.sortedPlaces.lazy
            .filter { !excludingPlaceIDs.contains($0.id) }
            .flatMap(\.sortedPhotos)
            .first { !excludingPhotoIDs.contains($0.id) }
    }

    /// 記憶體與磁碟都在背景清（remove(key:) 整包跑在 Task.detached；NSCache 執行緒
    /// 安全）。刪除前已啟動的縮圖 load 可能在這之後才把 .jpg／.nophoto 寫回去——
    /// key 含已刪照片的 id、之後不會再被查到，功能無害，最多在 Caches 暫留一張
    /// ≤200px 縮圖，等下次進旅行回憶頁的 prune 掃掉。
    /// nonisolated（1.16 PR2）：家庭共享引擎套用遠端刪除／下載完 asset 也用它清。
    nonisolated static func evictThumbnails(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        Task.detached(priority: .utility) {
            for key in keys {
                TravelThumbnailCache.remove(key: key)
            }
        }
    }
}
