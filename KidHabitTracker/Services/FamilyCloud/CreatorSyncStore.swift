import Foundation

// MARK: - 建立者路線的本機狀態（SYNC_1.17_SPEC.md §2.6、§4.6、§5.2、§5.3；SYNC_PR6A_DESIGN.md §5）
//
// 三份狀態，一個檔案：
//
//   AppliedMirror.<code>          最近一次**成功寫出去**的 A、已決定集合與全勤暫存器。
//                                 只在步驟 7 寫；只在步驟 2 偵測到 ext 被舊版重建時讀（§4.6）。
//   ApprovedOldGeneration.<code>  家長在確認卡上對「舊世代事件」按的［套用］／［略過］。
//                                 **綁 epoch**：世代再換一次，同意就作廢（§4.6、F17）。
//   PinState.<code>（1.17.3）     輪流讀的上次嘗試時間、每位 active 成員的保留記憶、從沒讀到的起算時間（審查 P3-2）。
//                                 回合開頭讀、步驟 7 寫（只記成功的那一輪）。
//
// 位置和 outbox 同一個目錄（`Application Support/SyncOutbox/`），寫入共用
// `StarEventOutbox.writeAtomicallyWithFsync`（內容 fsync → rename → 目錄 fsync）：
// 斷電時「星星改了、記帳沒落地」正是 F1／F2 的核心，兩份狀態都不能用 `.atomic` 了事。
//
// **這個檔案不會在開關關閉時被執行**：唯一的呼叫點在建立者路線（`performCreatorSync`），
// 而建立者分流的前提是 `FamilySyncRoute.decide` 回 `.creator`，它的第一行是
// `guard effectiveOn else { return .legacy }`。

// MARK: - AppliedMirror（§4.6 第 1 條）

/// 「這台上一次成功寫進 family-`<code>` 的記帳」。舊版新建記錄把 ext* 洗掉時，用它還原。
struct AppliedMirror: Sendable, Equatable {

    /// 寫出這一份時記錄上的 extEpoch。
    var epoch: String
    var applied: AppliedStarEventSet
    var decided: DecidedStarEventSet
    var register: DailyBonusRegister
    /// 這一次寫出去的 `extStarsWritten`（§4.7）。它同時是等家長決定刪除的小孩的**基準暫存**
    /// （設計 §5.5）：舊版重建把 ext 洗掉時，parked 小孩的最後 canonical 值只剩這裡還有。
    var starsWritten: [UUID: StarsWrittenEntry]
    /// `starsWritten` 裡**續帶**的小孩：記錄上既有、但這台既不認得（不在 store）也沒 park 的
    /// ——另一台建立者裝置 park 的小孩（設計 §5.5 的續帶）。分開記的理由：下一輪判斷「這台上一輪
    /// 認得誰」（`recognizedChildIds`）要把他們排除，否則續帶一輪之後就會被當成「這台認得、現在
    /// 卻沒有了＝這台按了［刪除］」而把暫存丟掉。
    var carriedForward: Set<UUID>
    var savedAt: Date

    init(epoch: String,
         applied: AppliedStarEventSet = AppliedStarEventSet(),
         decided: DecidedStarEventSet = DecidedStarEventSet(),
         register: DailyBonusRegister = DailyBonusRegister(),
         starsWritten: [UUID: StarsWrittenEntry] = [:],
         carriedForward: Set<UUID> = [],
         savedAt: Date) {
        self.epoch = epoch
        self.applied = applied
        self.decided = decided
        self.register = register
        self.starsWritten = starsWritten
        self.carriedForward = carriedForward
        self.savedAt = savedAt
    }

    /// 這台上一次寫出去時**認得**的小孩：在快照裡的、或這台自己 park 的——不含續帶的。
    /// 步驟 6 用它決定記錄上既有、這一輪卻不在快照也沒 park 的暫存項目該丟還是續帶（設計 §5.5）：
    /// 認得 → 這台按了［刪除］（或刪除已鏡射過來）→ 丟；不認得 → 另一台 park 的 → 續帶。
    var recognizedChildIds: Set<UUID> { Set(starsWritten.keys).subtracting(carriedForward) }

    /// §4.6 第 1 條的還原：把鏡像聯集回這一輪要寫出去的 ext。
    ///
    /// - `applied`／`decided` **一律還原**（只新增，符合 I1 單調）。
    /// - `register`（全勤暫存器）只有在「伺服器上現在根本沒有 epoch」時才還原：
    ///   那正是舊版重建記錄的情況，鏡像就是為它存在的。規格 §4.6 只寫了還原 A 與已決定，
    ///   但暫存器不還原的話，同一天後續的 bonusset 會拿 0 當基準再加一次（重複加星，F1）——
    ///   `StarSimulator.recoverExtrasIfNeeded` 就是這樣做的，PR 說明要列出這一條補充。
    ///   伺服器上有 epoch 而且和鏡像不同時（中間換過世代），**不還原暫存器**：
    ///   跨世代的全勤目標值沒有意義（設計 §5.1 的安全閥）。
    /// - `starsWritten` 只補記錄上還沒有的小孩、**不看 epoch**：它是 canonical 的星星值，不是
    ///   事件記帳，換世代不影響它的意義。dataJSON 還有的小孩在步驟 6 會被 `starsWritten(of:)`
    ///   重算覆蓋；真正靠它的是 dataJSON 已經沒有的 parked 小孩（設計 §5.5）。
    func restored(into extras: FamilyRecordExtras, serverEpoch: String?) -> FamilyRecordExtras {
        var next = extras
        for (id, day) in applied.entries { next.applied.insert(id, firstSeenDay: day) }
        for (id, entry) in decided.entries where next.decided.decision(for: id) == nil {
            next.decided.record(id, entry.decision, day: entry.day)
        }
        for (id, entry) in starsWritten where next.starsWritten[id] == nil { next.starsWritten[id] = entry }
        let serverHasOtherEpoch = (serverEpoch.map { !$0.isEmpty && $0 != epoch }) ?? false
        guard !serverHasOtherEpoch else { return next }
        for (child, days) in register.byChild {
            for (day, slot) in days where next.dailyBonus.byChild[child]?[day] == nil {
                next.dailyBonus.set(slot, childId: child, dayKey: day)
            }
        }
        return next
    }
}

// MARK: - ApprovedOldGeneration（§4.6、設計 §5.3）

/// 家長對舊世代事件的決定。**一定要綁 epoch**：家長是對「上一個世代的那一批」按的［套用］，
/// 世代再換一次同意就作廢，否則會變成永久白名單 → 事件在新世代又被套用一次（F17／F1）。
struct OldGenerationDecisions: Sendable, Equatable {

    var epoch: String
    /// 家長按［套用］：進 `StarApplyInput.approvedOldGenerationIds`，真的套用成功之後
    /// 在**同一次條件寫入**裡以 `.applied` 寫進 `extDecidedStarEvents`（否則下一輪還會再問）。
    var applied: Set<UUID>
    /// 家長按［略過］：以 `.skipped` 寫進 `extDecidedStarEvents`。
    var skipped: Set<UUID>

    init(epoch: String, applied: Set<UUID> = [], skipped: Set<UUID> = []) {
        self.epoch = epoch
        self.applied = applied
        self.skipped = skipped
    }

    var isEmpty: Bool { applied.isEmpty && skipped.isEmpty }
}

// MARK: - PendingPublishJournal 的 6a 介面（本體在 6b）

/// (h) 刪除偵測的結果：已偵測、**還沒成功寫進 `extDeletionLogJSON`** 的摘要。
///
/// 6a 只留介面。衝突重試不清、不重算——日誌是持久檔案，只有「這一輪的 `saveFamilyRecord`
/// 真的成功」之後才把已經寫出去的項目移除（步驟 7），本機已被第一次合併改過也不會漏記（F3）。
protocol PendingPublishSource: Sendable {
    func entries(code: String) -> [DeletionLogEntry]
    func clear(_ written: [DeletionLogEntry], code: String)
}

/// 6a 的預設實作：永遠空、清了也不做事 ⇒ **6a 不改變 1.16 的刪除行為**。
struct EmptyPendingPublishSource: PendingPublishSource {
    init() {}
    func entries(code: String) -> [DeletionLogEntry] { [] }
    func clear(_ written: [DeletionLogEntry], code: String) {}
}

// MARK: - 檔案

/// `AppliedMirror.<code>` 與 `ApprovedOldGeneration.<code>` 的持久層。
///
/// 值型別、`Sendable`、目錄可注入（測試用暫存目錄），本身不持有狀態：
/// 每個動作都是「讀檔 → 改 → 整檔同步寫回（含 fsync）」，和 `StarEventOutbox` 同一個模式。
struct CreatorSyncStore: Sendable {

    let directory: URL

    /// 正式位置：`Application Support/SyncOutbox/`（和 outbox 同一個目錄）。
    static func `default`() -> CreatorSyncStore {
        CreatorSyncStore(directory: StarEventOutbox.default().directory)
    }

    init(directory: URL) {
        self.directory = directory
    }

    func fileURL(code: String) -> URL {
        directory.appendingPathComponent("\(code).creator.json")
    }

    // MARK: 讀

    /// 解不開就當成沒有（回 nil）：鏡像只是「還原用的備援」，讀壞了最多就是退回
    /// 「無法還原的事件改為等家長確認」（§4.6），不該讓同步停擺。
    func loadMirror(code: String) -> AppliedMirror? {
        load(code: code)?.mirror?.value
    }

    /// 家長的決定。**epoch 不同就整份丟掉**（§4.6：同意跟著世代作廢）。
    func loadApprovals(code: String, epoch: String) -> OldGenerationDecisions {
        guard let stored = load(code: code)?.decisions, stored.epoch == epoch else {
            return OldGenerationDecisions(epoch: epoch)
        }
        return stored.value
    }

    // MARK: 寫

    /// 步驟 7 第 3 項：寫出去成功之後才更新鏡像，內容＝剛剛真的寫出去的那一版。
    @discardableResult
    func saveMirror(_ mirror: AppliedMirror, code: String) -> Bool {
        var file = load(code: code) ?? StoredFile()
        file.mirror = StoredMirror(mirror)
        return write(file, code: code)
    }

    /// 家長在確認卡上按下［套用］／［略過］。epoch 不同時整份換掉（舊世代的決定作廢）。
    @discardableResult
    func recordDecision(_ ids: Set<UUID>, decision: DecidedStarEventSet.Decision,
                        code: String, epoch: String) -> Bool {
        guard !ids.isEmpty else { return false }
        var file = load(code: code) ?? StoredFile()
        var decisions = file.decisions.map { $0.epoch == epoch ? $0.value : OldGenerationDecisions(epoch: epoch) }
            ?? OldGenerationDecisions(epoch: epoch)
        switch decision {
        case .applied:
            decisions.applied.formUnion(ids)
            decisions.skipped.subtract(ids)
        case .skipped:
            decisions.skipped.formUnion(ids)
            decisions.applied.subtract(ids)
        }
        file.decisions = StoredDecisions(decisions)
        return write(file, code: code)
    }

    /// 步驟 7 第 5 項：**只移除這一輪真的處理掉的 id**，絕不整份覆蓋。
    ///
    /// 同步進行中家長可能又按了一筆（`await` 期間 `@MainActor` 可重入，F15）：
    /// 整份寫回會把剛按的那一筆蓋掉，使用者看到卡片按了沒反應。
    @discardableResult
    func clearApprovals(_ ids: Set<UUID>, code: String, epoch: String) -> Bool {
        guard !ids.isEmpty, var file = load(code: code), let stored = file.decisions else { return false }
        guard stored.epoch == epoch else { return false }
        var decisions = stored.value
        let before = decisions.applied.count + decisions.skipped.count
        decisions.applied.subtract(ids)
        decisions.skipped.subtract(ids)
        guard decisions.applied.count + decisions.skipped.count != before else { return false }
        file.decisions = decisions.isEmpty ? nil : StoredDecisions(decisions)
        return write(file, code: code)
    }

    // MARK: 保留狀態（1.17.3，審查 P3-2）

    /// 建立者路線回合開頭讀一次（和鏡像同一處）。沒有、或解不開＝空狀態（第一次啟用、1.17.2 留下的檔、降版又升版）：
    /// 空狀態的行為＝1.17.2（沒讀到的 active 成員在 30 天內整輪不修剪），方向安全。
    func loadPins(code: String) -> PinState {
        load(code: code)?.pins?.value ?? PinState()
    }

    /// 步驟 7：**發布成功之後**才存（和鏡像一樣只記成功的那一輪；失敗的那一輪下一輪會重讀同一批）。
    /// 讀-改-寫整個檔：鏡像與家長的舊世代決定原樣保留。空狀態＝把區塊拿掉。
    @discardableResult
    func savePins(_ pins: PinState, code: String) -> Bool {
        var file = load(code: code) ?? StoredFile()
        file.pins = pins.isEmpty ? nil : StoredPinState(pins)
        return write(file, code: code)
    }

    /// 「只清除這台」、離開家庭、刪除整個家庭時一起清掉（§3.5、§3.6）。
    /// 唯一的呼叫點是 `MemberDeparture.clearLocalSyncState`（三條路都經過它）。
    /// 檔案不在就什麼都不做（和 `StarEventOutbox.clear` 同一個寫法）。
    func clear(code: String) {
        guard !code.isEmpty else { return }
        let url = fileURL(code: code)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - 內部：檔案格式

    private struct StoredFile: Codable {
        var v: Int = 1
        var mirror: StoredMirror?
        var decisions: StoredDecisions?
        /// 1.17.3（審查 P3-2）：建立者本機的保留狀態（輪流讀、保留記憶、lapsed）。optional，見 `StoredPinState`。
        var pins: StoredPinState?
    }

    /// 1.17.3：`pins` 是 optional——1.17.2 以前的檔沒有它照樣解得開（＝空狀態）；舊 build 讀到會忽略、重寫時丟掉
    /// （＝回到 1.17.2 的行為）。`saveMirror`／`recordDecision`／`clearApprovals` 都是讀-改-寫整個檔，不會把它洗掉；
    /// `clear(code:)` 整檔刪（離開、只清除這台、刪家庭都會清）。
    private struct StoredPinState: Codable {
        var lastAttemptedAt: [String: Date]?
        var memory: [String: StoredMemory]?
        var firstMissedAt: [String: Date]?

        /// 一位成員的記憶：事件 id 16 B 一筆打包（排序＝`ExtBinary.less`，JSON 裡是 base64）。
        struct StoredMemory: Codable {
            var ids: Data
            var readAt: Date
        }

        init(_ state: PinState) {
            lastAttemptedAt = state.lastAttemptedAt.isEmpty ? nil : state.lastAttemptedAt
            firstMissedAt = state.firstMissedAt.isEmpty ? nil : state.firstMissedAt
            memory = state.memory.isEmpty ? nil : state.memory.mapValues { entry in
                var data = Data(capacity: entry.ids.count * 16)
                for id in entry.ids.sorted(by: ExtBinary.less) { data.append(contentsOf: ExtBinary.bytes(of: id)) }
                return StoredMemory(ids: data, readAt: entry.readAt)
            }
        }

        var value: PinState {
            PinState(lastAttemptedAt: lastAttemptedAt ?? [:],
                     memory: (memory ?? [:]).mapValues { stored in
                         let bytes = [UInt8](stored.ids)
                         var ids: Set<UUID> = []
                         var offset = 0
                         while offset + 16 <= bytes.count {
                             if let id = ExtBinary.uuid(from: bytes[offset ..< offset + 16]) { ids.insert(id) }
                             offset += 16
                         }
                         return PinState.Memory(ids: ids, readAt: stored.readAt)
                     },
                     firstMissedAt: firstMissedAt ?? [:])
        }
    }

    /// A 與已決定集合在線上是二進位打包的（20 B／21 B 一筆），存檔沿用同一份打包器，
    /// JSON 的 `Data` 走 base64——和 `extAppliedStarEvents` 逐位元同一份資料。
    private struct StoredMirror: Codable {
        var epoch: String
        var applied: Data
        var decided: Data
        var register: DailyBonusRegister
        /// 和線上的 `extStarsWritten` 同一種寫法（小孩 id 字串 → 位置陣列）。optional：
        /// 沒有這個欄位的舊檔照樣解得開（＝空）。
        var starsWritten: [String: StarsWrittenEntry]?
        /// `starsWritten` 裡續帶的小孩 id。optional，同上：舊檔沒有＝空（＝全部當成這台認得的）。
        var carriedForward: [String]?
        var savedAt: Date

        init(_ mirror: AppliedMirror) {
            epoch = mirror.epoch
            applied = mirror.applied.packed()
            decided = mirror.decided.packed()
            register = mirror.register
            starsWritten = mirror.starsWritten.isEmpty
                ? nil
                : Dictionary(uniqueKeysWithValues: mirror.starsWritten.map { ($0.key.uuidString, $0.value) })
            carriedForward = mirror.carriedForward.isEmpty
                ? nil
                : mirror.carriedForward.map(\.uuidString).sorted()
            savedAt = mirror.savedAt
        }

        var value: AppliedMirror {
            AppliedMirror(epoch: epoch,
                          applied: AppliedStarEventSet.unpack(applied),
                          decided: DecidedStarEventSet.unpack(decided),
                          register: register,
                          starsWritten: Dictionary(uniqueKeysWithValues: (starsWritten ?? [:]).compactMap {
                              key, entry in UUID(uuidString: key).map { ($0, entry) }
                          }),
                          carriedForward: Set((carriedForward ?? []).compactMap { UUID(uuidString: $0) }),
                          savedAt: savedAt)
        }
    }

    private struct StoredDecisions: Codable {
        var epoch: String
        var applied: [UUID]
        var skipped: [UUID]

        init(_ decisions: OldGenerationDecisions) {
            epoch = decisions.epoch
            applied = decisions.applied.sorted(by: ExtBinary.less)
            skipped = decisions.skipped.sorted(by: ExtBinary.less)
        }

        var value: OldGenerationDecisions {
            OldGenerationDecisions(epoch: epoch, applied: Set(applied), skipped: Set(skipped))
        }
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
            // 失效方向：鏡像沒存到最多是「ext 被舊版重建時還原不到」，不該讓這一輪同步失敗
            // （星星已經寫進伺服器了）。診斷交給呼叫端的回報。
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
