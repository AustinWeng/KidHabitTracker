import CloudKit
import Foundation
@testable import KidHabitTracker

/// 1.17 第 3 個 PR：gateway 測試用的假伺服器——記錄每個呼叫、可注入錯誤與衝突；
/// 完全不碰 CloudKit（模擬器沒有 iCloud 帳號，CKContainer init 會 trap）。
/// 只在測試 target，不進 App target。用 actor 讓測試在 Swift 6 嚴格併發下讀寫安全。
///
/// 必須模擬對的四個語意（不然測不到 PR3 真正的風險）：
/// 1. **欄位保留**：`saveFamilyRecord` 只把 `fields` 疊到既有欄位上，不覆蓋整份。
/// 2. **條件寫入**：`base.writeToken` 指向的版本不是目前的版本 → `serverRecordChanged`，
///    並在 `serverRecord` 帶回目前的伺服器版本（含新 token，可以直接重試）。
/// 3. **token 語意和正式實作一致**：每一次 fetch 都發一個**新的** token，而且**舊 token
///    不會因此失效**——正式 gateway 是這樣，Fake 若把 token 直接等同 changeTag，
///    「同一筆被再讀一次就寫不進去」這類退化在 Fake 上永遠測不到（上一輪的漏網原因）。
///    `invalidateIdentityCache` 則讓所有已發出的 token 失效（＝正式實作清空 CKRecord 快取）。
/// 4. **`__defaultOwner__`**：creator 原樣帶出去，讓 `AppleIDRelation.resolvedName` 被真的測到。
actor FakeFamilyCloudGateway: FamilyCloudGateway {

    // MARK: 伺服器狀態

    struct FakeRecord: Sendable, Equatable {
        var recordType: String = FamilyCloudRecordType.familySync
        var fields: [String: FamilyFieldValue] = [:]
        /// 可以設成 `CKCurrentUserDefaultName` 測 `__defaultOwner__` 解析。
        var creator: String?
        var lastModifier: String?
        var changeTag: String = UUID().uuidString
        var modificationDate: Date = Date()
    }

    private(set) var records: [String: FakeRecord] = [:]
    private(set) var appConfig: AppConfigDTO?
    private(set) var memberRecords: [String: MemberRecordDTO] = [:]

    /// 已經發出去的 writeToken → 發出當下那一版的 changeTag。
    /// 正式 gateway 的 `recordCache`（key＝token）在 Fake 這一側的對應物：
    /// 同一筆記錄讀幾次就有幾個 token，全部指向同一版，**彼此不會互相淘汰**。
    private var issuedTokens: [String: String] = [:]

    // MARK: 身分

    private(set) var me: String? = "_member_A"
    /// `currentUserRecordName` 先回 nil 幾次再回 `me`（測 fail-closed）。
    private var identityFailuresRemaining = 0

    // MARK: 注入的行為

    /// 每支方法固定要等多久——@MainActor 重入測試靠它。
    private var delay: Duration = .zero
    /// 每支方法下一次呼叫要丟的錯誤（一次性，丟完就清）。
    private var errorOnce: [String: FamilyCloudError] = [:]
    /// 每支方法每次都丟的錯誤。
    private var errorAlways: [String: FamilyCloudError] = [:]
    /// 下 N 次 `saveFamilyRecord` 回 serverRecordChanged，並把這些欄位當成
    /// 「別台剛寫上去的較新版本」。
    private var conflictsRemaining = 0
    private var conflictServerFields: [String: FamilyFieldValue] = [:]

    // MARK: 紀錄

    private(set) var calls: [String] = []
    private(set) var savedFields: [SavedWrite] = []
    private(set) var deletedNames: [String] = []
    private(set) var fetchedNames: [String] = []
    /// 每次 `saveFamilyRecord` 收到的 `base?.writeToken`——驗「有沒有沿用讀回來的那一筆」。
    private(set) var saveBaseTokens: [String?] = []
    private(set) var overwrittenNames: [String] = []
    /// 每一次 `saveMemberRecord` 收到的 dto（驗「剝旅行四欄」「idle 清空 dataJSON」用）。
    private(set) var memberSaves: [MemberRecordDTO] = []
    private(set) var privateMirrorZoneDeletions = 0
    private(set) var identityCacheInvalidations = 0

    struct SavedWrite: Sendable, Equatable {
        var name: String
        var fields: [String: FamilyFieldValue]
        var overwrite: Bool
    }

    // MARK: - 設定（actor 外部不能直接改屬性）

    func setRecord(_ name: String, _ record: FakeRecord) { records[name] = record }

    /// 直接放一筆 `family-<code>`（或 tombstone）。
    func seedFamilyRecord(
        name: String,
        fields: [String: FamilyFieldValue] = [:],
        creator: String? = "_creator_A",
        lastModifier: String? = nil
    ) {
        records[name] = FakeRecord(fields: fields, creator: creator, lastModifier: lastModifier ?? creator)
    }

    func setAppConfig(_ config: AppConfigDTO?) { appConfig = config }
    /// 沒給 `recordChangeTag` 就補一個——條件寫入（`base` 的版本比對）靠它。
    func setMemberRecord(_ dto: MemberRecordDTO) {
        var stored = dto
        if stored.recordChangeTag == nil { stored.recordChangeTag = UUID().uuidString }
        stored.writeToken = stored.recordChangeTag
        if stored.creatorUserRecordName == nil { stored.creatorUserRecordName = me }
        memberRecords[dto.recordName] = stored
    }
    func setMe(_ name: String?) { me = name }
    func setIdentityFailures(_ count: Int) { identityFailuresRemaining = count }
    func setDelay(_ duration: Duration) { delay = duration }
    func setErrorOnce(_ method: String, _ error: FamilyCloudError) { errorOnce[method] = error }
    func setErrorAlways(_ method: String, _ error: FamilyCloudError) { errorAlways[method] = error }

    /// 下 `count` 次條件寫入回 serverRecordChanged（帶較新的伺服器版本）。
    func setConflicts(_ count: Int, serverFields: [String: FamilyFieldValue] = [:]) {
        conflictsRemaining = count
        conflictServerFields = serverFields
    }

    /// 便利設定：寫入一律被拒（成員寫回被拒的預設形狀是 `.permissionFailure`）。
    func rejectWrites(with code: CKError.Code, wrappedInPartialFailure: Bool = false) {
        let error = FamilyCloudError(
            code: wrappedInPartialFailure ? .partialFailure : code,
            effectiveCode: code,
            message: "Fake write rejected (\(code.rawValue))."
        )
        errorAlways["saveFamilyRecord"] = error
        errorAlways["saveOverwritingFamilyRecord"] = error
        errorAlways["saveMemberRecord"] = error
    }

    /// 便利設定：這一筆記錄不存在。
    func makeMissing(_ name: String) { records.removeValue(forKey: name) }

    /// 便利設定：網路錯誤（message 可自訂以驗設定頁的文案）。
    func goOffline(message: String = "The Internet connection appears to be offline.") {
        let error = FamilyCloudError(code: .networkUnavailable, message: message)
        for method in ["fetchFamilyRecord", "saveFamilyRecord", "saveOverwritingFamilyRecord",
                       "deleteRecord", "fetchAppConfig", "fetchMemberRecords",
                       "queryMemberRecords", "saveMemberRecord", "deletePrivateMirrorZone"] {
            errorAlways[method] = error
        }
    }

    func reset() {
        calls.removeAll()
        savedFields.removeAll()
        deletedNames.removeAll()
        fetchedNames.removeAll()
        saveBaseTokens.removeAll()
        overwrittenNames.removeAll()
        memberSaves.removeAll()
    }

    // MARK: - 查詢（測試斷言用）

    func fields(of name: String) -> [String: FamilyFieldValue] { records[name]?.fields ?? [:] }
    func exists(_ name: String) -> Bool { records[name] != nil }
    func callCount(_ method: String) -> Int { calls.filter { $0 == method }.count }
    /// 這個 token 是哪一版發出來的（nil＝從沒發過或已失效）。
    /// 測試要斷言「條件寫入帶的是這一輪讀回來的那一版」時比對它，
    /// 不要拿 token 字串本身去比——token 每次 fetch 都不一樣，正式實作也是。
    func changeTag(forToken token: String?) -> String? { token.flatMap { issuedTokens[$0] } }

    // MARK: - FamilyCloudGateway

    func currentUserRecordName() async -> String? {
        await note("currentUserRecordName")
        if identityFailuresRemaining > 0 {
            identityFailuresRemaining -= 1
            return nil
        }
        return me
    }

    func invalidateIdentityCache() async {
        await note("invalidateIdentityCache")
        identityCacheInvalidations += 1
        // 正式實作在這裡把整份 CKRecord 快取丟掉，已經發出去的 token 全部找不到原件。
        issuedTokens.removeAll()
    }

    func fetchFamilyRecord(name: String) async throws -> FamilyRecordDTO {
        try await begin("fetchFamilyRecord")
        fetchedNames.append(name)
        guard let record = records[name] else {
            throw FamilyCloudError(code: .unknownItem, message: "Record not found: \(name)")
        }
        return dto(name: name, record: record)
    }

    @discardableResult
    func saveFamilyRecord(
        base: FamilyRecordDTO?,
        name: String,
        fields: [String: FamilyFieldValue]
    ) async throws -> FamilyRecordDTO {
        try await begin("saveFamilyRecord")
        savedFields.append(SavedWrite(name: name, fields: fields, overwrite: false))
        saveBaseTokens.append(base?.writeToken)

        if conflictsRemaining > 0 {
            conflictsRemaining -= 1
            var fresher = records[name] ?? FakeRecord(creator: me)
            fresher.fields.merge(conflictServerFields) { _, new in new }
            fresher.changeTag = UUID().uuidString
            fresher.modificationDate = Date()
            records[name] = fresher
            throw FamilyCloudError(
                code: .serverRecordChanged,
                serverRecord: dto(name: name, record: fresher),
                message: "Fake conflict on \(name)."
            )
        }

        if let base {
            guard let current = records[name] else {
                throw FamilyCloudError(code: .unknownItem, message: "Record not found: \(name)")
            }
            // token 指向的版本＝目前版本才放行。token 沒發過／已失效（換 Apple ID）也走
            // 這裡，並且一樣把目前的伺服器版本回帶——正式實作在 cache miss 時會重讀伺服器
            // 得到同樣形狀的可重試錯誤。
            guard changeTag(forToken: base.writeToken) == current.changeTag else {
                throw FamilyCloudError(
                    code: .serverRecordChanged,
                    serverRecord: dto(name: name, record: current),
                    message: "Fake stale change tag on \(name)."
                )
            }
        } else if let current = records[name] {
            // 條件寫入以「新建」送出，但伺服器上已經有了：CloudKit 回 serverRecordChanged。
            throw FamilyCloudError(
                code: .serverRecordChanged,
                serverRecord: dto(name: name, record: current),
                message: "Fake record already exists: \(name)."
            )
        }

        var record = records[name] ?? FakeRecord(creator: me)
        // **只疊加傳進來的 key**：伺服器上這一版不認得的欄位不動（§2.2）。
        record.fields.merge(fields) { _, new in new }
        record.lastModifier = me
        record.changeTag = UUID().uuidString
        record.modificationDate = Date()
        records[name] = record
        return dto(name: name, record: record)
    }

    func saveOverwritingFamilyRecord(name: String, fields: [String: FamilyFieldValue]) async throws {
        try await begin("saveOverwritingFamilyRecord")
        savedFields.append(SavedWrite(name: name, fields: fields, overwrite: true))
        overwrittenNames.append(name)
        // 強制覆寫：不看 change tag，衝突也照寫（1.16 saveOverwriting 的語意）。
        var record = records[name] ?? FakeRecord(creator: me)
        record.fields.merge(fields) { _, new in new }
        record.lastModifier = me
        record.changeTag = UUID().uuidString
        record.modificationDate = Date()
        records[name] = record
    }

    func deleteRecord(name: String) async throws {
        try await begin("deleteRecord")
        deletedNames.append(name)
        if memberRecords.removeValue(forKey: name) != nil { return }
        guard records.removeValue(forKey: name) != nil else {
            throw FamilyCloudError(code: .unknownItem, message: "Record not found: \(name)")
        }
    }

    func fetchAppConfig(name: String) async throws -> AppConfigDTO {
        try await begin("fetchAppConfig")
        guard let appConfig else {
            throw FamilyCloudError(code: .unknownItem, message: "Record not found: \(name)")
        }
        return appConfig
    }

    func fetchMemberRecords(names: [String]) async throws -> [MemberRecordFetch] {
        try await begin("fetchMemberRecords")
        return names.map { name in
            if let dto = memberRecords[name] { return .found(dto) }
            return .missing(recordName: name)
        }
    }

    func queryMemberRecords(familyCode: String, limit: Int) async throws -> [MemberRecordDTO] {
        try await begin("queryMemberRecords")
        return memberRecords.values
            .filter { $0.familyCode == familyCode }
            .sorted { $0.recordName < $1.recordName }
            .prefix(limit)
            .map { $0 }
    }

    /// 必須模擬對的三件事（不然 PR5 真正的風險測不到）：
    /// 1. **`_creator`＝Write**：記錄是別的 Apple ID 建的就回 `permissionFailure`
    ///    （階段 0 S7 實測：搶名做得到，搶完別人就寫不進去）；
    /// 2. **條件寫入**：`base` 指向的版本不是目前版本 → `serverRecordChanged`；
    ///    `base` 是 nil（以新建送出）但記錄已存在也是；
    /// 3. **欄位語意**：nil 的欄位不覆寫伺服器上的值，`clearedFields` 列出的 key 真的清成 nil。
    @discardableResult
    func saveMemberRecord(base: MemberRecordDTO?, dto: MemberRecordDTO) async throws -> MemberRecordDTO {
        try await begin("saveMemberRecord")
        memberSaves.append(dto)
        let existing = memberRecords[dto.recordName]
        if let creator = existing?.creatorUserRecordName, creator != me {
            throw FamilyCloudError(code: .permissionFailure,
                                   message: "Fake: only the record creator may write \(dto.recordName).")
        }
        if let base {
            guard let existing, existing.recordChangeTag == base.recordChangeTag else {
                throw FamilyCloudError(code: .serverRecordChanged,
                                       message: "Fake stale member record: \(dto.recordName).")
            }
        } else if existing != nil {
            throw FamilyCloudError(code: .serverRecordChanged,
                                   message: "Fake member record already exists: \(dto.recordName).")
        }

        var saved = existing ?? MemberRecordDTO(recordName: dto.recordName)
        saved.creatorUserRecordName = existing?.creatorUserRecordName ?? me
        if let value = dto.familyCode { saved.familyCode = value }
        if let value = dto.memberId { saved.memberId = value }
        if let value = dto.state { saved.state = value }
        if let value = dto.dataJSON { saved.dataJSON = value }
        if let value = dto.contentHash { saved.contentHash = value }
        if let value = dto.starEventsJSON { saved.starEventsJSON = value }
        if let value = dto.discardedJSON { saved.discardedJSON = value }
        if let value = dto.activation { saved.activation = value }
        if let value = dto.epoch { saved.epoch = value }
        if let value = dto.baseCanonicalAt { saved.baseCanonicalAt = value }
        if let value = dto.label { saved.label = value }
        if let value = dto.appVersion { saved.appVersion = value }
        if let value = dto.schemaV { saved.schemaV = value }
        if let value = dto.updatedAt { saved.updatedAt = value }
        for key in dto.clearedFields {
            switch key {
            case MemberRecordDTO.Field.dataJSON: saved.dataJSON = nil
            case MemberRecordDTO.Field.contentHash: saved.contentHash = nil
            case MemberRecordDTO.Field.starEventsJSON: saved.starEventsJSON = nil
            case MemberRecordDTO.Field.discardedJSON: saved.discardedJSON = nil
            default: break
            }
        }
        saved.clearedFields = []
        saved.recordChangeTag = UUID().uuidString
        saved.writeToken = saved.recordChangeTag
        saved.modificationDate = Date()
        memberRecords[dto.recordName] = saved
        return saved
    }

    func deletePrivateMirrorZone() async throws {
        try await begin("deletePrivateMirrorZone")
        privateMirrorZoneDeletions += 1
    }

    // MARK: - 內部

    /// 紀錄呼叫、套用延遲，不丟錯的版本（`currentUserRecordName` 與
    /// `invalidateIdentityCache` 的簽名沒有 throws）。
    private func note(_ method: String) async {
        calls.append(method)
        if delay > .zero { try? await Task.sleep(for: delay) }
    }

    private func begin(_ method: String) async throws {
        calls.append(method)
        if delay > .zero { try? await Task.sleep(for: delay) }
        if let error = errorOnce.removeValue(forKey: method) { throw error }
        if let error = errorAlways[method] { throw error }
    }

    private func dto(name: String, record: FakeRecord) -> FamilyRecordDTO {
        var dto = FamilyRecordDTO(recordName: name)
        dto.recordType = record.recordType
        dto.creatorUserRecordName = record.creator
        dto.lastModifiedUserRecordName = record.lastModifier
        dto.modificationDate = record.modificationDate
        dto.recordChangeTag = record.changeTag
        dto.familyCode = record.fields["familyCode"]?.stringValue
        dto.dataJSON = record.fields["dataJSON"]?.dataValue
        dto.updatedAt = record.fields["updatedAt"]?.dateValue
        dto.deviceName = record.fields["deviceName"]?.stringValue
        for (key, value) in record.fields where !FamilyRecordDTO.knownKeys.contains(key) {
            dto.ext[key] = value
        }
        // 每次都發新 token，並記下它指向哪一版——和正式 gateway 一樣（那邊是 UUID → CKRecord）。
        // 舊 token 照樣留著：同一筆被再讀一次，先前那一輪的條件寫入仍然寫得進去。
        let token = UUID().uuidString
        issuedTokens[token] = record.changeTag
        dto.writeToken = token
        return dto
    }
}
