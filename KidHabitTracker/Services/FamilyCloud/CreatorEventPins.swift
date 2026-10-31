import Foundation

// MARK: - 建立者修剪 A／已決定時要保留的 id（1.17.2 X1 C1；DESIGN_sync_followups.md 第 1 節 (c)）
//
// 規格 §4.4 I3 原本主張「A 裡記的是建立者自己的時間，所以 id 被修剪時同一筆事件的年齡一定已經超過 90 天」。
// 這句話只在「事件年齡由建立者第一次看到它時的成員記錄伺服器時間決定」時成立；可是成員記錄只要被重寫，伺服器時間
// 就變新了，而成員只在**親眼看到** id 出現在 A／已決定時才會把事件拿掉。所以只要有一台成員裝置在 A 修剪之前一直
// 沒開 App，它回來時就會用新的修改時間把同一筆事件送回去（X1-a），建立者再套用一次。
//
// 修法：修剪時保留「這一輪 active 成員記錄上還帶著的 id」。事件要再次被送到建立者面前只有兩條路：
//   (i)  某一筆成員記錄帶著它——那它就還在 A 裡（這裡保留）；
//   (ii) 某台成員裝置的 outbox 帶著它、記錄上已經沒有——那台裝置用 upAt 規則判定為已有結局（C2，
//        `MemberOutboxSiblingResolution`），不再送出。
//
// 保留集合算少了＝X1 沒修好；算多了只是 A 變大（8,000 筆上限是最後防線，到上限時新事件暫停收下、不會遺失）。
// 所以凡是「這一輪沒有把握看完全部 active 成員記錄」的情況，一律整輪不修剪（`.suspend`）。
//
// 1.17.3（審查 P3-2）：`.suspend` 可能長期成立（active 超過一輪的讀取上限 20 位、或某一位的讀取一直失敗），A 就永遠不修剪。
// 改成建立者本機記住每位 active 成員最近一次讀到時記錄上的 id（`PinState`），這一輪沒讀到的用記憶當保留集合；從沒讀到過的
// 30 天內照舊 `.suspend`、之後不再擋（lapsed）。待讀清單改成依「這台上次嘗試讀取的時間」輪流（`FamilyRoster.fetchTargets
// (lastAttemptedAt:)`）。全部是建立者本機狀態（`CreatorSyncStore` 的 `pins`），線上欄位一格都不動。

/// 這一輪修剪 A／已決定時怎麼處理還在成員記錄上的 id。
enum EventPinning: Sendable, Equatable {
    /// 修剪 A／已決定時，這些 id 一律保留（其他照保留期修剪）。`.keep([])` ＝ 舊行為（只看天數）。
    case keep(Set<UUID>)
    /// 這一輪 A／已決定都不修剪（全勤暫存器、刪除紀錄照舊修剪）。
    case suspend

    /// 診斷用：`.suspend` 才有值。1.17.3 起建立者路線的診斷改用 `PinDecision.diagnostic`（帶原因、記憶與 lapsed 的筆數）。
    var diagnostic: String? {
        if case .suspend = self { return "pins=suspend" }
        return nil
    }
}

/// 1.17.3（審查 P3-8）：這一輪讀到的一筆「重新允許中」成員記錄（等待允許、而且以前 active 過）。
struct ReallowedRecord: Sendable, Equatable {
    /// 那一版記錄的伺服器時間（`modificationDate`；缺＝nil，當成剛寫的）。
    var modifiedAt: Date?
    /// 那一版記錄上的事件 id。
    var eventIds: Set<UUID>
}

/// 1.17.3（審查 P3-2；DESIGN_sync_followups_2.md 第 4 節 F1–F3）：建立者**本機**的保留狀態，存在 `<code>.creator.json` 的
/// `pins` 區塊（`CreatorSyncStore.loadPins`／`savePins`）。名單 JSON、ext、成員記錄都不加欄位——名單是 synthesized Codable，
/// 舊版建立者重寫時會丟掉不認得的 key。同一個 Apple ID 的多台建立者各自輪流、各自記憶。
struct PinState: Sendable, Equatable {

    /// 一位 active 成員最近一次讀到時，記錄上的事件 id。
    struct Memory: Sendable, Equatable {
        var ids: Set<UUID>
        var readAt: Date
    }

    /// F1：memberId → 這台上次**嘗試**讀他的時間（`FamilyRoster.fetchTargets(lastAttemptedAt:)` 依它輪流）。
    var lastAttemptedAt: [String: Date] = [:]
    /// F2：memberId → 最近一次讀到他的記錄時記錄上的事件 id（這一輪沒讀到時用它當保留集合）。
    var memory: [String: Memory] = [:]
    /// F3：memberId → 從沒讀到過（沒有記憶）的 active 成員第一次沒讀到的時間。滿 `lapseAfterDays` 天之後不再擋修剪。
    var firstMissedAt: [String: Date] = [:]

    init(lastAttemptedAt: [String: Date] = [:], memory: [String: Memory] = [:], firstMissedAt: [String: Date] = [:]) {
        self.lastAttemptedAt = lastAttemptedAt
        self.memory = memory
        self.firstMissedAt = firstMissedAt
    }

    var isEmpty: Bool { lastAttemptedAt.isEmpty && memory.isEmpty && firstMissedAt.isEmpty }
}

/// `CreatorEventPins.decide` 的結果：這一輪的保留方式、這一輪之後的本機狀態（**發布成功才存**，F4）、診斷。
struct PinDecision: Sendable, Equatable {
    var pinning: EventPinning
    var state: PinState
    /// F5：`pins=suspend(unread)`／`pins=suspend(no-identity)`／`pins=memory:<n>`／`pins=lapsed:<n>`（後兩者可並列）；
    /// nil＝全部讀到、照常保留。
    var diagnostic: String?
}

enum CreatorEventPins {

    /// 1.17.2 的判定（空的本機狀態、待讀名單＝`roster.fetchTargets`）：只在三個條件**同時成立**時回 `.keep(...)`——
    /// 1. 名單上的 active 成員都在這一輪的待讀清單裡（active 超過 `FamilyRoster.maxFetchTargets` 時一定有人沒讀）；
    /// 2. 每一位 active 成員的讀取結果都是 found 或 missing（被略過＝不知道他的記錄上有什麼）；
    /// 3. 這台的身分這一輪拿得到（`identityUnknown` 時誰的事件都沒進候選）。
    /// 其他情況一律 `.suspend`。1.17.3 起正式路線用 `decide`（帶本機記憶與輪流讀的待讀名單）；這一支保留成
    /// 「空狀態」的包裝，既有測試與說明照舊成立——有記憶時的行為見 `decide`。
    ///
    /// 保留集合＝`plan.candidates` 的 id。`plan.candidates` 只收 active 成員、判決是 merge 或 eventsOnly 的事件；
    /// 已經吸收過、超過 60 天的記錄也照常解事件（`MemberMergeGate.decodePolicy`、(d)），所以「還在記錄上的」不會漏。
    /// 例外：active 成員的記錄比這台新（`needsUpgrade`）時整筆被略過、事件不進候選——那一筆的事件 id 直接從記錄解出來
    /// 補進保留集合（成員升級之後建立者升級之前，他記錄上已套用過的 id 不能被剪掉）。
    ///
    /// **只收 active**：pending 的記錄任何知道家庭代碼的人都建得出來，算進來的話攻擊者可以從 `_world` 可讀的 A
    /// 抄 id 放到自己的記錄上，把 A 釘到 8,000 筆上限、讓所有人的事件都進不來。removed 的記錄本來就不再套用。
    /// 同理，身分驗證不過（搶名、灌垃圾記錄）的記錄就算佔著 active 成員的名字，事件也不算。
    static func make(roster: FamilyRoster,
                     batch: MemberRecordStore.BatchFetch,
                     plan: MemberMergeGate.MergePlan) -> EventPinning {
        decide(roster: roster, targets: roster.fetchTargets, batch: batch, plan: plan,
               state: PinState(), now: Date()).pinning
    }

    // MARK: - 1.17.3（審查 P3-2）：輪流讀、保留記憶、lapsed

    /// 從沒讀到過（沒有記憶）的 active 成員，第一次沒讀到起滿幾天之後不再擋修剪（F3）。
    static let lapseAfterDays = 30

    /// 這一輪修剪 A／已決定時怎麼保留，以及這一輪之後的本機狀態（設計第 4 節 F2／F3）。
    ///
    /// 1.17.2 的 `make` 只要有一位 active 成員這一輪沒讀到（超過一輪的讀取上限 20 位、或某一位的讀取一直失敗）就整輪
    /// `.suspend`——這兩種情況都可能**長期**成立，A 永遠不修剪，約一年到 8,000 筆上限，全家新事件 `refusedAtCapacity`。
    /// 現在：
    /// 1. 這台身分拿不到 → `.suspend`（暫時性，同現行）。
    /// 2. 每位 active 成員：
    ///    * 這一輪讀到（在 `targets` 裡、沒被略過、found 或 missing）→ 不需要額外保留；found 而且身分驗過的記下記憶
    ///      （ids＝記錄上解得出來的事件 id，含 needsUpgrade 那一種），missing 記成空集合；讀到一次就清掉 `firstMissedAt`。
    ///      身分不符的 found 照現行算「讀到」（那個名字上不是他的記錄），記憶不變。
    ///    * 沒讀到、有記憶 → 記憶裡的 id 加進保留集合（`pins=memory:<n>`）。
    ///    * 沒讀到、沒有記憶 → 記下 `firstMissedAt`；未滿 30 天 → `.suspend`（`pins=suspend(unread)`），
    ///      滿 30 天 → 不擋（`pins=lapsed:<n>`，保留集合裡沒有他的 id）。
    /// 3. 保留集合＝這一輪的候選 id（現行）∪ needsUpgrade 記錄上的 id（現行）∪ 沒讀到的 active 成員的記憶。
    ///
    /// 狀態：`targets`（這一輪真的嘗試讀的名字）一律記成 now（F1 輪流讀）；不再是 active 的成員，記憶與 `firstMissedAt`
    /// 刪掉；不在名單上（或已移除）的成員，嘗試時間刪掉。
    ///
    /// 正確性（規格 §4.4 I3）：A 裡的 id e 若還在某一筆 active 記錄 R_m 上，而 R_m 這一輪沒讀到——e 在上次讀到 R_m 時就在
    /// 上面 → 記憶有它；e 是之後才寫上的 → 成員寫它時 e 若已在 A 會被 `mergeEvents` 濾掉，只可能是「寫上之後同一個 id 才從別處
    /// 被套用」，輪流讀之下 R_m 至多兩輪就會讀到、進候選。只有 R_m 從那之後一直讀不到 120 天以上才會漏（殘留）。
    /// 另一個殘留（審查 P3-6）：從沒讀到過的成員 lapsed 之後，他記錄上若有別台建立者、或這台升級到 1.17.3 之前自己套用過的
    /// id（升級前沒有記憶），那些 id 不在保留集合，照天數修剪之後同樣可能重複套用（觸發條件同樣是讀取長期失敗）。
    /// 判斷寫成「沒讀到也照樣 keep 空集合」就是 X1 回來（F1）；算多只是 A 變大。
    static func decide(roster: FamilyRoster,
                       targets: [String],
                       batch: MemberRecordStore.BatchFetch,
                       plan: MemberMergeGate.MergePlan,
                       state: PinState,
                       now: Date) -> PinDecision {
        var next = state
        let listed = Set(roster.members.filter { $0.status != MemberRosterStatus.removed }.map(\.memberId))
        for name in targets {
            guard let member = roster.member(recordName: name) else { continue }
            next.lastAttemptedAt[member.memberId] = now
        }
        next.lastAttemptedAt = next.lastAttemptedAt.filter { listed.contains($0.key) }
        let active = roster.members.filter { $0.status == MemberRosterStatus.active }
        let activeIds = Set(active.map(\.memberId))
        next.memory = next.memory.filter { activeIds.contains($0.key) }
        next.firstMissedAt = next.firstMissedAt.filter { activeIds.contains($0.key) }

        guard !plan.skipped.contains(where: { $0.reason == .identityUnknown }) else {
            return PinDecision(pinning: .suspend, state: next, diagnostic: "pins=suspend(no-identity)")
        }

        let targetSet = Set(targets)
        let foundByName = Dictionary(batch.found.map { ($0.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        let missing = Set(batch.missing)
        let skipped = Set(batch.skipped.map(\.recordName))
        let absorbed = Set(plan.absorbed.map(\.memberId))
        var notesByName: [String: [MemberMergeGate.SkipNote]] = [:]
        for note in plan.skipped { notesByName[note.recordName, default: []].append(note) }

        var pins = Set(plan.candidates.map(\.event.id))
        var fromMemory = 0
        var lapsed = 0
        var unread = 0
        let lapseAfter = Double(lapseAfterDays) * 86_400
        for member in active {
            let name = member.recordName
            let reached = targetSet.contains(name) && !skipped.contains(name)
            if reached, let record = foundByName[name] {
                next.firstMissedAt[member.memberId] = nil
                let notes = notesByName[name] ?? []
                let verified = absorbed.contains(member.memberId)
                    || notes.contains { $0.memberId == member.memberId && verifiedActive($0.reason) }
                guard verified else { continue }       // 身分不符：記憶不變（同現行「不算」）
                let ids = eventIds(onRecord: record.starEventsJSON)
                next.memory[member.memberId] = PinState.Memory(ids: ids, readAt: now)
                // 現行：active 成員的記錄比這台新（needsUpgrade）時事件不進候選，記錄上的 id 直接補進保留集合。
                if notes.contains(where: { $0.reason == .needsUpgrade }) { pins.formUnion(ids) }
                continue
            }
            if reached, missing.contains(name) {
                next.firstMissedAt[member.memberId] = nil
                next.memory[member.memberId] = PinState.Memory(ids: [], readAt: now)
                continue
            }
            if let memory = next.memory[member.memberId] {
                pins.formUnion(memory.ids)
                fromMemory += 1
                continue
            }
            let first = next.firstMissedAt[member.memberId] ?? now
            next.firstMissedAt[member.memberId] = first
            if now.timeIntervalSince(first) >= lapseAfter {
                lapsed += 1
            } else {
                unread += 1
            }
        }
        guard unread == 0 else {
            return PinDecision(pinning: .suspend, state: next, diagnostic: "pins=suspend(unread)")
        }
        var parts: [String] = []
        if fromMemory > 0 { parts.append("pins=memory:\(fromMemory)") }
        if lapsed > 0 { parts.append("pins=lapsed:\(lapsed)") }
        return PinDecision(pinning: .keep(pins), state: next, diagnostic: parts.isEmpty ? nil : parts.joined(separator: " "))
    }

    /// 身分三者一致、名單 active 才會走到的判決（關卡 (a) 之後的略過原因）。
    private static func verifiedActive(_ reason: MemberMergeGate.SkipReason) -> Bool {
        switch reason {
        case .needsUpgrade, .staleContent, .alreadyAbsorbed, .noContent, .undecodableContent: return true
        case .identityUnknown, .identityMismatch, .notInRoster, .pendingApproval, .removed: return false
        }
    }

    /// 記錄上的事件 id（只解 `id`：每一位都要記憶，常帶上千筆的記錄不必整筆重解一次）。單筆解不開就略過那一筆，
    /// 整包解不開＝空（同 `StarEvent.decodeList` 的寬鬆規則；這裡多收 bonusset 格式壞掉的 id 也只是多保留）。
    static func eventIds(onRecord data: Data?) -> Set<UUID> {
        guard let data, !data.isEmpty,
              let boxes = try? JSONDecoder().decode([LossyEventId].self, from: data) else { return [] }
        return Set(boxes.compactMap(\.id))
    }

    private struct LossyEventId: Decodable {
        let id: UUID?
        private enum CodingKeys: String, CodingKey { case id }
        init(from decoder: Decoder) throws {
            id = try? decoder.container(keyedBy: CodingKeys.self).decode(UUID.self, forKey: .id)
        }
    }

    // MARK: - 1.17.3（審查 P3-8）：移出之後又重新允許的成員

    /// 這一輪讀到、名單上還在等待允許、而且**以前 active 過**（`lastMergedAt` 有值）的成員記錄（memberId → 那一版的時間與
    /// 事件 id）。`lastMergedAt` 只有真的合併過內容才會寫、`apply` 不會清（只有 §4.6 的 `resetAllToPending` 會清），
    /// 所以「pending 而且 `lastMergedAt` 有值」＝被移出之後家長按了「重新允許」，第一次加入的成員一定是 nil。
    /// 只收身分驗證通過的（`plan.skipped` 裡 `.pendingApproval` 的那幾筆才有 memberId）。
    static func reallowedRecords(roster: FamilyRoster,
                                 batch: MemberRecordStore.BatchFetch,
                                 plan: MemberMergeGate.MergePlan) -> [String: ReallowedRecord] {
        let foundByName = Dictionary(batch.found.map { ($0.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        var records: [String: ReallowedRecord] = [:]
        for note in plan.skipped where note.reason == .pendingApproval {
            guard let memberId = note.memberId, let member = roster.member(memberId: memberId),
                  member.status == MemberRosterStatus.pending, member.lastMergedAt != nil,
                  let record = foundByName[note.recordName] else { continue }
            records[memberId] = ReallowedRecord(modifiedAt: record.modificationDate,
                                                eventIds: Set(StarEvent.decodeList(record.starEventsJSON).events.map(\.id)))
        }
        return records
    }

    /// 家長按的「允許」把重新允許中的成員轉回 active 的那一次條件寫入裡，要記成已決定（略過）的事件 id。
    ///
    /// 情境（審查 P3-8）：成員被移出期間不在保留集合裡（C1 只收 active），A 照天數剪掉他已套用的事件；他的裝置那段期間
    /// 一直沒開（沒走到 `retire` 清掉 outbox、刪掉記錄），記錄停在移出之前那一版。家長超過 120 天後重新允許，那台一開 App，
    /// 記錄上與 outbox 裡已套用過的事件就以新的修改時間送回來，建立者再套用一次（X1 的同類）。
    ///
    /// 修法：轉回 active 的那一次，把那一版記錄上**已經超出接受窗口**、又不在 A／已決定的事件記成已決定（略過）。成員端照
    /// 既有規則（I5）看到已決定就從 outbox 移除、不再送，並提示「家長略過了 N 筆」——舊版成員 build 也一樣認得。
    /// - 只收以前 active 過的（`reallowedRecords`）：第一次允許的成員，記錄上是 §6 送上來、還沒有結局的事件。
    /// - 只在那一版超出接受窗口時：這些事件這一輪本來就會被 ledger 判成過期、不會套用，記成略過不改變建立者這一輪的結果，
    ///   只擋掉「閒置裝置用新的修改時間把它們救回來」。窗口內的那一版不處理：已套用的事件 A 從記錄的伺服器時間起算 120 天，
    ///   還沒被剪，從這一輪起又有 C1 保護。
    /// - 和沒閒置的裝置一致：移出時它會走 `retire`，outbox（含還沒有結局的）整個清掉、記錄刪掉；閒置的這台只是晚了一步。
    static func reallowSettlement(decision: FamilyRoster.Decision,
                                  memberBefore: FamilyRosterPayload.Member?,
                                  outcome: FamilyRoster.DecisionOutcome,
                                  record: ReallowedRecord?,
                                  applied: AppliedStarEventSet,
                                  decided: DecidedStarEventSet,
                                  now: Date,
                                  retentionDays: UInt32) -> Set<UUID> {
        guard decision == .allow, outcome == .changed(status: MemberRosterStatus.active),
              let memberBefore, memberBefore.status == MemberRosterStatus.pending, memberBefore.lastMergedAt != nil,
              let record, let modifiedAt = record.modifiedAt,
              !StarEventLedger.isWithinAcceptanceWindow(serverSeenAt: modifiedAt, now: now,
                                                        retentionDays: retentionDays) else { return [] }
        return record.eventIds.filter { !applied.contains($0) && decided.decision(for: $0) == nil }
    }

    /// C3（降低混版本的殘留）：舊版（1.17.0／1.17.1）建立者裝置照天數修剪，會把**仍在 active 成員記錄上**的 id 剪掉；
    /// 新版這一輪用本機鏡像把它們補回來（天數沿用鏡像），之後的 ledger 看到它們在 A 就不會再套用一次。
    ///
    /// 只補「在保留集合裡、記錄上的 A／已決定已經沒有」的 id，而且只在鏡像和這一輪寫的是同一個 epoch 時才補。
    /// 鏡像只記這台**成功寫出去過**的 A，所以補回來的一定真的套用（或決定）過，方向安全。`.suspend` 時不補
    /// （那一輪本來就不修剪，補不補都一樣，少做一件事）。
    /// 限制：舊版裝置先處理了閒置成員回來的那一輪（剪掉之後、新版裝置補回之前），仍然會重複套用。
    static func restoringPinned(applied: AppliedStarEventSet,
                                decided: DecidedStarEventSet,
                                mirror: AppliedMirror?,
                                epoch: String,
                                pinning: EventPinning) -> (applied: AppliedStarEventSet, decided: DecidedStarEventSet) {
        guard let mirror, !epoch.isEmpty, mirror.epoch == epoch,
              case .keep(let pins) = pinning, !pins.isEmpty else { return (applied, decided) }
        var nextApplied = applied
        for (id, day) in mirror.applied.entries where pins.contains(id) && !applied.contains(id) {
            nextApplied.insert(id, firstSeenDay: day)
        }
        var nextDecided = decided
        for (id, entry) in mirror.decided.entries where pins.contains(id) && decided.decision(for: id) == nil {
            nextDecided.record(id, entry.decision, day: entry.day)
        }
        return (nextApplied, nextDecided)
    }
}
