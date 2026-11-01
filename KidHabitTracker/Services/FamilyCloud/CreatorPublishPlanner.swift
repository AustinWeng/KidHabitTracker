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
    /// §4.3 的 B：dataJSON 的星星值，再補上 dataJSON 沒有、但 `extStarsWritten` 還記著的小孩
    /// （等家長決定刪除的 parked 小孩，設計 §5.5）。兩個來源都是這一筆伺服器記錄本身。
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

    /// dataJSON 缺或解不開 → `CreatorPublishError.noBaseline`；由比這台新的 App 寫出 →
    /// `CreatorPublishError.needsUpgrade`。
    ///
    /// **版本探測一定在解碼之前**（語意逐字照 1.16 `CloudKitSyncService.performSync` 的版本閘門：
    /// 「Written by a newer app — do NOT apply, do NOT upload」）：synthesized Codable 會把不認識
    /// 的欄位靜默丟掉，v5 用 v4 解會「成功」，合併後再以 v4 格式整份寫回就把新欄位弄丟了，
    /// 而且 `extDataHash` 會被更新成「這是 1.17 寫的」，§4.7 也偵測不到。這一輪一個事件都不套用、
    /// 什麼都不寫，呼叫端設 `syncBlockedNeedsUpgrade` 請使用者更新。衝突重試拿到的較新記錄
    /// 也走這裡（`CreatorPublisher.publish` 在迴圈裡重建這個型別）。
    ///
    /// **沒有基準就沒有正確答案**：解不開時這一輪一個事件都不能套用，也不該發布
    /// （1.16 在同一種情況是「雲端資料無法解析，已暫停同步」然後不寫）。
    /// 丟錯而不是硬著頭皮用 0 當基準——後者會把全家星星清成 0（F2）。
    init(record: FamilyRecordDTO, context: CreatorPublishContext) throws {
        guard let data = record.dataJSON else { throw CreatorPublishError.noBaseline }
        if SnapshotVersionProbe.isFromNewerApp(data) {
            throw CreatorPublishError.needsUpgrade(version: SnapshotVersionProbe.version(of: data))
        }
        guard let decoded = ServerDecodedSnapshot(serverRecord: record) else {
            throw CreatorPublishError.noBaseline
        }
        self.record = record
        self.decoded = decoded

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
        // B ＝ dataJSON ∪ extStarsWritten 裡 dataJSON 沒有的小孩。**在 §4.6 還原之後**才算：舊版重建
        // 把 ext 洗掉的那一輪，parked 小孩的基準只剩鏡像裡的 `starsWritten` 還有（設計 §5.5）。
        self.baseline = ServerBaseline(serverSnapshot: decoded).merging(recorded: extras.starsWritten)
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
    /// 1.17.4 第 3 項 3a：這一輪寫在記錄 `deviceName` 的值（`LegacyAlertMimic.recordDeviceName`）。預設＝
    /// `deviceIdentifier`；學到同一個 Apple ID 上 ≤1.7 的識別碼時是它（1.7 才不會跳「收到同步資料」）。
    /// **只用在 `deviceName` 這一欄**：vaultRef、`extWriter`、`foreignVaultChildIds` 一律用 `deviceIdentifier`。
    var recordDeviceName: String
    /// `extWriter`：`"<appVersion>(<build>)|<deviceIdentifier>"`。
    var writer: String?
    /// 整輪共用一個 `now`：兩次嘗試寫出不同的時間戳會讓診斷對不起來，也會讓
    /// 「V ≠ B 的小孩 starsUpdatedAt ＝ max(now, B 的時鐘＋1 秒)」在重試之間跳動。
    var now: Date
    var calendar: Calendar
    /// 這一輪要寫的 `extSyncState`（§7.3）。nil＝沿用記錄上的值。
    ///
    /// **換世代（rotate）與「寫新 generation」在型別上綁死**：`decideEpoch` 用的
    /// `configGeneration` 只能從這裡推出來（`syncStateToWrite?.generation`），沒有第二個入口。
    /// 呼叫端沒有辦法「只換 epoch、不寫 generation」——那樣每一輪都會換一個新 epoch，
    /// 全部事件永久停在 `needsConfirmation`（F17 的緩解反過來咬人）。
    var syncStateToWrite: ExtSyncState?
    /// 1.17.1 第二輪（E）：伺服器現在時間的估計（`CreatorClockSkew.serverNow`）；星星時鐘前推用它。nil＝用 `now`。
    var serverNow: Date?
    /// 本機鏡像（步驟 2 讀一次，整輪共用）。兩個用途：§4.6 的還原；步驟 6 判斷記錄上既有的基準暫存
    /// 「這台上一輪認不認得」（`AppliedMirror.recognizedChildIds`，設計 §5.5 的續帶）。
    var mirror: AppliedMirror?
    /// 換 epoch 時用的產生器（測試要可預測）。
    var newEpoch: @Sendable () -> String

    /// 換世代判定用的 AppConfig.generation（§7.3）：**只由 `syncStateToWrite` 推出**，
    /// 不是獨立的欄位。nil＝這一輪沒有要寫的狀態 ⇒ 不可能換世代；有要寫的狀態而它的
    /// generation 比記錄上的大 ⇒ 換世代，而且新 generation 在同一次寫入裡落地。
    var configGeneration: Int64? { syncStateToWrite?.generation }

    init(code: String,
         deviceIdentifier: String,
         writer: String? = nil,
         now: Date = .now,
         calendar: Calendar = .current,
         syncStateToWrite: ExtSyncState? = nil,
         mirror: AppliedMirror? = nil,
         serverNow: Date? = nil,
         recordDeviceName: String? = nil,
         newEpoch: @escaping @Sendable () -> String = { UUID().uuidString }) {
        self.code = code
        self.serverNow = serverNow
        self.deviceIdentifier = deviceIdentifier
        self.recordDeviceName = recordDeviceName ?? deviceIdentifier
        self.writer = writer
        self.now = now
        self.calendar = calendar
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
    /// `Equatable`：PR7 的決定佇列在寫入成功後要把「這一輪真的寫出去的那幾筆」移除。
    struct Decision: Sendable, Equatable {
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
    /// 1.17.3（審查 P3-8）：這一輪讀到的「重新允許中」成員記錄（`CreatorEventPins.reallowedRecords`）。家長的「允許」
    /// 真的把他轉回 active 時，planner 用它把移出之前、已經超出接受窗口的舊事件記成已決定（略過）。
    var reallowedRecords: [String: ReallowedRecord] = [:]

    init() {}
}

/// 步驟 2c–4 的產物：呼叫端合併完 canonical 與成員之後交給步驟 5／6 的東西。
struct CreatorRoundContent: Sendable {

    /// 合併之後的本機匯出（已剝旅行四欄、已排除 `PendingChildDeletions`）。**星星還沒覆寫。**
    /// 也是 `knownChildIds` 的唯一來源：V 只寫得進這裡面的小孩。
    var snapshot: FamilySnapshotData
    /// 成員記錄帶來的候選事件。`serverSeenAt` 一律是成員記錄的 `modificationDate`（§4.4 I3），
    /// 由 `MemberMergeGate` 產生——它是 `DatedStarEvent` 在建立者路線的唯一生產者。
    var memberCandidates: [DatedStarEvent]
    /// 建立者自己的 outbox。`serverSeenAt` 由 planner 一律填 `now`，呼叫端沒有機會填錯。
    var creatorOutbox: [StarEvent]
    /// 這一輪合併關卡用的固定輸入（建立者身分、epoch、(g) 中和用的本機星星）。
    /// `localStars`、`me` 從這裡推出；**`knownChildIds` 不是**——它從 `snapshot` 推出，見下。
    var gate: MemberMergeGate.Context
    /// 家長對舊世代事件的決定（綁 epoch；epoch 不合的在讀取時就被丟掉了）。
    var approvals: OldGenerationDecisions?
    var roster: CreatorRosterChanges
    /// `PendingPublishJournal` 裡還沒成功寫進 `extDeletionLogJSON` 的刪除摘要（6b 才會有內容）。
    var journal: [DeletionLogEntry]
    /// 延遲發布中的小孩刪除（§5.4）。nil＝沿用記錄上的值（6a 原樣搬運）。
    var heldTombstones: [HeldTombstone]?
    /// 等家長決定刪除、這一輪被 `snapshot` 排除的小孩（`PendingChildDeletions`，呼叫端在匯出的同一刻取）。
    /// 步驟 6 把他們在 B 裡的星星群組留在 `extStarsWritten`（基準暫存，設計 §5.5）：家長按［保留］那一輪
    /// dataJSON 已經沒有他，B 就從這裡補回來；按［刪除］之後他不在這個集合、而這台上一輪認得他（鏡像），
    /// 暫存就丟掉。另一台建立者裝置 park 的小孩不會在這裡（這台本機沒有他），由步驟 6 的續帶處理。
    var parkedChildIds: Set<UUID>
    /// 1.17.2 X1（C1）：這一輪修剪 A／已決定時要保留的 id（還在 active 成員記錄上的，`CreatorEventPins.make`），
    /// 或整輪不修剪（有 active 成員這一輪沒讀到）。預設 `.keep([])` ＝ 舊行為（只看天數）。
    var eventPinning: EventPinning = .keep([])
    /// 1.17.3 3a：這一輪合併鏈上成員快照（`plan.chain.dropFirst()`）裡的小孩。成員按過［保留］或還在用的小孩在這裡，
    /// 他的 held 事件不能以「永久刪除」結案（`HeldEventResolution`）。預設空＝沒有成員快照。
    var memberSnapshotChildIds: Set<UUID> = []

    /// 餵給 `StarEventLedger.apply` 的 `knownChildIds`＝**合併之後、匯出快照裡的小孩**
    /// （`family.profiles` − `PendingChildDeletions`，呼叫端在 `mergeRemoteChain` 之後匯出）。
    /// 不在這裡的小孩，事件留成 `heldForMissingChild`、不進 A（I5，規格 §4.5 最後兩列）。
    ///
    /// **刻意和 (g) 中和用的 `gate.localStars` 不是同一份**：`localStars` 含等家長決定刪除的小孩
    /// （他們還在 store 裡，中和要用本機值），但 V 只寫得進匯出快照裡的小孩——`overwritingStars`
    /// 只覆寫快照裡有的、`applyStarsToLocalStore` 跳過 `PendingChildDeletions`。拿 `localStars.keys`
    /// 當 known 的後果（驗收發現）：被成員標記判死、這一輪剛被 park 的小孩，事件照樣套進 V、
    /// id 記進 A，值卻哪裡都沒落地；成員端看到 id 在 A 就清掉 outbox，家長隔天按［保留］時那
    /// 幾顆星永遠回不來。從匯出快照推，兩邊不可能漂移：「哪些小孩的事件可以套用」和
    /// 「V 寫得進哪些小孩」永遠是同一個集合，呼叫端也沒有第二個地方可以填錯。
    var knownChildIds: Set<UUID> { Set(snapshot.children.compactMap(\.id)) }
    /// (g) 中和用的建立者本機星星（**含** `PendingChildDeletions` 裡的小孩）。不是 `knownChildIds`。
    var localStars: [UUID: StarsValue] { gate.localStars }
    /// 建立者自己的 userRecordName（發現查詢驗身分要用）。
    var me: String? { gate.me }

    init(snapshot: FamilySnapshotData,
         gate: MemberMergeGate.Context,
         memberCandidates: [DatedStarEvent] = [],
         creatorOutbox: [StarEvent] = [],
         approvals: OldGenerationDecisions? = nil,
         roster: CreatorRosterChanges = CreatorRosterChanges(),
         journal: [DeletionLogEntry] = [],
         heldTombstones: [HeldTombstone]? = nil,
         parkedChildIds: Set<UUID> = [],
         eventPinning: EventPinning = .keep([]),
         memberSnapshotChildIds: Set<UUID> = []) {
        self.snapshot = snapshot
        self.gate = gate
        self.memberCandidates = memberCandidates
        self.creatorOutbox = creatorOutbox
        self.approvals = approvals
        self.roster = roster
        self.journal = journal
        self.heldTombstones = heldTombstones
        self.parkedChildIds = parkedChildIds
        self.eventPinning = eventPinning
        self.memberSnapshotChildIds = memberSnapshotChildIds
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
    /// §4.8 的比對對象：**B ＋ 這台自己 outbox 的事件**（`StarEventLedger.displayValues`，
    /// 時鐘照 canonical）。**不含成員事件**——本機 store 只可能反映家長自己在這台按過的星星，
    /// 拿含成員 δ 的 V 去比，只要同一輪「家長自己加過星」且「成員也有事件」就必然被判成
    /// 「無法解釋」，成員的星星在建立者手機上永遠看不到（F2／F18 反向誤判）。
    /// 要寫回本機的值仍然是 V（`values`）。和成員路線 `recalculateLocalStars` 的算法相同。
    var ownExpectedValues: [UUID: StarsValue]
    /// 這一輪算進 `ownExpectedValues` 的「這台自己的事件」id（`CreatorRoundContent.creatorOutbox`）。
    /// 步驟 7 用它找出**發布的 await 期間才記下**的自己的事件（outbox 裡有、這一輪沒算到）：
    /// 那幾個小孩的本機值含這些事件、V 與 `ownExpectedValues` 卻不含，§4.8 的出處自翻
    /// 這一輪不能套用在他們身上（套了就把剛加的星星退回去，下一輪才又加回來）。
    var ownCandidateIds: Set<UUID> = []
    /// `extras.starsWritten` 裡續帶的小孩（另一台建立者裝置 park 的，設計 §5.5）：步驟 7 記進
    /// `AppliedMirror.carriedForward`，下一輪算「這台認得誰」時排除。
    var carriedForward: Set<UUID>
    /// 1.17.3 3a：這一輪以「小孩已永久刪除」結案（略過）的成員 held 事件筆數（診斷 `heldResolved=`）。
    var heldResolved: Int = 0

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

    /// 步驟 6 要寫進 `extStarsWritten` 的內容，以及其中哪幾筆是續帶的（步驟 7 要記進 `AppliedMirror`）。
    /// 兩者由同一個函式一起算出來，「寫了什麼」和「哪些算續帶」不可能漂移。
    struct StarsWrittenOutput: Sendable, Equatable {
        var entries: [UUID: StarsWrittenEntry]
        /// 記錄上既有、這台既不認得也沒 park、這一輪原樣續帶的小孩（另一台建立者裝置 park 的）。
        var carriedForward: Set<UUID>
    }

    /// `extStarsWritten` 的第二個用途（設計 §5.5）：快照裡的小孩照 `starsWritten(of:)`，再帶上兩種
    /// **不在快照裡的小孩在 B 裡的值**——來源限定 `ServerBaseline`（型別層面只能從伺服器記錄建），
    /// 本機值進不來；不在 B 裡的（從沒進過 canonical）沒有東西可帶。
    ///
    /// 1. `parked`：這台等家長決定刪除、被快照排除的小孩。他被 park 那一輪 dataJSON 還有他，之後就只剩
    ///    這一欄記得他的 canonical 星星；家長按［保留］那一輪 `ServerBaseline.merging(recorded:)` 從這裡
    ///    補回 B[child]。
    /// 2. **續帶**（複驗 F2 的邊角）：`recorded`（記錄上既有的暫存）裡不在快照、也不 parked 的小孩，
    ///    分兩種——這台**上一輪認得**（`recognized`：上一次寫出去時在快照裡或這台 park 的）而現在
    ///    既不在快照也沒 park ＝ 這台按了［刪除］（或這台偵測到、vault 已過期），暫存丟掉；**不認得** ＝ 另一台
    ///    建立者裝置 park 的小孩（這台本機從來沒有他，merge 沒有東西可 park），原樣續帶。
    ///    1.17.2 6b：呼叫端傳進來的 `recognized` 已經扣掉 `foreignVaultChildIds`——記錄上這個小孩的刪除紀錄
    ///    vaultRef 指向別台（或沒有 vaultRef）＝刪除是同一個 Apple ID 的另一台做的、經私有庫鏡射過來，這台
    ///    沒按［刪除］也沒有 vault，照「不認得」續帶到紀錄的 30 天期限；只有指向這台的才丟。沒有這一條，
    ///    建立者 Apple ID 的另一台只要在小孩建立到被成員刪除的整段期間沒同步過，它的下一輪就會把
    ///    暫存洗掉，家長之後在原來那台按［保留］仍然從 0 起算。續帶的項目只影響 B、不進 dataJSON
    ///    （`overwritingStars` 只碰快照裡的小孩），事件對他照樣 held，沒有 F1 風險。
    ///
    /// - Parameter carryable: 續帶的壽命上限（6b 設計 §5.4、P1）：只有記錄上還有 profile 刪除紀錄的小孩
    ///   才續帶（`carryableChildIds(in:)`）。紀錄 30 天後被修剪，孤兒暫存（所有認得他的裝置都不再發布）
    ///   就跟著停；認得的照舊由 `recognized` 決定、parked／vault 內的照舊由 `parked` 決定，不受這一條影響。
    static func starsWritten(of snapshot: FamilySnapshotData,
                             carrying parked: Set<UUID>,
                             recorded: [UUID: StarsWrittenEntry],
                             recognized: Set<UUID>,
                             carryable: Set<UUID>,
                             from baseline: ServerBaseline) -> StarsWrittenOutput {
        var written = starsWritten(of: snapshot)
        for id in parked where written[id] == nil {
            guard let value = baseline.values[id] else { continue }
            written[id] = StarsWrittenEntry(value)
        }
        var carried: Set<UUID> = []
        for id in recorded.keys.sorted(by: ExtBinary.less)
        where written[id] == nil && !parked.contains(id) && !recognized.contains(id) && carryable.contains(id) {
            guard let value = baseline.values[id] else { continue }
            written[id] = StarsWrittenEntry(value)
            carried.insert(id)
        }
        return StarsWrittenOutput(entries: written, carriedForward: carried)
    }

    /// 記錄上（這一輪要寫出去的）刪除紀錄裡有 profile 紀錄的小孩：續帶只對他們做。
    static func carryableChildIds(in log: [DeletionLogEntry]) -> Set<UUID> {
        Set(log.filter { $0.kind == Tombstone.Kind.profile.rawValue }.compactMap { UUID(uuidString: $0.entityId) })
    }

    /// 1.17.2 6b：記錄上的 profile 刪除紀錄裡，vault 不在這台（`vaultRef` 指向別台，或沒有／解不開 vaultRef）的小孩。
    ///
    /// 這台「上一輪認得、現在不在快照也沒 park」的小孩如果在這裡，代表刪除是同一個 Apple ID 的另一台做的、經私有庫
    /// 鏡射過來——這台沒有按［刪除］，也沒有 vault 可以撐 30 天。呼叫端把這個集合從 `recognized` 拿掉，他就照
    /// 「不認得」那條續帶（期限仍是紀錄的 30 天，記成 `carriedForward`，下一輪鏡像也不再算認得）；vault 指向這台的
    /// （這台按了［刪除］，或這台偵測到而 vault 已過期）照舊丟。這個集合一定包含在 `carryableChildIds` 裡（同一份
    /// profile 紀錄），所以不會讓沒有刪除紀錄的孤兒暫存被續帶。
    ///
    /// `device` 是 `CreatorPublishContext.deviceIdentifier`——和寫 vaultRef 時用的是同一個值
    /// （`CloudKitSyncService.localDeviceIdentifier`，SVC 偵測時與 `CreatorDeletionHooks` 按［刪除］時都用它）。
    /// 同一個小孩有多筆紀錄時，任何一筆指向別台就算（錯的方向只有多續帶，最多 30 天、只有數字）。
    static func foreignVaultChildIds(in log: [DeletionLogEntry], device: String) -> Set<UUID> {
        Set(log.filter { entry in
            guard entry.kind == Tombstone.Kind.profile.rawValue else { return false }
            guard let ref = entry.vaultRef, let parsed = DeletionVault.parse(ref: ref) else { return true }
            return parsed.device != device
        }.compactMap { UUID(uuidString: $0.entityId) })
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

    /// `extDeletionLogJSON`（§5.3）的合成（設計 §4.3、P8）：記錄上既有的為底，journal（含這一輪的
    /// starsClamped）以**整秒鍵**去重——同鍵時既有的那一筆留著，只有 journal 的 `decision`／`vaultRef`
    /// 非 nil 才覆蓋（家長的決定、vault 參照要能跟著更新；參照換了，`vaultDeviceName` 跟著換）；
    /// 新的一筆 `publishedAt` 缺就填 `now`。
    /// 同一輪 journal 裡重複的鍵也只留第一筆。順序：既有照舊、新的照 journal 的順序接在後面。
    static func mergedDeletionLog(existing: [DeletionLogEntry],
                                  journal: [DeletionLogEntry],
                                  now: Date) -> [DeletionLogEntry] {
        mergeDeletionLog(existing: existing, journal: journal, now: now).entries
    }

    struct MergedDeletionLog: Sendable {
        var entries: [DeletionLogEntry]
        /// journal 的鍵 → 它併進去的那一筆記錄的鍵（同鍵＝自己；決定更新的退路＝被吃下的那一筆）。
        /// 步驟 7 只清「目標真的留在記錄上」的 journal 項目。
        var absorbed: [DeletionKey: DeletionKey]
    }

    static func mergeDeletionLog(existing: [DeletionLogEntry],
                                 journal: [DeletionLogEntry],
                                 now: Date) -> MergedDeletionLog {
        var merged = existing.map(CreatorDeletionStore.normalized)
        var index: [DeletionKey: Int] = [:]
        var absorbed: [DeletionKey: DeletionKey] = [:]
        for (position, entry) in merged.enumerated() where index[entry.key] == nil {
            index[entry.key] = position
        }
        for raw in journal {
            let entry = CreatorDeletionStore.normalized(raw)
            // 決定更新的退路（§6.4 到期重蓋時間戳之後，本機標記是重蓋後的 now，摘要的鍵是成員原始的
            // deletedAt）：同 (id, kind)、還沒決定、不晚於它的那一筆吃下這個決定，不多一筆。
            let target = index[entry.key]
                ?? (entry.decision != nil
                    ? CreatorDeletionStore.pendingIndex(in: merged, identity: entry.key.identity, notAfter: entry.deletedAt)
                    : nil)
            if let position = target {
                if let decision = entry.decision { merged[position].decision = decision }
                // 實測前必修 B：名字跟著參照走——參照換成另一台的 vault，就換成那一台的名字（沒取名＝nil），
                // 否則會變成「完整資料存在『上一台』」；參照沒變就不動名字（舊資料的名字照常顯示）。
                if let vaultRef = entry.vaultRef, vaultRef != merged[position].vaultRef {
                    merged[position].vaultRef = vaultRef
                    merged[position].vaultDeviceName = entry.vaultDeviceName
                }
                if merged[position].title == nil { merged[position].title = entry.title }
                absorbed[entry.key] = merged[position].key
                continue
            }
            var fresh = entry
            if fresh.publishedAt == nil { fresh.publishedAt = now }
            index[fresh.key] = merged.count
            absorbed[fresh.key] = fresh.key
            merged.append(fresh)
        }
        return MergedDeletionLog(entries: merged, absorbed: absorbed)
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
        // 規格 §9 F27 (e)：這一筆記錄上的關閉紀錄（建立者在最後一次關閉之前記的退回，整個 id 照建立者的舊世代退回處理）。
        let closeHistory = state.extras.syncState?.closeHistory ?? .none
        // 1.17.2 X1（C3）：舊版建立者剪掉、但還在 active 成員記錄上的 id，用這台的鏡像補回（只補這台寫出去過的）。
        // 補回的 A／已決定和記錄上的一樣當成「套用前」的那一份：ledger、§4.8 比對、決定記帳、寫出去的 ext 都用它。
        let pinned = CreatorEventPins.restoringPinned(applied: state.extras.applied, decided: state.extras.decided,
                                                      mirror: context.mirror, epoch: state.epoch,
                                                      pinning: content.eventPinning)
        let result = StarEventLedger.apply(StarApplyInput(
            base: state.baseline,                       // ← B 永遠是伺服器值（型別層面保證）
            candidates: candidates,
            applied: pinned.applied,
            decided: pinned.decided,
            register: state.extras.dailyBonus,
            epoch: state.epoch,
            approvedOldGenerationIds: approvals?.applied ?? [],
            retentionDays: budget.retentionDays,
            now: context.now,
            knownChildIds: content.knownChildIds,
            clockPolicy: .advanceWhenChanged,           // ← 建立者上傳用
            calendar: context.calendar,
            closeHistory: closeHistory,
            // 1.17.1 第二輪（E）：時鐘前推用伺服器時間的估計（本機 now 扣掉量到的偏差），不用建立者本機 now（F4）。
            serverClock: context.serverNow))

        // §4.8 的比對對象：B ＋ **這台自己的事件**（不含成員的），和成員路線 `recalculateLocalStars`
        // 同一個算法（`displayValues` 只吃自己的事件、時鐘照 canonical）。A／已決定／暫存器用
        // **這一輪套用前**的那一份：用套用後的 A 的話，自己的事件全部變成 skippedAlreadyApplied，
        // 比對對象就退化成 B，家長剛在這台加的星星會被判成「無法解釋」。
        let ownExpected = StarEventLedger.displayValues(StarApplyInput(
            base: state.baseline,
            candidates: content.creatorOutbox.map { DatedStarEvent(event: $0, serverSeenAt: context.now) },
            applied: pinned.applied,
            decided: pinned.decided,
            register: state.extras.dailyBonus,
            epoch: state.epoch,
            approvedOldGenerationIds: approvals?.applied ?? [],
            retentionDays: budget.retentionDays,
            now: context.now,
            knownChildIds: content.knownChildIds,
            clockPolicy: .keepCanonical,
            calendar: context.calendar,
            closeHistory: closeHistory))

        // ---- 步驟 6：匯出、覆寫星星、更新 ext、一次條件寫入 ----------------------
        let snapshot = overwritingStars(content.snapshot, with: result.values)
        let dataJSON = try JSONEncoder.snapshotEncoder.encode(snapshot)

        var extras = state.extras
        extras.applied = pinned.applied                 // C3 補回的（沒有補回時就是記錄上的那一份）
        extras.decided = pinned.decided
        extras.applied.insert(result.newlyApplied)      // A 只新增（I1 單調）
        extras.dailyBonus = result.register
        extras.epoch = state.epoch

        // 家長的決定與配對規則衍生的略過寫進 extDecidedStarEvents，和 A 同一次寫入（`recordDecisions`；
        // 性質測試直接呼叫同一個函式，不另抄一份）。
        let consumed = recordDecisions(result: result, approvals: approvals,
                                       appliedBefore: pinned.applied,
                                       decidedBefore: pinned.decided,
                                       into: &extras.decided,
                                       today: ExtDay.day(for: context.now))

        // 名單：以這一次的伺服器記錄為底，套上這一輪的變動。**合併流程永遠不改 status。**
        var roster = FamilyRoster(extras.roster)
        if !content.roster.discovered.isEmpty {
            _ = roster.discovered(content.roster.discovered, code: context.code,
                                  me: content.me, now: context.now)
        }
        for decision in content.roster.decisions {
            let before = roster.member(memberId: decision.memberId)
            let outcome = roster.apply(decision.decision, memberId: decision.memberId,
                                       proof: decision.proof, at: context.now)
            // 1.17.3（審查 P3-8）：重新允許的成員轉回 active 的這一次，移出之前那一版記錄上已經超出接受窗口、又不在
            // A／已決定的事件記成已決定（略過）——閒置的那台回來時照 I5 移除、不再用新的修改時間送回來（A 在移出期間
            // 照天數剪掉了它們，送回來就會再套用一次）。和 A 同一次寫入。
            let settled = CreatorEventPins.reallowSettlement(
                decision: decision.decision, memberBefore: before, outcome: outcome,
                record: content.roster.reallowedRecords[decision.memberId],
                applied: extras.applied, decided: extras.decided,
                now: context.now, retentionDays: budget.retentionDays)
            for id in settled { extras.decided.record(id, .skipped, day: ExtDay.day(for: context.now)) }
        }
        if !budget.stopAbsorbing {
            // **只有真的合併過內容的 active 成員才前進 `absorbedTag`**：被 schemaV／時效擋下、
            // 或只解了事件沒合併內容的一律不動，否則那一位的內容會被下一輪永久跳過（F2）。
            for member in content.roster.absorbed {
                _ = roster.absorbed(memberId: member.memberId, tag: member.recordChangeTag,
                                    label: member.label, at: context.now, seenAt: member.modificationDate)
            }
        }
        // 1.17.1 第二輪（M12）：`lastSeenAt` 記記錄的 modificationDate（缺才退回 now）。
        for member in content.roster.sighted {
            _ = roster.sawRecord(memberId: member.memberId, recordName: member.recordName,
                                 label: member.label, at: member.modificationDate ?? context.now)
        }
        for name in content.roster.missingRecordNames {
            _ = roster.noteMissing(recordName: name, at: context.now)
        }
        extras.roster = roster.payload

        // 刪除紀錄＝既有 ＋ PendingPublishJournal 的全部內容 ＋ 這一輪夾到 0 的紀錄（§4.3），**以鍵去重**
        // （設計 §4.3、P8）：commit 在「寫入成功、journal.clear 之前」被殺掉，下一輪同一筆會再進來一次；
        // 記錄上既有的為底，journal 的 `decision`／`vaultRef` 非 nil 才覆蓋。`deletedAt` 一律整秒。
        let clampEntries = result.clamped.map {
            DeletionLogEntry(kind: DeletionLogEntry.starsClampedKind,
                             entityId: $0.child.uuidString,
                             deletedAt: DeletionKey.wholeSecond(context.now),
                             title: "currentStars -\($0.lostCurrent) / totalStarsEarned -\($0.lostTotal)",
                             publishedAt: context.now)
        }
        let mergedLog = mergeDeletionLog(existing: extras.deletionLog,
                                         journal: content.journal + clampEntries, now: context.now)
        extras.deletionLog = DeletionLogEntry.pruned(mergedLog.entries, now: context.now,
                                                     retentionDays: budget.deletionLogRetentionDays)
        if let held = content.heldTombstones { extras.heldTombstones = held }
        // 1.17.3 3a（H4-4）：指向**已永久刪除**小孩的成員 held 事件以略過寫進 extDecidedStarEvents，和 A 同一次寫入——
        // 不然它們永遠沒有結局（成員端不過期、記錄上已有的事件在上傳視窗裡一律全帶），終究佔滿成員的上傳視窗。
        // 放在家長決定（`recordDecisions`）與名單之後、刪除紀錄合併之後：「沒有刪除紀錄」要看這一次要寫出去、已修剪的那一份；
        // 延遲清單看這一次要寫的 ∪ 記錄上的；`extStarsWritten` 看寫入**之前**記錄上的（另一台 park 中或續帶中的小孩在那裡）。
        // 同一個小孩的扣星與退回一起被判（退回在等扣星的，下一輪跟著扣星的略過走配對規則，淨額 0）。
        let resolvable = HeldEventResolution.permanentlyGone(
            held: result.heldForMissingChild, snapshot: content.snapshot,
            parked: content.parkedChildIds,
            heldTombstoneChildIds: Set((extras.heldTombstones + state.extras.heldTombstones).map(\.childId)),
            deletionLog: extras.deletionLog,
            starsWrittenBefore: Set(state.extras.starsWritten.keys),
            memberSnapshotChildIds: content.memberSnapshotChildIds,
            now: context.now)
        var heldResolved = 0
        for id in resolvable where !extras.applied.contains(id) && extras.decided.decision(for: id) == nil {
            extras.decided.record(id, .skipped, day: ExtDay.day(for: context.now))
            heldResolved += 1
        }
        if let syncState = context.syncStateToWrite {
            // 實測前必修第二輪（建議一）：關閉那一刻的 epoch 以這一次要寫的記錄重算（衝突重試時是較新的那一筆）。
            // 規格 §9 F27 (e)：關閉紀錄（`closedEpochs`／`epochsSinceClose`）也以這一筆記錄為準續帶，這一次換世代就記進去。
            extras.syncState = syncState.resolvingOffEpoch(against: state.extras.syncState,
                                                           recordEpoch: state.extras.epoch,
                                                           writtenEpoch: state.epoch)
        }
        extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: dataJSON)
        // parked 小孩的基準暫存跟著每一次寫入走（設計 §5.5）；B 已含上一輪留下的暫存，所以會一直帶到
        // 家長決定為止：［保留］→ 他回到快照、由 `starsWritten(of:)` 那一半接手；［刪除］→ vault 內 30 天
        // 仍算 parked，vault 過期後不在 `parkedChildIds`、這台上一輪認得他（鏡像）、刪除紀錄指向這台的 vault
        // → 這一次就丟掉。另一台建立者裝置 park 的小孩（這台不認得），以及 1.17.2 6b 起刪除紀錄的 vault 在
        // 別台（或沒有 vaultRef）的小孩——刪除是另一台做的、經私有庫鏡射過來——都原樣續帶，並記進鏡像的
        // `carriedForward`，下一輪才不會被當成「這台刪掉的」。
        // 續帶的壽命（6b 設計 §5.4、P1）：只在記錄上還有他的 profile 刪除紀錄時續帶——紀錄 30 天後
        // 被修剪掉，孤兒暫存就跟著停，不會被永遠續帶。
        let written = starsWritten(of: snapshot, carrying: content.parkedChildIds,
                                   recorded: state.extras.starsWritten,
                                   recognized: (context.mirror?.recognizedChildIds ?? [])
                                       .subtracting(foreignVaultChildIds(in: extras.deletionLog,
                                                                         device: context.deviceIdentifier)),
                                   carryable: carryableChildIds(in: extras.deletionLog),
                                   from: state.baseline)
        extras.starsWritten = written.entries
        extras.writer = context.writer
        // 1.17.2 X1（C1）：還在 active 成員記錄上的 id 不剪（有成員這一輪沒讀到就整輪不剪），規格 §4.4 I3。
        extras.prune(now: context.now, retentionDays: budget.retentionDays, pinning: content.eventPinning)
        // `prune` 用的是刪除紀錄的預設保留期；容量階梯縮短時要再夾一次。
        extras.deletionLog = DeletionLogEntry.pruned(extras.deletionLog, now: context.now,
                                                     retentionDays: budget.deletionLogRetentionDays)

        // 1.17.4 第 3 項 3a：`deviceName` 寫 `recordDeviceName`（學到的 ≤1.7 識別碼，沒學到＝這台的識別碼）。
        let encoded = fields(extras: extras, dataJSON: dataJSON,
                             code: context.code, device: context.recordDeviceName, now: context.now)
        // 真的留在記錄上的那幾筆才算「已發布」——被修剪掉的下一輪要再送一次（F3）。鍵是整秒的
        // `DeletionKey`：帶毫秒的鍵經 ISO8601 一來一回會對不上，journal 就永遠清不掉（設計 §4.3）。
        // 決定更新被既有的一筆吃下（退路）時，看那一筆有沒有留在記錄上。
        let publishedKeys = Set(extras.deletionLog.map(\.key))
        let publishedJournal = content.journal.filter { entry in
            guard let target = mergedLog.absorbed[CreatorDeletionStore.normalized(entry).key] else { return false }
            return publishedKeys.contains(target)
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
                                  stoppedAbsorbing: budget.stopAbsorbing,
                                  ownExpectedValues: ownExpected,
                                  ownCandidateIds: Set(content.creatorOutbox.map(\.id)),
                                  carriedForward: written.carriedForward,
                                  heldResolved: heldResolved)
    }
}

// MARK: - 設計 §7.1 C：state-only 發布（開關還沒生效／已經不再生效時，建立者只寫開關狀態）

/// `effectiveOn` 為假、但這台（釘住的建立者）手上有新鮮且驗證過的 AppConfig 要寫進 `extSyncState`
/// 時，走的是 1.16 的 read-merge-write，**只在同一次條件寫入裡多帶 ext 欄位**：不讀成員、不套事件、
/// 不動名單的 status。沒有這條路，`extSyncState.on` 永遠寫不出去（雞生蛋：走建立者路線要
/// `effectiveOn`，而 `effectiveOn` 要看建立者寫的 `extSyncState`），關閉方向也一樣寫不出 `off`。
///
/// 為什麼要經過 `CreatorServerState` 而不是只填五個欄位：§4.6 第 1 條——舊版新建了記錄、ext* 全沒了
/// 的那一輪，正好就是 `extSyncState` 也不見、`effectiveOn` 為假、只能走這條路的一輪。若只寫
/// 開關與新 epoch、不還原 `AppliedMirror`，下一輪建立者路線看到 epoch 已存在就 `.keep`，
/// A 從此遺失 ⇒ 成員的舊事件全部再套用一次（F1）。所以 §4.6 的還原、名單退回 pending、
/// epoch 的 create／rotate 判定都沿用同一個型別，這裡只負責把結果編成欄位。
enum CreatorStateOnlyPublish {

    /// 要疊到 1.16 四個 key 上的 ext 欄位（`FamilyRecordExtras.encodedFields()` 的全集，
    /// 內容＝這一次伺服器記錄上的 ext ＋ 開關狀態 ＋ §4.7 的雜湊與星星 ＋ writer）。
    /// A／已決定／暫存器／刪除紀錄原樣寫回（§4.6 有還原時含還原後的值），事件一筆都不套用。
    /// - Parameter parkedChildIds: 等家長決定刪除、被 `snapshot` 排除的小孩（`PendingChildDeletions`）。
    ///   他們在 B 裡的星星群組照樣留在 `extStarsWritten`（設計 §5.5）——開關暫時關閉的那幾輪
    ///   不能把暫存洗掉，否則重新打開後家長按［保留］就沒有基準。另一台 park 的小孩（這台不認得）
    ///   同樣續帶；這條路不寫鏡像，所以續帶的集合不記，下一輪建立者路線照舊用上一份鏡像判斷。
    /// - Parameter settlement: 實測前必修第三輪（必修二）：這台 outbox 裡效果已經在這次上傳的事件（`LegacyUploadSettlement`），
    ///   和 dataJSON 同一次寫入記進 A（不帶 δ）、配對規則略過的記成 skipped、全勤暫存器跟著。nil＝沒有要結算的。
    static func fields(state: CreatorServerState,
                       dataJSON: Data,
                       snapshot: FamilySnapshotData,
                       parkedChildIds: Set<UUID> = [],
                       context: CreatorPublishContext,
                       settlement: LegacyUploadSettlement? = nil) -> [String: FamilyFieldValue] {
        var extras = state.extras
        settlement?.apply(to: &extras, today: ExtDay.day(for: context.now))
        extras.epoch = state.epoch
        if let syncState = context.syncStateToWrite {
            // 實測前必修第二輪（建議一）：由開轉關時記下這一筆記錄上的 epoch（`offEpoch`），衝突重試時跟著換。
            // 規格 §9 F27 (e)：關閉紀錄同一次續帶——由開轉關記下這一刻的 epoch，關閉期間與重開換世代記進「關閉之後」。
            extras.syncState = syncState.resolvingOffEpoch(against: state.extras.syncState,
                                                           recordEpoch: state.extras.epoch,
                                                           writtenEpoch: state.epoch)
        }
        // §7.3 最後一列：只要記錄上有 extEpoch，每次寫 dataJSON 都維護 extDataHash 與 extStarsWritten，
        // 暫時關閉的 1.17 才不會被下一輪誤判成「舊版覆寫了星星」（§4.7）。
        extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: dataJSON)
        // 1.17.2 6b：「認得」扣掉 vault 在別台的小孩，和 `carryable` 用同一份（修剪過的）刪除紀錄。
        let deletionLog = DeletionLogEntry.pruned(state.extras.deletionLog, now: context.now)
        extras.starsWritten = CreatorPublishPlanner.starsWritten(
            of: snapshot, carrying: parkedChildIds,
            recorded: state.extras.starsWritten,
            recognized: (context.mirror?.recognizedChildIds ?? [])
                .subtracting(CreatorPublishPlanner.foreignVaultChildIds(in: deletionLog,
                                                                        device: context.deviceIdentifier)),
            carryable: CreatorPublishPlanner.carryableChildIds(in: deletionLog),
            from: state.baseline).entries
        extras.writer = context.writer
        return extras.encodedFields()
    }

    /// §7.3 最後一條、§4.7（實測前必修 E）：**這一輪沒有要寫的開關狀態**、記錄上卻已經有 extEpoch 時，
    /// 1.16 那一段寫入要多帶的欄位——只有 `extDataHash` 與 `extStarsWritten` 兩個。
    ///
    /// 不維護的後果：開關關閉的 1.17 寫了 dataJSON、雜湊還是上一次建立者路線寫的，下一輪建立者路線
    /// 讀到 `SHA256(dataJSON) != extDataHash` 就判成「舊版裝置寫過」，出假的舊版覆寫卡與 30 天的
    /// 「舊版裝置」警示（`LegacyOverwriteStore`）。
    ///
    /// 兩個值和 state-only 發布（`fields(state:…)`）用同一段算法算出來再挑出來，不會漂移：雜湊是這一次
    /// 真的寫出去的 dataJSON；星星群組含 parked 小孩的基準暫存與續帶（設計 §5.5）——只寫快照裡的小孩
    /// 會把暫存洗掉，開關重新打開後家長按［保留］就從 0 起算。其他 ext 欄位（A、已決定、名單、刪除紀錄…）
    /// **一個都不寫**：gateway 只覆寫傳進去的 key，伺服器上的原值原封不動（連解不開的欄位也不會被
    /// 「重新編碼成空的」蓋掉）。`context.syncStateToWrite` 必須是 nil（epoch 決策只會是 keep）。
    ///
    /// 實測前必修第三輪（必修二）：有結算（`settlement`）時多帶**真的變了**的那幾個欄位——A（有事件記進去）、已決定清單
    /// （有事件記成略過）、全勤暫存器（有全勤事件結算）。三個欄位只要有一個在這一筆記錄上解不開，`settle` 就一筆都不結算
    /// （見 `LegacyUploadSettlement.settle`），所以這裡寫出去的一定是「記錄上的原值＋結算」，不會把解不開的欄位洗成空的。
    static func integrityFields(state: CreatorServerState,
                                dataJSON: Data,
                                snapshot: FamilySnapshotData,
                                parkedChildIds: Set<UUID> = [],
                                context: CreatorPublishContext,
                                settlement: LegacyUploadSettlement? = nil) -> [String: FamilyFieldValue] {
        let all = fields(state: state, dataJSON: dataJSON, snapshot: snapshot,
                         parkedChildIds: parkedChildIds, context: context, settlement: settlement)
        var keys: Set<String> = [FamilyRecordExtras.Key.dataHash, FamilyRecordExtras.Key.starsWritten]
        if let settlement {
            if !settlement.applied.isEmpty { keys.insert(FamilyRecordExtras.Key.appliedStarEvents) }
            if !settlement.skipped.isEmpty { keys.insert(FamilyRecordExtras.Key.decidedStarEvents) }
            if settlement.register != state.extras.dailyBonus { keys.insert(FamilyRecordExtras.Key.dailyBonus) }
        }
        return all.filter { keys.contains($0.key) }
    }
}

// MARK: - 實測前必修第三輪（必修二）：建立者裝置照 1.16 路線上傳時，結算這台 outbox 裡效果已經在上傳裡的事件

/// 建立者裝置（寫得進 family-<code> 的那個 Apple ID）照 1.16 路線上傳本機星星時——開關關閉那一輪（state-only 寫出
/// 「關」）、關閉期間的每一輪、低於 minBuild 的每一輪、拿不到身分或還沒釘住的那一輪——本機星星已經含 outbox 裡還沒
/// 發布的事件（`PointsService` 直接改本機值、事件進 outbox），1.16 的最後寫入者勝把它們的效果寫進了 dataJSON，A 卻沒有
/// 它們。不處理的後果（上一輪驗收必修二、建議一）：
///
///   關閉那一輪上傳、之後換世代重開 → 舊世代卡；拒絕的退回跟著扣星等、跟著略過 → 家長按［略過］或［套用］都淨少 cost 顆
///   低於 minBuild（記錄仍是開、同一個世代）→ 升級之後建立者路線把它們當目前世代再套一次 → 重複扣／加
///
/// 做法：**同一次寫入**把「效果已經在這次上傳的星星裡」的事件記進 A（不帶 δ，效果已經在 dataJSON 裡）——和含有
/// 它們效果的 dataJSON 原子地一起寫出（§4.4 I2 的精神：套用與記帳同一次寫入）。之後重開或升級時它們是「已套用」：
/// 不再套一次、不上舊世代卡，配對的退回照一般規則跟著套用，淨額回到 0。
///
/// 「效果在不在上傳裡」**逐個小孩用數字驗證**，不猜（`U`＝這次要上傳的星星，`B`＝這一筆記錄的伺服器基準）：
///
///   H1  帳本照一般規則算這台自己的待套用事件（目前世代的收下、舊世代的等確認、配對規則照走）→ V1
///   H2  同上，但把這台自己的舊世代事件也當成家長核准過 → V2
///       （換世代之後這台還沒發布過：舊世代事件的效果還在本機，例如這台在關閉與換世代期間都沒上線）
///       **寫完之後記錄仍是開、世代不變時不試 H2**（`recordStaysOn`，規格 §9 F27 (f)）：見 `settle` 的說明。
///   U ＝ V1 或 U ＝ V2           → 那一種收下的事件記進 A；配對規則略過的記成 skipped（效果不在 U）
///   U ＝ V1＋Σδ(X) 或 V2＋Σδ(X) → X＝那一種裡被配對規則扣住的扣退事件（跟著略過、等配對的另一筆）：本機含了帳本
///                                這一輪不會套用的效果（例如扣星已被略過的兌換、這台按了拒絕）。照 1.16 上傳就是淨多：
///                                **上傳改成 V**，收下的記進 A；扣住的留在 outbox（下一輪本機不再含它們的效果時，
///                                照 U ＝ V 那一條記略過）；寫入成功之後本機拿掉同一筆差額（`rewrites`）
///   都對不上                     → 這個小孩不結算（`unexplained`），照 1.16 上傳：本機混了別台鏡射來的星星、
///                                還沒 commit 的事件…——猜錯的代價是重複或遺失，所以不猜
///
/// 沒有這台自己待套用事件的小孩：U ＝ B 才算對得上（`unexplained` 用它判斷整次上傳是不是完全交代得出來）。
///
/// 只看**建立者記的**事件（`!isMemberAuthored`）：成員寫不進 family-<code>，成員的事件只經過帳本進家庭資料。
/// A、已決定清單、全勤暫存器三個欄位有任何一個在這一筆記錄上解不開 → 一筆都不結算（寫回去會把解不開的原值洗成空的）。
///
/// **純函式**：不碰 CloudKit、SwiftData、檔案。呼叫端是 `CloudKitSyncService` 的 1.16 那一段（每一次嘗試、衝突重試
/// 都用這一次要寫的記錄重算）；什麼時候寫、寫哪幾個欄位在那裡決定（規格 §7.3「建立者裝置照 1.16 上傳時的結算」）。
struct LegacyUploadSettlement: Sendable {

    /// 上傳時改寫星星群組的一個小孩：`uploaded`＝原本要上傳的（＝本機值），`corrected`＝帳本的值（實際上傳的）。
    /// 寫入成功之後本機拿掉 `uploaded − corrected`（`CloudKitSyncService.finishLegacySettlement`）。
    struct Rewrite: Sendable, Equatable {
        var uploaded: StarsValue
        var corrected: StarsValue

        var removedCurrent: Int { uploaded.currentStars - corrected.currentStars }
        var removedTotal: Int { uploaded.totalStarsEarned - corrected.totalStarsEarned }
    }

    /// 這一次真的要上傳的快照（有 `rewrites` 時星星群組已經改成帳本的值；沒有時就是傳進來的那一份，一個位元都不變）。
    var snapshot: FamilySnapshotData
    /// 記進 A 的 id → 建立者第一次看到的日子（`ExtDay`，＝這一輪）。
    var applied: [UUID: UInt32] = [:]
    /// 以 skipped 記進已決定清單的 id（配對規則略過、效果不在這次上傳裡的）。
    var skipped: Set<UUID> = []
    /// 要寫出去的全勤暫存器（記錄上的原值；結算過的小孩換成帳本的結果）。
    var register: DailyBonusRegister
    var rewrites: [UUID: Rewrite] = [:]
    /// 上傳的星星交代不出來的小孩（有這台自己的待套用事件卻對不上，或沒有事件卻和伺服器基準不同）。
    var unexplained: Set<UUID> = []
    /// 這台有沒有建立者記的、還沒結局的事件落在這次上傳的小孩身上。
    var hasOwnPendingEvents = false

    /// 這次上傳的每一個小孩都交代得出來：星星群組＝伺服器基準＋這台自己結算的事件。
    var isComplete: Bool { unexplained.isEmpty }
    var isEmpty: Bool { applied.isEmpty && skipped.isEmpty && rewrites.isEmpty }

    /// 把結算疊到要寫出去的 ext 上：A 只新增（I1 單調）；略過只記還沒有決定的；暫存器整份換成結算後的。
    func apply(to extras: inout FamilyRecordExtras, today: UInt32) {
        extras.applied.insert(applied)
        for id in skipped.sorted(by: ExtBinary.less) where extras.decided.decision(for: id) == nil {
            extras.decided.record(id, .skipped, day: today)
        }
        extras.dailyBonus = register
    }

    /// 呼叫端（`CloudKitSyncService`）用的入口：B、A、已決定、暫存器、epoch 都取自這一次要寫的記錄。
    static func settle(state: CreatorServerState,
                       snapshot: FamilySnapshotData,
                       ownEvents: [StarEvent],
                       recordStaysOn: Bool,
                       now: Date,
                       calendar: Calendar = .current) -> LegacyUploadSettlement {
        settle(base: state.baseline, extras: state.extras, epoch: state.epoch, snapshot: snapshot,
               ownEvents: ownEvents, recordStaysOn: recordStaysOn, decodeIssues: state.decodeIssues,
               now: now, calendar: calendar)
    }

    /// - Parameter recordStaysOn: 這一次寫入**不寫開關**、寫完之後記錄仍是開、世代不變（低於 minBuild、拿不到身分、
    ///   還沒釘住；記錄器還在記這個家庭也算）——和 `writePlan` 判斷「仍是開」的是同一件事（呼叫端算一次、兩邊共用）。
    ///   為真時**只試一般假設（H1）**，不拿「這台自己的舊世代事件當成家長核准過」（H2）去對數字（規格 §9 F27 (f)）：
    ///   舊世代事件在同一個世代本來就上卡、讓家長決定，不必在這裡結算；拿它去對，會碰巧對上同一個 Apple ID 另一台鏡射來的
    ///   同額變動（例如這台舊世代的 +9 效果早就在家庭資料裡、另一台隔天核准同一個任務又 +9），宣稱完全交代得出來而更新
    ///   雜湊——另一台的事件之後在同一個世代再套用一次，淨多、沒有卡片。對不上就整次交代不出來，`writePlan` 留給 §4.7
    ///   在下一輪標出來（多一張卡、少一次無聲重複）。寫開關的那幾種（關閉那一輪、關閉期間換世代、重開）照舊兩種都試：
    ///   寫完之後記錄是關、或這一次就換世代，沒結算的事件之後一定是舊世代、上卡預設略過。
    static func settle(base: ServerBaseline,
                       extras: FamilyRecordExtras,
                       epoch: String,
                       snapshot: FamilySnapshotData,
                       ownEvents: [StarEvent],
                       recordStaysOn: Bool,
                       decodeIssues: [String] = [],
                       now: Date,
                       calendar: Calendar = .current) -> LegacyUploadSettlement {
        var settlement = LegacyUploadSettlement(snapshot: snapshot, register: extras.dailyBonus)
        var uploaded: [UUID: StarsValue] = [:]
        for child in snapshot.children {
            guard let id = child.id else { continue }
            uploaded[id] = StarsValue(currentStars: child.currentStars, totalStarsEarned: child.totalStarsEarned,
                                      starsUpdatedAt: child.starsUpdatedAt)
        }
        let known = Set(uploaded.keys)
        let pending = ownEvents.filter {
            !$0.isMemberAuthored && !extras.applied.contains($0.id) && extras.decided.decision(for: $0.id) == nil
        }
        let pendingChildren = Set(pending.map(\.child)).intersection(known)
        settlement.hasOwnPendingEvents = !pendingChildren.isEmpty

        // 沒有這台自己待套用事件的小孩：和伺服器基準一樣才算交代得出來（別台鏡射來的變動、舊版寫入…）。
        for (child, value) in uploaded where !pendingChildren.contains(child) {
            let baseValue = base.values[child] ?? .zero
            if value.currentStars != baseValue.currentStars || value.totalStarsEarned != baseValue.totalStarsEarned {
                settlement.unexplained.insert(child)
            }
        }
        guard !pendingChildren.isEmpty else { return settlement }

        // 三個要寫回去的欄位有任何一個解不開：一筆都不結算（寫回去會把解不開的原值洗成空的）。
        let guarded = [FamilyRecordExtras.Key.appliedStarEvents, FamilyRecordExtras.Key.decidedStarEvents,
                       FamilyRecordExtras.Key.dailyBonus]
        guard !decodeIssues.contains(where: { issue in guarded.contains { issue.hasPrefix($0) } }) else {
            settlement.unexplained.formUnion(pendingChildren)
            return settlement
        }

        // 帳本算兩種假設（見型別說明）。事件的 `serverSeenAt`＝now（同建立者路線的 outbox）。
        let dated = pending.map { DatedStarEvent(event: $0, serverSeenAt: now) }
        func run(approving approved: Set<UUID>) -> StarApplyResult {
            StarEventLedger.apply(StarApplyInput(
                base: base, candidates: dated, applied: extras.applied, decided: extras.decided,
                register: extras.dailyBonus, epoch: epoch, approvedOldGenerationIds: approved,
                now: now, knownChildIds: known, clockPolicy: .advanceWhenChanged, calendar: calendar))
        }
        let ordinary = run(approving: [])
        // F27 (f)：記錄仍是開、世代不變時只試 H1（見上面 `recordStaysOn` 的說明）。
        let hypotheses = recordStaysOn ? [ordinary] : [ordinary, run(approving: Set(pending.map(\.id)))]
        let childOf = Dictionary(pending.map { ($0.id, $0.child) }, uniquingKeysWith: { first, _ in first })

        var corrected: [UUID: StarsValue] = [:]
        for child in pendingChildren.sorted(by: ExtBinary.less) {
            guard let upload = uploaded[child] else { continue }
            var settled = false
            // 順序照舊：先不改寫（H1、H2），再改寫（H1、H2）。
            for (result, rewrite) in hypotheses.map({ ($0, false) }) + hypotheses.map({ ($0, true) }) {
                // 夾到 0 的小孩不結算（夾掉的那一段沒有紀錄可寫，照 1.16 上傳、交給建立者路線處理）。
                guard !result.clamped.contains(where: { $0.child == child }) else { continue }
                let value = result.values[child] ?? base.values[child] ?? .zero
                let heldBack = (result.pairSkipped + result.waitingForPairedDebit)
                    .filter { $0.child == child && $0.kind == .general }
                let heldCurrent = heldBack.reduce(0) { $0 + $1.dCur }
                let heldTotal = heldBack.reduce(0) { $0 + $1.dTot }
                if rewrite, heldCurrent == 0, heldTotal == 0 { continue }
                guard upload.currentStars == value.currentStars + (rewrite ? heldCurrent : 0),
                      upload.totalStarsEarned == value.totalStarsEarned + (rewrite ? heldTotal : 0) else { continue }
                for (id, day) in result.newlyApplied where childOf[id] == child { settlement.applied[id] = day }
                settlement.register.byChild[child] = result.register.byChild[child]
                if rewrite {
                    // 改寫上傳：扣住的扣退事件**先不記略過**、留在 outbox。本機在寫入成功之後才拿掉它們的效果；
                    // 中間被殺掉的話，下一輪本機仍含那一筆、事件也還在 → 同一條規則再改寫一次（收斂）。
                    // 先記了略過，下一輪就沒有事件交代本機多出來的那一筆，照 1.16 上傳又變成淨多。
                    settlement.rewrites[child] = Rewrite(uploaded: upload, corrected: value)
                    corrected[child] = value
                } else {
                    // U ＝ V：配對規則略過的事件效果不在這次上傳裡，和建立者路線一樣同一次寫入記成略過。
                    for event in result.pairSkipped where event.child == child { settlement.skipped.insert(event.id) }
                }
                settled = true
                break
            }
            if !settled { settlement.unexplained.insert(child) }
        }
        if !corrected.isEmpty {
            settlement.snapshot = CreatorPublishPlanner.overwritingStars(snapshot, with: corrected)
        }
        return settlement
    }

    /// 1.16 那一段寫入要帶哪些 ext 欄位（記錄上已經有 extEpoch、或這一輪要寫開關之後的判斷）。
    enum WritePlan: Sendable, Equatable {
        /// 只寫 1.16 的四個 key：不結算、不更新雜湊，留給 §4.7 在下一輪標出來。
        case legacyOnly
        /// state-only 發布：全部 ext 欄位＋結算（這一輪寫開關）。
        case stateOnly
        /// 只帶雜湊與星星群組（沒有這台的待結算事件）。
        case integrity
        /// 雜湊、星星群組，加上結算真的改到的欄位。
        case integrityWithSettlement
    }

    /// `CloudKitSyncService.legacyUploadExtras` 的判斷（純函式，性質測試直接呼叫同一個）。
    /// - Parameter writesSwitch: 這一輪有要寫的 extSyncState（state-only 發布）。
    /// - Parameter recorderActive: 這台的記錄器還在記這個家庭（`.waitingForIdentity`／`.waitingForPin`）。
    /// - Parameter recordStaysOn: 記錄上的開關不是「關」（寫完之後仍是開、同一個世代：低於 minBuild、拿不到身分、還沒釘住）。
    ///
    /// 寫完之後記錄仍是開（或記錄器還在記）而上傳的星星有小孩交代不出來：下一輪建立者路線會用同一個世代把沒結算的事件
    /// 再套一次，所以整次不結算、也不更新雜湊（`.legacyOnly`），**不論這台有沒有待結算的事件**——沒有的話，交代不出來的
    /// 就是同一個 Apple ID 另一台鏡射進來、事件還在它 outbox 的變動（第三輪性質測試抓到：以前這一種照樣更新雜湊，那台升級
    /// 後把自己的事件再套一次，沒有任何卡片）。記錄器還在記、這台又沒有待結算事件：照舊不更新（本機可能含還沒 commit 的變動）。
    static func writePlan(writesSwitch: Bool, recorderActive: Bool, recordStaysOn: Bool,
                          settlement: LegacyUploadSettlement) -> WritePlan {
        if writesSwitch { return .stateOnly }
        let staysOn = recorderActive || recordStaysOn
        guard settlement.hasOwnPendingEvents else {
            return recorderActive || (staysOn && !settlement.isComplete) ? .legacyOnly : .integrity
        }
        return staysOn && !settlement.isComplete ? .legacyOnly : .integrityWithSettlement
    }
}

// MARK: - 步驟 6：已決定清單

extension CreatorPublishPlanner {

    /// 步驟 6「把這一輪的決定寫進 extDecidedStarEvents」那一段，回傳這一輪消化掉的批准 id。
    /// 抽成獨立函式是為了讓性質測試（`StarSimulator`）直接呼叫**同一份**規則——以前模擬器抄了一份，
    /// planner 這一側改壞了性質測試照樣全綠（實測前必修 C 第三輪的負向對照 d）。
    ///
    /// - Parameters:
    ///   - approvals: 家長在這台的決定（epoch 已經比對過；nil＝沒有）。
    ///   - appliedBefore／decidedBefore: 這一次要寫入的那筆記錄上、套用前的 A 與已決定清單。
    ///   - decided: 要寫出去的已決定清單（進來時等於 `decidedBefore`）。
    static func recordDecisions(result: StarApplyResult,
                                approvals: OldGenerationDecisions?,
                                appliedBefore: AppliedStarEventSet,
                                decidedBefore: DecidedStarEventSet,
                                into decided: inout DecidedStarEventSet,
                                today: UInt32) -> Set<UUID> {
        // 家長按［套用］而且這一輪真的套用成功的：現在才和 A 一起寫進 extDecidedStarEvents。
        // 不寫的話，下一輪 id 已經在 A、卡片卻還在 → 家長會重複按（§4.6）。
        var consumed: Set<UUID> = []
        // 實測前必修 C（含第二輪）：配對規則衍生的略過——扣星已被略過的退回、退回已被略過的扣星、成員在
        // §6.5 捨棄的扣星——以略過寫進 extDecidedStarEvents，和 A 同一次寫入。不寫的話它每一輪都卡在成員
        // 記錄與 outbox；寫了之後成員看到就移除（§4.4 I5），配對的另一筆之後到也找得到這個結局（淨額 0）。
        let pairSkipped = Set(result.pairSkipped.map(\.id))
        for id in pairSkipped {
            decided.record(id, .skipped, day: today)
        }
        guard let approvals else { return consumed }
        for id in result.appliedOrder where approvals.applied.contains(id) {
            decided.record(id, .applied, day: today)
            consumed.insert(id)
        }
        // 已經在 A（上一輪套用成功但本機決定集合沒清到、或別台先套用了）或已經被決定過的
        // 批准 id 也要消化掉：否則它每一輪都落在 skippedAlreadyApplied／skippedAlreadyDecided、
        // 永遠不被 consume，PR7 的確認卡就一直在。已在 A 的照樣記成 `.applied`（事實如此）。
        // 這一輪被配對規則略過的也算有了結局（例如家長按了［套用］的扣星，它的退回早就被略過）。
        for id in approvals.applied where !consumed.contains(id) {
            if decidedBefore.decision(for: id) != nil || pairSkipped.contains(id) {
                consumed.insert(id)
            } else if appliedBefore.contains(id) {
                decided.record(id, .applied, day: today)
                consumed.insert(id)
            }
        }
        // 家長按［略過］：這一輪已經被配對規則套用的（扣星跟著已套用的退回）不再記略過——
        // A 裡有它就是套用過了，另記一筆略過只會讓已決定清單和事實對不上。
        // 第三輪：
        //   · 配對的另一筆已經有結局、這一輪只是因為小孩刪除中（或過期、A 滿了）先保留的也不記
        //     （`followingPair`）——它之後一定跟著套用，記了略過就永遠擋住它（淨額不是 0）。
        //   · **更早就已經在 A** 的也不記（另一台還掛著舊卡片、家長在那一台按了［略過］）：記了會把家長在這一台
        //     按過的 `.applied` 蓋成 `.skipped`，之後才到的建立者舊世代退回就找不到「扣星被核准過」，照 F25 上卡，
        //     預設略過就淨少星（性質測試排查種子 8095、8174、8831、11354）。
        for id in approvals.skipped {
            if !result.newlyApplied.keys.contains(id) && !result.followingPair.contains(id)
                && !appliedBefore.contains(id) {
                decided.record(id, .skipped, day: today)
            }
            consumed.insert(id)
        }
        return consumed
    }
}
