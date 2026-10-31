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
//
// **1.17.2 H4-2：兩層檔案。** 以前只有一個檔，每次加星（`appendPending`＋`commit`）整檔讀寫兩次再 fsync，
// 筆數一多（建立者久未開時成員端會一直累積）就越來越慢，5,000 筆的硬上限還會讓加扣星直接失敗。現在拆成：
//
//   <code>.json          熱檔：格式和以前一樣（另加 optional 的 `archivedCount`）。每次加星只碰它。
//   <code>.archive.json  封存檔：同一種格式，裡面的事件都是 `st: c`。每輪同步 `consolidate` 搬一次。
//
//   加星 ──► 熱檔 appendPending／commit／discard／dropPending（成本只看熱檔大小）
//   每輪 ──► consolidate：熱檔的 committed ──► 封存檔（先寫封存檔 fsync，再改熱檔 fsync）
//   讀取 ──► 兩個檔合併去重（同一個 id：committed 優先；兩邊都是 committed 取熱檔那份；upAt 取最早的）
//   remove／expire／markUploaded／clear ──► 兩個檔都處理
//
// consolidate 兩次寫入之間被殺掉＝同一筆同時在兩個檔裡；讀取合併去重，所以**不會遺失，也不會多出一筆**。
// 公開 API 不變：呼叫端一行都不用改。舊版留下的單檔就是熱檔，升級後第一次 consolidate 才開始搬。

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

/// outbox 檔案本體（設計 §4.1 的格式）。熱檔與封存檔共用這一種格式。
struct StarEventOutboxFile: Codable, Sendable, Equatable {

    static let currentVersion = 1

    var v: Int = currentVersion
    var code: String = ""
    var epoch: String = ""
    /// 還沒被套用或決定的事件（含 pending 與 committed）。
    var events: [StoredStarEvent] = []
    /// 超過 90 天、已經不可能被套用的事件（§4.4 I5：過期要提示，不是靜默消失）。
    var expired: [StarEvent] = []
    /// 1.17.2 H4-2：**只有熱檔有**——封存檔裡的事件筆數（最近一次寫封存檔時的值），容量判斷用，
    /// 這樣每次加星不必讀封存檔。optional：舊檔沒有＝0（舊版只有一個檔）；舊 build 讀到時忽略。
    var archivedCount: Int?

    init(code: String = "", epoch: String = "") {
        self.code = code
        self.epoch = epoch
    }

    var committed: [StarEvent] { events.filter { $0.st == .committed }.map(\.event) }
    var pending: [StarEvent] { events.filter { $0.st == .pending }.map(\.event) }

    /// 1.17.2 H4-2：熱檔與封存檔合併成呼叫端看到的那一份。順序＝封存檔在前（較早的）、熱檔在後。
    /// 同一個 id：committed 優先於 pending；兩邊都是 committed（consolidate 兩次寫入之間被殺掉）取熱檔那份；
    /// `upAt` 取兩份裡最早的（第一次上傳的時間）。`expired` 以 id 去重、熱檔那份優先。
    static func merged(hot: StarEventOutboxFile, archive: StarEventOutboxFile) -> StarEventOutboxFile {
        var file = StarEventOutboxFile(code: hot.code.isEmpty ? archive.code : hot.code,
                                       epoch: hot.epoch.isEmpty ? archive.epoch : hot.epoch)
        var index: [UUID: Int] = [:]
        for item in archive.events + hot.events {
            guard let position = index[item.event.id] else {
                index[item.event.id] = file.events.count
                file.events.append(item)
                continue
            }
            let earlier = file.events[position]
            var winner = (earlier.st == .committed && item.st == .pending) ? earlier : item
            winner.upAt = [earlier.upAt, item.upAt].compactMap { $0 }.min()
            file.events[position] = winner
        }
        var expiredIndex: [UUID: Int] = [:]
        for event in archive.expired + hot.expired {
            if let position = expiredIndex[event.id] {
                file.expired[position] = event
            } else {
                expiredIndex[event.id] = file.expired.count
                file.expired.append(event)
            }
        }
        return file
    }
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

    /// 1.17.2 H4-2（P3-2）：硬上限＝熱檔＋封存檔的事件總數。以前是 5,000（每天 10 筆約 500 天就讓加扣星直接失敗）；
    /// 拆成兩層之後加星的成本只看熱檔，上限改成 50,000（每天 10 筆約 13 年，實際上碰不到）。
    /// 「拒絕新事件、不丟舊事件」的原則（設計 §4.3）不變。
    static let defaultCapacity = 50_000
    /// §4.4 I5：成員端事件在 outbox 超過 90 天（以本機記錄時間為準）就過期。
    static let expiryDays = 90

    let directory: URL
    /// 這一個 outbox 的上限（可注入；測試用小上限驗「拒絕新事件、不丟舊事件」）。
    let capacity: Int

    /// 正式位置：`Application Support/SyncOutbox/`。
    static func `default`() -> StarEventOutbox {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return StarEventOutbox(directory: base.appendingPathComponent("SyncOutbox", isDirectory: true))
    }

    init(directory: URL, capacity: Int = defaultCapacity) {
        self.directory = directory
        self.capacity = capacity
    }

    /// 熱檔（和 1.17.2 之前的單檔同一個位置、同一種格式）。
    func fileURL(code: String) -> URL {
        directory.appendingPathComponent("\(code).json")
    }

    /// 1.17.2 H4-2：封存檔。
    func archiveURL(code: String) -> URL {
        directory.appendingPathComponent("\(code).archive.json")
    }

    // MARK: - 讀

    struct LoadResult: Sendable {
        var file: StarEventOutboxFile
        /// 解不開時保留下來的原檔（`<code>.json.corrupt-<timestamp>`）。
        /// 不是 nil 就代表「有事件可能遺失」，呼叫端要提示（§4.8 的比對會去補）。
        var corruptedBackup: URL?
    }

    /// 讀檔（熱檔＋封存檔合併）。**解不開時不清空**：把原檔改名留證，那一個檔當成空的。
    func load(code: String) -> LoadResult {
        let hot = loadHot(code: code)
        let archive = loadArchive(code: code)
        var file = StarEventOutboxFile.merged(hot: hot.file, archive: archive.file)
        if file.code.isEmpty { file.code = code }
        file.archivedCount = nil
        return LoadResult(file: file, corruptedBackup: hot.corruptedBackup ?? archive.corruptedBackup)
    }

    /// 只讀熱檔（加星的熱路徑、測試骨架用）。
    func loadHot(code: String) -> LoadResult { loadFile(at: fileURL(code: code), code: code) }

    /// 只讀封存檔（consolidate 與跨檔操作、測試骨架用）。
    func loadArchive(code: String) -> LoadResult { loadFile(at: archiveURL(code: code), code: code) }

    private func loadFile(at url: URL, code: String) -> LoadResult {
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

    // MARK: - 寫（只碰熱檔：每次加星都會走的路）

    struct AppendResult: Sendable {
        var corruptedBackup: URL?
        var count: Int
    }

    /// 新增一筆 **pending** 事件並同步寫入（含 fsync）。
    ///
    /// 失敗就丟錯 —— 呼叫端（`StarEventRecorder`）據此回 `.failed`，
    /// **星星就不會被改**（§4.2「原子性」：不會出現「星星改了、outbox 沒記」）。
    /// 1.17.2 H4-2：只讀寫熱檔；上限看「熱檔筆數＋熱檔記的封存檔筆數」。
    @discardableResult
    func appendPending(_ event: StarEvent, code: String, epoch: String) throws -> AppendResult {
        let loaded = loadHot(code: code)
        var file = loaded.file
        file.code = code
        if !epoch.isEmpty { file.epoch = epoch }
        let total = file.events.count + (file.archivedCount ?? 0)
        guard total < capacity else {
            throw StarEventOutboxError.atCapacity(total)
        }
        // 同一個 id 又寫一次（重試、連點）只更新內容，不加第二筆——
        // 一般事件的 id 由 src 決定，本來就該冪等。封存檔裡同一個 id 的 committed 那一份不動
        // （讀取合併時 committed 優先；這一筆之後被 discard 也不會把它帶走）。
        if let index = file.events.firstIndex(where: { $0.event.id == event.id }) {
            file.events[index] = StoredStarEvent(event: event, st: .pending, upAt: file.events[index].upAt)
        } else {
            file.events.append(StoredStarEvent(event: event, st: .pending))
        }
        try write(file, to: fileURL(code: code))
        return AppendResult(corruptedBackup: loaded.corruptedBackup,
                            count: file.events.count + (file.archivedCount ?? 0))
    }

    /// 本機 store 存檔成功 → 把這次交易的事件標成 `c`（設計 §3.4 第 3 步）。只有熱檔會有 pending。
    func commit(ids: Set<UUID>, code: String) throws {
        guard !ids.isEmpty else { return }
        var file = loadHot(code: code).file
        var changed = false
        for index in file.events.indices where ids.contains(file.events[index].event.id) {
            if file.events[index].st != .committed {
                file.events[index].st = .committed
                changed = true
            }
        }
        guard changed else { return }
        try write(file, to: fileURL(code: code))
    }

    /// 本機 store 存檔失敗或使用者回捲 → 把這次交易寫下的事件整批移除（只移除 pending，只在熱檔）。
    /// 兩邊都沒發生，才不會有「事件送出去了、動作其實沒發生」的幽靈加星。
    func discard(ids: Set<UUID>, code: String) throws {
        guard !ids.isEmpty else { return }
        var file = loadHot(code: code).file
        let before = file.events.count
        file.events.removeAll { ids.contains($0.event.id) && $0.st == .pending }
        guard file.events.count != before else { return }
        try write(file, to: fileURL(code: code))
    }

    /// 啟動時清掉上次殘留的 `p`（設計 §3.4 第 5 步）：代表上次在「寫 outbox」與
    /// 「存檔」之間被殺掉，model 也沒存檔，兩邊都沒發生，一致。只有熱檔會有 pending。
    @discardableResult
    func dropPending(code: String) throws -> [StarEvent] {
        var file = loadHot(code: code).file
        let dropped = file.pending
        guard !dropped.isEmpty else { return [] }
        file.events.removeAll { $0.st == .pending }
        try write(file, to: fileURL(code: code))
        return dropped
    }

    // MARK: - 寫（兩個檔都處理）

    /// 事件已經出現在 A 或 extDecidedStarEvents（§4.4 I5：成員看到了才移除）。呼叫點在 PR5／PR6a。
    /// 1.17.1 第二輪審查（P3-1）：`expired` 裡同一個 id 也一起移除——舊版留下的目前世代 `expired` 每一輪照樣送出，
    /// 有了結局卻一直留著的話，A 修剪（120 天）之後會被重送、重複套用。
    /// 1.17.2 H4-2：兩個檔都移除（先封存檔、再熱檔；中途失敗只是那幾筆下一輪再移除一次）。
    func remove(ids: Set<UUID>, code: String) throws {
        guard !ids.isEmpty else { return }
        try updateBoth(code: code) { file in
            let before = file.events.count + file.expired.count
            file.events.removeAll { ids.contains($0.event.id) }
            file.expired.removeAll { ids.contains($0.id) }
            return file.events.count + file.expired.count != before
        }
    }

    /// 超過 `olderThanDays` 天的事件移進 `expired`（§4.4 I5：要提示，不是靜默消失）。
    /// 年齡以事件的 `at`（記錄時就夾過的本機時間）為準。兩個檔各自移進自己的 `expired`。
    @discardableResult
    func expire(now: Date, code: String, olderThanDays: Int = expiryDays) throws -> [StarEvent] {
        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 86_400)
        var moved: [StarEvent] = []
        try updateBoth(code: code) { file in
            let stale = file.events.filter { $0.event.at < cutoff }
            guard !stale.isEmpty else { return false }
            file.events.removeAll { $0.event.at < cutoff }
            file.expired.append(contentsOf: stale.map(\.event))
            moved.append(contentsOf: stale.map(\.event))
            return true
        }
        var seen: Set<UUID> = []
        return moved.filter { seen.insert($0.id).inserted }
    }

    /// 1.17.2 X1（C2）：成員記錄寫入成功之後，記錄上這幾筆事件**第一次**上傳的時間。只填還沒有 `upAt` 的
    /// （第一次上傳的時間不被之後的重寫蓋掉），有變動的檔才寫。
    func markUploaded(ids: Set<UUID>, at date: Date, code: String) throws {
        guard !ids.isEmpty else { return }
        try updateBoth(code: code) { file in
            var changed = false
            for index in file.events.indices
            where file.events[index].upAt == nil && ids.contains(file.events[index].event.id) {
                file.events[index].upAt = date
                changed = true
            }
            return changed
        }
    }

    /// 1.17.3（審查 P3-9）：1.17.0／1.17.1 的成員端第一輪曾把超過 90 天的事件移進 `expired`（`[StarEvent]`，沒有地方
    /// 放 upAt）。1.17.1 第二輪（D）起成員端不再移，`expired` 裡**目前世代**的那幾筆照樣每一輪送出，卻永遠記不到 upAt——
    /// X1 C2（同一個 Apple ID 的另一台看過它的結局、A 又修剪了）對它們不成立，閒置的這台回來會重送。這裡把它們搬回
    /// `events`（committed），之後和一般事件走同一條路（`markUploaded`、`resolvedBySibling`、consolidate）。
    ///
    /// - `recordedIds`／`recordedAt`：這一輪讀到的自己的成員記錄上的事件 id，與那一版的伺服器時間。搬回的事件在記錄上
    ///   ＝已經上傳過，直接補記 upAt＝`recordedAt`（只會比真正第一次上傳晚，方向保守；和 1.17.2 A「沒寫入時也用記錄那一版
    ///   的時間補記」同一個原則）。不在記錄上、或 `recordedAt` 是 nil 的不補，之後寫上記錄的那一輪由 `markUploaded` 記。
    /// - 其他世代的 `expired` 不動：本來就不送、不算進顯示值，離開／清除時隨 outbox 一起清掉。
    /// - `events` 裡已經有同一個 id（正常不會發生）：保留原本那一筆，只在它還沒有 upAt 時補記。
    /// 兩個檔各自處理（成員的 `expired` 只會在熱檔，封存檔照樣處理）。沒有目前世代的 `expired` 就一個檔都不寫。
    /// 回傳搬回的筆數（以 id 去重）。
    @discardableResult
    func reviveExpired(epoch: String, recordedIds: Set<UUID>, recordedAt: Date?, code: String) throws -> Int {
        guard !epoch.isEmpty else { return 0 }
        var revived: Set<UUID> = []
        try updateBoth(code: code) { file in
            let current = file.expired.filter { $0.ep == epoch }
            guard !current.isEmpty else { return false }
            file.expired.removeAll { $0.ep == epoch }
            for event in current {
                let upAt = recordedIds.contains(event.id) ? recordedAt : nil
                if let index = file.events.firstIndex(where: { $0.event.id == event.id }) {
                    if file.events[index].upAt == nil { file.events[index].upAt = upAt }
                } else {
                    file.events.append(StoredStarEvent(event: event, st: .committed, upAt: upAt))
                }
                revived.insert(event.id)
            }
            return true
        }
        return revived.count
    }

    /// 1.17.2 H4-2：把熱檔裡 committed 的事件搬進封存檔。成員路線在 outbox 清理之後、建立者路線在過期之後
    /// 各呼叫一次（每輪一次）。順序固定：**先寫封存檔（fsync）→ 再把熱檔裡那幾筆刪掉、更新 `archivedCount`（fsync）**。
    /// 兩次寫入之間被殺掉，同一筆會同時在兩個檔裡；讀取合併去重，不會遺失，也不會多出一筆。
    /// 沒有東西可搬時只校正熱檔記的封存筆數（不一致才寫）。
    func consolidate(code: String) throws {
        var hot = loadHot(code: code).file
        var archive = loadArchive(code: code).file
        let moving = hot.events.filter { $0.st == .committed }
        if moving.isEmpty {
            guard (hot.archivedCount ?? 0) != archive.events.count,
                  FileManager.default.fileExists(atPath: fileURL(code: code).path) else { return }
            hot.archivedCount = archive.events.count
            try write(hot, to: fileURL(code: code))
            return
        }
        archive.code = code
        if !hot.epoch.isEmpty { archive.epoch = hot.epoch }
        archive.archivedCount = nil
        archive = StarEventOutboxFile.merged(hot: StarEventOutboxFile(code: code, epoch: archive.epoch)
                                                .with(events: moving),
                                             archive: archive)
        try write(archive, to: archiveURL(code: code))
        let moved = Set(moving.map(\.event.id))
        hot.events.removeAll { moved.contains($0.event.id) && $0.st == .committed }
        hot.archivedCount = archive.events.count
        try write(hot, to: fileURL(code: code))
    }

    /// 成員啟用（§6.2 第 4 步）與換世代（§6.5）、離開與清除時清空（§4.2）。
    /// 1.17.2 H4-2：兩個檔都刪（先封存檔、再熱檔：中途失敗時留下的是熱檔＝升級前的單檔狀態）。
    func clear(code: String) throws {
        for url in [archiveURL(code: code), fileURL(code: code)] {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw StarEventOutboxError.writeFailed(error.localizedDescription)
            }
        }
    }

    /// 跨兩個檔的修改：先封存檔、再熱檔，各自有變動才寫。封存檔有變動時，熱檔記的封存筆數一起更新。
    private func updateBoth(code: String, _ change: (inout StarEventOutboxFile) -> Bool) throws {
        var archive = loadArchive(code: code).file
        let archiveChanged = change(&archive)
        if archiveChanged {
            archive.archivedCount = nil
            try write(archive, to: archiveURL(code: code))
        }
        var hot = loadHot(code: code).file
        var hotChanged = change(&hot)
        if archiveChanged, hot.archivedCount != archive.events.count,
           FileManager.default.fileExists(atPath: fileURL(code: code).path) || hotChanged {
            hot.archivedCount = archive.events.count
            hotChanged = true
        }
        guard hotChanged else { return }
        try write(hot, to: fileURL(code: code))
    }

    // MARK: - 同步寫入 ＋ fsync

    private func write(_ file: StarEventOutboxFile, to url: URL) throws {
        try ensureDirectory()
        guard let data = try? Self.encoder.encode(file) else { throw StarEventOutboxError.encodeFailed }
        try Self.writeAtomicallyWithFsync(data, to: url)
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

private extension StarEventOutboxFile {
    func with(events: [StoredStarEvent]) -> StarEventOutboxFile {
        var copy = self
        copy.events = events
        return copy
    }
}
