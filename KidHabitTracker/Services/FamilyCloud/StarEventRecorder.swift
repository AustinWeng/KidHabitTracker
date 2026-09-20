import Foundation

// MARK: - 星星事件記錄器（SYNC_1.17_SPEC.md §4.2「記錄方式與隔離」；PR4 設計 §3）
//
// 每個星星變動點（§4.2 的表格、設計 §1 的逐點清查）在改 model 之前呼叫一次 `record`，
// 事件同步寫進 outbox（含 fsync）。**寫入失敗就不改星星**（§4.2「原子性」）。
//
// ## 開關關閉時什麼都不做的論證
//
// `session == nil` ＝ 未啟用。`record` 的第一行就是 `guard let session else { return .notRecording }`，
// 所以開關關閉時：不建事件、不呼叫 `Date()`、不算 SHA-1、不碰檔案系統，只有一次 optional 檢查。
// 事件的建構放在 closure 裡（而不是一堆參數）就是為了這件事——closure 不會被呼叫。
//
// `session` 只有兩個來源，兩個都要求「已啟用」：
//   1. `prime()`：讀 UserDefaults 的 `MemberSyncState.<code>`（§2.6）。1.16 從來沒有人寫過
//      這個 key，所以升級上來的裝置一定是 nil。
//   2. `activate(...)`：由 `performSync` 在算出 `AppConfigSwitch.effectiveOn` 與
//      `FamilySyncRoute`（都是 PR3 的東西，`.legacy` 時一律不啟用）之後呼叫，呼叫點在 PR5／PR6a。
// 開關關閉 → route 是 `.legacy` → 沒有人呼叫 `activate` → `session` 永遠 nil → 星星行為完全等同 1.16。
//
// ## 兩階段提交（設計 §3.4）
//
//   1. `record()`     → 寫入 `st="p"`，fsync      ← 失敗就不改星星
//   2. PointsService 改 model
//   3. `try modelContext.save()`
//        成功 → `commit()`   （這次交易的 id 全改成 `c`）
//        失敗 → `discard()`  （這次交易的 id 移除）
//   4. **只有 `st == "c"` 的事件**會被送去成員記錄、才會進重算
//   5. 下次啟動時還留著的 `p`：丟掉（`prime()` 做）——代表上次在第 2、3 步之間被殺掉，
//      model 也沒存檔，兩邊都沒發生，一致。
//
// 反方向（outbox 寫成功、`save()` 失敗）如果不處理，就會有「事件送出去了、這台的動作其實
// 沒發生」的幽靈加星。這是規格 §4.2 沒有規範、設計 §3.4 補上的那一條。

/// §2.6 的 `MemberSyncState.<code>`（UserDefaults）。
///
/// PR4 只用到「上一輪看到的 epoch／by／是否已啟用」三件事，讓冷啟動到第一輪 `performSync`
/// 之間的星星變動也記得到事件（設計 §3.2：這段空窗是 F2 最大的來源）。
/// 權威值在成員記錄的 `activation`；§6 的檢視狀態由 PR5 補進同一個結構。
struct MemberSyncState: Codable, Sendable, Equatable {

    var epoch: String
    var generation: Int
    /// memberId，建立者是 `StarEvent.creatorAuthor`。
    var by: String
    /// `FamilySyncRoute.diagnosticName`（`creator`／`member`）。
    var role: String
    /// 成員是否已完成 §6 檢視、這台是否真的在記錄事件。
    var activated: Bool

    init(epoch: String, generation: Int = 0, by: String, role: String, activated: Bool) {
        self.epoch = epoch
        self.generation = generation
        self.by = by
        self.role = role
        self.activated = activated
    }

    static func key(code: String) -> String { "MemberSyncState.\(code)" }

    static func load(code: String, in defaults: UserDefaults = .standard) -> MemberSyncState? {
        guard !code.isEmpty, let data = defaults.data(forKey: key(code: code)) else { return nil }
        return try? JSONDecoder().decode(MemberSyncState.self, from: data)
    }

    func save(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key(code: code))
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }
}

/// §2.6 的 `UnexplainedStars.<code>`（UserDefaults）：§4.8「無法解釋的本機星星差異」。
///
/// 純粹是 `[小孩 id: UnexplainedStarDiff]` 的持久化，判定本身在 `StarEventLedger`
/// （`isUnexplained`／`needsConfirmation`），生產端在 `CloudKitSyncService` 的 ⑥a 重算，
/// 消費端（確認卡）在第 7 個 PR。
///
/// **開關關閉時從來沒有人寫過這個 key**：唯一的寫入點在成員／建立者路線的重算，
/// 而那一段在 `.legacy` 路線連呼叫都不會發生。
enum UnexplainedStarStore {

    static func key(code: String) -> String { "UnexplainedStars.\(code)" }

    static func load(code: String, in defaults: UserDefaults = .standard) -> [UUID: UnexplainedStarDiff] {
        guard !code.isEmpty, let data = defaults.data(forKey: key(code: code)),
              let decoded = try? JSONDecoder.snapshotDecoder.decode([String: UnexplainedStarDiff].self,
                                                                    from: data)
        else { return [:] }
        var result: [UUID: UnexplainedStarDiff] = [:]
        for (raw, diff) in decoded {
            guard let id = UUID(uuidString: raw) else { continue }
            result[id] = diff
        }
        return result
    }

    /// 空字典就把 key 移掉，不留一筆空紀錄。
    static func save(_ diffs: [UUID: UnexplainedStarDiff], code: String,
                     in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        guard !diffs.isEmpty else { return clear(code: code, in: defaults) }
        var encodable: [String: UnexplainedStarDiff] = [:]
        for (id, diff) in diffs { encodable[id.uuidString] = diff }
        guard let data = try? JSONEncoder.snapshotEncoder.encode(encodable) else { return }
        defaults.set(data, forKey: key(code: code))
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }
}

@MainActor
@Observable
final class StarEventRecorder {

    static let shared = StarEventRecorder()

    /// 已啟用時的三件事：家庭代碼、這一世代的 extEpoch、事件的作者。
    struct Session: Sendable, Equatable {
        var code: String
        var epoch: String
        /// memberId；建立者是 `StarEvent.creatorAuthor`。
        var by: String
        /// §6.3：只存在這台的小孩（捨棄清單裡 `kind = profile` 的那些）。他不同步，
        /// 所以他的星星變動**不產生事件**——事件送出去沒有對應的小孩可以套用。
        /// 預設空集合，建立者路線與既有呼叫點一個字都不用改。
        var excludedChildIds: Set<UUID> = []

        init(code: String, epoch: String, by: String, excludedChildIds: Set<UUID> = []) {
            self.code = code
            self.epoch = epoch
            self.by = by
            self.excludedChildIds = excludedChildIds
        }
    }

    /// **nil ＝ 未啟用**（開關關閉、還沒 priming、route 是 `.legacy`／`.halted*`／`.waiting*`、
    /// 或成員還沒完成 §6 檢視）。
    private(set) var session: Session?

    /// 最近一次寫入失敗的說明（畫面拿去顯示，卡片本體在 PR7）。成功時清成 nil。
    private(set) var lastFailure: String?

    /// 這次交易（上一次 `commit()`／`discard()` 之後算起）有沒有任何一筆寫入失敗。
    /// 呼叫端在改完 model、存檔之前檢查：為真就整個放棄這次操作。
    private(set) var transactionFailed = false

    enum Outcome: Sendable, Equatable {
        /// 未啟用。**呼叫端要照常改星星**（1.16 行為）。
        case notRecording
        case recorded
        /// 寫入失敗。**呼叫端要中止這次變動，星星不能改。**
        case failed
    }

    var isRecording: Bool { session != nil }

    /// 這次交易已經寫進 outbox、還沒 commit 的事件 id。
    private(set) var openTransaction: [UUID] = []

    private var outbox: StarEventOutbox
    private var defaults: UserDefaults
    private var deferredCommitScheduled = false

    init(outbox: StarEventOutbox = .default(), defaults: UserDefaults = .standard) {
        self.outbox = outbox
        self.defaults = defaults
    }

    /// 測試與後續 PR 的注入點。正式路徑用 `init` 的預設值。
    func configure(outbox: StarEventOutbox, defaults: UserDefaults? = nil) {
        self.outbox = outbox
        if let defaults { self.defaults = defaults }
        openTransaction = []
        transactionFailed = false
        lastFailure = nil
    }

    // MARK: - 記錄

    /// **第一行就 return 是整個 PR 的行為保證。**
    ///
    /// `.notRecording` 和 `.recorded` 都要繼續改星星，只有 `.failed` 要中止，所以變動點寫成：
    /// ```swift
    /// guard StarEventRecorder.shared.record({ … }) != .failed else { return … }
    /// ```
    @discardableResult
    func record(_ make: (Session) -> StarEvent) -> Outcome {
        guard let session else { return .notRecording }   // ← 鐵則：未啟用時一個位元都不寫
        let event = make(session)
        // §6.3：只在這台的小孩不同步，他的星星照 1.16 在本機加減，但不產生事件
        // （`.notRecording` 的語意就是「呼叫端照常改星星」）。
        guard !session.excludedChildIds.contains(event.child) else { return .notRecording }
        do {
            try outbox.appendPending(event, code: session.code, epoch: session.epoch)
            openTransaction.append(event.id)
            lastFailure = nil
            scheduleDeferredCommit()
            return .recorded
        } catch {
            transactionFailed = true
            lastFailure = Self.failureMessage
            print("[StarEvents] outbox 寫入失敗：\(error)")
            return .failed
        }
    }

    /// 本機 store 存檔成功之後呼叫。
    /// 這次交易中只要有任何一筆失敗，**一律改成丟棄**——不留半套，寧可少也不要幽靈加星。
    func commit() {
        let ids = openTransaction
        let failed = transactionFailed
        openTransaction = []
        transactionFailed = false
        guard let session, !ids.isEmpty else { return }
        do {
            if failed {
                try outbox.discard(ids: Set(ids), code: session.code)
            } else {
                try outbox.commit(ids: Set(ids), code: session.code)
            }
        } catch {
            print("[StarEvents] outbox commit 失敗：\(error)")
        }
    }

    /// 存檔失敗或使用者回捲時呼叫：這次交易寫下的事件整批移除。
    func discard() {
        let ids = openTransaction
        openTransaction = []
        transactionFailed = false
        guard let session, !ids.isEmpty else { return }
        do {
            try outbox.discard(ids: Set(ids), code: session.code)
        } catch {
            print("[StarEvents] outbox discard 失敗：\(error)")
        }
    }

    /// 安全網：變動點忘了呼叫 `commit()` 時，事件會一直停在 `p`、永遠送不出去，
    /// 下一輪重算就把那些星星抹掉（F2）。所以每次 `record` 都排一個「本回合結束後」
    /// 的延遲 commit。明確的 `discard()` 是同步執行的，一定跑在它前面。
    private func scheduleDeferredCommit() {
        guard !deferredCommitScheduled else { return }
        deferredCommitScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.deferredCommitScheduled = false
            self.commit()
        }
    }

    // MARK: - 啟用狀態

    /// App 啟動時呼叫（`KidHabitTrackerApp.init()`），**只讀 UserDefaults**：不等網路、
    /// 不碰 CloudKit、不增加啟動延遲。
    ///
    /// 沒有這一步，冷啟動到第一輪 `performSync` 之間的加星完全沒有事件，下一輪重算
    /// （V ＝ canonical ＋ Σ事件）會把它們整個抹掉——設計 §6.2 列為星星遺失的第一名。
    func prime(code: String? = nil) {
        let code = code ?? defaults.string(forKey: "familyCode") ?? ""
        guard !code.isEmpty,
              let state = MemberSyncState.load(code: code, in: defaults),
              state.activated, !state.epoch.isEmpty, !state.by.isEmpty else {
            session = nil
            return
        }
        session = Session(code: code, epoch: state.epoch, by: state.by)
        openTransaction = []
        transactionFailed = false
        // 上次在「寫 outbox」與「存檔」之間被殺掉留下的 pending：兩邊都沒發生，丟掉。
        if let dropped = try? outbox.dropPending(code: code), !dropped.isEmpty {
            print("[StarEvents] 啟動時丟掉 \(dropped.count) 筆未確認事件（上次存檔沒完成）")
        }
    }

    /// 由 `performSync` 在算出 `effectiveOn` 與 `FamilySyncRoute` 之後呼叫（呼叫點在 PR5／PR6a）。
    ///
    /// - Parameter clearingOutbox: 成員啟用（§6.2 第 4 步）與換世代（§6.5）時是 true，
    ///   把舊世代的事件清掉，避免被誤送（§4.2）。**平常一律 false**：事件要留到被套用
    ///   或決定為止（§4.4 I5）。
    func activate(_ session: Session, generation: Int = 0, role: String = "member",
                  clearingOutbox: Bool = false) {
        if clearingOutbox {
            try? outbox.clear(code: session.code)
        }
        self.session = session
        openTransaction = []
        transactionFailed = false
        MemberSyncState(epoch: session.epoch, generation: generation, by: session.by,
                        role: role, activated: true)
            .save(code: session.code, in: defaults)
    }

    /// 開關關掉、kill switch、被移出家庭、角色不再是建立者或成員時呼叫。
    /// **不清空 outbox**：已經產生的事件要留到被套用或決定為止（§4.4 I5）。
    func deactivate(code: String? = nil) {
        let code = code ?? session?.code
        session = nil
        openTransaction = []
        transactionFailed = false
        guard let code, !code.isEmpty else { return }
        if var state = MemberSyncState.load(code: code, in: defaults) {
            state.activated = false
            state.save(code: code, in: defaults)
        }
    }

    /// 還沒送出去的事件（只有 committed 的算數）。PR5 的成員記錄寫入會用它。
    func pendingEvents() -> [StarEvent] {
        guard let session else { return [] }
        return outbox.committedEvents(code: session.code)
    }

    static let failureMessage = String(localized: "星星紀錄寫入失敗，這次變更沒有生效，請再試一次。")
}
