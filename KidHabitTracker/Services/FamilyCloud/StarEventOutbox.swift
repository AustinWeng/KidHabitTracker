import Foundation

// MARK: - 星星事件 outbox（SYNC_1.17_SPEC.md §4.1、§4.2「原子性」、§2.6；PR4 設計 §4）
//
// 這台裝置產生、**還沒被建立者套用或決定**的星星事件（§4.4 I5：事件的結局只有四種，
// 不會靜默消失）。建立者與成員都有一份，位置是
// `Application Support/SyncOutbox/<code>.json`，和 `TravelShareStateStore`
// （TravelShare/TravelShareState.swift:144-165）同一個模式。
//
// **為什麼寫入一定要 fsync（設計 §4.2）：** `Data.write(options: .atomic)` 只保證
// 「不會讀到半個檔」，它不呼叫 fsync。斷電或核心 panic 時，SwiftData 的星星存下去了
// （SQLite 自己有 WAL＋fsync）、outbox 沒有 —— 星星改了、事件沒了，下一輪重算
// （V = canonical + Σ事件）就把那些星星抹掉。這正是 F2 的核心。所以寫入序列是
// 「內容 fsync → rename → 目錄 fsync」三段。
//
// **絕對不做的事（設計 §4.3）：** 任何「解不開就從頭來」「滿了就砍最舊的」的邏輯。
// outbox 的每一筆都是家長或小孩真的做過的動作，靜默丟掉就是 F2。
// 解不開 → 改名留證、起新檔；滿了 → 拒絕新事件（使用者看得到、可以求救）。

/// outbox 檔案裡的一筆事件。`st` 是設計 §3.4 的兩階段提交狀態。
///
/// 線上格式是**平的**：事件本身的欄位（§4.1）再加一個 `st`，所以
/// `{"id":…,"src":…,"dCur":5,"dTot":5,"at":…,"ep":…,"by":…,"st":"c"}`。
/// 1.17.2 X1（C2）：上傳過的事件多一個 `"up"`（第一次出現在伺服器上成員記錄裡的伺服器時間，ISO8601）。
/// 只存在本機 outbox 檔，**不會進成員記錄**（`StarEvent.encode` 不知道這個欄位）。舊 build 讀到時忽略、
/// 重寫時丟掉（只有降版才會遇到），失效方向是「少了這一層保護」，不是事件遺失。
struct StoredStarEvent: Codable, Sendable, Equatable {

    /// `p`＝已寫檔、本機 store 還沒存檔成功；`c`＝已確認。
    /// **只有 `c` 會被送去成員記錄、才會進重算。**
    enum State: String, Codable, Sendable {
        case pending = "p"
        case committed = "c"
    }

    var event: StarEvent
    var st: State
    /// 1.17.2 X1（C2）：這筆事件**第一次**出現在伺服器上這個 Apple ID 的成員記錄裡的時間（寫入成功時伺服器回的
    /// modificationDate）。nil＝還沒上傳過（或舊版 build 記的）。`MemberOutboxResolution.resolvedBySibling` 用它判斷
    /// 「上傳很久、記錄上已經沒有、A 也沒有」＝同一個 Apple ID 的另一台已經看過它的結局。
    var upAt: Date?

    init(event: StarEvent, st: State, upAt: Date? = nil) {
        self.event = event
        self.st = st
        self.upAt = upAt
    }

    private enum StateKey: String, CodingKey {
        case st
        case upAt = "up"
    }

    /// 少了 `st` 的舊檔一律視為 `.committed`——失效方向要是「事件還在」，不是「事件不見」。
    /// `up` 解不開就當成沒有（失效方向＝少一層保護，不是丟事件）。
    init(from decoder: Decoder) throws {
        event = try StarEvent(from: decoder)
        let container = try decoder.container(keyedBy: StateKey.self)
        st = (try? container.decode(State.self, forKey: .st)) ?? .committed
        upAt = (try? container.decodeIfPresent(Date.self, forKey: .upAt)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        try event.encode(to: encoder)
        var container = encoder.container(keyedBy: StateKey.self)
        try container.encode(st, forKey: .st)
        if let upAt { try container.encode(upAt, forKey: .upAt) }
    }
}

/// outbox 檔案本體（設計 §4.1 的格式）。
struct StarEventOutboxFile: Codable, Sendable, Equatable {

    static let currentVersion = 1

    var v: Int = currentVersion
    var code: String = ""
    var epoch: String = ""
    /// 還沒被套用或決定的事件（含 pending 與 committed）。
    var events: [StoredStarEvent] = []
    /// 超過 90 天、已經不可能被套用的事件（§4.4 I5：過期要提示，不是靜默消失）。
    var expired: [StarEvent] = []

    init(code: String = "", epoch: String = "") {
        self.code = code
        self.epoch = epoch
    }

    var committed: [StarEvent] { events.filter { $0.st == .committed }.map(\.event) }
    var pending: [StarEvent] { events.filter { $0.st == .pending }.map(\.event) }
}

enum StarEventOutboxError: Error, Equatable {
    /// 事件數到上限：**拒絕新事件，不丟舊事件**（設計 §4.3）。
    case atCapacity(Int)
    case encodeFailed
    case directoryUnavailable(String)
    case writeFailed(String)
    case fsyncFailed(String)
    case renameFailed(String)
}

/// 值型別、`Sendable`、目錄可注入（測試用暫存目錄）。本身不持有任何狀態，
/// 每個動作都是「讀檔 → 改 → 整檔同步寫回（含 fsync）」。
struct StarEventOutbox: Sendable {

    /// 設計 §4.3：約 5,000 筆 ≈ 750 KB。到上限就拒絕新事件。
    static let capacity = 5_000
    /// §4.4 I5：成員端事件在 outbox 超過 90 天（以本機記錄時間為準）就過期。
    static let expiryDays = 90

    let directory: URL

    /// 正式位置：`Application Support/SyncOutbox/`。
    static func `default`() -> StarEventOutbox {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return StarEventOutbox(directory: base.appendingPathComponent("SyncOutbox", isDirectory: true))
    }

    init(directory: URL) {
        self.directory = directory
    }

    func fileURL(code: String) -> URL {
        directory.appendingPathComponent("\(code).json")
    }

    // MARK: - 讀

    struct LoadResult: Sendable {
        var file: StarEventOutboxFile
        /// 解不開時保留下來的原檔（`<code>.json.corrupt-<timestamp>`）。
        /// 不是 nil 就代表「有事件可能遺失」，呼叫端要提示（§4.8 的比對會去補）。
        var corruptedBackup: URL?
    }

    /// 讀檔。**解不開時不清空**：把原檔改名留證，回一個空檔案。
    func load(code: String) -> LoadResult {
        let url = fileURL(code: code)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return LoadResult(file: StarEventOutboxFile(code: code), corruptedBackup: nil)
        }
        if let file = try? Self.decoder.decode(StarEventOutboxFile.self, from: data) {
            return LoadResult(file: file, corruptedBackup: nil)
        }
        let backup = url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
        try? FileManager.default.moveItem(at: url, to: backup)
        return LoadResult(file: StarEventOutboxFile(code: code),
                          corruptedBackup: FileManager.default.fileExists(atPath: backup.path) ? backup : nil)
    }

    /// 可以送去成員記錄／進重算的事件：**只有 committed**（設計 §3.4 第 4 步）。
    func committedEvents(code: String) -> [StarEvent] { load(code: code).file.committed }

    /// 檔案裡的全部事件（含 pending），診斷與測試用。
    func allEvents(code: String) -> [StoredStarEvent] { load(code: code).file.events }

    func expiredEvents(code: String) -> [StarEvent] { load(code: code).file.expired }

    func count(code: String) -> Int { load(code: code).file.events.count }

    // MARK: - 寫

    struct AppendResult: Sendable {
        var corruptedBackup: URL?
        var count: Int
    }

    /// 新增一筆 **pending** 事件並同步寫入（含 fsync）。
    ///
    /// 失敗就丟錯 —— 呼叫端（`StarEventRecorder`）據此回 `.failed`，
    /// **星星就不會被改**（§4.2「原子性」：不會出現「星星改了、outbox 沒記」）。
    @discardableResult
    func appendPending(_ event: StarEvent, code: String, epoch: String) throws -> AppendResult {
        let loaded = load(code: code)
        var file = loaded.file
        file.code = code
        if !epoch.isEmpty { file.epoch = epoch }
        guard file.events.count < Self.capacity else {
            throw StarEventOutboxError.atCapacity(file.events.count)
        }
        // 同一個 id 又寫一次（重試、連點）只更新內容，不加第二筆——
        // 一般事件的 id 由 src 決定，本來就該冪等。
        if let index = file.events.firstIndex(where: { $0.event.id == event.id }) {
            file.events[index] = StoredStarEvent(event: event, st: .pending)
        } else {
            file.events.append(StoredStarEvent(event: event, st: .pending))
        }
        try write(file, code: code)
        return AppendResult(corruptedBackup: loaded.corruptedBackup, count: file.events.count)
    }

    /// 本機 store 存檔成功 → 把這次交易的事件標成 `c`（設計 §3.4 第 3 步）。
    func commit(ids: Set<UUID>, code: String) throws {
        guard !ids.isEmpty else { return }
        var file = load(code: code).file
        var changed = false
        for index in file.events.indices where ids.contains(file.events[index].event.id) {
            if file.events[index].st != .committed {
                file.events[index].st = .committed
                changed = true
            }
        }
        guard changed else { return }
        try write(file, code: code)
    }

    /// 本機 store 存檔失敗或使用者回捲 → 把這次交易寫下的事件整批移除。
    /// 兩邊都沒發生，才不會有「事件送出去了、動作其實沒發生」的幽靈加星。
    func discard(ids: Set<UUID>, code: String) throws {
        guard !ids.isEmpty else { return }
        var file = load(code: code).file
        let before = file.events.count
        file.events.removeAll { ids.contains($0.event.id) && $0.st == .pending }
        guard file.events.count != before else { return }
        try write(file, code: code)
    }

    /// 事件已經出現在 A 或 extDecidedStarEvents（§4.4 I5：成員看到了才移除）。呼叫點在 PR5／PR6a。
    /// 1.17.1 第二輪審查（P3-1）：`expired` 裡同一個 id 也一起移除——舊版留下的目前世代 `expired` 每一輪照樣送出，
    /// 有了結局卻一直留著的話，A 修剪（120 天）之後會被重送、重複套用。
    func remove(ids: Set<UUID>, code: String) throws {
        guard !ids.isEmpty else { return }
        var file = load(code: code).file
        let before = file.events.count + file.expired.count
        file.events.removeAll { ids.contains($0.event.id) }
        file.expired.removeAll { ids.contains($0.id) }
        guard file.events.count + file.expired.count != before else { return }
        try write(file, code: code)
    }

    /// 1.17.2 X1（C2）：成員記錄寫入成功之後，記錄上這幾筆事件**第一次**上傳的時間。只填還沒有 `upAt` 的
    /// （第一次上傳的時間不被之後的重寫蓋掉），有變動才寫一次檔。
    func markUploaded(ids: Set<UUID>, at date: Date, code: String) throws {
        guard !ids.isEmpty else { return }
        var file = load(code: code).file
        var changed = false
        for index in file.events.indices
        where file.events[index].upAt == nil && ids.contains(file.events[index].event.id) {
            file.events[index].upAt = date
            changed = true
        }
        guard changed else { return }
        try write(file, code: code)
    }

    /// 啟動時清掉上次殘留的 `p`（設計 §3.4 第 5 步）：代表上次在「寫 outbox」與
    /// 「存檔」之間被殺掉，model 也沒存檔，兩邊都沒發生，一致。
    @discardableResult
    func dropPending(code: String) throws -> [StarEvent] {
        var file = load(code: code).file
        let dropped = file.pending
        guard !dropped.isEmpty else { return [] }
        file.events.removeAll { $0.st == .pending }
        try write(file, code: code)
        return dropped
    }

    /// 超過 `olderThanDays` 天的事件移進 `expired`（§4.4 I5：要提示，不是靜默消失）。
    /// 年齡以事件的 `at`（記錄時就夾過的本機時間）為準。
    @discardableResult
    func expire(now: Date, code: String, olderThanDays: Int = expiryDays) throws -> [StarEvent] {
        var file = load(code: code).file
        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 86_400)
        let stale = file.events.filter { $0.event.at < cutoff }
        guard !stale.isEmpty else { return [] }
        file.events.removeAll { $0.event.at < cutoff }
        file.expired.append(contentsOf: stale.map(\.event))
        try write(file, code: code)
        return stale.map(\.event)
    }

    /// 成員啟用（§6.2 第 4 步）與換世代（§6.5）時清空（§4.2）。
    func clear(code: String) throws {
        let url = fileURL(code: code)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw StarEventOutboxError.writeFailed(error.localizedDescription)
        }
    }

    // MARK: - 同步寫入 ＋ fsync

    private func write(_ file: StarEventOutboxFile, code: String) throws {
        try ensureDirectory()
        guard let data = try? Self.encoder.encode(file) else { throw StarEventOutboxError.encodeFailed }
        try Self.writeAtomicallyWithFsync(data, to: fileURL(code: code))
    }

    private func ensureDirectory() throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw StarEventOutboxError.directoryUnavailable(directory.path)
            }
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw StarEventOutboxError.directoryUnavailable(error.localizedDescription)
        }
        // 設計 §4.2：**明確設定**保護等級，不要靠預設。`.complete` 會讓鎖定狀態下
        // 的背景寫入失敗（星星就改不了），`.completeUntilFirstUserAuthentication`
        // 才是「背景重新整理時寫入」安全的等級。模擬器可能不支援，失敗不影響寫入。
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: directory.path)
    }

    /// 設計 §4.2 的三段落地：內容 fsync → rename → 目錄 fsync。
    static func writeAtomicallyWithFsync(_ data: Data, to url: URL) throws {
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp)
        } catch {
            throw StarEventOutboxError.writeFailed(error.localizedDescription)
        }
        // 1. 檔案內容落地
        let fd = open(tmp.path, O_RDONLY)
        guard fd >= 0 else { throw StarEventOutboxError.writeFailed("open(tmp) errno \(errno)") }
        let contentSynced = fsync(fd) == 0
        close(fd)
        guard contentSynced else {
            try? FileManager.default.removeItem(at: tmp)
            throw StarEventOutboxError.fsyncFailed("fsync(tmp) errno \(errno)")
        }
        // 2. 換名（原子）
        guard rename(tmp.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: tmp)
            throw StarEventOutboxError.renameFailed("rename errno \(code)")
        }
        // 3. 目錄項目也要落地，否則 rename 本身可能沒落地
        let dfd = open(url.deletingLastPathComponent().path, O_RDONLY)
        guard dfd >= 0 else { throw StarEventOutboxError.fsyncFailed("open(dir) errno \(errno)") }
        let directorySynced = fsync(dfd) == 0
        close(dfd)
        guard directorySynced else { throw StarEventOutboxError.fsyncFailed("fsync(dir) errno \(errno)") }
    }

    // MARK: - 編解碼（和成員記錄的 starEventsJSON 同一套 ISO8601）

    static var encoder: JSONEncoder { .snapshotEncoder }
    static var decoder: JSONDecoder { .snapshotDecoder }
}
