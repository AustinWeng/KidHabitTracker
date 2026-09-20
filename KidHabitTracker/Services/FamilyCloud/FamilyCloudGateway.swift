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

    /// 條件寫入自己的成員記錄；語意同 `saveFamilyRecord`，外加
    /// `dto.clearedFields` 列出的 key 會在伺服器上真的被清成 nil（§2.4 的 idle／left 縮減）。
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
    ///
    /// **key 是 token，不是 recordName。** 同一筆 `family-<code>` 在一輪同步進行中很容易
    /// 被別的流程再讀一次（`creatorRelation(code:)` 來自設定頁與旅遊分享，剛好對上
    /// `performSync` 在 `pinCreator` 的懸掛點），用 recordName 當 key 的話後來那次 fetch
    /// 會把進行中那一輪的 token 淘汰掉，條件寫入就再也找不到原件——1.16 本來會寫入成功。
    private var recordCache: [String: CachedRecord] = [:]
    /// `recordCache` 的發放順序；超過 `recordCacheLimit` 就淘汰最舊的。
    /// CKRecord 身上帶著 dataJSON，不設上限會隨著 App 執行時間一直長大。
    /// 一輪同步只會用到個位數個 token，這個上限不會淘汰到進行中的那一輪；
    /// 真的被淘汰也只是退回下面的「重讀伺服器再重試」，不會靜默重建。
    private var cachedTokens: [String] = []
    private static let recordCacheLimit = 32
    /// 只快取成功拿到的非 nil 值；未登入與失敗都不進快取（否則離線一次就永遠 nil）。
    private var cachedUserRecordName: String?

    private struct CachedRecord {
        var name: String
        var record: CKRecord
    }

    #if DEBUG
    /// 測試接縫。沒有 iCloud 帳號的模擬器上碰 `CKContainer` 會 trap-assert，
    /// 所以「正式實作的 token 快取與條件寫入」只能靠這道縫驗（Fake gateway 驗不到，
    /// 它根本沒有 CKRecord 快取）。Release 執行檔裡連這個屬性與分支都不存在。
    private let databaseOverride: FamilyCloudDatabaseOverride?

    init(databaseOverride: FamilyCloudDatabaseOverride? = nil) {
        self.databaseOverride = databaseOverride
    }
    #else
    init() {}
    #endif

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
        cachedTokens.removeAll()
    }

    // MARK: FamilySync

    func fetchFamilyRecord(name: String) async throws -> FamilyRecordDTO {
        do {
            let record = try await fetchRecord(id: CKRecord.ID(recordName: name))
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
            // 快取 miss 的真實觸發窗口是換 Apple ID（`invalidateIdentityCache` 會整份清空）。
            // **絕對不要用 DTO 重建一筆再存**：重建等於把伺服器上這一版不認得的欄位全部
            // 清掉，而且沒有測試抓得到。改成重讀伺服器那一版、包成可以重試的
            // serverRecordChanged 丟回去，讓 performSync 既有的重試迴圈用新的 base 再寫一次
            // （結果＝1.16：這一輪本來就會寫入成功）。
            guard let cached = cachedRecord(token: base.writeToken, name: name) else {
                throw await baseNotCachedError(name: name)
            }
            record = cached
        } else {
            record = CKRecord(recordType: FamilyCloudRecordType.familySync, recordID: CKRecord.ID(recordName: name))
        }
        apply(fields, to: record)
        do {
            let saved = try await saveRecord(record)   // default policy: fails on stale change tag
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
            _ = try await saveRecord(record)
        } catch let ckError as CKError where ckError.code == .serverRecordChanged {
            guard let server = ckError.serverRecord else { throw cloudError(ckError) }
            for key in record.allKeys() {
                server[key] = record[key]
            }
            do {
                _ = try await saveRecord(server)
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
            purgeCache(name: name)
        } catch {
            throw cloudError(error)
        }
    }

    // MARK: AppConfig

    func fetchAppConfig(name: String) async throws -> AppConfigDTO {
        do {
            let record = try await fetchRecord(id: CKRecord.ID(recordName: name))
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
            // 成員記錄在 PR3 還沒有呼叫端。快取 miss 同樣**不重建**，丟可以讓呼叫端
            // 重讀重試的 serverRecordChanged（FamilySync 那一支已經直接把伺服器版本
            // 回帶；成員記錄的重試迴圈要等 PR5 接線時一起定）。
            guard let cached = cachedRecord(token: base.writeToken, name: base.recordName) else {
                throw FamilyCloudError(
                    code: .serverRecordChanged,
                    message: Self.baseNotCachedMessage
                )
            }
            record = cached
        } else {
            record = CKRecord(
                recordType: FamilyCloudRecordType.familyMember,
                recordID: CKRecord.ID(recordName: dto.recordName)
            )
        }
        apply(Self.memberFields(from: dto), to: record)
        // `idle`／`left` 的縮減：明確列出來的 key 要真的清成 nil（§2.4、F14）。
        for key in dto.clearedFields { record[key] = nil }
        do {
            let saved = try await saveRecord(record)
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

    /// 單筆讀寫的唯一入口。`#if DEBUG` 的接縫讓測試在沒有 iCloud 帳號的模擬器上驗得到
    /// 正式實作的 token 邏輯；production 走的還是原本那一行 `publicDB`。
    private func fetchRecord(id: CKRecord.ID) async throws -> CKRecord {
        #if DEBUG
        if let databaseOverride { return try await databaseOverride.record(for: id) }
        #endif
        return try await publicDB.record(for: id)
    }

    @discardableResult
    private func saveRecord(_ record: CKRecord) async throws -> CKRecord {
        #if DEBUG
        if let databaseOverride { return try await databaseOverride.save(record) }
        #endif
        return try await publicDB.save(record)
    }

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

    static let baseNotCachedMessage =
        "The server copy this device read is no longer cached for a conditional save."

    /// 條件寫入要用的伺服器原件不在快取裡（換 Apple ID 清空、或快取淘汰）。
    /// 重讀一次伺服器，把讀回來的 DTO 放進 `serverRecord` 再丟 serverRecordChanged——
    /// 呼叫端（`performSync` 的重試迴圈）會拿新的 base 重寫，行為回到 1.16。
    /// 重讀本身也失敗時就回報重讀的錯誤：1.16 在同一個情境下條件寫入也會拿到同一類錯誤
    /// （離線＝networkUnavailable、記錄已被刪＝unknownItem），由呼叫端的一般錯誤處理接。
    private func baseNotCachedError(name: String) async -> FamilyCloudError {
        do {
            let record = try await fetchRecord(id: CKRecord.ID(recordName: name))
            return FamilyCloudError(
                code: .serverRecordChanged,
                serverRecord: cacheFamilyRecord(record),
                message: Self.baseNotCachedMessage
            )
        } catch {
            return cloudError(error)
        }
    }

    private func cacheFamilyRecord(_ record: CKRecord) -> FamilyRecordDTO {
        Self.familyDTO(from: record, writeToken: cache(record))
    }

    private func cacheMemberRecord(_ record: CKRecord) -> MemberRecordDTO {
        Self.memberDTO(from: record, writeToken: cache(record))
    }

    /// 存進快取並發一個**新的** token。舊 token 不會被覆蓋——同一筆記錄被再讀一次時
    /// 淘汰掉進行中那一輪的 token，正是這裡修掉的退化。
    private func cache(_ record: CKRecord) -> String {
        let token = UUID().uuidString
        recordCache[token] = CachedRecord(name: record.recordID.recordName, record: record)
        cachedTokens.append(token)
        while cachedTokens.count > Self.recordCacheLimit {
            let oldest = cachedTokens.removeFirst()
            recordCache.removeValue(forKey: oldest)
        }
        return token
    }

    /// token 對得上、而且就是這一筆記錄 → 回伺服器那一個 CKRecord 原件；否則 nil＝真的 miss。
    private func cachedRecord(token: String?, name: String) -> CKRecord? {
        guard let token, let cached = recordCache[token], cached.name == name else { return nil }
        return cached.record
    }

    /// 記錄被刪掉之後，它發出去的 token 全部失效。
    private func purgeCache(name: String) {
        let doomed = Set(recordCache.filter { $0.value.name == name }.map(\.key))
        guard !doomed.isEmpty else { return }
        for token in doomed { recordCache.removeValue(forKey: token) }
        cachedTokens.removeAll { doomed.contains($0) }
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

// MARK: - 測試接縫（DEBUG only）

#if DEBUG
/// `CloudKitFamilyCloudGateway` 的單筆讀寫接縫，只給測試用。
///
/// 為什麼需要它：沒有 iCloud 帳號的模擬器上 `CKContainer(identifier:)` 會 trap-assert，
/// 所以正式 gateway 的 CKRecord 快取、token 與條件寫入**完全沒辦法**用真的 CloudKit 驗；
/// 而 `FakeFamilyCloudGateway` 根本沒有 CKRecord 快取，驗不到這一層。
/// 「同一筆記錄讀兩次之後第一個 token 還能不能寫」這種退化只有這道縫抓得到。
///
/// 整個型別包在 `#if DEBUG`，Release 執行檔裡連分支都不存在。
protocol FamilyCloudDatabaseOverride: Sendable {
    func record(for id: CKRecord.ID) async throws -> CKRecord
    func save(_ record: CKRecord) async throws -> CKRecord
}
#endif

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
