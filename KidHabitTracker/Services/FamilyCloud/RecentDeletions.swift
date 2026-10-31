import Foundation
import SwiftData

// MARK: - 「最近刪除」：列狀態、復原、撤銷、橫幅（SYNC_1.17_SPEC.md §5.3、§5.4；SYNC_PR6B_DESIGN.md §7、§8）
//
// 建立者裝置上「成員發起的刪除」的事後保險（Austin 決定 2：刪除不擋，這是事後保險）。
// 資料來源：`extDeletionLogJSON`（記錄上的摘要）∪ 本機 journal（還沒發布的）∪ 本機 vault（完整資料）。
//
//   列的狀態（依序判定）
//     held              延遲發布中（剩 N 小時）                        ［撤銷］（PIN）
//     heldLocallyDeleted 延遲中、但這台已自己刪了他（PR7 B5-3）        「這台已刪除；到期後將從全家刪除」，不給［撤銷］
//     awaiting          這台 PendingChildDeletions 有他                 「等你決定」→ 總覽卡片
//     decided           decision ∈ kept/restored/revoked/deleted        反灰＋決定文字
//     onAnotherDevice   vault 在別台（vaultRef 的 device ≠ 這台）       反灰＋「完整資料存在『<顯示名>』」（PR7 B5-1：不顯示識別碼）
//     unavailable       沒有 vaultRef、或本機檔已修剪                   反灰＋「完整資料已不在這台裝置」
//     expired           超過 30 天（檔案已修剪）                        反灰＋「已超過 30 天」
//     restorable        vault 在這台、未過期、還沒決定                  ［復原］（PIN）
//
// 復原（§7）的鐵則：**星星不直接寫值，也不記事件**。小孩的星星三欄以「這台鏡像裡的暫存」
// （＝記錄上的 B[X]，設計 §5.5）當種子交給 `SnapshotMergeService.mergeRemoteChain`；鏡像沒有他的
// 暫存就整個不復原、回 `.needsSyncFirst`（「請先完成一次同步再復原」）。理由（6b 驗收 B1）：
// 「這台鏡像沒有」≠「記錄上沒有」——另一台建立者裝置可能已經把他的暫存發布上去（這台從 park 起
// 條件寫入一直失敗時鏡像就是舊的），此時以 `restore:` 事件補差額，下一輪 V ＝ B[X]（別台的暫存）
// ＋ δ 會把同一批星星算兩次（F1）。先同步一輪，記錄上有暫存就會被 parked ∪ vault 續帶回這台的
// 鏡像（種子就有了）；真的沒有（F24 雙重事故）則持續提示先同步——失效方向安全：多按一次同步、
// 極端下復原不了，但絕不雙算。
// 這個檔案裡沒有 `currentStars +=`／`-=`、沒有 `child.currentStars =`（`RecentDeletionsModelTests` 原始碼比對）。
//
// 這個檔案**沒有一行會在開關關閉時被執行**：入口只有設定頁的「最近刪除」列（建立者路線跑過、
// `<code>.deletions.json` 存在才顯示）與總覽的橫幅（`creatorNewDeletionBanner` 只在 `noteCreatorRound` 設）。

// 家長 PIN 憑證：沿用 `ParentPINProof`（FamilyRoster.swift；init 是 private，只有 `verify(pin:family:)` 通過
// 才拿得到）。畫面由 `ParentPINGateSheet` 鑄造再交給模型——復原與撤銷都要它（規格 §5.3、§5.4）。

// MARK: - 橫幅

/// 總覽頁的一次性提示：「<byLabel> 刪除了 N 項，可在「最近刪除」復原」。
struct DeletionBanner: Sendable, Equatable {
    /// 名單上的暱稱；nil ＝ 另一位家長。
    var byLabel: String?
    var count: Int
    /// 關閉時寫進 `seenBanners` 的鍵。
    var keys: [DeletionKey]

    /// 設計 §8.3：從記錄上的紀錄（∪ journal）算出還沒看過、還沒決定、成員發起的那幾筆，依 `byLabel`
    /// 分組，取最新的一組。已決定過的（含別台決定、由紀錄的 `decision` 得知）不再顯示；看過的不再顯示。
    static func build(log: [DeletionLogEntry], seen: Set<String>, now: Date,
                      retentionDays: Int = DeletionLogEntry.retentionDays) -> DeletionBanner? {
        let cutoff = now.addingTimeInterval(-TimeInterval(retentionDays) * 86_400)
        let fresh = log.filter { entry in
            entry.decision == nil
                && entry.kind != DeletionLogEntry.starsClampedKind
                && entry.byMemberId != nil
                && entry.deletedAt >= cutoff
                && !seen.contains(CreatorDeletionStore.bannerKey(entry.key))
        }
        guard !fresh.isEmpty else { return nil }
        // 依 (memberId, label) 分組；最新的一組先顯示，關閉後下一組才出現。
        var groups: [String: [DeletionLogEntry]] = [:]
        for entry in fresh {
            groups["\(entry.byMemberId ?? "")|\(entry.byLabel ?? "")", default: []].append(entry)
        }
        guard let newest = groups.values.max(by: { lhs, rhs in
            (lhs.map(\.deletedAt).max() ?? .distantPast) < (rhs.map(\.deletedAt).max() ?? .distantPast)
        }) else { return nil }
        let sorted = newest.sorted { $0.deletedAt > $1.deletedAt }
        return DeletionBanner(byLabel: sorted.first?.byLabel, count: sorted.count, keys: sorted.map(\.key))
    }
}

// MARK: - 列

enum RecentDeletionState: Sendable, Equatable {
    case held(HeldTombstone)
    /// PR7 B5-3：延遲發布中，但這個小孩已不在這台的 store 也不在 parked
    /// （＝建立者自己在這台刪了他）。撤銷會把「已經不存在的小孩」的 updatedAt 前推
    /// ——行為未定義，所以這一列只說明「到期後將從全家刪除」，不給［撤銷］。
    case heldLocallyDeleted(HeldTombstone)
    case awaiting
    case restorable
    case decided(DeletionDecision, Date)
    /// PR7 B5-1：vault 在另一台家長裝置。`name` 是那台的**顯示名**（`vaultDeviceName`＝建立者在那台
    /// 自己取的「這台裝置的名稱」，實測前必修 B）；那台沒取名、或舊資料沒記錄時 nil，UI 退回
    /// 「另一台家長裝置」——一律不顯示裝置識別碼。
    case onAnotherDevice(name: String?)
    /// 這筆沒有 vault（寫檔失敗）或這台的檔已修剪：資料已不在。
    case unavailable
    case expired
}

struct RecentDeletionRow: Identifiable, Sendable, Equatable {
    var entry: DeletionLogEntry
    var state: RecentDeletionState

    var id: String { CreatorDeletionStore.bannerKey(entry.key) }
    var kind: Tombstone.Kind? { Tombstone.Kind(rawValue: entry.kind) }
    var entityId: UUID? { UUID(uuidString: entry.entityId) }
    var isChild: Bool { entry.kind == Tombstone.Kind.profile.rawValue }
    var deletedAt: Date { entry.deletedAt }

    var isRestorable: Bool {
        if case .restorable = state { return true }
        return false
    }

    var isHeld: Bool {
        if case .held = state { return true }
        return false
    }

    /// 反灰的列（不能按）。`heldLocallyDeleted` 不反灰：倒數還在走，只是這台沒有動作可做。
    var isDimmed: Bool {
        switch state {
        case .held, .heldLocallyDeleted, .awaiting, .restorable: return false
        case .decided, .onAnotherDevice, .unavailable, .expired: return true
        }
    }
}

/// 列的計算（純函式，`RecentDeletionsModel.reload` 與測試共用）。
enum RecentDeletionRows {

    struct Input: Sendable {
        /// 記錄上的紀錄（最近一次成功讀到／寫出去的 `extDeletionLogJSON`）。
        var published: [DeletionLogEntry]
        /// 本機還沒發布的（含決定更新）。
        var journal: [DeletionLogEntry]
        /// 本機延遲清單。
        var held: [HeldTombstone]
        /// 本機 DecidedDeletions。
        var decisions: [DecidedDeletion]
        /// 這台 vault 目錄裡的檔案索引。
        var vaultEntries: [DeletionVault.Entry]
        /// 這台 vault 有、紀錄上沒有的：從檔案補一筆摘要（冷啟動、紀錄還沒讀到時清單不會是空的）。
        var vaultOnly: [VaultFile]
        /// 等家長決定的小孩（`PendingChildDeletions`）。
        var parked: Set<UUID>
        var device: String
        var now: Date
        /// PR7 B5-3：本機 store 現存的小孩 id。**nil＝呼叫端沒提供**（沿用 `.held` 行為，
        /// 不做「這台已刪除」判定）——預設 nil 讓「不知道」永遠不會被誤判成「已刪除」。
        var localChildIds: Set<UUID>?

        init(published: [DeletionLogEntry] = [], journal: [DeletionLogEntry] = [], held: [HeldTombstone] = [],
             decisions: [DecidedDeletion] = [], vaultEntries: [DeletionVault.Entry] = [], vaultOnly: [VaultFile] = [],
             parked: Set<UUID> = [], device: String, now: Date, localChildIds: Set<UUID>? = nil) {
            self.published = published
            self.journal = journal
            self.held = held
            self.decisions = decisions
            self.vaultEntries = vaultEntries
            self.vaultOnly = vaultOnly
            self.parked = parked
            self.device = device
            self.now = now
            self.localChildIds = localChildIds
        }
    }

    /// 紀錄 ∪ journal（同鍵時 journal 的 `decision`／`title` 非 nil 才覆蓋）∪ vault 才有的，依 `deletedAt` 倒序。
    static func build(_ input: Input) -> [RecentDeletionRow] {
        var merged: [DeletionKey: DeletionLogEntry] = [:]
        var order: [DeletionKey] = []
        for entry in input.published where entry.kind != DeletionLogEntry.starsClampedKind {
            let key = entry.key
            if merged[key] == nil { order.append(key) }
            merged[key] = entry
        }
        for entry in input.journal where entry.kind != DeletionLogEntry.starsClampedKind {
            let key = entry.key
            if var existing = merged[key] {
                if let decision = entry.decision { existing.decision = decision }
                if existing.title == nil { existing.title = entry.title }
                if existing.vaultRef == nil { existing.vaultRef = entry.vaultRef }
                merged[key] = existing
            } else {
                order.append(key)
                merged[key] = entry
            }
        }
        for file in input.vaultOnly {
            let key = file.key
            guard merged[key] == nil else { continue }
            order.append(key)
            merged[key] = DeletionLogEntry(kind: file.kind, entityId: file.entityId, deletedAt: file.deletedAt,
                                           title: file.title, byMemberId: file.byMemberId, byLabel: file.byLabel,
                                           vaultRef: DeletionVault.ref(device: file.device, fileName: file.fileName),
                                           vaultDeviceName: file.vaultDeviceName)
        }
        let localFiles = Set(input.vaultEntries.map(\.fileName))
        let cutoff = input.now.addingTimeInterval(-TimeInterval(DeletionLogEntry.retentionDays) * 86_400)
        return order.compactMap { key -> RecentDeletionRow? in
            guard let entry = merged[key] else { return nil }
            let state = state(of: entry, input: input, localFiles: localFiles, cutoff: cutoff)
            return RecentDeletionRow(entry: entry, state: state)
        }
        .sorted { lhs, rhs in
            lhs.deletedAt == rhs.deletedAt ? lhs.id < rhs.id : lhs.deletedAt > rhs.deletedAt
        }
    }

    /// PR7 §5.2：總覽 `PendingChildDeletionCard` 的「由 X 發起」——刪除紀錄裡這個小孩
    /// 最近一筆的名單暱稱；查不到回 nil（卡片維持中性的「另一台裝置」）。
    static func initiatorLabel(childId: UUID, in log: [DeletionLogEntry]) -> String? {
        log.filter { $0.kind == Tombstone.Kind.profile.rawValue
                && $0.entityId.uppercased() == childId.uuidString.uppercased() }
            .sorted { $0.deletedAt > $1.deletedAt }
            .first?.byLabel
    }

    static func state(of entry: DeletionLogEntry, input: Input,
                      localFiles: Set<String>, cutoff: Date) -> RecentDeletionState {
        let key = entry.key
        let second = SnapshotMergeService.wholeSeconds(entry.deletedAt)
        if entry.kind == Tombstone.Kind.profile.rawValue, let id = UUID(uuidString: entry.entityId) {
            if let held = input.held.first(where: {
                $0.childId == id
                    && second <= SnapshotMergeService.wholeSeconds($0.tombstoneAt) + KnownDeletions.decisionTolerance
            }) {
                // PR7 B5-3：延遲期間建立者自己在這台刪了他（不在本機 store、也不在 parked）——
                // 撤銷沒有東西可以撤回來，只說明狀態、不給按鈕。localChildIds 沒提供時不判定。
                if let local = input.localChildIds, !local.contains(id), !input.parked.contains(id) {
                    return .heldLocallyDeleted(held)
                }
                return .held(held)
            }
            if input.parked.contains(id) { return .awaiting }
        }
        // 已保留／已復原／已撤銷 ＝ 實體活著，沒有東西可復原。**［刪除］不算**：家長確認刪除之後
        // 30 天內仍可從 vault 復原（§5.3：按刪除的那台才是失去他的那台，復原入口該在它手上）。
        let local = input.decisions.first {
            $0.identity == key.identity
                && second <= SnapshotMergeService.wholeSeconds($0.deletedAt) + KnownDeletions.decisionTolerance
        }
        if let raw = entry.decision, let decision = DeletionDecision(rawValue: raw), decision != .deleted {
            return .decided(decision, local?.decidedAt ?? entry.publishedAt ?? entry.deletedAt)
        }
        if let local, local.decision != .deleted {
            return .decided(local.decision, local.decidedAt)
        }
        if entry.deletedAt < cutoff { return .expired }
        guard let ref = entry.vaultRef, let parsed = DeletionVault.parse(ref: ref) else {
            return .unavailable
        }
        // PR7 B5-1：別台的 vault 只顯示顯示名（`vaultDeviceName`；舊資料沒有就 nil），
        // 一律不把 `parsed.device`（per-install 識別碼）拿去顯示。
        guard parsed.device == input.device else { return .onAnotherDevice(name: entry.vaultDeviceName) }
        guard localFiles.contains(parsed.fileName) else { return .unavailable }
        return .restorable
    }
}

// MARK: - 復原快照（純函式）

/// 把 vault 的 payload 改成「可以直接交給 `mergeRemoteChain` 的一折」：實體的 `updatedAt` 改成晚於所有
/// 已知標記（規則 2 復活、標記從 `Family.tombstones` 消失）、小孩的星星三欄換成種子、`tombstones = nil`。
enum VaultRestoreBuilder {

    static func restoreSnapshot(_ payload: FamilySnapshotData,
                                kind: Tombstone.Kind,
                                entityId id: UUID,
                                updatedAt: Date,
                                stars seed: StarsValue?) -> FamilySnapshotData {
        switch kind {
        case .template:
            // M15：範本切片帶著同一輪被連帶刪除的指派（殼層小孩，1.17.1 第二輪起）——一起改時鐘、一起復原。
            // 舊的 vault 檔沒有 children，結果和以前相同。
            return VaultPayloadBuilder.shell(payload, taskTemplates: payload.taskTemplates.map {
                $0.id == id ? restamped($0, updatedAt) : $0
            }, children: payload.children.map { child in
                replacing(child, assignments: child.assignments.map { restamped($0, updatedAt) },
                          growthRecords: child.growthRecords, updatedAt: child.updatedAt, stars: nil)
            })
        case .reward:
            return VaultPayloadBuilder.shell(payload, rewards: payload.rewards.map {
                $0.id == id ? restamped($0, updatedAt) : $0
            })
        case .level:
            return VaultPayloadBuilder.shell(payload, levelDefinitions: payload.levelDefinitions.map {
                $0.id == id ? restamped($0, updatedAt) : $0
            })
        case .penalty:
            return VaultPayloadBuilder.shell(payload, penalties: (payload.penalties ?? []).map {
                $0.id == id ? restamped($0, updatedAt) : $0
            })
        case .assignment:
            return VaultPayloadBuilder.shell(payload, children: payload.children.map { child in
                replacing(child, assignments: child.assignments.map { $0.id == id ? restamped($0, updatedAt) : $0 },
                          growthRecords: child.growthRecords, updatedAt: child.updatedAt, stars: nil)
            })
        case .growth:
            return VaultPayloadBuilder.shell(payload, children: payload.children.map { child in
                replacing(child, assignments: child.assignments,
                          growthRecords: (child.growthRecords ?? []).map { $0.id == id ? restamped($0, updatedAt) : $0 },
                          updatedAt: child.updatedAt, stars: nil)
            })
        case .profile:
            return VaultPayloadBuilder.shell(
                payload,
                children: payload.children.map { child in
                    guard child.id == id else { return child }
                    // 種子（暫存）當星星。呼叫端保證小孩一定帶種子（沒有種子不復原，B1）；
                    // `?? .zero` 只是型別上的退路，不是允許從 0 重建。
                    return replacing(child, assignments: child.assignments, growthRecords: child.growthRecords,
                                     updatedAt: updatedAt, stars: seed ?? .zero)
                },
                instances: payload.instances ?? [],
                redemptions: payload.redemptions ?? [],
                achievements: payload.achievements ?? [],
                penalties: payload.penalties ?? [])
        }
    }

    static func replacing(_ child: FamilySnapshotData.ChildSnap,
                          assignments: [FamilySnapshotData.AssignmentSnap],
                          growthRecords: [FamilySnapshotData.GrowthSnap]?,
                          updatedAt: Date?,
                          stars: StarsValue?) -> FamilySnapshotData.ChildSnap {
        FamilySnapshotData.ChildSnap(
            id: child.id, name: child.name, avatarName: child.avatarName,
            currentStars: stars?.currentStars ?? child.currentStars,
            totalStarsEarned: stars?.totalStarsEarned ?? child.totalStarsEarned,
            currentStreak: child.currentStreak, longestStreak: child.longestStreak,
            assignments: assignments,
            updatedAt: updatedAt, streakUpdatedAt: child.streakUpdatedAt,
            // 種子的時鐘，**不是 now**（下一輪 §4.8 才不會把它判成無法解釋的本機差異）。
            starsUpdatedAt: stars.map { $0.starsUpdatedAt ?? .distantPast } ?? child.starsUpdatedAt,
            lastCompletedDate: child.lastCompletedDate,
            lastDailyBonusDate: child.lastDailyBonusDate,
            lastDailyBonusAmount: child.lastDailyBonusAmount,
            bonusHistory: child.bonusHistory,
            birthDate: child.birthDate, gender: child.gender,
            growthRecords: growthRecords)
    }

    static func restamped(_ snap: FamilySnapshotData.TemplateSnap, _ updatedAt: Date) -> FamilySnapshotData.TemplateSnap {
        FamilySnapshotData.TemplateSnap(
            id: snap.id, title: snap.title, taskDescription: snap.taskDescription, iconName: snap.iconName,
            category: snap.category, difficulty: snap.difficulty, pointValue: snap.pointValue,
            requiresProof: snap.requiresProof, sortOrder: snap.sortOrder, updatedAt: updatedAt, builtinKey: snap.builtinKey)
    }

    static func restamped(_ snap: FamilySnapshotData.RewardSnap, _ updatedAt: Date) -> FamilySnapshotData.RewardSnap {
        FamilySnapshotData.RewardSnap(
            id: snap.id, title: snap.title, iconName: snap.iconName, cost: snap.cost, tier: snap.tier,
            rewardDescription: snap.rewardDescription, sortOrder: snap.sortOrder, updatedAt: updatedAt,
            builtinKey: snap.builtinKey)
    }

    static func restamped(_ snap: FamilySnapshotData.LevelSnap, _ updatedAt: Date) -> FamilySnapshotData.LevelSnap {
        FamilySnapshotData.LevelSnap(
            id: snap.id, order: snap.order, name: snap.name, requiredStars: snap.requiredStars,
            iconName: snap.iconName, updatedAt: updatedAt, builtinKey: snap.builtinKey)
    }

    static func restamped(_ snap: FamilySnapshotData.PenaltySnap, _ updatedAt: Date) -> FamilySnapshotData.PenaltySnap {
        FamilySnapshotData.PenaltySnap(
            id: snap.id, childId: snap.childId, reason: snap.reason, stars: snap.stars,
            redeemedStars: snap.redeemedStars, makeupInstanceId: snap.makeupInstanceId,
            makeupTitle: snap.makeupTitle, status: snap.status, createdAt: snap.createdAt, updatedAt: updatedAt)
    }

    static func restamped(_ snap: FamilySnapshotData.AssignmentSnap, _ updatedAt: Date) -> FamilySnapshotData.AssignmentSnap {
        FamilySnapshotData.AssignmentSnap(
            id: snap.id, templateId: snap.templateId, templateTitle: snap.templateTitle,
            recurrenceRule: snap.recurrenceRule, isActive: true, updatedAt: updatedAt)
    }

    static func restamped(_ snap: FamilySnapshotData.GrowthSnap, _ updatedAt: Date) -> FamilySnapshotData.GrowthSnap {
        FamilySnapshotData.GrowthSnap(
            id: snap.id, date: snap.date, heightCm: snap.heightCm, weightKg: snap.weightKg,
            note: snap.note, updatedAt: updatedAt)
    }

}

// MARK: - 模型

enum RecentDeletionError: LocalizedError, Equatable {
    /// 這一列不是可復原的狀態（反灰、延遲中、等你決定、已決定）。
    case notRestorable
    /// vault 在另一台家長裝置。`device` 是那台的**顯示名**（PR7 B5-1；不是識別碼；
    /// 那台沒取名、或舊資料沒記錄時 nil → 「另一台家長裝置」）。
    case vaultOnAnotherDevice(device: String?)
    /// vault 已不在（沒有 vaultRef、本機檔已修剪或已過期）。
    case vaultUnavailable
    /// 已有另一位同名的小孩（P4：`apply` 的同名回退會認領他）。
    case sameNameChild(String)
    /// 小孩在這台鏡像裡沒有暫存（種子）：先同步一輪把記錄上的暫存續帶回來再復原
    /// （B1：不能拿「鏡像沒有」當「記錄上也沒有」的證據，補差額事件會雙算）。
    case needsSyncFirst
    case unknownKind
    /// 這個小孩不在延遲清單（已到期、已撤銷、或這台不是建立者路線）。
    case notHeld
    /// M15：指派的任務範本已經被刪，要先復原範本（範本會帶著同一次被刪的指派一起回來）。
    /// 1.17.2（P3-6）：只在範本有刪除標記、**而且這台的 vault 還有它**（真的能在「最近刪除」復原）時用。
    case templateDeletedFirst(String)
    /// 1.17.2（P3-6）：範本在這台但停用了，而且「最近刪除」復原不了它（只是被停用、標記已修剪，或範本的 vault
    /// 已過期／在別台）。要先到「已封存的任務與獎勵」重新上架範本，再復原指派。
    case templateArchivedFirst(String)
    /// 1.17.2（P3-6）：範本不在這台（還沒同步過來，或早就不在了），vault 也沒有它。指派的切片不帶範本，
    /// 直接放行的話合併找不到範本會整筆跳過，決定卻記成已復原。
    case templateMissing(String)

    var errorDescription: String? {
        switch self {
        case .notRestorable:
            return String(localized: "這一筆現在不能復原。")
        case .vaultOnAnotherDevice(let device):
            if let device {
                return String(localized: "完整資料存在「\(device)」，請在那台裝置復原。")
            }
            return String(localized: "完整資料存在另一台家長裝置，請在那台裝置復原。")
        case .vaultUnavailable:
            return String(localized: "完整資料已不在這台裝置，無法復原。")
        case .sameNameChild(let name):
            return String(localized: "已有另一位叫「\(name)」的小孩，請先改名再復原。")
        case .needsSyncFirst:
            return String(localized: "請先完成一次同步再復原。")
        case .unknownKind:
            return String(localized: "這一筆的資料格式無法辨識。")
        case .notHeld:
            return String(localized: "這一筆已不在延遲發布中。")
        case .templateDeletedFirst(let title):
            return String(localized: "任務「\(title)」已被刪除，請先復原這個任務，它的指派會一起回來。")
        case .templateArchivedFirst(let title):
            return String(localized: "任務「\(title)」目前已封存，請先到設定的「已封存的任務與獎勵」重新上架，再復原這個指派。")
        case .templateMissing(let title):
            return String(localized: "任務「\(title)」不在這台裝置上。請先同步一次再復原這個指派；同步之後還是沒有這個任務，這個指派就無法復原。")
        }
    }
}

enum RestoreOutcome: Sendable, Equatable {
    case restored
    /// 實體本來就活著（例如按過［保留］）：只記決定。
    case alreadyAlive
}

/// 「最近刪除」的模型：列狀態、復原、撤銷。`@MainActor`（動 SwiftData）。
@MainActor
@Observable
final class RecentDeletionsModel {

    let code: String
    @ObservationIgnored private let deletionStore: CreatorDeletionStore
    @ObservationIgnored private let vault: DeletionVault
    @ObservationIgnored private let creatorStore: CreatorSyncStore
    @ObservationIgnored private let device: String
    @ObservationIgnored private let defaults: UserDefaults
    /// 測試可撥的時鐘。
    @ObservationIgnored var clock: () -> Date = { Date() }

    private(set) var rows: [RecentDeletionRow] = []
    #if DEBUG
    /// 截圖掛鉤：列是假的，動作不做事、不碰檔案。
    private(set) var isDemo = false
    #endif

    /// vault 與鏡像都跟著 `deletionStore.directory` 走（和 `CloudKitSyncService` 同一條推導規則）。
    init(code: String,
         deletionStore: CreatorDeletionStore = .default(),
         creatorStore: CreatorSyncStore? = nil,
         device: String,
         defaults: UserDefaults = .standard) {
        self.code = code
        self.deletionStore = deletionStore
        self.vault = DeletionVault.sibling(of: deletionStore.directory)
        self.creatorStore = creatorStore ?? CreatorSyncStore(directory: deletionStore.directory)
        self.device = device
        self.defaults = defaults
    }

    /// 這台是不是建立者路線（檔案只在建立者路線跑過才會存在）。
    var isAvailable: Bool { deletionStore.exists(code: code) }

    /// 重算列。`published`＝最近一次成功讀到／寫出去的 `extDeletionLogJSON`（`CloudKitSyncService.creatorDeletionLog`）。
    /// `localChildIds`＝本機 store 現存的小孩（PR7 B5-3：held 而小孩已不在 → 「這台已刪除」列；
    /// nil＝不判定）。開啟時順便修剪 vault（設計 §5.1：回合開頭與「最近刪除」開啟時各跑一次）。
    func reload(published: [DeletionLogEntry], localChildIds: Set<UUID>? = nil) {
        #if DEBUG
        if isDemo { return }
        #endif
        let now = clock()
        vault.prune(code: code, now: now)
        let entries = vault.entries(code: code)
        let known = Set(published.map(\.key)).union(deletionStore.entries(code: code).map(\.key))
        let vaultOnly = entries.filter { !known.contains($0.key) }
            .compactMap { vault.load(fileName: $0.fileName, code: code) }
        rows = RecentDeletionRows.build(RecentDeletionRows.Input(
            published: published,
            journal: deletionStore.entries(code: code),
            held: deletionStore.held(code: code),
            decisions: deletionStore.decided(code: code),
            vaultEntries: entries,
            vaultOnly: vaultOnly,
            parked: PendingChildDeletions.ids(in: defaults),
            device: device,
            now: now,
            localChildIds: localChildIds))
    }

    // MARK: 復原（設計 §7）

    /// 需要家長 PIN。星星只走種子（暫存）、不直接寫值也不記事件；小孩沒有種子 → `.needsSyncFirst`（B1）。
    @discardableResult
    func restore(_ row: RecentDeletionRow, family: Family, context: ModelContext,
                 proof: ParentPINProof) throws -> RestoreOutcome {
        _ = proof
        #if DEBUG
        if isDemo { return .restored }
        #endif
        guard row.isRestorable else {
            if case .onAnotherDevice(let name) = row.state { throw RecentDeletionError.vaultOnAnotherDevice(device: name) }
            if case .unavailable = row.state { throw RecentDeletionError.vaultUnavailable }
            throw RecentDeletionError.notRestorable
        }
        guard let ref = row.entry.vaultRef, let file = vault.load(ref: ref, code: code, device: device) else {
            // PR7 B5-1：錯誤訊息只講顯示名（`vaultDeviceName`），不把識別碼漏出去；
            // ref 指向這台但檔案已不在 → 「已不在這台裝置」。
            if let parsed = row.entry.vaultRef.flatMap({ DeletionVault.parse(ref: $0) }), parsed.device != device {
                throw RecentDeletionError.vaultOnAnotherDevice(device: row.entry.vaultDeviceName)
            }
            throw RecentDeletionError.vaultUnavailable
        }
        guard let kind = Tombstone.Kind(rawValue: file.kind), let id = UUID(uuidString: file.entityId) else {
            throw RecentDeletionError.unknownKind
        }
        let now = clock()
        let parked = PendingChildDeletions.ids(in: defaults)

        // 2. 前置檢查：已經活著 → 只記決定；同名小孩 → 中止（P4）。
        if Self.isAlive(kind: kind, id: id, family: family, parked: parked) {
            deletionStore.decide(entityId: id.uuidString, kind: kind.rawValue, deletedAt: row.entry.deletedAt,
                                 decision: .restored, title: row.entry.title, code: code, now: now)
            return .alreadyAlive
        }
        if kind == .profile, let snap = file.payload.children.first(where: { $0.id == id }),
           (family.profiles ?? []).contains(where: { $0.role == .child && $0.id != id && $0.name == snap.name }) {
            throw RecentDeletionError.sameNameChild(snap.name)
        }
        // M15：指派的範本已經被刪（停用）→ 復原指派也會被 `reconcileAssignments` 立刻再停用、決定卻記成已復原。
        // 1.17.2（P3-6）：只有範本真的能在「最近刪除」復原時才要家長先復原它；其他情況給做得到的提示。
        if kind == .assignment,
           let blocker = Self.assignmentRestoreBlocker(ofAssignment: id, in: file.payload, family: family,
                                                       vault: vault, code: code, now: now) {
            throw blocker
        }
        // M15：範本切片帶著的指派（舊檔沒有 → 空）。
        let bundledAssignmentIds: [UUID] = kind == .template
            ? file.payload.children.flatMap { $0.assignments.compactMap(\.id) } : []

        // 3. 復原快照：updatedAt 晚於本機與紀錄已知的同 (id, kind) 標記中最新的一筆 ＋ 1 秒。
        //    範本帶著指派時，也要晚於那些指派的標記（整秒、標記贏平手）。
        let localTombstone = family.tombstones
            .filter { ($0.id == id && $0.kind == kind.rawValue)
                || ($0.kind == Tombstone.Kind.assignment.rawValue && bundledAssignmentIds.contains($0.id)) }
            .map(\.deletedAt).max() ?? .distantPast
        let latestTombstone = max(file.deletedAt, row.entry.deletedAt, localTombstone)
        let updatedAt = max(now, latestTombstone.addingTimeInterval(1))

        var seed: StarsValue?
        if kind == .profile {
            // 種子＝這台每一輪帶出去的暫存（＝記錄上的 B[X]）；不記事件。
            guard let stash = creatorStore.loadMirror(code: code)?.starsWritten[id] else {
                // 鏡像沒有他的暫存 ≠ 記錄上也沒有（B1，見檔頭）：這裡不准以 `restore:` 事件補差額
                // ——別台可能已發布他的暫存，事件下一輪會和它相加（F1 雙算）。先同步一輪：記錄上有
                // 暫存就會被 parked ∪ vault 續帶回鏡像；真的沒有（F24）則持續提示，絕不雙算。
                throw RecentDeletionError.needsSyncFirst
            }
            seed = stash.starsValue
        }
        let snapshot = VaultRestoreBuilder.restoreSnapshot(file.payload, kind: kind, entityId: id,
                                                           updatedAt: updatedAt, stars: seed)

        // 4. 交給合併引擎：規則 2 讓實體活、標記從 Family.tombstones 消失；apply 建回相依資料。
        do {
            try SnapshotMergeService.mergeRemoteChain([snapshot], into: family, context: context, pendingDefaults: defaults)
            if family.tombstones.contains(where: { $0.id == id && $0.kind == kind.rawValue }) {
                family.removeTombstone(id: id, kind: kind)
            }
            for assignmentId in bundledAssignmentIds
            where family.tombstones.contains(where: { $0.id == assignmentId && $0.kind == Tombstone.Kind.assignment.rawValue }) {
                family.removeTombstone(id: assignmentId, kind: .assignment)
            }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        // 5. 決定；vault 檔留到 30 天（重按是 no-op：實體活著）。
        deletionStore.decide(entityId: id.uuidString, kind: kind.rawValue, deletedAt: row.entry.deletedAt,
                             decision: .restored, title: row.entry.title ?? file.title, code: code, now: now)
        // M15：跟著回來的指派各自的那一列也記成已復原（鍵＝它們自己的 vault 檔，和摘要同一個整秒 deletedAt）。
        for assignmentId in bundledAssignmentIds {
            guard let entry = vault.latestEntry(kind: Tombstone.Kind.assignment.rawValue,
                                                entityId: assignmentId.uuidString, code: code) else { continue }
            deletionStore.decide(entityId: assignmentId.uuidString, kind: Tombstone.Kind.assignment.rawValue,
                                 deletedAt: entry.deletedAt, decision: .restored, code: code, now: now)
        }
        return .restored
    }

    /// 1.17.2（P3-6）：復原指派之前看它的範本，回 nil＝放行。以前只要範本不是啟用中就一律叫家長「先復原這個任務」，
    /// 但範本只是被停用（沒有刪除標記）、或範本的 vault 已經過期時，那個任務在「最近刪除」根本復原不了。
    ///
    /// | 範本 | 結果 |
    /// |---|---|
    /// | 啟用中，或指派沒有範本 id（v3） | 放行 |
    /// | 有刪除標記，而且這台的 vault 還有它（沒過期） | `.templateDeletedFirst`：先復原範本，同一輪被刪的指派會一起回來 |
    /// | 在這台但停用（沒有標記、或範本的 vault 已過期／在別台） | `.templateArchivedFirst`：到「已封存的任務與獎勵」重新上架 |
    /// | 不在這台，vault 也沒有 | `.templateMissing`：先同步；指派的切片不帶範本，合併找不到會整筆跳過 |
    ///
    /// 範本停用時不能直接放行：`reconcileAssignments` 會立刻把復原的指派再停用，決定卻記成已復原（M15 原本的問題）。
    static func assignmentRestoreBlocker(ofAssignment id: UUID, in payload: FamilySnapshotData, family: Family,
                                         vault: DeletionVault, code: String, now: Date) -> RecentDeletionError? {
        guard let snap = payload.children.lazy.compactMap({ $0.assignments.first { $0.id == id } }).first,
              let templateId = snap.templateId else { return nil }
        let template = (family.taskTemplates ?? []).first { $0.id == templateId }
        if let template, template.isActive { return nil }
        let title = template?.title ?? snap.templateTitle
        let tombstoned = family.tombstones.contains {
            $0.id == templateId && $0.kind == Tombstone.Kind.template.rawValue
        }
        let restorableHere = vault.latestEntry(kind: Tombstone.Kind.template.rawValue,
                                               entityId: templateId.uuidString, code: code)
            .map { !$0.isExpired(at: now) && vault.load(fileName: $0.fileName, code: code) != nil } ?? false
        if tombstoned && restorableHere { return .templateDeletedFirst(title) }
        return template == nil ? .templateMissing(title) : .templateArchivedFirst(title)
    }

    /// 實體是否已經活著（活著就不必重建，只記決定）。
    static func isAlive(kind: Tombstone.Kind, id: UUID, family: Family, parked: Set<UUID>) -> Bool {
        let children = (family.profiles ?? []).filter { $0.role == .child }
        switch kind {
        case .template:
            return (family.taskTemplates ?? []).contains { $0.id == id && $0.isActive }
        case .reward:
            return (family.rewards ?? []).contains { $0.id == id && $0.isActive }
        case .level:
            return (family.levelDefinitions ?? []).contains { $0.id == id }
        case .penalty:
            return children.contains { ($0.penaltyRecords ?? []).contains { $0.id == id } }
        case .assignment:
            return children.contains { ($0.assignments ?? []).contains { $0.id == id && $0.isActive } }
        case .growth:
            return children.contains { ($0.growthRecords ?? []).contains { $0.id == id } }
        case .profile:
            return children.contains { $0.id == id } && !parked.contains(id)
        }
    }

    // MARK: 撤銷（§5.4、設計 §6.5）

    /// 需要家長 PIN。回傳 false ＝ 這個小孩不在本機延遲清單。
    @discardableResult
    func revoke(_ row: RecentDeletionRow, family: Family, context: ModelContext,
                proof: ParentPINProof) throws -> Bool {
        _ = proof
        #if DEBUG
        if isDemo { return true }
        #endif
        guard case .held(let held) = row.state else { throw RecentDeletionError.notHeld }
        return try HeldChildDeletionDecision.revoke(childId: held.childId, family: family, context: context,
                                                   deletionStore: deletionStore, defaults: defaults, now: clock())
    }

    // MARK: 橫幅

    func dismissBanner(_ banner: DeletionBanner) {
        #if DEBUG
        if isDemo { return }
        #endif
        deletionStore.markBannerSeen(banner.keys, code: code)
    }

    #if DEBUG
    /// 截圖掛鉤用：六種狀態各一列，不碰檔案。
    static func demo(code: String, device: String, now: Date = .now) -> RecentDeletionsModel {
        let model = RecentDeletionsModel(code: code, device: device)
        model.isDemo = true
        let mom = String(localized: "媽媽的 iPhone")
        let me = DeletionVault.ref(device: device, fileName: "demo.json")
        let other = DeletionVault.ref(device: "Austin-iPad", fileName: "demo.json")
        func entry(_ kind: Tombstone.Kind, _ title: String, hoursAgo: Double, vaultRef: String? = nil,
                   decision: DeletionDecision? = nil) -> DeletionLogEntry {
            DeletionLogEntry(kind: kind.rawValue, entityId: UUID().uuidString,
                             deletedAt: now.addingTimeInterval(-hoursAgo * 3_600), title: title,
                             byMemberId: "_member_demo", byLabel: mom,
                             publishedAt: now.addingTimeInterval(-hoursAgo * 3_600 + 60),
                             vaultRef: vaultRef, decision: decision?.rawValue)
        }
        let heldChild = entry(.profile, DataSeeder.demoYoungerChildName, hoursAgo: 6, vaultRef: me)
        let held = HeldTombstone(childId: UUID(uuidString: heldChild.entityId)!, tombstoneAt: heldChild.deletedAt,
                                 heldUntil: heldChild.deletedAt.addingTimeInterval(24 * 3_600),
                                 byMemberId: "_member_demo", byLabel: mom)
        model.rows = [
            RecentDeletionRow(entry: entry(.template, String(localized: "刷牙"), hoursAgo: 2, vaultRef: me), state: .restorable),
            RecentDeletionRow(entry: heldChild, state: .held(held)),
            RecentDeletionRow(entry: entry(.profile, DataSeeder.demoElderChildName, hoursAgo: 30, vaultRef: me), state: .awaiting),
            RecentDeletionRow(entry: entry(.growth, "\(DataSeeder.demoElderChildName)｜2026-09-20", hoursAgo: 50, vaultRef: me), state: .restorable),
            RecentDeletionRow(entry: entry(.penalty, String(localized: "晚睡"), hoursAgo: 80, vaultRef: other), state: .onAnotherDevice(name: nil)),
            RecentDeletionRow(entry: entry(.reward, String(localized: "看卡通"), hoursAgo: 120, vaultRef: me, decision: .restored),
                              state: .decided(.restored, now.addingTimeInterval(-100 * 3_600))),
        ]
        return model
    }
    #endif
}
