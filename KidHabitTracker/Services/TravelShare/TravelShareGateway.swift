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
    case changeTokenExpired
    /// share 不存在（owner 刪了 zone）或記錄不存在。
    case unknownItem
    /// 使用者尚未被驗證為參與者（要等 owner／系統）。
    case participantMayNeedVerification
    /// Production schema 未部署、參數不合法等——不是重試能解的。
    case serverRejected(String)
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
}

struct TravelShareDeletion: Sendable, Equatable, Hashable {
    var id: String
    var recordType: String
}

struct TravelShareZoneChanges: Sendable, Equatable {
    var records: [TravelShareRecordDTO]
    var deletions: [TravelShareDeletion]
    var token: Data?
}

struct TravelShareModifyResult: Sendable, Equatable {
    var saved: [String] = []
    var deleted: [String] = []
    /// serverRecordChanged：id → server 版本（引擎以 updatedAt 仲裁）。
    var conflicts: [String: TravelShareRecordDTO] = [:]
    /// 單筆失敗（quota、permission…）。
    var failures: [String: TravelShareGatewayError] = [:]

    mutating func merge(_ other: TravelShareModifyResult) {
        saved += other.saved
        deleted += other.deleted
        conflicts.merge(other.conflicts) { _, new in new }
        failures.merge(other.failures) { _, new in new }
    }
}

protocol TravelShareGateway: Sendable {
    func accountAvailable() async throws -> Bool
    func userRecordName() async throws -> String
    /// 冪等：zone 已存在就用、share 已存在就取回 URL。
    func ensureZoneAndShare(zoneName: String) async throws -> (zoneID: TravelShareZoneID, shareURL: String)
    /// zoneID 是 owner 端的（ownerName = owner 的 record name）——participant 直接拿它打 sharedDB。
    func fetchShareMetadata(url: String) async throws -> (status: TravelShareParticipantStatus, zoneID: TravelShareZoneID)
    func acceptShare(url: String) async throws
    func databaseChanges(scope: TravelShareScope, since token: Data?) async throws -> TravelShareDatabaseChanges
    func zoneChanges(scope: TravelShareScope, zoneID: TravelShareZoneID, since token: Data?, desiredKeys: [String]?) async throws -> TravelShareZoneChanges
    /// `overwrite`：false = `.ifServerRecordUnchanged`（衝突回 conflicts）；true = `.allKeys`（本機贏後覆寫）。
    /// limitExceeded 在裡面自動對半拆分重試。
    func modify(scope: TravelShareScope, zoneID: TravelShareZoneID, saves: [TravelShareRecordDTO], deletes: [String], overwrite: Bool) async throws -> TravelShareModifyResult
    /// 回傳已複製進 app container 的檔案（CloudKit staging 區會被系統回收）。
    func downloadAssets(scope: TravelShareScope, zoneID: TravelShareZoneID, ids: [String], allowsCellular: Bool) async throws -> [String: URL]
    func participants(zoneID: TravelShareZoneID) async throws -> [TravelShareParticipant]
    func removeParticipant(zoneID: TravelShareZoneID, id: String) async throws
    /// zoneNotFound 視為成功。
    func deleteZone(scope: TravelShareScope, zoneID: TravelShareZoneID) async throws
}

// MARK: - 執行環境守門

enum TravelShareEnvironment {
    /// 同 ContentView.isRunningUnitTests：TEST_HOST 裡跑 XCTest。
    static var isRunningUnitTests: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// 真 CKContainer 可不可以建：已登入 iCloud、不是單元測試、不是模擬器
    /// （模擬器只在 `-forceCloudKitOnSimulator` 時放行，與主 store 的旗標一致）。
    static var canUseCloudKit: Bool {
        guard CloudKitSyncService.isICloudSignedIn, !isRunningUnitTests else { return false }
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") { return false }
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("-forceCloudKitOnSimulator")
        #else
        return true
        #endif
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
        do {
            return try await container.accountStatus() == .available
        } catch {
            throw Self.map(error)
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

    func ensureZoneAndShare(zoneName: String) async throws -> (zoneID: TravelShareZoneID, shareURL: String) {
        let db = container.privateCloudDatabase
        let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
        do {
            do {
                _ = try await db.recordZone(for: zoneID)
            } catch let ckError as CKError where ckError.code == .zoneNotFound {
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
            // metadata 的 share.recordID.zoneID 通常已經帶 owner 名；保險起見
            // 以 ownerIdentity 為準。
            let shareZone = metadata.share.recordID.zoneID
            let ownerName = metadata.ownerIdentity.userRecordID?.recordName
                ?? (shareZone.ownerName == CKCurrentUserDefaultName ? "" : shareZone.ownerName)
            return (status, TravelShareZoneID(zoneName: shareZone.zoneName, ownerName: ownerName))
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
        do {
            var moreComing = true
            while moreComing {
                let result = try await db.databaseChanges(since: serverToken)
                changed += result.modifications.map { TravelShareZoneID($0.zoneID) }
                deleted += result.deletions.map { TravelShareZoneID($0.zoneID) }
                serverToken = result.changeToken
                moreComing = result.moreComing
            }
        } catch {
            throw Self.map(error)
        }
        return TravelShareDatabaseChanges(
            changedZones: changed, deletedZones: deleted, token: TravelShareState.tokenData(serverToken)
        )
    }

    func zoneChanges(scope: TravelShareScope, zoneID: TravelShareZoneID, since token: Data?, desiredKeys: [String]?) async throws -> TravelShareZoneChanges {
        let db = database(scope)
        var serverToken = TravelShareState.token(from: token)
        var records: [TravelShareRecordDTO] = []
        var deletions: [TravelShareDeletion] = []
        do {
            var moreComing = true
            while moreComing {
                let result = try await db.recordZoneChanges(
                    inZoneWith: zoneID.ckZoneID, since: serverToken, desiredKeys: desiredKeys
                )
                for (_, modification) in result.modificationResultsByID {
                    guard case .success(let change) = modification else { continue }
                    if let dto = TravelShareCodec.decode(change.record) {
                        records.append(dto)
                    }
                }
                deletions += result.deletions.map { TravelShareDeletion(id: $0.recordID.recordName, recordType: $0.recordType) }
                serverToken = result.changeToken
                moreComing = result.moreComing
            }
        } catch {
            throw Self.map(error)
        }
        return TravelShareZoneChanges(records: records, deletions: deletions, token: TravelShareState.tokenData(serverToken))
    }

    // MARK: 寫入

    func modify(scope: TravelShareScope, zoneID: TravelShareZoneID, saves: [TravelShareRecordDTO], deletes: [String], overwrite: Bool) async throws -> TravelShareModifyResult {
        let db = database(scope)
        let ckZoneID = zoneID.ckZoneID
        do {
            return try await modifyBatch(db: db, zoneID: ckZoneID, saves: saves, deletes: deletes, overwrite: overwrite)
        } catch let ckError as CKError where ckError.code == .limitExceeded && (saves.count + deletes.count) > 1 {
            // 對半拆分重試（Apple 指引）。
            let saveMid = saves.count / 2
            let deleteMid = deletes.count / 2
            var result = try await modify(
                scope: scope, zoneID: zoneID,
                saves: Array(saves[..<saveMid]), deletes: Array(deletes[..<deleteMid]), overwrite: overwrite
            )
            result.merge(try await modify(
                scope: scope, zoneID: zoneID,
                saves: Array(saves[saveMid...]), deletes: Array(deletes[deleteMid...]), overwrite: overwrite
            ))
            return result
        } catch {
            throw Self.map(error)
        }
    }

    private func modifyBatch(db: CKDatabase, zoneID: CKRecordZone.ID, saves: [TravelShareRecordDTO], deletes: [String], overwrite: Bool) async throws -> TravelShareModifyResult {
        let records = saves.map { TravelShareCodec.encode($0, zoneID: zoneID) }
        let deleteIDs = deletes.map { TravelShareCodec.recordID($0, zoneID: zoneID) }
        let response = try await db.modifyRecords(
            saving: records, deleting: deleteIDs,
            savePolicy: overwrite ? .allKeys : .ifServerRecordUnchanged,
            atomically: false
        )
        var result = TravelShareModifyResult()
        for (recordID, saveResult) in response.saveResults {
            let id = recordID.recordName
            switch saveResult {
            case .success:
                result.saved.append(id)
            case .failure(let error):
                if let ckError = error as? CKError, ckError.code == .serverRecordChanged,
                   let server = ckError.serverRecord, let dto = TravelShareCodec.decode(server) {
                    result.conflicts[id] = dto
                } else {
                    result.failures[id] = Self.map(error)
                }
            }
        }
        for (recordID, deleteResult) in response.deleteResults {
            let id = recordID.recordName
            switch deleteResult {
            case .success:
                result.deleted.append(id)
            case .failure(let error):
                if let ckError = error as? CKError, ckError.code == .unknownItem {
                    result.deleted.append(id)   // 已經不在（cascade 或對方刪了）
                } else {
                    result.failures[id] = Self.map(error)
                }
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
        } catch let ckError as CKError where ckError.code == .zoneNotFound {
            return
        } catch {
            throw Self.map(error)
        }
    }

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
        case .zoneNotFound, .userDeletedZone:
            return .zoneNotFound
        case .changeTokenExpired:
            return .changeTokenExpired
        case .unknownItem:
            return .unknownItem
        case .participantMayNeedVerification:
            return .participantMayNeedVerification
        case .serverRejectedRequest, .invalidArguments, .badContainer, .missingEntitlement:
            return .serverRejected(ckError.localizedDescription)
        case .partialFailure:
            // 整批 partialFailure：取第一個能對照的子錯誤。
            if let first = ckError.partialErrorsByItemID?.values.first {
                return map(first)
            }
            return .other(ckError.localizedDescription)
        default:
            return .other("CKError \(ckError.code.rawValue): \(ckError.localizedDescription)")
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

/// 給 CKOperation 的 callback 收集結果用：NSLock 保護、可跨 @Sendable closure 持有。
final class TravelShareLockedBox<Value: Sendable>: @unchecked Sendable {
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
