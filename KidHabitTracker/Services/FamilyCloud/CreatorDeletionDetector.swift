import Foundation

// MARK: - (h) 刪除偵測（SYNC_1.17_SPEC.md §3.2 步驟 4(h)、§5.1；SYNC_PR6B_DESIGN.md §3）
//
// 純函式：吃「本輪開始前的本機快照」、這一次讀到的 canonical、合併鏈上的成員快照、成員帶來的候選標記、
// 已知集合、這台的日記時鐘，回傳「真的會殺掉這一輪合併後的實體、而且沒被知道過」的刪除。**回傳值只影響日誌、vault、延遲與剝除**；
// 合併判死的結果仍由 `SnapshotMergeService` 決定，偵測器不改 `MergeResolution`（Austin 決定 2：
// 刪除不擋，這是事後保險）。這個檔案裡沒有 `MergeResolution`、沒有 `ModelContext`。
//
//   候選 c ∈ plan.candidateTombstones（同一 (id, kind) 多位成員都帶時，取 deletedAt 最新的一筆）
//   新刪除 ⇔ (A) 真的會殺掉這一輪合併後的實體  ∧  (B) 沒有被知道過
//
//   (A) 依 kind 在 preRound ∪ canonical 找實體（兩邊都找不到 → 不是新刪除：已退休的模板與獎勵本來
//       就不匯出，沒有東西可失去）；時鐘取 preRound（含這台的日記）、canonical、合併鏈上成員快照三者的
//       最大值——合併鏈是 [canonical] + 成員快照，鏈上任何一份比標記新，規則 2 就讓實體復活、丟掉標記；
//       小孩用 childActivityClock；殺得掉 ⇔ wholeSeconds(deletedAt) ≥ wholeSeconds(clock)（整秒、標記贏平手，
//       同 killingTombstone）。標題優先取 preRound 的，其次 canonical 的。
//       1.17.2（L4 後半）：以前只看 preRound——同一個 Apple ID 的另一台改過、還沒鏡射到這台的實體會被記成
//       假刪除；只在 canonical 有（另一台新建）而被成員刪掉的實體則漏記（F3）。
//   (B) 鍵 (id, kind, 整秒) ∉ journal ∪ 記錄上的紀錄 ∪ 延遲清單；DecidedDeletions 以 (id, kind) 配對、
//       deletedAt ≤ 決定時的標記 ＋ 5 分鐘（P3：快錶成員的標記每次重寫記錄都會往上爬）
//
// (A) 的本機那一份從 `preRound` 取而不是 store：衝突重試時 store 已經被第一次合併改過。canonical 與合併鏈
// 每一次嘗試都是那一次讀到的（衝突重試用較新的記錄重算）。

// MARK: - 已知集合

/// (B) 的四個集合。呼叫端在每一次 `build`（含衝突重試）重新組：`journal` 會含第一次嘗試寫下的項目，
/// 第二次嘗試就不重複；`preRound` 不重取所以不漏記（F3）。
struct KnownDeletions: Sendable {

    /// P3 的容許窗：已決定的 (id, kind)，`deletedAt` 在「決定時的標記 ＋ 5 分鐘」內都算同一筆。
    static let decisionTolerance: TimeInterval = 300

    /// 本機、還沒發布的（`CreatorDeletionStore.entries`）。
    var journal: [DeletionLogEntry]
    /// 這一次伺服器記錄上的紀錄（別台記過的；`state.extras.deletionLog`）。
    var logged: [DeletionLogEntry]
    /// 本機延遲清單 ∪ 記錄上的 `extHeldTombstonesJSON`——延遲中每輪都會再當候選。
    var held: [HeldTombstone]
    /// 本機的 DecidedDeletions；`logged` 裡 `decision != nil` 的也算（別台做的決定）。
    var decided: [DecidedDeletion]

    init(journal: [DeletionLogEntry] = [],
         logged: [DeletionLogEntry] = [],
         held: [HeldTombstone] = [],
         decided: [DecidedDeletion] = []) {
        self.journal = journal
        self.logged = logged
        self.held = held
        self.decided = decided
    }

    /// 精確鍵：journal ∪ logged ∪ held。
    var exactKeys: Set<DeletionKey> {
        var keys = Set(journal.map(\.key))
        keys.formUnion(logged.map(\.key))
        keys.formUnion(held.map { DeletionKey($0) })
        return keys
    }

    /// 所有決定（本機 ∪ 記錄上帶 decision 的紀錄）。
    var allDecisions: [DecidedDeletion] {
        decided + logged.compactMap(DecidedDeletion.init)
    }

    func isKnown(_ candidate: CandidateTombstone) -> Bool {
        let key = DeletionKey(candidate)
        if exactKeys.contains(key) { return true }
        let second = SnapshotMergeService.wholeSeconds(candidate.deletedAt)
        // 延遲中的小孩也吃同一個容許窗（P3）：快錶成員在 24 小時內重寫記錄，同一筆標記爬升幾分鐘，
        // 不能變成第二筆延遲、第二筆摘要。
        if candidate.kind == Tombstone.Kind.profile.rawValue,
           held.contains(where: { $0.childId == candidate.id
               && second <= SnapshotMergeService.wholeSeconds($0.tombstoneAt) + Self.decisionTolerance }) {
            return true
        }
        return allDecisions.contains { decision in
            decision.identity == key.identity
                && second <= SnapshotMergeService.wholeSeconds(decision.deletedAt) + Self.decisionTolerance
        }
    }
}

// MARK: - 偵測結果

/// 一筆真的會殺掉這一輪合併後的實體（本輪前的本機快照或 canonical 裡的）、而且沒被知道過的刪除。
struct DetectedDeletion: Sendable, Equatable {
    var candidate: CandidateTombstone
    /// 實體標題／小孩名字（清單與橫幅用；PR7 打磨）。
    var title: String?
    /// 哪一位成員帶來的（`CandidateTombstone.memberId`，取 deletedAt 最新那一筆的）。
    var byMemberId: String
    /// (A) 用的實體時鐘（診斷與測試用）。
    var entityClock: Date?

    var id: UUID { candidate.id }
    var kind: String { candidate.kind }
    var key: DeletionKey { DeletionKey(candidate) }
    var isChild: Bool { candidate.kind == Tombstone.Kind.profile.rawValue }

    /// 要寫進 journal（進而寫進 `extDeletionLogJSON`）的摘要。`deletedAt` 已取整秒（鍵穩定，設計 §4.3）。
    /// - Parameter byLabel: 名單上的暱稱；沒有就 nil，UI 退回「另一位家長」。
    /// - Parameter vaultDeviceName: 存 vault 那台的顯示名（PR7 B5-1；只在 `vaultRef` 有值時帶）。
    func logEntry(byLabel: String?, vaultRef: String? = nil, vaultDeviceName: String? = nil) -> DeletionLogEntry {
        DeletionLogEntry(kind: candidate.kind,
                         entityId: candidate.id.uuidString,
                         deletedAt: DeletionKey.wholeSecond(candidate.deletedAt),
                         title: title,
                         byMemberId: byMemberId,
                         byLabel: byLabel,
                         vaultRef: vaultRef,
                         vaultDeviceName: vaultDeviceName)
    }
}

// MARK: - 偵測器

/// (h) 的正式實作（純函式）。`NoOpDeletionDetector` 留給測試。
struct CreatorDeletionDetector: CreatorDeletionDetecting {

    init() {}

    func newDeletions(from candidates: [CandidateTombstone],
                      preRound: FamilySnapshotData,
                      canonical: FamilySnapshotData?,
                      memberSnapshots: [FamilySnapshotData],
                      known: KnownDeletions,
                      localActivity: [UUID: Date],
                      now: Date) -> [DetectedDeletion] {
        var detected: [DetectedDeletion] = []
        for candidate in Self.newestPerKey(candidates) {
            guard let kind = Tombstone.Kind(rawValue: candidate.kind) else { continue }
            let id = candidate.id
            // (A) 真的會殺掉這一輪合併後的實體：實體在 preRound 或 canonical 裡（兩邊都沒有＝沒有東西可失去）。
            let local = Self.entityClock(kind: kind, id: id, in: preRound, extra: localActivity[id])
            let remote = canonical.flatMap { Self.entityClock(kind: kind, id: id, in: $0, extra: nil) }
            guard local != nil || remote != nil else { continue }
            // 時鐘取本機（含日記）、canonical、合併鏈上成員快照三者的最大值——和合併規則 2 同一套比較：
            // 鏈上任何一份比標記新，合併時實體就復活、標記被丟掉。刪除者自己的快照裡沒有這個實體，自然不計入。
            let others = memberSnapshots.compactMap { Self.entityClock(kind: kind, id: id, in: $0, extra: nil) }
            let clock = ([local?.clock, remote?.clock] + others.map(\.clock)).compactMap { $0 }.max()
            guard SnapshotMergeService.wholeSeconds(candidate.deletedAt)
                    >= SnapshotMergeService.wholeSeconds(clock ?? .distantPast) else { continue }
            // 只在 canonical 有、本機沒有，而且本機自己的標記就殺得掉它（這台已經刪了、還沒發布）：成員的標記沒有讓
            // 任何東西多消失，不算成員發起的新刪除（不然這台自己刪的東西會多一筆「成員刪除」、小孩還會多一筆延遲）。
            if local == nil, Self.locallyDeleted(kind: kind, id: id, in: preRound, atOrAfter: clock) { continue }
            // (B) 沒有被知道過。
            guard !known.isKnown(candidate) else { continue }
            detected.append(DetectedDeletion(candidate: candidate, title: local?.title ?? remote?.title,
                                             byMemberId: candidate.memberId, entityClock: clock))
        }
        return detected
    }

    /// 1.17.1 第二輪 M14：這一輪建立者路線要不要「只讀不發布」。
    ///
    /// 本機 store 是空的（建立者裝置清除後重裝、同 Apple ID 重加：preRound 沒有小孩、任務範本、獎勵）而 canonical
    /// 有內容時，(A) 在空的 preRound 裡找不到任何實體——成員帶來的刪除標記全部不會被偵測（不進 vault、不延遲、
    /// 不記日誌）就直接合併發布。這一輪只把 canonical 合併進本機；下一輪 preRound 有了內容，再照常偵測、合併、發布。
    /// 兩邊都空（新家庭）沒有東西會被誤刪，照常走。
    static func readOnlyFirstRound(preRound: FamilySnapshotData, canonical: FamilySnapshotData) -> Bool {
        hasNoContent(preRound) && !hasNoContent(canonical)
    }

    private static func hasNoContent(_ snapshot: FamilySnapshotData) -> Bool {
        snapshot.children.isEmpty && snapshot.taskTemplates.isEmpty && snapshot.rewards.isEmpty
    }

    /// 同一 (id, kind) 多位成員都帶時取 `deletedAt` 最新的一筆（同時間再比 memberId，結果要決定性）。
    /// 順序照第一次出現的位置（＝疊合順序，由舊到新）。
    static func newestPerKey(_ candidates: [CandidateTombstone]) -> [CandidateTombstone] {
        var order: [String] = []
        var newest: [String: CandidateTombstone] = [:]
        for candidate in candidates {
            let identity = "\(candidate.kind)|\(candidate.id.uuidString)"
            if let existing = newest[identity] {
                if candidate.deletedAt > existing.deletedAt
                    || (candidate.deletedAt == existing.deletedAt && candidate.memberId < existing.memberId) {
                    newest[identity] = candidate
                }
            } else {
                order.append(identity)
                newest[identity] = candidate
            }
        }
        return order.compactMap { newest[$0] }
    }

    struct Entity: Sendable, Equatable {
        var title: String?
        var clock: Date?
    }

    /// (A) 的實體與它的時鐘，**對任何一份快照都能呼叫**（preRound、canonical、合併鏈上的成員快照）。
    /// 找不到 → nil。`extra`：小孩的日記時鐘（`childActivityClock` 的 extra；只有 preRound 那一份帶，
    /// 快照帶不到日記）。
    static func entityClock(kind: Tombstone.Kind,
                            id: UUID,
                            in snapshot: FamilySnapshotData,
                            extra: Date?) -> Entity? {
        switch kind {
        case .template:
            guard let template = snapshot.taskTemplates.first(where: { $0.id == id }) else { return nil }
            return Entity(title: template.title, clock: template.updatedAt)
        case .reward:
            guard let reward = snapshot.rewards.first(where: { $0.id == id }) else { return nil }
            return Entity(title: reward.title, clock: reward.updatedAt)
        case .level:
            guard let level = snapshot.levelDefinitions.first(where: { $0.id == id }) else { return nil }
            return Entity(title: level.name, clock: level.updatedAt)
        case .penalty:
            guard let penalty = (snapshot.penalties ?? []).first(where: { $0.id == id }) else { return nil }
            return Entity(title: penalty.reason, clock: penalty.updatedAt)
        case .assignment:
            for child in snapshot.children {
                if let assignment = child.assignments.first(where: { $0.id == id }) {
                    let title = assignment.templateTitle.isEmpty ? child.name : "\(assignment.templateTitle)｜\(child.name)"
                    return Entity(title: title, clock: assignment.updatedAt)
                }
            }
            return nil
        case .growth:
            for child in snapshot.children {
                if let growth = (child.growthRecords ?? []).first(where: { $0.id == id }) {
                    return Entity(title: Self.growthTitle(growth, child: child), clock: growth.updatedAt)
                }
            }
            return nil
        case .profile:
            guard let child = snapshot.children.first(where: { $0.id == id }) else { return nil }
            // 同合併規則 2：profile／星星／連續天數時鐘、成長、約定、兌換、交任務與審核，加上這台的日記。
            let clock = SnapshotMergeService.childActivityClock(child, in: snapshot, extra: extra)
            return Entity(title: child.name, clock: clock)
        }
    }

    /// 本機快照自己的標記（`Family.tombstones`）殺得掉時鐘為 `clock` 的實體嗎（整秒、標記贏平手，同規則 2）。
    static func locallyDeleted(kind: Tombstone.Kind, id: UUID, in preRound: FamilySnapshotData, atOrAfter clock: Date?) -> Bool {
        (preRound.tombstones ?? []).contains { mark in
            mark.id == id && mark.kind == kind.rawValue
                && SnapshotMergeService.wholeSeconds(mark.deletedAt) >= SnapshotMergeService.wholeSeconds(clock ?? .distantPast)
        }
    }

    private static func growthTitle(_ growth: FamilySnapshotData.GrowthSnap,
                                    child: FamilySnapshotData.ChildSnap) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(child.name)｜\(formatter.string(from: growth.date))"
    }
}

// MARK: - §5.4 刪小孩的發布延遲：政策（SYNC_PR6B_DESIGN.md §6.1、§6.2，純函式）

/// 新刪除分成「延遲」與「立即」兩堆。
enum HeldDeletionPolicy {

    /// 規格 §2.5／§5.4 的預設：延遲一天。AppConfig 缺欄位＝24，明確設 0 才是立即發布（P5）。
    static let defaultHours: Int64 = 24

    struct Split: Sendable, Equatable {
        /// 進延遲清單的小孩標記（同時也寫 journal 摘要，`decision=nil`）。
        var held: [HeldTombstone] = []
        /// 這一輪就併入合併的（非小孩；小孩且時數 0；小孩但收到時已經過期）。
        var immediate: [DetectedDeletion] = []
    }

    /// `kind == profile` 且 `hours > 0` 的新刪除 → held；其餘 → immediate。
    ///
    /// **`heldUntil` 從建立者偵測到的時間起算**（1.17.1 第二輪 M5；以前從成員的標記時間起算）：
    /// T1 的成員 iPad 幾週後才開、或建立者手機幾天沒開，偵測時延遲早就到期 → 同一輪立即進
    /// `Family.tombstones`（經私有庫鏡射到建立者 Apple ID 的 1.13 裝置當場硬刪）＋發布，兩段式卡片才剛出現，
    /// 家長根本沒有撤銷的機會。改成從 `now` 起算，每一筆小孩刪除都保證有完整的延遲時數可以撤銷。
    /// 標記若在未來（成員時鐘快，已被 (e) 夾到 ≤ 記錄時間＋5 分鐘），取兩者較晚的。
    /// `tombstoneAt` 仍是成員原始標記的整秒（摘要的鍵、決定配對都靠它）。
    static func split(_ detected: [DetectedDeletion],
                      hours: Int64,
                      now: Date,
                      byLabel: (String) -> String?) -> Split {
        var split = Split()
        for deletion in detected {
            guard deletion.isChild, hours > 0 else { split.immediate.append(deletion); continue }
            let tombstoneAt = DeletionKey.wholeSecond(deletion.candidate.deletedAt)
            let until = HeldTombstone.heldUntil(tombstoneAt: max(tombstoneAt, DeletionKey.wholeSecond(now)),
                                                hours: hours)
            guard until > now else { split.immediate.append(deletion); continue }
            split.held.append(HeldTombstone(childId: deletion.id, tombstoneAt: tombstoneAt, heldUntil: until,
                                            byMemberId: deletion.byMemberId, byLabel: byLabel(deletion.byMemberId)))
        }
        return split
    }
}

// MARK: - 延遲清單的重建與剝除（SYNC_PR6B_DESIGN.md §6.3、§6.4；§9.1 第 1、2 列，純函式）

enum HeldTombstoneFilter {

    /// 每輪開頭（偵測之前）把本機延遲清單和記錄對齊之後的結果。
    struct Reconciliation: Sendable, Equatable {
        /// 對齊後的全部延遲項目（含這一輪到期的）——偵測的 (B) 與剝除都看這一份。
        var held: [HeldTombstone] = []
        /// `heldUntil ≤ now`：這一輪合成標記併入合併、從清單移除（§6.4）。
        var due: [HeldTombstone] = []
        /// `held − due`：這一輪寫進本機檔與 `extHeldTombstonesJSON` 的。
        var remaining: [HeldTombstone] = []
        /// 記錄上的紀錄說別台已撤銷、本機還不知道 → 補進本機 DecidedDeletions（否則成員的標記會再被偵測成新刪除）。
        var newDecisions: [DecidedDeletion] = []
    }

    /// §6.3：
    ///
    ///     held ＝ (記錄上的 ∪ 本機 journal 裡還沒發布的) − { 已決定（撤銷／保留／復原／刪除，5 分鐘容許）}
    ///
    /// * 記錄上有、本機沒有 → 別台偵測到的，加進本機（這台也會剝除、也能撤銷）。
    /// * 本機有、記錄上沒有、journal 也沒有 → 別台已經撤銷或到期處理了 → 丟掉；若記錄上的紀錄對應
    ///   `decision == revoked`，同時補進本機 decisions。
    /// * 記錄的 `extHeldTombstonesJSON` 解碼失敗（`recordUnknown`，P6）→ 記錄視為未知，以本機清單為準。
    /// * 兩邊都有同一個小孩 → 取 `heldUntil` **較早**的（先到期的那台說了算，兩台收斂到同一個時間）。
    static func reconcile(record: [HeldTombstone],
                          recordUnknown: Bool,
                          local: [HeldTombstone],
                          unpublishedKeys: Set<DeletionKey>,
                          decisions: [DecidedDeletion],
                          logged: [DeletionLogEntry],
                          now: Date) -> Reconciliation {
        var result = Reconciliation()
        var merged: [HeldTombstone] = []
        var seen: Set<UUID> = []
        if recordUnknown {
            merged = local
            seen = Set(local.map(\.childId))
        } else {
            let localById = Dictionary(local.map { ($0.childId, $0) }, uniquingKeysWith: { first, _ in first })
            for item in record where seen.insert(item.childId).inserted {
                if let mine = localById[item.childId], mine.heldUntil < item.heldUntil {
                    var earlier = item
                    earlier.heldUntil = mine.heldUntil
                    merged.append(earlier)
                } else {
                    merged.append(item)
                }
            }
            for item in local where !seen.contains(item.childId) {
                if unpublishedKeys.contains(DeletionKey(item)) {
                    seen.insert(item.childId)
                    merged.append(item)
                    continue
                }
                // 別台已撤銷／到期處理：丟掉；撤銷的補進本機 decisions。
                let revoked = logged.first {
                    $0.kind == Tombstone.Kind.profile.rawValue
                        && $0.entityId.uppercased() == item.childId.uuidString
                        && $0.decision == DeletionDecision.revoked.rawValue
                }
                if let revoked, let decided = DecidedDeletion(revoked),
                   !decisions.contains(where: { $0.identity == decided.identity && $0.deletedAt == decided.deletedAt }) {
                    result.newDecisions.append(decided)
                }
            }
        }
        let allDecisions = decisions + result.newDecisions
        let alive = merged.filter { item in
            !allDecisions.contains { decision in
                decision.kind == Tombstone.Kind.profile.rawValue
                    && decision.entityId == item.childId.uuidString
                    && SnapshotMergeService.wholeSeconds(item.tombstoneAt)
                        <= SnapshotMergeService.wholeSeconds(decision.deletedAt) + KnownDeletions.decisionTolerance
            }
        }
        result.held = alive
        result.due = alive.filter { $0.isDue(at: now) }
        result.remaining = alive.filter { !$0.isDue(at: now) }
        return result
    }

    /// §6.2 的剝除：鏈裡每一份**成員**快照移除 (a) `id ∈ heldChildIds` 的 profile 標記、(b) (id, kind) 在
    /// `decided` 裡且 `deletedAt ≤ 決定時標記 ＋ 5 分鐘` 的標記（P3）。canonical（鏈的第一折）不動——
    /// 它是全家的權威值，那裡若有標記就代表刪除已經發布了。
    static func strip(_ chain: [FamilySnapshotData],
                      canonicalFirst: Bool = true,
                      heldChildIds: Set<UUID>,
                      decided: [DecidedDeletion]) -> [FamilySnapshotData] {
        guard !heldChildIds.isEmpty || !decided.isEmpty else { return chain }
        return chain.enumerated().map { index, snapshot in
            guard !(canonicalFirst && index == 0), let tombstones = snapshot.tombstones, !tombstones.isEmpty else {
                return snapshot
            }
            let kept = tombstones.filter { !shouldStrip($0, heldChildIds: heldChildIds, decided: decided) }
            guard kept.count != tombstones.count else { return snapshot }
            return snapshot.replacingTombstones(kept)
        }
    }

    static func shouldStrip(_ tombstone: FamilySnapshotData.TombstoneSnap,
                            heldChildIds: Set<UUID>,
                            decided: [DecidedDeletion]) -> Bool {
        if tombstone.kind == Tombstone.Kind.profile.rawValue, heldChildIds.contains(tombstone.id) { return true }
        let identity = "\(tombstone.kind)|\(tombstone.id.uuidString)"
        let second = SnapshotMergeService.wholeSeconds(tombstone.deletedAt)
        return decided.contains { decision in
            decision.identity == identity
                && second <= SnapshotMergeService.wholeSeconds(decision.deletedAt) + KnownDeletions.decisionTolerance
        }
    }

    /// §6.4 到期：把 `deletedAt` 改成 `max(tombstoneAt, now)` 再併入。延遲是「晚 24 小時發布」，不是試用期：
    /// 期限內小孩照常用 App（交任務、加星都會前推 `childActivityClock`），沿用原始 `deletedAt` 會讓規則 2
    /// 在到期那一刻把這筆刪除靜默作廢。重蓋之後標記照樣判死 → park → 兩段式卡片，家長在卡片上決定。
    static func restamped(_ due: [HeldTombstone], now: Date) -> [FamilySnapshotData.TombstoneSnap] {
        due.map {
            FamilySnapshotData.TombstoneSnap(id: $0.childId, kind: Tombstone.Kind.profile.rawValue,
                                             deletedAt: max($0.tombstoneAt, now))
        }
    }
}

extension FamilySnapshotData {

    /// §6.4：只有標記的快照，接在合併鏈的最後一折。`merge` 對缺席的實體不做任何事（一邊有就保留，
    /// 只有標記會殺），所以這一折只會讓對應的小孩依規則 2 判死 → `deleteProfileIds` → park。
    /// `familyName` 是空字串：合併時「remote 為空 → 本機的名字贏」。
    static func tombstonesOnly(_ tombstones: [TombstoneSnap], exportedAt: Date) -> FamilySnapshotData {
        FamilySnapshotData(
            version: FamilySnapshotData.currentVersion, exportedAt: exportedAt, familyName: "",
            levelDefinitions: [], taskTemplates: [], rewards: [], children: [],
            tombstones: tombstones, instances: nil, redemptions: nil, achievements: nil, penalties: nil,
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil, travelOwnerRecordName: nil)
    }

    /// 同一份快照、只換標記（欄位是 `let`，只能重建）。
    func replacingTombstones(_ tombstones: [TombstoneSnap]) -> FamilySnapshotData {
        FamilySnapshotData(
            version: version, exportedAt: exportedAt, familyName: familyName,
            levelDefinitions: levelDefinitions, taskTemplates: taskTemplates, rewards: rewards, children: children,
            tombstones: tombstones, instances: instances, redemptions: redemptions,
            achievements: achievements, penalties: penalties,
            penaltyCapEnabled: penaltyCapEnabled, penaltyCap: penaltyCap,
            penaltySettingsUpdatedAt: penaltySettingsUpdatedAt,
            travelShareURL: travelShareURL, travelShareUpdatedAt: travelShareUpdatedAt,
            travelShareGeneration: travelShareGeneration, travelOwnerRecordName: travelOwnerRecordName)
    }
}
