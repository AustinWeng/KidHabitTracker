import CloudKit
import Foundation

// MARK: - 旅行回憶家庭共享：CloudKit gateway（1.16 PR2）
//
// 引擎與 CloudKit 之間唯一的門：協定只用值型別 DTO 與 zoneID 的字串表示，
// CKRecord／CKAsset／CKShare 全部關在 CloudKitTravelShareGateway 裡。單元測試
// 用 FakeTravelShareGateway（測試 target）；模擬器與單元測試永遠不建真 gateway
// （CKContainer(identifier:) 在沒有 iCloud 帳號的模擬器可能 init 就 trap，
// 沿用 CloudKitSyncService.isICloudSignedIn 守門）。

enum TravelShareScope: String, Sendable, Equatable {
    /// owner 的私有庫（zone 在自己名下）。
    case privateDB
    /// participant 的共享庫（zone 名同、ownerName 是 owner）。
    case sharedDB
}

/// gateway 層的錯誤（引擎再對照成契約的 TravelShareError）。
enum TravelShareGatewayError: Error, Sendable, Equatable {
    case notSignedIn
    case network
    case quotaExceeded
    case permissionFailure
    case zoneNotFound
    /// WP3（稽核 travel A9）：使用者在「設定」App 刪了這個 App 的 iCloud 資料（CKError
    /// userDeletedZone）。以前併進 zoneNotFound，owner 會在同一次呼叫裡立刻重建 zone
    /// 並把整本相簿重傳；Apple 的指引是這種情況要先問使用者，不能自動重新上傳。
    case userDeletedZone
    case changeTokenExpired
    /// share 不存在（owner 刪了 zone）或記錄不存在。
    case unknownItem
    /// 使用者尚未被驗證為參與者（要等 owner／系統）。
    case participantMayNeedVerification
    /// Production schema 未部署、參數不合法等——不是重試能解的。
    case serverRejected(String)
    /// CloudKit 回 badContainer／missingEntitlement：這個建置拿不到 travel 容器。1.16 起
    /// entitlements 已列容器，正常不會發生；provisioning profile 還沒帶到新容器、或
    /// Portal 的容器尚未掛到 App ID 時會遇到。功能顯示為停用，不當錯誤列。
    case containerUnavailable
    case other(String)
}

enum TravelShareParticipantStatus: String, Sendable, Equatable {
    case pending
    case accepted
    case removed
    case unknown
}

struct TravelShareDatabaseChanges: Sendable, Equatable {
    var changedZones: [TravelShareZoneID]
    var deletedZones: [TravelShareZoneID]
    var token: Data?
    /// deletedZones 裡被使用者在「設定」App 清掉的（Deletion.reason == .purged，WP3）。
    var purgedZones: [TravelShareZoneID] = []
}

struct TravelShareDeletion: Sendable, Equatable, Hashable {
    var id: String
    var recordType: String
}

struct TravelShareZoneChanges: Sendable, Equatable {
    var records: [TravelShareRecordDTO]
    var deletions: [TravelShareDeletion]
    var token: Data?
    /// id → encodeSystemFields（change tag），引擎存進 state 讓下次推送帶 tag。
    var systemFields: [String: Data] = [:]
    /// WP3（稽核 travel A14）：伺服器有、這一版解不開的記錄 id（未知 record type、
    /// place／photo 缺 Reference）。全量重抓補算刪除時視為「還在」，不刪本機副本。
    var undecodableIDs: [String] = []
    /// WP3（稽核 travel A14）：這一輪單筆沒抓成的記錄 id（逐筆 modification 失敗、
    /// 加密欄位重抓失敗）。視為還在；有這種記錄時引擎不前進 zone token，下輪重抓。
    var unavailableIDs: [String] = []
}

struct TravelShareModifyResult: Sendable, Equatable {
    var saved: [String] = []
    var deleted: [String] = []
    /// serverRecordChanged：id → server 版本（引擎以 updatedAt 仲裁）。
    var conflicts: [String: TravelShareRecordDTO] = [:]
    /// 單筆失敗（quota、permission…）。
    var failures: [String: TravelShareGatewayError] = [:]
    /// 存成功的記錄（與衝突時 server 版本）的 change tag：id → encodeSystemFields。
    var systemFields: [String: Data] = [:]

    mutating func merge(_ other: TravelShareModifyResult) {
        saved += other.saved
        deleted += other.deleted
        conflicts.merge(other.conflicts) { _, new in new }
        failures.merge(other.failures) { _, new in new }
        systemFields.merge(other.systemFields) { _, new in new }
    }
}

protocol TravelShareGateway: Sendable {
    /// true = 帳號可用；false = 未登入／受限；暫時不可用（temporarilyUnavailable）
    /// 丟 `.network`（下輪重試，不顯示「尚未登入」）。
    func accountAvailable() async throws -> Bool
    func userRecordName() async throws -> String
    /// 冪等：zone 已存在就用、share 已存在就取回 URL。
    /// `recreateIfUserDeleted`：zone 被使用者在「設定」App 刪掉（userDeletedZone）時要不要
    /// 重建。false → 丟 `.userDeletedZone`（引擎停下、等使用者按「重新同步」）；
    /// true → 使用者已明確要求，重建 zone 與 share（WP3，稽核 travel A9）。
    func ensureZoneAndShare(zoneName: String, recreateIfUserDeleted: Bool) async throws -> (zoneID: TravelShareZoneID, shareURL: String)
    /// 私有庫裡這個 zone 目前的 share URL；zone 或 share 不在 → nil（不建立任何東西）。
    /// 待清單重試前用來確認「還是當初那個 zone」（WP3，稽核 travel A2／mirror A5）。
    func currentShareURL(zoneName: String) async throws -> String?
    /// zoneID 是 owner 端的（ownerName = owner 的 record name）——participant 直接拿它打 sharedDB。
    func fetchShareMetadata(url: String) async throws -> (status: TravelShareParticipantStatus, zoneID: TravelShareZoneID)
    func acceptShare(url: String) async throws
    func databaseChanges(scope: TravelShareScope, since token: Data?) async throws -> TravelShareDatabaseChanges
    func zoneChanges(scope: TravelShareScope, zoneID: TravelShareZoneID, since token: Data?, desiredKeys: [String]?) async throws -> TravelShareZoneChanges
    /// `overwrite`：false = `.ifServerRecordUnchanged`（衝突回 conflicts）；true = `.allKeys`（本機贏後覆寫）。
    /// `systemFields`：id → 上次存下的 change tag（有的記錄以它起頭 encode）。
    /// `allowsCellular`：照片批次帶 CKAsset 時交給 CKOperation 的行動網路政策
    /// （被擋回 `.network`，引擎視為「等待 Wi-Fi」不算失敗）。
    /// limitExceeded 在裡面自動對半拆分重試；partialFailure 逐筆拆成 saved／deleted／
    /// conflicts／failures，不會整批丟錯。
    func modify(
        scope: TravelShareScope, zoneID: TravelShareZoneID, saves: [TravelShareRecordDTO], deletes: [String],
        overwrite: Bool, systemFields: [String: Data], allowsCellular: Bool
    ) async throws -> TravelShareModifyResult
    /// 回傳已複製進 app container 的檔案（CloudKit staging 區會被系統回收）。
    func downloadAssets(scope: TravelShareScope, zoneID: TravelShareZoneID, ids: [String], allowsCellular: Bool) async throws -> [String: URL]
    func participants(zoneID: TravelShareZoneID) async throws -> [TravelShareParticipant]
    func removeParticipant(zoneID: TravelShareZoneID, id: String) async throws
    /// zoneNotFound 視為成功。
    func deleteZone(scope: TravelShareScope, zoneID: TravelShareZoneID) async throws
}

extension TravelShareGateway {
    /// 一般路徑：不重建被使用者刪掉的 zone。
    func ensureZoneAndShare(zoneName: String) async throws -> (zoneID: TravelShareZoneID, shareURL: String) {
        try await ensureZoneAndShare(zoneName: zoneName, recreateIfUserDeleted: false)
    }
}

// MARK: - 執行環境守門

enum TravelShareEnvironment {
    /// 同 ContentView.isRunningUnitTests：TEST_HOST 裡跑 XCTest。
    static var isRunningUnitTests: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// travel 容器已列進 entitlements、可以建 CKContainer。1.16 起 project.yml 的 app
    /// target 以 `SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) TRAVEL_SHARE_CONTAINER_READY"`
    /// 打開（Debug 與 Release 都有）。旗標保留是為了讓 entitlements 不含該容器的建置
    /// 可以整個關掉旅行共享——CKContainer(identifier:) 對未列的容器會回 badContainer／
    /// missingEntitlement（是否在 init 就 trap 尚未真機驗證），關掉旗標就直接不建
    /// gateway、功能顯示為停用。
    static var isContainerProvisioned: Bool {
        #if TRAVEL_SHARE_CONTAINER_READY
        return true
        #else
        return false
        #endif
    }

    /// 真 CKContainer 可不可以建：截圖模式一律不碰雲端（排最前面，與 iCloud 登入狀態
    /// 無關）；其餘看主開關「啟用 iCloud 同步」開、已登入 iCloud、容器已 provision、
    /// 不是單元測試、不是模擬器（模擬器只在 `-forceCloudKitOnSimulator` 時放行，
    /// 與主 store 的旗標一致）。
    static var canUseCloudKit: Bool {
        #if targetEnvironment(simulator)
        let isSimulator = true
        #else
        let isSimulator = false
        #endif
        let arguments = ProcessInfo.processInfo.arguments
        return canUseCloudKit(
            isScreenshotMode: arguments.contains("-screenshotMode"),
            isICloudSyncEnabled: TravelShareSettings.isICloudSyncEnabled,
            isICloudSignedIn: CloudKitSyncService.isICloudSignedIn,
            isContainerProvisioned: isContainerProvisioned,
            isRunningUnitTests: isRunningUnitTests,
            isSimulator: isSimulator,
            forcesCloudKitOnSimulator: arguments.contains("-forceCloudKitOnSimulator")
        )
    }

    /// 上面那顆的純函式版本，也是單元測試唯一驗得到的入口（測試進程裡
    /// `isRunningUnitTests` 恆真，computed property 一定回 false）。
    ///
    /// 1.16 審查修正：`-screenshotMode` 原本排在 guard 之後，而
    /// `CloudKitSyncService.isICloudSignedIn` 是 `ubiquityIdentityToken != nil`——
    /// 沒登入 iCloud 的模擬器一律 false，函式在第一個 guard 就回 false，
    /// 截圖模式那一行**永遠走不到**。結果雖然對（截圖模式零 CloudKit），
    /// 卻無法歸因到這道守門。現在截圖模式最優先、且與其他條件解耦，
    /// 真值表由 TravelShareGatewayTests 覆蓋。
    static func canUseCloudKit(
        isScreenshotMode: Bool,
        isICloudSyncEnabled: Bool,
        isICloudSignedIn: Bool,
        isContainerProvisioned: Bool,
        isRunningUnitTests: Bool,
        isSimulator: Bool,
        forcesCloudKitOnSimulator: Bool
    ) -> Bool {
        if isScreenshotMode { return false }
        guard isICloudSyncEnabled, isICloudSignedIn, isContainerProvisioned, !isRunningUnitTests else { return false }
        return isSimulator ? forcesCloudKitOnSimulator : true
    }
}

// MARK: - 真實實作

/// 無可變狀態（CKContainer 本身執行緒安全），可跨 actor 持有。
final class CloudKitTravelShareGateway: TravelShareGateway, @unchecked Sendable {

    private let container: CKContainer
    /// 下載的 asset 落地目錄（引擎讀完寫進 SwiftData 就刪）。
    private let assetDirectory: URL

    /// 只在 TravelShareEnvironment.canUseCloudKit 時才碰 CKContainer。
    static func makeIfAvailable(assetDirectory: URL) -> CloudKitTravelShareGateway? {
        guard TravelShareEnvironment.canUseCloudKit else { return nil }
        return CloudKitTravelShareGateway(
            container: CKContainer(identifier: TravelShareContainer.identifier),
            assetDirectory: assetDirectory
        )
    }

    init(container: CKContainer, assetDirectory: URL) {
        self.container = container
        self.assetDirectory = assetDirectory
    }

    private func database(_ scope: TravelShareScope) -> CKDatabase {
        switch scope {
        case .privateDB: return container.privateCloudDatabase
        case .sharedDB: return container.sharedCloudDatabase
        }
    }

    /// zone 在自己名下就是私有庫，否則是共享庫。
    private func scope(for zoneID: TravelShareZoneID) -> TravelShareScope {
        zoneID.ownerName == CKCurrentUserDefaultName ? .privateDB : .sharedDB
    }

    // MARK: 帳號

    func accountAvailable() async throws -> Bool {
        let status: CKAccountStatus
        do {
            status = try await container.accountStatus()
        } catch {
            throw Self.map(error)
        }
        switch status {
        case .available: return true
        case .temporarilyUnavailable: throw TravelShareGatewayError.network   // 登入後短暫狀態：下輪重試
        default: return false
        }
    }

    func userRecordName() async throws -> String {
        do {
            return try await container.userRecordID().recordName
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: zone／share

    func ensureZoneAndShare(zoneName: String, recreateIfUserDeleted: Bool) async throws -> (zoneID: TravelShareZoneID, shareURL: String) {
        let db = container.privateCloudDatabase
        let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
        do {
            do {
                _ = try await db.recordZone(for: zoneID)
            } catch let ckError as CKError where ckError.code == .zoneNotFound {
                _ = try await db.save(CKRecordZone(zoneID: zoneID))
            } catch let ckError as CKError where ckError.code == .userDeletedZone {
                // WP3：使用者在「設定」App 刪掉的 zone——沒有明確同意就不重建。
                guard recreateIfUserDeleted else { throw TravelShareGatewayError.userDeletedZone }
                _ = try await db.save(CKRecordZone(zoneID: zoneID))
            }
            // 一個 zone 只能有一個 share：先抓既有的（重複建會 serverRecordChanged）。
            let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
            if let existing = try await Self.fetchShare(shareID, in: db), let url = existing.url {
                return (TravelShareZoneID(zoneID), url.absoluteString)
            }
            let share = CKShare(recordZoneID: zoneID)
            share.publicPermission = .readWrite
            var savedShare: CKShare?
            do {
                savedShare = try await db.save(share) as? CKShare
            } catch let ckError as CKError where ckError.code == .serverRecordChanged {
                // 另一個執行緒／裝置（同 Apple ID）剛建好——取回它的。
                savedShare = try await Self.fetchShare(shareID, in: db)
            }
            guard let url = savedShare?.url ?? share.url else {
                throw TravelShareGatewayError.other("share URL missing after save")
            }
            return (TravelShareZoneID(zoneID), url.absoluteString)
        } catch let gatewayError as TravelShareGatewayError {
            throw gatewayError
        } catch {
            throw Self.map(error)
        }
    }

    func currentShareURL(zoneName: String) async throws -> String? {
        let db = container.privateCloudDatabase
        let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
        do {
            return try await Self.fetchShare(shareID, in: db)?.url?.absoluteString
        } catch let ckError as CKError where ckError.code == .zoneNotFound || ckError.code == .userDeletedZone {
            return nil
        } catch {
            throw Self.map(error)
        }
    }

    private static func fetchShare(_ shareID: CKRecord.ID, in db: CKDatabase) async throws -> CKShare? {
        do {
            return try await db.record(for: shareID) as? CKShare
        } catch let ckError as CKError where ckError.code == .unknownItem {
            return nil
        }
    }

    func fetchShareMetadata(url: String) async throws -> (status: TravelShareParticipantStatus, zoneID: TravelShareZoneID) {
        guard let shareURL = URL(string: url) else { throw TravelShareGatewayError.serverRejected("bad share URL") }
        do {
            let metadata = try await container.shareMetadata(for: shareURL)
            let status: TravelShareParticipantStatus
            switch metadata.participantStatus {
            case .pending: status = .pending
            case .accepted: status = .accepted
            case .removed: status = .removed
            default: status = .unknown
            }
            // participant 端的 zoneID：同名、ownerName = owner 的 user record name。
            // 優先用 share.recordID.zoneID 帶的 owner 名（非 __defaultOwner__ 時），
            // 其次 ownerIdentity；兩者都拿不到就丟錯——絕不回空字串（空 ownerName 會
            // 變成無效 zoneID → zoneNotFound → 誤判 owner 消失）。
            let shareZone = metadata.share.recordID.zoneID
            let ownerName: String
            if shareZone.ownerName != CKCurrentUserDefaultName, !shareZone.ownerName.isEmpty {
                ownerName = shareZone.ownerName
            } else if let name = metadata.ownerIdentity.userRecordID?.recordName, !name.isEmpty {
                ownerName = name
            } else {
                throw TravelShareGatewayError.serverRejected("share owner unknown")
            }
            return (status, TravelShareZoneID(zoneName: shareZone.zoneName, ownerName: ownerName))
        } catch let gatewayError as TravelShareGatewayError {
            throw gatewayError
        } catch {
            throw Self.map(error)
        }
    }

    func acceptShare(url: String) async throws {
        guard let shareURL = URL(string: url) else { throw TravelShareGatewayError.serverRejected("bad share URL") }
        do {
            let metadata = try await container.shareMetadata(for: shareURL)
            _ = try await container.accept(metadata)
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: 變更追蹤

    func databaseChanges(scope: TravelShareScope, since token: Data?) async throws -> TravelShareDatabaseChanges {
        let db = database(scope)
        var serverToken = TravelShareState.token(from: token)
        var changed: [TravelShareZoneID] = []
        var deleted: [TravelShareZoneID] = []
        var purged: [TravelShareZoneID] = []
        do {
            var moreComing = true
            while moreComing {
                let result = try await db.databaseChanges(since: serverToken)
                changed += result.modifications.map { TravelShareZoneID($0.zoneID) }
                deleted += result.deletions.map { TravelShareZoneID($0.zoneID) }
                // WP3：使用者在「設定」App 清掉的 zone 回報成 purged。
                purged += result.deletions.filter { $0.reason == .purged }.map { TravelShareZoneID($0.zoneID) }
                serverToken = result.changeToken
                moreComing = result.moreComing
            }
        } catch {
            throw Self.map(error)
        }
        return TravelShareDatabaseChanges(
            changedZones: changed, deletedZones: deleted, token: TravelShareState.tokenData(serverToken),
            purgedZones: purged
        )
    }

    func zoneChanges(scope: TravelShareScope, zoneID: TravelShareZoneID, since token: Data?, desiredKeys: [String]?) async throws -> TravelShareZoneChanges {
        let db = database(scope)
        var serverToken = TravelShareState.token(from: token)
        var records: [TravelShareRecordDTO] = []
        var deletions: [TravelShareDeletion] = []
        var systemFields: [String: Data] = [:]
        var undecodable: [String] = []
        var unavailable: [String] = []
        /// 加密欄位一個都沒回來的記錄（desiredKeys 對 encryptedValues 是否有效 Apple 沒
        /// 明說）：不設 desiredKeys 重抓一次再解。
        var suspicious: [CKRecord.ID] = []
        do {
            var moreComing = true
            while moreComing {
                let result = try await db.recordZoneChanges(
                    inZoneWith: zoneID.ckZoneID, since: serverToken, desiredKeys: desiredKeys
                )
                for (recordID, modification) in result.modificationResultsByID {
                    guard case .success(let change) = modification else {
                        unavailable.append(recordID.recordName)   // WP3：沒抓成≠被刪
                        continue
                    }
                    if desiredKeys != nil, TravelShareCodec.isMissingEncryptedPayload(change.record) {
                        suspicious.append(change.record.recordID)
                        continue
                    }
                    if let dto = TravelShareCodec.decode(change.record) {
                        records.append(dto)
                        systemFields[dto.id] = TravelShareCodec.systemFieldsData(of: change.record)
                    } else {
                        undecodable.append(change.record.recordID.recordName)
                    }
                }
                deletions += result.deletions.map { TravelShareDeletion(id: $0.recordID.recordName, recordType: $0.recordType) }
                serverToken = result.changeToken
                moreComing = result.moreComing
            }
            if !suspicious.isEmpty {
                // 旅行／地點沒有 asset，整筆重抓很便宜；照片只有 takenAt／座標是加密欄位，
                // 一樣整筆抓（asset 會跟著下來，但這是保險路徑，不是常態）。
                let refetched = try await db.records(for: suspicious)
                for recordID in suspicious {
                    guard case .success(let record)? = refetched[recordID] else {
                        unavailable.append(recordID.recordName)   // WP3：重抓單筆失敗≠被刪
                        continue
                    }
                    guard let dto = TravelShareCodec.decode(record) else {
                        undecodable.append(recordID.recordName)
                        continue
                    }
                    records.append(dto)
                    systemFields[dto.id] = TravelShareCodec.systemFieldsData(of: record)
                }
            }
        } catch {
            throw Self.map(error)
        }
        return TravelShareZoneChanges(
            records: records, deletions: deletions, token: TravelShareState.tokenData(serverToken), systemFields: systemFields,
            undecodableIDs: undecodable, unavailableIDs: unavailable
        )
    }

    // MARK: 寫入

    func modify(
        scope: TravelShareScope, zoneID: TravelShareZoneID, saves: [TravelShareRecordDTO], deletes: [String],
        overwrite: Bool, systemFields: [String: Data], allowsCellular: Bool
    ) async throws -> TravelShareModifyResult {
        let db = database(scope)
        let ckZoneID = zoneID.ckZoneID
        do {
            return try await modifyBatch(
                db: db, zoneID: ckZoneID, saves: saves, deletes: deletes,
                overwrite: overwrite, systemFields: systemFields, allowsCellular: allowsCellular
            )
        } catch let ckError as CKError where ckError.code == .limitExceeded && (saves.count + deletes.count) > 1 {
            // 對半拆分重試（Apple 指引）。
            let saveMid = saves.count / 2
            let deleteMid = deletes.count / 2
            var result = try await modify(
                scope: scope, zoneID: zoneID,
                saves: Array(saves[..<saveMid]), deletes: Array(deletes[..<deleteMid]),
                overwrite: overwrite, systemFields: systemFields, allowsCellular: allowsCellular
            )
            result.merge(try await modify(
                scope: scope, zoneID: zoneID,
                saves: Array(saves[saveMid...]), deletes: Array(deletes[deleteMid...]),
                overwrite: overwrite, systemFields: systemFields, allowsCellular: allowsCellular
            ))
            return result
        } catch {
            throw Self.map(error)
        }
    }

    /// 用 CKModifyRecordsOperation 而不是 CKDatabase 的 async 包裝：包裝在任何一筆
    /// 失敗時以 `partialFailure` 整批 throw、逐筆結果全部丟掉（atomically:false 也一樣），
    /// 而 serverRecordChanged／單筆 unknownItem 是正常路徑，必須逐筆拿到。
    private func modifyBatch(
        db: CKDatabase, zoneID: CKRecordZone.ID, saves: [TravelShareRecordDTO], deletes: [String],
        overwrite: Bool, systemFields: [String: Data], allowsCellular: Bool
    ) async throws -> TravelShareModifyResult {
        let records = saves.map { TravelShareCodec.encode($0, zoneID: zoneID, systemFields: systemFields[$0.id]) }
        let deleteIDs = deletes.map { TravelShareCodec.recordID($0, zoneID: zoneID) }
        let saveBox = TravelShareLockedBox<[CKRecord.ID: Result<CKRecord, Error>]>([:])
        let deleteBox = TravelShareLockedBox<[CKRecord.ID: Result<Void, Error>]>([:])
        let operation = CKModifyRecordsOperation(recordsToSave: records, recordIDsToDelete: deleteIDs)
        operation.savePolicy = overwrite ? .allKeys : .ifServerRecordUnchanged
        operation.isAtomic = false
        operation.configuration.allowsCellularAccess = allowsCellular
        operation.qualityOfService = .utility
        operation.perRecordSaveBlock = { recordID, result in
            saveBox.with { $0[recordID] = result }
        }
        operation.perRecordDeleteBlock = { recordID, result in
            deleteBox.with { $0[recordID] = result }
        }
        let outcome: Result<Void, Error> = await withCheckedContinuation { continuation in
            operation.modifyRecordsResultBlock = { continuation.resume(returning: $0) }
            db.add(operation)
        }
        var operationError: Error?
        if case .failure(let error) = outcome {
            if let ckError = error as? CKError, ckError.code == .partialFailure {
                operationError = error   // 逐筆結果在 saveBox／deleteBox；缺的從 partialErrorsByItemID 補
            } else {
                throw error   // limitExceeded → 呼叫端拆批；其他 → map
            }
        }
        return Self.modifyResult(
            saveIDs: records.map(\.recordID), deleteIDs: deleteIDs,
            saveResults: saveBox.with { $0 }, deleteResults: deleteBox.with { $0 },
            operationError: operationError
        )
    }

    /// 純函數：逐筆結果（＋整批 partialFailure 的 partialErrorsByItemID 當後備）→
    /// TravelShareModifyResult。規則：
    ///   * save：成功 → saved＋change tag；serverRecordChanged 帶 serverRecord → conflicts
    ///     （＋server 版的 change tag，覆寫時用）；其他錯誤 → failures；沒有任何結果
    ///     （非 atomic 已提交、伺服器沒回報）→ 視為成功。
    ///   * delete：成功或 unknownItem（早已不在：cascade／對方刪了）→ deleted；其他 → failures。
    static func modifyResult(
        saveIDs: [CKRecord.ID], deleteIDs: [CKRecord.ID],
        saveResults: [CKRecord.ID: Result<CKRecord, Error>],
        deleteResults: [CKRecord.ID: Result<Void, Error>],
        operationError: Error?
    ) -> TravelShareModifyResult {
        let partialErrors = (operationError as? CKError)?.partialErrorsByItemID ?? [:]
        var result = TravelShareModifyResult()
        for recordID in saveIDs {
            let id = recordID.recordName
            var error: Error?
            switch saveResults[recordID] {
            case .success(let record)?:
                result.saved.append(id)
                result.systemFields[id] = TravelShareCodec.systemFieldsData(of: record)
                continue
            case .failure(let failure)?:
                error = failure
            case nil:
                error = partialErrors[recordID]
            }
            guard let error else {
                result.saved.append(id)
                continue
            }
            if let ckError = error as? CKError, ckError.code == .serverRecordChanged,
               let server = ckError.serverRecord, let dto = TravelShareCodec.decode(server) {
                result.conflicts[id] = dto
                result.systemFields[id] = TravelShareCodec.systemFieldsData(of: server)
            } else {
                result.failures[id] = map(error)
            }
        }
        for recordID in deleteIDs {
            let id = recordID.recordName
            var error: Error?
            switch deleteResults[recordID] {
            case .success?:
                result.deleted.append(id)
                continue
            case .failure(let failure)?:
                error = failure
            case nil:
                error = partialErrors[recordID]
            }
            guard let error else {
                result.deleted.append(id)
                continue
            }
            let mapped = map(error)
            if mapped == .unknownItem {
                result.deleted.append(id)
            } else {
                result.failures[id] = mapped
            }
        }
        return result
    }

    // MARK: asset 下載

    func downloadAssets(scope: TravelShareScope, zoneID: TravelShareZoneID, ids: [String], allowsCellular: Bool) async throws -> [String: URL] {
        guard !ids.isEmpty else { return [:] }
        let db = database(scope)
        let ckZoneID = zoneID.ckZoneID
        let directory = assetDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let box = TravelShareLockedBox<[String: URL]>([:])
        let operation = CKFetchRecordsOperation(recordIDs: ids.map { TravelShareCodec.recordID($0, zoneID: ckZoneID) })
        operation.desiredKeys = [TravelShareCodec.assetKey]
        operation.configuration.allowsCellularAccess = allowsCellular
        operation.qualityOfService = .utility
        operation.perRecordResultBlock = { recordID, recordResult in
            guard case .success(let record) = recordResult,
                  let asset = record[TravelShareCodec.assetKey] as? CKAsset,
                  let source = asset.fileURL else { return }
            // staging 區會被系統回收：立刻搬進 app container。
            let destination = directory.appendingPathComponent("\(recordID.recordName).jpg")
            try? FileManager.default.removeItem(at: destination)
            if (try? FileManager.default.copyItem(at: source, to: destination)) != nil {
                box.with { $0[recordID.recordName] = destination }
            }
        }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                operation.fetchRecordsResultBlock = { operationResult in
                    continuation.resume(with: operationResult)
                }
                db.add(operation)
            }
        } catch {
            // 部分失敗（單筆 unknownItem 等）：已抓到的照樣回傳，整體錯誤才丟。
            if let ckError = error as? CKError, ckError.code == .partialFailure {
                return box.with { $0 }
            }
            throw Self.map(error)
        }
        return box.with { $0 }
    }

    // MARK: 參與者

    func participants(zoneID: TravelShareZoneID) async throws -> [TravelShareParticipant] {
        let db = database(scope(for: zoneID))
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID.ckZoneID)
        do {
            guard let share = try await Self.fetchShare(shareID, in: db) else {
                throw TravelShareGatewayError.unknownItem
            }
            let me = share.currentUserParticipant?.userIdentity.userRecordID?.recordName
            return share.participants.map { participant in
                let name = participant.userIdentity.userRecordID?.recordName ?? ""
                return TravelShareParticipant(
                    id: name,
                    isOwner: participant.role == .owner,
                    isMe: !name.isEmpty && name == me,
                    acceptanceStatus: Self.name(participant.acceptanceStatus),
                    permission: Self.name(participant.permission)
                )
            }
        } catch let gatewayError as TravelShareGatewayError {
            throw gatewayError
        } catch {
            throw Self.map(error)
        }
    }

    func removeParticipant(zoneID: TravelShareZoneID, id: String) async throws {
        let db = container.privateCloudDatabase   // 只有 owner 能移除
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID.ckZoneID)
        do {
            guard let share = try await Self.fetchShare(shareID, in: db) else {
                throw TravelShareGatewayError.unknownItem
            }
            guard let victim = share.participants.first(where: { $0.userIdentity.userRecordID?.recordName == id }),
                  victim.role != .owner else { return }
            share.removeParticipant(victim)
            _ = try await db.save(share)
        } catch let gatewayError as TravelShareGatewayError {
            throw gatewayError
        } catch {
            throw Self.map(error)
        }
    }

    func deleteZone(scope: TravelShareScope, zoneID: TravelShareZoneID) async throws {
        do {
            _ = try await database(scope).deleteRecordZone(withID: zoneID.ckZoneID)
        } catch let ckError as CKError where ckError.code == .zoneNotFound || ckError.code == .userDeletedZone {
            return
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: Development schema 種子（DEBUG；Production 部署前由協調者在實機跑）

    #if DEBUG
    /// `-seedTravelShareSchema`：在 Development 環境對三種 record type 各存一筆所有欄位
    /// 非 nil 的記錄（含 CKAsset 與全部 encryptedValues）再整個 zone 刪掉，讓 Console
    /// 的 Deploy to Production 帶齊欄位表。回傳寫入的 record type 數。
    func seedDevelopmentSchema() async throws -> Int {
        let db = container.privateCloudDatabase
        let zoneID = CKRecordZone.ID(zoneName: "TravelShare-schema-seed", ownerName: CKCurrentUserDefaultName)
        try FileManager.default.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
        let assetURL = assetDirectory.appendingPathComponent("schema-seed.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: assetURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: assetURL) }
        do {
            _ = try await db.save(CKRecordZone(zoneID: zoneID))
            let records = TravelShareCodec.schemaSeedRecords(zoneID: zoneID, assetFileURL: assetURL)
            let response = try await db.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys, atomically: true)
            _ = try await db.deleteRecordZone(withID: zoneID)
            return response.saveResults.count
        } catch {
            throw Self.map(error)
        }
    }
    #endif

    // MARK: 錯誤對照

    static func map(_ error: Error) -> TravelShareGatewayError {
        if let gatewayError = error as? TravelShareGatewayError { return gatewayError }
        guard let ckError = error as? CKError else {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain { return .network }
            return .other(error.localizedDescription)
        }
        switch ckError.code {
        case .notAuthenticated:
            return .notSignedIn
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy:
            return .network
        case .quotaExceeded:
            return .quotaExceeded
        case .permissionFailure:
            return .permissionFailure
        case .zoneNotFound:
            return .zoneNotFound
        case .userDeletedZone:
            return .userDeletedZone
        case .changeTokenExpired:
            return .changeTokenExpired
        case .unknownItem:
            return .unknownItem
        case .participantMayNeedVerification:
            return .participantMayNeedVerification
        case .serverRejectedRequest, .invalidArguments:
            return .serverRejected(ckError.localizedDescription)
        case .badContainer, .missingEntitlement:
            return .containerUnavailable
        case .partialFailure:
            // 整批 partialFailure（字典順序不定，不能取 first）：依嚴重度挑一個代表——
            // 配額 → 未登入 → 權限 → 容器 → schema → zone → 網路 → 其他。
            let mapped = (ckError.partialErrorsByItemID ?? [:]).values.map { map($0) }
            return mapped.min { severity($0) < severity($1) } ?? .other(ckError.localizedDescription)
        default:
            return .other("CKError \(ckError.code.rawValue): \(ckError.localizedDescription)")
        }
    }

    /// partialFailure 代表錯誤的優先序（數字小＝優先）。
    static func severity(_ error: TravelShareGatewayError) -> Int {
        switch error {
        case .quotaExceeded: return 0
        case .notSignedIn: return 1
        case .permissionFailure: return 2
        case .containerUnavailable: return 3
        case .serverRejected: return 4
        case .zoneNotFound, .userDeletedZone: return 5
        case .network: return 6
        case .participantMayNeedVerification: return 7
        case .changeTokenExpired: return 8
        case .unknownItem: return 9
        case .other: return 10
        }
    }

    private static func name(_ status: CKShare.ParticipantAcceptanceStatus) -> String {
        switch status {
        case .pending: return "pending"
        case .accepted: return "accepted"
        case .removed: return "removed"
        default: return "unknown"
        }
    }

    private static func name(_ permission: CKShare.ParticipantPermission) -> String {
        switch permission {
        case .none: return "none"
        case .readOnly: return "readOnly"
        case .readWrite: return "readWrite"
        default: return "unknown"
        }
    }
}

// MARK: - 小工具

/// 給 CKOperation 的 callback 收集結果用：NSLock 保護、可跨 @Sendable closure 持有
/// （Value 可以不是 Sendable——CKRecord 只在 lock 裡讀寫）。
final class TravelShareLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func with<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
