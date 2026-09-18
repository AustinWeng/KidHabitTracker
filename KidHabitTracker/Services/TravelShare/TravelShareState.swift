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
//   haltedByQuota         配額不足後停止自動重試（manual／settingsChanged 才解除）
//   lastRunAt             上一輪開始時間（診斷）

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
    var haltedByQuota: Bool = false
    var lastRunAt: Date?

    init() {}

    /// 記下一筆推送成功（stamp＋型別），並把 pendingDelete 清掉（重生的記錄）。
    mutating func markPushed(id: String, type: String, updatedAt: Date) {
        pushedStamps[id] = updatedAt
        recordTypes[id] = type
        pendingDeletes.removeValue(forKey: id)
    }

    /// 記下一筆雲端已刪（或本機已套用刪除）：stamp／型別／待下載一起清。
    mutating func markDeleted(id: String) {
        pushedStamps.removeValue(forKey: id)
        recordTypes.removeValue(forKey: id)
        pendingDeletes.removeValue(forKey: id)
        pendingAssetDownloads.removeAll { $0 == id }
    }

    /// 排進待下載（去重、保序）。
    mutating func enqueueAssetDownloads(_ ids: [String]) {
        var seen = Set(pendingAssetDownloads)
        for id in ids where seen.insert(id).inserted {
            pendingAssetDownloads.append(id)
        }
    }

    /// 換 zone（落選改 participant、owner 接手）：token 與 stamps 全部作廢，
    /// 本機所有記錄下一輪視為新增全部重推。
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
        haltedByQuota = false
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
