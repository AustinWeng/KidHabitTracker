import CloudKit
import Foundation

// MARK: - 旅行回憶家庭共享：引擎狀態檔（1.16 PR2）
//
// Application Support/TravelShare/<familyCode>.json。一個家庭代碼一個檔：換代碼
// 就是換檔（舊檔留著也無害；resetState 會刪）。原子寫入（Data.write .atomic）。
//
// 內容：
//   role                  owner／participant／none
//   zoneID                zoneName＋ownerName（participant 端 ownerName 是 owner 的 record name）
//   dbChangeToken         CKServerChangeToken（NSSecureCoding → Data），database changes 用
//   zoneChangeToken       同上，record zone changes 用——兩種 token 不可互用、分開存
//   pushedStamps          record id → 上次推送成功時的 updatedAt（push 差異的基準）
//   recordTypes           record id → record type（pushedStamps 有、本機沒有 → 知道要刪哪種）
//   pendingDeletes        record id → record type（本機刪了、雲端還沒刪成）
//   pendingAssetDownloads 還沒抓 asset 的照片 id
//   systemFields          record id → CKRecord.encodeSystemFields（change tag）：encode 以它起頭，
//                         `.ifServerRecordUnchanged` 才真的只在他人改過時衝突
//   haltedByQuota         配額不足後停止自動重試（manual／settingsChanged 才解除）
//   removedByOwner        participant 被 owner 移出（zone 消失、share 還在）：不再自動加入
//   ownerMissingStrikes   participant 連續幾輪確認 share 本身不存在（≥2 才接手）
//   lastRunAt             上一輪開始時間（診斷）
//   userRecordName        寫這份 state 的 travel 容器帳號（WP3，稽核 travel A12）：每輪開頭
//                         與目前帳號比對，不同＝兩次啟動之間換了 Apple ID → 整份作廢，
//                         比對通過前不做任何 deleteZone
//   userDeletedZone       owner 的 zone 被使用者在「設定」App 刪掉（WP3，稽核 travel A9）：
//                         不自動重建，等使用者按「重新同步」或重新打開共享開關
//   tokenHoldRounds       連續幾輪因為有記錄沒抓成而不前進 token（WP3，稽核 travel A14；
//                         上限 3 輪，之後照樣前進，免得永久失敗的記錄讓每輪都重抓）
//
// 本機刪除的意圖不在這裡：見 TravelShareSettings.localDeletions（WP3）。

struct TravelShareState: Codable, Sendable, Equatable {
    var role: TravelShareRole = .none
    var zoneID: TravelShareZoneID?
    /// 這個角色對應的分享 URL（Family.travelShareURL 變了＝被別台贏／owner 換人，
    /// 要重新建立角色）。
    var shareURL: String?
    var dbChangeToken: Data?
    var zoneChangeToken: Data?
    var pushedStamps: [String: Date] = [:]
    var recordTypes: [String: String] = [:]
    var pendingDeletes: [String: String] = [:]
    var pendingAssetDownloads: [String] = []
    var systemFields: [String: Data] = [:]
    var haltedByQuota: Bool = false
    var removedByOwner: Bool = false
    var ownerMissingStrikes: Int = 0
    var lastRunAt: Date?
    var userRecordName: String?
    var userDeletedZone: Bool = false
    var tokenHoldRounds: Int = 0

    init() {}

    /// 舊版 state 檔（沒有新欄位）也要能解：新欄位全部 decodeIfPresent。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decodeIfPresent(TravelShareRole.self, forKey: .role) ?? .none
        zoneID = try c.decodeIfPresent(TravelShareZoneID.self, forKey: .zoneID)
        shareURL = try c.decodeIfPresent(String.self, forKey: .shareURL)
        dbChangeToken = try c.decodeIfPresent(Data.self, forKey: .dbChangeToken)
        zoneChangeToken = try c.decodeIfPresent(Data.self, forKey: .zoneChangeToken)
        pushedStamps = try c.decodeIfPresent([String: Date].self, forKey: .pushedStamps) ?? [:]
        recordTypes = try c.decodeIfPresent([String: String].self, forKey: .recordTypes) ?? [:]
        pendingDeletes = try c.decodeIfPresent([String: String].self, forKey: .pendingDeletes) ?? [:]
        pendingAssetDownloads = try c.decodeIfPresent([String].self, forKey: .pendingAssetDownloads) ?? []
        systemFields = try c.decodeIfPresent([String: Data].self, forKey: .systemFields) ?? [:]
        haltedByQuota = try c.decodeIfPresent(Bool.self, forKey: .haltedByQuota) ?? false
        removedByOwner = try c.decodeIfPresent(Bool.self, forKey: .removedByOwner) ?? false
        ownerMissingStrikes = try c.decodeIfPresent(Int.self, forKey: .ownerMissingStrikes) ?? 0
        lastRunAt = try c.decodeIfPresent(Date.self, forKey: .lastRunAt)
        userRecordName = try c.decodeIfPresent(String.self, forKey: .userRecordName)
        userDeletedZone = try c.decodeIfPresent(Bool.self, forKey: .userDeletedZone) ?? false
        tokenHoldRounds = try c.decodeIfPresent(Int.self, forKey: .tokenHoldRounds) ?? 0
    }

    /// 記下一筆推送成功（stamp＋型別），並把 pendingDelete 清掉（重生的記錄）。
    mutating func markPushed(id: String, type: String, updatedAt: Date) {
        pushedStamps[id] = updatedAt
        recordTypes[id] = type
        pendingDeletes.removeValue(forKey: id)
    }

    /// 記下一筆雲端已刪（或本機已套用刪除）：stamp／型別／待下載／change tag 一起清。
    mutating func markDeleted(id: String) {
        pushedStamps.removeValue(forKey: id)
        recordTypes.removeValue(forKey: id)
        pendingDeletes.removeValue(forKey: id)
        pendingAssetDownloads.removeAll { $0 == id }
        systemFields.removeValue(forKey: id)
    }

    /// 存下 server 回來的 change tag（saveResults 的 CKRecord 或 pull 到的記錄）。
    mutating func setSystemFields(_ fields: [String: Data]) {
        for (id, data) in fields { systemFields[id] = data }
    }

    /// 排進待下載（去重、保序）。
    mutating func enqueueAssetDownloads(_ ids: [String]) {
        var seen = Set(pendingAssetDownloads)
        for id in ids where seen.insert(id).inserted {
            pendingAssetDownloads.append(id)
        }
    }

    /// 換 zone（落選改 participant、owner 接手）：token 與 stamps 全部作廢，
    /// 本機所有記錄下一輪視為新增全部重推。帳號（userRecordName）不變、留著；
    /// 本機刪除清單在 UserDefaults，不受影響（稽核 A13）。
    mutating func resetForNewZone(role: TravelShareRole, zoneID: TravelShareZoneID?, shareURL: String?) {
        self.role = role
        self.zoneID = zoneID
        self.shareURL = shareURL
        dbChangeToken = nil
        zoneChangeToken = nil
        pushedStamps = [:]
        recordTypes = [:]
        pendingDeletes = [:]
        pendingAssetDownloads = []
        systemFields = [:]
        haltedByQuota = false
        removedByOwner = false
        ownerMissingStrikes = 0
        userDeletedZone = false
        tokenHoldRounds = 0
    }

    // MARK: change token ↔ Data

    static func tokenData(_ token: CKServerChangeToken?) -> Data? {
        guard let token else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    static func token(from data: Data?) -> CKServerChangeToken? {
        guard let data else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }
}

// MARK: - 存取

/// 狀態檔的讀寫（同步 I/O，小檔）。engine actor 持有一個 instance。
struct TravelShareStateStore: Sendable {

    let directory: URL

    /// 正式位置：Application Support/TravelShare/。
    static func `default`() -> TravelShareStateStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return TravelShareStateStore(directory: base.appendingPathComponent("TravelShare", isDirectory: true))
    }

    init(directory: URL) {
        self.directory = directory
    }

    func fileURL(familyCode: String) -> URL {
        directory.appendingPathComponent("\(familyCode).json")
    }

    /// 暫存目錄（push 的 asset staging／pull 的 asset 落地）。
    var assetsDirectory: URL {
        directory.appendingPathComponent("assets", isDirectory: true)
    }

    /// 讀不到／解不開 → 全新 state（不炸；token 作廢頂多全量重抓）。
    func load(familyCode: String) -> TravelShareState {
        let url = fileURL(familyCode: familyCode)
        guard let data = try? Data(contentsOf: url) else { return TravelShareState() }
        return (try? Self.decoder.decode(TravelShareState.self, from: data)) ?? TravelShareState()
    }

    func save(_ state: TravelShareState, familyCode: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try Self.encoder.encode(state)
        try data.write(to: fileURL(familyCode: familyCode), options: .atomic)
    }

    /// 建 asset 暫存目錄並排除備份（裡面只有上傳中／剛下載的暫存檔）。
    func prepareAssetsDirectory() throws {
        var url = assetsDirectory
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// 每輪開始清掉上一次 App 被殺時留下的 `upload-*.jpg`（下載檔 `<id>.jpg` 用完
    /// 就刪，不會殘留；上傳暫存只在這裡清）。
    func removeStaleUploadStaging() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: assetsDirectory.path) else { return }
        for name in names where name.hasPrefix("upload-") {
            try? FileManager.default.removeItem(at: assetsDirectory.appendingPathComponent(name))
        }
    }

    func remove(familyCode: String) {
        try? FileManager.default.removeItem(at: fileURL(familyCode: familyCode))
    }

    /// 清掉 asset 暫存（換家庭代碼／刪除所有資料）。
    func removeAssets() {
        try? FileManager.default.removeItem(at: assetsDirectory)
    }

    /// 整個目錄（所有家庭代碼的狀態檔＋asset 暫存）一起清：換家庭代碼／刪除所有資料。
    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 日期刻意用預設的 `.deferredToDate`（timeIntervalSinceReferenceDate 的 Double，
    /// 與 Date 內部表示完全一致）——pushedStamps 是 LWW 時鐘的基準，ISO8601 會截掉
    /// 毫秒，讓「updatedAt > stamp」在每次啟動都誤判成本機較新而重推全部記錄。
    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        JSONDecoder()
    }
}
