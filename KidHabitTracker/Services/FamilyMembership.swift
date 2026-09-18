import Foundation
import CloudKit

// MARK: - 1.16 家庭刪除修正（FAMILY_DELETE_1.16_SPEC）
//
// 2026-09-19 事故：用家庭代碼加入的第二支手機按「刪除所有家庭資料」，寫進了
// family-<code>-tombstone，之後每台正式版裝置一看到標記就把自己清空。這個檔只放
// **純函式與值型別**（角色推定、刪除選項、標記 v2 的格式與驗證矩陣、刪除中斷的紀錄與
// 選項、加入錯誤對照、清除確認文案），CloudKit 與 UI 的接線在 CloudKitSyncService／
// SettingsView／ProfilePickerView（OnboardingView）／KidHabitTrackerApp；
// FamilyMembershipTests 逐格驗這裡的決策表。
//
//   角色（這台裝置）          設定頁主要按鈕               次要入口
//   ───────────────────────────────────────────────────────────────────
//   creator（建立家庭）       刪除整個家庭（輸入代碼）     只清除這台裝置
//   member（用代碼加入）      離開家庭並清除這台裝置       （沒有）
//   unknown（舊版、推不出）   離開家庭並清除這台裝置       刪除整個家庭（輸入代碼＋強烈警告）
//
// 「只清除這台／離開」一律走 DeviceLocalWipe（關 iCloud 同步 → 重新開啟後在開資料庫前
// 刪檔），不論 Apple ID 關係：私有庫鏡射是「同一個 Apple ID 的所有裝置」共用，就算這台
// 和建立者不同 Apple ID，在這次 process 裡刪資料也會傳到**這位家長自己的**其他裝置
// （例如用同一個 Apple ID 的孩子 iPad，日記只存在那裡）。

// MARK: - 角色

/// 這台裝置在目前家庭裡的角色，存在 UserDefaults `familyRole`。
/// 「建立者」指的是**建立家庭的那台裝置**，不是 Apple ID——同一個 Apple ID 的兩台
/// 裝置可能一台建立、一台加入（事故就是這樣）。
enum FamilyRole: String, Sendable, Equatable, CaseIterable {
    case creator
    case member
}

/// 設定頁實際採用的角色：舊版升上來沒有標記、也推不出來的是 unknown。
enum EffectiveFamilyRole: Sendable, Equatable {
    case creator
    case member
    case unknown
}

enum FamilyRoleStore {
    static let key = "familyRole"
    /// 兩條加入路徑都會設、設好自己的 PIN 後清掉（S2.1.1／B5）——舊版唯一留下的
    /// 「這台是加入的」本機痕跡。
    static let needsPINSetupAfterJoinKey = "needsPINSetupAfterJoin"

    static func stored(in defaults: UserDefaults = .standard) -> FamilyRole? {
        defaults.string(forKey: key).flatMap(FamilyRole.init(rawValue:))
    }

    static func set(_ role: FamilyRole, in defaults: UserDefaults = .standard) {
        defaults.set(role.rawValue, forKey: key)
    }

    /// 換家庭／刪除／離開／被遠端清除後呼叫：角色跟著家庭走，不跨家庭沿用。
    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}

// MARK: - Apple ID 關係

/// 這台裝置目前登入的 iCloud 帳號，和 `family-<code>` 資料記錄的建立者是不是同一個
/// Apple ID。公開庫權限是 _creator＝Write，所以只有建立者的 Apple ID 能改寫或刪除那筆
/// 記錄；同一個 Apple ID 的裝置也共用同一個私有庫鏡射。
enum AppleIDRelation: Sendable, Equatable {
    case sameAsCreator
    case differentFromCreator
    /// 拿不到（未登入、離線、記錄不存在、欄位缺）。
    case unknown

    /// `recordCreatorName`：`CKRecord.creatorUserRecordID?.recordName`。自己建立的記錄
    /// CloudKit 回 `CKCurrentUserDefaultName`（"__defaultOwner__"），不是真正的名稱。
    /// `currentUserName`：`CKContainer.userRecordID()` 的 recordName。
    static func classify(recordCreatorName: String?, currentUserName: String?) -> AppleIDRelation {
        guard let creator = recordCreatorName, !creator.isEmpty else { return .unknown }
        if creator == CKCurrentUserDefaultName { return .sameAsCreator }
        guard let me = currentUserName, !me.isEmpty else { return .unknown }
        return creator == me ? .sameAsCreator : .differentFromCreator
    }
}

// MARK: - 角色推定（R1）

enum FamilyRolePolicy {

    struct Resolution: Equatable {
        let role: EffectiveFamilyRole
        /// 非 nil＝推得出來、寫回 UserDefaults（之後不用再推）。
        let roleToPersist: FamilyRole?
    }

    /// 舊版升上來沒有標記的裝置怎麼推：只採「確定不是建立者」的證據，推不出就 unknown。
    ///   1. 有標記 → 照標記。
    ///   2. `needsPINSetupAfterJoin` 還在 → 這台走過加入流程、還沒設 PIN → member（寫回）。
    ///   3. 雲端資料記錄的建立者是別的 Apple ID → 目前登入的帳號刪不了這個家庭 → member，
    ///      但**只在這次畫面有效、不寫回**：Apple ID 會變（登出換帳號），寫回後切回原本的
    ///      帳號就永遠失去刪除入口。
    ///   4. 其他（含同 Apple ID）→ unknown。同 Apple ID 分不出哪台建立，事故正是這種。
    /// 刻意不採用的弱痕跡（Family.createdAt 與記錄 creationDate 比先後等）見 spec §R1。
    static func resolve(
        stored: FamilyRole?,
        hasPendingJoinPINSetup: Bool,
        creatorRelation: AppleIDRelation?
    ) -> Resolution {
        if let stored {
            return Resolution(role: stored == .creator ? .creator : .member, roleToPersist: nil)
        }
        if hasPendingJoinPINSetup {
            return Resolution(role: .member, roleToPersist: .member)
        }
        if creatorRelation == .differentFromCreator {
            return Resolution(role: .member, roleToPersist: nil)
        }
        return Resolution(role: .unknown, roleToPersist: nil)
    }
}

// MARK: - 刪除選項（R1／R2）

enum FamilyDeletionAction: String, Sendable, Equatable {
    /// 雲端家庭資料＋所有裝置（標記 v2 → 刪資料記錄 → 私有 zone → 旅行 owner zone → 本機）。
    case deleteWholeFamily
    /// creator 專用：只清這台，家庭與其他裝置照常。
    case clearThisDevice
    /// member／unknown：離開家庭並清除這台裝置。
    case leaveAndClearThisDevice
}

struct FamilyDeletionOptions: Equatable, Sendable {
    let primary: FamilyDeletionAction
    let secondary: FamilyDeletionAction?

    static func forRole(_ role: EffectiveFamilyRole) -> FamilyDeletionOptions {
        switch role {
        case .creator:
            return FamilyDeletionOptions(primary: .deleteWholeFamily, secondary: .clearThisDevice)
        case .member:
            return FamilyDeletionOptions(primary: .leaveAndClearThisDevice, secondary: nil)
        case .unknown:
            // 舊版建立者仍要能依 App Store 5.1.1(v) 刪除全部資料：保留次要入口，
            // 但要輸入家庭代碼並看過強烈警告。
            return FamilyDeletionOptions(primary: .leaveAndClearThisDevice, secondary: .deleteWholeFamily)
        }
    }

    var actions: [FamilyDeletionAction] { [primary] + (secondary.map { [$0] } ?? []) }
    var allowsWholeFamilyDeletion: Bool { actions.contains(.deleteWholeFamily) }
}

enum FamilyDeletionPolicy {

    /// 「刪除整個家庭」的輸入確認：去空白、不分大小寫，必須和目前家庭代碼一字不差。
    static func confirmationCodeMatches(typed: String, familyCode: String) -> Bool {
        let expected = normalizedCode(familyCode)
        guard !expected.isEmpty else { return false }
        return normalizedCode(typed) == expected
    }

    static func normalizedCode(_ code: String) -> String {
        code.uppercased().filter { !$0.isWhitespace }
    }

    /// 刪除整個家庭時寫進標記的發出者；member 沒有這個動作（nil）。
    static func markerIssuer(for role: EffectiveFamilyRole) -> FamilyDeletionMarker.Issuer? {
        switch role {
        case .creator: return .creator
        case .unknown: return .unverified
        case .member: return nil
        }
    }

    /// 這台的 store 裡是不是混了**互不相干**的家庭：把「共用任何一個成員 id」的家庭
    /// 併成一組，超過一組就是。
    ///
    /// 同一個家庭在 store 裡出現多份是常態：同 Apple ID 的裝置用代碼加入時會新建一個
    /// Family 再合併快照（成員 id 沿用快照的），鏡射再把兩份帶到彼此的裝置。互不相干
    /// 的家庭則是例如：同 Apple ID 的裝置離開後自己建了新家庭、又重新打開 iCloud 同步，
    /// 把建立者的家庭匯進來。這時「刪除整個家庭」會把 store 裡所有 Family 刪掉並清掉
    /// 整個私有 zone，經鏡射連建立者的家庭一起刪——所以擋下。沒有成員的空家庭不算。
    static func hasUnrelatedFamilies(memberIDsPerFamily: [Set<UUID>]) -> Bool {
        var groups: [Set<UUID>] = []
        for ids in memberIDsPerFamily where !ids.isEmpty {
            var merged = ids
            groups.removeAll { group in
                guard !group.isDisjoint(with: merged) else { return false }
                merged.formUnion(group)
                return true
            }
            groups.append(merged)
        }
        return groups.count > 1
    }
}

// MARK: - 刪除標記 v2（R4）

/// 寫在 `family-<code>-tombstone` 既有 BYTES 欄位 `dataJSON` 的內容（不改 Production
/// schema）。1.13–1.16.0 (1) 寫的舊標記沒有 dataJSON。
/// 形如 `{"deviceId":"…","issuedAt":"2026-09-19T17:04:08Z","issuer":"creator","v":2}`。
struct FamilyDeletionMarker: Codable, Equatable, Sendable {

    enum Issuer: String, Codable, Sendable {
        /// 角色標記為 creator 的裝置。
        case creator
        /// 角色 unknown（舊版升上來）但使用者輸入代碼確認要刪整個家庭。
        case unverified
    }

    static let currentVersion = 2

    let v: Int
    /// 字串而非 Issuer：將來多一種 issuer，這版仍解得出來（當成非 creator）。
    let issuer: String
    let deviceId: String
    let issuedAt: Date

    init(issuer: Issuer, deviceId: String, issuedAt: Date = Date()) {
        self.v = Self.currentVersion
        self.issuer = issuer.rawValue
        self.deviceId = deviceId
        self.issuedAt = issuedAt
    }

    var isCreatorIssued: Bool {
        v >= Self.currentVersion && issuer == Issuer.creator.rawValue
    }

    func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        // 四個欄位都是 String／Int／Date，編碼不會失敗。
        return (try? encoder.encode(self)) ?? Data()
    }

    /// 舊版標記（沒有 dataJSON）、空資料、不是這個格式、v < 2 → nil。
    static func decode(_ data: Data?) -> FamilyDeletionMarker? {
        guard let data, !data.isEmpty else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let marker = try? decoder.decode(FamilyDeletionMarker.self, from: data),
              marker.v >= Self.currentVersion else { return nil }
        return marker
    }
}

// MARK: - 標記驗證（R5）

/// `family-<code>-tombstone` 查詢結果。
enum TombstoneLookup: Equatable, Sendable {
    case missing
    /// 網路／CloudKit 錯誤（不是 unknownItem）。
    case failed
    /// `marker` nil＝舊版標記（沒有 dataJSON）或看不懂的內容。
    case found(marker: FamilyDeletionMarker?)
}

/// `family-<code>` 資料記錄查詢結果（只在有標記時才查）。
enum FamilyRecordLookup: Equatable, Sendable {
    case missing
    case failed
    case found
}

/// 取代 1.13 的 `isRemotelyDeleted -> Bool`：帶原因，啟動／回前景／加入家庭／同步四處共用。
///
/// **只有資料記錄已經不在，才算家庭被刪除**（不論標記是哪一版）。R4 保證「刪除整個家庭」
/// 成功時一定刪掉資料記錄；標記在、資料記錄也在，只可能是刪除進行中、途中被打斷、或
/// 回滾失敗——這時採信標記會讓其他裝置自清，建立者卻重試不了（公開記錄變成孤兒）。
enum RemoteDeletionStatus: Equatable, Sendable {
    /// 沒有刪除標記。
    case none
    /// 查詢失敗（離線等）——沿用 fail-safe：當作未刪除，絕不因網路抖動清資料。
    case checkFailed
    /// v2 且 issuer=creator，資料記錄已經不在。
    case deletedByCreator
    /// 沒有可驗證的 creator 發出者（舊版標記或 unverified），但資料記錄已經不在——
    /// 只有建立者的 Apple ID 刪得掉它，所以視為家庭已刪除。
    case deletedLegacy
    /// 舊版標記、資料記錄還在 → 忽略（事故那筆就是這種）。
    case ignoredLegacy
    /// v2 標記、資料記錄還在 → 忽略（刪除進行中／被打斷／回滾失敗，建立者可以重試或撤回）。
    case ignoredUnverified

    var isDeleted: Bool {
        self == .deletedByCreator || self == .deletedLegacy
    }

    /// 決策矩陣（spec §R5 表格）。`familyRecord` nil＝沒查（沒有標記時不用查）。
    static func classify(tombstone: TombstoneLookup, familyRecord: FamilyRecordLookup?) -> RemoteDeletionStatus {
        switch tombstone {
        case .missing:
            return .none
        case .failed:
            return .checkFailed
        case .found(let marker):
            switch familyRecord {
            case .none, .failed?:
                return .checkFailed
            case .missing?:
                return marker?.isCreatorIssued == true ? .deletedByCreator : .deletedLegacy
            case .found?:
                return marker == nil ? .ignoredLegacy : .ignoredUnverified
            }
        }
    }

    /// 這台因家庭被刪除而清完本機後的提示。只有 v2 creator 標記才說是「建立家庭的家長」
    /// 刪的；舊版／unverified 標記可能是同 Apple ID 的其他裝置發出的，不把事情算到誰頭上。
    var wipeNotice: String {
        self == .deletedByCreator
            ? String(localized: "建立這個家庭的家長已刪除整個家庭，這台裝置上的家庭資料也一併清除了。")
            : String(localized: "這個家庭已被刪除，這台裝置上的家庭資料也一併清除了。")
    }
}

/// `remoteDeletionCheck` 的結果：狀態，加上標記是不是這台自己發出的（deviceId 相同）。
struct RemoteDeletionCheck: Equatable, Sendable {
    let status: RemoteDeletionStatus
    let issuedByThisDevice: Bool

    static let notDeleted = RemoteDeletionCheck(status: .none, issuedByThisDevice: false)
}

/// 冷啟動／回前景看到刪除狀態後，這台要怎麼做。
enum RemoteDeletionReaction: Equatable, Sendable {
    case none
    /// 清本機並提示。
    case wipe
    /// 這台是建立家庭的裝置，刪除卻不是這台發出的（例如同 Apple ID 的 1.13 成員、或
    /// unknown 角色的裝置走了次要入口）：不自動清，讓使用者選「保留並改用新代碼」或「清除」。
    case askCreator

    static func decide(status: RemoteDeletionStatus, storedRole: FamilyRole?, issuedByThisDevice: Bool) -> RemoteDeletionReaction {
        guard status.isDeleted else { return .none }
        if storedRole == .creator && !issuedByThisDevice { return .askCreator }
        return .wipe
    }
}

// MARK: - 刪除整個家庭：進行中紀錄與未完成時的選項（R7）

/// 「刪除整個家庭」開始時寫進 UserDefaults、完成（或撤回）時清掉。家庭代碼在一開始就先
/// 清掉（家庭同步與旅行引擎都比對代碼，會立刻停手），代碼與發出者記在這裡——App 在
/// 途中被殺或雲端刪除失敗，下次開設定頁時才接得回去：繼續刪除或撤回，不會變成孤兒記錄。
struct WholeFamilyDeletionJournal: Codable, Equatable, Sendable {
    static let key = "pendingWholeFamilyDeletion"

    let code: String
    let issuer: FamilyDeletionMarker.Issuer

    static func pending(in defaults: UserDefaults = .standard) -> WholeFamilyDeletionJournal? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WholeFamilyDeletionJournal.self, from: data)
    }

    func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}

/// 「刪除整個家庭」沒有做完時，雲端在哪個狀態、能給哪些選項。
enum WholeFamilyDeletionFailure: Equatable, Sendable {
    /// 公開庫的家庭沒有任何變動（還沒寫標記，或標記已確認撤回）。
    case cloudUnchanged
    /// 無法確認雲端狀態（寫標記或撤回時沒收到回應）。
    case cloudUncertain
    /// 公開庫的家庭已經刪除，後面的私有 zone／旅行 zone 沒清完。
    case familyAlreadyDeleted
    /// App 在刪除途中被關閉，這次開設定頁才看到進行中紀錄。
    case interrupted

    enum Option: Equatable, Sendable {
        /// 再跑一次完整的雲端刪除（每一步都可重複執行）。
        case retry
        /// 雲端家庭保留，只清這台（關同步、重新開啟後刪檔，不經鏡射）。
        case clearThisDeviceOnly
        /// 家庭已從雲端刪除：照常刪本機（經鏡射傳到同 Apple ID 的其他裝置也正確）。
        case deleteLocalNow
        /// 撤回刪除、家庭照常。
        case cancelDeletion
        /// 先不處理，保留進行中紀錄，下次開設定頁再問。
        case later
    }

    var options: [Option] {
        switch self {
        case .cloudUnchanged:
            return [.retry, .clearThisDeviceOnly, .cancelDeletion]
        case .cloudUncertain, .interrupted:
            return [.retry, .cancelDeletion, .later]
        case .familyAlreadyDeleted:
            return [.retry, .deleteLocalNow]
        }
    }

    /// 撤回前要不要先向雲端確認：只有「雲端沒有任何變動」可以直接撤回。
    var cancelNeedsCloudCheck: Bool { self != .cloudUnchanged }

    var title: String {
        switch self {
        case .cloudUnchanged: return String(localized: "雲端資料刪除失敗")
        case .cloudUncertain: return String(localized: "無法確認雲端資料是否已刪除")
        case .familyAlreadyDeleted: return String(localized: "還有部分雲端資料沒清完")
        case .interrupted: return String(localized: "上次的「刪除整個家庭」沒有完成")
        }
    }

    func message(detail: String) -> String {
        switch self {
        case .cloudUnchanged:
            return String(localized: "無法刪除雲端上的家庭資料（\(detail)），雲端上的家庭目前沒有任何變動。你可以重試、取消刪除，或只清除這台裝置：雲端上的家庭資料會保留、其他家人照常使用，而且清除後就無法再從這台刪除整個家庭。")
        case .cloudUncertain:
            return String(localized: "刪除雲端上的家庭資料時連線中斷（\(detail)），目前無法確認雲端的狀態。請連上網路後重試；如果不想刪除了，也可以取消刪除，App 會先確認雲端狀態再把家庭恢復原狀。")
        case .familyAlreadyDeleted:
            return String(localized: "雲端上的家庭已經刪除，其他家人的裝置也會自動清除；但還有部分雲端資料沒清完（\(detail)）。你可以重試，或先刪除這台裝置的資料，沒刪完的旅行照片會在之後自動再試。")
        case .interrupted:
            return String(localized: "點點任務在刪除整個家庭的途中被關閉了。你可以繼續刪除；如果不想刪除了，也可以取消刪除，App 會先確認雲端狀態再把家庭恢復原狀。")
        }
    }

    func buttonTitle(for option: Option) -> String {
        switch option {
        case .retry:
            return self == .interrupted ? String(localized: "繼續刪除") : String(localized: "重試")
        case .clearThisDeviceOnly: return String(localized: "只清除這台裝置")
        case .deleteLocalNow: return String(localized: "仍要刪除本機")
        case .cancelDeletion: return String(localized: "取消刪除")
        case .later: return String(localized: "稍後再說")
        }
    }
}

/// `cancelWholeFamilyDeletion` 的結果。
enum WholeFamilyDeletionCancelResult: Equatable, Sendable {
    /// 資料記錄還在（或從沒上傳過、也沒有標記）：這台留下的標記已撤回，家庭照常。
    case restored
    /// 資料記錄已刪、標記在：家庭已從雲端刪除，無法撤回。
    case alreadyDeleted
    /// 查不到雲端狀態（離線等）。
    case failed

    var message: String {
        switch self {
        case .restored: return String(localized: "已取消刪除，家庭照常使用。")
        case .alreadyDeleted: return String(localized: "雲端上的家庭已經刪除，無法取消。這台裝置上的家庭資料也會一併清除。")
        case .failed: return String(localized: "目前無法確認雲端狀態，請連上網路後再試一次。")
        }
    }
}

// MARK: - 加入家庭的錯誤訊息（R6）

/// OnboardingView（ProfilePickerView.swift）與 SettingsView 兩條加入路徑共用同一份
/// 錯誤分類與文案；以前 generic catch 一律顯示「找不到此家庭代碼」。
enum FamilyJoinFailure: Equatable, Sendable {
    case familyDeleted
    case notFound
    case connection
    case needsUpgrade
    case serviceNotReady
    case notSignedIn
    case unreadable

    static let allCases: [FamilyJoinFailure] = [
        .familyDeleted, .notFound, .connection, .needsUpgrade, .serviceNotReady, .notSignedIn, .unreadable,
    ]

    init(_ error: Error) {
        if let syncError = error as? FamilySyncError {
            switch syncError {
            case .familyDeleted: self = .familyDeleted
            case .needsUpgrade: self = .needsUpgrade
            case .invalidData: self = .unreadable
            }
            return
        }
        if error is DecodingError {
            self = .unreadable
            return
        }
        if let ckError = error as? CKError {
            self = Self.classify(ckError)
            return
        }
        // URLError 與其他未知錯誤：多半是連線問題，不能說成「找不到代碼」。
        self = .connection
    }

    private static func classify(_ ckError: CKError) -> FamilyJoinFailure {
        switch ckError.code {
        case .unknownItem:
            return .notFound
        case .serverRejectedRequest:
            return .serviceNotReady
        case .notAuthenticated:
            return .notSignedIn
        case .partialFailure:
            if let first = ckError.partialErrorsByItemID?.values.first as? CKError {
                return classify(first)
            }
            return .connection
        default:
            return .connection
        }
    }

    var message: String {
        switch self {
        case .familyDeleted:
            return String(localized: "這個家庭已被建立者刪除。可以建立新的家庭，或請家人提供新的家庭代碼。")
        case .notFound:
            return String(localized: "找不到此家庭代碼，請確認代碼是否正確")
        case .connection:
            return String(localized: "連線失敗，請稍後再試")
        case .needsUpgrade:
            return String(localized: "對方的資料由較新版本的點點任務建立，請先更新 App 再加入。")
        case .serviceNotReady:
            return String(localized: "雲端服務設定中，請稍後再試")
        case .notSignedIn:
            return String(localized: "這台裝置還沒登入 iCloud。請先到「設定」App 登入 iCloud，再回來加入家庭")
        case .unreadable:
            return String(localized: "這個家庭的雲端資料暫時無法讀取，請稍後再試。")
        }
    }
}

// MARK: - 只清這台裝置的確認文案（R2／R3）

/// PIN 驗證後、查完 Apple ID 關係，顯示對應說明再確認。做法一律是 DeviceLocalWipe
/// （關同步 → 重新開啟後刪檔）；Apple ID 關係只決定說明怎麼寫。
struct DeviceClearPlan: Equatable, Sendable, Identifiable {
    let action: FamilyDeletionAction
    let relation: AppleIDRelation

    var id: String { "\(action.rawValue)-\(relation)" }

    var title: String {
        action == .clearThisDevice
            ? String(localized: "只清除這台裝置？")
            : String(localized: "離開家庭並清除這台裝置？")
    }

    var confirmButtonTitle: String { String(localized: "關閉同步並清除") }

    /// 內文段落（以空行分隔顯示）。
    var paragraphs: [String] {
        if action == .clearThisDevice {
            return [
                String(localized: "為了不動到 iCloud 上的家庭資料、以及用同一個 Apple ID 登入的其他裝置，這台會先關閉 iCloud 同步，再清除這台裝置上的資料，完成後需要重新開啟 App。家庭會繼續存在，其他家長與孩子的裝置照常使用。"),
                String(localized: "清除後這台就不再是建立家庭的裝置，之後無法從這台刪除整個家庭。"),
            ]
        }
        switch relation {
        case .sameAsCreator:
            return [
                String(localized: "這台裝置和建立家庭的裝置使用同一個 Apple ID。為了不動到另一台裝置與 iCloud 上的家庭資料，這台會先關閉 iCloud 同步，再清除這台裝置上的資料，完成後需要重新開啟 App。其他家長與孩子的裝置都不受影響，之後可以再用家庭代碼加入。"),
            ]
        case .differentFromCreator:
            return [
                String(localized: "這台會先關閉 iCloud 同步，再清除這台裝置上的資料，完成後需要重新開啟 App。這樣用同一個 Apple ID 登入的其他裝置（例如孩子的 iPad）不會被一起清空，其他家長與孩子的裝置、以及家庭的雲端資料也都不受影響，之後可以再用家庭代碼加入。"),
                String(localized: "這個 Apple ID 在 iCloud 裡的本 App 資料會保留。如果用這個 Apple ID 的裝置都不再使用點點任務，可以到 iOS「設定」>［你的名字］> iCloud >「管理帳號儲存空間」> 點點任務刪除。"),
            ]
        case .unknown:
            return [
                String(localized: "目前無法確認這台裝置是否和建立家庭的裝置使用同一個 Apple ID。為了保險，這台會先關閉 iCloud 同步，再清除這台裝置上的資料，完成後需要重新開啟 App。其他家長與孩子的裝置、以及家庭的雲端資料都不受影響。"),
                String(localized: "這個 Apple ID 在 iCloud 裡的本 App 資料會保留。"),
            ]
        }
    }

    var message: String { paragraphs.joined(separator: "\n\n") }
}
