import Foundation

// MARK: - PendingPublishJournal ＋ DecidedDeletions ＋ 延遲清單的本機副本（SYNC_1.17_SPEC.md §2.6、§3.2 (h)、§5.3；SYNC_PR6B_DESIGN.md §4）
//
// 規格 §2.6 列了三個名字：`PendingPublishJournal.<code>`（已偵測、還沒成功寫進 extDeletionLogJSON 的摘要）、
// `DecidedDeletions.<code>`（已保留／已復原／已撤銷／已刪除，不再重複提示）、延遲清單的本機副本（§5.4）。
// 三者是**同一個檔案的三個區段**：`Application Support/SyncOutbox/<code>.deletions.json`，
// 和 outbox、鏡像同一個目錄，寫入共用 `StarEventOutbox.writeAtomicallyWithFsync`。
// 三個小檔各自 fsync 沒有好處，一次原子寫入反而讓「日誌寫了、決定沒寫」這種半套狀態寫不出來。
//
// 鐵則（F3）：**每筆刪除先寫日誌再動本機**。`record` 是持久寫入（fsync），失敗時呼叫端這一輪不合併；
// 衝突重試不清、不重算——只有 `CreatorPublishCommit.commit` 第 4 項（條件寫入真的成功之後）才
// `clear(written)`，而且只移除這一輪真的寫進記錄的那幾筆。
//
// 這個檔案**沒有一行會在開關關閉時被執行**：唯一的寫入呼叫點在 `performCreatorSync`，
// 兩段式卡片的決定掛鉤先做 `exists(code:)`（純讀檔存在性檢查）——檔案只在建立者路線跑過才會存在。

// MARK: - 鍵

/// 刪除紀錄的鍵：(entityId, kind, **整秒**的 deletedAt)。
///
/// 快照與 ext 的編碼器是 ISO8601（截到秒）。鍵若帶毫秒，經記錄一來一回就對不上：
/// `publishedJournalEntries` 永遠挑不到它、`clear` 永遠清不掉、每輪再寫一份（設計 §4.3、P8）。
/// 所以鍵一律整秒，而且 `DeletionLogEntry` 在建立時就先把 `deletedAt` 取整秒（`DeletionKey.wholeSecond`）。
struct DeletionKey: Hashable, Sendable {

    /// `UUID.uuidString`（大寫）。`DeletionLogEntry.entityId` 是字串，鍵也用字串，兩邊不必來回轉。
    let entityId: String
    let kind: String
    /// 整秒（`timeIntervalSinceReferenceDate` 向下取整），和 `SnapshotMergeService.wholeSeconds` 同一個單位。
    let second: Int64

    init(entityId: String, kind: String, deletedAt: Date) {
        self.entityId = entityId.uppercased()
        self.kind = kind
        self.second = Int64(SnapshotMergeService.wholeSeconds(deletedAt))
    }

    init(_ entry: DeletionLogEntry) {
        self.init(entityId: entry.entityId, kind: entry.kind, deletedAt: entry.deletedAt)
    }

    init(_ candidate: CandidateTombstone) {
        self.init(entityId: candidate.id.uuidString, kind: candidate.kind, deletedAt: candidate.deletedAt)
    }

    init(_ held: HeldTombstone) {
        self.init(entityId: held.childId.uuidString, kind: Tombstone.Kind.profile.rawValue, deletedAt: held.tombstoneAt)
    }

    /// 不看時間的那一半：DecidedDeletions 以 (id, kind) 配對、時間另有容許窗（設計 §3.2 (B)）。
    var identity: String { "\(kind)|\(entityId)" }

    /// `deletedAt` 取整秒之後的 `Date`——經 ISO8601 一來一回不變。
    static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: SnapshotMergeService.wholeSeconds(date))
    }
}

extension DeletionLogEntry {
    var key: DeletionKey { DeletionKey(self) }
}

// MARK: - 決定

/// `DeletionLogEntry.decision` 與 `DecidedDeletion.decision` 的值（規格 §5.3：已保留／已復原／已撤銷）。
enum DeletionDecision: String, Codable, Sendable, CaseIterable {
    /// 家長在兩段式卡片上按［保留］。
    case kept
    /// 從 vault 復原（PR6b 後段）。
    case restored
    /// 延遲期間按［撤銷］（§5.4，PR6b 後段）。
    case revoked
    /// 家長在兩段式卡片上按［刪除］（決定是「真的刪」，紀錄仍留 30 天供復原）。
    case deleted
}

/// `DecidedDeletions.<code>` 的一筆：已經處理過的 (id, kind, deletedAt)。
///
/// 配對放寬成 (id, kind)、`deletedAt` 容許到「決定時的標記 ＋ 5 分鐘」（設計 §3.2 (B)、P3）：
/// 時鐘快的成員每次重寫記錄，同一筆標記經 (e) 夾限後的 `deletedAt` 會往上爬，精確鍵對不上。
struct DecidedDeletion: Codable, Sendable, Equatable {
    var entityId: String
    var kind: String
    /// 決定時看到的標記時間（整秒）。
    var deletedAt: Date
    var decision: DeletionDecision
    var decidedAt: Date

    init(entityId: String, kind: String, deletedAt: Date, decision: DeletionDecision, decidedAt: Date) {
        self.entityId = entityId.uppercased()
        self.kind = kind
        self.deletedAt = DeletionKey.wholeSecond(deletedAt)
        self.decision = decision
        self.decidedAt = decidedAt
    }

    init?(_ entry: DeletionLogEntry) {
        guard let raw = entry.decision, let decision = DeletionDecision(rawValue: raw) else { return nil }
        self.init(entityId: entry.entityId, kind: entry.kind, deletedAt: entry.deletedAt,
                  decision: decision, decidedAt: entry.publishedAt ?? entry.deletedAt)
    }

    var identity: String { "\(kind)|\(entityId.uppercased())" }
}

// MARK: - 檔案

/// `<code>.deletions.json` 的持久層。值型別、`Sendable`、目錄可注入（測試用暫存目錄），本身不持有狀態：
/// 每個動作都是「讀檔 → 改 → 整檔同步寫回（含 fsync）」，和 `StarEventOutbox`／`CreatorSyncStore` 同一個模式。
struct CreatorDeletionStore: Sendable, PendingPublishSource {

    let directory: URL

    /// 正式位置：`Application Support/SyncOutbox/`（和 outbox、鏡像同一個目錄）。
    static func `default`() -> CreatorDeletionStore {
        CreatorDeletionStore(directory: StarEventOutbox.default().directory)
    }

    init(directory: URL) {
        self.directory = directory
    }

    func fileURL(code: String) -> URL {
        directory.appendingPathComponent("\(code).deletions.json")
    }

    /// 建立者路線跑過至少一輪才會有這個檔案（第一輪的 `record` 一定會寫，即使那一輪沒有新刪除）。
    /// 兩段式卡片的決定掛鉤用它守門：開關關閉的家庭這一行是純讀檔存在性檢查、零副作用。
    func exists(code: String) -> Bool {
        guard !code.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: fileURL(code: code).path)
    }

    // MARK: PendingPublishSource（`CreatorRoundContent.journal` 與 `CreatorPublishCommit.commit` 用）

    /// 還沒成功寫進 `extDeletionLogJSON` 的摘要（含「決定更新」那幾筆）。
    func entries(code: String) -> [DeletionLogEntry] {
        load(code: code)?.journal ?? []
    }

    /// 步驟 7 第 4 項：**只移除這一輪真的寫進記錄的那幾筆**（以鍵比對），絕不整份清空。
    /// 同步進行中家長可能又按了一筆決定（`await` 期間 `@MainActor` 可重入，F15）。
    func clear(_ written: [DeletionLogEntry], code: String) {
        guard !written.isEmpty, var file = load(code: code) else { return }
        let keys = Set(written.map(\.key))
        let before = file.journal.count
        file.journal.removeAll { keys.contains($0.key) }
        guard file.journal.count != before else { return }
        _ = write(file, code: code)
    }

    // MARK: 寫入（每一項只有一個呼叫點，設計 §4.2）

    /// §3.3：`mergeRemoteChain` **之前**呼叫。journal 追加（以鍵去重）、held 追加（以 childId 去重）；同一次寫入。
    ///
    /// - Parameters:
    ///   - replacingHeld: §6.3 每輪以記錄重建之後的延遲清單（`HeldTombstoneFilter.reconcile(...).remaining`）：
    ///     先整段換成它，再追加 `held`。nil＝不重建（只追加）。重建與追加在同一次原子寫入裡，
    ///     「清單換了、新項目沒寫」這種半套狀態寫不出來。
    ///   - decisions: 重建時從記錄上的紀錄補進來的別台決定（§6.3 的 revoked），追加進 decisions 區段。
    /// - Returns: false ＝ 寫檔失敗 ⇒ 呼叫端這一輪**不合併**（F3：日誌先於任何本機改動）。
    ///   沒有東西要寫、而且檔案已經存在時不碰檔案（回 true）；檔案不存在時仍寫一次空檔，
    ///   讓 `exists(code:)` 從此為真（＝建立者路線跑過）。
    @discardableResult
    func record(_ entries: [DeletionLogEntry],
                held: [HeldTombstone] = [],
                replacingHeld: [HeldTombstone]? = nil,
                decisions: [DecidedDeletion] = [],
                code: String) -> Bool {
        guard !code.isEmpty else { return false }
        let existed = exists(code: code)
        var file = load(code: code) ?? StoredFile()
        var changed = false
        var known = Set(file.journal.map(\.key))
        for entry in entries {
            let normalized = Self.normalized(entry)
            guard known.insert(normalized.key).inserted else { continue }
            file.journal.append(normalized)
            changed = true
        }
        if let replacingHeld, replacingHeld != file.held {
            file.held = replacingHeld
            changed = true
        }
        var heldIds = Set(file.held.map(\.childId))
        for tombstone in held {
            guard heldIds.insert(tombstone.childId).inserted else { continue }
            file.held.append(tombstone)
            changed = true
        }
        for decision in decisions
        where !file.decisions.contains(where: { $0.identity == decision.identity && $0.deletedAt == decision.deletedAt }) {
            file.decisions.append(decision)
            changed = true
        }
        guard changed || !existed else { return true }
        return write(file, code: code)
    }

    /// 家長按［保留］／［刪除］／［復原］／［撤銷］：decisions 追加；**同時**把一筆「決定更新」放進 journal
    /// （同鍵、`decision` 填值），下一輪 planner 以鍵覆蓋記錄上那一筆的 `decision`。
    /// journal 裡已經有同鍵（同一輪偵測、還沒發布）就直接改它的 `decision`，不多一筆。
    @discardableResult
    func decide(entityId: String, kind: String, deletedAt: Date, decision: DeletionDecision,
                title: String? = nil, code: String, now: Date = .now) -> Bool {
        guard !code.isEmpty else { return false }
        var file = load(code: code) ?? StoredFile()
        let decided = DecidedDeletion(entityId: entityId, kind: kind, deletedAt: deletedAt,
                                      decision: decision, decidedAt: now)
        file.decisions.removeAll { $0.identity == decided.identity && $0.deletedAt == decided.deletedAt }
        file.decisions.append(decided)
        let key = DeletionKey(entityId: entityId, kind: kind, deletedAt: deletedAt)
        if let index = file.journal.firstIndex(where: { $0.key == key })
            ?? Self.pendingIndex(in: file.journal, identity: key.identity, notAfter: decided.deletedAt) {
            file.journal[index].decision = decision.rawValue
            if file.journal[index].title == nil { file.journal[index].title = title }
        } else {
            file.journal.append(DeletionLogEntry(kind: kind, entityId: decided.entityId,
                                                 deletedAt: decided.deletedAt, title: title,
                                                 decision: decision.rawValue))
        }
        if kind == Tombstone.Kind.profile.rawValue, let id = UUID(uuidString: entityId) {
            file.held.removeAll { $0.childId == id }
        }
        return write(file, code: code)
    }

    /// §6.4：`heldUntil ≤ now` 的項目，從本機清單移除並回傳（PR6b 後段接到期合成）。
    func takeDue(code: String, now: Date) -> [HeldTombstone] {
        guard var file = load(code: code) else { return [] }
        let due = file.held.filter { $0.isDue(at: now) }
        guard !due.isEmpty else { return [] }
        file.held.removeAll { $0.isDue(at: now) }
        guard write(file, code: code) else { return [] }
        return due
    }

    /// 橫幅關閉：這幾個鍵之後不再顯示。
    @discardableResult
    func markBannerSeen(_ keys: [DeletionKey], code: String) -> Bool {
        guard !keys.isEmpty, !code.isEmpty else { return false }
        var file = load(code: code) ?? StoredFile()
        let existing = Set(file.seenBanners)
        let fresh = keys.map(Self.bannerKey).filter { !existing.contains($0) }
        guard !fresh.isEmpty else { return true }
        file.seenBanners.append(contentsOf: fresh)
        return write(file, code: code)
    }

    /// 「只清除這台」、離開家庭、刪除整個家庭時一起清掉（§3.5、§3.6）。
    /// 唯一的呼叫點是 `MemberDeparture.clearLocalSyncState`。檔案不在就什麼都不做。
    func clear(code: String) {
        guard !code.isEmpty else { return }
        let url = fileURL(code: code)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: 讀

    /// `DecidedDeletions.<code>`。
    func decided(code: String) -> [DecidedDeletion] {
        load(code: code)?.decisions ?? []
    }

    /// 延遲清單的本機副本（權威在記錄上 ∪ 未發布的 journal；§6.3 每輪以記錄重建）。
    func held(code: String) -> [HeldTombstone] {
        load(code: code)?.held ?? []
    }

    func seenBanners(code: String) -> Set<String> {
        Set(load(code: code)?.seenBanners ?? [])
    }

    static func bannerKey(_ key: DeletionKey) -> String {
        "\(key.kind)|\(key.entityId)|\(key.second)"
    }

    // MARK: - 內部

    /// 決定的鍵對不上精確鍵時的退路（§6.4 到期重蓋時間戳之後，本機標記是重蓋後的 `now`，而摘要的鍵
    /// 是成員原始的 `deletedAt`）：同 (id, kind)、還沒決定、`deletedAt` 不晚於決定時標記的那一筆——
    /// 取最新的。`CreatorPublishPlanner.mergedDeletionLog` 對記錄上的紀錄用同一條規則。
    static func pendingIndex(in entries: [DeletionLogEntry], identity: String, notAfter limit: Date) -> Int? {
        var best: (index: Int, deletedAt: Date)?
        for (index, entry) in entries.enumerated()
        where entry.decision == nil && entry.key.identity == identity && entry.deletedAt <= limit {
            if let current = best, current.deletedAt >= entry.deletedAt { continue }
            best = (index, entry.deletedAt)
        }
        return best?.index
    }

    /// 鍵一律整秒（設計 §4.3）：建立時就把 `deletedAt` 取整秒，經 ISO8601 一來一回鍵不變。
    static func normalized(_ entry: DeletionLogEntry) -> DeletionLogEntry {
        var copy = entry
        copy.deletedAt = DeletionKey.wholeSecond(entry.deletedAt)
        copy.entityId = entry.entityId.uppercased()
        return copy
    }

    private struct StoredFile: Codable {
        var v: Int = 1
        var journal: [DeletionLogEntry] = []
        var decisions: [DecidedDeletion] = []
        var held: [HeldTombstone] = []
        var seenBanners: [String] = []
    }

    private func load(code: String) -> StoredFile? {
        guard !code.isEmpty,
              let data = try? Data(contentsOf: fileURL(code: code)), !data.isEmpty else { return nil }
        return try? JSONDecoder.snapshotDecoder.decode(StoredFile.self, from: data)
    }

    private func write(_ file: StoredFile, code: String) -> Bool {
        guard !code.isEmpty, let data = try? JSONEncoder.snapshotEncoder.encode(file) else { return false }
        do {
            try ensureDirectory()
            try StarEventOutbox.writeAtomicallyWithFsync(data, to: fileURL(code: code))
            return true
        } catch {
            // 失效方向由呼叫端決定：`record` 失敗 ⇒ 這一輪不合併（F3）；其餘只是下一輪再做一次。
            return false
        }
    }

    private func ensureDirectory() throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw StarEventOutboxError.directoryUnavailable(directory.path)
            }
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // 和 outbox 同一個保護等級：`.complete` 會讓鎖定狀態下的背景寫入失敗。
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: directory.path)
    }
}
