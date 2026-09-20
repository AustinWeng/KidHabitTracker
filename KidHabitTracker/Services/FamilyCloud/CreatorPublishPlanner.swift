import Foundation

// MARK: - 建立者路線的步驟 5、6（SYNC_1.17_SPEC.md §3.2、§4.3、§4.6、§4.7、§2.3；SYNC_PR6A_DESIGN.md §2、§5、§6.3）
//
// 這個檔案是**純函式**：不碰 CloudKit、不碰 SwiftData、不碰 UserDefaults、不碰檔案系統，
// 也不是 `@MainActor`。衝突重試就是「拿較新的伺服器記錄再算一次」，所以整段必須能重算，
// 而且重算的結果只由輸入決定。
//
//   步驟 2  `CreatorServerState`     從**這一次要寫入的那筆伺服器記錄**算出 B、ext、epoch
//                                    （§4.6 還原、§4.7 偵測都在這裡）
//   步驟 5  `CreatorPublishPlanner.plan`  V ＝ B ＋ Σδ（`StarEventLedger.apply` 一次）
//   步驟 6  同上                      匯出覆寫星星、更新 ext、產生**一份** fields
//
// **這個檔案不自己加減星星。** 加減法只有 `StarEventLedger.apply` 一個實作；
// 在 ledger 外面自己算，正是 F1（重複加星）最容易出現的地方。

// MARK: - §2.3 的容量階梯

/// 整筆記錄（dataJSON ＋ 全部 ext 欄位）超過門檻時依序縮小的預算。
///
/// 規格 §2.3：① 刪除紀錄縮 14 天 → ② A 的保留期縮 90 天（接受窗口自動變 60，
/// `AppliedStarEventSet.acceptanceWindowDays` 已經是「保留期 − 30」）→ ③ 仍超過就停止
/// 套用成員記錄、只寫診斷。**保留期與接受窗口永遠一起縮**，I3 的安全邊界才不會破。
struct FamilyRecordBudget: Sendable, Equatable {

    /// A 與已決定集合的保留期。
    var retentionDays: UInt32
    /// `extDeletionLogJSON` 的保留天數。
    var deletionLogRetentionDays: Int
    /// 這一輪不套用任何成員記錄（只發布自己的 outbox），並設診斷旗標。
    var stopAbsorbing: Bool

    static let standard = FamilyRecordBudget(retentionDays: AppliedStarEventSet.defaultRetentionDays,
                                             deletionLogRetentionDays: DeletionLogEntry.retentionDays,
                                             stopAbsorbing: false)
    static let shorterDeletionLog = FamilyRecordBudget(retentionDays: AppliedStarEventSet.defaultRetentionDays,
                                                       deletionLogRetentionDays: 14,
                                                       stopAbsorbing: false)
    static let shorterRetention = FamilyRecordBudget(retentionDays: 90,
                                                     deletionLogRetentionDays: 14,
                                                     stopAbsorbing: false)
    static let stopAbsorbingMembers = FamilyRecordBudget(retentionDays: 90,
                                                         deletionLogRetentionDays: 14,
                                                         stopAbsorbing: true)

    /// 依序往下踩。
    static let ladder: [FamilyRecordBudget] = [standard, shorterDeletionLog, shorterRetention, stopAbsorbingMembers]

    /// 超過這個大小就往下踩一階（§2.3：900 KB）。
    static let reduceThresholdBytes = 900_000
}

// MARK: - §4.7 偵測舊版寫入者覆寫星星

/// 上一次寫 dataJSON 的是舊版（`SHA256(dataJSON) != extDataHash`），而且它可能改過星星。
/// 卡片在 PR7；6a 只負責算出來、交給呼叫端記診斷。
struct CreatorLegacyOverwrite: Sendable, Equatable {

    /// 一個小孩的「1.17 上次寫出去的值」對「現在 canonical 裡的值」。
    struct ChildDiff: Sendable, Equatable {
        var childId: UUID
        /// `extStarsWritten` 裡的值（1.17 上次寫出去的）。
        var recorded: StarsWrittenEntry
        /// 現在 dataJSON 裡的值。
        var current: StarsValue
    }

    /// 寫 dataJSON 的那台裝置名稱（`record.deviceName`）——卡片要講「裝置名稱：…」。
    var deviceName: String?
    var writtenAt: Date?
    /// 星星真的不一樣的小孩。空陣列＝舊版寫過，但沒動到任何小孩的星星。
    var children: [ChildDiff]

    var changedStars: Bool { !children.isEmpty }
}

// MARK: - 步驟 2：從「這一次要寫入的伺服器記錄」算出來的一切

/// **每一次嘗試（含衝突重試）都要重建一次。**
///
/// 沿用第一次的 `ServerBaseline` 再把同一批事件加一次，就是 F1 的教科書寫法：
/// 別台已經把那批事件套進去、A 也更新了，我們的 B 卻還是舊值。
/// `CreatorPublisher.publish` 的重試迴圈**在迴圈裡**建這個型別，所以沿用舊 B 做不到。
struct CreatorServerState: Sendable {

    /// 這一次條件寫入要用的 base。
    let record: FamilyRecordDTO
    /// 伺服器 dataJSON 解出來、**還沒合併**的 canonical。合併與基準共用這一份，不解兩遍。
    let decoded: ServerDecodedSnapshot
    /// §4.3 的 B。
    let baseline: ServerBaseline
    /// 已經做過 §4.6 還原、名單已處理的 ext。
    let extras: FamilyRecordExtras
    /// 這一輪要寫出去的 extEpoch。
    let epoch: String
    let epochDecision: FamilyRecordExtras.EpochDecision
    /// §4.6 第 1 條：ext 被舊版重建掉了（PR7 要出「成員需要重新允許」的卡片）。
    let extrasRebuilt: Bool
    /// 因為 §4.6 被退回 pending 的成員數。
    let membersResetToPending: Int
    /// 有沒有真的從 `AppliedMirror` 還原到東西。
    let restoredFromMirror: Bool
    /// §4.7。nil＝上一次寫 dataJSON 的就是 1.17（或記錄上還沒有 extEpoch，不做判斷）。
    let legacyOverwrite: CreatorLegacyOverwrite?
    /// ext 欄位的解碼診斷（不含家庭代碼與 Apple ID）。
    let decodeIssues: [String]

    /// dataJSON 缺或解不開 → nil。
    ///
    /// **沒有基準就沒有正確答案**：這一輪一個事件都不能套用，也不該發布
    /// （1.16 在同一種情況是「雲端資料無法解析，已暫停同步」然後不寫）。
    /// 失敗回 nil 而不是硬著頭皮用 0 當基準——後者會把全家星星清成 0（F2）。
    init?(record: FamilyRecordDTO, context: CreatorPublishContext) {
        guard let decoded = ServerDecodedSnapshot(serverRecord: record) else { return nil }
        self.record = record
        self.decoded = decoded
        self.baseline = ServerBaseline(serverSnapshot: decoded)

        let (raw, issues) = FamilyRecordExtras.decode(from: record)
        var extras = raw
        self.decodeIssues = issues
        self.legacyOverwrite = Self.legacyOverwrite(record: record, extras: raw, decoded: decoded)

        let decision = FamilyRecordExtras.decideEpoch(current: raw.epoch,
                                                      recordHasDataJSON: record.dataJSON != nil,
                                                      extSyncState: raw.syncState,
                                                      configGeneration: context.configGeneration,
                                                      newEpoch: context.newEpoch)
        self.epochDecision = decision
        var rebuilt = false
        var restored = false
        var resetCount = 0
        switch decision {
        case .keep(let value):
            self.epoch = value
        case .rotate(_, let value, _):
            // 換世代：A **不清**（I1 單調）。`ep` 不同的事件由 ledger 丟進
            // `needsConfirmation`，家長逐筆決定，預設［略過］（§7.3、F17）。
            self.epoch = value
        case .create(let value, let reason):
            self.epoch = value
            if reason == .extrasLostToLegacyRebuild {
                // §4.6 第 1 條：舊版在記錄不存在時新建了一筆，ext* 全部沒了。
                if let mirror = context.mirror {
                    let before = (extras.applied.count, extras.decided.count, extras.dailyBonus.byChild.count)
                    extras = mirror.restored(into: extras, serverEpoch: raw.epoch)
                    restored = (extras.applied.count, extras.decided.count, extras.dailyBonus.byChild.count) != before
                }
                // 名單全部退回 pending：那一份 ext 已經不存在，成員要重新被核准（§4.6）。
                var roster = FamilyRoster(extras.roster)
                resetCount = roster.resetAllToPending()
                extras.roster = roster.payload
                rebuilt = true
            }
        }
        self.extras = extras
        self.extrasRebuilt = rebuilt
        self.restoredFromMirror = restored
        self.membersResetToPending = resetCount
    }

    /// §4.7：`SHA256(dataJSON) != extDataHash` ⇒ 上一次寫 dataJSON 的是舊版。
    /// 再逐一比對每個小孩，星星群組和 `extStarsWritten` 不同的就是被舊版改過的。
    private static func legacyOverwrite(record: FamilyRecordDTO,
                                        extras: FamilyRecordExtras,
                                        decoded: ServerDecodedSnapshot) -> CreatorLegacyOverwrite? {
        guard FamilyRecordExtras.wasLastWrittenByLegacyApp(record: record, extras: extras) else { return nil }
        var current: [UUID: StarsValue] = [:]
        for child in decoded.snapshot.children {
            guard let id = child.id else { continue }
            current[id] = StarsValue(currentStars: child.currentStars,
                                     totalStarsEarned: child.totalStarsEarned,
                                     starsUpdatedAt: child.starsUpdatedAt)
        }
        var diffs: [CreatorLegacyOverwrite.ChildDiff] = []
        for (childId, recorded) in extras.starsWritten.sorted(by: { ExtBinary.less($0.key, $1.key) }) {
            // 小孩已經不在 canonical（被刪掉了）：不是「星星被改」，交給刪除那條線。
            guard let value = current[childId] else { continue }
            guard value.currentStars != recorded.currentStars
                    || value.totalStarsEarned != recorded.totalStarsEarned else { continue }
            diffs.append(CreatorLegacyOverwrite.ChildDiff(childId: childId, recorded: recorded, current: value))
        }
        return CreatorLegacyOverwrite(deviceName: record.deviceName, writtenAt: record.updatedAt, children: diffs)
    }
}

// MARK: - 這一輪的固定輸入

/// 這一輪同步從頭到尾不變的東西（衝突重試之間也不變）。
struct CreatorPublishContext: Sendable {

    var code: String
    var deviceIdentifier: String
    /// `extWriter`：`"<appVersion>(<build>)|<deviceIdentifier>"`。
    var writer: String?
    /// 整輪共用一個 `now`：兩次嘗試寫出不同的時間戳會讓診斷對不起來，也會讓
    /// 「V ≠ B 的小孩 starsUpdatedAt ＝ max(now, B 的時鐘＋1 秒)」在重試之間跳動。
    var now: Date
    var calendar: Calendar
    /// 驗證過的 AppConfig.generation（換世代判定，§7.3）。nil＝這一輪沒有新鮮的 AppConfig。
    var configGeneration: Int64?
    /// 這一輪要寫的 `extSyncState`（§7.3）。nil＝沿用記錄上的值。
    var syncStateToWrite: ExtSyncState?
    /// §4.6 還原用的本機鏡像（步驟 2 讀一次，整輪共用）。
    var mirror: AppliedMirror?
    /// 換 epoch 時用的產生器（測試要可預測）。
    var newEpoch: @Sendable () -> String

    init(code: String,
         deviceIdentifier: String,
         writer: String? = nil,
         now: Date = .now,
         calendar: Calendar = .current,
         configGeneration: Int64? = nil,
         syncStateToWrite: ExtSyncState? = nil,
         mirror: AppliedMirror? = nil,
         newEpoch: @escaping @Sendable () -> String = { UUID().uuidString }) {
        self.code = code
        self.deviceIdentifier = deviceIdentifier
        self.writer = writer
        self.now = now
        self.calendar = calendar
        self.configGeneration = configGeneration
        self.syncStateToWrite = syncStateToWrite
        self.mirror = mirror
        self.newEpoch = newEpoch
    }

    var recordName: String { "family-\(code)" }
}

/// 名單這一輪的變動。**以「這一次的伺服器記錄」上的名單為底**再套上去——
/// 衝突重試時較新的記錄可能已經帶著別台寫的名單變動，拿呼叫端手上那一份覆蓋回去會把它蓋掉。
struct CreatorRosterChanges: Sendable {

    /// 家長在確認卡上的決定（允許／不允許／移除／重新允許）。要 PIN 憑證。
    struct Decision: Sendable {
        var decision: FamilyRoster.Decision
        var memberId: String
        var proof: ParentPINProof

        init(_ decision: FamilyRoster.Decision, memberId: String, proof: ParentPINProof) {
            self.decision = decision
            self.memberId = memberId
            self.proof = proof
        }
    }

    /// 發現查詢的結果（§3.4）。`FamilyRoster.discovered` 自己會驗身分與上限。
    var discovered: [MemberRecordDTO] = []
    var decisions: [Decision] = []
    /// 這一輪**真的**把 dataJSON 疊進合併鏈的成員（只有他們能前進 `absorbedTag`）。
    var absorbed: [MemberMergeGate.AbsorbedMember] = []
    /// 這一輪看到記錄、但沒有合併內容的成員（只更新 `lastSeenAt`／`label`）。
    var sighted: [MemberMergeGate.SightedMember] = []
    /// 批次讀回 unknownItem 的 recordName（名單標記「記錄已不在」，不刪）。
    var missingRecordNames: [String] = []

    init() {}
}

/// 步驟 2c–4 的產物：呼叫端合併完 canonical 與成員之後交給步驟 5／6 的東西。
struct CreatorRoundContent: Sendable {

    /// 合併之後的本機匯出（已剝旅行四欄、已排除 `PendingChildDeletions`）。**星星還沒覆寫。**
    var snapshot: FamilySnapshotData
    /// 成員記錄帶來的候選事件。`serverSeenAt` 一律是成員記錄的 `modificationDate`（§4.4 I3），
    /// 由 `MemberMergeGate` 產生——它是 `DatedStarEvent` 在建立者路線的唯一生產者。
    var memberCandidates: [DatedStarEvent]
    /// 建立者自己的 outbox。`serverSeenAt` 由 planner 一律填 `now`，呼叫端沒有機會填錯。
    var creatorOutbox: [StarEvent]
    /// 本機小孩 ∪ `PendingChildDeletions`。不在這裡的小孩，事件保留不套用（I5）。
    var knownChildIds: Set<UUID>
    /// 家長對舊世代事件的決定（綁 epoch；epoch 不合的在讀取時就被丟掉了）。
    var approvals: OldGenerationDecisions?
    var roster: CreatorRosterChanges
    /// `PendingPublishJournal` 裡還沒成功寫進 `extDeletionLogJSON` 的刪除摘要（6b 才會有內容）。
    var journal: [DeletionLogEntry]
    /// 延遲發布中的小孩刪除（§5.4）。nil＝沿用記錄上的值（6a 原樣搬運）。
    var heldTombstones: [HeldTombstone]?
    /// 建立者自己的 userRecordName（發現查詢驗身分要用）。
    var me: String?

    init(snapshot: FamilySnapshotData,
         memberCandidates: [DatedStarEvent] = [],
         creatorOutbox: [StarEvent] = [],
         knownChildIds: Set<UUID> = [],
         approvals: OldGenerationDecisions? = nil,
         roster: CreatorRosterChanges = CreatorRosterChanges(),
         journal: [DeletionLogEntry] = [],
         heldTombstones: [HeldTombstone]? = nil,
         me: String? = nil) {
        self.snapshot = snapshot
        self.memberCandidates = memberCandidates
        self.creatorOutbox = creatorOutbox
        self.knownChildIds = knownChildIds
        self.approvals = approvals
        self.roster = roster
        self.journal = journal
        self.heldTombstones = heldTombstones
        self.me = me
    }
}

// MARK: - 步驟 5／6 的產物

/// 算好、**還沒寫出去**的一輪。寫出去成功之後才會變成 `CreatorPublishOutcome`。
struct CreatorPublishPlan: Sendable {

    /// 步驟 5 的結果（V、A 的新增、暫存器、各種沒被套用的桶子）。
    var result: StarApplyResult
    /// 要寫出去的 ext（已修剪）。
    var extras: FamilyRecordExtras
    /// **一份** fields：1.16 的四個 key ＋ 這一版認得的 ext key，同一次條件寫入（I2）。
    var fields: [String: FamilyFieldValue]
    var dataJSON: Data
    /// 整筆記錄的大小（dataJSON ＋ 全部 ext 欄位）。
    var byteCount: Int
    var budget: FamilyRecordBudget
    /// 這一輪真的被「家長［套用］」放行而且套用成功的 id：要在同一次寫入裡記成 `.applied`，
    /// 寫入成功之後才從本機的決定集合移除（§4.6）。
    var consumedApprovals: Set<UUID>
    /// 這一輪寫進 `extDeletionLogJSON` 的 journal 項目（步驟 7 只清這些）。
    var publishedJournalEntries: [DeletionLogEntry]
    /// 更新後的名單。
    var roster: FamilyRoster
    /// 這一輪沒有套用任何成員事件（容量階梯踩到底，§2.3）。
    var stoppedAbsorbing: Bool

    /// V。
    var values: [UUID: StarsValue] { result.values }
    var sizeLevel: FamilySnapshotSizeCheck.Level { FamilySnapshotSizeCheck.level(byteCount: byteCount) }
}

// MARK: - CreatorPublishPlanner

enum CreatorPublishPlanner {

    // MARK: 步驟 6 的三個純函式

    /// 把每個小孩的星星群組覆寫成這一輪算出來的 V（含它自己的 `starsUpdatedAt`）。
    ///
    /// **`values` 沒有的小孩一律保留匯出值，絕不寫 0。** V 是從 B 長出來的，
    /// canonical 還沒有的小孩（建立者剛建、vault 剛復原）不會出現在裡面；
    /// 照「查不到就是 0」寫的話，新建小孩上傳的第一輪就把他既有的星星洗成 0（F2）。
    static func overwritingStars(_ snapshot: FamilySnapshotData,
                                 with values: [UUID: StarsValue]) -> FamilySnapshotData {
        MemberSnapshotCodec.overwritingStars(snapshot, with: values)
    }

    /// `extStarsWritten`（§4.7）：這一次真的寫出去的每個小孩星星群組。
    /// 時鐘缺的小孩用 `.distantPast`——欄位是非 optional 的，寫 now 會讓下一輪誤判成「舊版改過」。
    static func starsWritten(of snapshot: FamilySnapshotData) -> [UUID: StarsWrittenEntry] {
        var written: [UUID: StarsWrittenEntry] = [:]
        for child in snapshot.children {
            guard let id = child.id else { continue }
            written[id] = StarsWrittenEntry(currentStars: child.currentStars,
                                            totalStarsEarned: child.totalStarsEarned,
                                            starsUpdatedAt: child.starsUpdatedAt ?? .distantPast)
        }
        return written
    }

    /// ext 與 1.16 的四個 key 合成**同一份** fields（§4.4 I2：套用結果與記帳在同一次寫入）。
    static func fields(extras: FamilyRecordExtras, dataJSON: Data,
                       code: String, device: String, now: Date) -> [String: FamilyFieldValue] {
        var fields = extras.encodedFields()          // 只含 `Key.all`，不在裡面的欄位不會被動到
        fields["familyCode"] = .string(code)
        fields["dataJSON"] = .data(dataJSON)
        fields["updatedAt"] = .date(now)
        fields["deviceName"] = .string(device)
        return fields
    }

    /// 整筆記錄的大小（§2.3、設計 §6.3）：dataJSON 加上所有 ext 欄位，不是只算 dataJSON。
    static func byteCount(of fields: [String: FamilyFieldValue]) -> Int {
        fields.reduce(0) { total, entry in
            let value: Int
            switch entry.value {
            case .string(let text): value = text.utf8.count
            case .data(let data): value = data.count
            case .date: value = 8
            case .int64, .double: value = 8
            }
            return total + entry.key.utf8.count + value
        }
    }

    // MARK: 步驟 5 ＋ 6

    /// 容量階梯（§2.3）：先用標準預算算一次，整筆超過 900 KB 就依序往下踩。
    static func planWithinBudget(state: CreatorServerState,
                                 content: CreatorRoundContent,
                                 context: CreatorPublishContext) throws -> CreatorPublishPlan {
        var current = try plan(state: state, content: content, context: context, budget: .standard)
        for budget in FamilyRecordBudget.ladder.dropFirst() {
            guard current.byteCount >= FamilyRecordBudget.reduceThresholdBytes else { break }
            current = try plan(state: state, content: content, context: context, budget: budget)
        }
        return current
    }

    static func plan(state: CreatorServerState,
                     content: CreatorRoundContent,
                     context: CreatorPublishContext,
                     budget: FamilyRecordBudget = .standard) throws -> CreatorPublishPlan {

        // ---- 步驟 5：事件套用 ------------------------------------------------
        //
        // 候選＝成員記錄的事件 ∪ 建立者自己的 outbox。**這裡不做任何過濾**：
        // 「已在 A」「已決定」「ep 不符」「太舊」「小孩不在」「A 滿了」七道全部由
        // `StarEventLedger.apply` 做，而且每一筆都會落進某一個桶子（I5，事件不會靜默消失）。
        var candidates = budget.stopAbsorbing ? [] : content.memberCandidates
        // 建立者自己的事件：`serverSeenAt` ＝ now（它沒有成員記錄的伺服器時間）。
        candidates.append(contentsOf: content.creatorOutbox.map {
            DatedStarEvent(event: $0, serverSeenAt: context.now)
        })

        let approvals = content.approvals?.epoch == state.epoch ? content.approvals : nil
        let result = StarEventLedger.apply(StarApplyInput(
            base: state.baseline,                       // ← B 永遠是伺服器值（型別層面保證）
            candidates: candidates,
            applied: state.extras.applied,
            decided: state.extras.decided,
            register: state.extras.dailyBonus,
            epoch: state.epoch,
            approvedOldGenerationIds: approvals?.applied ?? [],
            retentionDays: budget.retentionDays,
            now: context.now,
            knownChildIds: content.knownChildIds,
            clockPolicy: .advanceWhenChanged,           // ← 建立者上傳用
            calendar: context.calendar))

        // ---- 步驟 6：匯出、覆寫星星、更新 ext、一次條件寫入 ----------------------
        let snapshot = overwritingStars(content.snapshot, with: result.values)
        let dataJSON = try JSONEncoder.snapshotEncoder.encode(snapshot)

        var extras = state.extras
        extras.applied.insert(result.newlyApplied)      // A 只新增（I1 單調）
        extras.dailyBonus = result.register
        extras.epoch = state.epoch

        // 家長按［套用］而且這一輪真的套用成功的：現在才和 A 一起寫進 extDecidedStarEvents。
        // 不寫的話，下一輪 id 已經在 A、卡片卻還在 → 家長會重複按（§4.6）。
        let today = ExtDay.day(for: context.now)
        var consumed: Set<UUID> = []
        if let approvals {
            for id in result.appliedOrder where approvals.applied.contains(id) {
                extras.decided.record(id, .applied, day: today)
                consumed.insert(id)
            }
            for id in approvals.skipped {
                extras.decided.record(id, .skipped, day: today)
                consumed.insert(id)
            }
        }

        // 名單：以這一次的伺服器記錄為底，套上這一輪的變動。**合併流程永遠不改 status。**
        var roster = FamilyRoster(extras.roster)
        if !content.roster.discovered.isEmpty {
            _ = roster.discovered(content.roster.discovered, code: context.code,
                                  me: content.me, now: context.now)
        }
        for decision in content.roster.decisions {
            _ = roster.apply(decision.decision, memberId: decision.memberId,
                             proof: decision.proof, at: context.now)
        }
        if !budget.stopAbsorbing {
            // **只有真的合併過內容的 active 成員才前進 `absorbedTag`**：被 schemaV／時效擋下、
            // 或只解了事件沒合併內容的一律不動，否則那一位的內容會被下一輪永久跳過（F2）。
            for member in content.roster.absorbed {
                _ = roster.absorbed(memberId: member.memberId, tag: member.recordChangeTag, at: context.now)
            }
        }
        for member in content.roster.sighted {
            _ = roster.sawRecord(memberId: member.memberId, recordName: member.recordName,
                                 label: member.label, at: context.now)
        }
        for name in content.roster.missingRecordNames {
            _ = roster.noteMissing(recordName: name, at: context.now)
        }
        extras.roster = roster.payload

        // 刪除紀錄＝既有 ＋ PendingPublishJournal 的全部內容 ＋ 這一輪夾到 0 的紀錄（§4.3）。
        let clampEntries = result.clamped.map {
            DeletionLogEntry(kind: DeletionLogEntry.starsClampedKind,
                             entityId: $0.child.uuidString,
                             deletedAt: context.now,
                             title: "currentStars -\($0.lostCurrent) / totalStarsEarned -\($0.lostTotal)",
                             publishedAt: context.now)
        }
        extras.deletionLog = DeletionLogEntry.pruned(extras.deletionLog + content.journal + clampEntries,
                                                     now: context.now,
                                                     retentionDays: budget.deletionLogRetentionDays)
        if let held = content.heldTombstones { extras.heldTombstones = held }
        if let syncState = context.syncStateToWrite { extras.syncState = syncState }
        extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: dataJSON)
        extras.starsWritten = starsWritten(of: snapshot)
        extras.writer = context.writer
        extras.prune(now: context.now, retentionDays: budget.retentionDays)
        // `prune` 用的是刪除紀錄的預設保留期；容量階梯縮短時要再夾一次。
        extras.deletionLog = DeletionLogEntry.pruned(extras.deletionLog, now: context.now,
                                                     retentionDays: budget.deletionLogRetentionDays)

        let encoded = fields(extras: extras, dataJSON: dataJSON,
                             code: context.code, device: context.deviceIdentifier, now: context.now)
        // 真的留在記錄上的那幾筆才算「已發布」——被修剪掉的下一輪要再送一次（F3）。
        let publishedIds = Set(extras.deletionLog.map { "\($0.kind)|\($0.entityId)|\($0.deletedAt.timeIntervalSince1970)" })
        let publishedJournal = content.journal.filter {
            publishedIds.contains("\($0.kind)|\($0.entityId)|\($0.deletedAt.timeIntervalSince1970)")
        }

        return CreatorPublishPlan(result: result,
                                  extras: extras,
                                  fields: encoded,
                                  dataJSON: dataJSON,
                                  byteCount: byteCount(of: encoded),
                                  budget: budget,
                                  consumedApprovals: consumed,
                                  publishedJournalEntries: publishedJournal,
                                  roster: roster,
                                  stoppedAbsorbing: budget.stopAbsorbing)
    }
}
