import CloudKit
import Foundation
@testable import KidHabitTracker

/// 1.17 第 3 個 PR：gateway 測試用的假伺服器——記錄每個呼叫、可注入錯誤與衝突；
/// 完全不碰 CloudKit（模擬器沒有 iCloud 帳號，CKContainer init 會 trap）。
/// 只在測試 target，不進 App target。用 actor 讓測試在 Swift 6 嚴格併發下讀寫安全。
///
/// 必須模擬對的三個語意（不然測不到 PR3 真正的風險）：
/// 1. **欄位保留**：`saveFamilyRecord` 只把 `fields` 疊到既有欄位上，不覆蓋整份。
/// 2. **條件寫入**：`base.writeToken` 對不上目前的 changeTag → `serverRecordChanged`，
///    並在 `serverRecord` 帶回目前的伺服器版本（含新 token，可以直接重試）。
/// 3. **`__defaultOwner__`**：creator 原樣帶出去，讓 `AppleIDRelation.resolvedName` 被真的測到。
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
    func setMemberRecord(_ dto: MemberRecordDTO) { memberRecords[dto.recordName] = dto }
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
    }

    // MARK: - 查詢（測試斷言用）

    func fields(of name: String) -> [String: FamilyFieldValue] { records[name]?.fields ?? [:] }
    func exists(_ name: String) -> Bool { records[name] != nil }
    func callCount(_ method: String) -> Int { calls.filter { $0 == method }.count }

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
            guard base.writeToken == current.changeTag else {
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

    @discardableResult
    func saveMemberRecord(base: MemberRecordDTO?, dto: MemberRecordDTO) async throws -> MemberRecordDTO {
        try await begin("saveMemberRecord")
        var saved = dto
        saved.writeToken = UUID().uuidString
        saved.recordChangeTag = saved.writeToken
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
        // token＝目前的 change tag：條件寫入對不上就是別台寫過了。
        dto.writeToken = record.changeTag
        return dto
    }
}
