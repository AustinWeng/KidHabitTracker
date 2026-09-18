import Foundation
import CloudKit

// MARK: - 1.16 家庭刪除修正（FAMILY_DELETE_1.16_SPEC）
//
// 2026-09-19 事故：用家庭代碼加入的第二支手機按「刪除所有家庭資料」，寫進了
// family-<code>-tombstone，之後每台正式版裝置一看到標記就把自己清空。這個檔只放
// **純函式與值型別**（角色推定、刪除選項、標記 v2 的格式與驗證矩陣、加入錯誤對照、
// 清除確認文案），CloudKit 與 UI 的接線在 CloudKitSyncService／SettingsView／
// ProfilePickerView（OnboardingView）／KidHabitTrackerApp；FamilyMembershipTests
// 逐格驗這裡的決策表。
//
//   角色（這台裝置）          設定頁主要按鈕               次要入口
//   ───────────────────────────────────────────────────────────────────
//   creator（建立家庭）       刪除整個家庭（輸入代碼）     只清除這台裝置
//   member（用代碼加入）      離開家庭並清除這台裝置       （沒有）
//   unknown（舊版、推不出）   離開家庭並清除這台裝置       刪除整個家庭（輸入代碼＋強烈警告）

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
    /// 拿不到（未登入、離線、記錄不存在、欄位缺）——一律比照同 Apple ID 處理。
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
    ///   2. `needsPINSetupAfterJoin` 還在 → 這台走過加入流程、還沒設 PIN → member。
    ///   3. 雲端資料記錄的建立者是別的 Apple ID → 這台不可能是建立者 → member。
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
            return Resolution(role: .member, roleToPersist: .member)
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

/// 只清這台裝置的兩種做法（R3）。
enum DeviceClearMethod: Sendable, Equatable {
    /// 不同 Apple ID：私有庫是他自己的資料，照舊在這次 process 裡刪（鏡射會把刪除
    /// 匯出到**他自己的**私有庫）＋清他自己的私有 zone。
    case immediate
    /// 同 Apple ID 或無法確認：這次 process 不刪任何一列，只關 iCloud 同步並記旗標；
    /// 下次啟動在建立 ModelContainer 之前直接刪 store 檔（DeviceLocalWipe）。
    case afterRelaunch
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

    /// 拿不到 Apple ID 關係就當同 Apple ID（寧可多一次重新開啟，也不讓刪除經鏡射傳到別台）。
    static func clearMethod(for relation: AppleIDRelation) -> DeviceClearMethod {
        relation == .differentFromCreator ? .immediate : .afterRelaunch
    }

    /// 刪除整個家庭時寫進標記的發出者；member 沒有這個動作（nil）。
    static func markerIssuer(for role: EffectiveFamilyRole) -> FamilyDeletionMarker.Issuer? {
        switch role {
        case .creator: return .creator
        case .unknown: return .unverified
        case .member: return nil
        }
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
    /// `marker` nil＝舊版標記；`creatorName`＝標記記錄的 creatorUserRecordID.recordName。
    case found(marker: FamilyDeletionMarker?, creatorName: String?)
}

/// `family-<code>` 資料記錄查詢結果（只在有標記時才查）。
enum FamilyRecordLookup: Equatable, Sendable {
    case missing
    case failed
    case found(creatorName: String?)
}

/// 取代 1.13 的 `isRemotelyDeleted -> Bool`：帶原因，啟動／回前景／加入家庭／同步四處共用。
enum RemoteDeletionStatus: Equatable, Sendable {
    /// 沒有刪除標記。
    case none
    /// 查詢失敗（離線等）——沿用 fail-safe：當作未刪除，絕不因網路抖動清資料。
    case checkFailed
    /// v2 且 issuer=creator，而且資料記錄已不在，或資料記錄與標記出自同一個 Apple ID。
    case deletedByCreator
    /// 沒有可驗證的 creator 發出者（舊版標記或 unverified），但資料記錄已經不在——
    /// 只有建立者的 Apple ID 刪得掉它，所以視為家庭已刪除。
    case deletedLegacy
    /// 舊版標記、資料記錄還在 → 忽略（事故那筆就是這種）。
    case ignoredLegacy
    /// v2 標記但對不上建立者（issuer 不是 creator、或標記與資料記錄不同 Apple ID），
    /// 資料記錄還在 → 忽略。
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
        case .found(let marker, let tombstoneCreator):
            switch familyRecord {
            case .none, .failed?:
                return .checkFailed
            case .missing?:
                return marker?.isCreatorIssued == true ? .deletedByCreator : .deletedLegacy
            case .found(let recordCreator)?:
                guard let marker else { return .ignoredLegacy }
                if marker.isCreatorIssued,
                   let tombstoneCreator, !tombstoneCreator.isEmpty,
                   tombstoneCreator == recordCreator {
                    return .deletedByCreator
                }
                return .ignoredUnverified
            }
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

/// PIN 驗證後、查完 Apple ID 關係，才決定走哪一種清除並顯示對應說明。
struct DeviceClearPlan: Equatable, Sendable, Identifiable {
    let action: FamilyDeletionAction
    let relation: AppleIDRelation

    var id: String { "\(action.rawValue)-\(relation)" }
    var method: DeviceClearMethod { FamilyDeletionPolicy.clearMethod(for: relation) }

    var title: String {
        action == .clearThisDevice
            ? String(localized: "只清除這台裝置？")
            : String(localized: "離開家庭並清除這台裝置？")
    }

    var confirmButtonTitle: String {
        method == .immediate
            ? String(localized: "清除這台裝置")
            : String(localized: "關閉同步並清除")
    }

    var message: String {
        let isCreatorClear = action == .clearThisDevice
        let body: String
        switch (isCreatorClear, method, relation) {
        case (true, .immediate, _):
            body = String(localized: "這台裝置上的家庭資料（包含日記與旅行照片）會被清除，這個 Apple ID 在 iCloud 裡的本 App 資料也會一併刪除。家庭會繼續存在，其他家長與孩子的裝置照常使用。")
        case (true, .afterRelaunch, _):
            body = String(localized: "為了不動到 iCloud 上的家庭資料、以及用同一個 Apple ID 登入的其他裝置，這台會先關閉 iCloud 同步，再清除這台裝置上的資料，完成後需要重新開啟 App。家庭會繼續存在，其他家長與孩子的裝置照常使用。")
        case (false, .immediate, _):
            body = String(localized: "這台裝置上的家庭資料（包含日記與旅行照片）會被清除，這個 Apple ID 在 iCloud 裡的本 App 資料也會一併刪除。其他家長與孩子的裝置、以及家庭的雲端資料都不受影響，之後可以再用家庭代碼加入。")
        case (false, .afterRelaunch, .sameAsCreator):
            body = String(localized: "這台裝置和建立家庭的裝置使用同一個 Apple ID。為了不動到另一台裝置與 iCloud 上的家庭資料，這台會先關閉 iCloud 同步，再清除這台裝置上的資料，完成後需要重新開啟 App。其他家長與孩子的裝置都不受影響，之後可以再用家庭代碼加入。")
        case (false, .afterRelaunch, _):
            body = String(localized: "目前無法確認這台裝置是否和建立家庭的裝置使用同一個 Apple ID。為了保險，這台會先關閉 iCloud 同步，再清除這台裝置上的資料，完成後需要重新開啟 App。其他家長與孩子的裝置、以及家庭的雲端資料都不受影響。")
        }
        guard isCreatorClear else { return body }
        return body + "\n\n" + String(localized: "清除後這台就不再是建立家庭的裝置，之後無法從這台刪除整個家庭。")
    }
}
