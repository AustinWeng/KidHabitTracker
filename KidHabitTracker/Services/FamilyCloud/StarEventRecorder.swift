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

/// §2.6／§4.8「已知殘留」（PR7）：`SelfWrittenStars.<code>`（UserDefaults）——
/// **這台自己最後寫進本機 store 的星星值**（childId → 三元組 cur／tot／clock）。
///
/// 用途只有一個：§4.8 判成「無法解釋」之後的出處判定。本機值和這裡**三元組全等**
/// ＝那筆「較新的本機值」是這台的同步機制自己寫的（殘留，不是別台鏡射來的）→
/// 直接採用重算值、清旗標、不出卡片；不等（或沒有記錄）→ 照舊記差異、走確認卡。
/// 這是規格指定的做法：**不能**用「沒有待套用事件就清旗標」——F18（同 Apple ID 的
/// 1.16 加扣星）正好就是一筆待套用事件都沒有的情況，那樣會靜默蓋掉 1.16 的星星。
///
/// 寫入點＝1.17 同步機制寫本機 store 星星的全部三處：
///   (a) 成員路線 `recalculateLocalStars` 覆寫之後；
///   (b) 建立者路線 `CreatorPublishCommit.applyStarsToLocalStore` 覆寫之後；
///   (c) §4.8 確認卡［以家庭資料為準］覆寫之後。
/// 三處都在 `context.save()` **成功之後**才記（rollback 的那一輪什麼都不記，
/// 記了會把「別台稍後鏡射來同一個值」誤判成自己寫的——R2 的方向錯誤）。
///
/// 編碼用預設的 `JSONEncoder`（Date ＝ Double，全精度）而不是 `snapshotEncoder`
/// （ISO8601 會截掉次秒）：時鐘差一微秒就不算「同一筆」，寧可多出一張卡片，
/// 也不能把別台的值誤判成自己寫的。
///
/// **開關關閉時從來沒有人寫過這個 key**：三個寫入點全部只在兩條新路線上。
/// 離開／清除（`MemberDeparture.clearLocalSyncState`）時清掉。
enum SelfWrittenStars {

    static func key(code: String) -> String { "SelfWrittenStars.\(code)" }

    static func load(code: String, in defaults: UserDefaults = .standard) -> [UUID: StarsValue] {
        guard !code.isEmpty, let data = defaults.data(forKey: key(code: code)),
              let decoded = try? JSONDecoder().decode([String: StarsValue].self, from: data)
        else { return [:] }
        var result: [UUID: StarsValue] = [:]
        for (raw, value) in decoded {
            guard let id = UUID(uuidString: raw) else { continue }
            result[id] = value
        }
        return result
    }

    /// merge：只更新這一輪真的寫過的小孩，其他小孩的出處保留。
    static func record(_ values: [UUID: StarsValue], code: String,
                       in defaults: UserDefaults = .standard) {
        guard !code.isEmpty, !values.isEmpty else { return }
        var merged = load(code: code, in: defaults)
        for (id, value) in values { merged[id] = value }
        var encodable: [String: StarsValue] = [:]
        for (id, value) in merged { encodable[id.uuidString] = value }
        guard let data = try? JSONEncoder().encode(encodable) else { return }
        defaults.set(data, forKey: key(code: code))
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }

    /// §4.8 出處判定：三元組全等（含 `starsUpdatedAt` 時鐘）才算自己寫的。
    static func isSelfWritten(local: StarsValue, recorded: StarsValue?) -> Bool {
        guard let recorded else { return false }
        return recorded == local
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

// MARK: - 匯入家庭資料的星星差異（§12 第 7 列交接項 (2)；SYNC_PR7_DESIGN.md §3.2）

/// 「匯入家庭資料」帶來的星星差異 → `import:` 事件（§4.2 事件表既定；
/// `StarEventLedger.familyImport` 在此之前沒有呼叫點）。
///
/// 匯入合併（newer-wins）可能改掉小孩的星星，或帶進伺服器基準 B 還沒有的小孩。
/// 這些差異若不記事件：下一輪同步前先加星時，V 對 B 沒有的小孩從 0 起算會蓋掉
/// 匯入值；成員路線更會被建立者端 (g) 中和成 0、星星永遠傳不出去。記成事件後走
/// 一般套用流程（V = B + δ），兩條路線都收斂到匯入後的值。
///
/// 開關關閉／1.16 家庭：`StarEventRecorder.record` 的第一行 `guard let session`
/// 就 return——一個位元都不寫，匯入行為與 1.16 逐字相同。
enum FamilyImportStarDelta {

    struct Delta: Equatable, Sendable {
        let child: UUID
        let dCur: Int
        let dTot: Int
    }

    /// `before`／`after`＝合併前後本機小孩的（目前星星, 累積星星）。
    /// 只回「值有變」的小孩；合併前不存在的小孩以 0/0 起算（匯入的新小孩帶整包星星）。
    /// 合併不會整批刪小孩，`before` 有、`after` 沒有的不處理。
    static func compute(before: [UUID: StarPair], after: [UUID: StarPair]) -> [Delta] {
        var deltas: [Delta] = []
        for (id, now) in after {
            let base = before[id] ?? StarPair(cur: 0, tot: 0)
            let dCur = now.cur - base.cur
            let dTot = now.tot - base.tot
            if dCur != 0 || dTot != 0 {
                deltas.append(Delta(child: id, dCur: dCur, dTot: dTot))
            }
        }
        // 決定性順序（測試與 outbox 檔序都好對）。
        return deltas.sorted { $0.child.uuidString < $1.child.uuidString }
    }

    struct StarPair: Equatable, Sendable {
        let cur: Int
        let tot: Int
    }

    /// 匯入前後各抓一次的快照。
    @MainActor
    static func stars(of profiles: [UserProfile]) -> [UUID: StarPair] {
        var map: [UUID: StarPair] = [:]
        for profile in profiles where profile.role == .child {
            map[profile.id] = StarPair(cur: profile.currentStars, tot: profile.totalStarsEarned)
        }
        return map
    }

    /// 逐筆記 `import:` 事件並 commit；回傳記錄筆數（診斷用）。
    ///
    /// 呼叫時機：`mergeRemote` **存檔成功之後**（merge 內部 save，失敗會 rollback＋rethrow，
    /// 不會走到這裡）。順序與一般變動點（record→改值→save→commit）相反，但語意等價：
    /// 這裡的「動作」（匯入合併）已持久化，事件寫進 outbox 即 commit；record 失敗時
    /// recorder 依既有規則把這批整筆丟棄（寧可少也不要幽靈加星），沒記到的差異由
    /// §4.8 的無法解釋差異卡兜底——方向安全，只是要家長確認。
    @MainActor
    @discardableResult
    static func recordAfterImport(before: [UUID: StarPair], after: [UUID: StarPair]) -> Int {
        let deltas = compute(before: before, after: after)
        guard !deltas.isEmpty else { return 0 }
        var recorded = 0
        for delta in deltas {
            let outcome = StarEventRecorder.shared.record { session in
                StarEvent.general(src: StarEventSource.familyImport(), child: delta.child,
                                  dCur: delta.dCur, dTot: delta.dTot,
                                  ep: session.epoch, by: session.by)
            }
            if outcome == .recorded { recorded += 1 }
        }
        StarEventRecorder.shared.commit()
        return recorded
    }
}
