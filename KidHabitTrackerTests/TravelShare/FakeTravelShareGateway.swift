import Foundation
@testable import KidHabitTracker

/// 1.16 PR2：引擎測試用的假 gateway——記錄每個呼叫、可注入錯誤與 server 版本；
/// 完全不碰 CloudKit（模擬器沒有 iCloud 帳號，CKContainer init 會 trap）。
/// 用 actor 讓測試在 Swift 6 嚴格併發下讀寫設定與紀錄都安全。
actor FakeTravelShareGateway: TravelShareGateway {

    // MARK: 可設定

    var accountIsAvailable = true
    var me = "_user_A"
    var shareURL = "https://www.icloud.com/share/FAKE-A"
    /// fetchShareMetadata 回的狀態與 zoneID；nil zoneID → 用 zoneName＋ownerName "_user_B"。
    var metadataStatus: TravelShareParticipantStatus = .pending
    var metadataOwnerName = "_user_B"
    var metadataError: TravelShareGatewayError?
    var acceptError: TravelShareGatewayError?
    var ensureZoneError: TravelShareGatewayError?
    /// databaseChanges 回的 zone（nil → 把問到的 zone 當作有變）；deletedZones 一次性。
    var deletedZonesOnce: [TravelShareZoneID] = []
    var databaseChangesError: TravelShareGatewayError?
    /// zoneChanges 一次性回的遠端記錄／刪除（回完就清，模擬 token 前進）。
    var pendingZoneRecords: [TravelShareRecordDTO] = []
    var pendingZoneDeletions: [TravelShareDeletion] = []
    var zoneChangesError: TravelShareGatewayError?
    var modifyError: TravelShareGatewayError?
    /// 第一次（非 overwrite）存這個 id 時回 serverRecordChanged 帶這份 server 版本（一次性）。
    var conflictServerRecords: [String: TravelShareRecordDTO] = [:]
    var perRecordFailures: [String: TravelShareGatewayError] = [:]
    /// downloadAssets：id → bytes（寫成暫存檔回傳）。
    var assetBytes: [String: Data] = [:]
    var downloadError: TravelShareGatewayError?
    var participantList: [TravelShareParticipant] = []

    // MARK: 紀錄

    var calls: [String] = []
    var ensureZoneCalls = 0
    var acceptedURLs: [String] = []
    var metadataURLs: [String] = []
    var databaseChangesScopes: [TravelShareScope] = []
    var zoneChangesCalls: [(scope: TravelShareScope, zoneID: TravelShareZoneID, desiredKeys: [String]?)] = []
    var modifyCalls = 0
    var modifyScopes: [TravelShareScope] = []
    var savedRecords: [TravelShareRecordDTO] = []
    var overwriteSaves: [TravelShareRecordDTO] = []
    /// 存照片時暫存檔真的存在（引擎有 stage asset）。
    var stagedAssetExisted: [String: Bool] = [:]
    var deletedIDs: [String] = []
    var deletedZones: [(scope: TravelShareScope, zoneID: TravelShareZoneID)] = []
    var downloadRequests: [[String]] = []
    var removedParticipants: [String] = []
    /// 「伺服器」目前的記錄（save 進、delete 出）。
    var serverStore: [String: TravelShareRecordDTO] = [:]

    private let tempDirectory: URL

    init() {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FakeTravelShareGateway-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: 設定 helper（測試用）

    func set(_ update: @Sendable (isolated FakeTravelShareGateway) -> Void) {
        update(self)
    }

    func ownerZoneID(familyCode: String) -> TravelShareZoneID {
        TravelShareZoneID(zoneName: TravelShareContainer.zoneName(familyCode: familyCode), ownerName: "__defaultOwner__")
    }

    // MARK: TravelShareGateway

    func accountAvailable() async throws -> Bool {
        calls.append("accountAvailable")
        return accountIsAvailable
    }

    func userRecordName() async throws -> String {
        calls.append("userRecordName")
        return me
    }

    func ensureZoneAndShare(zoneName: String) async throws -> (zoneID: TravelShareZoneID, shareURL: String) {
        calls.append("ensureZoneAndShare")
        ensureZoneCalls += 1
        if let ensureZoneError { throw ensureZoneError }
        return (TravelShareZoneID(zoneName: zoneName, ownerName: "__defaultOwner__"), shareURL)
    }

    func fetchShareMetadata(url: String) async throws -> (status: TravelShareParticipantStatus, zoneID: TravelShareZoneID) {
        calls.append("fetchShareMetadata")
        metadataURLs.append(url)
        if let metadataError { throw metadataError }
        let zoneID = TravelShareZoneID(zoneName: zoneNameFromURLContext(), ownerName: metadataOwnerName)
        return (metadataStatus, zoneID)
    }

    /// participant 端 zoneName 與 owner 端一致（一個家庭一個 zone）；測試只認 ownerName。
    private func zoneNameFromURLContext() -> String {
        "TravelShare-FAKE"
    }

    func acceptShare(url: String) async throws {
        calls.append("acceptShare")
        if let acceptError { throw acceptError }
        acceptedURLs.append(url)
        metadataStatus = .accepted
    }

    func databaseChanges(scope: TravelShareScope, since token: Data?) async throws -> TravelShareDatabaseChanges {
        calls.append("databaseChanges")
        databaseChangesScopes.append(scope)
        if let databaseChangesError { throw databaseChangesError }
        let deleted = deletedZonesOnce
        deletedZonesOnce = []
        // 把所有可能的 zone 都當作有變：引擎只看自己的 zone 在不在裡面。
        let changed = [
            TravelShareZoneID(zoneName: "TravelShare-FAKE", ownerName: metadataOwnerName),
            TravelShareZoneID(zoneName: "TravelShare-FAKE", ownerName: "__defaultOwner__"),
            TravelShareZoneID(zoneName: "TravelShare-TEST123456", ownerName: metadataOwnerName),
            TravelShareZoneID(zoneName: "TravelShare-TEST123456", ownerName: "__defaultOwner__"),
        ]
        return TravelShareDatabaseChanges(changedZones: changed, deletedZones: deleted, token: Data("db-\(calls.count)".utf8))
    }

    func zoneChanges(scope: TravelShareScope, zoneID: TravelShareZoneID, since token: Data?, desiredKeys: [String]?) async throws -> TravelShareZoneChanges {
        calls.append("zoneChanges")
        zoneChangesCalls.append((scope, zoneID, desiredKeys))
        if let zoneChangesError { throw zoneChangesError }
        let records = pendingZoneRecords
        let deletions = pendingZoneDeletions
        pendingZoneRecords = []
        pendingZoneDeletions = []
        return TravelShareZoneChanges(records: records, deletions: deletions, token: Data("zone-\(calls.count)".utf8))
    }

    func modify(scope: TravelShareScope, zoneID: TravelShareZoneID, saves: [TravelShareRecordDTO], deletes: [String], overwrite: Bool) async throws -> TravelShareModifyResult {
        calls.append("modify")
        modifyCalls += 1
        modifyScopes.append(scope)
        if let modifyError { throw modifyError }
        var result = TravelShareModifyResult()
        for dto in saves {
            if !overwrite, let server = conflictServerRecords[dto.id] {
                conflictServerRecords.removeValue(forKey: dto.id)
                result.conflicts[dto.id] = server
                continue
            }
            if let failure = perRecordFailures[dto.id] {
                result.failures[dto.id] = failure
                continue
            }
            if case .photo(let photo) = dto {
                stagedAssetExisted[dto.id] = photo.assetFileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            }
            savedRecords.append(dto)
            if overwrite { overwriteSaves.append(dto) }
            serverStore[dto.id] = dto
            result.saved.append(dto.id)
        }
        for id in deletes {
            deletedIDs.append(id)
            serverStore.removeValue(forKey: id)
            result.deleted.append(id)
        }
        return result
    }

    func downloadAssets(scope: TravelShareScope, zoneID: TravelShareZoneID, ids: [String], allowsCellular: Bool) async throws -> [String: URL] {
        calls.append("downloadAssets")
        downloadRequests.append(ids)
        if let downloadError { throw downloadError }
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        var result: [String: URL] = [:]
        for id in ids {
            guard let bytes = assetBytes[id] else { continue }
            let url = tempDirectory.appendingPathComponent("\(id).jpg")
            try bytes.write(to: url, options: .atomic)
            result[id] = url
        }
        return result
    }

    func participants(zoneID: TravelShareZoneID) async throws -> [TravelShareParticipant] {
        calls.append("participants")
        return participantList
    }

    func removeParticipant(zoneID: TravelShareZoneID, id: String) async throws {
        calls.append("removeParticipant")
        removedParticipants.append(id)
    }

    func deleteZone(scope: TravelShareScope, zoneID: TravelShareZoneID) async throws {
        calls.append("deleteZone")
        deletedZones.append((scope, zoneID))
    }
}
