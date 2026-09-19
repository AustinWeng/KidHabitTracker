import CloudKit
import Foundation

// MARK: - 旅行回憶家庭共享：DTO 與 Codec（1.16 PR2）
//
// 跨 actor 只傳這裡的值型別 DTO；CKRecord／CKAsset 不是 Sendable，只在
// gateway 與這個 Codec 內出現。Codec 是純函數：CKRecord 可以離線建構，
// 單元測試在模擬器不碰 CKContainer 就能驗 round-trip 與欄位歸類。
//
// 欄位表（TRAVEL_SHARE_1.16_SPEC 二；* = encryptedValues）：
//   TravelTrip   familyCode, title*, startDate, endDate, note*, participantIds,
//                coverPhotoId, createdAt, updatedAt, schemaVersion
//   TravelPlace  trip(Reference .deleteSelf), name*, countryCode, adminArea*,
//                locality*, latitude*, longitude*, hasCoordinate, visitedAt,
//                sortOrder, geocodeStatus, firstTags*, quote*, createdAt,
//                updatedAt, schemaVersion
//   TravelPhoto  place(Reference .deleteSelf), image(CKAsset), hasImage,
//                takenAt*, latitude*, longitude*, sortOrder, createdAt,
//                updatedAt, schemaVersion
// `hasImage` 是 PR2 加的明文旗標：pull 用 desiredKeys 排除 asset 之後，記錄上
// 看不到 image 欄位，需要它區分「有照片待下載」與「沒照片」。
// recordName = 本機 id.uuidString；zoneID 由呼叫端給。

// MARK: - DTO

struct TravelTripDTO: Sendable, Equatable, Codable {
    var id: String
    var familyCode: String
    var title: String
    var startDate: Date
    var endDate: Date
    var note: String
    var participantIds: String
    var coverPhotoId: String?
    var createdAt: Date
    var updatedAt: Date
    var schemaVersion: Int
}

struct TravelPlaceDTO: Sendable, Equatable, Codable {
    var id: String
    var tripId: String
    var name: String
    var countryCode: String
    var adminArea: String
    var locality: String
    var latitude: Double
    var longitude: Double
    var hasCoordinate: Bool
    var visitedAt: Date
    var sortOrder: Int
    var geocodeStatus: String
    var firstTags: String
    var quote: String
    var createdAt: Date
    var updatedAt: Date
    var schemaVersion: Int
}

struct TravelPhotoDTO: Sendable, Equatable, Codable {
    var id: String
    var placeId: String
    /// 雲端記錄帶有 image asset（明文旗標；pull 時 asset 本身被 desiredKeys 排除）。
    var hasImage: Bool
    /// push：本機 imageData 落成的暫存檔；pull（downloadAssets）：已複製進 app
    /// container 的檔案。zoneChanges 拉 metadata 時一律 nil。
    var assetFileURL: URL?
    var takenAt: Date?
    var latitude: Double?
    var longitude: Double?
    var sortOrder: Int
    var createdAt: Date
    var updatedAt: Date
    var schemaVersion: Int
}

/// gateway 進出的統一記錄型別。
enum TravelShareRecordDTO: Sendable, Equatable {
    case trip(TravelTripDTO)
    case place(TravelPlaceDTO)
    case photo(TravelPhotoDTO)

    var id: String {
        switch self {
        case .trip(let t): return t.id
        case .place(let p): return p.id
        case .photo(let p): return p.id
        }
    }

    var recordType: String {
        switch self {
        case .trip: return TravelShareCodec.tripType
        case .place: return TravelShareCodec.placeType
        case .photo: return TravelShareCodec.photoType
        }
    }

    var updatedAt: Date {
        switch self {
        case .trip(let t): return t.updatedAt
        case .place(let p): return p.updatedAt
        case .photo(let p): return p.updatedAt
        }
    }

    var schemaVersion: Int {
        switch self {
        case .trip(let t): return t.schemaVersion
        case .place(let p): return p.schemaVersion
        case .photo(let p): return p.schemaVersion
        }
    }
}

/// zoneID 的值型別表示（state 檔可存、跨 actor 可傳）。owner 端 ownerName 是
/// `CKCurrentUserDefaultName`；participant 端是 owner 的 user record name。
struct TravelShareZoneID: Sendable, Equatable, Hashable, Codable {
    var zoneName: String
    var ownerName: String

    init(zoneName: String, ownerName: String) {
        self.zoneName = zoneName
        self.ownerName = ownerName
    }

    init(_ zoneID: CKRecordZone.ID) {
        self.zoneName = zoneID.zoneName
        self.ownerName = zoneID.ownerName
    }

    var ckZoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: ownerName)
    }
}

// MARK: - Codec

enum TravelShareCodec {

    static let tripType = "TravelTrip"
    static let placeType = "TravelPlace"
    static let photoType = "TravelPhoto"
    static let assetKey = "image"
    static let schemaVersionKey = "schemaVersion"

    /// 三種 record type 全部欄位的聯集，扣掉 asset——zoneChanges 拉 metadata 用。
    static let desiredKeysWithoutAsset: [String] = [
        // 共同
        "createdAt", "updatedAt", schemaVersionKey,
        // TravelTrip
        "familyCode", "title", "startDate", "endDate", "note", "participantIds", "coverPhotoId",
        // TravelPlace
        "trip", "name", "countryCode", "adminArea", "locality", "latitude", "longitude",
        "hasCoordinate", "visitedAt", "sortOrder", "geocodeStatus", "firstTags", "quote",
        // TravelPhoto
        "place", "hasImage", "takenAt",
    ]

    // MARK: 加密欄位表（測試用來驗歸類）

    static let encryptedKeys: [String: Set<String>] = [
        tripType: ["title", "note"],
        placeType: ["name", "adminArea", "locality", "latitude", "longitude", "firstTags", "quote"],
        photoType: ["takenAt", "latitude", "longitude"],
    ]

    // MARK: recordID

    static func recordID(_ id: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: id, zoneID: zoneID)
    }

    // MARK: encode（DTO → CKRecord）

    /// DTO → CKRecord。`systemFields`（上次 save／pull 存下的 `encodeSystemFields`）
    /// 有給就以它起頭：記錄帶 server change tag，`.ifServerRecordUnchanged` 才真的
    /// 只在他人改過時衝突；沒有（第一次推）就新建。systemFields 解不開、或
    /// recordID／type 對不上（換 zone 後殘留）→ 退回新建。
    static func encode(_ dto: TravelShareRecordDTO, zoneID: CKRecordZone.ID, systemFields: Data? = nil) -> CKRecord {
        let id = recordID(dto.id, zoneID: zoneID)
        let record: CKRecord
        if let systemFields, let restored = restoreRecord(from: systemFields),
           restored.recordID == id, restored.recordType == dto.recordType {
            record = restored
        } else {
            record = CKRecord(recordType: dto.recordType, recordID: id)
        }
        apply(dto, onto: record)
        return record
    }

    /// `CKRecord.encodeSystemFields` → Data（state 檔存 change tag 用）。
    static func systemFieldsData(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    /// systemFields Data → 只帶 metadata 的 CKRecord（欄位值全空）。
    static func restoreRecord(from data: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        let record = CKRecord(coder: unarchiver)
        unarchiver.finishDecoding()
        return record
    }

    /// 該型別有 encryptedValues 欄位、記錄卻一個加密 key 都沒有：伺服器可能忽略
    /// 了 desiredKeys 裡的加密欄位（Apple 文件沒明說有效）。gateway 對這種記錄
    /// 不設 desiredKeys 重抓一次，避免用空標題／空回憶蓋掉本機。
    static func isMissingEncryptedPayload(_ record: CKRecord) -> Bool {
        guard let keys = encryptedKeys[record.recordType], !keys.isEmpty else { return false }
        return record.encryptedValues.allKeys().isEmpty
    }

    // MARK: Development schema 種子（Production 部署前在實機跑）

    /// 三種 record type 各一筆、**所有欄位非 nil**（含 CKAsset 與全部 encryptedValues）
    /// 的記錄：Development 環境存一次再刪，讓 Deploy to Production 帶齊欄位表
    /// （Production 只會有 Development 裡「曾被寫過」的欄位）。純函數，離線可驗。
    static func schemaSeedRecords(zoneID: CKRecordZone.ID, assetFileURL: URL) -> [CKRecord] {
        let now = Date()
        let trip = TravelTripDTO(
            id: "schema-seed-trip", familyCode: "SCHEMASEED", title: "schema seed", startDate: now, endDate: now,
            note: "schema seed", participantIds: UUID().uuidString, coverPhotoId: "schema-seed-photo",
            createdAt: now, updatedAt: now, schemaVersion: TravelShareSchema.version
        )
        let place = TravelPlaceDTO(
            id: "schema-seed-place", tripId: trip.id, name: "schema seed", countryCode: "JP", adminArea: "seed",
            locality: "seed", latitude: 1, longitude: 2, hasCoordinate: true, visitedAt: now, sortOrder: 0,
            geocodeStatus: TravelGeocodeStatus.done.rawValue, firstTags: "seed", quote: "seed",
            createdAt: now, updatedAt: now, schemaVersion: TravelShareSchema.version
        )
        let photo = TravelPhotoDTO(
            id: "schema-seed-photo", placeId: place.id, hasImage: true, assetFileURL: assetFileURL,
            takenAt: now, latitude: 1, longitude: 2, sortOrder: 0,
            createdAt: now, updatedAt: now, schemaVersion: TravelShareSchema.version
        )
        return [encode(.trip(trip), zoneID: zoneID), encode(.place(place), zoneID: zoneID), encode(.photo(photo), zoneID: zoneID)]
    }

    /// 把 DTO 的全部欄位寫到既有 record（server 版本）上；型別不符時不動 record。
    static func apply(_ dto: TravelShareRecordDTO, onto record: CKRecord) {
        guard record.recordType == dto.recordType else { return }
        let zoneID = record.recordID.zoneID
        switch dto {
        case .trip(let t):
            record["familyCode"] = t.familyCode as NSString
            record.encryptedValues["title"] = t.title
            record["startDate"] = t.startDate as NSDate
            record["endDate"] = t.endDate as NSDate
            record.encryptedValues["note"] = t.note
            record["participantIds"] = t.participantIds as NSString
            record["coverPhotoId"] = t.coverPhotoId.map { $0 as NSString }
            record["createdAt"] = t.createdAt as NSDate
            record["updatedAt"] = t.updatedAt as NSDate
            record[schemaVersionKey] = NSNumber(value: Int64(t.schemaVersion))
        case .place(let p):
            record["trip"] = CKRecord.Reference(recordID: recordID(p.tripId, zoneID: zoneID), action: .deleteSelf)
            record.encryptedValues["name"] = p.name
            record["countryCode"] = p.countryCode as NSString
            record.encryptedValues["adminArea"] = p.adminArea
            record.encryptedValues["locality"] = p.locality
            record.encryptedValues["latitude"] = p.latitude
            record.encryptedValues["longitude"] = p.longitude
            record["hasCoordinate"] = NSNumber(value: p.hasCoordinate ? Int64(1) : Int64(0))
            record["visitedAt"] = p.visitedAt as NSDate
            record["sortOrder"] = NSNumber(value: Int64(p.sortOrder))
            record["geocodeStatus"] = p.geocodeStatus as NSString
            record.encryptedValues["firstTags"] = p.firstTags
            record.encryptedValues["quote"] = p.quote
            record["createdAt"] = p.createdAt as NSDate
            record["updatedAt"] = p.updatedAt as NSDate
            record[schemaVersionKey] = NSNumber(value: Int64(p.schemaVersion))
        case .photo(let p):
            record["place"] = CKRecord.Reference(recordID: recordID(p.placeId, zoneID: zoneID), action: .deleteSelf)
            if let url = p.assetFileURL {
                record[assetKey] = CKAsset(fileURL: url)
            }
            record["hasImage"] = NSNumber(value: p.hasImage ? Int64(1) : Int64(0))
            record.encryptedValues["takenAt"] = p.takenAt
            record.encryptedValues["latitude"] = p.latitude
            record.encryptedValues["longitude"] = p.longitude
            record["sortOrder"] = NSNumber(value: Int64(p.sortOrder))
            record["createdAt"] = p.createdAt as NSDate
            record["updatedAt"] = p.updatedAt as NSDate
            record[schemaVersionKey] = NSNumber(value: Int64(p.schemaVersion))
        }
    }

    // MARK: decode（CKRecord → DTO）

    /// 記錄的 schemaVersion（缺欄視為 1）。
    static func schemaVersion(of record: CKRecord) -> Int {
        int(record[schemaVersionKey]) ?? 1
    }

    /// 由更新的 App 寫出（schemaVersion > 本版）。
    static func isNewerSchema(_ record: CKRecord) -> Bool {
        schemaVersion(of: record) > TravelShareSchema.version
    }

    /// 未知 record type、或 place／photo 缺 Reference → nil（略過，不炸）。
    /// 版本更高的記錄照樣解出來（欄位缺的用預設值），交給 Diff 依 schemaVersion
    /// 決定忽略——這裡不做閘門，讓 pull 能回報「有更新版記錄」。
    static func decode(_ record: CKRecord) -> TravelShareRecordDTO? {
        let id = record.recordID.recordName
        let createdAt = date(record["createdAt"]) ?? record.creationDate ?? .distantPast
        // updatedAt 缺欄→視為最舊：永遠輸給本機、也不會蓋掉本機。
        let updatedAt = date(record["updatedAt"]) ?? .distantPast
        let version = schemaVersion(of: record)
        switch record.recordType {
        case tripType:
            return .trip(TravelTripDTO(
                id: id,
                familyCode: string(record["familyCode"]) ?? "",
                title: string(record.encryptedValues["title"]) ?? "",
                startDate: date(record["startDate"]) ?? createdAt,
                endDate: date(record["endDate"]) ?? createdAt,
                note: string(record.encryptedValues["note"]) ?? "",
                participantIds: string(record["participantIds"]) ?? "",
                coverPhotoId: string(record["coverPhotoId"]),
                createdAt: createdAt,
                updatedAt: updatedAt,
                schemaVersion: version
            ))
        case placeType:
            guard let trip = record["trip"] as? CKRecord.Reference else { return nil }
            return .place(TravelPlaceDTO(
                id: id,
                tripId: trip.recordID.recordName,
                name: string(record.encryptedValues["name"]) ?? "",
                countryCode: string(record["countryCode"]) ?? "",
                adminArea: string(record.encryptedValues["adminArea"]) ?? "",
                locality: string(record.encryptedValues["locality"]) ?? "",
                latitude: double(record.encryptedValues["latitude"]) ?? 0,
                longitude: double(record.encryptedValues["longitude"]) ?? 0,
                hasCoordinate: (int(record["hasCoordinate"]) ?? 0) != 0,
                visitedAt: date(record["visitedAt"]) ?? createdAt,
                sortOrder: int(record["sortOrder"]) ?? 0,
                geocodeStatus: string(record["geocodeStatus"]) ?? TravelGeocodeStatus.pending.rawValue,
                firstTags: string(record.encryptedValues["firstTags"]) ?? "",
                quote: string(record.encryptedValues["quote"]) ?? "",
                createdAt: createdAt,
                updatedAt: updatedAt,
                schemaVersion: version
            ))
        case photoType:
            guard let place = record["place"] as? CKRecord.Reference else { return nil }
            let asset = record[assetKey] as? CKAsset
            // hasImage 缺欄（理論上不會）時退回「有 asset 欄位就是有照片」。
            let hasImage = int(record["hasImage"]).map { $0 != 0 } ?? (asset != nil)
            return .photo(TravelPhotoDTO(
                id: id,
                placeId: place.recordID.recordName,
                hasImage: hasImage,
                assetFileURL: asset?.fileURL,
                takenAt: date(record.encryptedValues["takenAt"]),
                latitude: double(record.encryptedValues["latitude"]),
                longitude: double(record.encryptedValues["longitude"]),
                sortOrder: int(record["sortOrder"]) ?? 0,
                createdAt: createdAt,
                updatedAt: updatedAt,
                schemaVersion: version
            ))
        default:
            return nil
        }
    }

    // MARK: model → DTO（在持有該 model 的 context／actor 上呼叫；只讀欄位）

    static func dto(from trip: TravelTrip, familyCode: String) -> TravelTripDTO {
        TravelTripDTO(
            id: trip.id.uuidString,
            familyCode: familyCode,
            title: trip.title,
            startDate: trip.startDate,
            endDate: trip.endDate,
            note: trip.note,
            participantIds: trip.participantIds,
            coverPhotoId: trip.coverPhotoId?.uuidString,
            createdAt: trip.createdAt,
            updatedAt: trip.updatedAt,
            schemaVersion: TravelShareSchema.version
        )
    }

    /// 孤兒地點（沒有 trip）不進雲端 → nil。
    static func dto(from place: TravelPlace) -> TravelPlaceDTO? {
        guard let trip = place.trip else { return nil }
        return TravelPlaceDTO(
            id: place.id.uuidString,
            tripId: trip.id.uuidString,
            name: place.name,
            countryCode: place.countryCode,
            adminArea: place.adminArea,
            locality: place.locality,
            latitude: place.latitude,
            longitude: place.longitude,
            hasCoordinate: place.hasCoordinate,
            visitedAt: place.visitedAt,
            sortOrder: place.sortOrder,
            geocodeStatus: place.geocodeStatusRaw,
            firstTags: place.firstTags,
            quote: place.quote,
            createdAt: place.createdAt,
            updatedAt: place.updatedAt,
            schemaVersion: TravelShareSchema.version
        )
    }

    /// 孤兒照片（沒有 place）不進雲端 → nil。`hasImage` 看 imageFetchedAt（不碰
    /// imageData）；`assetFileURL` 由呼叫端（ModelActor 的 staging）給。
    static func dto(from photo: TravelPhoto, assetFileURL: URL?) -> TravelPhotoDTO? {
        guard let place = photo.place else { return nil }
        return TravelPhotoDTO(
            id: photo.id.uuidString,
            placeId: place.id.uuidString,
            hasImage: photo.imageFetchedAt != nil,
            assetFileURL: assetFileURL,
            takenAt: photo.takenAt,
            latitude: photo.latitude,
            longitude: photo.longitude,
            sortOrder: photo.sortOrder,
            createdAt: photo.createdAt,
            updatedAt: photo.updatedAt,
            schemaVersion: TravelShareSchema.version
        )
    }

    // MARK: 型別轉換 helper（CKRecordValue 是 NSObject 家族）

    private static func string(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let s = value as? NSString { return s as String }
        return nil
    }

    private static func date(_ value: Any?) -> Date? {
        if let d = value as? Date { return d }
        if let d = value as? NSDate { return d as Date }
        return nil
    }

    private static func int(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let i = value as? Int { return i }
        if let i = value as? Int64 { return Int(i) }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let d = value as? Double { return d }
        return nil
    }
}
