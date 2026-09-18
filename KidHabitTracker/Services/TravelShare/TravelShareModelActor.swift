import Foundation
import SwiftData

// MARK: - 旅行回憶家庭共享：SwiftData 存取（1.16 PR2，背景 ModelActor）
//
// 引擎所有碰 Travel store 的動作都在這裡的背景 context 做：讀本機快照（DTO）、
// 套用 pull 計畫（刪除→upsert→封面修正）、push 前把 imageData 落成暫存檔、
// 下載完的 asset 寫回 imageData。跨 actor 只傳 Sendable 值型別。
//
// 鐵則：
// * imageData 只在這個 actor 讀寫（主 context 永遠不碰）。
// * 套用遠端變更**不 bump updatedAt**（它是 LWW 時鐘：bump 會造成假衝突與回推）。
// * 下載 asset 只改 imageData／imageFetchedAt，同樣不動 updatedAt；縮圖快取 key
//   帶 updatedAt，所以引擎拿回傳的 key 清掉「讀不到」標記讓 UI 重做縮圖。

@ModelActor
actor TravelShareModelActor {

    struct ApplyResult: Sendable, Equatable {
        var upsertedIDs: [String] = []
        var deletedIDs: [String] = []
        /// 被刪照片（含 cascade）的縮圖快取 key，引擎在背景清。
        var evictedThumbnailKeys: [String] = []
        /// plan.assetDownloads 裡套用後本機真的存在的照片。
        var assetDownloads: [String] = []
    }

    // MARK: 快照

    /// 本機全部旅行／地點／照片的 DTO（不含 asset）。孤兒地點／照片略過。
    /// 1.16 PR2 之前建的照片沒有 imageFetchedAt：這裡讀一次 blob 補上（=createdAt，
    /// 不 bump updatedAt），之後 `hasImage` 就不必再碰 imageData。
    func snapshot(familyCode: String) throws -> TravelShareLocalSnapshot {
        let trips = try modelContext.fetch(FetchDescriptor<TravelTrip>())
        let places = try modelContext.fetch(FetchDescriptor<TravelPlace>())
        let photos = try modelContext.fetch(FetchDescriptor<TravelPhoto>())
        var backfilled = false
        for photo in photos where photo.imageFetchedAt == nil && photo.imageData != nil {
            photo.imageFetchedAt = photo.createdAt
            backfilled = true
        }
        if backfilled {
            do {
                try modelContext.save()
            } catch {
                modelContext.rollback()
                throw error
            }
        }
        return TravelShareLocalSnapshot(
            trips: trips.map { TravelShareCodec.dto(from: $0, familyCode: familyCode) },
            places: places.compactMap { TravelShareCodec.dto(from: $0) },
            photos: photos.compactMap { TravelShareCodec.dto(from: $0, assetFileURL: nil) }
        )
    }

    // MARK: 套用 pull 計畫

    func apply(_ plan: TravelSharePullPlan) throws -> ApplyResult {
        var result = ApplyResult()
        let familyId = try modelContext.fetch(FetchDescriptor<Family>()).first?.id

        // ---- 1. 刪除永遠贏 -------------------------------------------------
        // 先把受影響旅程的「被刪照片／地點 id」收齊（此時關係陣列還完整），刪完再
        // 用 id 明確排除重算封面——同 TravelPhotoRemoval，不靠 SwiftData 的時序。
        var keys: [String] = []
        var victimPhotoIDsByTrip: [UUID: Set<UUID>] = [:]
        var victimPlaceIDsByTrip: [UUID: Set<UUID>] = [:]
        var affectedTrips: [UUID: TravelTrip] = [:]
        var victims: [any PersistentModel] = []
        for deletion in plan.deletes {
            guard let uuid = UUID(uuidString: deletion.id) else {
                result.deletedIDs.append(deletion.id)
                continue
            }
            if let trip = try fetchTrip(uuid) {
                keys += (trip.places ?? []).flatMap { $0.photos ?? [] }.map(Self.thumbnailKey)
                victims.append(trip)
            } else if let place = try fetchPlace(uuid) {
                let photos = place.photos ?? []
                keys += photos.map(Self.thumbnailKey)
                if let trip = place.trip {
                    affectedTrips[trip.id] = trip
                    victimPlaceIDsByTrip[trip.id, default: []].insert(place.id)
                    victimPhotoIDsByTrip[trip.id, default: []].formUnion(photos.map(\.id))
                }
                victims.append(place)
            } else if let photo = try fetchPhoto(uuid) {
                keys.append(Self.thumbnailKey(photo))
                if let trip = photo.place?.trip {
                    affectedTrips[trip.id] = trip
                    victimPhotoIDsByTrip[trip.id, default: []].insert(photo.id)
                }
                victims.append(photo)
            }
            // 本機本來就沒有 → 也算套用完成。
            result.deletedIDs.append(deletion.id)
        }
        for victim in victims {
            modelContext.delete(victim)
        }
        // 封面指到被刪的照片 → 換剩下的第一張（不 bump updatedAt；若同批有旅程
        // upsert，下面會再以遠端值覆蓋）。
        for (tripID, trip) in affectedTrips {
            let victimPhotos = victimPhotoIDsByTrip[tripID] ?? []
            if let cover = trip.coverPhotoId, victimPhotos.contains(cover) {
                trip.coverPhotoId = TravelPhotoRemoval.firstPhotoID(
                    in: trip,
                    excludingPhotoIDs: victimPhotos,
                    excludingPlaceIDs: victimPlaceIDsByTrip[tripID] ?? []
                )
            }
        }

        // ---- 2. upsert（trips → places → photos；Reference 目標先到）--------
        for record in plan.upserts {
            switch record {
            case .trip(let dto):
                guard let uuid = UUID(uuidString: dto.id) else { continue }
                let trip: TravelTrip
                if let existing = try fetchTrip(uuid) {
                    trip = existing
                } else {
                    trip = TravelTrip(familyId: familyId)
                    trip.id = uuid
                    modelContext.insert(trip)
                }
                trip.title = dto.title
                trip.startDate = dto.startDate
                trip.endDate = dto.endDate
                trip.note = dto.note
                trip.participantIds = dto.participantIds
                trip.coverPhotoId = dto.coverPhotoId.flatMap { UUID(uuidString: $0) }
                trip.createdAt = dto.createdAt
                trip.updatedAt = dto.updatedAt
                if trip.familyId == nil { trip.familyId = familyId }
            case .place(let dto):
                // 父旅程還沒到（同批一定先套 trip；真的沒有＝父已被刪，deleteSelf 會
                // 把這筆也刪掉、之後收到 deletion）→ 略過，不留孤兒。
                guard let uuid = UUID(uuidString: dto.id),
                      let tripUUID = UUID(uuidString: dto.tripId),
                      let trip = try fetchTrip(tripUUID) else { continue }
                let place: TravelPlace
                if let existing = try fetchPlace(uuid) {
                    place = existing
                    if place.trip !== trip { place.trip = trip }
                } else {
                    place = TravelPlace(trip: trip)
                    place.id = uuid
                    modelContext.insert(place)
                }
                place.name = dto.name
                place.countryCode = dto.countryCode
                place.adminArea = dto.adminArea
                place.locality = dto.locality
                place.latitude = dto.latitude
                place.longitude = dto.longitude
                place.hasCoordinate = dto.hasCoordinate
                place.visitedAt = dto.visitedAt
                place.sortOrder = dto.sortOrder
                place.geocodeStatusRaw = dto.geocodeStatus
                place.firstTags = dto.firstTags
                place.quote = dto.quote
                place.createdAt = dto.createdAt
                place.updatedAt = dto.updatedAt
            case .photo(let dto):
                guard let uuid = UUID(uuidString: dto.id),
                      let placeUUID = UUID(uuidString: dto.placeId),
                      let place = try fetchPlace(placeUUID) else { continue }
                let photo: TravelPhoto
                if let existing = try fetchPhoto(uuid) {
                    photo = existing
                    if photo.place !== place { photo.place = place }
                } else {
                    // metadata-only：imageData nil、imageFetchedAt nil（等 asset）。
                    photo = TravelPhoto(place: place)
                    photo.id = uuid
                    modelContext.insert(photo)
                }
                photo.takenAt = dto.takenAt
                photo.latitude = dto.latitude
                photo.longitude = dto.longitude
                photo.sortOrder = dto.sortOrder
                photo.createdAt = dto.createdAt
                photo.updatedAt = dto.updatedAt
            }
            result.upsertedIDs.append(record.id)
        }

        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        result.evictedThumbnailKeys = keys
        for id in plan.assetDownloads {
            if let uuid = UUID(uuidString: id), let photo = try fetchPhoto(uuid), photo.imageFetchedAt == nil {
                result.assetDownloads.append(id)
            }
        }
        return result
    }

    // MARK: asset

    /// push 用：把 imageData 落成暫存檔給 CKAsset。沒有 imageData → nil（只推 metadata）。
    func stageAsset(photoID: String, directory: URL) throws -> URL? {
        guard let uuid = UUID(uuidString: photoID),
              let photo = try fetchPhoto(uuid),
              let data = photo.imageData, !data.isEmpty else { return nil }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("upload-\(photoID).jpg")
        try data.write(to: url, options: .atomic)
        if photo.imageFetchedAt == nil {
            photo.imageFetchedAt = photo.createdAt
            try modelContext.save()
        }
        return url
    }

    /// pull 用：下載完的檔案寫回 imageData、記 imageFetchedAt（不 bump updatedAt）。
    /// 回傳縮圖快取 key（引擎清掉「讀不到」標記）；照片已不在 → nil。用完刪檔。
    func applyDownloadedAsset(photoID: String, fileURL: URL) throws -> String? {
        defer { try? FileManager.default.removeItem(at: fileURL) }
        guard let uuid = UUID(uuidString: photoID), let photo = try fetchPhoto(uuid) else { return nil }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else { return nil }
        photo.imageData = data
        photo.imageFetchedAt = Date()
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        return Self.thumbnailKey(photo)
    }

    // MARK: fetch helper

    private func fetchTrip(_ id: UUID) throws -> TravelTrip? {
        var descriptor = FetchDescriptor<TravelTrip>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    private func fetchPlace(_ id: UUID) throws -> TravelPlace? {
        var descriptor = FetchDescriptor<TravelPlace>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    private func fetchPhoto(_ id: UUID) throws -> TravelPhoto? {
        var descriptor = FetchDescriptor<TravelPhoto>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    private static func thumbnailKey(_ photo: TravelPhoto) -> String {
        TravelThumbnailCache.key(id: photo.id, updatedAt: photo.updatedAt)
    }
}
