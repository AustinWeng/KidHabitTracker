import CloudKit
import Foundation

// MARK: - 家庭同步：CloudKit gateway 的值型別（1.17 第 3 個 PR）
//
// SYNC_PR3_DESIGN.md §2.1。CKRecord 一律關在 CloudKitFamilyCloudGateway 裡，
// 呼叫端只看得到這裡的 DTO。風格沿用 1.16 的 TravelShareGateway。

/// 這個 App 用到的三個 public database record type。
enum FamilyCloudRecordType {
    /// `family-<code>` 與 `family-<code>-tombstone`（1.13 起沿用，不改）。
    static let familySync = "FamilySync"
    /// 1.17 §2.4，PR3 只定義型別與 gateway 簽名。
    static let familyMember = "FamilyMember"
    /// 1.17 §2.5 遠端開關。
    static let appConfig = "AppConfig"
}

/// CKRecord 欄位值的值型別投影。FamilySync／FamilyMember／AppConfig 目前只用到這五種。
/// 認不得型別的欄位不會出現在 DTO 裡，但**伺服器上的原值仍然會被保留**
/// （條件寫入沿用伺服器記錄物件，只覆寫傳進來的 key——SYNC_PR3_DESIGN.md §2.2）。
enum FamilyFieldValue: Sendable, Equatable {
    case string(String)
    case data(Data)
    case date(Date)
    case int64(Int64)
    case double(Double)

    var stringValue: String? { if case .string(let value) = self { return value } else { return nil } }
    var dataValue: Data? { if case .data(let value) = self { return value } else { return nil } }
    var dateValue: Date? { if case .date(let value) = self { return value } else { return nil } }
    var int64Value: Int64? { if case .int64(let value) = self { return value } else { return nil } }
    var doubleValue: Double? { if case .double(let value) = self { return value } else { return nil } }
}

/// gateway 層的錯誤。刻意**不**把 CKError 壓成語意化的 enum：
/// `CloudKitSyncService` 有 5 處依賴原始 `ckError.code`、7 處依賴拆掉 partialFailure 之後的
/// code，而且設定頁的「同步失敗：…」「刪除雲端資料失敗：…」直接吃 `error.localizedDescription`。
/// 壓扁任何一項就一定會改到 1.16 的行為。
///
/// `LocalizedError` 是刻意的：`localizedDescription` 直接回原始錯誤的原文，所有既有的
/// `catch { syncError = "…\(error.localizedDescription)" }` 不必改一個字，文案就和 1.16 一致。
struct FamilyCloudError: Error, Sendable, Equatable, LocalizedError {
    /// 原始 CKError 的 code。nil＝根本不是 CKError（URLError 之類）。
    var code: CKError.Code?
    /// 拆掉 partialFailure 之後的 code（＝ `CloudKitSyncService.effectiveCode` 的結果）。
    var effectiveCode: CKError.Code?
    /// serverRecordChanged 時伺服器上較新的那一版（＝ `ckError.serverRecord`），
    /// 已經進 gateway 的快取，`writeToken` 可以直接拿去重試條件寫入。
    var serverRecord: FamilyRecordDTO?
    /// **原始錯誤的 `localizedDescription` 原文**。
    var message: String

    var errorDescription: String? { message.isEmpty ? nil : message }

    /// CKError 專用（正式 gateway 用）。
    init(_ ckError: CKError, effectiveCode: CKError.Code, serverRecord: FamilyRecordDTO?) {
        self.code = ckError.code
        self.effectiveCode = effectiveCode
        self.serverRecord = serverRecord
        self.message = ckError.localizedDescription
    }

    /// 不是 CKError（URLError、解碼錯誤…）：兩個 code 都是 nil，文案照樣保留。
    init(other error: Error) {
        self.code = nil
        self.effectiveCode = nil
        self.serverRecord = nil
        self.message = error.localizedDescription
    }

    /// 測試與 gateway 內部自產的錯誤用。`effectiveCode` 省略時等於 `code`。
    init(code: CKError.Code?, effectiveCode: CKError.Code? = nil, serverRecord: FamilyRecordDTO? = nil, message: String = "") {
        self.code = code
        self.effectiveCode = effectiveCode ?? code
        self.serverRecord = serverRecord
        self.message = message
    }
}

/// `family-<code>` 與 `family-<code>-tombstone` 的值型別投影。
struct FamilyRecordDTO: Sendable, Equatable {
    var recordName: String
    var recordType: String = FamilyCloudRecordType.familySync

    // 伺服器填的身分欄位，**未解析**：`__defaultOwner__` 保持原樣，
    // 由呼叫端用 AppleIDRelation.resolvedName 處理（FamilyMembership.swift:103）。
    var creatorUserRecordName: String?
    var lastModifiedUserRecordName: String?
    var creationDate: Date?
    var modificationDate: Date?
    /// 這一版的 change tag（診斷用）。
    var recordChangeTag: String?

    // 1.13／1.16 認得的四個欄位。
    var familyCode: String?
    var dataJSON: Data?
    var updatedAt: Date?
    var deviceName: String?

    /// 1.17 擴充欄位的原始值（key＝欄位名，見規格 §2.3）。解碼交給 FamilyRecordExtras。
    var ext: [String: FamilyFieldValue] = [:]

    /// 條件寫入用的握把：gateway 內部靠它找回「剛才從伺服器讀回來的那一個 CKRecord」。
    /// 呼叫端只負責原封不動傳回去，不解讀內容。
    var writeToken: String?

    /// 1.16 只認得這四個 key；其餘一律進 `ext`（並且永遠不會被這一版覆寫）。
    static let knownKeys: Set<String> = ["familyCode", "dataJSON", "updatedAt", "deviceName"]
}

/// FamilyMember 記錄（規格 §2.4）。PR3 只定義型別與 gateway 簽名，接線在 PR5／PR6a。
struct MemberRecordDTO: Sendable, Equatable {
    var recordName: String
    var creatorUserRecordName: String?
    var modificationDate: Date?
    var recordChangeTag: String?

    var familyCode: String?
    var memberId: String?
    /// active / idle / left
    var state: String?
    var dataJSON: Data?
    var contentHash: String?
    var starEventsJSON: Data?
    var discardedJSON: Data?
    var activation: Data?
    var epoch: String?
    var baseCanonicalAt: Date?
    var label: String?
    var appVersion: String?
    var schemaV: Int64?
    var updatedAt: Date?

    var writeToken: String?

    /// 1.17 §2.4 的 `idle`／`left` 縮減：這些 key 要在伺服器上**真的清成 nil**。
    ///
    /// `memberFields(from:)` 刻意不寫 nil 欄位（＝不覆寫伺服器上的值，同 §2.7 的保留規則），
    /// 所以「把 `dataJSON` 設成 nil」只能靠這一份明確的清單。沒有它，離開家庭時那 200–300 KB
    /// 的家庭資料（小孩姓名、生日、成長紀錄）會以明文留在公開庫（F14）。
    var clearedFields: Set<String> = []

    /// `clearedFields` 用的欄位名（唯一正本）。
    enum Field {
        static let dataJSON = "dataJSON"
        static let contentHash = "contentHash"
        static let starEventsJSON = "starEventsJSON"
        static let discardedJSON = "discardedJSON"
        /// PR7 驗收必修 3：成員把暱稱清空時，伺服器上的舊暱稱要真的清掉——否則 `unchanged`
        /// 每一輪都看到「nil ≠ 記錄上的舊暱稱」而重寫一次（nil 欄位本來就不覆寫伺服器上的值）。
        static let label = "label"
    }
}

/// 批次讀成員記錄的逐筆結果（規格 §3.2 步驟 3a 的 partialFailure 要逐筆處理）。
enum MemberRecordFetch: Sendable, Equatable {
    case found(MemberRecordDTO)
    /// unknownItem：成員離開或換了 Apple ID。
    case missing(recordName: String)
    case failed(recordName: String, FamilyCloudError)
}

/// AppConfig（規格 §2.5）。驗證所需的身分欄位一起帶出來。
/// `Codable`：`AppConfigCache` 要把它原樣存進 UserDefaults（§2.6）。
struct AppConfigDTO: Codable, Sendable, Equatable {
    var memberSyncEnabled: Bool = false
    var generation: Int64 = 0
    var minBuild: Int64 = 0
    /// §5.4 的延遲時數。**nil＝記錄上沒有這個欄位**，有效值退回預設 24（`AppConfigSwitch.heldChildDeletionHours`）；
    /// 明確設 0 才是立即發布。欄位缺席和明確設 0 在型別上分得開（6b 設計 §6.1、P5）。
    var heldChildDeletionHours: Int64?
    var note: String?
    var updatedAt: Date?

    /// **未解析**的建立者／最後修改者（`__defaultOwner__` 保持原樣）。
    var creatorUserRecordName: String?
    var lastModifiedUserRecordName: String?
}
