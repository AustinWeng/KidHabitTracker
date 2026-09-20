import CloudKit
import Foundation

// MARK: - 家庭同步：CloudKit gateway（1.17 第 3 個 PR）
//
// `CloudKitSyncService` 與 CloudKit 之間唯一的門。協定只收發值型別 DTO；
// CKRecord／CKRecord.ID／CKContainer 全部關在 `CloudKitFamilyCloudGateway` 裡。
// 單元測試用 `FakeFamilyCloudGateway`（測試 target，不進 App target）。
//
// 這個 PR 的鐵則是「行為和 1.16 完全相同」，所以下面每一支方法都標了它取代的
// 1.16 程式碼與必須逐字保留的語意。

/// 所有家庭同步的 CloudKit 讀寫都經過這道門。
/// 正式實作是 actor（內部有 CKRecord 快取）；測試用 `FakeFamilyCloudGateway`。
protocol FamilyCloudGateway: Sendable {

    // MARK: 身分

    /// 這台登入的 Apple ID 的 userRecordName。未登入／拿不到 → nil（**不丟錯**，
    /// 沿用 1.16 `currentUserRecordName()` 的 `try?` 語意）。
    func currentUserRecordName() async -> String?

    /// `CKAccountChanged` 之後清掉內部快取（userRecordName 與 CKRecord 快取）。
    func invalidateIdentityCache() async

    // MARK: FamilySync（family-<code> 與 -tombstone）

    /// 讀一筆。不存在 → 丟 `FamilyCloudError(code: .unknownItem)`。
    func fetchFamilyRecord(name: String) async throws -> FamilyRecordDTO

    /// 條件寫入（`.ifServerRecordUnchanged`，＝ `CKDatabase.save` 的預設政策）。
    ///
    /// `base`：同一輪剛從伺服器讀回來的那一筆；nil＝記錄不存在，建新的。
    /// **只覆寫 `fields` 列出的 key**，其餘欄位沿用伺服器上的值——這正是 1.16
    /// `let record = serverRecord ?? CKRecord(...)` 的行為，也是舊版寫回時新欄位
    /// 不會被清掉的唯一依據（規格 §2.7）。
    /// `serverRecordChanged` 時丟出的 `FamilyCloudError.serverRecord` 帶著較新的那一版
    /// （含可以直接重試的 `writeToken`）。
    @discardableResult
    func saveFamilyRecord(
        base: FamilyRecordDTO?,
        name: String,
        fields: [String: FamilyFieldValue]
    ) async throws -> FamilyRecordDTO

    /// 強制覆寫：`serverRecordChanged` 時把 fields 疊到伺服器版本再存一次。
    /// **只給刪除標記用**（1.16 `saveOverwriting(_:)` 的原樣搬家）。快照上傳一律走
    /// 上面的條件寫入，否則會把這一版不認得的欄位清掉。
    func saveOverwritingFamilyRecord(name: String, fields: [String: FamilyFieldValue]) async throws

    /// 刪一筆。unknownItem 照樣丟出來（呼叫端各自決定算不算成功，語意和 1.16 一致）。
    func deleteRecord(name: String) async throws

    // MARK: AppConfig（規格 §7）

    /// 讀 `appconfig-v1`。不存在 → 丟 `FamilyCloudError(code: .unknownItem)`；
    /// Production schema 還沒部署 → `serverRejectedRequest`（兩者都當「沒有可信的開關」）。
    func fetchAppConfig(name: String) async throws -> AppConfigDTO

    // MARK: FamilyMember（規格 §2.4）——PR3 只實作，沒有呼叫端

    /// 以 recordID 批次讀（強一致）。呼叫端自己分批（每批最多 5 筆，規格 §3.2）。
    /// partialFailure 在裡面拆成逐筆結果，不整批丟錯。
    func fetchMemberRecords(names: [String]) async throws -> [MemberRecordFetch]

    /// `CKQuery(FamilyMember, familyCode == code)`，用於新成員發現（規格 §3.4）。
    /// 沒有索引時丟 `serverRejectedRequest`（F9 的診斷靠它）。
    func queryMemberRecords(familyCode: String, limit: Int) async throws -> [MemberRecordDTO]

    /// 條件寫入自己的成員記錄；語意同 `saveFamilyRecord`。
    @discardableResult
    func saveMemberRecord(base: MemberRecordDTO?, dto: MemberRecordDTO) async throws -> MemberRecordDTO

    // MARK: 私有庫鏡射區（deleteAllData）

    /// `com.apple.coredata.cloudkit.zone`。`zoneNotFound` 在裡面視為成功。
    /// 名稱刻意避開 "wipe"：`repairForeignDeletion` 全段不得出現這五個字母
    /// （FamilyLifecycleTests 的原始碼比對）。
    func deletePrivateMirrorZone() async throws
}

// MARK: - 正式實作

/// CKContainer 的建立**必須維持 lazy**：`CloudKitSyncService` 的註解記載，沒有 iCloud
/// 帳號的 iOS 26 模擬器上 `CKContainer(identifier:)` 會在 init 就 trap-assert，Swift 的
/// catch 接不住。`CloudKitSyncService.shared` 是 `static let`，App 一啟動就建 gateway；
/// gateway 若在 init 就建 container，沒登入 iCloud 的裝置會開機即 crash。
/// 所以這裡的 init 只設空狀態，container 第一次真的要用時才建。
actor CloudKitFamilyCloudGateway: FamilyCloudGateway {

    static let containerIdentifier = "iCloud.com.austinweng.KidHabitTracker"

    private lazy var container = CKContainer(identifier: Self.containerIdentifier)
    private lazy var publicDB: CKDatabase = container.publicCloudDatabase

    /// 條件寫入的關鍵：呼叫端拿到的 DTO 只帶 token，真正要送回伺服器的是**伺服器
    /// 回來的那一個 CKRecord 原件**（身上帶著這一版不認得的所有欄位）。
    /// 用 DTO 重建 CKRecord 會把那些欄位清掉，而且沒有任何單元測試會紅。
    private var recordCache: [String: CachedRecord] = [:]
    /// 只快取成功拿到的非 nil 值；未登入與失敗都不進快取（否則離線一次就永遠 nil）。
    private var cachedUserRecordName: String?

    private struct CachedRecord {
        var token: String
        var record: CKRecord
    }

    init() {}

    // MARK: 身分

    func currentUserRecordName() async -> String? {
        guard CloudKitSyncService.isICloudSignedIn else { return nil }
        if let cachedUserRecordName { return cachedUserRecordName }
        guard let name = try? await container.userRecordID().recordName else { return nil }
        cachedUserRecordName = name
        return name
    }

    func invalidateIdentityCache() {
        cachedUserRecordName = nil
        recordCache.removeAll()
    }

    // MARK: FamilySync

    func fetchFamilyRecord(name: String) async throws -> FamilyRecordDTO {
        do {
            let record = try await publicDB.record(for: CKRecord.ID(recordName: name))
            return cacheFamilyRecord(record)
        } catch {
            throw cloudError(error)
        }
    }

    @discardableResult
    func saveFamilyRecord(
        base: FamilyRecordDTO?,
        name: String,
        fields: [String: FamilyFieldValue]
    ) async throws -> FamilyRecordDTO {
        let record: CKRecord
        if let base {
            // 快取 miss 理論上不會發生（同一輪讀完就寫）。真的發生時**絕對不要靜默重建**：
            // 重建等於把伺服器上這一版不認得的欄位全部清掉，而且沒有測試抓得到。
            guard let cached = recordCache[name], cached.token == base.writeToken else {
                throw FamilyCloudError(
                    code: .serverRecordChanged,
                    message: "The record this device read is no longer available for a conditional save."
                )
            }
            record = cached.record
        } else {
            record = CKRecord(recordType: FamilyCloudRecordType.familySync, recordID: CKRecord.ID(recordName: name))
        }
        apply(fields, to: record)
        do {
            let saved = try await publicDB.save(record)   // default policy: fails on stale change tag
            return cacheFamilyRecord(saved)
        } catch {
            throw cloudError(error)
        }
    }

    func saveOverwritingFamilyRecord(name: String, fields: [String: FamilyFieldValue]) async throws {
        // 1.16 的刪除標記一律是新建的 CKRecord（不是伺服器回來的那一筆），衝突時才把
        // 本機的 allKeys 疊到伺服器版本上再存一次。這裡逐字保留同一條路徑。
        let record = CKRecord(recordType: FamilyCloudRecordType.familySync, recordID: CKRecord.ID(recordName: name))
        apply(fields, to: record)
        do {
            _ = try await publicDB.save(record)
        } catch let ckError as CKError where ckError.code == .serverRecordChanged {
            guard let server = ckError.serverRecord else { throw cloudError(ckError) }
            for key in record.allKeys() {
                server[key] = record[key]
            }
            do {
                _ = try await publicDB.save(server)
            } catch {
                throw cloudError(error)
            }
        } catch {
            throw cloudError(error)
        }
    }

    func deleteRecord(name: String) async throws {
        do {
            _ = try await publicDB.deleteRecord(withID: CKRecord.ID(recordName: name))
            recordCache.removeValue(forKey: name)
        } catch {
            throw cloudError(error)
        }
    }

    // MARK: AppConfig

    func fetchAppConfig(name: String) async throws -> AppConfigDTO {
        do {
            let record = try await publicDB.record(for: CKRecord.ID(recordName: name))
            return Self.appConfigDTO(from: record)
        } catch {
            throw cloudError(error)
        }
    }

    // MARK: FamilyMember（PR5／PR6a 才會有呼叫端）

    func fetchMemberRecords(names: [String]) async throws -> [MemberRecordFetch] {
        guard !names.isEmpty else { return [] }
        let results: [CKRecord.ID: Result<CKRecord, Error>]
        do {
            results = try await publicDB.records(for: names.map { CKRecord.ID(recordName: $0) })
        } catch {
            throw cloudError(error)
        }
        var fetched: [MemberRecordFetch] = []
        for name in names {
            guard let result = results[CKRecord.ID(recordName: name)] else {
                fetched.append(.missing(recordName: name))
                continue
            }
            switch result {
            case .success(let record):
                fetched.append(.found(cacheMemberRecord(record)))
            case .failure(let error):
                let mapped = cloudError(error)
                fetched.append(mapped.effectiveCode == .unknownItem
                               ? .missing(recordName: name)
                               : .failed(recordName: name, mapped))
            }
        }
        return fetched
    }

    func queryMemberRecords(familyCode: String, limit: Int) async throws -> [MemberRecordDTO] {
        let query = CKQuery(
            recordType: FamilyCloudRecordType.familyMember,
            predicate: NSPredicate(format: "familyCode == %@", familyCode)
        )
        do {
            let (matches, _) = try await publicDB.records(matching: query, resultsLimit: limit)
            return matches.compactMap { try? $0.1.get() }.map { cacheMemberRecord($0) }
        } catch {
            throw cloudError(error)
        }
    }

    @discardableResult
    func saveMemberRecord(base: MemberRecordDTO?, dto: MemberRecordDTO) async throws -> MemberRecordDTO {
        let record: CKRecord
        if let base {
            guard let cached = recordCache[base.recordName], cached.token == base.writeToken else {
                throw FamilyCloudError(
                    code: .serverRecordChanged,
                    message: "The record this device read is no longer available for a conditional save."
                )
            }
            record = cached.record
        } else {
            record = CKRecord(
                recordType: FamilyCloudRecordType.familyMember,
                recordID: CKRecord.ID(recordName: dto.recordName)
            )
        }
        apply(Self.memberFields(from: dto), to: record)
        do {
            let saved = try await publicDB.save(record)
            return cacheMemberRecord(saved)
        } catch {
            throw cloudError(error)
        }
    }

    // MARK: 私有庫鏡射區

    func deletePrivateMirrorZone() async throws {
        let zoneID = CKRecordZone.ID(zoneName: "com.apple.coredata.cloudkit.zone")
        do {
            _ = try await container.privateCloudDatabase.deleteRecordZone(withID: zoneID)
        } catch let ckError as CKError where ckError.code == .zoneNotFound {
            return   // already gone — fine
        } catch {
            throw cloudError(error)
        }
    }

    // MARK: 內部

    /// 錯誤對照：同時保留原始 code、拆掉 partialFailure 的 code 與原文。
    /// `serverRecord` 也進快取，呼叫端拿到的 DTO 可以直接當下一次條件寫入的 base。
    private func cloudError(_ error: Error) -> FamilyCloudError {
        guard let ckError = error as? CKError else { return FamilyCloudError(other: error) }
        let fresher = ckError.serverRecord.map { cacheFamilyRecord($0) }
        return FamilyCloudError(
            ckError,
            effectiveCode: CloudKitSyncService.effectiveCode(ckError),
            serverRecord: fresher
        )
    }

    private func cacheFamilyRecord(_ record: CKRecord) -> FamilyRecordDTO {
        let token = UUID().uuidString
        recordCache[record.recordID.recordName] = CachedRecord(token: token, record: record)
        return Self.familyDTO(from: record, writeToken: token)
    }

    private func cacheMemberRecord(_ record: CKRecord) -> MemberRecordDTO {
        let token = UUID().uuidString
        recordCache[record.recordID.recordName] = CachedRecord(token: token, record: record)
        return Self.memberDTO(from: record, writeToken: token)
    }

    private func apply(_ fields: [String: FamilyFieldValue], to record: CKRecord) {
        for (key, value) in fields {
            record[key] = value.recordValue
        }
    }

    // MARK: CKRecord ↔ DTO

    static func familyDTO(from record: CKRecord, writeToken: String?) -> FamilyRecordDTO {
        var dto = FamilyRecordDTO(recordName: record.recordID.recordName)
        dto.recordType = record.recordType
        dto.creatorUserRecordName = record.creatorUserRecordID?.recordName
        dto.lastModifiedUserRecordName = record.lastModifiedUserRecordID?.recordName
        dto.creationDate = record.creationDate
        dto.modificationDate = record.modificationDate
        dto.recordChangeTag = record.recordChangeTag
        dto.familyCode = record["familyCode"] as? String
        dto.dataJSON = record["dataJSON"] as? Data
        dto.updatedAt = record["updatedAt"] as? Date
        dto.deviceName = record["deviceName"] as? String
        for key in record.allKeys() where !FamilyRecordDTO.knownKeys.contains(key) {
            // 認不得型別的欄位不進 DTO；伺服器上的原值照樣保留（條件寫入只覆寫傳進來的 key）。
            if let value = FamilyFieldValue(recordValue: record[key]) {
                dto.ext[key] = value
            }
        }
        dto.writeToken = writeToken
        return dto
    }

    static func memberDTO(from record: CKRecord, writeToken: String? = nil) -> MemberRecordDTO {
        var dto = MemberRecordDTO(recordName: record.recordID.recordName)
        dto.creatorUserRecordName = record.creatorUserRecordID?.recordName
        dto.modificationDate = record.modificationDate
        dto.recordChangeTag = record.recordChangeTag
        dto.familyCode = record["familyCode"] as? String
        dto.memberId = record["memberId"] as? String
        dto.state = record["state"] as? String
        dto.dataJSON = record["dataJSON"] as? Data
        dto.contentHash = record["contentHash"] as? String
        dto.starEventsJSON = record["starEventsJSON"] as? Data
        dto.discardedJSON = record["discardedJSON"] as? Data
        dto.activation = record["activation"] as? Data
        dto.epoch = record["epoch"] as? String
        dto.baseCanonicalAt = record["baseCanonicalAt"] as? Date
        dto.label = record["label"] as? String
        dto.appVersion = record["appVersion"] as? String
        dto.schemaV = (record["schemaV"] as? NSNumber)?.int64Value
        dto.updatedAt = record["updatedAt"] as? Date
        dto.writeToken = writeToken
        return dto
    }

    /// nil 的欄位不寫（＝不覆寫伺服器上的值）。
    static func memberFields(from dto: MemberRecordDTO) -> [String: FamilyFieldValue] {
        var fields: [String: FamilyFieldValue] = [:]
        if let value = dto.familyCode { fields["familyCode"] = .string(value) }
        if let value = dto.memberId { fields["memberId"] = .string(value) }
        if let value = dto.state { fields["state"] = .string(value) }
        if let value = dto.dataJSON { fields["dataJSON"] = .data(value) }
        if let value = dto.contentHash { fields["contentHash"] = .string(value) }
        if let value = dto.starEventsJSON { fields["starEventsJSON"] = .data(value) }
        if let value = dto.discardedJSON { fields["discardedJSON"] = .data(value) }
        if let value = dto.activation { fields["activation"] = .data(value) }
        if let value = dto.epoch { fields["epoch"] = .string(value) }
        if let value = dto.baseCanonicalAt { fields["baseCanonicalAt"] = .date(value) }
        if let value = dto.label { fields["label"] = .string(value) }
        if let value = dto.appVersion { fields["appVersion"] = .string(value) }
        if let value = dto.schemaV { fields["schemaV"] = .int64(value) }
        if let value = dto.updatedAt { fields["updatedAt"] = .date(value) }
        return fields
    }

    static func appConfigDTO(from record: CKRecord) -> AppConfigDTO {
        AppConfigDTO(
            memberSyncEnabled: ((record["memberSyncEnabled"] as? NSNumber)?.int64Value ?? 0) != 0,
            generation: (record["generation"] as? NSNumber)?.int64Value ?? 0,
            minBuild: (record["minBuild"] as? NSNumber)?.int64Value ?? 0,
            heldChildDeletionHours: (record["heldChildDeletionHours"] as? NSNumber)?.int64Value ?? 0,
            note: record["note"] as? String,
            updatedAt: record["updatedAt"] as? Date,
            creatorUserRecordName: record.creatorUserRecordID?.recordName,
            lastModifiedUserRecordName: record.lastModifiedUserRecordID?.recordName
        )
    }
}

// MARK: - FamilyFieldValue ↔ CKRecord 值

extension FamilyFieldValue {

    /// 1.16 的四個欄位就是用這些 NS 型別寫上去的（`code as NSString` 等），逐字保留。
    var recordValue: CKRecordValueProtocol {
        switch self {
        case .string(let value): return value as NSString
        case .data(let value): return value as NSData
        case .date(let value): return value as NSDate
        case .int64(let value): return value as NSNumber
        case .double(let value): return value as NSNumber
        }
    }

    /// 認得的五種型別；其他（CKAsset、Reference、List…）回 nil，欄位不進 DTO。
    init?(recordValue: Any?) {
        switch recordValue {
        case let value as String: self = .string(value)
        case let value as Data: self = .data(value)
        case let value as Date: self = .date(value)
        case let value as NSNumber:
            if CFNumberIsFloatType(value) {
                self = .double(value.doubleValue)
            } else {
                self = .int64(value.int64Value)
            }
        default: return nil
        }
    }
}
