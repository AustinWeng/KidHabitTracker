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

    /// 卡片文案的「差 ＋3 顆」：帶正負號的差額字串。
    static func signedDelta(_ delta: Int) -> String {
        delta > 0 ? "+\(delta)" : "\(delta)"
    }
}
