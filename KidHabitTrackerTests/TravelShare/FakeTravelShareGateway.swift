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
    /// fetchShareMetadata 回的狀態與 zoneID（zoneName＋ownerName）。
    var metadataStatus: TravelShareParticipantStatus = .pending
    var metadataOwnerName = "_user_B"
    /// WP3：share 指到的 zone 名稱（引擎只跟「TravelShare-<目前代碼>」的 claim）。預設＝測試代碼。
    var metadataZoneName = "TravelShare-TEST123456"
    /// 個別 URL 的 zone 名稱（模擬別的家庭代碼的 share）。
    var zoneNameByURL: [String: String] = [:]
    var metadataError: TravelShareGatewayError?
    /// 個別 URL 的 metadata 錯誤（例如只有某個舊 share 已不存在）。
    var metadataErrorByURL: [String: TravelShareGatewayError] = [:]
    var acceptError: TravelShareGatewayError?
    var ensureZoneError: TravelShareGatewayError?
    /// databaseChanges 回的 zone（nil → 把問到的 zone 當作有變）；deletedZones 一次性。
    var deletedZonesOnce: [TravelShareZoneID] = []
    var databaseChangesError: TravelShareGatewayError?
    /// 共享庫 databaseChanges 的 changedZones 是否包含 participant 的 zone（模擬「accept
    /// 完成後伺服器還在建 zone」時設 false）。
    var sharedZoneVisible = true
    /// zoneChanges 一次性回的遠端記錄／刪除（回完就清，模擬 token 前進）。
    var pendingZoneRecords: [TravelShareRecordDTO] = []
    var pendingZoneDeletions: [TravelShareDeletion] = []
    var zoneChangesError: TravelShareGatewayError?
    /// zoneChanges 只丟一次的錯誤（之後正常）。
    var zoneChangesErrorOnce: TravelShareGatewayError?
    /// zoneChanges 開始時呼叫（測試用來在 pull 途中動本機資料／resetState）。
    var onZoneChanges: (@Sendable () async -> Void)?
    var modifyError: TravelShareGatewayError?
    /// 只對照片批次（allowsCellular=false 送進來）丟的錯誤：模擬行動網路政策擋下。
    var photoBatchErrorWhenCellularDisallowed: TravelShareGatewayError?
    /// 第一次（非 overwrite）存這個 id 時回 serverRecordChanged 帶這份 server 版本（一次性）。
    var conflictServerRecords: [String: TravelShareRecordDTO] = [:]
    var perRecordFailures: [String: TravelShareGatewayError] = [:]
    /// downloadAssets：id → bytes（寫成暫存檔回傳）。
    var assetBytes: [String: Data] = [:]
    var downloadError: TravelShareGatewayError?
    var deleteZoneError: TravelShareGatewayError?
    var participantList: [TravelShareParticipant] = []
    /// WP3：使用者在「設定」App 刪掉的 zone（ensureZoneAndShare 沒同意就丟 userDeletedZone）。
    var userDeletedZoneNames: Set<String> = []
    /// WP3：databaseChanges 一次性回報 purged 的 zone。
    var purgedZonesOnce: [TravelShareZoneID] = []
    /// WP3：zoneChanges 一次性回的「解不開／沒抓成」id。
    var undecodableIDsOnce: [String] = []
    var unavailableIDsOnce: [String] = []
    var currentShareURLError: TravelShareGatewayError?
    /// 「伺服器」上 owner 私有庫現有的 zone → share URL（ensureZoneAndShare 建、deleteZone 刪）。
    var ownedZones: [String: String] = [:]

    // MARK: 紀錄

    var calls: [String] = []
    var ensureZoneCalls = 0
    /// 每次 ensureZoneAndShare 帶的 recreateIfUserDeleted。
    var ensureZoneRecreateFlags: [Bool] = []
    var acceptedURLs: [String] = []
    var metadataURLs: [String] = []
    var databaseChangesScopes: [TravelShareScope] = []
    var zoneChangesCalls: [(scope: TravelShareScope, zoneID: TravelShareZoneID, desiredKeys: [String]?)] = []
    var modifyCalls = 0
    var modifyScopes: [TravelShareScope] = []
    /// 每次 modify 帶進來的 allowsCellular（照片批次應為設定值、metadata 批次應為 true）。
    var modifyAllowsCellular: [Bool] = []
    /// 每次 modify 帶進來的 systemFields（引擎有沒有把上次的 change tag 傳回來）。
    var modifySystemFields: [[String: Data]] = []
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
    /// 「伺服器」目前每筆的 change tag（save 時換新）。
    var serverSystemFields: [String: Data] = [:]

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

    /// 把「伺服器」現有記錄排進下一次 zoneChanges（模擬 nil token 全量重抓）。
    func queueServerStoreAsZoneChanges() {
        pendingZoneRecords = serverStore.values.sorted { $0.id < $1.id }
    }

    private func nextSystemFields(for id: String) -> Data {
        let data = Data("sf-\(id)-\(calls.count)".utf8)
        serverSystemFields[id] = data
        return data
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

    func ensureZoneAndShare(zoneName: String, recreateIfUserDeleted: Bool) async throws -> (zoneID: TravelShareZoneID, shareURL: String) {
        calls.append("ensureZoneAndShare")
        ensureZoneCalls += 1
        ensureZoneRecreateFlags.append(recreateIfUserDeleted)
        if let ensureZoneError { throw ensureZoneError }
        if userDeletedZoneNames.contains(zoneName) {
            guard recreateIfUserDeleted else { throw TravelShareGatewayError.userDeletedZone }
            userDeletedZoneNames.remove(zoneName)
        }
        ownedZones[zoneName] = shareURL
        return (TravelShareZoneID(zoneName: zoneName, ownerName: "__defaultOwner__"), shareURL)
    }

    func currentShareURL(zoneName: String) async throws -> String? {
        calls.append("currentShareURL")
        if let currentShareURLError { throw currentShareURLError }
        return ownedZones[zoneName]
    }

    func fetchShareMetadata(url: String) async throws -> (status: TravelShareParticipantStatus, zoneID: TravelShareZoneID) {
        calls.append("fetchShareMetadata")
        metadataURLs.append(url)
        if let error = metadataErrorByURL[url] { throw error }
        if let metadataError { throw metadataError }
        let zoneID = TravelShareZoneID(zoneName: zoneNameByURL[url] ?? metadataZoneName, ownerName: metadataOwnerName)
        return (metadataStatus, zoneID)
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
        let purged = purgedZonesOnce
        purgedZonesOnce = []
        let deleted = deletedZonesOnce + purged
        deletedZonesOnce = []
        // 把所有可能的 zone 都當作有變：引擎只看自己的 zone 在不在裡面。
        var changed = [
            TravelShareZoneID(zoneName: "TravelShare-FAKE", ownerName: "__defaultOwner__"),
            TravelShareZoneID(zoneName: "TravelShare-TEST123456", ownerName: "__defaultOwner__"),
        ]
        if sharedZoneVisible {
            // participant 在共享庫看到的 zone：zoneName 與 metadata 回的一致、ownerName＝owner。
            changed.append(TravelShareZoneID(zoneName: metadataZoneName, ownerName: metadataOwnerName))
            for name in Set(zoneNameByURL.values) {
                changed.append(TravelShareZoneID(zoneName: name, ownerName: metadataOwnerName))
            }
        }
        return TravelShareDatabaseChanges(
            changedZones: changed, deletedZones: deleted, token: Data("db-\(calls.count)".utf8), purgedZones: purged
        )
    }

    func zoneChanges(scope: TravelShareScope, zoneID: TravelShareZoneID, since token: Data?, desiredKeys: [String]?) async throws -> TravelShareZoneChanges {
        calls.append("zoneChanges")
        zoneChangesCalls.append((scope, zoneID, desiredKeys))
        if let hook = onZoneChanges { await hook() }
        if let zoneChangesError { throw zoneChangesError }
        if let once = zoneChangesErrorOnce {
            zoneChangesErrorOnce = nil
            throw once
        }
        let records = pendingZoneRecords
        let deletions = pendingZoneDeletions
        let undecodable = undecodableIDsOnce
        let unavailable = unavailableIDsOnce
        pendingZoneRecords = []
        pendingZoneDeletions = []
        undecodableIDsOnce = []
        unavailableIDsOnce = []
        var systemFields: [String: Data] = [:]
        for record in records {
            systemFields[record.id] = serverSystemFields[record.id] ?? nextSystemFields(for: record.id)
        }
        return TravelShareZoneChanges(
            records: records, deletions: deletions, token: Data("zone-\(calls.count)".utf8), systemFields: systemFields,
            undecodableIDs: undecodable, unavailableIDs: unavailable
        )
    }

    func modify(
        scope: TravelShareScope, zoneID: TravelShareZoneID, saves: [TravelShareRecordDTO], deletes: [String],
        overwrite: Bool, systemFields: [String: Data], allowsCellular: Bool
    ) async throws -> TravelShareModifyResult {
        calls.append("modify")
        modifyCalls += 1
        modifyScopes.append(scope)
        modifyAllowsCellular.append(allowsCellular)
        modifySystemFields.append(systemFields)
        if let modifyError { throw modifyError }
        if !allowsCellular, let photoBatchErrorWhenCellularDisallowed { throw photoBatchErrorWhenCellularDisallowed }
        var result = TravelShareModifyResult()
        for dto in saves {
            if !overwrite, let server = conflictServerRecords[dto.id] {
                conflictServerRecords.removeValue(forKey: dto.id)
                result.conflicts[dto.id] = server
                result.systemFields[dto.id] = nextSystemFields(for: dto.id)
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
            result.systemFields[dto.id] = nextSystemFields(for: dto.id)
        }
        for id in deletes {
            deletedIDs.append(id)
            serverStore.removeValue(forKey: id)
            serverSystemFields.removeValue(forKey: id)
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
        if let deleteZoneError { throw deleteZoneError }
        if scope == .privateDB { ownedZones.removeValue(forKey: zoneID.zoneName) }
    }
}
