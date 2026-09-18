import XCTest
import CloudKit
import SwiftData
@testable import KidHabitTracker

/// 1.16 PR2：Codec（DTO ↔ CKRecord）離線測——CKRecord 可以本機建構，不碰 CKContainer。
/// 驗：三種 record type round-trip、encryptedValues 欄位歸類、schemaVersion 閘門、
/// desiredKeysWithoutAsset 覆蓋全部非 asset 欄位、model → DTO 的 hasImage 來源。
final class TravelShareCodecTests: XCTestCase {

    private let zoneID = CKRecordZone.ID(zoneName: "TravelShare-TEST123456", ownerName: CKCurrentUserDefaultName)

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: TimeZone(identifier: "Asia/Taipei"), year: y, month: m, day: d, hour: h))!
    }

    private func sampleTrip() -> TravelTripDTO {
        TravelTripDTO(
            id: UUID().uuidString, familyCode: "TEST123456", title: "沖繩親子遊",
            startDate: date(2025, 7, 20), endDate: date(2025, 7, 24), note: "第一次出國",
            participantIds: "\(UUID().uuidString),\(UUID().uuidString)", coverPhotoId: UUID().uuidString,
            createdAt: date(2025, 7, 25, 10), updatedAt: date(2025, 7, 26, 11), schemaVersion: TravelShareSchema.version
        )
    }

    private func samplePlace(tripId: String) -> TravelPlaceDTO {
        TravelPlaceDTO(
            id: UUID().uuidString, tripId: tripId, name: "美麗海水族館", countryCode: "JP",
            adminArea: "沖繩縣", locality: "本部町", latitude: 26.694, longitude: 127.878, hasCoordinate: true,
            visitedAt: date(2025, 7, 21), sortOrder: 2, geocodeStatus: "done",
            firstTags: "第一次看鯨鯊,第一次搭飛機", quote: "阿倢說鯨鯊好大",
            createdAt: date(2025, 7, 25, 10), updatedAt: date(2025, 7, 26, 12), schemaVersion: TravelShareSchema.version
        )
    }

    private func samplePhoto(placeId: String, assetFileURL: URL?) -> TravelPhotoDTO {
        TravelPhotoDTO(
            id: UUID().uuidString, placeId: placeId, hasImage: assetFileURL != nil, assetFileURL: assetFileURL,
            takenAt: date(2025, 7, 21, 14), latitude: 26.7, longitude: 127.9, sortOrder: 1,
            createdAt: date(2025, 7, 25, 10), updatedAt: date(2025, 7, 26, 13), schemaVersion: TravelShareSchema.version
        )
    }

    // MARK: round-trip

    func testTripRoundTrip() throws {
        let dto = sampleTrip()
        let record = TravelShareCodec.encode(.trip(dto), zoneID: zoneID)
        XCTAssertEqual(record.recordType, "TravelTrip")
        XCTAssertEqual(record.recordID.recordName, dto.id)
        XCTAssertEqual(record.recordID.zoneID, zoneID)
        XCTAssertEqual(TravelShareCodec.decode(record), .trip(dto))
    }

    func testPlaceRoundTripAndReferenceDeleteSelf() throws {
        let trip = sampleTrip()
        let dto = samplePlace(tripId: trip.id)
        let record = TravelShareCodec.encode(.place(dto), zoneID: zoneID)
        let reference = try XCTUnwrap(record["trip"] as? CKRecord.Reference)
        XCTAssertEqual(reference.recordID.recordName, trip.id)
        XCTAssertEqual(reference.recordID.zoneID, zoneID)
        XCTAssertEqual(reference.action, .deleteSelf)
        XCTAssertEqual(TravelShareCodec.decode(record), .place(dto))
    }

    func testPhotoRoundTripWithAsset() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("codec-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let dto = samplePhoto(placeId: UUID().uuidString, assetFileURL: file)
        let record = TravelShareCodec.encode(.photo(dto), zoneID: zoneID)
        let asset = try XCTUnwrap(record["image"] as? CKAsset)
        XCTAssertEqual(asset.fileURL?.standardizedFileURL, file.standardizedFileURL)
        let reference = try XCTUnwrap(record["place"] as? CKRecord.Reference)
        XCTAssertEqual(reference.action, .deleteSelf)
        XCTAssertEqual(record["hasImage"] as? Int64, 1)
        guard case .photo(let decoded)? = TravelShareCodec.decode(record) else {
            return XCTFail("decode 應回 photo")
        }
        XCTAssertEqual(decoded.assetFileURL?.standardizedFileURL, file.standardizedFileURL)
        var expected = dto
        expected.assetFileURL = decoded.assetFileURL
        XCTAssertEqual(decoded, expected)
    }

    func testPhotoWithoutAssetKeepsMetadataOnlyAndNilOptionals() throws {
        var dto = samplePhoto(placeId: UUID().uuidString, assetFileURL: nil)
        dto.takenAt = nil
        dto.latitude = nil
        dto.longitude = nil
        let record = TravelShareCodec.encode(.photo(dto), zoneID: zoneID)
        XCTAssertNil(record["image"])
        XCTAssertEqual(record["hasImage"] as? Int64, 0)
        XCTAssertNil(record.encryptedValues["takenAt"])
        XCTAssertEqual(TravelShareCodec.decode(record), .photo(dto))
    }

    // MARK: encryptedValues 欄位歸類

    func testEncryptedFieldsLiveOnlyInEncryptedValues() throws {
        let trip = sampleTrip()
        let place = samplePlace(tripId: trip.id)
        let photo = samplePhoto(placeId: place.id, assetFileURL: nil)
        let records: [(CKRecord, String)] = [
            (TravelShareCodec.encode(.trip(trip), zoneID: zoneID), TravelShareCodec.tripType),
            (TravelShareCodec.encode(.place(place), zoneID: zoneID), TravelShareCodec.placeType),
            (TravelShareCodec.encode(.photo(photo), zoneID: zoneID), TravelShareCodec.photoType),
        ]
        for (record, type) in records {
            let encrypted = try XCTUnwrap(TravelShareCodec.encryptedKeys[type])
            // 注意：CKRecord.allKeys() 會把加密欄位的 key 一併列出（key 是同一個命名
            // 空間），所以「有沒有洩漏成明文」要看 record[key] 是不是 nil，不能看 allKeys。
            for key in encrypted {
                XCTAssertNil(record[key], "\(type).\(key) 不該是明文")
                XCTAssertNotNil(record.encryptedValues[key], "\(type).\(key) 應在 encryptedValues")
            }
            // 規格明講的明文欄位：Reference／CKAsset／時間戳／sortOrder／schemaVersion
            for key in ["createdAt", "updatedAt", "schemaVersion"] {
                XCTAssertNotNil(record[key], "\(type).\(key) 應是明文")
            }
        }
        // 明文欄位的實際內容不出現在加密區
        let placeRecord = records[1].0
        XCTAssertEqual(placeRecord["countryCode"] as? String, "JP")
        XCTAssertNil(placeRecord.encryptedValues["countryCode"])
        XCTAssertEqual(placeRecord["hasCoordinate"] as? Int64, 1)
        XCTAssertEqual(placeRecord["sortOrder"] as? Int64, 2)
        XCTAssertEqual(placeRecord["geocodeStatus"] as? String, "done")
    }

    // MARK: schemaVersion

    func testSchemaVersionGate() throws {
        var dto = sampleTrip()
        let current = TravelShareCodec.encode(.trip(dto), zoneID: zoneID)
        XCTAssertEqual(TravelShareCodec.schemaVersion(of: current), TravelShareSchema.version)
        XCTAssertFalse(TravelShareCodec.isNewerSchema(current))

        dto.schemaVersion = TravelShareSchema.version + 1
        let newer = TravelShareCodec.encode(.trip(dto), zoneID: zoneID)
        XCTAssertTrue(TravelShareCodec.isNewerSchema(newer))
        // 仍解得出來（交給 Diff 依 schemaVersion 忽略），版本號保留
        XCTAssertEqual(TravelShareCodec.decode(newer)?.schemaVersion, TravelShareSchema.version + 1)

        // 缺 schemaVersion 欄位（不該發生）視為 1
        let bare = CKRecord(recordType: TravelShareCodec.tripType, recordID: CKRecord.ID(recordName: "x", zoneID: zoneID))
        XCTAssertEqual(TravelShareCodec.schemaVersion(of: bare), 1)
    }

    // MARK: 防呆

    func testDecodeRejectsUnknownTypeAndMissingReference() {
        let unknown = CKRecord(recordType: "Something", recordID: CKRecord.ID(recordName: "x", zoneID: zoneID))
        XCTAssertNil(TravelShareCodec.decode(unknown))
        let placeWithoutTrip = CKRecord(recordType: TravelShareCodec.placeType, recordID: CKRecord.ID(recordName: "p", zoneID: zoneID))
        placeWithoutTrip.encryptedValues["name"] = "孤兒"
        XCTAssertNil(TravelShareCodec.decode(placeWithoutTrip))
        let photoWithoutPlace = CKRecord(recordType: TravelShareCodec.photoType, recordID: CKRecord.ID(recordName: "q", zoneID: zoneID))
        XCTAssertNil(TravelShareCodec.decode(photoWithoutPlace))
    }

    func testDesiredKeysWithoutAssetCoverEveryNonAssetField() throws {
        let trip = sampleTrip()
        let place = samplePlace(tripId: trip.id)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("codec-\(UUID().uuidString).jpg")
        try Data([0x01]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let photo = samplePhoto(placeId: place.id, assetFileURL: file)
        var keys = Set<String>()
        for dto in [TravelShareRecordDTO.trip(trip), .place(place), .photo(photo)] {
            let record = TravelShareCodec.encode(dto, zoneID: zoneID)
            keys.formUnion(record.allKeys())
            keys.formUnion(record.encryptedValues.allKeys())
        }
        keys.remove(TravelShareCodec.assetKey)
        let desired = Set(TravelShareCodec.desiredKeysWithoutAsset)
        XCTAssertTrue(keys.isSubset(of: desired), "desiredKeys 缺：\(keys.subtracting(desired))")
        XCTAssertFalse(desired.contains(TravelShareCodec.assetKey))
    }

    // MARK: model → DTO

    @MainActor
    func testModelToDTOUsesImageFetchedAtForHasImageAndSkipsOrphans() throws {
        let schema = Schema(ModelStoreLayout.allModelTypes)
        let container = try ModelContainer(
            for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let trip = TravelTrip(familyId: UUID(), title: "沖繩", startDate: date(2025, 7, 20), endDate: date(2025, 7, 24))
        context.insert(trip)
        let place = TravelPlace(trip: trip, name: "美麗海", countryCode: "jp", latitude: 26.694, longitude: 127.878, visitedAt: date(2025, 7, 21))
        context.insert(place)
        let withImage = TravelPhoto(place: place, imageData: Data([0xFF]), takenAt: date(2025, 7, 21, 9), sortOrder: 0)
        let metadataOnly = TravelPhoto(place: place, imageData: nil, sortOrder: 1)
        let orphanPhoto = TravelPhoto(place: nil, imageData: Data([0x00]))
        let orphanPlace = TravelPlace(trip: nil, name: "孤兒地點")
        context.insert(withImage)
        context.insert(metadataOnly)
        context.insert(orphanPhoto)
        context.insert(orphanPlace)
        try context.save()

        let tripDTO = TravelShareCodec.dto(from: trip, familyCode: "TEST123456")
        XCTAssertEqual(tripDTO.id, trip.id.uuidString)
        XCTAssertEqual(tripDTO.familyCode, "TEST123456")
        XCTAssertEqual(tripDTO.schemaVersion, TravelShareSchema.version)

        let placeDTO = try XCTUnwrap(TravelShareCodec.dto(from: place))
        XCTAssertEqual(placeDTO.tripId, trip.id.uuidString)
        XCTAssertEqual(placeDTO.countryCode, "JP")
        XCTAssertTrue(placeDTO.hasCoordinate)
        XCTAssertNil(TravelShareCodec.dto(from: orphanPlace), "孤兒地點不進雲端")

        let a = try XCTUnwrap(TravelShareCodec.dto(from: withImage, assetFileURL: nil))
        XCTAssertTrue(a.hasImage, "本機新增（有 imageData）→ init 記 imageFetchedAt → hasImage")
        XCTAssertNotNil(withImage.imageFetchedAt)
        let b = try XCTUnwrap(TravelShareCodec.dto(from: metadataOnly, assetFileURL: nil))
        XCTAssertFalse(b.hasImage)
        XCTAssertNil(metadataOnly.imageFetchedAt)
        XCTAssertNil(TravelShareCodec.dto(from: orphanPhoto, assetFileURL: nil), "孤兒照片不進雲端")
    }
}
