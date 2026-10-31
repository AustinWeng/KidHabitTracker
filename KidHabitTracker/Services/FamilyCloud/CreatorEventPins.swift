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

/// 這一輪修剪 A／已決定時怎麼處理還在成員記錄上的 id。
enum EventPinning: Sendable, Equatable {
    /// 修剪 A／已決定時，這些 id 一律保留（其他照保留期修剪）。`.keep([])` ＝ 舊行為（只看天數）。
    case keep(Set<UUID>)
    /// 這一輪 A／已決定都不修剪（全勤暫存器、刪除紀錄照舊修剪）。
    case suspend

    /// 診斷用：`.suspend` 才有值。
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

enum CreatorEventPins {

    /// 只在三個條件**同時成立**時回 `.keep(...)`：
    /// 1. 名單上的 active 成員都在這一輪的待讀清單裡（active 超過 `FamilyRoster.maxFetchTargets` 時一定有人沒讀）；
    /// 2. 每一位 active 成員的讀取結果都是 found 或 missing（被略過＝不知道他的記錄上有什麼）；
    /// 3. 這台的身分這一輪拿得到（`identityUnknown` 時誰的事件都沒進候選）。
    /// 其他情況一律 `.suspend`。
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
        let active = roster.members.filter { $0.status == MemberRosterStatus.active }
        let targets = Set(roster.fetchTargets)
        let foundByName = Dictionary(batch.found.map { ($0.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        let missing = Set(batch.missing)
        let skipped = Set(batch.skipped.map(\.recordName))
        for member in active {
            let name = member.recordName
            guard targets.contains(name), !skipped.contains(name) else { return .suspend }
            guard foundByName[name] != nil || missing.contains(name) else { return .suspend }
        }
        guard !plan.skipped.contains(where: { $0.reason == .identityUnknown }) else { return .suspend }

        var pins = Set(plan.candidates.map(\.event.id))
        let activeNames = Set(active.map(\.recordName))
        for note in plan.skipped where note.reason == .needsUpgrade && activeNames.contains(note.recordName) {
            guard let record = foundByName[note.recordName] else { continue }
            pins.formUnion(StarEvent.decodeList(record.starEventsJSON).events.map(\.id))
        }
        return .keep(pins)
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
