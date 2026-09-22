import Foundation
import SwiftData

// MARK: - 「最近刪除」：列狀態、復原、撤銷、橫幅（SYNC_1.17_SPEC.md §5.3、§5.4；SYNC_PR6B_DESIGN.md §7、§8）
//
// 建立者裝置上「成員發起的刪除」的事後保險（Austin 決定 2：刪除不擋，這是事後保險）。
// 資料來源：`extDeletionLogJSON`（記錄上的摘要）∪ 本機 journal（還沒發布的）∪ 本機 vault（完整資料）。
//
//   列的狀態（依序判定）
//     held          延遲發布中（剩 N 小時）                        ［撤銷］（PIN）
//     awaiting      這台 PendingChildDeletions 有他                 「等你決定」→ 總覽卡片
//     decided       decision ∈ kept/restored/revoked/deleted        反灰＋決定文字
//     unavailable   vault 不在這台（vaultRef 的 device ≠ 這台）     反灰＋「完整資料存在『<device>』」
//     expired       超過 30 天（檔案已修剪）                        反灰＋「已超過 30 天」
//     restorable    vault 在這台、未過期、還沒決定                  ［復原］（PIN）
//
// 復原（§7）的鐵則：**星星不直接寫值**。小孩的星星三欄以「這台鏡像裡的暫存」（＝記錄上的 B[X]，
// 設計 §5.5）當種子交給 `SnapshotMergeService.mergeRemoteChain`；沒有種子（F24 雙重事故）才以
// `restore:<childId>:<vaultRef>` 事件把差額記進 outbox（走 `StarEventRecorder`，`vaultRef` 穩定 ⇒ 冪等）。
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
    case awaiting
    case restorable
    case decided(DeletionDecision, Date)
    /// `device` ＝ vault 所在的那台（`vaultRef` 的前半）；nil ＝ 這筆沒有 vault（寫檔失敗）或這台的檔已不在。
    case unavailable(device: String?)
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

    /// 反灰的列（不能按）。
    var isDimmed: Bool {
        switch state {
        case .held, .awaiting, .restorable: return false
        case .decided, .unavailable, .expired: return true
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

        init(published: [DeletionLogEntry] = [], journal: [DeletionLogEntry] = [], held: [HeldTombstone] = [],
             decisions: [DecidedDeletion] = [], vaultEntries: [DeletionVault.Entry] = [], vaultOnly: [VaultFile] = [],
             parked: Set<UUID> = [], device: String, now: Date) {
            self.published = published
            self.journal = journal
            self.held = held
            self.decisions = decisions
            self.vaultEntries = vaultEntries
            self.vaultOnly = vaultOnly
            self.parked = parked
            self.device = device
            self.now = now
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
                                           vaultRef: DeletionVault.ref(device: file.device, fileName: file.fileName))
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

    static func state(of entry: DeletionLogEntry, input: Input,
                      localFiles: Set<String>, cutoff: Date) -> RecentDeletionState {
        let key = entry.key
        let second = SnapshotMergeService.wholeSeconds(entry.deletedAt)
        if entry.kind == Tombstone.Kind.profile.rawValue, let id = UUID(uuidString: entry.entityId) {
            if let held = input.held.first(where: {
                $0.childId == id
                    && second <= SnapshotMergeService.wholeSeconds($0.tombstoneAt) + KnownDeletions.decisionTolerance
            }) {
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
            return .unavailable(device: nil)
        }
        guard parsed.device == input.device else { return .unavailable(device: parsed.device) }
        guard localFiles.contains(parsed.fileName) else { return .unavailable(device: nil) }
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
            return VaultPayloadBuilder.shell(payload, taskTemplates: payload.taskTemplates.map {
                $0.id == id ? restamped($0, updatedAt) : $0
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
                    // 種子（暫存）當星星；沒有種子 → 0／0／distantPast，差額另外走 `restore:` 事件。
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

    /// 沒有種子時 `restore:` 事件的差額（設計 §7）：偵測那一輪的 canonical 值；拿不到（從沒進過 canonical）
    /// 就退回 vault 的本機值 − 這台 outbox 裡指到他、還沒進 A 的事件總和（否則那批事件之後套用會算兩次）。
    static func restoreDelta(file: VaultFile, childId: UUID,
                             outbox: [StoredStarEvent], applied: AppliedStarEventSet?) -> (cur: Int, tot: Int) {
        if let canonical = file.canonicalStars {
            return (canonical.currentStars, canonical.totalStarsEarned)
        }
        guard let child = file.payload.children.first(where: { $0.id == childId }) else { return (0, 0) }
        var cur = child.currentStars
        var tot = child.totalStarsEarned
        for stored in outbox where stored.event.child == childId && stored.event.kind == .general {
            if let applied, applied.contains(stored.event.id) { continue }
            cur -= stored.event.dCur
            tot -= stored.event.dTot
        }
        return (cur, tot)
    }
}

// MARK: - 模型

enum RecentDeletionError: LocalizedError, Equatable {
    /// 這一列不是可復原的狀態（反灰、延遲中、等你決定、已決定）。
    case notRestorable
    /// vault 不在這台／已過期。
    case vaultUnavailable(device: String?)
    /// 已有另一位同名的小孩（P4：`apply` 的同名回退會認領他）。
    case sameNameChild(String)
    /// 沒有種子、記錄器還沒啟用：要先完成一次同步才有 epoch 可記事件。
    case needsSyncFirst
    /// `restore:` 事件寫不進 outbox（和變動點同一條規則：整個復原不做）。
    case eventWriteFailed
    case unknownKind
    /// 這個小孩不在延遲清單（已到期、已撤銷、或這台不是建立者路線）。
    case notHeld

    var errorDescription: String? {
        switch self {
        case .notRestorable:
            return String(localized: "這一筆現在不能復原。")
        case .vaultUnavailable(let device):
            if let device {
                return String(localized: "完整資料存在「\(device)」，請在那台裝置復原。")
            }
            return String(localized: "完整資料已不在這台裝置，無法復原。")
        case .sameNameChild(let name):
            return String(localized: "已有另一位叫「\(name)」的小孩，請先改名再復原。")
        case .needsSyncFirst:
            return String(localized: "請先完成一次同步再復原。")
        case .eventWriteFailed:
            return String(localized: "星星紀錄寫入失敗，這次沒有復原。請再試一次。")
        case .unknownKind:
            return String(localized: "這一筆的資料格式無法辨識。")
        case .notHeld:
            return String(localized: "這一筆已不在延遲發布中。")
        }
    }
}

enum RestoreOutcome: Sendable, Equatable {
    case restored
    /// 實體本來就活著（例如按過［保留］）：只記決定。
    case alreadyAlive
}

/// 「最近刪除」的模型：列狀態、復原、撤銷。`@MainActor`（動 SwiftData 與 `StarEventRecorder.shared`）。
@MainActor
@Observable
final class RecentDeletionsModel {

    let code: String
    @ObservationIgnored private let deletionStore: CreatorDeletionStore
    @ObservationIgnored private let vault: DeletionVault
    @ObservationIgnored private let creatorStore: CreatorSyncStore
    @ObservationIgnored private let outbox: StarEventOutbox
    @ObservationIgnored private let device: String
    @ObservationIgnored private let defaults: UserDefaults
    /// 測試可撥的時鐘。
    @ObservationIgnored var clock: () -> Date = { Date() }

    private(set) var rows: [RecentDeletionRow] = []
    #if DEBUG
    /// 截圖掛鉤：列是假的，動作不做事、不碰檔案。
    private(set) var isDemo = false
    #endif

    /// vault、鏡像、outbox 都跟著 `deletionStore.directory` 走（和 `CloudKitSyncService` 同一條推導規則）。
    init(code: String,
         deletionStore: CreatorDeletionStore = .default(),
         creatorStore: CreatorSyncStore? = nil,
         outbox: StarEventOutbox? = nil,
         device: String,
         defaults: UserDefaults = .standard) {
        self.code = code
        self.deletionStore = deletionStore
        self.vault = DeletionVault.sibling(of: deletionStore.directory)
        self.creatorStore = creatorStore ?? CreatorSyncStore(directory: deletionStore.directory)
        self.outbox = outbox ?? StarEventOutbox(directory: deletionStore.directory)
        self.device = device
        self.defaults = defaults
    }

    /// 這台是不是建立者路線（檔案只在建立者路線跑過才會存在）。
    var isAvailable: Bool { deletionStore.exists(code: code) }

    /// 重算列。`published`＝最近一次成功讀到／寫出去的 `extDeletionLogJSON`（`CloudKitSyncService.creatorDeletionLog`）。
    /// 開啟時順便修剪 vault（設計 §5.1：回合開頭與「最近刪除」開啟時各跑一次）。
    func reload(published: [DeletionLogEntry]) {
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
            now: now))
    }

    // MARK: 復原（設計 §7）

    /// 需要家長 PIN。星星只走種子（暫存）或 `restore:` 事件，不直接寫值。
    @discardableResult
    func restore(_ row: RecentDeletionRow, family: Family, context: ModelContext,
                 proof: ParentPINProof) throws -> RestoreOutcome {
        _ = proof
        #if DEBUG
        if isDemo { return .restored }
        #endif
        guard row.isRestorable else {
            if case .unavailable(let device) = row.state { throw RecentDeletionError.vaultUnavailable(device: device) }
            throw RecentDeletionError.notRestorable
        }
        guard let ref = row.entry.vaultRef, let file = vault.load(ref: ref, code: code, device: device) else {
            throw RecentDeletionError.vaultUnavailable(device: row.entry.vaultRef.flatMap { DeletionVault.parse(ref: $0)?.device })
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

        // 3. 復原快照：updatedAt 晚於本機與紀錄已知的同 (id, kind) 標記中最新的一筆 ＋ 1 秒。
        let localTombstone = family.tombstones
            .filter { $0.id == id && $0.kind == kind.rawValue }
            .map(\.deletedAt).max() ?? .distantPast
        let latestTombstone = max(file.deletedAt, row.entry.deletedAt, localTombstone)
        let updatedAt = max(now, latestTombstone.addingTimeInterval(1))

        var seed: StarsValue?
        var delta: (cur: Int, tot: Int)?
        if kind == .profile {
            let mirror = creatorStore.loadMirror(code: code)
            if let stash = mirror?.starsWritten[id] {
                // 種子＝這台每一輪帶出去的暫存（＝記錄上的 B[X]）；不記事件。
                seed = stash.starsValue
            } else {
                let diff = VaultRestoreBuilder.restoreDelta(file: file, childId: id,
                                                            outbox: outbox.allEvents(code: code), applied: mirror?.applied)
                if diff.cur != 0 || diff.tot != 0 { delta = diff }
            }
        }
        let snapshot = VaultRestoreBuilder.restoreSnapshot(file.payload, kind: kind, entityId: id,
                                                           updatedAt: updatedAt, stars: seed)

        // 沒有種子 → 差額以 `restore:` 事件記進 outbox（兩階段：先寫事件、存檔成功才 commit）。
        let recorder = StarEventRecorder.shared
        if let delta {
            let outcome = recorder.record { session in
                StarEvent.general(src: StarEventSource.vaultRestore(childId: id, vaultRef: ref), child: id,
                                  dCur: delta.cur, dTot: delta.tot, ep: session.epoch, by: session.by, at: now, now: now)
            }
            switch outcome {
            case .failed:
                recorder.discard()
                throw RecentDeletionError.eventWriteFailed
            case .notRecording:
                throw RecentDeletionError.needsSyncFirst
            case .recorded:
                break
            }
        }

        // 4. 交給合併引擎：規則 2 讓實體活、標記從 Family.tombstones 消失；apply 建回相依資料。
        do {
            try SnapshotMergeService.mergeRemoteChain([snapshot], into: family, context: context, pendingDefaults: defaults)
            if family.tombstones.contains(where: { $0.id == id && $0.kind == kind.rawValue }) {
                family.removeTombstone(id: id, kind: kind)
            }
            try context.save()
        } catch {
            context.rollback()
            recorder.discard()
            throw error
        }
        recorder.commit()

        // 5. 決定；vault 檔留到 30 天（重按是 no-op：實體活著）。
        deletionStore.decide(entityId: id.uuidString, kind: kind.rawValue, deletedAt: row.entry.deletedAt,
                             decision: .restored, title: row.entry.title ?? file.title, code: code, now: now)
        return .restored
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
            RecentDeletionRow(entry: entry(.penalty, String(localized: "晚睡"), hoursAgo: 80, vaultRef: other), state: .unavailable(device: "Austin-iPad")),
            RecentDeletionRow(entry: entry(.reward, String(localized: "看卡通"), hoursAgo: 120, vaultRef: me, decision: .restored),
                              state: .decided(.restored, now.addingTimeInterval(-100 * 3_600))),
        ]
        return model
    }
    #endif
}
