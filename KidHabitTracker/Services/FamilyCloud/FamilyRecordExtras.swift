import CryptoKit
import Foundation

// MARK: - family-<code> 的 1.17 擴充欄位（SYNC_1.17_SPEC.md §2.3）
//
// **純值型別＋純函式**：不碰 CloudKit、不碰 SwiftData、不碰 UserDefaults。
//
// 這個 PR（第 3 個）只做「本機編解碼」與「讀取時解碼」，**沒有任何寫入鉤子**
// （SYNC_PR3_DESIGN.md §5.4）。理由：§7.3 說「只要記錄上有 extEpoch 就維護
// extDataHash 與 extStarsWritten」，而 extEpoch 只可能由 1.17 建立者在開關打開時
// 建立——PR3 沒有任何路徑會建立它，所以「開關關閉時寫入序列和 1.16 一模一樣
// （四個 key、一次 save）」是**結構上保證**的，不是靠 if 判斷保證的。
//
// 保留規則（§2.2、§2.7）：`encodedFields()` 只產生 `Key.all` 裡的 key，
// `saveFamilyRecord` 只覆寫傳進去的 key，條件寫入又沿用伺服器回來的 CKRecord 原件，
// 三者合起來＝伺服器上任何這一版不認得的欄位都不會被動到。

struct FamilyRecordExtras: Sendable, Equatable {

    // MARK: - 欄位名（唯一正本，gateway、服務與測試共用）

    enum Key {
        static let syncState         = "extSyncState"
        static let epoch             = "extEpoch"
        static let appliedStarEvents = "extAppliedStarEvents"
        static let decidedStarEvents = "extDecidedStarEvents"
        static let dailyBonus        = "extDailyBonus"
        static let roster            = "extRosterJSON"
        static let deletionLog       = "extDeletionLogJSON"
        static let heldTombstones    = "extHeldTombstonesJSON"
        static let dataHash          = "extDataHash"
        static let starsWritten      = "extStarsWritten"
        static let writer            = "extWriter"

        /// 這一版認得的全部 ext key。**不在這個集合裡的 ext 欄位一律不動**。
        static let all: Set<String> = [
            syncState, epoch, appliedStarEvents, decidedStarEvents, dailyBonus,
            roster, deletionLog, heldTombstones, dataHash, starsWritten, writer
        ]
    }

    // MARK: - 欄位

    var syncState: ExtSyncState?
    var epoch: String?
    var applied = AppliedStarEventSet()
    var decided = DecidedStarEventSet()
    var dailyBonus = DailyBonusRegister()
    var roster: FamilyRosterPayload?
    var deletionLog: [DeletionLogEntry] = []
    var heldTombstones: [HeldTombstone] = []
    var dataHash: String?
    var starsWritten: [UUID: StarsWrittenEntry] = [:]
    var writer: String?

    init() {}

    // MARK: - 解碼（**絕不丟錯**）

    /// 單一欄位解不開時，該欄位當成 nil／空集合，其他欄位照常解，並在 `decodeIssues` 記一筆。
    /// 理由：ext* 壞掉不可以讓整個同步停擺，失效方向必須是「退回 1.16 行為」。
    static func decode(from record: FamilyRecordDTO) -> (extras: FamilyRecordExtras, decodeIssues: [String]) {
        var extras = FamilyRecordExtras()
        var issues: [String] = []
        let ext = record.ext

        extras.epoch = ext[Key.epoch]?.stringValue
        extras.dataHash = ext[Key.dataHash]?.stringValue
        extras.writer = ext[Key.writer]?.stringValue

        if let data = ext[Key.syncState]?.dataValue {
            if let value = try? JSONDecoder.snapshotDecoder.decode(ExtSyncState.self, from: data) {
                extras.syncState = value
            } else {
                issues.append("\(Key.syncState): JSON 解碼失敗")
            }
        }

        if let data = ext[Key.appliedStarEvents]?.dataValue {
            if !AppliedStarEventSet.isWellFormed(data) { issues.append("\(Key.appliedStarEvents): 長度不是 \(AppliedStarEventSet.entryBytes) 的倍數") }
            extras.applied = AppliedStarEventSet.unpack(data)
        }

        if let data = ext[Key.decidedStarEvents]?.dataValue {
            if !DecidedStarEventSet.isWellFormed(data) { issues.append("\(Key.decidedStarEvents): 長度不是 \(DecidedStarEventSet.entryBytes) 的倍數") }
            extras.decided = DecidedStarEventSet.unpack(data)
        }

        if let data = ext[Key.dailyBonus]?.dataValue {
            if let value = try? JSONDecoder.snapshotDecoder.decode(DailyBonusRegister.self, from: data) {
                extras.dailyBonus = value
            } else {
                issues.append("\(Key.dailyBonus): JSON 解碼失敗")
            }
        }

        if let data = ext[Key.roster]?.dataValue {
            if let value = try? JSONDecoder.snapshotDecoder.decode(FamilyRosterPayload.self, from: data) {
                extras.roster = value
            } else {
                issues.append("\(Key.roster): JSON 解碼失敗")
            }
        }

        if let data = ext[Key.deletionLog]?.dataValue {
            if let value = try? JSONDecoder.snapshotDecoder.decode([DeletionLogEntry].self, from: data) {
                extras.deletionLog = value
            } else {
                issues.append("\(Key.deletionLog): JSON 解碼失敗")
            }
        }

        if let data = ext[Key.heldTombstones]?.dataValue {
            if let value = try? JSONDecoder.snapshotDecoder.decode([HeldTombstone].self, from: data) {
                extras.heldTombstones = value
            } else {
                issues.append("\(Key.heldTombstones): JSON 解碼失敗")
            }
        }

        if let data = ext[Key.starsWritten]?.dataValue {
            if let value = try? JSONDecoder.snapshotDecoder.decode([String: StarsWrittenEntry].self, from: data) {
                extras.starsWritten = Dictionary(uniqueKeysWithValues: value.compactMap { key, entry in
                    UUID(uuidString: key).map { ($0, entry) }
                })
                if extras.starsWritten.count != value.count { issues.append("\(Key.starsWritten): 有不是 UUID 的小孩 id") }
            } else {
                issues.append("\(Key.starsWritten): JSON 解碼失敗")
            }
        }

        return (extras, issues)
    }

    // MARK: - 編碼

    /// **只產生 `Key.all` 裡的 key。** 不在回傳字典裡的欄位不會被寫，也就不會被清掉。
    ///
    /// 集合類欄位（applied／decided／dailyBonus／deletionLog／heldTombstones／starsWritten）
    /// 一律寫出——它們是「這一輪的權威值」，空集合也要寫出去才能真的清空；
    /// 純選擇性的字串／物件欄位（syncState／epoch／roster／dataHash／writer）沒有值就不寫。
    func encodedFields() -> [String: FamilyFieldValue] {
        var fields: [String: FamilyFieldValue] = [:]

        if let syncState, let data = try? JSONEncoder.snapshotEncoder.encode(syncState) {
            fields[Key.syncState] = .data(data)
        }
        if let epoch, !epoch.isEmpty { fields[Key.epoch] = .string(epoch) }
        fields[Key.appliedStarEvents] = .data(applied.packed())
        fields[Key.decidedStarEvents] = .data(decided.packed())
        if let data = try? JSONEncoder.snapshotEncoder.encode(dailyBonus) {
            fields[Key.dailyBonus] = .data(data)
        }
        if let roster, let data = try? JSONEncoder.snapshotEncoder.encode(roster) {
            fields[Key.roster] = .data(data)
        }
        if let data = try? JSONEncoder.snapshotEncoder.encode(deletionLog) {
            fields[Key.deletionLog] = .data(data)
        }
        if let data = try? JSONEncoder.snapshotEncoder.encode(heldTombstones) {
            fields[Key.heldTombstones] = .data(data)
        }
        if let dataHash, !dataHash.isEmpty { fields[Key.dataHash] = .string(dataHash) }
        let starsByString = Dictionary(uniqueKeysWithValues: starsWritten.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder.snapshotEncoder.encode(starsByString) {
            fields[Key.starsWritten] = .data(data)
        }
        if let writer, !writer.isEmpty { fields[Key.writer] = .string(writer) }

        return fields
    }

    // MARK: - 雜湊（§4.7）

    /// dataJSON 的 SHA-256，小寫 hex，64 字元。
    static func hash(ofDataJSON data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 讀取時：記錄上有 extEpoch，而且 `SHA256(dataJSON) != extDataHash` → 上一次寫 dataJSON 的是舊版。
    ///
    /// - 沒有 extEpoch（1.17 從來沒寫過這個家庭）→ 一律 false，不做任何判斷。
    /// - 有 extEpoch 但沒有 extDataHash → 也回 false：這是「擴充欄位不完整」，
    ///   要由 §4.6 的 epoch 檢查處理，不該誤報成「舊版覆寫星星」。
    static func wasLastWrittenByLegacyApp(record: FamilyRecordDTO, extras: FamilyRecordExtras) -> Bool {
        guard let epoch = extras.epoch, !epoch.isEmpty else { return false }
        guard let dataJSON = record.dataJSON, let recorded = extras.dataHash, !recorded.isEmpty else { return false }
        return hash(ofDataJSON: dataJSON) != recorded
    }

    // MARK: - epoch（§4.6、§7.3）

    enum EpochDecision: Sendable, Equatable {
        case keep(String)
        /// 沒有 epoch：第一次啟用，或舊版新建了記錄（`reason` 分辨這兩種）。
        case create(String, reason: CreateReason)
        /// AppConfig.generation 比 extSyncState.generation 大 → 換世代。
        case rotate(from: String, to: String, reason: RotateReason)
    }

    /// 設計文件 §5.1 的 `case create(String)` 在這裡多帶一個 reason：§4.6 第 1 條的兩種
    /// 情況（第一次啟用 vs 舊版重建記錄）在 UI 上要講不同的話（後者要「成員重新允許、
    /// 有 N 筆星星等確認」），`recordHasDataJSON` 就是分辨它們的唯一線索。
    enum CreateReason: Sendable, Equatable {
        /// 記錄上沒有 dataJSON——這個家庭的雲端記錄是這一輪才建的。
        case firstActivation
        /// 記錄上有 dataJSON 卻沒有 extEpoch＝擴充欄位被舊版重建掉了（§4.6 第 1 條）。
        case extrasLostToLegacyRebuild
    }

    enum RotateReason: Sendable, Equatable {
        /// 只看 generation（§7.3：裝置離線多久、看到幾次切換都不換 epoch）。
        case generationChanged
    }

    static func decideEpoch(
        current: String?,
        recordHasDataJSON: Bool,
        extSyncState: ExtSyncState?,
        configGeneration: Int64?,
        newEpoch: @Sendable () -> String = { UUID().uuidString }
    ) -> EpochDecision {
        guard let current, !current.isEmpty else {
            return .create(newEpoch(), reason: recordHasDataJSON ? .extrasLostToLegacyRebuild : .firstActivation)
        }
        if let configGeneration, configGeneration > (extSyncState?.generation ?? 0) {
            return .rotate(from: current, to: newEpoch(), reason: .generationChanged)
        }
        return .keep(current)
    }

    /// §4.6 第 1 條的偵測：有 dataJSON 但沒有 extEpoch＝擴充欄位被舊版重建掉了。
    static func extrasLostToLegacyRebuild(current: String?, recordHasDataJSON: Bool) -> Bool {
        recordHasDataJSON && (current?.isEmpty ?? true)
    }

    // MARK: - 修剪（§2.3 的保留期）

    /// 1.17.2 X1（C1）：`pinning` 決定 A／已決定怎麼修剪——`.keep(ids)` 照保留期修剪、但 ids 一律保留（還在 active
    /// 成員記錄上的，`CreatorEventPins`）；`.suspend` 這一輪兩者都不修剪。預設 `.keep([])` ＝ 舊行為（只看天數）。
    /// 全勤暫存器與刪除紀錄不受 `pinning` 影響，照舊修剪。
    mutating func prune(now: Date = .now, retentionDays: UInt32 = AppliedStarEventSet.defaultRetentionDays,
                        pinning: EventPinning = .keep([])) {
        let today = ExtDay.day(for: now)
        if case .keep(let pinned) = pinning {
            applied.prune(today: today, retentionDays: retentionDays, keeping: pinned)
            decided.prune(today: today, retentionDays: retentionDays, keeping: pinned)
        }
        dailyBonus.prune(today: now)
        deletionLog = DeletionLogEntry.pruned(deletionLog, now: now)
    }
}

// MARK: - extSyncState（§2.3）

/// 全家共同依據的雙向狀態與世代。只有建立者寫。
struct ExtSyncState: Codable, Sendable, Equatable {
    var on: Bool
    var generation: Int64
    var decidedAt: Date
    /// 實測前必修第二輪（建議一）：開關**由開轉關那一刻**記錄上的 extEpoch。只在 `on == false` 時有值；
    /// 關閉期間只改 generation 的寫入原樣沿用（那一次寫入本身會換世代，但「關閉那一刻的世代」沒變）。
    ///
    /// 用途：由關轉開時要確認「關閉之後換過世代」（`AppConfigSwitch.reopenNeedsNewGeneration`）。關閉那一輪
    /// 建立者照 1.16 上傳的星星已經含 outbox 裡還沒發布的事件；沒換世代就重新打開，那些事件還是目前世代，
    /// 會被再套用一次（重複加星）。
    ///
    /// optional、沒有值就不寫出：舊版 1.17 解碼時忽略不認得的 key（synthesized Codable），1.16 根本不讀
    /// 這個欄位。舊資料沒有這個值＝不知道關閉時的世代，重開時保守地要求 generation 加 1。
    var offEpoch: String?
    /// 規格 §9 F27 (e)（開啟雙向前必修）：最近幾次**由開轉關那一刻**記錄上的 extEpoch（舊的在前，最多
    /// `closedEpochLimit` 筆）。**重開之後照樣留著**（`offEpoch` 重開就清掉）——帳本要靠它判斷一筆建立者記的退回
    /// 是不是在某一次關閉之前記的（`SwitchCloseHistory.isBeforeLastClose`）。nil＝這個家庭（在這一版起）沒有關過。
    var closedEpochs: [String]?
    /// 同上：**最後一次關閉之後**才出現的 epoch（關閉期間換世代、重開換世代、之後開著時加 generation；舊的在前，
    /// 最多 `epochsSinceCloseLimit` 筆，每次關閉都從頭算）。一個 epoch 不在這裡、而這個家庭關過，就是在最後一次關閉之前
    /// （或關閉那一刻）就有的——在那個 epoch 記下、還沒發布的建立者事件，效果可能已經在關閉期間照 1.16 上傳進了家庭資料。
    /// 單看 `closedEpochs` 不夠：事件記下之後、關閉之前還可能開著換過世代（開著時加 generation），它的 `ep` 就不是
    /// 關閉那一刻的 epoch。超過上限時最舊的掉出去＝被當成「關閉之前」（保守：上卡、預設略過，寧可少）——所以上限要遠大於
    /// 兩次關閉之間實際會換世代的次數（每一次換世代都是 Austin 在 Console 手動加 generation）。
    var epochsSinceClose: [String]?

    /// 兩個清單的上限（在既有的 Bytes 欄位 JSON 裡，每筆約 40 B；關閉之後的 epoch 最多約 2.5 KB）。
    static let closedEpochLimit = 5
    static let epochsSinceCloseLimit = 64

    init(on: Bool, generation: Int64, decidedAt: Date, offEpoch: String? = nil,
         closedEpochs: [String]? = nil, epochsSinceClose: [String]? = nil) {
        self.on = on
        self.generation = generation
        self.decidedAt = decidedAt
        self.offEpoch = offEpoch
        self.closedEpochs = closedEpochs
        self.epochsSinceClose = epochsSinceClose
    }

    /// 真的要寫進**這一筆**記錄時的值：`offEpoch` 以這一筆記錄上的開關與 epoch 重算
    /// （`AppConfigSwitch.offEpochToWrite`）。衝突重試換成較新的記錄時，關閉那一刻的 epoch 要跟著換。
    ///
    /// 規格 §9 F27 (e)：同時續帶並更新關閉紀錄（`closedEpochs`／`epochsSinceClose`），以這一筆記錄為準：
    /// * 由開轉關：記下這一刻記錄上的 epoch（`recordEpoch`），「關閉之後的 epoch」從頭算。
    /// * 這一次寫入換了世代（`writtenEpoch` ≠ `recordEpoch`）而這個家庭關過：新的 epoch 記進「關閉之後」。
    /// * 記錄是關、卻沒有關閉紀錄（這一版之前就關了）：補一筆——關閉那一刻的 epoch 取 `offEpoch`；現在的 epoch
    ///   和它不同＝關閉期間換過世代，那個 epoch 算「關閉之後」。
    /// 從沒關過的家庭兩個欄位都不寫（值是 nil，JSON 不多任何 key）。
    ///
    /// - Parameter writtenEpoch: 這一次寫入要寫的 extEpoch（`CreatorServerState.epoch`：換世代、§4.6 新建之後的值）。
    func resolvingOffEpoch(against recorded: ExtSyncState?, recordEpoch: String?,
                           writtenEpoch: String?) -> ExtSyncState {
        var copy = self
        copy.offEpoch = AppConfigSwitch.offEpochToWrite(current: recorded, desiredOn: on, currentEpoch: recordEpoch)
        var closed = recorded?.closedEpochs ?? []
        var since = recorded?.epochsSinceClose ?? []
        if let recorded, !recorded.on, recorded.closedEpochs == nil {
            let closedAt = recorded.offEpoch ?? recordEpoch ?? ""
            closed = [closedAt]
            since = []
            if let recordEpoch, !recordEpoch.isEmpty, recordEpoch != closedAt { since = [recordEpoch] }
        }
        if recorded?.on == true, !on {
            closed.append(recordEpoch ?? "")
            since = []
        }
        if !closed.isEmpty, let writtenEpoch, !writtenEpoch.isEmpty, writtenEpoch != recordEpoch,
           !since.contains(writtenEpoch) {
            since.append(writtenEpoch)
        }
        copy.closedEpochs = closed.isEmpty ? nil : Array(closed.suffix(Self.closedEpochLimit))
        copy.epochsSinceClose = closed.isEmpty ? nil : Array(since.suffix(Self.epochsSinceCloseLimit))
        return copy
    }

    /// 帳本用的關閉紀錄（規格 §9 F27 (e)）。
    var closeHistory: SwitchCloseHistory {
        SwitchCloseHistory(closedEpochs: closedEpochs ?? [], epochsSinceClose: epochsSinceClose ?? [])
    }
}

/// 規格 §9 F27 (e)：開關的關閉紀錄（`ExtSyncState.closedEpochs`／`epochsSinceClose`）——帳本
/// （`StarEventLedger.apply` 第二趟）用來判斷一筆**建立者記的**退回是不是在最後一次關閉之前記的。
/// 純值：帳本不必知道整個開關狀態。
struct SwitchCloseHistory: Sendable, Equatable {
    var closedEpochs: [String]
    var epochsSinceClose: [String]

    /// 沒有關閉紀錄（沒關過、或這一版之前關過又重開）：沒有任何 epoch 算「關閉之前」，帳本照舊。
    static let none = SwitchCloseHistory(closedEpochs: [], epochsSinceClose: [])

    /// 在 `epoch` 記下的事件是不是在**最後一次關閉之前**（或關閉那一刻）記的：這個家庭關過，而 `epoch` 不是
    /// 最後一次關閉之後才出現的。比紀錄更舊、已經掉出清單的 epoch 也算（保守）。
    func isBeforeLastClose(_ epoch: String) -> Bool {
        guard !closedEpochs.isEmpty else { return false }
        return !epochsSinceClose.contains(epoch)
    }
}

/// 同步實驗室的「最後一輪讀到的家庭記錄 ext on／gen／epoch」（實測前必修 A）。
/// 不含家庭代碼、不含 Apple ID；epoch 只留前 8 碼（對得上 Console 的 E1／E2 就夠）。
struct FamilyRecordSwitchSnapshot: Sendable, Equatable {
    var on: Bool?
    var generation: Int64?
    var epoch: String?
    /// 實測前必修第二輪：開關關閉那一刻的 epoch（`ExtSyncState.offEpoch`），只在關閉時有值。
    var offEpoch: String?

    /// 記錄上**開關與 epoch 都沒有**（開關從沒開過的家庭）→ nil（`FamilySwitchReading.noExtFields`）。
    init?(extras: FamilyRecordExtras) {
        let epoch = extras.epoch.flatMap { $0.isEmpty ? nil : $0 }
        guard extras.syncState != nil || epoch != nil else { return nil }
        self.on = extras.syncState?.on
        self.generation = extras.syncState?.generation
        self.epoch = epoch
        self.offEpoch = extras.syncState?.offEpoch.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `on=… gen=… epoch=…`（實測腳本的「ext 那一行」只看這三個值）；關閉中再多帶 `offEpoch=…`。
    var summary: String {
        var text = "on=\(on.map { $0 ? "true" : "false" } ?? "-") gen=\(generation.map(String.init) ?? "-") "
            + "epoch=\(epoch.map { String($0.prefix(8)) } ?? "-")"
        if let offEpoch { text += " offEpoch=\(offEpoch.prefix(8))" }
        return text
    }
}

/// 同步實驗室「ext 那一行」的來源（實測前必修第二輪建議三）：**這次開 App** 最後一次讀到的 family-<code>。
/// 呼叫端用 `nil` 表示「這次開 App 還沒讀到」，三個 case 分清楚讀到了什麼，並帶讀到的時間。
enum FamilySwitchReading: Sendable, Equatable {
    /// 雲端沒有這個家庭的記錄（新代碼第一次上傳之前，或記錄被刪掉了）。
    case recordMissing(readAt: Date)
    /// 讀到了記錄，但上面沒有 extSyncState 也沒有 extEpoch（開關從沒開過的家庭）。
    case noExtFields(readAt: Date)
    /// 讀到了開關與（或）epoch。
    case ext(FamilyRecordSwitchSnapshot, readAt: Date)

    init(extras: FamilyRecordExtras?, readAt: Date) {
        guard let extras else { self = .recordMissing(readAt: readAt); return }
        if let snapshot = FamilyRecordSwitchSnapshot(extras: extras) {
            self = .ext(snapshot, readAt: readAt)
        } else {
            self = .noExtFields(readAt: readAt)
        }
    }

    var readAt: Date {
        switch self {
        case .recordMissing(let at), .noExtFields(let at), .ext(_, let at): return at
        }
    }

    var snapshot: FamilyRecordSwitchSnapshot? {
        if case .ext(let snapshot, _) = self { return snapshot }
        return nil
    }
}

// MARK: - 天數（§2.3：自 2026-01-01 起算）

enum ExtDay {
    /// 文件上的定義；實際換算用下面的 `epochStart`（2026-01-01T00:00:00Z）。
    static let epochDayComponents = DateComponents(year: 2026, month: 1, day: 1)
    static let epochStart = Date(timeIntervalSince1970: 1_767_225_600)

    static func day(for date: Date) -> UInt32 {
        let seconds = date.timeIntervalSince(epochStart)
        guard seconds > 0 else { return 0 }
        return UInt32(min((seconds / 86_400).rounded(.down), Double(UInt32.max)))
    }

    /// 1.17.1 第二輪 F13：早於 2026-01-01 的時間不可能是真的事件時間（雙向同步 2026 才有），只可能是裝置時鐘被設錯。
    /// `day(for:)` 把它夾成 0，拿來計齡會算出「幾百天前」→ 全部判過期；計齡的地方遇到它要直接當成窗口內。
    static func isBeforeEpoch(_ date: Date) -> Bool { date < epochStart }

    static func date(forDay day: UInt32) -> Date {
        epochStart.addingTimeInterval(TimeInterval(day) * 86_400)
    }
}

// MARK: - extAppliedStarEvents（§2.3）

/// 16 B UUID ＋ 4 B「建立者第一次看到的日子」（UInt32 little-endian），**依 id 排序**打包。
struct AppliedStarEventSet: Sendable, Equatable {

    static let epochDay = ExtDay.epochDayComponents
    static let entryBytes = 20
    /// §2.3：到上限時停止接受新事件，**不修剪窗口內的 id**。
    static let capacity = 8_000
    /// §4.4 I3 的預設保留期；§2.3 縮減時傳 90。
    static let defaultRetentionDays: UInt32 = 120
    /// 接受窗口與保留期之間的安全邊界（兩者一起縮）。
    static let acceptanceMargin: UInt32 = 30

    private(set) var entries: [UUID: UInt32] = [:]

    init() {}
    init(entries: [UUID: UInt32]) { self.entries = entries }

    static func isWellFormed(_ data: Data?) -> Bool {
        guard let data else { return true }
        return data.count % entryBytes == 0
    }

    /// 長度不是 20 的倍數 → 空集合（由 `FamilyRecordExtras.decode` 記一筆 issue）。
    static func unpack(_ data: Data?) -> AppliedStarEventSet {
        var set = AppliedStarEventSet()
        guard let data, !data.isEmpty, data.count % entryBytes == 0 else { return set }
        let bytes = [UInt8](data)
        var offset = 0
        while offset + entryBytes <= bytes.count {
            guard let id = ExtBinary.uuid(from: bytes[offset ..< (offset + 16)]) else { break }
            let day = ExtBinary.uint32(from: bytes[(offset + 16) ..< (offset + 20)])
            set.insert(id, firstSeenDay: day)
            offset += entryBytes
        }
        return set
    }

    func packed() -> Data {
        var data = Data(capacity: entries.count * Self.entryBytes)
        for (id, day) in entries.sorted(by: { ExtBinary.less($0.key, $1.key) }) {
            data.append(contentsOf: ExtBinary.bytes(of: id))
            data.append(contentsOf: ExtBinary.bytes(of: day))
        }
        return data
    }

    func contains(_ id: UUID) -> Bool { entries[id] != nil }
    var count: Int { entries.count }
    var isAtCapacity: Bool { entries.count >= Self.capacity }

    /// 只新增，不移除（§4.4 I1 單調）。已存在的 id **不更新** firstSeenDay。
    mutating func insert(_ id: UUID, firstSeenDay: UInt32) {
        guard entries[id] == nil else { return }
        entries[id] = firstSeenDay
    }

    /// 批次版（PR6a 步驟 6：`StarApplyResult.newlyApplied` 一次進 A）。逐筆走同一條路，
    /// 所以「已存在的 id 不更新 firstSeenDay」的規則不會因為批次而鬆掉——
    /// 更新 firstSeenDay 等於把 id 的保留期往後延，I3 的「修剪時事件一定已經超過接受窗口」
    /// 就不再成立（那正是同一筆事件被套用第二次的路）。
    mutating func insert(_ entries: [UUID: UInt32]) {
        for (id, day) in entries { insert(id, firstSeenDay: day) }
    }

    /// 修剪超過 `retentionDays` 的 id。`keeping` 裡的 id 不論天數一律保留（1.17.2 X1 C1：還在成員記錄上的）。
    mutating func prune(today: UInt32, retentionDays: UInt32 = defaultRetentionDays, keeping: Set<UUID> = []) {
        entries = entries.filter { id, day in
            guard today > day, !keeping.contains(id) else { return true }
            return today - day <= retentionDays
        }
    }

    /// 目前的接受窗口＝保留期 − 30（§4.4 I3 的安全邊界，兩者一起縮）。
    static func acceptanceWindowDays(retentionDays: UInt32) -> UInt32 {
        retentionDays > acceptanceMargin ? retentionDays - acceptanceMargin : 0
    }
}

// MARK: - extDecidedStarEvents（§2.3、§4.6）

/// 16 B UUID ＋ 1 B decision ＋ 4 B 決定日＝21 B。
struct DecidedStarEventSet: Sendable, Equatable {

    enum Decision: UInt8, Sendable, Equatable {
        case applied = 1
        case skipped = 2
    }

    struct Entry: Sendable, Equatable {
        var decision: Decision
        var day: UInt32
    }

    static let entryBytes = 21

    private(set) var entries: [UUID: Entry] = [:]

    init() {}
    init(entries: [UUID: Entry]) { self.entries = entries }

    static func isWellFormed(_ data: Data?) -> Bool {
        guard let data else { return true }
        return data.count % entryBytes == 0
    }

    static func unpack(_ data: Data?) -> DecidedStarEventSet {
        var set = DecidedStarEventSet()
        guard let data, !data.isEmpty, data.count % entryBytes == 0 else { return set }
        let bytes = [UInt8](data)
        var offset = 0
        while offset + entryBytes <= bytes.count {
            defer { offset += entryBytes }
            guard let id = ExtBinary.uuid(from: bytes[offset ..< (offset + 16)]) else { break }
            // 認不得的 decision 位元組：只略過這一筆，其他照常。
            guard let decision = Decision(rawValue: bytes[offset + 16]) else { continue }
            let day = ExtBinary.uint32(from: bytes[(offset + 17) ..< (offset + 21)])
            set.entries[id] = Entry(decision: decision, day: day)
        }
        return set
    }

    func packed() -> Data {
        var data = Data(capacity: entries.count * Self.entryBytes)
        for (id, entry) in entries.sorted(by: { ExtBinary.less($0.key, $1.key) }) {
            data.append(contentsOf: ExtBinary.bytes(of: id))
            data.append(entry.decision.rawValue)
            data.append(contentsOf: ExtBinary.bytes(of: entry.day))
        }
        return data
    }

    func decision(for id: UUID) -> Decision? { entries[id]?.decision }
    var count: Int { entries.count }

    /// 家長最後一次的決定覆寫先前的決定。
    mutating func record(_ id: UUID, _ decision: Decision, day: UInt32) {
        entries[id] = Entry(decision: decision, day: day)
    }

    /// 同 `AppliedStarEventSet.prune`：`keeping` 裡的 id 不論天數一律保留。
    mutating func prune(today: UInt32, retentionDays: UInt32 = AppliedStarEventSet.defaultRetentionDays,
                        keeping: Set<UUID> = []) {
        entries = entries.filter { id, entry in
            guard today > entry.day, !keeping.contains(id) else { return true }
            return today - entry.day <= retentionDays
        }
    }
}

// MARK: - extDailyBonus（§2.3、§4.2）

/// `{childId: {yyyyMMdd: {amount, opId, at}}}`，只留最近 7 天。
struct DailyBonusRegister: Codable, Sendable, Equatable {

    struct Slot: Codable, Sendable, Equatable {
        var amount: Int
        var opId: UUID
        /// PR4（§4.2 的亂序保護）：決定這一格金額的那筆 bonusset 事件、**夾限後**的 `at`。
        ///
        /// 沒有這個欄位就做不到「這一格已經被更新的操作決定過 → 後到的舊事件 δ＝0」，
        /// 亂序重放會把已經撤銷的全勤再加回來（F1）。
        /// optional 是為了相容 PR3 寫出的舊 JSON：解出 nil 時視為 `.distantPast`，
        /// 照常被任何新事件決定。寫出的鉤子在 PR6a。
        var at: Date?

        init(amount: Int, opId: UUID, at: Date? = nil) {
            self.amount = amount
            self.opId = opId
            self.at = at
        }
    }

    var byChild: [UUID: [String: Slot]] = [:]

    static let defaultKeepingDays = 7

    init() {}
    init(byChild: [UUID: [String: Slot]]) { self.byChild = byChild }

    /// 線上格式是 `{childId 字串: {yyyyMMdd: Slot}}`（規格 §2.3）。Swift 的
    /// synthesized Codable 會把 `[UUID: …]` 寫成交錯陣列，所以自己寫。
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([String: [String: Slot]].self)
        byChild = Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in
            UUID(uuidString: key).map { ($0, value) }
        })
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Dictionary(uniqueKeysWithValues: byChild.map { ($0.key.uuidString, $0.value) }))
    }

    /// `yyyyMMdd`，**曆法固定是公曆**，只沿用傳進來的時區。
    ///
    /// iOS 的「設定 → 一般 → 語言與地區 → 行事曆」可以把 `Calendar.current` 換成
    /// 民國曆／和曆／佛曆。同一時刻、同一時區下，`dateComponents` 分別算出
    /// 20260921／01150921／00080921／25690921——四個都是 8 位數字，
    /// 全部通過 `StarEventSource.parseDailyBonus` 的格式檢查，所以不會有任何地方報錯：
    ///
    /// - **重複加星（F1）**：家裡一台公曆、一台民國曆，同一天核准同一個指派算出不同的
    ///   `src`（`asg:<指派>:<日期>:award`）→ 不同的 UUIDv5 → 各套用一次。全勤更嚴重：
    ///   `bonusset:<childId>:<日期>` 會分成兩格，各自全額生效。
    /// - **星星遺失（F2）**：建立者公曆、成員民國曆時，暫存器的 cutoff 是字串比大小，
    ///   `"01150921" < "20260915"` 成立，成員送來的全勤事件會被判成過期、永遠不套用。
    ///
    /// 跨時區仍然是已知限制（§9 F19）：這裡只消掉「曆法」這一個變數，時區照傳進來的走。
    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = gregorian(like: calendar).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// 公曆＋傳進來的時區。日期加減也走它，非公曆曆法的 `date(byAdding:)` 才不會有別的行為。
    static func gregorian(like calendar: Calendar) -> Calendar {
        guard calendar.identifier != .gregorian else { return calendar }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    func amount(childId: UUID, dayKey: String) -> Int { byChild[childId]?[dayKey]?.amount ?? 0 }

    mutating func set(_ slot: Slot, childId: UUID, dayKey: String) {
        byChild[childId, default: [:]][dayKey] = slot
    }

    /// 只保留最近 `keepingDays` 天（含今天）；壞掉的日期 key 直接丟掉。
    mutating func prune(today: Date, keepingDays: Int = defaultKeepingDays, calendar: Calendar = .current) {
        let gregorian = Self.gregorian(like: calendar)
        let cutoffDate = gregorian.date(byAdding: .day, value: -(max(keepingDays, 1) - 1), to: today) ?? today
        let cutoff = Self.dayKey(for: cutoffDate, calendar: gregorian)
        var pruned: [UUID: [String: Slot]] = [:]
        for (child, days) in byChild {
            let kept = days.filter { key, _ in
                key.count == 8 && key.allSatisfy(\.isNumber) && key >= cutoff
            }
            if !kept.isEmpty { pruned[child] = kept }
        }
        byChild = pruned
    }
}

// MARK: - extRosterJSON（§2.3）

/// PR3 做編解碼；狀態機在 PR6a 的 `FamilyRoster`。
struct FamilyRosterPayload: Codable, Sendable, Equatable {

    static let currentVersion = 1

    var v: Int = currentVersion
    var members: [Member] = []

    struct Member: Codable, Sendable, Equatable {
        var memberId: String
        var recordName: String
        var label: String?
        /// pending / active / removed
        var status: String
        var firstSeenAt: Date
        var decidedAt: Date?
        var absorbedTag: String?
        var lastMergedAt: Date?
        /// PR6a：這一輪批次讀／發現查詢**看到這筆記錄**的時間（§3.2 步驟 4a、§3.5「久未同步」）。
        ///
        /// `lastMergedAt` 只有真的合併過內容才寫，pending 的成員永遠是 nil，所以
        /// 「他還在不在」需要另一格。optional：1.17 較早的 payload 解出來是 nil，
        /// `Codable` 的合成 init 不會丟錯（向後相容，不必換 extEpoch）。
        var lastSeenAt: Date?
        /// PR6a：批次讀回 unknownItem（記錄已不在）的第一次時間。記錄回來就清成 nil。
        /// **不從名單刪掉**——是不是要移除由家長決定（§3.5）。
        var missingSince: Date?

        init(memberId: String, recordName: String, label: String? = nil, status: String,
             firstSeenAt: Date, decidedAt: Date? = nil, absorbedTag: String? = nil,
             lastMergedAt: Date? = nil, lastSeenAt: Date? = nil, missingSince: Date? = nil) {
            self.memberId = memberId
            self.recordName = recordName
            self.label = label
            self.status = status
            self.firstSeenAt = firstSeenAt
            self.decidedAt = decidedAt
            self.absorbedTag = absorbedTag
            self.lastMergedAt = lastMergedAt
            self.lastSeenAt = lastSeenAt
            self.missingSince = missingSince
        }
    }

    init(v: Int = currentVersion, members: [Member] = []) {
        self.v = v
        self.members = members
    }
}

// MARK: - extDeletionLogJSON（§5.3）

/// 最近 30 天由成員發起的刪除**摘要**（不放被刪資料本身）。
struct DeletionLogEntry: Codable, Sendable, Equatable {

    static let retentionDays = 30
    static let limit = 200

    /// §4.3 夾到 0 的紀錄。`entityId` 是小孩 id，`title` 是少算的數量。
    /// 卡片（「星星不足，已從 0 起算」）在 PR7；6a 只負責把紀錄寫進去。
    static let starsClampedKind = "starsClamped"

    var kind: String
    var entityId: String
    var deletedAt: Date
    var title: String?
    var byMemberId: String?
    var byLabel: String?
    var publishedAt: Date?
    var vaultRef: String?
    /// 已保留 / 已復原 / 已撤銷（nil＝還沒決定）
    var decision: String?
    /// PR7 B5-1：存有完整資料那台裝置的**顯示名**。`vaultRef` 的前半仍是 per-install 識別碼
    /// （比對鍵，格式不動）——這一欄只給「完整資料存在『…』」的文案用。
    /// 實測前必修 B：值是建立者在那台自己取的「這台裝置的名稱」（`CreatorDeviceLabel`），沒取就是 nil；
    /// **不寫真實裝置名**（這一欄 `_world` 可讀）。和 `vaultRef` 綁在一起：參照換成另一台時名字跟著換
    /// （`CreatorPublishPlanner.mergeDeletionLog`）。
    /// optional：舊 build 解到不認識的欄位會丟掉、舊資料解出來是 nil（UI 退回「另一台家長裝置」）；
    /// 舊資料已寫的名字照常顯示。
    var vaultDeviceName: String?

    init(kind: String, entityId: String, deletedAt: Date, title: String? = nil,
         byMemberId: String? = nil, byLabel: String? = nil, publishedAt: Date? = nil,
         vaultRef: String? = nil, decision: String? = nil, vaultDeviceName: String? = nil) {
        self.kind = kind
        self.entityId = entityId
        self.deletedAt = deletedAt
        self.title = title
        self.byMemberId = byMemberId
        self.byLabel = byLabel
        self.publishedAt = publishedAt
        self.vaultRef = vaultRef
        self.decision = decision
        self.vaultDeviceName = vaultDeviceName
    }

    /// 30 天、上限 200 筆（先丟舊的）。
    static func pruned(_ entries: [DeletionLogEntry], now: Date = .now,
                       retentionDays: Int = retentionDays, limit: Int = limit) -> [DeletionLogEntry] {
        let cutoff = now.addingTimeInterval(-TimeInterval(retentionDays) * 86_400)
        let fresh = entries.filter { $0.deletedAt >= cutoff }
        guard fresh.count > limit else { return fresh }
        return Array(fresh.sorted { $0.deletedAt > $1.deletedAt }.prefix(limit))
    }
}

// MARK: - extHeldTombstonesJSON（§5.4）

/// 延遲發布中的小孩刪除。期限到了就併入一般合併流程。
struct HeldTombstone: Codable, Sendable, Equatable {

    var childId: UUID
    /// 成員寫出標記的時間。
    var tombstoneAt: Date
    /// `tombstoneAt ＋ heldChildDeletionHours`。
    var heldUntil: Date
    var byMemberId: String?
    var byLabel: String?

    init(childId: UUID, tombstoneAt: Date, heldUntil: Date, byMemberId: String? = nil, byLabel: String? = nil) {
        self.childId = childId
        self.tombstoneAt = tombstoneAt
        self.heldUntil = heldUntil
        self.byMemberId = byMemberId
        self.byLabel = byLabel
    }

    func isDue(at now: Date) -> Bool { now >= heldUntil }

    static func heldUntil(tombstoneAt: Date, hours: Int64) -> Date {
        tombstoneAt.addingTimeInterval(TimeInterval(max(hours, 0)) * 3_600)
    }
}

// MARK: - extStarsWritten（§2.3、§4.7）

/// 線上格式是位置陣列 `[currentStars, totalStarsEarned, starsUpdatedAt]`（規格 §2.3）。
struct StarsWrittenEntry: Codable, Sendable, Equatable {

    var currentStars: Int
    var totalStarsEarned: Int
    var starsUpdatedAt: Date

    init(currentStars: Int, totalStarsEarned: Int, starsUpdatedAt: Date) {
        self.currentStars = currentStars
        self.totalStarsEarned = totalStarsEarned
        self.starsUpdatedAt = starsUpdatedAt
    }

    /// 從 §4.3 的星星值建構。欄位是非 optional 的：時鐘缺的寫 `.distantPast`
    /// （寫 now 會讓下一輪把自己誤判成「舊版改過」，§4.7）。
    init(_ value: StarsValue) {
        self.init(currentStars: value.currentStars,
                  totalStarsEarned: value.totalStarsEarned,
                  starsUpdatedAt: value.starsUpdatedAt ?? .distantPast)
    }

    /// 還原成 §4.3 的星星值：`.distantPast` 就是「沒有時鐘」（和 `init(_:)` 互為反函式）。
    var starsValue: StarsValue {
        StarsValue(currentStars: currentStars, totalStarsEarned: totalStarsEarned,
                   starsUpdatedAt: starsUpdatedAt == .distantPast ? nil : starsUpdatedAt)
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        currentStars = try container.decode(Int.self)
        totalStarsEarned = try container.decode(Int.self)
        starsUpdatedAt = try container.decode(Date.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(currentStars)
        try container.encode(totalStarsEarned)
        try container.encode(starsUpdatedAt)
    }
}

// MARK: - 二進位小工具

enum ExtBinary {

    static func bytes(of id: UUID) -> [UInt8] {
        withUnsafeBytes(of: id.uuid) { Array($0) }
    }

    static func bytes(of value: UInt32) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }

    static func uuid(from slice: ArraySlice<UInt8>) -> UUID? {
        guard slice.count == 16 else { return nil }
        var raw = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &raw) { destination in
            for (index, byte) in slice.enumerated() { destination[index] = byte }
        }
        return UUID(uuid: raw)
    }

    static func uint32(from slice: ArraySlice<UInt8>) -> UInt32 {
        var value: UInt32 = 0
        for (index, byte) in slice.enumerated() where index < 4 {
            value |= UInt32(byte) << (8 * UInt32(index))
        }
        return value
    }

    /// 打包順序＝UUID 的 16 個位元組由前往後比大小（穩定、和平台無關）。
    static func less(_ lhs: UUID, _ rhs: UUID) -> Bool {
        let a = bytes(of: lhs)
        let b = bytes(of: rhs)
        for index in 0 ..< 16 where a[index] != b[index] {
            return a[index] < b[index]
        }
        return false
    }
}
