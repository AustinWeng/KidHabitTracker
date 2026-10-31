import Foundation

// MARK: - PR7 §2 四種確認卡的 model 層（SYNC_1.17_SPEC.md §4.6、§4.7、§4.8、§4.3；SYNC_PR7_DESIGN.md §2）
//
// 卡片本體（SwiftUI）在 `SyncConfirmationCardsView`；這裡是純判定與小型持久層，
// 讓「哪張卡該出現、按下去會發生什麼」可以離開 UI 測試。
//
// 共同規則（設計 §2 開頭）：
//   * 改星星的按鈕一律轉成 `adj:` 事件（`StarEventRecorder.record`，走 ledger 的一般
//     套用流程），**絕不直接改值**——唯一例外是 §4.8 的［以家庭資料為準］，規格明文
//     「直接照 §4.3 覆蓋」，而且值就是重算值本身。
//   * 每個會改資料的決定都要家長 PIN（`ParentPINProof`，型別層面擋「忘了驗 PIN」）。
//
// **開關關閉時一張卡都不會出現**：所有資料來源（`LegacyOverwriteStore`、
// `UnexplainedStarStore`、`creatorPendingConfirmations`、`creatorDeletionLog`、
// `SeenExtrasRebuilt`）都只有兩條新路線會寫，開關關閉時永遠是初始值。

// MARK: - §2.1 舊版覆寫卡：家長的三個選擇

/// §4.7 卡片的三顆按鈕。`keepCurrent` 只清偵測紀錄（接受舊版的值，下一輪發布自然把
/// `extStarsWritten` 更新成現值）；另外兩個轉成 `adj:` 事件。
enum LegacyOverwriteChoice: Sendable, Equatable {
    /// ［保留 37］：什麼都不寫。
    case keepCurrent
    /// ［改成 42］：回到 1.17 上次記錄的值（`recorded`），cur／tot 都補。
    case restoreRecorded
    /// ［手動輸入…］：家長輸入目標「目前星星」。
    case manual(Int)

    /// 這個選擇要記的 `adj:` 差額（目標值 − 目前 canonical 值，§4.7）。`keepCurrent` 回 nil。
    ///
    /// 手動輸入只給「目前星星」的目標：dTot 跟加減方向走——補星星（dCur > 0）時累積
    /// 星星同步加（和任務加星同款語意），扣星星時累積不動（和兌換同款語意）。
    func adjustment(for entry: LegacyOverwriteStore.ChildEntry) -> (dCur: Int, dTot: Int)? {
        switch self {
        case .keepCurrent:
            return nil
        case .restoreRecorded:
            return (dCur: entry.recorded.currentStars - entry.current.currentStars,
                    dTot: entry.recorded.totalStarsEarned - entry.current.totalStarsEarned)
        case .manual(let target):
            let dCur = target - entry.current.currentStars
            return (dCur: dCur, dTot: max(0, dCur))
        }
    }
}

// MARK: - §2.3 舊世代事件卡：依小孩分組

/// `creatorPendingConfirmations`（`StarApplyResult.needsConfirmation`，ep ≠ extEpoch 的事件）
/// 依小孩分組後的一組。卡片一張、依小孩列組、可展開逐筆。
struct OldGenerationGroup: Identifiable, Sendable, Equatable {
    var childId: UUID
    var events: [StarEvent]

    var id: UUID { childId }
    var ids: Set<UUID> { Set(events.map(\.id)) }
    /// 這一組的淨差額（顯示用；套用仍是逐筆走 ledger）。
    var netCurrentDelta: Int { events.reduce(0) { $0 + $1.dCur } }

    /// 分組（決定性排序：小孩 id 的位元組、組內照記錄時間）。
    static func groups(from events: [StarEvent]) -> [OldGenerationGroup] {
        var byChild: [UUID: [StarEvent]] = [:]
        for event in events { byChild[event.child, default: []].append(event) }
        return byChild.keys.sorted(by: ExtBinary.less).map { child in
            OldGenerationGroup(childId: child,
                               events: (byChild[child] ?? []).sorted {
                                   $0.at == $1.at ? ExtBinary.less($0.id, $1.id) : $0.at < $1.at
                               })
        }
    }
}

// MARK: - 實測前必修 C：扣星還在舊世代卡上時，兌換的「拒絕」反灰

/// 兌換的扣星事件（`rdm:<id>:spend`）還在總覽的舊世代卡上（`creatorPendingConfirmations`）等家長決定時，
/// 「待處理兌換請求」那一列的「拒絕」反灰。
///
/// 帳本那一側已經保證不會多退（`StarEventLedger.apply` 讓退回等扣星的結局：扣星略過 → 退回也略過），
/// 這一道是讓家長看得懂：先在卡片上決定這筆扣星（套用或略過），再回來拒絕。
/// 只看得到建立者裝置上的卡片（成員裝置沒有舊世代卡，靠帳本那一側）。
///
/// **開關關閉期間（F30，規格 §9、§13 第 7 項）**：回到 1.16 路線那一輪記憶體裡的卡片被清掉
/// （`clearTwoWayRouteStatus`），記錄器也停了——這時拒絕，退回不會變成事件，本機加回的星星照 1.16 上傳進
/// 家庭資料；扣星卻從來沒有進過家庭資料（還在卡上、或被家長略過），重開之後照預設略過就淨多 cost 顆。
/// 所以不在建立者路線上時，改看建立者路線最後一次發布成功時留下的持久清單（`RedemptionDenyHold`）。
/// 在建立者路線上只看記憶體裡的卡片（和之前完全一樣）：那時拒絕會記成退回事件，由帳本的配對規則處理。
/// 開關從沒開過的家庭：卡片與持久清單都是空的，恆為 nil（畫面與行為逐行等於 1.16）。
enum RedemptionDenyGate {

    /// 「拒絕」為什麼反灰（決定說明文字）。
    enum Block: Sendable, Equatable {
        /// 扣星還在總覽的舊世代卡上等家長決定。
        case onCard
        /// 雙向同步暫停中（這次開 App 跑過的上一輪走 1.16 路線），扣星還沒算進家庭的星星：等恢復之後再拒絕。
        case switchPaused
    }

    static func isBlocked(redemptionId: UUID, pendingConfirmations: [StarEvent]) -> Bool {
        guard !pendingConfirmations.isEmpty else { return false }
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemptionId))
        return pendingConfirmations.contains { $0.id == spendId }
    }

    /// - Parameters:
    ///   - pendingConfirmations: 記憶體裡的舊世代卡（`creatorPendingConfirmations`）。
    ///   - heldSpendIds: `RedemptionDenyHold` 的持久清單（扣星事件 id）。
    ///   - onCreatorRoute: 這台上一輪走的是建立者路線（`twoWaySyncRoute == .creator`）：只看記憶體。
    ///   - syncPaused: 這次開 App 已經跑過一輪、而且不在雙向路線上（決定說明文字；還沒跑完一輪就照卡片那一種）。
    static func block(redemptionId: UUID, pendingConfirmations: [StarEvent], heldSpendIds: Set<UUID>,
                      onCreatorRoute: Bool, syncPaused: Bool) -> Block? {
        if isBlocked(redemptionId: redemptionId, pendingConfirmations: pendingConfirmations) { return .onCard }
        guard !onCreatorRoute, !heldSpendIds.isEmpty else { return nil }
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemptionId))
        guard heldSpendIds.contains(spendId) else { return nil }
        return syncPaused ? .switchPaused : .onCard
    }
}

// MARK: - F30：開關關閉期間也擋住「拒絕」的持久清單

/// `RedemptionDenyHold.<code>`（UserDefaults，扣星事件 id 的字串陣列）：建立者路線**最後一次發布成功**時，
/// 哪些兌換的扣星還沒算進家庭的星星——開關關閉期間拒絕它們，退回會照 1.16 直接加進家庭資料，淨多 cost 顆。
///
/// 兩種（`held`）：
///   1. 還在舊世代卡上等家長決定的扣星（這一輪的 `needsConfirmation`，F30 本身）；
///   2. 家長已經在卡上略過、兌換卻還在等處理（本機是 `requested`）的扣星：扣星永遠不會進家庭資料，
///      開關開著時拒絕，退回跟著扣星略過（淨額 0）；關閉期間拒絕就是淨多。
///
/// 只有 `noteCreatorRound`（發布成功之後）整份取代；家長在卡上按了決定，要等下一次發布成功才從清單拿掉——
/// 決定綁 epoch，還沒發布就關掉開關、換世代重開，同一張卡會再出現，這段期間照樣要擋。
/// 開關關閉期間不會改它（建立者路線不跑），重開後第一次發布成功就換成新的一份。
/// 離開、只清除這台、刪除整個家庭時跟著清（`MemberDeparture.clearLocalSyncState`）。
/// 開關從沒開過的家庭這個 key 從來沒被寫過。
enum RedemptionDenyHold {

    static func key(code: String) -> String { "RedemptionDenyHold.\(code)" }

    static func load(code: String, in defaults: UserDefaults = .standard) -> Set<UUID> {
        guard !code.isEmpty, let raw = defaults.stringArray(forKey: key(code: code)) else { return [] }
        return Set(raw.compactMap { UUID(uuidString: $0) })
    }

    /// 值真的改變才寫；空的就移除 key。
    static func replace(_ ids: Set<UUID>, code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        guard ids != load(code: code, in: defaults) else { return }
        if ids.isEmpty {
            defaults.removeObject(forKey: key(code: code))
        } else {
            defaults.set(ids.sorted(by: ExtBinary.less).map(\.uuidString), forKey: key(code: code))
        }
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }

    /// 建立者路線發布成功之後的清單（純函式）。
    /// - Parameters:
    ///   - pendingConfirmations: 這一輪的舊世代卡（已扣掉這一次寫入已決定的）。
    ///   - requestedRedemptionIds: 本機還在等處理（`requested`）的兌換。
    ///   - applied／decided: 這一次寫出去的 A 與已決定清單。
    static func held(pendingConfirmations: [StarEvent], requestedRedemptionIds: [UUID],
                     applied: AppliedStarEventSet, decided: DecidedStarEventSet) -> Set<UUID> {
        var ids = Set(pendingConfirmations.filter { isRedemptionSpend($0.src) }.map(\.id))
        for redemption in requestedRedemptionIds {
            let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
            if decided.decision(for: spendId) == .skipped, !applied.contains(spendId) { ids.insert(spendId) }
        }
        return ids
    }

    /// `rdm:<UUID>:spend`（`StarEventSource.rewardSpend`）。約定的扣星不在這裡：它的退回（撤銷／補救）沒有反灰的按鈕。
    static func isRedemptionSpend(_ src: String) -> Bool {
        let parts = src.split(separator: ":", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0] == "rdm" && parts[2] == "spend" && UUID(uuidString: String(parts[1])) != nil
    }
}

// MARK: - §2.4 星星夾到 0 的一次性橫幅

/// `extDeletionLogJSON` 裡 `kind == starsClamped` 的紀錄（§4.3；PR6b 已寫入，
/// `DeletionBanner.build` 把它濾掉）→ 本 PR 的一次性資訊橫幅。看過記 `seenBanners`
/// （沿用 `CreatorDeletionStore.markBannerSeen`，key 用 `bannerKey`）。無按鈕決定
/// （事實陳述；不改資料，所以也不需要 PIN）。
enum StarsClampedAlert {

    /// 還沒看過、還在保留期內的夾到 0 紀錄（新的在前）。
    static func build(log: [DeletionLogEntry], seen: Set<String>, now: Date,
                      retentionDays: Int = DeletionLogEntry.retentionDays) -> [DeletionLogEntry] {
        let cutoff = now.addingTimeInterval(-TimeInterval(retentionDays) * 86_400)
        return log.filter { entry in
            entry.kind == DeletionLogEntry.starsClampedKind
                && entry.deletedAt >= cutoff
                && !seen.contains(CreatorDeletionStore.bannerKey(entry.key))
        }
        .sorted { $0.deletedAt > $1.deletedAt }
    }
}

// MARK: - §4.6 第 1 條：重建資訊卡的已讀旗標

/// 「雲端的同步紀錄被舊版裝置重建過」的資訊卡（§4.6 第 1 條）。偵測
/// （`creatorExtrasRebuilt`）是一輪性的——這一輪發布就把新 extEpoch 寫上去，下一輪
/// 偵測消失，卡片會閃現即逝。所以偵測到時把**那一輪建立的新 epoch** 記成 pending，
/// 卡片讀這裡；家長按［知道了］記成 seen，**同 epoch 不再顯示**；再一次重建會產生
/// 不同的新 epoch，卡片重新出現。
///
/// 名單退 pending 的實際動作 PR6a 已做（`resetAllToPending`），這張卡純告知＋引導去
/// 「家庭成員」重新允許——所以［知道了］不需要 PIN（不改任何資料）。
enum SeenExtrasRebuilt {

    struct State: Codable, Sendable, Equatable {
        var pending: String?
        var seen: String?
    }

    static func key(code: String) -> String { "SeenExtrasRebuilt.\(code)" }

    static func load(code: String, in defaults: UserDefaults = .standard) -> State {
        guard !code.isEmpty, let data = defaults.data(forKey: key(code: code)),
              let state = try? JSONDecoder().decode(State.self, from: data)
        else { return State() }
        return state
    }

    /// `noteCreatorRound` 在 `creatorExtrasRebuilt` 為真的那一輪呼叫（epoch＝這一輪建立的新 epoch）。
    static func noteDetected(epoch: String, code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty, !epoch.isEmpty else { return }
        var state = load(code: code, in: defaults)
        state.pending = epoch
        save(state, code: code, in: defaults)
    }

    /// 卡片要不要顯示：有 pending 而且家長還沒對這個 epoch 按過［知道了］。
    static func pendingEpoch(code: String, in defaults: UserDefaults = .standard) -> String? {
        let state = load(code: code, in: defaults)
        guard let pending = state.pending, pending != state.seen else { return nil }
        return pending
    }

    /// ［知道了］：看過即收。
    static func acknowledge(code: String, in defaults: UserDefaults = .standard) {
        var state = load(code: code, in: defaults)
        guard let pending = state.pending else { return }
        state.seen = pending
        save(state, code: code, in: defaults)
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }

    private static func save(_ state: State, code: String, in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key(code: code))
    }
}

// MARK: - §2.2 §4.8 卡：要顯示的差異

/// §4.8 確認卡的觸發判定：寬限期過了（30 分鐘＋至少 2 輪成功讀取，
/// `StarEventLedger.needsConfirmation`）、而且家長還沒按過［加進家庭］（`decidedAt`）。
/// ［以家庭資料為準］會直接清旗標，不需要 decidedAt。
enum UnexplainedStarCard {

    static func visibleDiffs(_ diffs: [UUID: UnexplainedStarDiff], now: Date) -> [UnexplainedStarDiff] {
        diffs.values
            .filter { $0.decidedAt == nil && StarEventLedger.needsConfirmation($0, now: now) }
            .sorted { ExtBinary.less($0.childId, $1.childId) }
    }

    /// ［加進家庭］要記的 `adj:` 金額——**PR7 驗收必修 1 的安全語意**。
    ///
    /// ＝本機值 − 出處（`SelfWrittenStars.unaccounted`）＝這台交代不出來、從別台鏡射進來的星星。
    /// **不是**卡片旗標上的「本機 − (canonical＋待套用)」：那個數字會把「自己已經被套用過的事件」的
    /// 殘留一起算進去（淨變動 0 的那一輪 canonical 時鐘沒前推，本機還掛著那幾顆），照它加就是
    /// 把已在 A 的事件再加一次。自己的事件——不論還在 outbox、已經套用、還是被略過——都在出處裡
    /// 交代過了（`SelfWrittenStars` 的不變式），所以不會出現在這個差額裡。
    ///
    /// 回 nil ＝這張卡**不給**［加進家庭］，只能［以家庭資料為準］：
    ///   * 沒有出處：不知道本機值哪一部分是自己的（剛重新啟用、或從沒有乾淨的一輪）；
    ///   * 算出來兩個數字都是 0：差異全是這台自己的殘留，沒有別台的東西可以加；
    ///   * `siblingWriterKnown`：同一個 Apple ID 上還有**會自己把星星送進家庭資料**的裝置
    ///     （成員：記錄上檢視過的另一台 1.17；建立者：另一台寫過 family-<code> 的裝置）。
    ///     鏡射來的那一份可能正是它的事件（已經或即將套用），這台分辨不出來，加了就可能重複。
    static func addableDelta(local: StarsValue, recorded: StarsValue?,
                             siblingWriterKnown: Bool) -> (cur: Int, tot: Int)? {
        guard !siblingWriterKnown,
              let delta = SelfWrittenStars.unaccounted(local: local, recorded: recorded),
              delta.cur != 0 || delta.tot != 0 else { return nil }
        return delta
    }

    /// 卡片文案的「差 ＋3 顆」：帶正負號的差額字串。
    static func signedDelta(_ delta: Int) -> String {
        delta > 0 ? "+\(delta)" : "\(delta)"
    }
}

// MARK: - §4.8 卡［加進家庭］的安全閘：同一個 Apple ID 上會自己送星星的裝置

/// `StarSiblingWriters.<code>`（UserDefaults，Bool）：這台知道同一個 Apple ID 上還有**會自己把星星
/// 送進家庭資料**的裝置。知道了，§4.8 卡就不給［加進家庭］（`UnexplainedStarCard.addableDelta`）：
/// 鏡射進本機的那一份星星可能是那台的事件（已經套用、或那台稍後自己發布），這台分辨不出來，
/// 照單加進家庭就重複加星（PR7 驗收必修 1「按鈕在任何情境下都不能把已在 A 的事件再加一次」）。
///
/// 兩條路線各自的證據（都只在新路線上記，開關關閉時這個 key 從來沒被寫過）：
///   * 成員路線：自己 Apple ID 的成員記錄上，`activation.reviewedByDevice` 還有別台——
///     另一台 1.17 完成了 §6 檢視，它的星星變動會寫成事件送出。（成員 Apple ID 的 1.16 裝置
///     寫不進任何公開記錄，所以正是 F18 要靠［加進家庭］救回的那種，不會被這個閘擋掉。）
///   * 建立者路線：**每一輪都記**（1.17.1 第二輪 F9）。以前只看 family-<code> 上一次的寫入者（`deviceName`）
///     不是這台；但同一個 Apple ID 的另一台校正後還沒發布就關 App 時，它從沒寫過記錄、這台看不出來。建立者
///     路線上鏡射進來的差異只可能來自同一個 Apple ID 的另一台，而它（1.17 會發布事件、1.16 以前會用最後寫入者
///     勝直接寫星星）都會自己把星星送進家庭資料——§4.8 卡在建立者路線一律只給［以家庭資料為準］。
///
/// 只記「看過」，不自動清（寧可少一顆按鈕，也不要重複加星）；離開／清除這台時跟著清
/// （`MemberDeparture.clearLocalSyncState`）。
enum StarSiblingWriters {

    static func key(code: String) -> String { "StarSiblingWriters.\(code)" }

    static func isKnown(code: String, in defaults: UserDefaults = .standard) -> Bool {
        guard !code.isEmpty else { return false }
        return defaults.bool(forKey: key(code: code))
    }

    /// 值真的改變才寫（每輪同步都會呼叫）。
    static func note(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty, !defaults.bool(forKey: key(code: code)) else { return }
        defaults.set(true, forKey: key(code: code))
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }
}
