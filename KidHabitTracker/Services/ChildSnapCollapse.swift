import Foundation

// MARK: - 1.17.4 D0：同一個小孩 id 在快照裡只准出現一筆
//
// `UserProfile.id` 沒有 unique 約束：同一個 Apple ID 的裝置用代碼加入、私有庫鏡射、1.7 的「套用」都可能讓
// 同一個 id 在 store 裡有多列（設計 `DESIGN_dup_children_guard.md` 第 1 節 (a) M1–M6）。這些列一旦被匯出，
// 快照裡就有同 id 多筆：配對每個 id 只配一次、第二筆照樣進 merged，`apply` 依 id 認領時被後面那筆覆寫，
// 星星基準（`ServerBaseline`）也是後蓋前——取到舊副本，星星就退回舊值。
//
// 這裡是**唯一的規則**，四個套用點（匯出、`standardMerge` 配對前、`ServerDecodedSnapshot` 解碼後、`apply` 認領）
// 全部呼叫它，所以每台、每一條路徑取的都是同一筆。規則只看內容（不看列順序），各台算出同一個答案：
//
//   星星時鐘（`ChildStarsClock`：有真 starsUpdatedAt 的優先，同類再比時鐘；都沒有才比 updatedAt；
//   `.distantPast` 哨兵視同沒有時鐘且不看 updatedAt）最新 → 累積星星較大
//   → 指派數較多 → 先出現的那一筆
//
// 沒有 id 的（v2 舊快照）一律不動。**不刪任何本機列**：被略過的列與它的任務紀錄、兌換照舊留在本機，只是不匯出。
/// 1.17.6 A-P1-2：星星群組的仲裁鍵——**唯一的規則**，快照合併（`SnapshotMergeService.mergeChild`）、同 id 收斂
/// （`ChildSnapCollapse` 的快照版與本機列版）、重複家庭合併卡的預設星星列（`DuplicateFamilyDetector.defaultStarsRow`）
/// 全部用它：
///
///   兩側都有 starsUpdatedAt → 比 starsUpdatedAt
///   只有一側有             → 有的那一側贏，不看 profile 的 updatedAt
///   兩側都沒有             → 比 profile 的 updatedAt（再沒有＝distantPast）
///
/// 「有 starsUpdatedAt」指**真時鐘**。`starsUpdatedAt == .distantPast` 是寫入端的哨兵（`DeletionVault.childShell`／
/// `replacingStars`、`VaultRestoreBuilder.replacing`、`StarNeutralization.replacing`；線上格式也把它定義成「沒有時鐘」，
/// 見 `FamilyRecordExtras`），意思是「這份快照對星星一無所知」：它算**沒有時鐘**，而且時鐘固定是 `.distantPast`
/// （不退回 updatedAt），所以永遠不會贏過本機（對上本機也是哨兵或 nil＋nil updatedAt 時平手，平手留本機）。
/// 這樣除了「恰好一邊真時鐘、另一邊 nil 時鐘」那一格（真時鐘一律贏，A-P1-2）之外，結果與 1.17.6 前的舊公式
/// `starsUpdatedAt ?? updatedAt ?? .distantPast` 完全相同（`ChildSnapCollapseTests` 有等價性測試）。
///
/// profile 的 updatedAt 會被改頭像／生日／名字推新，所以只要有一側有真正的星星時鐘，就不能拿另一側的 profile 時間
/// 跟它比（否則從沒碰過星星的那一台改個頭像就帶著 0 顆星贏走整組）。排序鍵是全序（有沒有時鐘 → 時鐘），多筆互比
/// 也一致。鍵相等＝平手，交給呼叫端各自的平手規則（合併留本機；收斂往下比累積星星）。
struct ChildStarsClock: Comparable {
    let hasStarsClock: Bool
    let clock: Date

    init(starsUpdatedAt: Date?, updatedAt: Date?) {
        if let starsUpdatedAt, starsUpdatedAt != .distantPast {
            hasStarsClock = true
            clock = starsUpdatedAt
        } else if starsUpdatedAt == nil {
            hasStarsClock = false
            clock = updatedAt ?? .distantPast
        } else {
            // 哨兵（`.distantPast`）：殼層小孩／中和後的成員快照「對星星一無所知」。視同沒有時鐘，
            // 而且**不退回 updatedAt**——固定排在最後，永遠不贏本機（平手留本機）。
            hasStarsClock = false
            clock = .distantPast
        }
    }

    init(_ child: FamilySnapshotData.ChildSnap) {
        self.init(starsUpdatedAt: child.starsUpdatedAt, updatedAt: child.updatedAt)
    }

    init(_ row: UserProfile) {
        self.init(starsUpdatedAt: row.starsUpdatedAt, updatedAt: row.updatedAt)
    }

    static func < (a: ChildStarsClock, b: ChildStarsClock) -> Bool {
        if a.hasStarsClock != b.hasStarsClock { return !a.hasStarsClock }
        return a.clock < b.clock
    }
}

enum ChildSnapCollapse {

    /// 星星群組的仲裁鍵（同 `SnapshotMergeService` 星星群組的規則，1.17.6 起共用 `ChildStarsClock`）。
    static func starsClock(_ child: FamilySnapshotData.ChildSnap) -> ChildStarsClock {
        ChildStarsClock(child)
    }

    /// `a` 是否比 `b` 優先（平手回 false，呼叫端保留先出現的那一筆）。
    static func prefers(_ a: FamilySnapshotData.ChildSnap, over b: FamilySnapshotData.ChildSnap) -> Bool {
        let ca = starsClock(a), cb = starsClock(b)
        if ca != cb { return ca > cb }
        if a.totalStarsEarned != b.totalStarsEarned { return a.totalStarsEarned > b.totalStarsEarned }
        return a.assignments.count > b.assignments.count
    }

    /// 同 id 多筆時只留一筆（留在第一次出現的位置）。沒有 id 的照原樣保留。沒有重複時回傳原陣列。
    static func collapse(_ children: [FamilySnapshotData.ChildSnap]) -> [FamilySnapshotData.ChildSnap] {
        var best: [UUID: FamilySnapshotData.ChildSnap] = [:]
        var hasDuplicate = false
        for child in children {
            guard let id = child.id else { continue }
            if let kept = best[id] {
                hasDuplicate = true
                if prefers(child, over: kept) { best[id] = child }
            } else {
                best[id] = child
            }
        }
        guard hasDuplicate else { return children }
        var emitted = Set<UUID>()
        var result: [FamilySnapshotData.ChildSnap] = []
        for child in children {
            guard let id = child.id else {
                result.append(child)
                continue
            }
            guard !emitted.contains(id), let kept = best[id] else { continue }
            emitted.insert(id)
            result.append(kept)
        }
        return result
    }

    // MARK: 本機列（匯出與 apply 用同一條規則）

    static func starsClock(_ row: UserProfile) -> ChildStarsClock {
        ChildStarsClock(row)
    }

    /// 本機同 id 多列時優先的那一列：和快照同一條規則（星星時鐘 → 累積 → 指派數），再比 `createdAt` 早、id 字串
    /// （同 id 時永遠相等）——列順序不穩定，最後一層用 `createdAt` 讓結果決定性。
    static func prefers(_ a: UserProfile, over b: UserProfile) -> Bool {
        let ca = starsClock(a), cb = starsClock(b)
        if ca != cb { return ca > cb }
        if a.totalStarsEarned != b.totalStarsEarned { return a.totalStarsEarned > b.totalStarsEarned }
        let na = (a.assignments ?? []).count, nb = (b.assignments ?? []).count
        if na != nb { return na > nb }
        return a.createdAt < b.createdAt
    }

    /// 多列裡優先的那一列（空陣列＝nil）。
    static func preferredRow(_ rows: [UserProfile]) -> UserProfile? {
        var best: UserProfile?
        for row in rows {
            if let current = best {
                if prefers(row, over: current) { best = row }
            } else {
                best = row
            }
        }
        return best
    }

    /// 每個 id 只留一列（留在第一次出現的位置）。
    static func collapseRows(_ rows: [UserProfile]) -> [UserProfile] {
        var groups: [UUID: [UserProfile]] = [:]
        for row in rows { groups[row.id, default: []].append(row) }
        guard groups.values.contains(where: { $0.count > 1 }) else { return rows }
        var emitted = Set<UUID>()
        var result: [UserProfile] = []
        for row in rows where !emitted.contains(row.id) {
            emitted.insert(row.id)
            if let kept = preferredRow(groups[row.id] ?? [row]) { result.append(kept) }
        }
        return result
    }
}

extension FamilySnapshotData {
    /// 同 id 小孩只留一筆的同一份快照（沒有重複時回傳自己）。欄位是 `let`，只能重建一份。
    func collapsingDuplicateChildren() -> FamilySnapshotData {
        let collapsed = ChildSnapCollapse.collapse(children)
        guard collapsed.count != children.count else { return self }
        return FamilySnapshotData(
            version: version,
            exportedAt: exportedAt,
            familyName: familyName,
            levelDefinitions: levelDefinitions,
            taskTemplates: taskTemplates,
            rewards: rewards,
            children: collapsed,
            tombstones: tombstones,
            instances: instances,
            redemptions: redemptions,
            achievements: achievements,
            penalties: penalties,
            penaltyCapEnabled: penaltyCapEnabled,
            penaltyCap: penaltyCap,
            penaltySettingsUpdatedAt: penaltySettingsUpdatedAt,
            travelShareURL: travelShareURL,
            travelShareUpdatedAt: travelShareUpdatedAt,
            travelShareGeneration: travelShareGeneration,
            travelOwnerRecordName: travelOwnerRecordName
        )
    }
}
