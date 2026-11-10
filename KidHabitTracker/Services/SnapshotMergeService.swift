import Foundation
import SwiftData

// MARK: - Merge resolution (pure output of the merge engine)

/// The complete decision set produced by `SnapshotMergeService.merge`.
/// `merged` is the arbitrated target state — what the local store should
/// converge to AND what gets uploaded. The id sets tell `apply` which
/// *local* entities lost to a tombstone and must be retired/deleted.
struct MergeResolution {
    /// Arbitrated snapshot: upload this after applying.
    var merged: FamilySnapshotData
    /// True when local holds anything the remote snapshot lacks (an entity
    /// or a tombstone the other side hasn't seen) — the caller should push
    /// the merged result back up so the other device can converge.
    var hasLocalOnlyContent: Bool
    /// Local templates that lost to a tombstone → set isActive = false.
    var deactivateTemplateIds: Set<UUID>
    /// Local rewards that lost to a tombstone → set isActive = false.
    var deactivateRewardIds: Set<UUID>
    /// Local assignments that lost to a tombstone → set isActive = false.
    var deactivateAssignmentIds: Set<UUID>
    /// Local child profiles that lost to a tombstone. WP2: never hard-deleted
    /// by the merge — `mergeRemote` parks them in `PendingChildDeletions`
    /// (hidden, not exported) until a parent on this device confirms, because
    /// the cascade also takes this device's diaries, which no snapshot carries.
    var deleteProfileIds: Set<UUID>
    /// Local level definitions that lost to a tombstone → hard delete.
    var deleteLevelIds: Set<UUID>
    /// Local growth records that lost to a tombstone → hard delete.
    var deleteGrowthRecordIds: Set<UUID>
    /// Local penalty records that lost to a tombstone → hard delete (1.9 撤銷).
    var deletePenaltyIds: Set<UUID>
    /// 1.17 第 5b 個 PR：只有 `.canonicalWins` 會填——兌換沒有 `Tombstone.Kind`，
    /// 所以 `.standard` 的仲裁永遠算不出兌換的輸家，這個集合在標準模式恆為空。
    /// 有預設值，既有的 memberwise init 呼叫點（包含測試）一行都不用改。
    var deleteRedemptionIds: Set<UUID> = []
}

// MARK: - Merge mode

/// 1.17 §6.2 第 3 步用的合併模式。
enum SnapshotMergeMode: Sendable, Equatable {
    /// 1.16 起的雙向仲裁（預設）——所有既有呼叫點走這一條。
    case standard
    /// 「canonical 全勝」：本機向建立者的快照投降。**只給 §6.2 第 3 步用**
    /// （成員裝置第一次啟用雙向時捨棄單向期間的舊修改）。
    case canonicalWins
}

// MARK: - SnapshotMergeService

/// The v4 sync engine: arbitrates two family snapshots field-by-field and
/// converges the local SwiftData store onto the result.
///
/// Design constraints (hard requirements — see impl spec S1.2):
/// * `merge(local:remote:)` is a **pure function** over DTOs: no
///   CKContainer, no ModelContext, no UI. Unit tests construct two
///   `FamilySnapshotData` values and assert on the returned resolution.
/// * `apply` is the only part that touches SwiftData, and it executes the
///   already-made decisions — it does not re-arbitrate.
///
/// Merge rules:
/// 1. Entities align by id (fallback: title/name/order for pre-v4 snaps that
///    lack ids); when both sides have one, the newer `updatedAt` wins
///    (nil counts as .distantPast; ties keep local). One-sided entities are
///    kept — unless a tombstone kills them.
/// 2. Tombstones: an entity matching a tombstone with
///    `deletedAt >= entity.updatedAt` (both truncated to whole seconds —
///    the wire format drops sub-seconds, WP2 / audit snapshot A15) is
///    deleted/retired. An entity edited in a *later second* than the
///    tombstone survives ("deleted then re-created") and the tombstone is
///    dropped. Both sides' tombstone lists are unioned. A child profile is
///    judged on its whole activity clock (`childActivityClock`: profile,
///    stars, streak, growth, agreements, redemptions, submitted/reviewed
///    task times, plus the caller's local-only diary times); a child revived
///    that way carries the activity time as its updatedAt so every device
///    agrees. Sentenced profiles are NOT hard-deleted by `apply`:
///    `mergeRemote` parks them in `PendingChildDeletions` until a parent on
///    this device confirms (WP2 / audit snapshot A3).
/// 3. Task instances merge by `TaskStatus.mergeRank` (deeper progress wins;
///    equal rank → newer updatedAt), except a `submitted` copy against a
///    `rejected`/`expired` verdict on that same submission: the verdict
///    wins unless the submitted copy is a later re-submission
///    (`instanceWinner`, WP2 / audit snapshot A7). Local instances are
///    NEVER deleted — history is sacred. Same-assignment same-day
///    duplicates across devices converge via
///    TaskSchedulerService.generateTodaysTasks de-dup.
/// 4. Redemptions: a decided one (decidedAt != nil) beats an undecided one;
///    both decided → newer updatedAt wins.
/// 5. Child stars: the stars group (currentStars + totalStarsEarned)
///    arbitrates on its own clock, starsUpdatedAt (bumped only by real star
///    mutations — nil falls back to that side's profile updatedAt, then
///    .distantPast; ties keep local); the winner takes the whole group.
///    There is deliberately NO max() guard on totalStarsEarned: with a
///    precise stars clock it could only undo legitimate deductions (e.g.
///    revoking today's daily bonus). Profile fields (name/avatar/birthday/
///    gender) keep arbitrating on profile updatedAt, so an avatar change
///    can no longer clobber a fresh star award (B1/B2). Streak fields
///    arbitrate on their own streakUpdatedAt, with longestStreak
///    max-protected.
/// 6. `hasLocalOnlyContent` reports whether local holds anything remote
///    lacks, so callers can push the merge result back up.
struct SnapshotMergeService {

    private static let distantPast = Date.distantPast

    // MARK: Pure merge

    /// - Parameter localActivity: per-child activity the snapshot cannot
    ///   carry (latest diary time on this device — diaries never enter the
    ///   family snapshot). Only the profile-tombstone decision reads it.
    /// - Parameter mode: `.standard` 是 1.16 起的雙向仲裁（預設，所有既有呼叫點）；
    ///   `.canonicalWins` 是 §6.2 第 3 步專用的單向對齊，見 `canonicalWinsMerge`。
    static func merge(
        local: FamilySnapshotData,
        remote: FamilySnapshotData,
        localActivity: [UUID: Date] = [:],
        mode: SnapshotMergeMode = .standard
    ) -> MergeResolution {
        switch mode {
        case .standard:
            return standardMerge(local: local, remote: remote, localActivity: localActivity)
        case .canonicalWins:
            return canonicalWinsMerge(local: local, canonical: remote)
        }
    }

    /// 1.16 起的雙向仲裁本體（1.17 第 5b 個 PR 只把函式改名，內容一字未改）。
    private static func standardMerge(
        local: FamilySnapshotData,
        remote: FamilySnapshotData,
        localActivity: [UUID: Date] = [:]
    ) -> MergeResolution {
        // -- Tombstones: union first; resurrections subtract later. --------
        let unionTombstones = Tombstone.normalized(
            (local.tombstones ?? []).map { Tombstone(id: $0.id, kind: $0.kind, deletedAt: $0.deletedAt) }
            + (remote.tombstones ?? []).map { Tombstone(id: $0.id, kind: $0.kind, deletedAt: $0.deletedAt) }
        )
        var tombstonesByKey: [String: Tombstone] = [:]
        for t in unionTombstones { tombstonesByKey["\(t.id.uuidString)|\(t.kind)"] = t }
        var resurrectedKeys: Set<String> = []

        var hasLocalOnly = false
        // Local tombstones the remote hasn't seen are content too — the
        // other device needs them to perform the delete.
        let remoteTombstoneKeys = Set((remote.tombstones ?? []).map { "\($0.id.uuidString)|\($0.kind)" })
        if (local.tombstones ?? []).contains(where: { !remoteTombstoneKeys.contains("\($0.id.uuidString)|\($0.kind)") }) {
            hasLocalOnly = true
        }

        /// Returns nil when the entity survives; the matching tombstone when
        /// it must die. Survivors edited after the tombstone resurrect and
        /// erase it (rule 2). Compared in whole seconds with the tombstone
        /// winning ties: the snapshot coder truncates to seconds, so a
        /// "retire + tombstone" written in the same instant would otherwise
        /// read as "edited after the delete" on the next pass (audit
        /// snapshot A15).
        func killingTombstone(id: UUID?, kind: Tombstone.Kind, updatedAt: Date?) -> Tombstone? {
            guard let id else { return nil }
            let key = "\(id.uuidString)|\(kind.rawValue)"
            guard let tomb = tombstonesByKey[key] else { return nil }
            if Self.wholeSeconds(tomb.deletedAt) >= Self.wholeSeconds(updatedAt ?? distantPast) {
                return tomb
            }
            // Entity is newer than its tombstone — revived; drop the marker.
            resurrectedKeys.insert(key)
            return nil
        }

        /// WP2（稽核 snapshot A3／destructive A5）：小孩 profile 對上刪除標記時，看整個
        /// 活動時鐘（`childActivityClock`），不只 profile.updatedAt——只寫日記、量身高、
        /// 交任務的小孩 updatedAt 不會動。因活動而復活時把活動時間帶進 updatedAt：
        /// 其他裝置看不到這台的日記，要靠這個時鐘才會一起復活、丟掉標記（否則兩邊
        /// 一邊復活、一邊刪，永遠收斂不了）。
        func profileVerdict(
            id: UUID?, child: FamilySnapshotData.ChildSnap, activity: Date
        ) -> ProfileVerdict {
            guard let id else { return .lives(child) }
            let ownClock = child.updatedAt ?? distantPast
            let clock = max(ownClock, activity)
            if killingTombstone(id: id, kind: .profile, updatedAt: clock) != nil { return .dies }
            let key = "\(id.uuidString)|\(Tombstone.Kind.profile.rawValue)"
            if resurrectedKeys.contains(key), clock > ownClock {
                return .lives(withUpdatedAt(child, clock))
            }
            return .lives(child)
        }

        var deactivateTemplateIds: Set<UUID> = []
        var deactivateRewardIds: Set<UUID> = []
        var deactivateAssignmentIds: Set<UUID> = []
        var deleteProfileIds: Set<UUID> = []
        var deleteLevelIds: Set<UUID> = []
        var deleteGrowthRecordIds: Set<UUID> = []
        var deletePenaltyIds: Set<UUID> = []

        // -- Levels ---------------------------------------------------------
        // v3 snapshots have no level ids; fall back to `order` so two devices
        // that each seeded the default ladder don't end up with 10 tiers.
        var mergedLevels: [FamilySnapshotData.LevelSnap] = []
        do {
            let pairing = pairEntities(
                local: local.levelDefinitions, remote: remote.levelDefinitions,
                idOf: { $0.id },
                builtinKeyOf: { $0.builtinKey },
                fallbackKeyOf: { "order:\($0.order)" }
            )
            for (l, r) in pairing.both {
                let winner = (r.updatedAt ?? distantPast) > (l.updatedAt ?? distantPast) ? r : l
                let canonicalId = r.id ?? l.id ?? UUID()
                let snap = FamilySnapshotData.LevelSnap(
                    id: canonicalId, order: winner.order, name: winner.name,
                    requiredStars: winner.requiredStars, iconName: winner.iconName,
                    updatedAt: winner.updatedAt,
                    // builtinKey is identity metadata, not user state: adopt
                    // any non-nil side (remote preferred) instead of LWW, so
                    // a pre-1.10 device's key-less copy can't strip the key.
                    builtinKey: r.builtinKey ?? l.builtinKey
                )
                if killingTombstone(id: canonicalId, kind: .level, updatedAt: winner.updatedAt) != nil {
                    if let localId = l.id { deleteLevelIds.insert(localId) }
                } else {
                    mergedLevels.append(snap)
                }
            }
            for r in pairing.remoteOnly {
                if killingTombstone(id: r.id, kind: .level, updatedAt: r.updatedAt) != nil { continue }
                mergedLevels.append(r)
            }
            for l in pairing.localOnly {
                if killingTombstone(id: l.id, kind: .level, updatedAt: l.updatedAt) != nil {
                    if let localId = l.id { deleteLevelIds.insert(localId) }
                    continue
                }
                mergedLevels.append(l)
                hasLocalOnly = true
            }
            mergedLevels.sort { $0.order < $1.order }
        }

        // -- Templates -------------------------------------------------------
        // Alignment beyond ids: builtinKey pairs two seeds of the same
        // built-in across languages (1.10 — titles diverge once seeding is
        // localized); the title fallback still covers (a) pre-v3 snaps
        // without ids and (b) pre-1.10 seeds without keys (join-merge would
        // otherwise duplicate 刷牙 etc). Canonical id prefers the remote
        // side so every device converges on the cloud's identity.
        var templateIdRemap: [UUID: UUID] = [:]   // local id → canonical id
        var mergedTemplates: [FamilySnapshotData.TemplateSnap] = []
        do {
            let pairing = pairEntities(
                local: local.taskTemplates, remote: remote.taskTemplates,
                idOf: { $0.id },
                builtinKeyOf: { $0.builtinKey },
                fallbackKeyOf: { $0.title }
            )
            for (l, r) in pairing.both {
                let winner = (r.updatedAt ?? distantPast) > (l.updatedAt ?? distantPast) ? r : l
                var canonicalId = r.id ?? l.id ?? UUID()
                // 1.17.5 整理卡審查補修 P1：墓碑只殺它自己的 id——遠端那列用它自己的時間判（不是勝者的時間）被判死、
                // 而本機這列 id 不同且沒被判死（按標題／builtinKey 配到的另一個活著的列）時，改用本機 id、不 remap、
                // 不停用。不符合時維持原本用 `winner.updatedAt` 判 canonical 的邏輯。
                let remoteKilled = r.id.map { killingTombstone(id: $0, kind: .template, updatedAt: r.updatedAt) != nil } ?? false
                if remoteKilled, let localId = l.id, localId != r.id,
                   killingTombstone(id: localId, kind: .template, updatedAt: l.updatedAt) == nil {
                    canonicalId = localId
                }
                if let localId = l.id, localId != canonicalId { templateIdRemap[localId] = canonicalId }
                let snap = FamilySnapshotData.TemplateSnap(
                    id: canonicalId, title: winner.title, taskDescription: winner.taskDescription,
                    iconName: winner.iconName, category: winner.category,
                    difficulty: winner.difficulty, pointValue: winner.pointValue,
                    requiresProof: winner.requiresProof, sortOrder: winner.sortOrder,
                    updatedAt: winner.updatedAt,
                    // Non-nil wins (see LevelSnap note) — never LWW'd away.
                    builtinKey: r.builtinKey ?? l.builtinKey
                )
                if killingTombstone(id: canonicalId, kind: .template, updatedAt: winner.updatedAt) != nil {
                    if let localId = l.id { deactivateTemplateIds.insert(localId) }
                } else {
                    mergedTemplates.append(snap)
                }
            }
            for r in pairing.remoteOnly {
                if killingTombstone(id: r.id, kind: .template, updatedAt: r.updatedAt) != nil { continue }
                mergedTemplates.append(r)
            }
            for l in pairing.localOnly {
                if killingTombstone(id: l.id, kind: .template, updatedAt: l.updatedAt) != nil {
                    if let localId = l.id { deactivateTemplateIds.insert(localId) }
                    continue
                }
                mergedTemplates.append(l)
                hasLocalOnly = true
            }
        }

        // -- Rewards ----------------------------------------------------------
        var rewardIdRemap: [UUID: UUID] = [:]
        var mergedRewards: [FamilySnapshotData.RewardSnap] = []
        do {
            let pairing = pairEntities(
                local: local.rewards, remote: remote.rewards,
                idOf: { $0.id },
                builtinKeyOf: { $0.builtinKey },
                fallbackKeyOf: { $0.title }
            )
            for (l, r) in pairing.both {
                let winner = (r.updatedAt ?? distantPast) > (l.updatedAt ?? distantPast) ? r : l
                var canonicalId = r.id ?? l.id ?? UUID()
                // 1.17.5 整理卡審查補修 P1：墓碑只殺它自己的 id——遠端那列用它自己的時間判（不是勝者的時間）被判死、
                // 而本機這列 id 不同且沒被判死（按標題／builtinKey 配到的另一個活著的列）時，改用本機 id、不 remap、
                // 不停用。不符合時維持原本用 `winner.updatedAt` 判 canonical 的邏輯。
                let remoteKilled = r.id.map { killingTombstone(id: $0, kind: .reward, updatedAt: r.updatedAt) != nil } ?? false
                if remoteKilled, let localId = l.id, localId != r.id,
                   killingTombstone(id: localId, kind: .reward, updatedAt: l.updatedAt) == nil {
                    canonicalId = localId
                }
                if let localId = l.id, localId != canonicalId { rewardIdRemap[localId] = canonicalId }
                let snap = FamilySnapshotData.RewardSnap(
                    id: canonicalId, title: winner.title, iconName: winner.iconName,
                    cost: winner.cost, tier: winner.tier,
                    rewardDescription: winner.rewardDescription, sortOrder: winner.sortOrder,
                    updatedAt: winner.updatedAt,
                    // Non-nil wins (see LevelSnap note) — never LWW'd away.
                    builtinKey: r.builtinKey ?? l.builtinKey
                )
                if killingTombstone(id: canonicalId, kind: .reward, updatedAt: winner.updatedAt) != nil {
                    if let localId = l.id { deactivateRewardIds.insert(localId) }
                } else {
                    mergedRewards.append(snap)
                }
            }
            for r in pairing.remoteOnly {
                if killingTombstone(id: r.id, kind: .reward, updatedAt: r.updatedAt) != nil { continue }
                mergedRewards.append(r)
            }
            for l in pairing.localOnly {
                if killingTombstone(id: l.id, kind: .reward, updatedAt: l.updatedAt) != nil {
                    if let localId = l.id { deactivateRewardIds.insert(localId) }
                    continue
                }
                mergedRewards.append(l)
                hasLocalOnly = true
            }
        }

        // -- Children (profiles + streak + nested assignments) ----------------
        var childIdRemap: [UUID: UUID] = [:]
        var assignmentIdRemap: [UUID: UUID] = [:]
        var mergedChildren: [FamilySnapshotData.ChildSnap] = []
        do {
            // 1.17.4 D0：配對前兩邊各收成每個 id 一筆（同 id 第二筆不能再以 remoteOnly／localOnly 進 merged）。
            let localChildren = ChildSnapCollapse.collapse(local.children)
            let remoteChildren = ChildSnapCollapse.collapse(remote.children)
            // 1.17.6 A-P1-1：按名字配對（第 3 關）之前，每一列先用**它自己的 id** 與**它自己那一側的活動時鐘**
            // （和 localOnly／remoteOnly 分支同一個算法；本機側含 `localActivity`）判斷是否被 `.profile` 墓碑判死。
            // 被判死的列不得進名字配對——否則「刪掉 X、再建同名 Y」同一輪到達時 X 會配成 Y，墓碑 X 不再被檢查，
            // X 的指派／成長紀錄／星星嫁接到 Y。它留在 localOnly／remoteOnly，交給既有的 `profileVerdict`
            // （本機列進 `deleteProfileIds`、遠端列略過）。id 配對（第 1 關）不變。
            // **純判斷**：條件同 `killingTombstone`（整秒比較、平手墓碑贏），但不寫 `resurrectedKeys`。
            func diesByOwnProfileTombstone(_ child: FamilySnapshotData.ChildSnap,
                                           in snap: FamilySnapshotData, extra: Date?) -> Bool {
                guard let id = child.id,
                      let tomb = tombstonesByKey["\(id.uuidString)|\(Tombstone.Kind.profile.rawValue)"] else {
                    return false
                }
                let clock = max(child.updatedAt ?? distantPast, childActivityClock(child, in: snap, extra: extra))
                return Self.wholeSeconds(tomb.deletedAt) >= Self.wholeSeconds(clock)
            }
            // 同一個 id 在兩側都有的列會在第 1 關配掉；到第 3 關還沒配到的列，它的 id 只會出現在一側，
            // 所以兩側合成一個集合不會誤擋另一側。
            var nameBarredIds = Set<UUID>()
            for child in localChildren
            where diesByOwnProfileTombstone(child, in: local, extra: child.id.flatMap { localActivity[$0] }) {
                if let id = child.id { nameBarredIds.insert(id) }
            }
            for child in remoteChildren where diesByOwnProfileTombstone(child, in: remote, extra: nil) {
                if let id = child.id { nameBarredIds.insert(id) }
            }
            let pairing = pairEntities(
                local: localChildren,
                remote: remoteChildren,
                idOf: { $0.id },
                fallbackKeyOf: { child in
                    if let id = child.id, nameBarredIds.contains(id) { return nil }
                    return child.name
                }
            )
            for (l, r) in pairing.both {
                let canonicalId = r.id ?? l.id ?? UUID()
                if let localId = l.id, localId != canonicalId { childIdRemap[localId] = canonicalId }
                let merged = mergeChild(
                    local: l, remote: r, canonicalId: canonicalId,
                    templateIdRemap: templateIdRemap,
                    assignmentIdRemap: &assignmentIdRemap,
                    deactivateAssignmentIds: &deactivateAssignmentIds,
                    deleteGrowthRecordIds: &deleteGrowthRecordIds,
                    hasLocalOnly: &hasLocalOnly,
                    killingTombstone: killingTombstone
                )
                let activity = max(
                    childActivityClock(l, in: local, extra: l.id.flatMap { localActivity[$0] }),
                    childActivityClock(r, in: remote, extra: nil)
                )
                switch profileVerdict(id: canonicalId, child: merged, activity: activity) {
                case .dies:
                    if let localId = l.id { deleteProfileIds.insert(localId) }
                case .lives(let survivor):
                    mergedChildren.append(survivor)
                }
            }
            for remoteChild in pairing.remoteOnly {
                let activity = childActivityClock(remoteChild, in: remote, extra: nil)
                guard case .lives(let r) = profileVerdict(
                    id: remoteChild.id, child: remoteChild, activity: activity
                ) else { continue }
                // Still run assignment/growth tombstone checks inside the child.
                let assignments = r.assignments.filter {
                    killingTombstone(id: $0.id, kind: .assignment, updatedAt: $0.updatedAt) == nil
                }
                let growth = (r.growthRecords ?? []).filter {
                    killingTombstone(id: $0.id, kind: .growth, updatedAt: $0.updatedAt) == nil
                }
                mergedChildren.append(
                    replacingCollections(of: r, assignments: assignments, growthRecords: growth, id: r.id)
                )
            }
            for localChild in pairing.localOnly {
                let activity = childActivityClock(
                    localChild, in: local, extra: localChild.id.flatMap { localActivity[$0] }
                )
                guard case .lives(let l) = profileVerdict(
                    id: localChild.id, child: localChild, activity: activity
                ) else {
                    if let localId = localChild.id { deleteProfileIds.insert(localId) }
                    continue
                }
                var assignments: [FamilySnapshotData.AssignmentSnap] = []
                for a in l.assignments {
                    if killingTombstone(id: a.id, kind: .assignment, updatedAt: a.updatedAt) != nil {
                        if let aid = a.id { deactivateAssignmentIds.insert(aid) }
                        continue
                    }
                    assignments.append(remapAssignment(a, templateIdRemap: templateIdRemap))
                }
                var growth: [FamilySnapshotData.GrowthSnap] = []
                for g in (l.growthRecords ?? []) {
                    if killingTombstone(id: g.id, kind: .growth, updatedAt: g.updatedAt) != nil {
                        deleteGrowthRecordIds.insert(g.id)
                        continue
                    }
                    growth.append(g)
                }
                mergedChildren.append(
                    replacingCollections(of: l, assignments: assignments, growthRecords: growth, id: l.id)
                )
                hasLocalOnly = true
            }
        }

        // -- Task instances (statusRank arbitration, never dropped) ----------
        var mergedInstances: [FamilySnapshotData.InstanceSnap] = []
        do {
            let localInstances = (local.instances ?? []).map {
                remapInstance($0, assignmentIdRemap: assignmentIdRemap, childIdRemap: childIdRemap)
            }
            let remoteInstances = remote.instances ?? []
            let pairing = pairEntities(
                local: localInstances, remote: remoteInstances,
                idOf: { $0.id }, fallbackKeyOf: { _ in nil }
            )
            for (l, r) in pairing.both {
                mergedInstances.append(instanceWinner(local: l, remote: r))
            }
            mergedInstances.append(contentsOf: pairing.remoteOnly)
            if !pairing.localOnly.isEmpty { hasLocalOnly = true }
            mergedInstances.append(contentsOf: pairing.localOnly)
        }

        // -- Redemptions (decided beats undecided) ---------------------------
        var mergedRedemptions: [FamilySnapshotData.RedemptionSnap] = []
        do {
            let localRedemptions = (local.redemptions ?? []).map {
                remapRedemption($0, childIdRemap: childIdRemap, rewardIdRemap: rewardIdRemap)
            }
            let pairing = pairEntities(
                local: localRedemptions, remote: remote.redemptions ?? [],
                idOf: { $0.id }, fallbackKeyOf: { _ in nil }
            )
            for (l, r) in pairing.both {
                let winner: FamilySnapshotData.RedemptionSnap
                switch (l.decidedAt, r.decidedAt) {
                case (.some, .none): winner = l
                case (.none, .some): winner = r
                default:
                    winner = (r.updatedAt ?? distantPast) > (l.updatedAt ?? distantPast) ? r : l
                }
                mergedRedemptions.append(winner)
            }
            mergedRedemptions.append(contentsOf: pairing.remoteOnly)
            if !pairing.localOnly.isEmpty { hasLocalOnly = true }
            mergedRedemptions.append(contentsOf: pairing.localOnly)
        }

        // -- Achievements (append-only; de-dup by (child, badge)) ------------
        var mergedAchievements: [FamilySnapshotData.AchievementSnap] = []
        do {
            let localAchievements = (local.achievements ?? []).map { snap in
                FamilySnapshotData.AchievementSnap(
                    id: snap.id,
                    childId: snap.childId.map { childIdRemap[$0] ?? $0 },
                    badgeId: snap.badgeId,
                    earnedAt: snap.earnedAt
                )
            }
            let remoteAchievements = remote.achievements ?? []
            let remoteIds = Set(remoteAchievements.map(\.id))
            var seenChildBadge: Set<String> = []
            func childBadgeKey(_ a: FamilySnapshotData.AchievementSnap) -> String {
                "\(a.childId?.uuidString ?? "-")|\(a.badgeId)"
            }
            // Earliest earnedAt first so the de-dup keeps the original award.
            for a in (remoteAchievements + localAchievements).sorted(by: { $0.earnedAt < $1.earnedAt }) {
                if seenChildBadge.contains(childBadgeKey(a)) { continue }
                seenChildBadge.insert(childBadgeKey(a))
                mergedAchievements.append(a)
                if !remoteIds.contains(a.id) { hasLocalOnly = true }
            }
        }

        // -- Penalties (1.9 約定: rank-first arbitration + tombstones) --------
        // status is one-way (active → redeemed): higher mergeRank wins even
        // against a newer updatedAt (same idea as TaskStatus.mergeRank), so
        // a redeemed record can never fall back to active. Equal rank →
        // newer updatedAt wins; ties keep local.
        var mergedPenalties: [FamilySnapshotData.PenaltySnap] = []
        do {
            func rank(_ p: FamilySnapshotData.PenaltySnap) -> Int {
                (PenaltyStatus(rawValue: p.status) ?? .active).mergeRank
            }
            let localPenalties = (local.penalties ?? []).map { remapPenalty($0, childIdRemap: childIdRemap) }
            let pairing = pairEntities(
                local: localPenalties, remote: remote.penalties ?? [],
                idOf: { $0.id }, fallbackKeyOf: { _ in nil }
            )
            for (l, r) in pairing.both {
                let winner: FamilySnapshotData.PenaltySnap
                if rank(l) != rank(r) {
                    winner = rank(r) > rank(l) ? r : l
                } else {
                    winner = (r.updatedAt ?? distantPast) > (l.updatedAt ?? distantPast) ? r : l
                }
                if killingTombstone(id: winner.id, kind: .penalty, updatedAt: winner.updatedAt) != nil {
                    deletePenaltyIds.insert(l.id)
                } else {
                    mergedPenalties.append(winner)
                }
            }
            for r in pairing.remoteOnly {
                if killingTombstone(id: r.id, kind: .penalty, updatedAt: r.updatedAt) != nil { continue }
                mergedPenalties.append(r)
            }
            for l in pairing.localOnly {
                if killingTombstone(id: l.id, kind: .penalty, updatedAt: l.updatedAt) != nil {
                    deletePenaltyIds.insert(l.id)
                    continue
                }
                mergedPenalties.append(l)
                hasLocalOnly = true
            }
        }

        // -- Family agreement settings (1.9): dedicated clock, newer wins ----
        // nil clock (= never touched / pre-1.9 snapshot) loses to any set
        // value; both nil keeps local's values (which are the defaults).
        let penaltySettingsWinner: (enabled: Bool?, cap: Int?, clock: Date?)
        do {
            let lClock = local.penaltySettingsUpdatedAt
            let rClock = remote.penaltySettingsUpdatedAt
            let remoteWins: Bool
            switch (lClock, rClock) {
            case (nil, nil):          remoteWins = false
            case (nil, .some):        remoteWins = true
            case (.some, nil):        remoteWins = false
            case let (.some(l), .some(r)): remoteWins = r > l
            }
            let source = remoteWins ? remote : local
            penaltySettingsWinner = (source.penaltyCapEnabled, source.penaltyCap, source.penaltySettingsUpdatedAt)
            if !remoteWins, lClock != nil, rClock == nil || rClock! < lClock! {
                // Local carries settings the remote hasn't seen — push back.
                hasLocalOnly = true
            }
        }

        // -- 旅行回憶家庭共享（1.16）：owner 選舉／接手仲裁 --------------------
        // 四個欄位一組、整組取自同一側；規則見 arbitrateTravelShare。本機贏且
        // 遠端內容不同（含遠端全 nil，即 1.15 裝置剝掉了這幾欄）→ 推回。
        let travelShare: TravelShareClaim
        do {
            let l = TravelShareClaim(local)
            let r = TravelShareClaim(remote)
            let verdict = arbitrateTravelShare(local: l, remote: r)
            travelShare = verdict.winner
            if verdict.localWins, l != r {
                hasLocalOnly = true
            }
        }

        // -- Final tombstone list: union − resurrected ------------------------
        let finalTombstones = unionTombstones
            .filter { !resurrectedKeys.contains("\($0.id.uuidString)|\($0.kind)") }
            .map { FamilySnapshotData.TombstoneSnap(id: $0.id, kind: $0.kind, deletedAt: $0.deletedAt) }

        // Family-level scalars: name follows the pre-v4 convention (remote
        // wins when non-empty — there is no rename UI today, so no arbiter
        // field exists). The parent PIN is not part of the wire format at
        // all since S2.1.1 — each device keeps its own local PIN.
        let familyName = remote.familyName.isEmpty ? local.familyName : remote.familyName

        let merged = FamilySnapshotData(
            version: FamilySnapshotData.currentVersion,
            exportedAt: Date(),
            familyName: familyName,
            levelDefinitions: mergedLevels,
            taskTemplates: mergedTemplates,
            rewards: mergedRewards,
            children: mergedChildren,
            tombstones: finalTombstones,
            instances: mergedInstances,
            redemptions: mergedRedemptions,
            achievements: mergedAchievements,
            penalties: mergedPenalties,
            penaltyCapEnabled: penaltySettingsWinner.enabled,
            penaltyCap: penaltySettingsWinner.cap,
            penaltySettingsUpdatedAt: penaltySettingsWinner.clock,
            travelShareURL: travelShare.url,
            travelShareUpdatedAt: travelShare.updatedAt,
            travelShareGeneration: travelShare.generation,
            travelOwnerRecordName: travelShare.ownerRecordName
        )

        return MergeResolution(
            merged: merged,
            hasLocalOnlyContent: hasLocalOnly,
            deactivateTemplateIds: deactivateTemplateIds,
            deactivateRewardIds: deactivateRewardIds,
            deactivateAssignmentIds: deactivateAssignmentIds,
            deleteProfileIds: deleteProfileIds,
            deleteLevelIds: deleteLevelIds,
            deleteGrowthRecordIds: deleteGrowthRecordIds,
            deletePenaltyIds: deletePenaltyIds
        )
    }

    // MARK: canonical 全勝（1.17 §6.2 第 3 步）

    /// 「canonical 全勝」：成員裝置第一次啟用雙向同步時，把本機對齊建立者的快照。
    ///
    /// **只給 §6.2 第 3 步用**，不開放成 `SnapshotMergeService` 以外的入口。它刻意
    /// 不做雙向仲裁：`merged.tombstones` 只取 canonical 的那一份（**不聯集**），
    /// 所以「這台在單向期間刪掉、canonical 不知道」的刪除意圖會一起被丟掉——這正是
    /// 第 3 步要的（本機標記留著的話，`apply` 重建出來的實體會在下一輪合併又被殺掉），
    /// 但拿去用在別的地方（例如匯入檔）就會靜默丟掉使用者的刪除。
    ///
    /// 四條硬規則：
    /// 1. **實例永不刪**：`merged.instances` 一定包含 `local.instances` 的每一個 id
    ///    （`apply` 的實例段本來就是 upsert-only，維持「歷史神聖」的不變式）。
    /// 2. **實例狀態退回**：兩邊都有的實例整筆取 canonical——送出／通過／退回都退回
    ///    canonical 的值。
    /// 3. **移除本機標記**：`merged.tombstones` ＝ canonical 的那一份，`apply` 的
    ///    `family.setTombstones` 整組覆寫，這台在單向期間寫的標記因此消失。
    /// 4. **小孩不刪**：`deleteProfileIds` 是字面常數空集合（F16：刪小孩會串聯刪掉
    ///    日記的錄音與照片，快照裡沒有這些東西，救不回來）。只存在這台的小孩連同他的
    ///    指派、成長紀錄、約定、兌換、徽章原樣保留，不進任何停用或刪除集合（§6.3）。
    ///
    /// `hasLocalOnlyContent` 永遠是 false：語意是「本機向 canonical 投降」，沒有任何
    /// 東西需要推上去；回 true 會讓呼叫端把剛剛捨棄的修改又送回雲端。
    ///
    /// 配對靠 id，**任務實例多一條**：照 §6.1「實例以 (assignmentId, 日期) 對應，
    /// 不只看 id」，配對走 `CanonicalInstanceIndex`（和 `LegacyChangeScanner` 共用
    /// 同一份實作）。沒有 id 的本機實體（v3 以前的快照）配不到 canonical，就不會進
    /// 任何刪除集合，`apply` 也不會碰它——寧可留著，也不要誤刪。
    private static func canonicalWinsMerge(
        local: FamilySnapshotData,
        canonical: FamilySnapshotData
    ) -> MergeResolution {
        // -- 等級、範本、獎勵：canonical 原樣；本機多出來的照 tombstone 輸家的
        //    既有處理方式（範本與獎勵停用、等級硬刪）。
        let canonicalLevelIds = Set(canonical.levelDefinitions.compactMap(\.id))
        let deleteLevelIds = Set(local.levelDefinitions.compactMap(\.id).filter { !canonicalLevelIds.contains($0) })

        let canonicalTemplateIds = Set(canonical.taskTemplates.compactMap(\.id))
        let deactivateTemplateIds = Set(
            local.taskTemplates.compactMap(\.id).filter { !canonicalTemplateIds.contains($0) }
        )

        let canonicalRewardIds = Set(canonical.rewards.compactMap(\.id))
        let deactivateRewardIds = Set(local.rewards.compactMap(\.id).filter { !canonicalRewardIds.contains($0) })

        // -- 小孩：canonical ∪ 只存在這台的小孩（§6.3，規則 4） -------------------
        // 1.17.4 D0：canonical 同 id 多筆時只取 `ChildSnapCollapse` 那一筆（和 standard 配對同一條規則）。
        let canonicalChildren = ChildSnapCollapse.collapse(canonical.children)
        var canonicalChildrenById: [UUID: FamilySnapshotData.ChildSnap] = [:]
        for child in canonicalChildren {
            if let id = child.id { canonicalChildrenById[id] = child }
        }
        var mergedChildren = canonicalChildren
        var localOnlyChildIds: Set<UUID> = []
        var deactivateAssignmentIds: Set<UUID> = []
        var deleteGrowthRecordIds: Set<UUID> = []
        for child in local.children {
            // id-less（v3 以前）的本機小孩配不到 canonical，也不放進 merged：
            // `apply` 永遠不刪小孩，不碰他就是最安全的結果（同名的 canonical 小孩
            // 若也在 merged，放進去反而會被認領成另一列）。
            guard let cid = child.id else { continue }
            guard let canonicalChild = canonicalChildrenById[cid] else {
                localOnlyChildIds.insert(cid)
                mergedChildren.append(child)
                continue
            }
            // 兩邊都有的小孩：整筆取 canonical（星星群組與它的 clock 一起），
            // 本機多出來的指派停用、成長紀錄硬刪。
            let canonicalAssignmentIds = Set(canonicalChild.assignments.compactMap(\.id))
            for assignment in child.assignments {
                guard let aid = assignment.id, !canonicalAssignmentIds.contains(aid) else { continue }
                deactivateAssignmentIds.insert(aid)
            }
            let canonicalGrowthIds = Set((canonicalChild.growthRecords ?? []).map(\.id))
            for record in (child.growthRecords ?? []) where !canonicalGrowthIds.contains(record.id) {
                deleteGrowthRecordIds.insert(record.id)
            }
        }

        // -- 任務實例：canonical ∪ 只有這台有的（規則 1、2） ----------------------
        // 配對規則和 §6.1 的掃描器同一份（`CanonicalInstanceIndex`）：先比 id，
        // 再比 (assignmentId, 日期)。排程器每台各自用新 UUID 產生當天的實例
        // （TaskSchedulerService.swift:13-70），所以「兩邊 id 不同、slot 相同」
        // 才是單向期間的預設情況；只比 id 的話，§6.2 畫面答應家長「這些修改會從
        // 這台移除」在最常見的情境不會兌現，這一版還會在下一輪被上傳回雲端。
        //
        // 只有這台有的（連 slot 都配不到）留在本機、由呼叫端放進捨棄清單擋住上傳；
        // 配得到的整組狀態欄位退回 canonical，**但保留本機那一列的 id**——`apply`
        // 的實例段是 upsert-only 且以 id 尋址，換成 canonical 的 id 就變成新插一列，
        // 本機那一列會原封不動地留著它被捨棄的狀態（規則 1：實例永不刪）。
        let canonicalInstances = canonical.instances ?? []
        let canonicalIndex = CanonicalInstanceIndex(canonicalInstances)
        let canonicalInstanceIds = Set(canonicalInstances.map(\.id))
        var mergedInstances = canonicalInstances
        for snap in (local.instances ?? []) where !canonicalInstanceIds.contains(snap.id) {
            guard let counterpart = canonicalIndex.counterpart(of: snap) else {
                mergedInstances.append(snap)
                continue
            }
            mergedInstances.append(rollingBack(snap, to: counterpart))
        }

        // -- 兌換：canonical；本機多的硬刪（§6.2）。只存在這台的小孩的兌換不刪，
        //    否則等於把他的歷史挖空（§6.3 的「原樣保留」）。
        let canonicalRedemptions = canonical.redemptions ?? []
        let canonicalRedemptionIds = Set(canonicalRedemptions.map(\.id))
        var mergedRedemptions = canonicalRedemptions
        var deleteRedemptionIds: Set<UUID> = []
        for redemption in (local.redemptions ?? []) where !canonicalRedemptionIds.contains(redemption.id) {
            if let cid = redemption.childId, localOnlyChildIds.contains(cid) {
                mergedRedemptions.append(redemption)
            } else {
                deleteRedemptionIds.insert(redemption.id)
            }
        }

        // -- 約定記錄（1.9）：同兌換的規則 ---------------------------------------
        let canonicalPenalties = canonical.penalties ?? []
        let canonicalPenaltyIds = Set(canonicalPenalties.map(\.id))
        var mergedPenalties = canonicalPenalties
        var deletePenaltyIds: Set<UUID> = []
        for penalty in (local.penalties ?? []) where !canonicalPenaltyIds.contains(penalty.id) {
            if let cid = penalty.childId, localOnlyChildIds.contains(cid) {
                mergedPenalties.append(penalty)
            } else {
                deletePenaltyIds.insert(penalty.id)
            }
        }

        // -- 徽章：衍生資料，直接對齊 canonical（`apply` 的徽章段是 insert-only，
        //    本機多的不會被移除，由重算處理）；只存在這台的小孩的徽章跟著他留著。
        let canonicalAchievements = canonical.achievements ?? []
        let canonicalAchievementIds = Set(canonicalAchievements.map(\.id))
        var mergedAchievements = canonicalAchievements
        for achievement in (local.achievements ?? []) where !canonicalAchievementIds.contains(achievement.id) {
            if let cid = achievement.childId, localOnlyChildIds.contains(cid) {
                mergedAchievements.append(achievement)
            }
        }

        let merged = FamilySnapshotData(
            version: FamilySnapshotData.currentVersion,
            exportedAt: Date(),
            familyName: canonical.familyName,
            levelDefinitions: canonical.levelDefinitions,
            taskTemplates: canonical.taskTemplates,
            rewards: canonical.rewards,
            children: mergedChildren,
            // 規則 3：不聯集，只取 canonical 的標記。
            tombstones: canonical.tombstones,
            instances: mergedInstances,
            redemptions: mergedRedemptions,
            achievements: mergedAchievements,
            penalties: mergedPenalties,
            penaltyCapEnabled: canonical.penaltyCapEnabled,
            penaltyCap: canonical.penaltyCap,
            penaltySettingsUpdatedAt: canonical.penaltySettingsUpdatedAt,
            travelShareURL: canonical.travelShareURL,
            travelShareUpdatedAt: canonical.travelShareUpdatedAt,
            travelShareGeneration: canonical.travelShareGeneration,
            travelOwnerRecordName: canonical.travelOwnerRecordName
        )

        return MergeResolution(
            merged: merged,
            // 本機投降，沒有東西要推上去（§9 F12 的成員路線也永遠不上傳）。
            hasLocalOnlyContent: false,
            deactivateTemplateIds: deactivateTemplateIds,
            deactivateRewardIds: deactivateRewardIds,
            deactivateAssignmentIds: deactivateAssignmentIds,
            // 字面常數空集合，不是算出來的（F16）。
            deleteProfileIds: [],
            deleteLevelIds: deleteLevelIds,
            deleteGrowthRecordIds: deleteGrowthRecordIds,
            deletePenaltyIds: deletePenaltyIds,
            deleteRedemptionIds: deleteRedemptionIds
        )
    }

    // MARK: 任務實例的 (assignmentId, 日期) 配對（1.17 §6.1）

    /// 「同一天、同一個指派」＝同一筆實例。`TaskSchedulerService` 每台各自以新 UUID
    /// 產生當天的實例，所以這是單向期間的預設情況，只比 id 會配不到。
    struct InstanceSlot: Hashable, Sendable {
        var assignmentId: UUID
        /// `StarEventLedger.dayKey`（固定公曆、只沿用時區），和事件 src 的日期同一套。
        var day: String
    }

    /// 補做任務（`assignmentId` 為 nil）沒有指派可以對應，只能靠 id——所以回 nil，
    /// 呼叫端自然退回「只看 id」的比對。
    static func instanceSlot(of snap: FamilySnapshotData.InstanceSnap) -> InstanceSlot? {
        guard let assignmentId = snap.assignmentId else { return nil }
        return InstanceSlot(assignmentId: assignmentId, day: StarEventLedger.dayKey(snap.date))
    }

    /// §6.1 的配對規則，**唯一的一份實作**：`LegacyChangeScanner`（畫面上答應家長
    /// 什麼會被移除）與 `canonicalWinsMerge`（真的動資料的那一段）共用它。
    /// 兩邊各寫一份的話，只要有一邊多／少一個條件，畫面上的承諾就會和實際結果分家。
    struct CanonicalInstanceIndex: Sendable {

        private var byId: [UUID: FamilySnapshotData.InstanceSnap] = [:]
        private var bySlot: [InstanceSlot: FamilySnapshotData.InstanceSnap] = [:]

        init(_ canonical: [FamilySnapshotData.InstanceSnap]) {
            for snap in canonical {
                byId[snap.id] = snap
                if let slot = SnapshotMergeService.instanceSlot(of: snap) { bySlot[slot] = snap }
            }
        }

        /// 先比 id，再比 slot。配不到 ＝ canonical 沒有這一天的這一筆。
        func counterpart(of snap: FamilySnapshotData.InstanceSnap) -> FamilySnapshotData.InstanceSnap? {
            byId[snap.id] ?? SnapshotMergeService.instanceSlot(of: snap).flatMap { bySlot[$0] }
        }
    }

    /// 本機那一列的身分欄位（id、指派、日期、補做任務的三欄）＋ canonical 的狀態欄位。
    /// `apply` 只會覆寫狀態欄位，身分欄位留著是為了讓它以 id 找得到本機那一列。
    private static func rollingBack(
        _ local: FamilySnapshotData.InstanceSnap,
        to canonical: FamilySnapshotData.InstanceSnap
    ) -> FamilySnapshotData.InstanceSnap {
        FamilySnapshotData.InstanceSnap(
            id: local.id, assignmentId: local.assignmentId, date: local.date,
            status: canonical.status, pointsAwarded: canonical.pointsAwarded,
            submittedAt: canonical.submittedAt, reviewedAt: canonical.reviewedAt,
            updatedAt: canonical.updatedAt,
            isMakeup: local.isMakeup, makeupTitle: local.makeupTitle,
            makeupPointValue: local.makeupPointValue, childId: local.childId,
            rejectionReason: canonical.rejectionReason
        )
    }

    // MARK: 旅行回憶共享欄位（1.16）

    /// 快照裡的旅行共享欄位四件組（值型別，仲裁時整組取自同一側）。
    struct TravelShareClaim: Equatable {
        var url: String?
        var updatedAt: Date?
        var generation: Int?
        var ownerRecordName: String?

        init(url: String?, updatedAt: Date?, generation: Int?, ownerRecordName: String?) {
            self.url = url
            self.updatedAt = updatedAt
            self.generation = generation
            self.ownerRecordName = ownerRecordName
        }

        init(_ snap: FamilySnapshotData) {
            self.init(
                url: snap.travelShareURL,
                updatedAt: snap.travelShareUpdatedAt,
                generation: snap.travelShareGeneration,
                ownerRecordName: snap.travelOwnerRecordName
            )
        }

        /// 「有值」＝URL 或 generation 任一非 nil；全 nil 代表這一側沒有共享資訊
        /// （還沒建、或 1.15 裝置剝掉了這幾欄）。
        var isPresent: Bool { url != nil || generation != nil }
    }

    /// Owner 選舉／接手仲裁（TRAVEL_SHARE_1.16_SPEC 決策 4）。純函數。
    ///
    /// 1. 一側沒有值 → 另一側贏；兩側都沒有 → 本機（皆 nil）。**遠端 nil 永遠
    ///    清不掉本機**：1.15 裝置 last-writer-wins 上傳時會剝掉這幾個 key。
    /// 2. `generation` 高者贏（owner 消失後 participant 接手寫 generation+1）；
    ///    只有一側有 generation → 那一側贏（nil 輸給任何值，**包括 0**：引擎若從
    ///    0 起算世代，只有 URL、沒世代的舊列不能靠時間戳贏過真正的 generation-0
    ///    owner）；兩側都 nil 才往下比時間戳。
    /// 3. 同 generation → `updatedAt` **較早**者贏（先建好 share 的人是 owner，
    ///    後到者刪掉自己的 zone 改走 participant）；nil 視為最晚。
    /// 4. 同 generation、同時間戳但內容不同 → 對 (URL, ownerRecordName) 做字典序
    ///    全序比較、較小者贏（兩台裝置各自算都得到同一個答案，不會互推無限循環；
    ///    只比 URL 的話「同 URL 不同 owner」兩邊都判本機贏，公有庫的 owner 欄位
    ///    會每輪翻轉）；完全相同 → 本機。
    ///
    /// 回傳 `localWins` 讓呼叫端決定要不要推回（本機贏且與遠端不同才推）。
    /// 注意：目前 CloudKitSyncService.performSync 每輪都無條件上傳 merged 快照，
    /// 「remote nil 不清本機」實際靠的是每輪必傳；hasLocalOnly 只是為將來改成
    /// 「只在有差異時上傳」預留，不是現在的機制。
    static func arbitrateTravelShare(
        local: TravelShareClaim, remote: TravelShareClaim
    ) -> (winner: TravelShareClaim, localWins: Bool) {
        switch (local.isPresent, remote.isPresent) {
        case (false, false): return (local, true)
        case (false, true):  return (remote, false)
        case (true, false):  return (local, true)
        case (true, true):   break
        }
        switch (local.generation, remote.generation) {
        case (nil, .some):   return (remote, false)
        case (.some, nil):   return (local, true)
        case let (.some(l), .some(r)) where l != r:
            return r > l ? (remote, false) : (local, true)
        default:             break   // 兩側皆 nil、或同世代 → 比時間戳
        }
        let lAt = local.updatedAt ?? .distantFuture
        let rAt = remote.updatedAt ?? .distantFuture
        if rAt != lAt {
            return rAt < lAt ? (remote, false) : (local, true)
        }
        if local == remote { return (local, true) }
        let lKey = (local.url ?? "", local.ownerRecordName ?? "")
        let rKey = (remote.url ?? "", remote.ownerRecordName ?? "")
        return rKey < lKey ? (remote, false) : (local, true)
    }

    // MARK: Child sub-merge

    private static func mergeChild(
        local l: FamilySnapshotData.ChildSnap,
        remote r: FamilySnapshotData.ChildSnap,
        canonicalId: UUID,
        templateIdRemap: [UUID: UUID],
        assignmentIdRemap: inout [UUID: UUID],
        deactivateAssignmentIds: inout Set<UUID>,
        deleteGrowthRecordIds: inout Set<UUID>,
        hasLocalOnly: inout Bool,
        killingTombstone: (UUID?, Tombstone.Kind, Date?) -> Tombstone?
    ) -> FamilySnapshotData.ChildSnap {
        // Profile group (name/avatar/birthday/gender): newer updatedAt wins
        // the group (rule 5).
        let remoteProfileWins = (r.updatedAt ?? distantPast) > (l.updatedAt ?? distantPast)
        let profileWinner = remoteProfileWins ? r : l
        let profileLoser = remoteProfileWins ? l : r
        // Stars group (currentStars + totalStarsEarned) arbitrates on its own
        // clock (B1): starsUpdatedAt is bumped only by real star mutations,
        // so an avatar/birthday edit (which bumps profile updatedAt) can't
        // steal the stars group. 1.17.6 A-P1-2: the rule lives in
        // `ChildStarsClock` (shared with ChildSnapCollapse and the duplicate
        // merge card) — both sides clocked → compare starsUpdatedAt; only one
        // side clocked → that side wins, the other side's profile updatedAt is
        // NOT consulted; neither clocked → compare profile updatedAt (then
        // .distantPast). A `.distantPast` starsUpdatedAt is the "knows nothing
        // about stars" sentinel (vault shells, creator neutralization): it
        // counts as NOT clocked and its key is pinned to .distantPast (no
        // updatedAt fallback), so it never beats local. Tie keeps local.
        // The winner takes the WHOLE group — no max() on totalStarsEarned
        // (B2): with a precise clock, max() could only resurrect stars a
        // legitimate deduction (daily-bonus revoke) already removed.
        let starsWinner = ChildStarsClock(r) > ChildStarsClock(l) ? r : l
        // Streak group arbitrates on its own clock.
        let streakWinner = (r.streakUpdatedAt ?? distantPast) > (l.streakUpdatedAt ?? distantPast) ? r : l
        let longest = max(l.longestStreak, r.longestStreak)

        // Assignments pair by id, then by canonical template reference.
        let localAssignments = l.assignments.map { remapAssignment($0, templateIdRemap: templateIdRemap) }
        let pairing = pairEntities(
            local: localAssignments, remote: r.assignments,
            idOf: { $0.id },
            fallbackKeyOf: { $0.templateId?.uuidString ?? "title:\($0.templateTitle)" }
        )
        var mergedAssignments: [FamilySnapshotData.AssignmentSnap] = []
        for (la, ra) in pairing.both {
            let remoteWins = (ra.updatedAt ?? distantPast) > (la.updatedAt ?? distantPast)
            let winner = remoteWins ? ra : la
            let loser = remoteWins ? la : ra
            let canonicalAid = ra.id ?? la.id ?? UUID()
            if let localAid = la.id, localAid != canonicalAid { assignmentIdRemap[localAid] = canonicalAid }
            let snap = FamilySnapshotData.AssignmentSnap(
                id: canonicalAid,
                // WP2（稽核 destructive A15／mirror A7）：鏡射分批匯入時本機的
                // assignment.template 可能暫時是 nil，匯出成 templateId nil／標題空白；
                // 這是「還沒接上」不是使用者的修改，不能 LWW 掉另一邊的範本參照。
                templateId: winner.templateId ?? loser.templateId,
                templateTitle: winner.templateTitle.isEmpty ? loser.templateTitle : winner.templateTitle,
                recurrenceRule: winner.recurrenceRule,
                isActive: winner.isActive, updatedAt: winner.updatedAt
            )
            if killingTombstone(canonicalAid, .assignment, winner.updatedAt) != nil {
                if let localAid = la.id { deactivateAssignmentIds.insert(localAid) }
            } else {
                mergedAssignments.append(snap)
            }
        }
        for ra in pairing.remoteOnly {
            if killingTombstone(ra.id, .assignment, ra.updatedAt) != nil { continue }
            mergedAssignments.append(ra)
        }
        for la in pairing.localOnly {
            if killingTombstone(la.id, .assignment, la.updatedAt) != nil {
                if let aid = la.id { deactivateAssignmentIds.insert(aid) }
                continue
            }
            mergedAssignments.append(la)
            hasLocalOnly = true
        }

        // Growth records: standard-entity rules — pair strictly by id (a
        // measurement has no natural identity beyond it), newer updatedAt
        // wins, tombstone kind .growth arbitrates deletion vs revival.
        let growthPairing = pairEntities(
            local: l.growthRecords ?? [], remote: r.growthRecords ?? [],
            idOf: { $0.id }, fallbackKeyOf: { _ in nil }
        )
        var mergedGrowth: [FamilySnapshotData.GrowthSnap] = []
        for (lg, rg) in growthPairing.both {
            let winner = (rg.updatedAt ?? distantPast) > (lg.updatedAt ?? distantPast) ? rg : lg
            if killingTombstone(winner.id, .growth, winner.updatedAt) != nil {
                deleteGrowthRecordIds.insert(lg.id)
            } else {
                mergedGrowth.append(winner)
            }
        }
        for rg in growthPairing.remoteOnly {
            if killingTombstone(rg.id, .growth, rg.updatedAt) != nil { continue }
            mergedGrowth.append(rg)
        }
        for lg in growthPairing.localOnly {
            if killingTombstone(lg.id, .growth, lg.updatedAt) != nil {
                deleteGrowthRecordIds.insert(lg.id)
                continue
            }
            mergedGrowth.append(lg)
            hasLocalOnly = true
        }
        mergedGrowth.sort { $0.date < $1.date }

        return FamilySnapshotData.ChildSnap(
            id: canonicalId,
            name: profileWinner.name,
            avatarName: profileWinner.avatarName,
            currentStars: starsWinner.currentStars,
            totalStarsEarned: starsWinner.totalStarsEarned,
            currentStreak: streakWinner.currentStreak,
            longestStreak: longest,
            assignments: mergedAssignments,
            updatedAt: profileWinner.updatedAt,
            streakUpdatedAt: streakWinner.streakUpdatedAt,
            starsUpdatedAt: starsWinner.starsUpdatedAt,
            lastCompletedDate: streakWinner.lastCompletedDate,
            lastDailyBonusDate: streakWinner.lastDailyBonusDate,
            lastDailyBonusAmount: streakWinner.lastDailyBonusAmount,
            bonusHistory: streakWinner.bonusHistory,
            // birthDate/gender coalesce across the group winner deliberately:
            // pre-S3 snapshots (v2/v3 and 1.8-S1-era v4) always carry nil
            // here, and a nil from a stale/old device must not erase a value
            // the other device has set. Trade-off: "clearing" gender/birth
            // doesn't propagate across devices — accepted (rare operation,
            // protection from old clients matters more).
            birthDate: profileWinner.birthDate ?? profileLoser.birthDate,
            gender: profileWinner.gender ?? profileLoser.gender,
            growthRecords: mergedGrowth
        )
    }

    // MARK: Remap helpers (local ids → canonical ids)

    private static func remapAssignment(
        _ a: FamilySnapshotData.AssignmentSnap, templateIdRemap: [UUID: UUID]
    ) -> FamilySnapshotData.AssignmentSnap {
        guard let tid = a.templateId, let mapped = templateIdRemap[tid] else { return a }
        return FamilySnapshotData.AssignmentSnap(
            id: a.id, templateId: mapped, templateTitle: a.templateTitle,
            recurrenceRule: a.recurrenceRule, isActive: a.isActive, updatedAt: a.updatedAt
        )
    }

    private static func remapInstance(
        _ i: FamilySnapshotData.InstanceSnap,
        assignmentIdRemap: [UUID: UUID],
        childIdRemap: [UUID: UUID] = [:]
    ) -> FamilySnapshotData.InstanceSnap {
        let mappedAssignment = i.assignmentId.map { assignmentIdRemap[$0] ?? $0 }
        let mappedChild = i.childId.map { childIdRemap[$0] ?? $0 }
        if mappedAssignment == i.assignmentId && mappedChild == i.childId { return i }
        return FamilySnapshotData.InstanceSnap(
            id: i.id, assignmentId: mappedAssignment, date: i.date, status: i.status,
            pointsAwarded: i.pointsAwarded, submittedAt: i.submittedAt,
            reviewedAt: i.reviewedAt, updatedAt: i.updatedAt,
            isMakeup: i.isMakeup, makeupTitle: i.makeupTitle,
            makeupPointValue: i.makeupPointValue, childId: mappedChild,
            rejectionReason: i.rejectionReason
        )
    }

    private static func remapPenalty(
        _ p: FamilySnapshotData.PenaltySnap, childIdRemap: [UUID: UUID]
    ) -> FamilySnapshotData.PenaltySnap {
        guard let cid = p.childId, let mapped = childIdRemap[cid] else { return p }
        return FamilySnapshotData.PenaltySnap(
            id: p.id, childId: mapped, reason: p.reason, stars: p.stars,
            redeemedStars: p.redeemedStars, makeupInstanceId: p.makeupInstanceId,
            makeupTitle: p.makeupTitle, status: p.status,
            createdAt: p.createdAt, updatedAt: p.updatedAt
        )
    }

    private static func remapRedemption(
        _ r: FamilySnapshotData.RedemptionSnap,
        childIdRemap: [UUID: UUID], rewardIdRemap: [UUID: UUID]
    ) -> FamilySnapshotData.RedemptionSnap {
        FamilySnapshotData.RedemptionSnap(
            id: r.id,
            childId: r.childId.map { childIdRemap[$0] ?? $0 },
            rewardId: r.rewardId.map { rewardIdRemap[$0] ?? $0 },
            rewardTitle: r.rewardTitle,
            pointsSpent: r.pointsSpent, status: r.status,
            requestedAt: r.requestedAt, decidedAt: r.decidedAt, updatedAt: r.updatedAt
        )
    }

    private static func replacingCollections(
        of child: FamilySnapshotData.ChildSnap,
        assignments: [FamilySnapshotData.AssignmentSnap],
        growthRecords: [FamilySnapshotData.GrowthSnap],
        id: UUID?
    ) -> FamilySnapshotData.ChildSnap {
        FamilySnapshotData.ChildSnap(
            id: id, name: child.name, avatarName: child.avatarName,
            currentStars: child.currentStars, totalStarsEarned: child.totalStarsEarned,
            currentStreak: child.currentStreak, longestStreak: child.longestStreak,
            assignments: assignments,
            updatedAt: child.updatedAt, streakUpdatedAt: child.streakUpdatedAt,
            starsUpdatedAt: child.starsUpdatedAt,
            lastCompletedDate: child.lastCompletedDate,
            lastDailyBonusDate: child.lastDailyBonusDate,
            lastDailyBonusAmount: child.lastDailyBonusAmount,
            bonusHistory: child.bonusHistory, birthDate: child.birthDate,
            gender: child.gender, growthRecords: growthRecords
        )
    }

    private static func withUpdatedAt(
        _ child: FamilySnapshotData.ChildSnap, _ updatedAt: Date
    ) -> FamilySnapshotData.ChildSnap {
        FamilySnapshotData.ChildSnap(
            id: child.id, name: child.name, avatarName: child.avatarName,
            currentStars: child.currentStars, totalStarsEarned: child.totalStarsEarned,
            currentStreak: child.currentStreak, longestStreak: child.longestStreak,
            assignments: child.assignments,
            updatedAt: updatedAt, streakUpdatedAt: child.streakUpdatedAt,
            starsUpdatedAt: child.starsUpdatedAt,
            lastCompletedDate: child.lastCompletedDate,
            lastDailyBonusDate: child.lastDailyBonusDate,
            lastDailyBonusAmount: child.lastDailyBonusAmount,
            bonusHistory: child.bonusHistory, birthDate: child.birthDate,
            gender: child.gender, growthRecords: child.growthRecords
        )
    }

    // MARK: WP2 — clocks & verdicts

    /// 刪除標記的判定結果（小孩 profile）。
    enum ProfileVerdict {
        case dies
        /// 活下來；帶的是要寫進 merged 的版本（可能把活動時間帶進 updatedAt）。
        case lives(FamilySnapshotData.ChildSnap)
    }

    /// Snapshot timestamps travel as whole seconds (`.iso8601` truncates);
    /// compare in the same unit so a local full-precision value and its own
    /// round-tripped copy never disagree.
    static func wholeSeconds(_ date: Date) -> TimeInterval {
        date.timeIntervalSinceReferenceDate.rounded(.down)
    }

    /// WP2（稽核 snapshot A3／destructive A5／mirror A6）：這個小孩最近一次「有人動過」
    /// 的時間。只算使用者的動作：profile／星星／連續天數時鐘、成長紀錄、約定、兌換，
    /// 以及任務的**提交與審核時間**——不看 instance.updatedAt：每天自動產生的待辦與
    /// 七天自動過期也會寫它，算進來的話刪掉的小孩每天都會被自己的排程復活。
    /// `extra`：快照帶不到的本機活動（這台的日記時間）。
    static func childActivityClock(
        _ child: FamilySnapshotData.ChildSnap,
        in snap: FamilySnapshotData,
        extra: Date?
    ) -> Date {
        var latest = [child.updatedAt, child.starsUpdatedAt, child.streakUpdatedAt, extra]
            .compactMap { $0 }.max() ?? distantPast
        func bump(_ date: Date?) {
            if let date, date > latest { latest = date }
        }
        for g in child.growthRecords ?? [] { bump(g.updatedAt) }
        guard let cid = child.id else { return latest }
        let assignmentIds = Set(child.assignments.compactMap(\.id))
        for i in snap.instances ?? [] {
            let belongs = i.childId == cid || (i.assignmentId.map { assignmentIds.contains($0) } ?? false)
            guard belongs else { continue }
            bump(i.submittedAt)
            bump(i.reviewedAt)
        }
        for p in snap.penalties ?? [] where p.childId == cid {
            bump(p.createdAt)
            bump(p.updatedAt)
        }
        for r in snap.redemptions ?? [] where r.childId == cid {
            bump(r.requestedAt)
            bump(r.decidedAt)
        }
        return latest
    }

    /// WP2（稽核 snapshot A7）：同一個 instance 兩邊狀態不同時誰贏。
    ///
    /// 基本規則是 `mergeRank`（進度較深者贏，同 rank 比 updatedAt）。例外是「一邊還是
    /// submitted、另一邊是對**同一次提交**的裁決（rejected，或補救任務被撤銷的 expired）」：
    /// rank 會讓 submitted 蓋掉退回（家長按退回、同步抓回雲端的 submitted、退回就被改回來）。
    /// 這一對改比兩邊帶的 `submittedAt`——裁決那一邊保留了它審的那次提交時間，所以
    /// 兩個值都來自同一台（小孩那台）的時鐘，不受兩台時鐘誤差影響：
    ///   * submitted 那邊的 submittedAt 晚一秒以上 → 那是退回後**重新提交** → submitted 贏；
    ///   * 否則（同一次提交；快照只到秒，差距在一秒內）→ 裁決贏。
    /// 裁決那邊沒有 submittedAt 時：rejected 改比「審核時間」與「提交時間」（跨裝置時鐘，
    /// 退而求其次）；expired 沒有 submittedAt ＝ 從沒交過就被自動過期的待辦，小孩真的交了
    /// 就算數，維持 rank（submitted 贏）。
    static func instanceWinner(
        local l: FamilySnapshotData.InstanceSnap,
        remote r: FamilySnapshotData.InstanceSnap
    ) -> FamilySnapshotData.InstanceSnap {
        let lStatus = TaskStatus(rawValue: l.status) ?? .pending
        let rStatus = TaskStatus(rawValue: r.status) ?? .pending
        if let verdictWins = submissionVerdictWins(
            local: (l, lStatus), remote: (r, rStatus)
        ) {
            return verdictWins ? (lStatus == .submitted ? r : l) : (lStatus == .submitted ? l : r)
        }
        if lStatus.mergeRank != rStatus.mergeRank {
            return rStatus.mergeRank > lStatus.mergeRank ? r : l
        }
        return (r.updatedAt ?? distantPast) > (l.updatedAt ?? distantPast) ? r : l
    }

    /// nil ＝ 不是「submitted 對上裁決」這一對（照 rank）；true ＝ 裁決贏；false ＝ submitted 贏。
    private static func submissionVerdictWins(
        local: (snap: FamilySnapshotData.InstanceSnap, status: TaskStatus),
        remote: (snap: FamilySnapshotData.InstanceSnap, status: TaskStatus)
    ) -> Bool? {
        let submitted: FamilySnapshotData.InstanceSnap
        let verdict: (snap: FamilySnapshotData.InstanceSnap, status: TaskStatus)
        switch (local.status, remote.status) {
        case (.submitted, .rejected), (.submitted, .expired):
            submitted = local.snap
            verdict = remote
        case (.rejected, .submitted), (.expired, .submitted):
            submitted = remote.snap
            verdict = local
        default:
            return nil
        }
        if let judged = verdict.snap.submittedAt {
            // 同一台時鐘的兩個值：晚一秒以上才是重新提交。
            let resubmitted = submitted.submittedAt.map { $0.timeIntervalSince(judged) >= 1 } ?? false
            return !resubmitted
        }
        switch verdict.status {
        case .rejected:
            let decidedAt = verdict.snap.reviewedAt ?? verdict.snap.updatedAt ?? distantPast
            let submittedAt = submitted.submittedAt ?? submitted.updatedAt ?? distantPast
            return wholeSeconds(decidedAt) >= wholeSeconds(submittedAt)
        default:
            return nil
        }
    }

    // MARK: Generic multi-pass pairing (id, then builtinKey, then fallback)

    private static func pairEntities<S>(
        local: [S], remote: [S],
        idOf: (S) -> UUID?,
        builtinKeyOf: (S) -> String? = { _ in nil },
        fallbackKeyOf: (S) -> String?
    ) -> (both: [(local: S, remote: S)], localOnly: [S], remoteOnly: [S]) {
        var localUsed = [Bool](repeating: false, count: local.count)
        var remoteUsed = [Bool](repeating: false, count: remote.count)
        var both: [(local: S, remote: S)] = []

        // Pass 1: exact id match.
        var remoteIndexById: [UUID: Int] = [:]
        for (i, r) in remote.enumerated() {
            if let id = idOf(r), remoteIndexById[id] == nil { remoteIndexById[id] = i }
        }
        for (li, l) in local.enumerated() {
            guard let id = idOf(l), let ri = remoteIndexById[id], !remoteUsed[ri] else { continue }
            localUsed[li] = true
            remoteUsed[ri] = true
            both.append((l, remote[ri]))
        }

        // One-to-one key pairing in encounter order, shared by passes 2–3.
        func pairRemaining(byKey keyOf: (S) -> String?) {
            var remoteIndexByKey: [String: [Int]] = [:]
            for (i, r) in remote.enumerated() where !remoteUsed[i] {
                if let key = keyOf(r) { remoteIndexByKey[key, default: []].append(i) }
            }
            for (li, l) in local.enumerated() where !localUsed[li] {
                guard let key = keyOf(l), var queue = remoteIndexByKey[key] else { continue }
                while let ri = queue.first {
                    queue.removeFirst()
                    if !remoteUsed[ri] {
                        localUsed[li] = true
                        remoteUsed[ri] = true
                        both.append((l, remote[ri]))
                        break
                    }
                }
                remoteIndexByKey[key] = queue
            }
        }

        // Pass 2 (1.10): stable builtinKey — two seeds of the same built-in
        // align even when their titles differ (localized seeding). Runs as
        // its OWN pass, not folded into the fallback key: a pre-1.10 side
        // (nil keys throughout) must still title-match a 1.10 side during
        // the zh-only transition window — a combined "key ?? title" key
        // would break exactly that pairing.
        pairRemaining(byKey: builtinKeyOf)

        // Pass 3: fallback key (title/name/order/template-ref) for the rest —
        // parent-created items (builtinKey == nil) behave exactly as before.
        pairRemaining(byKey: fallbackKeyOf)

        let localOnly = local.indices.filter { !localUsed[$0] }.map { local[$0] }
        let remoteOnly = remote.indices.filter { !remoteUsed[$0] }.map { remote[$0] }
        return (both, localOnly, remoteOnly)
    }
}

// MARK: - Apply (resolution → SwiftData)

extension SnapshotMergeService {

    /// Convenience entry: exports the family's current local state, merges
    /// `remote` into it, applies the resolution to the store, and reports
    /// whether local held content the remote lacked (callers use this to
    /// decide on pushing the merged state back up).
    ///
    /// Unit tests target the pure `merge(local:remote:)` directly — this
    /// wrapper only adds the export/apply plumbing.
    ///
    /// WP2 two-stage child deletion (audit snapshot A3 / destructive A5 /
    /// mirror A6): children waiting in `PendingChildDeletions` stay out of the
    /// local snapshot (so they are neither re-uploaded nor re-sentenced);
    /// children this merge sentences join them instead of being deleted; and a
    /// pending child that comes back in the merged result (another device
    /// kept or restored it) leaves the list and shows again. The list is only
    /// written after `apply` saved.
    ///
    /// 1.17 第 6a 個 PR：本體搬到 `mergeRemoteChain`，這裡只是**單元素包裝**——
    /// `mergeRemote(r)` 與 `mergeRemoteChain([r])` 逐位元等價（`foldingChain` 對單一 remote
    /// 就是 `merge(local:remote:localActivity:)` 本身；`MergeSemanticsTests` 另外把 1.16 的
    /// 四行本體原樣抄一份當第二個獨立來源，比對 store 狀態與待決清單）。
    @MainActor
    @discardableResult
    static func mergeRemote(
        _ remote: FamilySnapshotData,
        into family: Family,
        context: ModelContext,
        pendingDefaults: UserDefaults = .standard
    ) throws -> Bool {
        try mergeRemoteChain([remote], into: family, context: context, pendingDefaults: pendingDefaults)
    }

    /// 1.17 第 6a 個 PR（SYNC_PR6A_DESIGN.md §4.4）：canonical ＋ N 位成員的快照**依序疊好、
    /// 最後只 apply 一次**（5b 之後第三個動到合併引擎的入口）。
    ///
    ///     local ← 匯出（扣掉 PendingChildDeletions）
    ///     res   ← merge(local, r1, localActivity: 這台的日記時間)
    ///     for ri in r2…rn:
    ///         res ← merge(res.merged, ri, localActivity: 同一份)   ← 上一折的 merged 當新的 local
    ///         各 delete*／deactivate* 集合取聯集
    ///     apply(res) 一次；PendingChildDeletions 的收尾和 mergeRemote 完全一樣
    ///
    /// `localActivity`（這台的日記時間）**每一折都傳**：只有小孩標記的仲裁讀它
    /// （`childActivityClock`），漏傳會讓「只有日記有活動」的小孩被成員的舊標記殺掉。
    /// 空鏈＝什麼都不做（回 false）。
    @MainActor
    @discardableResult
    static func mergeRemoteChain(
        _ remotes: [FamilySnapshotData],
        into family: Family,
        context: ModelContext,
        pendingDefaults: UserDefaults = .standard
    ) throws -> Bool {
        guard !remotes.isEmpty else { return false }
        let profiles = family.profiles ?? []
        let pending = PendingChildDeletions.ids(in: pendingDefaults)
        let visible = profiles.filter { !pending.contains($0.id) }
        let localSnapshot = FamilySnapshotData(from: family, profiles: visible, hiddenChildIds: [])
        let resolution = foldingChain(
            local: localSnapshot, remotes: remotes,
            localActivity: localDiaryActivity(of: visible)
        )
        let mergedIds = Set(resolution.merged.children.compactMap(\.id))
        let stillPending = pending.subtracting(mergedIds).union(resolution.deleteProfileIds)
        try apply(resolution, to: family, context: context, hiddenChildIds: stillPending)
        let existing = Set(((try? context.fetch(FetchDescriptor<UserProfile>())) ?? []).map(\.id))
        PendingChildDeletions.replace(with: stillPending.intersection(existing), in: pendingDefaults)
        return resolution.hasLocalOnlyContent
    }

    /// `mergeRemoteChain` 的純函式部分：把 `remotes` 依序折進 `local`。
    ///
    /// * 只有一個 remote 時**就是** `merge(local:remote:localActivity:)`，不多做任何事
    ///   （1.16 行為的保證靠這一行）。
    /// * 兩個以上：上一折的 `merged` 當下一折的 `local`，`localActivity` 每一折照傳；
    ///   `hasLocalOnlyContent` 取或、各 delete*／deactivate* 集合取聯集，**再扣掉最後仍在
    ///   `merged` 裡的實體**——第 k 折被標記判死、第 k+1 折又被「刪除之後才編輯」的那一版
    ///   復活的實體，不能留在判死集合裡（留著的話 `apply` 會把本機那一列刪掉／停用／停在
    ///   parked，再依 `merged` 插一列同 id 的新列）。單一折沒有這種情況：判死的一定不在
    ///   `merged` 裡，所以這一步對單一 remote 是恆等，但為了逐位元等價仍然直接早退。
    static func foldingChain(
        local: FamilySnapshotData,
        remotes: [FamilySnapshotData],
        localActivity: [UUID: Date]
    ) -> MergeResolution {
        precondition(!remotes.isEmpty, "mergeRemoteChain 至少要有一個 remote")
        var resolution = merge(local: local, remote: remotes[0], localActivity: localActivity)
        guard remotes.count > 1 else { return resolution }
        for remote in remotes.dropFirst() {
            let next = merge(local: resolution.merged, remote: remote, localActivity: localActivity)
            resolution.merged = next.merged
            resolution.hasLocalOnlyContent = resolution.hasLocalOnlyContent || next.hasLocalOnlyContent
            resolution.deactivateTemplateIds.formUnion(next.deactivateTemplateIds)
            resolution.deactivateRewardIds.formUnion(next.deactivateRewardIds)
            resolution.deactivateAssignmentIds.formUnion(next.deactivateAssignmentIds)
            resolution.deleteProfileIds.formUnion(next.deleteProfileIds)
            resolution.deleteLevelIds.formUnion(next.deleteLevelIds)
            resolution.deleteGrowthRecordIds.formUnion(next.deleteGrowthRecordIds)
            resolution.deletePenaltyIds.formUnion(next.deletePenaltyIds)
            resolution.deleteRedemptionIds.formUnion(next.deleteRedemptionIds)
        }
        let merged = resolution.merged
        resolution.deactivateTemplateIds.subtract(merged.taskTemplates.compactMap(\.id))
        resolution.deactivateRewardIds.subtract(merged.rewards.compactMap(\.id))
        resolution.deactivateAssignmentIds.subtract(merged.children.flatMap { $0.assignments.compactMap(\.id) })
        resolution.deleteProfileIds.subtract(merged.children.compactMap(\.id))
        resolution.deleteLevelIds.subtract(merged.levelDefinitions.compactMap(\.id))
        resolution.deleteGrowthRecordIds.subtract(merged.children.flatMap { ($0.growthRecords ?? []).map(\.id) })
        resolution.deletePenaltyIds.subtract((merged.penalties ?? []).map(\.id))
        resolution.deleteRedemptionIds.subtract((merged.redemptions ?? []).map(\.id))
        return resolution
    }

    /// 1.17 §6.2 第 3 步：以建立者的 canonical 快照覆蓋本機（`.canonicalWins` 的
    /// 唯一入口）。寫法比照 `mergeRemote`，差別只有兩個：
    /// * `mode: .canonicalWins`；
    /// * **不寫 `PendingChildDeletions`**——`deleteProfileIds` 恆空，等家長決定的
    ///   小孩不會因為這一步而增減，少一個副作用。`hiddenChildIds` 仍然照
    ///   `mergeRemote` 的算法扣掉「merged 裡還在的小孩」，否則那些小孩會被當成
    ///   parked、認領不到本機那一列，`apply` 就會多建一列重複的小孩。
    ///
    /// 沒有回傳值：canonicalWins 的 `hasLocalOnlyContent` 恆為 false，這一步結束後
    /// 沒有任何東西要上傳。
    @MainActor
    static func applyCanonicalWins(
        _ canonical: FamilySnapshotData,
        to family: Family,
        context: ModelContext,
        pendingDefaults: UserDefaults = .standard
    ) throws {
        let profiles = family.profiles ?? []
        let pending = PendingChildDeletions.ids(in: pendingDefaults)
        let visible = profiles.filter { !pending.contains($0.id) }
        let localSnapshot = FamilySnapshotData(from: family, profiles: visible, hiddenChildIds: [])
        let resolution = merge(local: localSnapshot, remote: canonical, mode: .canonicalWins)
        let mergedIds = Set(resolution.merged.children.compactMap(\.id))
        try apply(
            resolution, to: family, context: context,
            hiddenChildIds: pending.subtracting(mergedIds)
        )
    }

    /// WP2：退回原因跟著狀態走——不是 rejected 就清掉（本機重交／改判通過也是這樣清）；
    /// rejected 而快照帶 nil（舊版寫的，不知道原因）就留著本機的值。
    @MainActor
    static func applyRejectionReason(_ snap: FamilySnapshotData.InstanceSnap, to instance: TaskInstance) {
        guard snap.status == TaskStatus.rejected.rawValue else {
            instance.rejectionReason = nil
            return
        }
        guard let reason = snap.rejectionReason else { return }
        instance.rejectionReason = reason.isEmpty ? nil : reason
    }

    /// Latest diary time per child on this device (diaries are private to the
    /// Apple ID's mirror and never enter the snapshot, so the merge cannot see
    /// them). Reads row metadata only — no externalStorage blob is touched.
    @MainActor
    static func localDiaryActivity(of profiles: [UserProfile]) -> [UUID: Date] {
        var result: [UUID: Date] = [:]
        for child in profiles where child.role == .child {
            let latest = (child.diaryEntries ?? []).map { max($0.createdAt, $0.updatedAt) }.max()
            if let latest { result[child.id] = latest }
        }
        return result
    }

    /// Converges the local store onto `resolution.merged`. Never deletes a
    /// TaskInstance; deletions of other kinds happen only for entities the
    /// merge explicitly sentenced (tombstone arbitration). Child profiles are
    /// never deleted here (WP2): `hiddenChildIds` (pending decisions,
    /// including this merge's `deleteProfileIds`) are left untouched and are
    /// never claimed by a same-name snapshot child.
    @MainActor
    static func apply(
        _ resolution: MergeResolution,
        to family: Family,
        context: ModelContext,
        hiddenChildIds: Set<UUID> = []
    ) throws {
        let merged = resolution.merged

        if !merged.familyName.isEmpty {
            family.name = merged.familyName
        }
        // NOTE: the parent PIN is deliberately never applied from a snapshot
        // (and since S2.1.1 the wire format doesn't even carry it — PIN
        // fields in old v2/v3 snapshots are dropped at decode).

        // 1.9 agreement settings — only when the merged snapshot carries a
        // decided value (nil = no device ever touched them; keep local
        // defaults untouched).
        if let clock = merged.penaltySettingsUpdatedAt {
            if let enabled = merged.penaltyCapEnabled { family.dailyPenaltyCapEnabled = enabled }
            if let cap = merged.penaltyCap { family.dailyPenaltyCap = cap }
            family.penaltySettingsUpdatedAt = clock
        }

        // 1.16 旅行共享欄位——整組寫回，只在 merged 帶值時（全 nil = 沒有任何
        // 裝置建過共享；本機若有值，merge 規則保證 merged 也有值，不會被清掉）。
        let travelShare = TravelShareClaim(merged)
        if travelShare.isPresent {
            family.travelShareURL = travelShare.url
            family.travelShareUpdatedAt = travelShare.updatedAt
            family.travelShareGeneration = travelShare.generation
            family.travelOwnerRecordName = travelShare.ownerRecordName
        }

        family.setTombstones((merged.tombstones ?? []).map {
            Tombstone(id: $0.id, kind: $0.kind, deletedAt: $0.deletedAt)
        })

        // ---- Levels ------------------------------------------------------
        var localLevels = family.levelDefinitions ?? []
        for id in resolution.deleteLevelIds {
            if let victim = localLevels.first(where: { $0.id == id }) {
                context.delete(victim)
                localLevels.removeAll { $0 === victim }
            }
        }
        do {
            let claimedIds = Set(merged.levelDefinitions.compactMap(\.id))
            var claimed = Set<ObjectIdentifier>()
            for snap in merged.levelDefinitions {
                let target = localLevels.first(where: { snap.id != nil && $0.id == snap.id })
                    ?? localLevels.first(where: {
                        !claimed.contains(ObjectIdentifier($0)) && !claimedIds.contains($0.id)
                            && $0.builtinKey != nil && $0.builtinKey == snap.builtinKey
                    })
                    ?? localLevels.first(where: {
                        !claimed.contains(ObjectIdentifier($0)) && !claimedIds.contains($0.id) && $0.order == snap.order
                    })
                let level: LevelDefinition
                if let target {
                    level = target
                } else {
                    level = LevelDefinition(
                        family: family, order: snap.order, name: snap.name,
                        requiredStars: snap.requiredStars, iconName: snap.iconName,
                        builtinKey: snap.builtinKey
                    )
                    context.insert(level)
                    localLevels.append(level)
                }
                claimed.insert(ObjectIdentifier(level))
                if let id = snap.id { level.id = id }
                level.order = snap.order
                level.name = snap.name
                level.requiredStars = snap.requiredStars
                level.iconName = snap.iconName
                // Non-nil wins: a key-less snap (pre-1.10 device) must not
                // strip a locally backfilled key.
                if let key = snap.builtinKey { level.builtinKey = key }
                level.updatedAt = snap.updatedAt ?? .distantPast
            }
        }

        // ---- Templates -----------------------------------------------------
        var localTemplates = family.taskTemplates ?? []
        for id in resolution.deactivateTemplateIds {
            if let victim = localTemplates.first(where: { $0.id == id }) {
                victim.isActive = false
            }
        }
        var templatesById: [UUID: TaskTemplate] = [:]
        do {
            let claimedIds = Set(merged.taskTemplates.compactMap(\.id))
            var claimed = Set<ObjectIdentifier>()
            for snap in merged.taskTemplates {
                // Claim order mirrors the merge pairing: id, then stable
                // builtinKey (cross-language), then title (pre-1.10 rows).
                let target = localTemplates.first(where: { snap.id != nil && $0.id == snap.id })
                    ?? localTemplates.first(where: {
                        !claimed.contains(ObjectIdentifier($0)) && !claimedIds.contains($0.id)
                            && $0.builtinKey != nil && $0.builtinKey == snap.builtinKey
                    })
                    ?? localTemplates.first(where: {
                        !claimed.contains(ObjectIdentifier($0)) && !claimedIds.contains($0.id) && $0.title == snap.title
                    })
                let template: TaskTemplate
                if let target {
                    template = target
                } else {
                    template = TaskTemplate(
                        family: family, title: snap.title,
                        taskDescription: snap.taskDescription, iconName: snap.iconName,
                        category: TaskCategory(rawValue: snap.category) ?? .chores,
                        difficulty: Difficulty(rawValue: snap.difficulty) ?? .easy,
                        requiresProof: snap.requiresProof,
                        sortOrder: snap.sortOrder ?? 0,
                        builtinKey: snap.builtinKey
                    )
                    context.insert(template)
                    localTemplates.append(template)
                }
                claimed.insert(ObjectIdentifier(template))
                if let id = snap.id { template.id = id }
                template.title = snap.title
                template.taskDescription = snap.taskDescription
                template.iconName = snap.iconName
                template.category = TaskCategory(rawValue: snap.category) ?? .chores
                template.difficulty = Difficulty(rawValue: snap.difficulty) ?? .easy
                template.pointValue = snap.pointValue
                template.requiresProof = snap.requiresProof
                template.sortOrder = snap.sortOrder ?? 0
                template.isActive = true
                // Non-nil wins: a key-less snap (pre-1.10 device) must not
                // strip a locally backfilled key.
                if let key = snap.builtinKey { template.builtinKey = key }
                template.updatedAt = snap.updatedAt ?? .distantPast
                templatesById[template.id] = template
            }
        }

        // ---- Rewards ---------------------------------------------------------
        var localRewards = family.rewards ?? []
        for id in resolution.deactivateRewardIds {
            if let victim = localRewards.first(where: { $0.id == id }) {
                victim.isActive = false
            }
        }
        var rewardsById: [UUID: Reward] = [:]
        do {
            let claimedIds = Set(merged.rewards.compactMap(\.id))
            var claimed = Set<ObjectIdentifier>()
            for snap in merged.rewards {
                // Claim order mirrors the merge pairing: id → builtinKey →
                // title (see the templates block above).
                let target = localRewards.first(where: { snap.id != nil && $0.id == snap.id })
                    ?? localRewards.first(where: {
                        !claimed.contains(ObjectIdentifier($0)) && !claimedIds.contains($0.id)
                            && $0.builtinKey != nil && $0.builtinKey == snap.builtinKey
                    })
                    ?? localRewards.first(where: {
                        !claimed.contains(ObjectIdentifier($0)) && !claimedIds.contains($0.id) && $0.title == snap.title
                    })
                let reward: Reward
                if let target {
                    reward = target
                } else {
                    reward = Reward(
                        family: family, title: snap.title,
                        rewardDescription: snap.rewardDescription, iconName: snap.iconName,
                        cost: snap.cost, tier: RewardTier(rawValue: snap.tier) ?? .small,
                        sortOrder: snap.sortOrder ?? 0,
                        builtinKey: snap.builtinKey
                    )
                    context.insert(reward)
                    localRewards.append(reward)
                }
                claimed.insert(ObjectIdentifier(reward))
                if let id = snap.id { reward.id = id }
                reward.title = snap.title
                reward.rewardDescription = snap.rewardDescription
                reward.iconName = snap.iconName
                reward.cost = snap.cost
                reward.tier = RewardTier(rawValue: snap.tier) ?? .small
                reward.sortOrder = snap.sortOrder ?? 0
                reward.isActive = true
                // Non-nil wins — see the templates block above.
                if let key = snap.builtinKey { reward.builtinKey = key }
                reward.updatedAt = snap.updatedAt ?? .distantPast
                rewardsById[reward.id] = reward
            }
        }

        // ---- Children + streaks + assignments --------------------------------
        // Assignment snaps carry only templateTitle (wire format predates
        // builtinKey); map the merged snapshot's titles onto keys so the
        // template-resolution fallbacks below can align by builtinKey when
        // local titles are in a different language.
        let mergedTemplateKeyByTitle: [String: String] = Dictionary(
            merged.taskTemplates.compactMap { snap in snap.builtinKey.map { (snap.title, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        // WP2: sentenced / pending children are parked, not deleted — and kept
        // out of the claim pool so a re-created same-name child from the other
        // device gets its own row instead of inheriting this one's diaries.
        // 1.17.6 A-P1-1: merge no longer name-pairs a row its own tombstone
        // kills, so such a row lands in `deleteProfileIds` and this same
        // exclusion keeps the name-claim below from rewriting its id.
        let parked = hiddenChildIds.union(resolution.deleteProfileIds)
        var localChildren = (family.profiles ?? []).filter { $0.role == .child && !parked.contains($0.id) }
        var childrenById: [UUID: UserProfile] = [:]
        var assignmentsById: [UUID: TaskAssignment] = [:]
        do {
            let claimedIds = Set(merged.children.compactMap(\.id))
            var claimed = Set<ObjectIdentifier>()
            // 1.17.4 D0：同一個 snap id 只認領一次（merged 理論上已收成一筆；舊路徑或呼叫端直接給的 resolution
            // 若還有第二筆，不能再覆寫已認領的列）。本機同 id 多列時寫進 `ChildSnapCollapse` 優先的那一列——
            // 和匯出取同一列，下一輪匯出才會是剛寫進去的值。
            var claimedSnapIds = Set<UUID>()
            for snap in merged.children {
                if let id = snap.id {
                    if claimedSnapIds.contains(id) { continue }
                    claimedSnapIds.insert(id)
                }
                let target = ChildSnapCollapse.preferredRow(localChildren.filter { snap.id != nil && $0.id == snap.id })
                    ?? localChildren.first(where: {
                        !claimed.contains(ObjectIdentifier($0)) && !claimedIds.contains($0.id) && $0.name == snap.name
                    })
                let child: UserProfile
                if let target {
                    child = target
                } else {
                    child = UserProfile(
                        family: family, name: snap.name,
                        role: .child, avatarName: snap.avatarName
                    )
                    context.insert(child)
                    localChildren.append(child)
                }
                claimed.insert(ObjectIdentifier(child))
                if let id = snap.id { child.id = id }
                child.name = snap.name
                child.avatarName = snap.avatarName
                if let birthDate = snap.birthDate { child.birthDate = birthDate }
                // Same nil-guard as birthDate: a snapshot nil (old client /
                // never set) must not erase a locally-set gender.
                if let gender = snap.gender { child.gender = gender }
                child.currentStars = snap.currentStars
                child.totalStarsEarned = snap.totalStarsEarned
                child.updatedAt = snap.updatedAt ?? .distantPast
                // Stars-group clock travels with the stars values (B1). nil
                // stays nil — merge then loses to any side that has a real
                // clock, and only falls back to updatedAt against another nil
                // (`ChildStarsClock`, 1.17.6 A-P1-2). A `.distantPast`
                // sentinel counts as "no clock" and never falls back to
                // updatedAt, so it never beats a local row; it is written here
                // only when the local side ties it (also a sentinel, or nil
                // clock with no updatedAt) or the child is new to this device.
                child.starsUpdatedAt = snap.starsUpdatedAt

                let streak: StreakRecord
                if let existing = child.streakRecord {
                    streak = existing
                } else {
                    streak = StreakRecord(child: child)
                    context.insert(streak)
                }
                streak.currentStreak = snap.currentStreak
                streak.longestStreak = snap.longestStreak
                if let v = snap.lastCompletedDate { streak.lastCompletedDate = v }
                if let v = snap.lastDailyBonusDate { streak.lastDailyBonusDate = v }
                if let v = snap.lastDailyBonusAmount { streak.lastDailyBonusAmount = v }
                if let v = snap.bonusHistory { streak.bonusHistory = v }
                streak.updatedAt = snap.streakUpdatedAt ?? .distantPast

                // Growth records: tombstone victims first, then upsert by id.
                var localGrowth = child.growthRecords ?? []
                for gid in resolution.deleteGrowthRecordIds {
                    if let victim = localGrowth.first(where: { $0.id == gid }) {
                        context.delete(victim)
                        localGrowth.removeAll { $0 === victim }
                    }
                }
                for gSnap in snap.growthRecords ?? [] {
                    let record: GrowthRecord
                    if let existing = localGrowth.first(where: { $0.id == gSnap.id }) {
                        record = existing
                    } else {
                        record = GrowthRecord(child: child, date: gSnap.date)
                        record.id = gSnap.id
                        context.insert(record)
                        localGrowth.append(record)
                    }
                    record.date = gSnap.date
                    record.heightCm = gSnap.heightCm
                    record.weightKg = gSnap.weightKg
                    record.note = gSnap.note
                    record.updatedAt = gSnap.updatedAt ?? .distantPast
                }

                childrenById[child.id] = child

                // Assignments of this child.
                var localAssignments = child.assignments ?? []
                for aid in resolution.deactivateAssignmentIds {
                    if let victim = localAssignments.first(where: { $0.id == aid }) {
                        victim.isActive = false
                    }
                }
                let claimedAssignmentIds = Set(snap.assignments.compactMap(\.id))
                var claimedAssignments = Set<ObjectIdentifier>()
                for asnSnap in snap.assignments {
                    // builtinKey of the template this assignment refers to,
                    // resolved via the merged snapshot's title→key map.
                    let snapTemplateKey = mergedTemplateKeyByTitle[asnSnap.templateTitle]
                    let templateRef: TaskTemplate? = asnSnap.templateId.flatMap { templatesById[$0] }
                        ?? localTemplates.first(where: {
                            $0.isActive && ($0.title == asnSnap.templateTitle
                                || (snapTemplateKey != nil && $0.builtinKey == snapTemplateKey))
                        })
                    let targetAssignment = localAssignments.first(where: { asnSnap.id != nil && $0.id == asnSnap.id })
                        ?? localAssignments.first(where: { candidate in
                            guard !claimedAssignments.contains(ObjectIdentifier(candidate)),
                                  !claimedAssignmentIds.contains(candidate.id) else { return false }
                            if let tid = asnSnap.templateId { return candidate.template?.id == tid }
                            return candidate.template?.title == asnSnap.templateTitle
                                || (snapTemplateKey != nil && candidate.template?.builtinKey == snapTemplateKey)
                        })
                    let assignment: TaskAssignment
                    if let targetAssignment {
                        assignment = targetAssignment
                    } else {
                        // Without a resolvable template a new assignment would
                        // dangle — skip; the next sync round (after templates
                        // land) picks it up.
                        guard let templateRef else { continue }
                        assignment = TaskAssignment(
                            template: templateRef, assignedTo: child,
                            recurrenceRule: RecurrenceRule.decode(asnSnap.recurrenceRule)
                        )
                        context.insert(assignment)
                        localAssignments.append(assignment)
                    }
                    claimedAssignments.insert(ObjectIdentifier(assignment))
                    if let id = asnSnap.id { assignment.id = id }
                    assignment.recurrenceRuleRaw = asnSnap.recurrenceRule
                    assignment.isActive = asnSnap.isActive
                    assignment.updatedAt = asnSnap.updatedAt ?? .distantPast
                    assignmentsById[assignment.id] = assignment
                }
            }
        }

        // ---- Task instances (upsert only — local history is never deleted) ---
        do {
            var instancesById: [UUID: TaskInstance] = [:]
            for assignment in assignmentsById.values {
                for instance in (assignment.instances ?? []) { instancesById[instance.id] = instance }
            }
            // Standalone makeup instances (1.9) live on the child, not on an
            // assignment — collect them too so cross-device status updates
            // hit the existing row instead of being skipped.
            for child in childrenById.values {
                for instance in (child.makeupInstances ?? []) { instancesById[instance.id] = instance }
            }
            for snap in merged.instances ?? [] {
                if let existing = instancesById[snap.id] {
                    existing.status = TaskStatus(rawValue: snap.status) ?? existing.status
                    existing.pointsAwarded = snap.pointsAwarded
                    existing.submittedAt = snap.submittedAt
                    existing.reviewedAt = snap.reviewedAt
                    existing.updatedAt = snap.updatedAt ?? .distantPast
                    applyRejectionReason(snap, to: existing)
                    if snap.isMakeup == true {
                        if let title = snap.makeupTitle { existing.makeupTitle = title }
                        if let points = snap.makeupPointValue { existing.makeupPointValue = points }
                    }
                } else if snap.isMakeup == true {
                    // Makeup instance from the other device: anchor on the
                    // owning child. Unresolvable child → skip; the next sync
                    // round (after profiles land) picks it up.
                    guard let cid = snap.childId, let child = childrenById[cid] else { continue }
                    let instance = TaskInstance(
                        makeupFor: child,
                        title: snap.makeupTitle ?? String(localized: "補救任務"),
                        pointValue: snap.makeupPointValue ?? 0,
                        date: snap.date
                    )
                    instance.id = snap.id
                    instance.status = TaskStatus(rawValue: snap.status) ?? .pending
                    instance.pointsAwarded = snap.pointsAwarded
                    instance.submittedAt = snap.submittedAt
                    instance.reviewedAt = snap.reviewedAt
                    instance.updatedAt = snap.updatedAt ?? .distantPast
                    applyRejectionReason(snap, to: instance)
                    context.insert(instance)
                } else {
                    guard let aid = snap.assignmentId, let assignment = assignmentsById[aid] else { continue }
                    let instance = TaskInstance(assignment: assignment, date: snap.date)
                    instance.id = snap.id
                    instance.status = TaskStatus(rawValue: snap.status) ?? .pending
                    instance.pointsAwarded = snap.pointsAwarded
                    instance.submittedAt = snap.submittedAt
                    instance.reviewedAt = snap.reviewedAt
                    instance.updatedAt = snap.updatedAt ?? .distantPast
                    applyRejectionReason(snap, to: instance)
                    context.insert(instance)
                }
            }
        }

        // ---- Redemptions -------------------------------------------------------
        do {
            var redemptionsById: [UUID: RewardRedemption] = [:]
            for child in childrenById.values {
                for redemption in (child.redemptions ?? []) { redemptionsById[redemption.id] = redemption }
            }
            // 5b：canonicalWins 捨棄「只有這台有」的兌換（§6.2「兌換照既有規則硬刪」）。
            // `.standard` 的集合恆為空——兌換沒有 tombstone kind，仲裁算不出輸家。
            for rid in resolution.deleteRedemptionIds {
                if let victim = redemptionsById[rid] {
                    context.delete(victim)
                    redemptionsById[rid] = nil
                }
            }
            for snap in merged.redemptions ?? [] {
                if let existing = redemptionsById[snap.id] {
                    existing.status = RedemptionStatus(rawValue: snap.status) ?? existing.status
                    existing.pointsSpent = snap.pointsSpent
                    existing.requestedAt = snap.requestedAt
                    existing.resolvedAt = snap.decidedAt
                    existing.updatedAt = snap.updatedAt ?? .distantPast
                    if existing.rewardTitleSnapshot == nil { existing.rewardTitleSnapshot = snap.rewardTitle }
                } else {
                    guard let cid = snap.childId, let child = childrenById[cid] else { continue }
                    let reward = snap.rewardId.flatMap { rewardsById[$0] }
                    let redemption: RewardRedemption
                    if let reward {
                        redemption = RewardRedemption(reward: reward, redeemedBy: child)
                    } else {
                        // Reward not resolvable locally — keep the history row;
                        // rewardTitleSnapshot preserves the label.
                        redemption = RewardRedemption(redeemedBy: child, rewardTitleSnapshot: snap.rewardTitle)
                    }
                    redemption.id = snap.id
                    redemption.status = RedemptionStatus(rawValue: snap.status) ?? .requested
                    redemption.pointsSpent = snap.pointsSpent
                    redemption.requestedAt = snap.requestedAt
                    redemption.resolvedAt = snap.decidedAt
                    redemption.updatedAt = snap.updatedAt ?? .distantPast
                    redemption.rewardTitleSnapshot = snap.rewardTitle
                    context.insert(redemption)
                }
            }
        }

        // ---- Achievements ------------------------------------------------------
        do {
            var achievementIds: Set<UUID> = []
            var childBadgeKeys: Set<String> = []
            for child in childrenById.values {
                for a in (child.achievements ?? []) {
                    achievementIds.insert(a.id)
                    childBadgeKeys.insert("\(child.id.uuidString)|\(a.badgeId)")
                }
            }
            for snap in merged.achievements ?? [] {
                guard !achievementIds.contains(snap.id),
                      let cid = snap.childId, let child = childrenById[cid],
                      !childBadgeKeys.contains("\(cid.uuidString)|\(snap.badgeId)") else { continue }
                let achievement = Achievement(child: child, badgeId: snap.badgeId)
                achievement.id = snap.id
                achievement.earnedAt = snap.earnedAt
                context.insert(achievement)
                childBadgeKeys.insert("\(cid.uuidString)|\(snap.badgeId)")
            }
        }

        // ---- Penalty records (1.9 約定) ----------------------------------------
        do {
            var penaltiesById: [UUID: PenaltyRecord] = [:]
            for child in childrenById.values {
                for record in (child.penaltyRecords ?? []) { penaltiesById[record.id] = record }
            }
            // Tombstone victims first (撤銷 on the other device).
            for pid in resolution.deletePenaltyIds {
                if let victim = penaltiesById[pid] {
                    context.delete(victim)
                    penaltiesById[pid] = nil
                }
            }
            for snap in merged.penalties ?? [] {
                if let existing = penaltiesById[snap.id] {
                    existing.reason = snap.reason
                    existing.stars = snap.stars
                    existing.redeemedStars = snap.redeemedStars
                    existing.makeupInstanceId = snap.makeupInstanceId
                    existing.makeupTitle = snap.makeupTitle ?? existing.makeupTitle
                    existing.status = snap.status
                    existing.createdAt = snap.createdAt
                    existing.updatedAt = snap.updatedAt ?? .distantPast
                } else {
                    guard let cid = snap.childId, let child = childrenById[cid] else { continue }
                    let record = PenaltyRecord(
                        child: child,
                        reason: snap.reason,
                        stars: snap.stars,
                        makeupInstanceId: snap.makeupInstanceId,
                        makeupTitle: snap.makeupTitle ?? ""
                    )
                    record.id = snap.id
                    record.redeemedStars = snap.redeemedStars
                    record.status = snap.status
                    record.createdAt = snap.createdAt
                    record.updatedAt = snap.updatedAt ?? .distantPast
                    context.insert(record)
                }
            }
        }

        do {
            try context.save()
        } catch {
            // B6: a failed save would otherwise leave every in-memory
            // mutation of this apply pass dangling in the context — a
            // half-applied merge visible to the UI and exportable by the
            // next sync. Discard all unsaved changes (SwiftData's
            // ModelContext.rollback() restores the last-saved state), then
            // rethrow so callers surface the error.
            context.rollback()
            throw error
        }
        // Post-merge convergence: retire instances of dead templates, then
        // regenerate/de-dup today's instances (also collapses same-day dups
        // that arrived from the other device under a different id).
        TaskSchedulerService.reconcileAssignments(in: context, for: family)
        TaskSchedulerService.generateTodaysTasks(in: context, for: family)
    }
}
