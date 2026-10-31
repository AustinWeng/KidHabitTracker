import Foundation

// MARK: - 建立者路線的合併關卡（SYNC_1.17_SPEC.md §3.2 步驟 4；SYNC_PR6A_DESIGN.md §4）
//
// 切法同 PR3／PR4／PR5：**純函式做決策、薄殼做 I/O**。
//
//   MemberRecordStore.fetchMembers  ← 唯一碰 gateway 的一層（批次讀）
//   MemberMergeGate.prepare         ← nonisolated async：解碼＋過關卡（背景執行緒）
//   MemberMergeGate.evaluate        ← (a)–(h) 的純同步函式，這個檔案的本體
//   MemberMergeGate.fold            ← 依序疊好一條合併鏈，(i) 在迴圈第一行
//
// 這個檔案**沒有一行會在開關關閉時被執行**：唯一的呼叫端會是 `performCreatorSync`，
// 而建立者分流只在 `FamilySyncRoute.decide` 回 `.creator` 時才成立，`decide` 的第一行是
// `guard effectiveOn else { return .legacy }`。
//
// 九道關卡（§3.2 步驟 4）與它們在這個檔案裡的位置：
//
//   (a) 身分三者一致＋名單 status ─┐
//   (b) schemaV／isFromNewerApp   │
//   (c) epoch（內容照合、事件等確認）│
//   (d) 60 天時效（只擋 dataJSON） ├─ `evaluate`（純函式，可逐條單測）
//   (e) 時鐘夾到 modificationDate＋5 分鐘 │
//   (f) 再剝一次旅行四欄            │
//   (g) 星星群組中和               │
//   (h) 刪除偵測（6a 只算候選）    ─┘
//   (i) 再一次 mayStillMerge       ── `fold` 的迴圈第一行（呼叫端傳閉包進來）
//
// **失效方向**：每一道關卡擋下來的結果一律是「這一位這一輪不合併內容」，
// 而星星事件只有 (a)(b) 兩道會跟著丟（身分不對／看不懂的版本）。其餘關卡都讓事件照常
// 進候選清單——事件的結局由 `StarEventLedger.apply` 決定，關卡不自己加減星星（F1／F2）。

// MARK: - 刪除標記候選（(h)）

/// 成員記錄帶來、canonical 還沒有的刪除標記。
///
/// 6a 只算到「候選」為止：真正的「新刪除」判定（會不會殺掉本輪開始前的本機實體、
/// 有沒有被決定過、要不要延遲）與 vault、`PendingPublishJournal` 都在 6b。
struct CandidateTombstone: Sendable, Equatable, Hashable {
    var id: UUID
    /// `Tombstone.Kind` 的字串（template／reward／profile／assignment／level／growth／penalty）。
    var kind: String
    /// **已經過 (e) 夾限**的刪除時間。
    var deletedAt: Date
    /// 哪一位成員帶來的（PR7 的橫幅要顯示「誰刪的」）。
    var memberId: String
}

/// (h) 的「新刪除」判定介面。正式實作是 `CreatorDeletionDetector`（純函式，6b）；
/// `NoOpDeletionDetector` 留給只想驗合併與星星、不想有刪除紀錄的測試。
protocol CreatorDeletionDetecting: Sendable {
    /// - Parameters:
    ///   - preRound: **本輪開始前**（任何合併之前）的本機快照。之後才取的快照看不到被 canonical
    ///     殺掉的實體，成員發起的刪除會被誤判成「沒有新刪除」；衝突重試之間也不重取。
    ///   - canonical: 1.17.2（L4 後半）：這一次嘗試讀到、**還沒合併**的 canonical（`state.decoded.snapshot`）。
    ///     實體在 preRound ∪ canonical 裡找、時鐘也計入它——同一個 Apple ID 的另一台改過或新建、還沒鏡射到這台的
    ///     實體，合併鏈裡由 canonical 帶進來；只看 preRound 會記下假刪除、也會漏掉只在 canonical 有的真刪除。
    ///     nil＝不計（舊簽名的行為）。
    ///   - memberSnapshots: 合併鏈上的成員快照（`plan.chain.dropFirst()`，已夾時鐘、已中和）：鏈上任何一份比標記新，
    ///     合併時實體就復活（規則 2），偵測器的時鐘也取它們的最大值。
    ///   - known: (B) 的四個集合（journal／記錄上的紀錄／延遲清單／已決定），每一次 `build` 重組。
    ///   - localActivity: `SnapshotMergeService.localDiaryActivity(of:)`——小孩的 (A) 要和合併規則 2
    ///     判死結果一致，漏傳會把「只有日記有活動」的小孩記成刪除（假橫幅）。只算 preRound 那一份。
    func newDeletions(from candidates: [CandidateTombstone],
                      preRound: FamilySnapshotData,
                      canonical: FamilySnapshotData?,
                      memberSnapshots: [FamilySnapshotData],
                      known: KnownDeletions,
                      localActivity: [UUID: Date],
                      now: Date) -> [DetectedDeletion]
}

extension CreatorDeletionDetecting {
    /// 1.17.2 以前的簽名（只看 preRound）：轉呼叫 `canonical: nil, memberSnapshots: []`。既有測試的呼叫照常編譯；
    /// 產品碼的呼叫點一律傳 canonical 與合併鏈（`performCreatorSync`）。
    func newDeletions(from candidates: [CandidateTombstone],
                      preRound: FamilySnapshotData,
                      known: KnownDeletions,
                      localActivity: [UUID: Date],
                      now: Date) -> [DetectedDeletion] {
        newDeletions(from: candidates, preRound: preRound, canonical: nil, memberSnapshots: [],
                     known: known, localActivity: localActivity, now: now)
    }
}

/// 空實作：一筆都不回報（＝6a 的行為）。測試用。
struct NoOpDeletionDetector: CreatorDeletionDetecting {
    init() {}
    func newDeletions(from candidates: [CandidateTombstone],
                      preRound: FamilySnapshotData,
                      canonical: FamilySnapshotData?,
                      memberSnapshots: [FamilySnapshotData],
                      known: KnownDeletions,
                      localActivity: [UUID: Date],
                      now: Date) -> [DetectedDeletion] { [] }
}

// MARK: - 背景解碼的產物

/// 一筆成員記錄解碼之後、進關卡之前的樣子。
///
/// **`record` 的 `dataJSON`／`starEventsJSON` 已經清掉**：解過一次就不需要再留著那 200–300 KB，
/// 而且留著會讓「到底哪一份才是要合併的內容」有兩個答案。身分欄位（recordName、
/// creatorUserRecordName、memberId、familyCode）原樣保留，(a) 的三者一致驗證要用。
struct PreparedMember: Sendable {

    /// 身分欄位用的記錄本體（大欄位已清空）。
    var record: MemberRecordDTO
    var recordName: String
    var memberId: String?
    var recordChangeTag: String?
    var modificationDate: Date?
    var schemaV: Int64?
    var epoch: String?
    var state: String?
    var label: String?
    /// `SnapshotVersionProbe.version(of: dataJSON)`；**只有真的要解內容的那一輪才會有值**
    /// （探測要整份解析 JSON，absorbedTag 相同時連探測都不做，見 `decodePolicy`）。
    var snapshotVersion: Int?
    /// 原樣解出來的成員快照：**還沒夾時鐘、還沒剝旅行四欄、還沒中和星星**。
    var snapshot: FamilySnapshotData?
    /// 這一輪解到什麼程度（3a 的跳過判定，見 `MemberMergeGate.decodePolicy`）。
    var policy: MemberMergeGate.DecodePolicy
    /// 記錄上**有沒有** dataJSON。用來分辨「這一版已經吸收過所以不解」與
    /// 「記錄本來就沒有內容（`idle` 縮減）」——兩者的診斷不一樣。
    var hasRemoteContent: Bool
    var events: [StarEvent]
    /// 解碼過程的診斷（單筆事件解不開之類），**不含家庭代碼與 Apple ID**。
    var issues: [String]

    init(record: MemberRecordDTO,
         snapshotVersion: Int? = nil,
         snapshot: FamilySnapshotData? = nil,
         policy: MemberMergeGate.DecodePolicy,
         events: [StarEvent] = [],
         issues: [String] = []) {
        var stripped = record
        stripped.dataJSON = nil
        stripped.starEventsJSON = nil
        self.record = stripped
        self.recordName = record.recordName
        self.memberId = record.memberId
        self.recordChangeTag = record.recordChangeTag
        self.modificationDate = record.modificationDate
        self.schemaV = record.schemaV
        self.epoch = record.epoch
        self.state = record.state
        self.label = record.label
        self.snapshotVersion = snapshotVersion
        self.snapshot = snapshot
        self.policy = policy
        self.hasRemoteContent = record.dataJSON != nil
        self.events = events
        self.issues = issues
    }
}

// MARK: - MemberMergeGate

enum MemberMergeGate {

    // MARK: 常數

    /// (e)：時鐘夾到 `record.modificationDate` ＋ 5 分鐘（§3.2、F6）。
    static let clockSkewAllowance: TimeInterval = 300
    /// (d)：`dataJSON` 的時效。標記保留 180 天，所以 60 天的舊內容不會讓已刪資料復活（F7）。
    static let contentStaleDays = 60

    // MARK: 這一輪固定不變的東西

    struct Context: Sendable {

        /// 家庭代碼（(a) 的三者一致驗證要比對 `familyCode` 與 recordName 的前綴）。
        var code: String
        /// **建立者自己**的 userRecordName。nil／空 ＝ 這一輪一位都不合併（fail-closed）。
        ///
        /// `AppleIDRelation.resolvedName` 只有在值是 `__defaultOwner__` 時才會換成 `me`，
        /// 而成員記錄不是這台建的、伺服器一定回實名，所以不會把別人的記錄誤認成自己的。
        var me: String?
        /// 目前的 `extEpoch`（(c)）。
        var epoch: String
        var now: Date
        /// 這台寫得出來的 `schemaV`（(b)）。
        var thisSchemaV: Int64
        /// (g)：建立者本機的星星值，**含 `PendingChildDeletions` 裡的小孩**（他們還在 store 裡，
        /// 只是隱藏、不匯出；中和成本機值，合併時本機那一側才贏）。這裡沒有的小孩＝成員新建的，
        /// 星星群組中和成 0。
        ///
        /// **只給 (g) 用，不是 ledger 的 `knownChildIds`**：那一份從合併之後的匯出快照推
        /// （`CreatorRoundContent.knownChildIds`，不含 `PendingChildDeletions`）。兩個集合刻意不同：
        /// 等家長決定刪除的小孩要留在這裡（中和），卻不能算「已知」——V 沒有他的落點，
        /// 他的事件要留成 `heldForMissingChild`，不能套進 V、記進 A。
        var localStars: [UUID: StarsValue]
        /// (h)：canonical 已經有的刪除標記。
        var canonicalTombstones: Set<TombstoneKey>

        init(code: String,
             me: String?,
             epoch: String,
             now: Date,
             thisSchemaV: Int64 = MemberRecordPlanner.schemaVersion,
             localStars: [UUID: StarsValue],
             canonicalTombstones: Set<TombstoneKey> = []) {
            self.code = code
            self.me = me
            self.epoch = epoch
            self.now = now
            self.thisSchemaV = thisSchemaV
            self.localStars = localStars
            self.canonicalTombstones = canonicalTombstones
        }
    }

    /// 1.17.1 第二輪（H2）：(g) 中和用的星星。建立者本機有的照本機；本機**沒有**、但 B（含 `extStarsWritten`
    /// 暫存）或 vault 有的——建立者在這台刪掉、成員按［保留］寫回來的小孩——用 B（其次 vault 的 canonical 值）；
    /// 都沒有＝成員新建的，照舊 0（`neutralizingStars` 對查不到的小孩寫 0／0）。
    ///
    /// 以前一律 0：小孩復活時本機 store 先被合併成 0 顆，等 V 寫回之前 §4.8 的比對對象（B）對不上，
    /// 時鐘規則一改（不比時鐘）就會被判成無法解釋、不覆蓋，畫面停在 0。B 與 vault 的值都來自伺服器記錄
    /// （不是成員帶來的值），F1 的保證不變：成員記錄的星星值一格都進不來。
    static func neutralizationStars(local: [UUID: StarsValue],
                                    baseline: [UUID: StarsValue],
                                    vaulted: [UUID: StarsValue] = [:]) -> [UUID: StarsValue] {
        var stars = local
        for (id, value) in vaulted where stars[id] == nil { stars[id] = value }
        for (id, value) in baseline { stars[id] = local[id] ?? value }
        return stars
    }

    /// (h) 的標記鍵。同一個 (id, kind) 只看一次，`deletedAt` 不進鍵
    /// ——canonical 已經有這個標記就不是「成員帶來的新刪除」。
    struct TombstoneKey: Sendable, Hashable {
        var id: UUID
        var kind: String

        init(id: UUID, kind: String) {
            self.id = id
            self.kind = kind
        }

        init(_ snap: FamilySnapshotData.TombstoneSnap) {
            self.init(id: snap.id, kind: snap.kind)
        }
    }

    static func tombstoneKeys(of snapshot: FamilySnapshotData?) -> Set<TombstoneKey> {
        Set((snapshot?.tombstones ?? []).map(TombstoneKey.init))
    }

    /// 1.17.1 第二輪 L5：成員快照裡、canonical 還沒有的刪除標記筆數（以 (id, kind) 計）。名單還在 pending 時
    /// 建立者不合併這一位（`evaluate` 的 pending 那一條），這些刪除只在成員那台生效——成員狀態卡要講出筆數。
    static func unmergedDeletionCount(member: FamilySnapshotData, canonical: FamilySnapshotData?) -> Int {
        tombstoneKeys(of: member).subtracting(tombstoneKeys(of: canonical)).count
    }

    // MARK: 判決

    /// 擋下來的原因。**只帶代號**，不帶 recordName／memberId（前者含家庭代碼＝加入憑證，
    /// 後者是 Apple ID），比照 PR3 的 `AppConfigSwitch.redacted`。
    enum SkipReason: Sendable, Equatable {
        /// (a) 拿不到這台的 userRecordName → 這一輪誰都不合併。
        case identityUnknown
        /// (a) 三者不一致（搶名、灌垃圾記錄，F10）→ **整筆忽略，事件也丟**。
        case identityMismatch(String)
        /// (a) 名單上沒有這個 memberId（發現查詢還沒把他加進來）。
        case notInRoster
        /// (a) 還在等家長核准：只記「最後出現時間」，不合併、不收事件。
        case pendingApproval
        /// (a) 已被家長移除：名單一格都不動。
        case removed
        /// (b) 記錄比這台新 → 只略過這一位，提示更新。
        case needsUpgrade
        /// (d) `modificationDate` 超過 60 天：**只擋 dataJSON**，事件照常收。
        case staleContent
        /// 3a：`recordChangeTag == absorbedTag`，這一版的內容已經吸收過。事件照常收。
        case alreadyAbsorbed
        /// 記錄上沒有 dataJSON（`idle` 縮減之後的正常狀態）。事件照常收。
        case noContent
        /// dataJSON 在，但解不開（不是版本問題）。不合併、不覆寫，事件照常收。
        case undecodableContent

        /// 這一位這一輪「有出現過」嗎（名單要記 `lastSeenAt`）。
        ///
        /// 身分不對的不算（名單不該被別人的記錄推著動），已移除的也不算。
        var countsAsSighting: Bool {
            switch self {
            case .identityUnknown, .identityMismatch, .notInRoster, .removed: return false
            case .pendingApproval, .needsUpgrade, .staleContent,
                 .alreadyAbsorbed, .noContent, .undecodableContent: return true
            }
        }
    }

    /// 通過全部關卡的一位成員。
    struct MergedMember: Sendable {
        var memberId: String
        var recordName: String
        var recordChangeTag: String?
        var modificationDate: Date?
        var label: String?
        /// 已夾時鐘 (e)、已剝旅行四欄 (f)、已中和星星 (g) 的快照。
        var snapshot: FamilySnapshotData
        /// `serverSeenAt` 一律是**成員記錄的 `modificationDate`**，不是事件自己的 `at`（§4.4 I3）。
        var events: [DatedStarEvent]
        /// (c)：`epoch == extEpoch`。false ＝ 內容照常合併，事件由 ledger 丟進 `needsConfirmation`。
        var generationMatches: Bool
        /// (h)：成員標記 − canonical 標記。
        var candidateTombstones: [CandidateTombstone]
    }

    /// `FamilySnapshotData` 不是 `Equatable`，所以判決本身不做 `Equatable`；
    /// 測試比的是 `skipReason`／`events`／`mergedSnapshot` 這幾個可比的面。
    enum Verdict: Sendable {
        /// 內容合併＋事件套用。
        case merge(MergedMember)
        /// 內容不合併、事件照常進候選（(c) 舊世代不走這裡——舊世代是 `.merge`）。
        case eventsOnly(events: [DatedStarEvent], reason: SkipReason)
        /// 整筆忽略（事件也丟）。
        case skip(reason: SkipReason)

        var isMerge: Bool { if case .merge = self { return true }; return false }

        var mergedSnapshot: FamilySnapshotData? {
            if case .merge(let m) = self { return m.snapshot }
            return nil
        }

        var merged: MergedMember? {
            if case .merge(let m) = self { return m }
            return nil
        }

        /// `.skip` 是 nil（事件被丟掉），其餘是這一位貢獻的候選事件。
        var events: [DatedStarEvent] {
            switch self {
            case .merge(let m): return m.events
            case .eventsOnly(let events, _): return events
            case .skip: return []
            }
        }

        /// `.merge` 是 nil。
        var skipReason: SkipReason? {
            switch self {
            case .merge: return nil
            case .eventsOnly(_, let reason), .skip(let reason): return reason
            }
        }
    }

    // MARK: - 步驟 3a：這一筆要解到什麼程度

    /// 解碼的深度。整筆跳過是效能的主力，也是最容易造成星星遲到的坑（設計 §2 步驟 3a）。
    enum DecodePolicy: Sendable, Equatable {
        /// 內容與事件都解。
        case full
        /// 只解 `starEventsJSON`：`recordChangeTag == absorbedTag`，內容上一輪已經吸收過。
        ///
        /// **事件照常解**：上一輪可能因為 `refusedAtCapacity`／`heldForMissingChild`
        /// 把事件留下來沒套用，整筆跳過的話要等成員 30 天後的強制重寫才會再被看到。
        case eventsOnly
        /// 整筆跳過（連事件都不解）。
        case none
    }

    /// `state == idle` ＋ 沒有事件 → 整筆跳過；`recordChangeTag == absorbedTag` → 只解事件。
    ///
    /// 規格說 `idle` 可以整筆跳過（`idle` 的成立條件本來就含「沒有未決事件」），
    /// 這裡**多加一道 `starEventsJSON == nil` 的保險**：萬一某台裝置寫出了帶事件的 idle 記錄，
    /// 失效方向是「多解一份 150 B × 100 筆的 JSON」，而不是「這些星星永遠讀不到」（F2）。
    static func decodePolicy(for dto: MemberRecordDTO, roster: FamilyRoster) -> DecodePolicy {
        if dto.state == MemberRecordState.idle && dto.starEventsJSON == nil { return .none }
        if dto.dataJSON == nil { return .eventsOnly }
        if let tag = dto.recordChangeTag, !tag.isEmpty,
           roster.absorbedTag(recordName: dto.recordName) == tag { return .eventsOnly }
        return .full
    }

    /// 解碼（沒有任何判斷，判斷全在 `evaluate`）。
    static func decode(_ dto: MemberRecordDTO,
                       policy: DecodePolicy,
                       decoder: JSONDecoder = MemberRecordCoder.decoder) -> PreparedMember {
        guard policy != .none else {
            return PreparedMember(record: dto, policy: .none)
        }
        let decodedEvents = StarEvent.decodeList(dto.starEventsJSON, decoder: decoder)
        guard policy == .full, let data = dto.dataJSON else {
            return PreparedMember(record: dto, policy: .eventsOnly,
                                  events: decodedEvents.events, issues: decodedEvents.issues)
        }
        // 版本探測一定要在完整解碼**之前**：synthesized Codable 會把不認識的欄位靜默丟掉，
        // v5 用 v4 解會「成功」，再以 v4 格式合併回去就把新欄位弄丟了（`SnapshotVersionProbe`）。
        let version = SnapshotVersionProbe.version(of: data)
        var issues = decodedEvents.issues
        var snapshot: FamilySnapshotData?
        if version.map({ $0 <= FamilySnapshotData.currentVersion }) ?? true {
            snapshot = try? decoder.decode(FamilySnapshotData.self, from: data)
            if snapshot == nil { issues.append("dataJSON: 解碼失敗，這一位這一輪不合併內容") }
        }
        return PreparedMember(record: dto, snapshotVersion: version, snapshot: snapshot,
                              policy: .full, events: decodedEvents.events, issues: issues)
    }

    // MARK: - (a)–(h)：九道關卡的純函式部分

    static func evaluate(_ prepared: PreparedMember,
                         roster: FamilyRoster,
                         in ctx: Context) -> Verdict {

        // ---- (a) 身分三者一致 ＋ 名單 status ---------------------------------
        let memberId: String
        switch MemberRecordPlanner.verifyIdentity(record: prepared.record, code: ctx.code, me: ctx.me) {
        case .unknownSelf:
            return .skip(reason: .identityUnknown)
        case .mismatch(let reason):
            return .skip(reason: .identityMismatch(reason))
        case .ok(let id):
            memberId = id
        }
        guard let status = roster.status(memberId: memberId) else { return .skip(reason: .notInRoster) }
        switch status {
        case MemberRosterStatus.removed:
            return .skip(reason: .removed)
        case MemberRosterStatus.active:
            break
        default:
            // pending（或任何不認識的 status）：只記「最後出現時間」，不合併、不收事件。
            return .skip(reason: .pendingApproval)
        }

        // ---- (b) schemaV／isFromNewerApp ------------------------------------
        // 兩道各自獨立：`schemaV` 是記錄層級的版本（不必解 JSON、`.eventsOnly` 那條路也看得到），
        // `snapshotVersion` 是 dataJSON 自己的版本。任一比這台新 → 只略過這一位，**事件也不收**
        // （看不懂的版本寫出來的事件，欄位語意也可能不一樣）。
        if let schemaV = prepared.schemaV, schemaV > ctx.thisSchemaV {
            return .skip(reason: .needsUpgrade)
        }
        if let version = prepared.snapshotVersion, version > FamilySnapshotData.currentVersion {
            return .skip(reason: .needsUpgrade)
        }

        // 這一位貢獻的候選事件。年齡一律以伺服器時間為準（§4.4 I3）：
        // `modificationDate` 缺（理論上不會，CloudKit 一定會寫）時用 `now`——
        // 失效方向選「當成剛看到」而不是「當成很舊」，不然這些星星會被當成過期丟掉（F2）。
        let seenAt = prepared.modificationDate ?? ctx.now
        let events = prepared.events.map { DatedStarEvent(event: $0, serverSeenAt: seenAt) }

        // ---- (c) epoch ------------------------------------------------------
        // **內容照常合併**，事件照常進候選：`ep != epoch` 的事件由 `StarEventLedger.apply`
        // 自己丟進 `needsConfirmation`（§4.6）。關卡不做任何事件過濾——在 ledger 外面自己
        // 篩事件，正是 F1／F17 最容易出現的地方。
        let generationMatches = (prepared.epoch ?? "") == ctx.epoch

        // ---- (d) 60 天時效（只擋 dataJSON） ----------------------------------
        let age = ctx.now.timeIntervalSince(prepared.modificationDate ?? .distantPast)
        if age > Double(contentStaleDays) * 86_400 {
            return .eventsOnly(events: events, reason: .staleContent)
        }
        guard prepared.policy == .full else {
            // 3a 的兩種「不解內容」：這一版已經吸收過（tag 相同），或記錄本來就沒有 dataJSON
            //（`idle` 縮減之後的正常狀態）。兩種都不是錯誤，事件照常收。
            return .eventsOnly(events: events,
                               reason: prepared.hasRemoteContent ? .alreadyAbsorbed : .noContent)
        }
        guard let raw = prepared.snapshot else {
            return .eventsOnly(events: events,
                               reason: prepared.hasRemoteContent ? .undecodableContent : .noContent)
        }

        // ---- (e) 時鐘夾限 ----------------------------------------------------
        // 約 20 個 Date 欄位（`SnapshotSchema.swift:176-320`）逐欄重建，實作只有一份：
        // `MemberSnapshotCodec.clampingTimestamps`（成員端寫入時夾 now＋5 分鐘走同一支）。
        // **語意日期刻意不夾**：實例 `date`、成長紀錄 `date`、生日、`lastCompletedDate`、
        // `lastDailyBonusDate`——夾它們等於竄改資料本身。
        let limit = seenAt.addingTimeInterval(clockSkewAllowance)
        var snapshot = MemberSnapshotCodec.clampingTimestamps(raw, to: limit)

        // ---- (f) 再剝一次旅行四欄（F12） --------------------------------------
        // 成員端寫入時已經剝過一次，這裡是第二道：成員搶不走旅行共享的 owner。
        snapshot = snapshot.strippingTravelShare()

        // ---- (g) 星星群組中和（星星只走事件，F1） -------------------------------
        snapshot = MemberSnapshotCodec.neutralizingStars(snapshot, to: ctx.localStars)

        // ---- (h) 刪除偵測：6a 只算候選 ----------------------------------------
        let candidates = (snapshot.tombstones ?? [])
            .filter { !ctx.canonicalTombstones.contains(TombstoneKey($0)) }
            .map { CandidateTombstone(id: $0.id, kind: $0.kind, deletedAt: $0.deletedAt, memberId: memberId) }

        return .merge(MergedMember(memberId: memberId,
                                   recordName: prepared.recordName,
                                   recordChangeTag: prepared.recordChangeTag,
                                   modificationDate: prepared.modificationDate,
                                   label: prepared.label,
                                   snapshot: snapshot,
                                   events: events,
                                   generationMatches: generationMatches,
                                   candidateTombstones: candidates))
    }

    // MARK: - 背景解碼＋過關卡

    /// 一筆評估過的成員記錄。
    struct Evaluation: Sendable {
        var memberId: String?
        var recordName: String
        var recordChangeTag: String?
        var modificationDate: Date?
        var label: String?
        var issues: [String]
        var verdict: Verdict
    }

    /// 疊合順序＝`modificationDate` 由舊到新（§3.2 步驟 4）。
    ///
    /// 加法可交換，但**內容仲裁是最後寫入者勝，順序會影響結果**，所以順序必須是決定性的：
    /// 同一個 `modificationDate` 時再比 `memberId`，還相同再比 recordName。
    static func ordered(_ dtos: [MemberRecordDTO]) -> [MemberRecordDTO] {
        dtos.sorted { lhs, rhs in
            let left = lhs.modificationDate ?? .distantPast
            let right = rhs.modificationDate ?? .distantPast
            if left != right { return left < right }
            let leftId = lhs.memberId ?? ""
            let rightId = rhs.memberId ?? ""
            if leftId != rightId { return leftId < rightId }
            return lhs.recordName < rhs.recordName
        }
    }

    /// **SE-0338 之後，`nonisolated` 的 async 函式不繼承呼叫端的 actor**，所以整段
    /// （JSON 解碼、SHA-256、約 20 個 Date 欄位的重建、星星中和）都在 generic executor 上跑，
    /// 不占主執行緒——`CloudKitSyncService` 整個類別是 `@MainActor`，三位成員各 200–300 KB
    /// 的解碼如果在主執行緒，回前景一定掉影格（設計 §6.1）。
    ///
    /// **回來之後、疊合之前，呼叫端一定要再 `mayStillMerge` 一次**（每多一個 await 就多一段
    /// 重入窗口，F15）——`fold` 的第一行就在做這件事。
    nonisolated static func prepare(_ dtos: [MemberRecordDTO],
                                    roster: FamilyRoster,
                                    in ctx: Context) async -> [Evaluation] {
        ordered(dtos).map { dto in
            let prepared = decode(dto, policy: decodePolicy(for: dto, roster: roster))
            return Evaluation(memberId: prepared.memberId,
                              recordName: prepared.recordName,
                              recordChangeTag: prepared.recordChangeTag,
                              modificationDate: prepared.modificationDate,
                              label: prepared.label,
                              issues: prepared.issues,
                              verdict: evaluate(prepared, roster: roster, in: ctx))
        }
    }

    // MARK: - 疊合（(i) 在迴圈第一行）

    /// 這一輪真的合併進來的一位（名單要寫 `absorbedTag`／`lastMergedAt`）。
    struct AbsorbedMember: Sendable, Equatable {
        var memberId: String
        var recordChangeTag: String?
        /// 成員自己取的暱稱（§2.4）。PR7 驗收必修 3：合併過內容的那一輪也要把暱稱帶上名單——
        /// 一直有新修改的成員每一輪都是 absorbed、走不到 `sighted`，改過的暱稱會永遠上不了名單。
        var label: String? = nil
        /// 1.17.1 第二輪（M12）：記錄的 `modificationDate`（名單的 `lastSeenAt` 記它，不記讀到的時間）。
        var modificationDate: Date? = nil
    }

    /// 這一輪「有看到記錄」的一位（名單只更新 `lastSeenAt`／`label`／`recordName`）。
    struct SightedMember: Sendable, Equatable {
        var memberId: String
        var recordName: String
        var label: String?
        /// 1.17.1 第二輪（M12）：記錄的 `modificationDate`（名單的 `lastSeenAt` 記它，不記讀到的時間）。
        var modificationDate: Date? = nil
    }

    /// 被擋下來的一位。**不要整包丟進 log**：`memberId` 是 Apple ID、recordName 含家庭代碼。
    struct SkipNote: Sendable, Equatable {
        var memberId: String?
        var recordName: String
        var reason: SkipReason
    }

    /// 疊好、但**還沒 apply** 的一輪合併。呼叫端拿它去做三件事，而且只做一次：
    /// `mergeRemoteChain(chain)` 一次、`StarEventLedger.apply(candidates + 自己的 outbox)` 一次、
    /// 名單依 `sighted`／`absorbed` 更新一次。
    struct MergePlan: Sendable {
        /// `[canonical] + 通過關卡的成員快照`（依 `modificationDate` 由舊到新）。
        var chain: [FamilySnapshotData] = []
        /// 成員帶來的候選事件（**不含**建立者自己的 outbox，那一份由呼叫端補上 `serverSeenAt = now`）。
        var candidates: [DatedStarEvent] = []
        var absorbed: [AbsorbedMember] = []
        var sighted: [SightedMember] = []
        var candidateTombstones: [CandidateTombstone] = []
        var skipped: [SkipNote] = []
        /// (c)：這一輪有舊世代成員（事件會落在 `needsConfirmation`，PR7 出卡片）。
        var oldGenerationMemberIds: [String] = []
        /// 解碼診斷（每一位的 `issues` 串起來）。
        var issues: [String] = []
        /// (i) 中途停手：代碼換了／家庭沒了／這一輪被取消。**這一輪不要寫任何東西**。
        var stoppedEarly = false

        /// 合併進鏈的成員數（canonical 不算）。
        var mergedCount: Int { absorbed.count }

        func skipNotes(_ reason: SkipReason) -> [SkipNote] { skipped.filter { $0.reason == reason } }
    }

    /// 依序疊好一條合併鏈，最後由呼叫端 **apply 一次**。
    ///
    /// - Parameter mayStillMerge: (i)。**迴圈的第一行**就呼叫它：代碼換了、家庭被刪了、
    ///   這一輪被取消時立刻 `break`（`fold` 之前有一次 `await`，之後每一圈都可能被重入，F15）。
    ///   回 false 之後 `stoppedEarly` 為真，呼叫端這一輪什麼都不要寫。
    static func fold(_ evaluations: [Evaluation],
                     canonical: FamilySnapshotData?,
                     mayStillMerge: () -> Bool) -> MergePlan {
        var plan = MergePlan()
        if let canonical { plan.chain.append(canonical) }
        for evaluation in evaluations {
            guard mayStillMerge() else { plan.stoppedEarly = true; break }   // (i)
            plan.issues.append(contentsOf: evaluation.issues)
            switch evaluation.verdict {
            case .merge(let member):
                plan.chain.append(member.snapshot)
                plan.candidates.append(contentsOf: member.events)
                plan.candidateTombstones.append(contentsOf: member.candidateTombstones)
                // `absorbed` 自己會把 `lastSeenAt` 一起更新，所以合併過的不必再進 `sighted`。
                plan.absorbed.append(AbsorbedMember(memberId: member.memberId,
                                                    recordChangeTag: member.recordChangeTag,
                                                    label: member.label,
                                                    modificationDate: member.modificationDate))
                if !member.generationMatches { plan.oldGenerationMemberIds.append(member.memberId) }
            case .eventsOnly(let events, let reason):
                plan.candidates.append(contentsOf: events)
                appendSighting(&plan, evaluation, reason)
            case .skip(let reason):
                appendSighting(&plan, evaluation, reason)
            }
        }
        return plan
    }

    private static func appendSighting(_ plan: inout MergePlan,
                                       _ evaluation: Evaluation,
                                       _ reason: SkipReason) {
        plan.skipped.append(SkipNote(memberId: evaluation.memberId,
                                     recordName: evaluation.recordName,
                                     reason: reason))
        guard reason.countsAsSighting, let memberId = evaluation.memberId else { return }
        plan.sighted.append(SightedMember(memberId: memberId,
                                          recordName: evaluation.recordName,
                                          label: evaluation.label,
                                          modificationDate: evaluation.modificationDate))
    }
}
