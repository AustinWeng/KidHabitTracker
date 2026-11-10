import Foundation
import SwiftData

// MARK: - 1.17.4 D2：同一個家庭的重複資料合併（家長確認後才跑）
//
// 設計 `DESIGN_dup_children_guard.md` 第 1 節 (c) D2-1～D2-6。同一個 Apple ID 的裝置用代碼加入、私有庫鏡射、
// 舊版「套用」會讓同一個家庭在 store 裡有多個 Family 列、同一個小孩 id 有多列（各自掛著任務紀錄、兌換、日記）。
//
//   偵測（純函式，每台算出同一個答案）
//     │  相關 Family 群組：小孩 id 集合有交集的 Family 併成一群；同 id 小孩群組；同名不同 id（只報告）
//     ▼
//   計畫：保留 Family＝primary 規則；保留的小孩列＝createdAt 最早 → updatedAt 最早 → 有照片 → 名字（全同＝不選、不刪）
//     ▼  家長在合併卡按［合併］＋PIN
//   第一階段（一次存檔，存檔前寫本機備份）：只搬關係、合併欄位；葉節點的同 id 重複直接刪；
//     被清空的 Family／小孩列／指派／範本／獎勵記進日誌
//     ▼  這台觀察到一次「開始時間晚於第一階段」的成功鏡射匯出，再過 10 分鐘（鏡射沒開＝立刻）
//   第二階段：只刪日誌裡、而且再確認一次「沒有任何關係、同 id 的保留列還在」的列（1.17.5：範本／獎勵改成
//     「脫離家庭或同 id 的保留列還在」＋沒有指派／兌換；還掛著東西的接回主家庭）
//
// 紅線：
//   * 同 id 合併**絕不寫 `.profile` 刪除標記**（標記以 (id, kind) 為鍵，寫了就把保留列一起判死）。
//   * 日記一律只搬不刪。
//   * 刪除只在這個檔（`KidHabitTrackerApp.swift` 不得出現 `modelContext.delete(`）。
//   * 不加任何線上欄位：日誌與備份都是本機檔案，第二階段開關是本機 UserDefaults。

// MARK: - 偵測

struct DuplicateScan {
    /// 同一個 id 有多列的小孩。
    struct ChildGroup: Identifiable {
        let childId: UUID
        let rows: [UserProfile]
        var id: UUID { childId }
    }

    /// 同一群裡同名、不同 id、而且都有內容的小孩（只報告，不合併）。
    struct SameNameGroup: Identifiable {
        let name: String
        let childIds: [UUID]
        var id: String { name }
    }

    /// 主家庭所在的相關 Family 群組（含主家庭）。超過一個＝同一個家庭在這台有多份。
    let familyGroup: [Family]
    let duplicateChildren: [ChildGroup]
    let sameNameDifferentId: [SameNameGroup]
    /// 審查補修 P3-1：同 id、保留列存在、不屬於任何家庭、八種關係全空的孤兒列（第二階段開著時收）。
    var orphanRows: [UserProfile] = []

    var hasMultipleFamilies: Bool { familyGroup.count > 1 }
    /// 要不要出合併卡（同名不同 id 另外一張資訊卡，不算）。
    var needsMerge: Bool { hasMultipleFamilies || !duplicateChildren.isEmpty }

    static var empty: DuplicateScan { DuplicateScan(familyGroup: [], duplicateChildren: [], sameNameDifferentId: []) }
}

enum DuplicateFamilyDetector {

    /// D2-1：啟動、回前景、合併後各跑一次（畫面直接從 `@Query` 算，便宜）。
    static func scan(families: [Family]) -> DuplicateScan {
        let live = families.filter { !$0.isDeleted }
        guard let primary = live.primary else { return .empty }
        let group = relatedGroup(containing: primary, in: live)
        let children = group.flatMap { ($0.profiles ?? []).filter { $0.role == .child && !$0.isDeleted } }

        var byId: [UUID: [UserProfile]] = [:]
        for child in children { byId[child.id, default: []].append(child) }
        let duplicates = byId
            .filter { $0.value.count > 1 }
            .map { DuplicateScan.ChildGroup(childId: $0.key, rows: $0.value.sortedInFamilyOrder()) }
            .sorted { lhs, rhs in
                let l = lhs.rows.first, r = rhs.rows.first
                return ((l?.createdAt ?? .distantPast), lhs.childId.uuidString)
                    < ((r?.createdAt ?? .distantPast), rhs.childId.uuidString)
            }

        var idsByName: [String: Set<UUID>] = [:]
        for child in children where hasContent(child) { idsByName[child.name, default: []].insert(child.id) }
        let sameName = idsByName
            .filter { $0.value.count > 1 }
            .map { DuplicateScan.SameNameGroup(name: $0.key, childIds: $0.value.sorted { $0.uuidString < $1.uuidString }) }
            .sorted { $0.name < $1.name }

        return DuplicateScan(familyGroup: group.sorted { Family.primaryOrder($0, before: $1) },
                             duplicateChildren: duplicates, sameNameDifferentId: sameName,
                             orphanRows: orphanRows(keepers: children, context: primary.modelContext))
    }

    /// 審查補修 P3-1：合併後等刪、但日誌遺失（寫入失敗、store 重建）的孤兒列——不屬於任何家庭、八種關係全空、
    /// 同 id 的保留列（屬於主家庭群組）還在。只看列內容，任何一台的第二階段都能收。
    static func orphanRows(keepers: [UserProfile], context: ModelContext?) -> [UserProfile] {
        guard let context else { return [] }
        let keeperIds = Set(keepers.map(\.id))
        guard !keeperIds.isEmpty else { return [] }
        let all = (try? context.fetch(FetchDescriptor<UserProfile>())) ?? []
        return all.filter {
            $0.family == nil && !$0.isDeleted && $0.role == .child && keeperIds.contains($0.id) && relationsAreEmpty($0)
        }
    }

    /// 小孩 id 集合有交集的 Family 併成一群（`FamilyDeletionPolicy.hasUnrelatedFamilies` 同一個演算法），
    /// 回傳 `primary` 所在的那一群。沒有小孩的 Family（空殼、只有家長）不和任何人同群。
    static func relatedGroup(containing primary: Family, in families: [Family]) -> [Family] {
        func childIds(_ f: Family) -> Set<UUID> {
            Set((f.profiles ?? []).filter { $0.role == .child && !$0.isDeleted }.map(\.id))
        }
        var groups: [(ids: Set<UUID>, members: [Family])] = []
        for family in families {
            var ids = childIds(family)
            var members = [family]
            guard !ids.isEmpty else {
                groups.append((ids, members))
                continue
            }
            groups.removeAll { group in
                guard !group.ids.isEmpty, !group.ids.isDisjoint(with: ids) else { return false }
                ids.formUnion(group.ids)
                members.append(contentsOf: group.members)
                return true
            }
            groups.append((ids, members))
        }
        return groups.first { $0.members.contains { $0 === primary } }?.members ?? [primary]
    }

    /// 這一列有沒有任何內容（同名不同 id 只在兩列都有內容時才報告）。
    static func hasContent(_ child: UserProfile) -> Bool {
        child.totalStarsEarned > 0 || !relationsAreEmpty(child)
    }

    /// 八種關係全空（第二階段刪小孩列的前提）。
    static func relationsAreEmpty(_ child: UserProfile) -> Bool {
        live(child.assignments).isEmpty
            && (child.streakRecord.map { $0.isDeleted } ?? true)
            && live(child.achievements).isEmpty
            && live(child.redemptions).isEmpty
            && live(child.growthRecords).isEmpty
            && live(child.penaltyRecords).isEmpty
            && live(child.makeupInstances).isEmpty
            && live(child.diaryEntries).isEmpty
    }

    /// 還沒被刪掉的列（同一個 context 裡刪了、還沒存檔的列仍在關係陣列裡）。
    static func live<T: PersistentModel>(_ rows: [T]?) -> [T] {
        (rows ?? []).filter { !$0.isDeleted }
    }

    /// D2-2：同 id 多列裡保留哪一列（容器）。只看列內容：`createdAt` 最早 → `updatedAt` 最早 → 有照片 → 名字。
    /// 最前面兩列全部相同時回 nil（不選、不刪，等下次）。
    static func keeperRow(_ rows: [UserProfile]) -> UserProfile? {
        guard rows.count > 1 else { return rows.first }
        let sorted = rows.sorted(by: keeperOrder)
        if !keeperOrder(sorted[0], sorted[1]) { return nil }
        return sorted[0]
    }

    /// `a` 是否嚴格排在 `b` 前面。
    static func keeperOrder(_ a: UserProfile, _ b: UserProfile) -> Bool {
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        if a.updatedAt != b.updatedAt { return a.updatedAt < b.updatedAt }
        let aPhoto = a.avatarImageData != nil, bPhoto = b.avatarImageData != nil
        if aPhoto != bPhoto { return aPhoto }
        return a.name < b.name
    }

    /// 星星群組預設採哪一列：星星時鐘（`ChildStarsClock`，1.17.6 A-P1-2：有真 starsUpdatedAt 的優先，都沒有才比
    /// updatedAt；`.distantPast` 哨兵視同沒有時鐘且排最後）最新（不取 max、不加總）。
    static func defaultStarsRow(_ rows: [UserProfile]) -> UserProfile? {
        rows.max { lhs, rhs in
            let l = ChildStarsClock(lhs), r = ChildStarsClock(rhs)
            if l != r { return l < r }
            return keeperOrder(rhs, lhs)
        }
    }
}

// MARK: - 計畫

/// 家長在合併卡上可以改選的星星（某一列的目前／累積）。
struct DuplicateStarChoice: Equatable, Sendable {
    let currentStars: Int
    let totalStarsEarned: Int
}

struct DuplicateMergePlan {
    struct ChildMerge {
        let childId: UUID
        let keeper: UserProfile
        let losers: [UserProfile]
        /// 預設的星星（星星時鐘最新那一列）。
        let defaultStars: DuplicateStarChoice
        var rows: [UserProfile] { [keeper] + losers }
    }

    let keeperFamily: Family
    let loserFamilies: [Family]
    let children: [ChildMerge]
    /// 同 id 但保留列選不出來（內容全同）的小孩：這次不合併、不刪。
    let undecidedChildIds: [UUID]

    /// 合併卡上「PIN 接受群組裡任何一個 Family 的密碼」。
    var familiesForPIN: [Family] { [keeperFamily] + loserFamilies }

    /// 沒有東西可以合併時 nil。
    static func make(scan: DuplicateScan) -> DuplicateMergePlan? {
        guard scan.needsMerge, let keeperFamily = scan.familyGroup.first else { return nil }
        var merges: [ChildMerge] = []
        var undecided: [UUID] = []
        for group in scan.duplicateChildren {
            guard let keeper = DuplicateFamilyDetector.keeperRow(group.rows),
                  let starsRow = DuplicateFamilyDetector.defaultStarsRow(group.rows) else {
                undecided.append(group.childId)
                continue
            }
            merges.append(ChildMerge(
                childId: group.childId, keeper: keeper, losers: group.rows.filter { $0 !== keeper },
                defaultStars: DuplicateStarChoice(currentStars: starsRow.currentStars,
                                                  totalStarsEarned: starsRow.totalStarsEarned)))
        }
        let losers = Array(scan.familyGroup.dropFirst())
        guard !losers.isEmpty || !merges.isEmpty else { return nil }
        return DuplicateMergePlan(keeperFamily: keeperFamily, loserFamilies: losers, children: merges,
                                  undecidedChildIds: undecided)
    }

}

// MARK: - 第一階段

struct DuplicateMergeOutcome {
    let keeperFamily: Family
    /// 被併掉的小孩列 → 保留列（`appState.currentProfile` 若是被併掉的那一列要換過去）。
    let replacements: [PersistentIdentifier: UserProfile]
    let backupURL: URL?
    /// 家長改選的星星沒能寫成（記錄器失敗）的小孩。
    let starAdjustFailures: [UUID]

    func replacement(for profile: UserProfile) -> UserProfile? { replacements[profile.persistentModelID] }
}

enum DuplicateMergeError: Error, Equatable, LocalizedError {
    case backupFailed(String)
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .backupFailed: return String(localized: "合併前的備份沒有寫成功，資料沒有任何變動，請再試一次。")
        case .saveFailed: return String(localized: "合併沒有存成功，資料沒有任何變動，請再試一次。")
        }
    }
}

@MainActor
enum DuplicateFamilyMerge {

    /// D2-3：第一階段。`proof` 只是型別上的守門（呼叫端先驗過 PIN）。`starChoices`：家長改選的星星
    /// （沒給＝預設；和預設相同＝不動）。改選走「校正星星」的既有路徑（`PointsService.adjustStars`：記錄器
    /// 啟用時記一筆 `adj:` 事件，沒啟用就直接寫值並推 `starsUpdatedAt`）。
    @discardableResult
    static func runPhaseOne(
        _ plan: DuplicateMergePlan,
        proof: ParentPINProof,
        starChoices: [UUID: DuplicateStarChoice] = [:],
        code: String,
        context: ModelContext,
        backupDirectory: URL? = nil,
        journalDirectory: URL? = nil,
        now: Date = Date()
    ) throws -> DuplicateMergeOutcome {
        _ = proof
        // 6. 動手前的本機備份：寫不成就什麼都不動。
        let backupURL: URL
        do {
            backupURL = try DuplicateMergeBackup.write(plan: plan, code: code, now: now, directory: backupDirectory)
        } catch {
            throw DuplicateMergeError.backupFailed(String(describing: error))
        }

        var journalFamilies: [Family] = []
        var journalProfiles: [UserProfile] = []
        var journalAssignments: [TaskAssignment] = []
        var journalTemplates: [TaskTemplate] = []
        var journalRewards: [Reward] = []
        let keeperFamily = plan.keeperFamily
        // 1.17.5 A：搬之前先記下每個來源家庭各自的範本／獎勵（之後只在不同來源家庭之間配對）。
        let templateSources = ([keeperFamily] + plan.loserFamilies).map { ($0.taskTemplates ?? []).filter { !$0.isDeleted } }
        let rewardSources = ([keeperFamily] + plan.loserFamilies).map { ($0.rewards ?? []).filter { !$0.isDeleted } }

        // 1. Family 合併：反向關係改指向保留 Family。
        for loser in plan.loserFamilies {
            for p in loser.profiles ?? [] { p.family = keeperFamily }
            for t in loser.taskTemplates ?? [] { t.family = keeperFamily }
            for r in loser.rewards ?? [] { r.family = keeperFamily }
            for l in loser.levelDefinitions ?? [] { l.family = keeperFamily }
            keeperFamily.setTombstones(keeperFamily.tombstones + loser.tombstones)
            if (loser.penaltySettingsUpdatedAt ?? .distantPast) > (keeperFamily.penaltySettingsUpdatedAt ?? .distantPast) {
                keeperFamily.dailyPenaltyCapEnabled = loser.dailyPenaltyCapEnabled
                keeperFamily.dailyPenaltyCap = loser.dailyPenaltyCap
                keeperFamily.penaltySettingsUpdatedAt = loser.penaltySettingsUpdatedAt
            }
            // 審查補修 P3-10：只存在 Family、不進快照的設定（全勤獎勵）沒有時鐘：非預設值勝（保留 Family 還是預設、
            // 輸家改過的話採輸家的），主家庭換人時不會悄悄關掉。
            if !keeperFamily.dailyCompletionBonusEnabled && keeperFamily.dailyCompletionBonusStars == 1
                && (loser.dailyCompletionBonusEnabled || loser.dailyCompletionBonusStars != 1) {
                keeperFamily.dailyCompletionBonusEnabled = loser.dailyCompletionBonusEnabled
                keeperFamily.dailyCompletionBonusStars = loser.dailyCompletionBonusStars
            }
            let arbitration = SnapshotMergeService.arbitrateTravelShare(local: travelClaim(keeperFamily),
                                                                        remote: travelClaim(loser))
            if !arbitration.localWins {
                keeperFamily.travelShareURL = arbitration.winner.url
                keeperFamily.travelShareUpdatedAt = arbitration.winner.updatedAt
                keeperFamily.travelShareGeneration = arbitration.winner.generation
                keeperFamily.travelOwnerRecordName = arbitration.winner.ownerRecordName
            }
            journalFamilies.append(loser)
        }
        // 審查補修 P2-1：旅行在另一個 store、以 `familyId` 值拷貝掛家庭。輸家 Family 底下的旅行改掛保留 Family，
        // 否則第二階段刪掉輸家之後，旅行引擎會把它們判成「別的家庭」、不再推送（備份裡記了原本的 familyId）。
        let loserIds = Set(plan.loserFamilies.map(\.id))
        if !loserIds.isEmpty {
            for trip in (try? context.fetch(FetchDescriptor<TravelTrip>())) ?? [] {
                if let id = trip.familyId, loserIds.contains(id) { trip.familyId = keeperFamily.id }
            }
        }

        // 2. 範本／獎勵：跨來源家庭三層配對（1.17.5 A）；等級同 id 去重。
        journalTemplates = dedupeTemplates(sources: templateSources, keeperFamily: keeperFamily, now: now)
        journalRewards = dedupeRewards(sources: rewardSources, keeperFamily: keeperFamily, now: now)
        dedupeLevels(in: keeperFamily, context: context)

        // 3＋4. 小孩同 id 合併。
        var replacementsByObject: [(UserProfile, UserProfile)] = []
        for merge in plan.children {
            mergeFields(merge)
            for loser in merge.losers {
                journalAssignments += moveRelations(from: loser, to: merge.keeper, context: context)
                // 輸家列（關係已經全空）先從家庭拿掉：選人頁、同步、匯出都只看 `family.profiles`，第二階段刪掉之前
                // 不會出現兩個同名小孩。只改關係、不刪（理由同指派）。
                loser.family = nil
                journalProfiles.append(loser)
                replacementsByObject.append((loser, merge.keeper))
            }
            journalAssignments += dedupeLeaves(of: merge.keeper, keeperFamily: keeperFamily, now: now, context: context)
        }

        do {
            try context.save()
        } catch {
            context.rollback()
            throw DuplicateMergeError.saveFailed(String(describing: error))
        }

        // 日誌：存檔之後才有永久的 PersistentIdentifier。
        var journal = DuplicateMergeJournal.load(directory: journalDirectory)
            ?? DuplicateMergeJournal(phaseOneAt: now, exportSeenAt: nil, entries: [])
        journal.phaseOneAt = now
        journal.exportSeenAt = nil
        journal.entries += journalFamilies.map { .init(kind: .family, model: $0.persistentModelID, entityId: $0.id) }
        journal.entries += journalProfiles.map { .init(kind: .profile, model: $0.persistentModelID, entityId: $0.id) }
        journal.entries += journalAssignments.map { .init(kind: .assignment, model: $0.persistentModelID, entityId: $0.id) }
        journal.entries += journalTemplates.map { .init(kind: .template, model: $0.persistentModelID, entityId: $0.id) }
        journal.entries += journalRewards.map { .init(kind: .reward, model: $0.persistentModelID, entityId: $0.id) }
        // 審查補修 P3-1：寫不成要留診斷（孤兒列仍可由偵測器找回、第二階段收）。
        try? journal.write(directory: journalDirectory)

        // 星星改選：走校正星星。
        var failures: [UUID] = []
        for merge in plan.children {
            guard let choice = starChoices[merge.childId], choice != merge.defaultStars else { continue }
            let keeper = merge.keeper
            let dCur = choice.currentStars - keeper.currentStars
            let dTot = choice.totalStarsEarned - keeper.totalStarsEarned
            guard dCur != 0 || dTot != 0 else { continue }
            guard PointsService.adjustStars(child: keeper, dCur: dCur, dTot: dTot) else {
                StarEventRecorder.shared.discard()
                context.rollback()
                failures.append(merge.childId)
                continue
            }
            do {
                try context.save()
                StarEventRecorder.shared.commit()
            } catch {
                StarEventRecorder.shared.discard()
                context.rollback()
                failures.append(merge.childId)
            }
        }

        var replacements: [PersistentIdentifier: UserProfile] = [:]
        for (loser, keeper) in replacementsByObject { replacements[loser.persistentModelID] = keeper }
        return DuplicateMergeOutcome(keeperFamily: keeperFamily, replacements: replacements,
                                     backupURL: backupURL, starAdjustFailures: failures)
    }

    private static func travelClaim(_ f: Family) -> SnapshotMergeService.TravelShareClaim {
        .init(url: f.travelShareURL, updatedAt: f.travelShareUpdatedAt, generation: f.travelShareGeneration,
              ownerRecordName: f.travelOwnerRecordName)
    }

    // MARK: 範本／獎勵／等級

    /// 1.17.5 A：只在**不同來源家庭之間**配對（`SnapshotMergeService.pairEntities` 的精神）：
    ///   1. 同 `id`；2. 兩邊 `builtinKey` 都非 nil 且相等、且 `isActive` 相同（1.17.6）；3. 標題相同（去頭尾空白）且 `isActive` 相同。
    /// `sources[0]`＝保留家庭原有的列（`pool` 的起點）；之後逐個輸家家庭：它的每一列配到 `pool` 裡**還沒被同一個
    /// 輸家配走**的一列，配到就 `merge`（回傳容器、取代 pool 那一格），沒配到的等這個輸家整個配完才加進 `pool`
    /// （之後的輸家可以配到它）。同一個來源家庭裡兩列同標題絕不互相合併（家長可能真的建了兩個同名的）。
    /// 1.17.5 整理卡：`DuplicateCatalogDetector`／`DuplicateCatalogMerge` 共用同一條規則（internal）。
    static func pairAcrossSources<Row: AnyObject>(
        _ sources: [[Row]],
        order: (Row, Row) -> Bool,
        id: (Row) -> UUID,
        builtinKey: (Row) -> String?,
        title: (Row) -> String,
        isActive: (Row) -> Bool,
        merge: (Row, Row) -> Row
    ) {
        // 補修 4（保留 1.17.4 的行為）：先在每個來源家庭各自把同 id 的列收成一列（同一個 `merge`：容器、欄位、
        // builtinKey 規則相同，收掉的列脫離家庭、記日誌、不加墓碑），然後才跨家庭配對。
        func collapsingSameId(_ rows: [Row]) -> [Row] {
            var result: [Row] = []
            var slotById: [UUID: Int] = [:]
            for row in rows.sorted(by: order) {
                if let slot = slotById[id(row)] {
                    result[slot] = merge(result[slot], row)
                } else {
                    slotById[id(row)] = result.count
                    result.append(row)
                }
            }
            return result
        }
        let sources = sources.map(collapsingSameId)
        guard let first = sources.first else { return }
        var pool = first.sorted(by: order)
        for source in sources.dropFirst() {
            let rows = source.sorted(by: order)
            var rowUsed = [Bool](repeating: false, count: rows.count)
            var slotUsed = [Bool](repeating: false, count: pool.count)
            var pairs: [(slot: Int, row: Int)] = []
            func pass(sameActiveOnly: Bool = false, _ keyOf: (Row) -> String?) {
                for (ri, row) in rows.enumerated() where !rowUsed[ri] {
                    guard let key = keyOf(row),
                          let slot = pool.indices.first(where: {
                              !slotUsed[$0] && keyOf(pool[$0]) == key
                                  && (!sameActiveOnly || isActive(pool[$0]) == isActive(row))
                          }) else { continue }
                    rowUsed[ri] = true
                    slotUsed[slot] = true
                    pairs.append((slot, ri))
                }
            }
            pass { id($0).uuidString }
            // 1.17.6 C-P1-1：builtinKey 層比照標題層，只配 isActive 相同的兩列——否則有效範本／獎勵會被併進封存的
            // 容器（或被較新的封存輸家蓋成封存），指派隨後被 `reconcileAssignments` 停用並傳到全家。
            pass(sameActiveOnly: true, builtinKey)
            // 補修 3：標題層只配 isActive 相同的兩列（封存的不吃掉有效的）；只有 id 層不看。
            pass(sameActiveOnly: true) { title($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            for (slot, ri) in pairs { pool[slot] = merge(pool[slot], rows[ri]) }
            pool += rows.indices.filter { !rowUsed[$0] }.map { rows[$0] }
        }
    }

    /// 審查補修 P2（整理卡）：同一個家庭的列按 `id` 分組、每組當一個來源（組內照 `order`、組照最早一列排），
    /// `pairAcrossSources` 的 `collapsingSameId` 才會先把同 id 收成一列（取新標題），再做 builtinKey／標題配對。
    static func sameIdSources<Row>(_ rows: [Row], order: (Row, Row) -> Bool, id: (Row) -> UUID) -> [[Row]] {
        Dictionary(grouping: rows, by: id).values
            .map { $0.sorted(by: order) }
            .sorted { order($0[0], $1[0]) || (!order($1[0], $0[0]) && id($0[0]).uuidString < id($1[0]).uuidString) }
    }

    /// 範本／獎勵的容器順序：`createdAt` 最早、平手比 `updatedAt`（整理卡的偵測用同一個）。
    static func templateOrder(_ a: TaskTemplate, _ b: TaskTemplate) -> Bool {
        (a.createdAt, a.updatedAt) < (b.createdAt, b.updatedAt)
    }

    static func rewardOrder(_ a: Reward, _ b: Reward) -> Bool {
        (a.createdAt, a.updatedAt) < (b.createdAt, b.updatedAt)
    }

    /// 容器＝`createdAt` 最早（平手比 `updatedAt`）；欄位取 `updatedAt` 新者；`builtinKey` 非 nil 勝。輸家的指派
    /// 改指容器；輸家本身脫離家庭（`family = nil`，不刪、不改 `isActive`）記日誌，第二階段才刪。
    /// 墓碑（1.17.5 整理卡審查補修 P1，取代先前的「不加墓碑」）：**id 不同的輸家加墓碑**，否則建立者下一輪
    /// read-merge-write 時遠端仍有 A＋B，B 變 remoteOnly 被重建。先前怕的「成員快照只有 B、按標題配到本機 A、
    /// canonical 取 B 被墓碑判死、連 A 一起停用」由 `SnapshotMergeService` 範本／獎勵段的守門處理：墓碑只殺
    /// 它自己的 id，canonical 被判死而本機那列 id 不同、還活著時改用本機 id。同 id 的輸家絕不加墓碑。
    static func dedupeTemplates(sources: [[TaskTemplate]], keeperFamily: Family, now: Date) -> [TaskTemplate] {
        var losers: [TaskTemplate] = []
        let order = templateOrder
        pairAcrossSources(
            sources,
            order: order,
            id: \.id, builtinKey: \.builtinKey, title: \.title, isActive: \.isActive
        ) { a, b in
            let (container, loser) = !order(b, a) ? (a, b) : (b, a)
            if loser.updatedAt > container.updatedAt {
                container.title = loser.title
                container.taskDescription = loser.taskDescription
                container.iconName = loser.iconName
                container.category = loser.category
                container.difficulty = loser.difficulty
                container.pointValue = loser.pointValue
                container.requiresProof = loser.requiresProof
                container.isActive = loser.isActive
                container.sortOrder = loser.sortOrder
                container.updatedAt = loser.updatedAt
            }
            if container.builtinKey == nil { container.builtinKey = loser.builtinKey }
            for assignment in loser.assignments ?? [] { assignment.template = container }
            // 1.17.5 整理卡審查補修 P1：id 不同的輸家加墓碑（雲端舊快照才不會把它長回來）；同 id 的絕不加。
            if loser.id != container.id {
                keeperFamily.appendTombstone(id: loser.id, kind: .template, deletedAt: now)
            }
            loser.family = nil
            losers.append(loser)
            return container
        }
        return losers
    }

    /// 同 `dedupeTemplates`；輸家的兌換改指容器，id 不同的輸家同樣加墓碑。
    static func dedupeRewards(sources: [[Reward]], keeperFamily: Family, now: Date) -> [Reward] {
        var losers: [Reward] = []
        let order = rewardOrder
        pairAcrossSources(
            sources,
            order: order,
            id: \.id, builtinKey: \.builtinKey, title: \.title, isActive: \.isActive
        ) { a, b in
            let (container, loser) = !order(b, a) ? (a, b) : (b, a)
            if loser.updatedAt > container.updatedAt {
                container.title = loser.title
                container.rewardDescription = loser.rewardDescription
                container.iconName = loser.iconName
                container.cost = loser.cost
                container.tier = loser.tier
                container.isActive = loser.isActive
                container.sortOrder = loser.sortOrder
                container.updatedAt = loser.updatedAt
            }
            if container.builtinKey == nil { container.builtinKey = loser.builtinKey }
            for r in loser.redemptions ?? [] { r.reward = container }
            if loser.id != container.id {
                keeperFamily.appendTombstone(id: loser.id, kind: .reward, deletedAt: now)
            }
            loser.family = nil
            losers.append(loser)
            return container
        }
        return losers
    }

    /// 等級是葉節點：同 id 留 `updatedAt` 新者（`builtinKey` 非 nil 勝），其他直接刪。同 builtinKey 不同 id 的
    /// 預設等級交給既有的 `DataSeeder.dedupeBuiltinLevels`。
    private static func dedupeLevels(in family: Family, context: ModelContext) {
        let groups = Dictionary(grouping: family.levelDefinitions ?? [], by: \.id).filter { $0.value.count > 1 }
        for (_, rows) in groups {
            guard let keep = rows.max(by: { $0.updatedAt < $1.updatedAt }) else { continue }
            if keep.builtinKey == nil { keep.builtinKey = rows.compactMap(\.builtinKey).first }
            for row in rows where row !== keep { context.delete(row) }
        }
    }

    // MARK: 小孩

    /// 3. 欄位：名字等整組取 `updatedAt` 新者（生日、性別 nil 不蓋非 nil）；照片非 nil 勝（多份取新者）；
    /// 星星群組取星星時鐘最新那列整組；`updatedAt` 取最大、`createdAt` 留保留列的。
    private static func mergeFields(_ merge: DuplicateMergePlan.ChildMerge) {
        let keeper = merge.keeper
        let rows = merge.rows
        if let newest = rows.max(by: { $0.updatedAt < $1.updatedAt }), newest !== keeper {
            keeper.name = newest.name
            keeper.avatarName = newest.avatarName
            if let birth = newest.birthDate { keeper.birthDate = birth }
            if let gender = newest.gender { keeper.gender = gender }
        }
        if keeper.birthDate == nil { keeper.birthDate = rows.compactMap(\.birthDate).first }
        if keeper.gender == nil { keeper.gender = rows.compactMap(\.gender).first }
        if let photo = rows.filter({ $0.avatarImageData != nil }).max(by: { $0.updatedAt < $1.updatedAt }) {
            keeper.avatarImageData = photo.avatarImageData
        }
        if let stars = DuplicateFamilyDetector.defaultStarsRow(rows), stars !== keeper {
            keeper.currentStars = stars.currentStars
            keeper.totalStarsEarned = stars.totalStarsEarned
            keeper.starsUpdatedAt = stars.starsUpdatedAt
        }
        keeper.updatedAt = rows.map(\.updatedAt).max() ?? keeper.updatedAt
    }

    /// 4. 關係逐一改指向保留列。回傳要在第二階段刪的同 id 指派（實例已經搬走）。
    private static func moveRelations(from loser: UserProfile, to keeper: UserProfile,
                                      context: ModelContext) -> [TaskAssignment] {
        var emptied: [TaskAssignment] = []
        for a in loser.assignments ?? [] {
            if let mine = (keeper.assignments ?? []).first(where: { $0.id == a.id && $0 !== a }) {
                if a.updatedAt > mine.updatedAt {
                    mine.recurrenceRuleRaw = a.recurrenceRuleRaw
                    mine.startDate = a.startDate
                    mine.endDate = a.endDate
                    mine.isActive = a.isActive
                    mine.updatedAt = a.updatedAt
                    if let template = a.template { mine.template = template }
                }
                for instance in a.instances ?? [] { instance.assignment = mine }
                // 空了的同 id 指派先從輸家列拿掉（只改關係、不刪：另一台若還沒匯入實例的搬移，刪父列會 cascade
                // 掉那幾筆），第二階段再刪。輸家列因此「八種關係全空」。不掛到保留列：同 id 兩筆會一起被匯出。
                a.assignedTo = nil
                emptied.append(a)
            } else {
                a.assignedTo = keeper
            }
        }
        for i in loser.makeupInstances ?? [] { i.makeupChild = keeper }
        for r in loser.redemptions ?? [] { r.redeemedBy = keeper }
        for g in loser.growthRecords ?? [] { g.child = keeper }
        for p in loser.penaltyRecords ?? [] { p.child = keeper }
        for a in loser.achievements ?? [] { a.child = keeper }
        // 日記：一律只搬不刪（同 id 也兩列都留）。
        for d in loser.diaryEntries ?? [] { d.child = keeper }
        if let streak = loser.streakRecord {
            if let mine = keeper.streakRecord {
                if streak.updatedAt > mine.updatedAt {
                    mine.currentStreak = streak.currentStreak
                    mine.lastCompletedDate = streak.lastCompletedDate
                    mine.lastDailyBonusDate = streak.lastDailyBonusDate
                    mine.lastDailyBonusAmount = streak.lastDailyBonusAmount
                    mine.bonusHistory = streak.bonusHistory
                    mine.updatedAt = streak.updatedAt
                }
                mine.longestStreak = max(mine.longestStreak, streak.longestStreak)
                loser.streakRecord = nil
                context.delete(streak)
            } else {
                streak.child = keeper
                keeper.streakRecord = streak
                loser.streakRecord = nil
            }
        }
        return emptied
    }

    /// 搬完之後，保留列底下同 id 的葉節點收成一筆：實例（規則 3，`instanceWinner`）、兌換（規則 4）、成長、約定
    /// （`updatedAt` 新者）、徽章（同 `badgeId` 留 `earnedAt` 早者）。日記不收。回傳 1.17.5 B 停用的指派（記日誌）。
    private static func dedupeLeaves(of keeper: UserProfile, keeperFamily: Family, now: Date,
                                     context: ModelContext) -> [TaskAssignment] {
        let retired = collapseDuplicateAssignments(of: keeper, keeperFamily: keeperFamily, now: now, context: context)
        let instances = (keeper.assignments ?? []).flatMap { $0.instances ?? [] } + (keeper.makeupInstances ?? [])
        for (_, rows) in Dictionary(grouping: instances, by: \.id) where rows.count > 1 {
            let winner = instanceWinner(rows)
            for row in rows where row !== winner { context.delete(row) }
        }
        dedupeSameDayInstances(of: keeper, context: context)
        for (_, rows) in Dictionary(grouping: keeper.redemptions ?? [], by: \.id) where rows.count > 1 {
            let winner = rows.max { lhs, rhs in
                let lDecided = lhs.status != .requested, rDecided = rhs.status != .requested
                if lDecided != rDecided { return rDecided }
                return lhs.updatedAt < rhs.updatedAt
            }
            for row in rows where row !== winner { context.delete(row) }
        }
        for (_, rows) in Dictionary(grouping: keeper.growthRecords ?? [], by: \.id) where rows.count > 1 {
            let winner = rows.max { $0.updatedAt < $1.updatedAt }
            for row in rows where row !== winner { context.delete(row) }
        }
        for (_, rows) in Dictionary(grouping: keeper.penaltyRecords ?? [], by: \.id) where rows.count > 1 {
            let winner = rows.max { $0.updatedAt < $1.updatedAt }
            for row in rows where row !== winner { context.delete(row) }
        }
        for (_, rows) in Dictionary(grouping: keeper.achievements ?? [], by: \.badgeId) where rows.count > 1 {
            let winner = rows.min { $0.earnedAt < $1.earnedAt }
            for row in rows where row !== winner { context.delete(row) }
        }
        return retired
    }

    /// 1.17.5 B（整理卡共用）：同一個小孩底下的重複指派收成一筆。回傳收掉／停用的指派（記日誌）。
    static func collapseDuplicateAssignments(of keeper: UserProfile, keeperFamily: Family, now: Date,
                                             context: ModelContext) -> [TaskAssignment] {
        var retired: [TaskAssignment] = []
        // 1.17.5 B：範本合併後，同一個小孩同一個範本、**排程完全相等**（`sameSchedule`：規則、開始日、結束日；Codex
        // P1-2——鏡射來的重複排程本來就完全相同，只抓它）的 isActive 指派收成一筆（`createdAt` 最早、平手比 id），其他
        // 指派的實例搬過去；多出來的停用、`assignedTo` 不動（留著當歷史，同 `TaskManagementView.deleteTemplates`），
        // 加 `.assignment` 墓碑（id 彼此不同）。其他（平日＋週末、平日＋每天、開始日不同）一律兩筆都留。
        // `template == nil` 的不碰。
        // Codex P1-1：先把保留列底下同 id 的指派（鏡射的同 id 不同物件；`moveRelations` 只處理從輸家搬來的）收成
        // 一筆——比照 `moveRelations` 的 emptied 路線：欄位取 `updatedAt` 新者、實例全部搬到留下的那筆、多出的
        // `assignedTo = nil`、記日誌、**不加墓碑**（墓碑以 (id, kind) 為鍵，寫了會把留下的那筆一起判死）。
        let rows = (keeper.assignments ?? []).filter { !$0.isDeleted }
        for (_, sameId) in Dictionary(grouping: rows, by: \.id) where sameId.count > 1 {
            let sorted = sameId.sorted { ($0.createdAt, $0.updatedAt) < ($1.createdAt, $1.updatedAt) }
            let mine = sorted[0]
            for copy in sorted.dropFirst() {
                if copy.updatedAt > mine.updatedAt {
                    mine.recurrenceRuleRaw = copy.recurrenceRuleRaw
                    mine.startDate = copy.startDate
                    mine.endDate = copy.endDate
                    mine.isActive = copy.isActive
                    mine.updatedAt = copy.updatedAt
                    if let template = copy.template { mine.template = template }
                }
                for instance in copy.instances ?? [] { instance.assignment = mine }
                copy.assignedTo = nil
                retired.append(copy)
            }
        }
        let active = (keeper.assignments ?? []).filter {
            $0.isActive && !$0.isDeleted && $0.template != nil && $0.assignedTo === keeper
        }
        for (_, group) in Dictionary(grouping: active, by: { $0.template?.id }) where group.count > 1 {
            let sorted = group.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            var keeps: [TaskAssignment] = []
            for extra in sorted {
                guard let keep = keeps.first(where: { sameSchedule($0, extra) }) else {
                    keeps.append(extra)
                    continue
                }
                moveInstances(from: extra, to: keep, context: context)
                extra.isActive = false
                extra.updatedAt = now
                // 再確認一次：留下的指派裡沒有同一個 id 才寫墓碑。
                let idStillLive = (keeper.assignments ?? []).contains {
                    $0 !== extra && $0.id == extra.id && !$0.isDeleted && $0.assignedTo === keeper
                }
                if !idStillLive { keeperFamily.appendTombstone(id: extra.id, kind: .assignment, deletedAt: now) }
                retired.append(extra)
            }
        }
        return retired
    }

    /// 審查補修 P3-10（整理卡共用）：同一個指派同一天兩筆 id 不同的實例收成一筆。
    static func dedupeSameDayInstances(of keeper: UserProfile, context: ModelContext) {
        // 審查補修 P3-10：同一個指派同一天兩筆 id 不同的實例（兩台各自排程產生的）——照
        // `TaskSchedulerService.generateTodaysTasks` 的同日去重：進度最深的留下（mergeRank、平手比 id），
        // 其他的只刪還沒動過的（pending）；已送出／審過的留著當歷史（星星已經發出去，要追得到）。
        for assignment in keeper.assignments ?? [] {
            let live = (assignment.instances ?? []).filter { !$0.isDeleted }
            for (_, sameDay) in Dictionary(grouping: live, by: { $0.date.startOfDay }) where sameDay.count > 1 {
                let canonical = sameDay.max { a, b in
                    if a.status.mergeRank != b.status.mergeRank { return a.status.mergeRank < b.status.mergeRank }
                    return a.id.uuidString < b.id.uuidString
                }
                for extra in sameDay where extra !== canonical && extra.status == .pending { context.delete(extra) }
            }
        }
    }

    /// Codex P1-3：多餘指派的實例逐筆搬。`TaskSchedulerService.generateTodaysTasks` 遇到同一指派同日兩筆時不分狀態
    /// 刪非 canonical，所以絕不讓留下的指派同一天出現兩筆實例：
    ///   * 留下的那天沒有實例 → 搬過去（任何狀態）；
    ///   * 留下的那天已有：多餘那筆是 pending → 刪它；多餘那筆不是 pending、留下的那天全是 pending → 刪留下的
    ///     pending、把多餘那筆搬到留下的指派（否則留下的指派當天沒有實例，排程器會再生一張 pending）；
    ///     兩邊都有不是 pending 的 → 各留原位、不搬（多餘那筆留在停用的指派上當歷史）。
    private static func moveInstances(from extra: TaskAssignment, to keep: TaskAssignment, context: ModelContext) {
        for instance in (extra.instances ?? []).filter({ !$0.isDeleted }) {
            let sameDay = (keep.instances ?? []).filter {
                !$0.isDeleted && Calendar.current.isDate($0.date, inSameDayAs: instance.date)
            }
            if sameDay.isEmpty {
                instance.assignment = keep
            } else if instance.status == .pending {
                context.delete(instance)
            } else if sameDay.allSatisfy({ $0.status == .pending }) {
                // 指揮官決定：刪留下的 pending、把多餘那筆搬過去——當天只剩它一筆，排程器（只看 isActive 的指派）
                // 不會再生卡、也不會刪它。
                for row in sameDay { context.delete(row) }
                instance.assignment = keep
            }
        }
    }

    /// Codex P1-2：兩筆指派的排程完全相等——`recurrenceRuleRaw` 相同、`startDate` 同一天、`endDate` 兩邊都 nil 或同一天。
    static func sameSchedule(_ a: TaskAssignment, _ b: TaskAssignment) -> Bool {
        guard a.recurrenceRuleRaw == b.recurrenceRuleRaw, a.startDate.startOfDay == b.startDate.startOfDay else {
            return false
        }
        switch (a.endDate, b.endDate) {
        case (nil, nil): return true
        case let (x?, y?): return x.startOfDay == y.startOfDay
        default: return false
        }
    }

    /// 規則 3（`SnapshotMergeService.instanceWinner`）套在多列上：兩兩比，勝者留下。
    private static func instanceWinner(_ rows: [TaskInstance]) -> TaskInstance {
        // `instanceWinner` 回傳的是快照；用每列各自的標記 id 對回物件（標記只放在比較用的 assignmentId，規則不看它）。
        let markers = rows.map { _ in UUID() }
        func snap(_ i: Int) -> FamilySnapshotData.InstanceSnap {
            let row = rows[i]
            return .init(id: row.id, assignmentId: markers[i], date: row.date, status: row.status.rawValue,
                         pointsAwarded: row.pointsAwarded, submittedAt: row.submittedAt, reviewedAt: row.reviewedAt,
                         updatedAt: row.updatedAt, isMakeup: row.isMakeup, makeupTitle: row.makeupTitle,
                         makeupPointValue: row.makeupPointValue, childId: nil,
                         rejectionReason: FamilySnapshotData.exportedRejectionReason(of: row))
        }
        var best = 0
        for i in rows.indices.dropFirst() {
            let winner = SnapshotMergeService.instanceWinner(local: snap(best), remote: snap(i))
            if winner.assignmentId == markers[i] { best = i }
        }
        return rows[best]
    }
}

// MARK: - 備份

/// D2-3 第 6 步：動手前把整組寫一份本機備份（所有相關 Family 的完整匯出＋每一列小孩的摘要＋日記清單，不含
/// 錄音照片本體）。位置與保留期比照 `PreActivationBackup`（同一個目錄、`merge-` 開頭：離開／只清除這台時
/// `PreActivationBackup.clear(code:)` 一起清掉；檔名前綴 `merge-`，「雙向同步前的備份」清單不列它）。
enum DuplicateMergeBackup {

    /// 合併備份的檔名前綴（和 `PreActivationBackup` 的 `<code>-*.json` 分開）。
    static let filePrefix = "merge-"

    struct Payload: Codable {
        struct FamilyCopy: Codable {
            let familyId: UUID
            let name: String
            let createdAt: Date
            let snapshot: FamilySnapshotData
        }
        struct ChildRow: Codable {
            let familyId: UUID?
            let childId: UUID
            let name: String
            let currentStars: Int
            let totalStarsEarned: Int
            let starsUpdatedAt: Date?
            let createdAt: Date
            let updatedAt: Date
            let hasPhoto: Bool
            let assignments: Int
            let instances: Int
            let redemptions: Int
            let diaryEntries: Int
        }
        struct DiaryItem: Codable {
            let id: UUID
            let childId: UUID?
            let date: Date
            let text: String
            let mood: String
        }
        /// 審查補修 P2-1：合併前掛在這幾個 Family 底下的旅行（第一階段會把輸家的改掛保留 Family）。
        struct TripRow: Codable {
            let id: UUID
            let familyId: UUID?
            let title: String
        }
        let kind: String
        let createdAt: Date
        let families: [FamilyCopy]
        let children: [ChildRow]
        let diary: [DiaryItem]
        let trips: [TripRow]
    }

    @MainActor
    static func payload(plan: DuplicateMergePlan, now: Date) -> Payload {
        let families = plan.familiesForPIN
        let rows = families.flatMap { $0.profiles ?? [] }.filter { $0.role == .child }
        return Payload(
            kind: "duplicate-merge",
            createdAt: now,
            families: families.map {
                .init(familyId: $0.id, name: $0.name, createdAt: $0.createdAt,
                      snapshot: FamilySnapshotData(from: $0, profiles: $0.profiles ?? [], hiddenChildIds: []))
            },
            children: rows.map { row in
                .init(familyId: row.family?.id, childId: row.id, name: row.name, currentStars: row.currentStars,
                      totalStarsEarned: row.totalStarsEarned, starsUpdatedAt: row.starsUpdatedAt,
                      createdAt: row.createdAt, updatedAt: row.updatedAt, hasPhoto: row.avatarImageData != nil,
                      assignments: (row.assignments ?? []).count,
                      instances: (row.assignments ?? []).flatMap { $0.instances ?? [] }.count
                        + (row.makeupInstances ?? []).count,
                      redemptions: (row.redemptions ?? []).count, diaryEntries: (row.diaryEntries ?? []).count)
            },
            diary: rows.flatMap { row in
                (row.diaryEntries ?? []).map {
                    .init(id: $0.id, childId: row.id, date: $0.date, text: $0.text, mood: $0.mood)
                }
            },
            trips: {
                let ids = Set(families.map(\.id))
                let trips = (try? plan.keeperFamily.modelContext?.fetch(FetchDescriptor<TravelTrip>())) ?? []
                return trips.filter { $0.familyId.map(ids.contains) ?? false }
                    .map { .init(id: $0.id, familyId: $0.familyId, title: $0.title) }
            }()
        )
    }

    @MainActor
    static func write(plan: DuplicateMergePlan, code: String, now: Date, directory: URL?) throws -> URL {
        let data = try JSONEncoder.snapshotEncoder.encode(payload(plan: plan, now: now))
        let directory = directory ?? PreActivationBackup.defaultDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        // 審查補修 P3-3：固定前綴 `merge-`（代碼為空也一樣）。「雙向同步前的備份」清單不列它、`PreActivationBackup
        // .clear(code:)`（離開／只清除這台）一律連它一起刪——它是含日記全文的明文備份。
        let tag = code.isEmpty ? "local" : code
        let url = directory.appendingPathComponent("\(DuplicateMergeBackup.filePrefix)\(tag)-\(formatter.string(from: now)).json")
        try StarEventOutbox.writeAtomicallyWithFsync(data, to: url)
        return url
    }
}

// MARK: - 日誌與第二階段

/// 第一階段記下、第二階段要刪的列（本機檔，不上傳）。以 `PersistentIdentifier` 定位——同 id 的保留列與輸家列
/// 小孩 id 相同，只能用列本身的識別碼分。
struct DuplicateMergeJournal: Codable {
    enum Kind: String, Codable { case family, profile, assignment, template, reward }

    struct Entry: Codable {
        let kind: Kind
        let model: PersistentIdentifier
        let entityId: UUID
    }

    var phaseOneAt: Date
    /// 第一階段之後、開始時間晚於它的第一次成功鏡射匯出的結束時間。
    var exportSeenAt: Date?
    var entries: [Entry]

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("DuplicateMerge", isDirectory: true)
    }

    static func url(in directory: URL?) -> URL {
        (directory ?? defaultDirectory()).appendingPathComponent("journal.json")
    }

    static func load(directory: URL? = nil) -> DuplicateMergeJournal? {
        guard let data = try? Data(contentsOf: url(in: directory)) else { return nil }
        return try? JSONDecoder.snapshotDecoder.decode(DuplicateMergeJournal.self, from: data)
    }

    func save(directory: URL? = nil) {
        try? write(directory: directory)
    }

    /// 審查補修 P3-1：最近一次日誌寫入失敗的說明（同步實驗室顯示；寫成功就清掉）。
    static let lastWriteErrorKey = "duplicateMerge.lastJournalError"
    static func lastWriteError(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: lastWriteErrorKey)
    }

    func write(directory: URL? = nil, defaults: UserDefaults = .standard) throws {
        let target = Self.url(in: directory)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder.snapshotEncoder.encode(self)
            try data.write(to: target, options: .atomic)
            defaults.removeObject(forKey: Self.lastWriteErrorKey)
        } catch {
            let stamp = ISO8601DateFormatter().string(from: Date())
            defaults.set("\(stamp) \(error.localizedDescription)", forKey: Self.lastWriteErrorKey)
            throw error
        }
    }

    static func clear(directory: URL? = nil) {
        try? FileManager.default.removeItem(at: url(in: directory))
    }
}

/// D2-6：第二階段（刪空列）。
@MainActor
enum DuplicateMergePhaseTwo {

    /// 觀察到匯出之後再等多久。
    static let delay: TimeInterval = 600
    /// 本機開關。審查補修起**預設關閉**（指揮官決定：第二階段的匯入順序要實機驗證後再開；同步實驗室有開關）。
    /// 關著＝第二階段整個不跑（日誌留著，輸家空列與空殼也留著；畫面一律用 `liveRow`／`liveChildren` 排除）。
    static let enabledKey = "duplicateMerge.phaseTwoEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }

    struct Result: Equatable {
        var deleted = 0
        /// 再確認時還有內容（或保留列不見了）而留下的列。
        var kept = 0
        var ran = false
    }

    /// `KidHabitTrackerApp.handleMirrorEvent` 收到匯出事件結束時呼叫。回傳 true＝這一次剛記下「第一階段之後的
    /// 第一次成功匯出」，App 只在這時候排 10 分鐘後的延遲任務（審查補修 P3-8：不再每個匯出事件都排一個）。
    @discardableResult
    static func noteMirrorExport(startedAt: Date?, endedAt: Date, succeeded: Bool, directory: URL? = nil) -> Bool {
        guard succeeded, var journal = DuplicateMergeJournal.load(directory: directory),
              journal.exportSeenAt == nil,
              let startedAt, startedAt > journal.phaseOneAt else { return false }
        journal.exportSeenAt = endedAt
        journal.save(directory: directory)
        return true
    }

    static func isDue(now: Date = Date(), mirroringActive: Bool, defaults: UserDefaults = .standard,
                      directory: URL? = nil) -> Bool {
        guard isEnabled(defaults: defaults), let journal = DuplicateMergeJournal.load(directory: directory) else {
            return false
        }
        guard mirroringActive else { return true }
        guard let seen = journal.exportSeenAt else { return false }
        return now >= seen.addingTimeInterval(delay)
    }

    /// 沒有日誌時：偵測器認得的孤兒列（同 id 的保留列在主家庭群組、八種關係全空）直接刪。
    static func sweepOrphans(context: ModelContext) -> Result {
        let scan = DuplicateFamilyDetector.scan(families: families(in: context))
        guard !scan.orphanRows.isEmpty else { return Result() }
        var result = Result(ran: true)
        for row in scan.orphanRows {
            context.delete(row)
            result.deleted += 1
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            return Result(deleted: 0, kept: result.deleted, ran: true)
        }
        return result
    }

    private static func families(in context: ModelContext) -> [Family] {
        ((try? context.fetch(FetchDescriptor<Family>())) ?? []).filter { !$0.isDeleted }
    }

    /// 時機到了就刪：只刪日誌裡、而且再確認一次「沒有任何關係、同 id 的保留列還在」的列。有東西的不刪（下次
    /// 偵測會再找到它們）。跑完清掉日誌。
    @discardableResult
    static func runIfDue(context: ModelContext, now: Date = Date(), mirroringActive: Bool,
                         defaults: UserDefaults = .standard, directory: URL? = nil) -> Result {
        guard isEnabled(defaults: defaults) else { return Result() }
        guard let journal = DuplicateMergeJournal.load(directory: directory) else {
            // 審查補修 P3-1：日誌遺失（或別台做的第一階段）留下的孤兒列——只看內容、只刪空列。
            return sweepOrphans(context: context)
        }
        guard isDue(now: now, mirroringActive: mirroringActive, defaults: defaults, directory: directory) else {
            return Result()
        }
        var result = Result(ran: true)
        let entries = Dictionary(grouping: journal.entries, by: \.kind)

        let profiles = (try? context.fetch(FetchDescriptor<UserProfile>())) ?? []
        for entry in entries[.profile] ?? [] {
            guard let row = profiles.first(where: { $0.persistentModelID == entry.model }), !row.isDeleted else { continue }
            let keeper = profiles.first { $0 !== row && $0.id == row.id && !$0.isDeleted && $0.family != nil }
            if keeper != nil && DuplicateFamilyDetector.relationsAreEmpty(row) {
                context.delete(row)
                result.deleted += 1
            } else {
                // 有東西（例如另一台還沒匯入搬移就在這一列新做了一筆）：不刪，接回保留列所在的家庭（沒有保留列就
                // 回到主家庭），偵測下一次會再找到它、合併卡重新出現。
                if row.family == nil {
                    row.family = keeper?.family ?? families(in: context).primary
                }
                result.kept += 1
            }
        }
        let assignments = (try? context.fetch(FetchDescriptor<TaskAssignment>())) ?? []
        for entry in entries[.assignment] ?? [] {
            guard let row = assignments.first(where: { $0.persistentModelID == entry.model }), !row.isDeleted else { continue }
            let keeperExists = assignments.contains { $0 !== row && $0.id == row.id && !$0.isDeleted }
            if keeperExists && DuplicateFamilyDetector.live(row.instances).isEmpty {
                context.delete(row)
                result.deleted += 1
            } else {
                result.kept += 1
            }
        }
        let templates = (try? context.fetch(FetchDescriptor<TaskTemplate>())) ?? []
        for entry in entries[.template] ?? [] {
            guard let row = templates.first(where: { $0.persistentModelID == entry.model }), !row.isDeleted else { continue }
            // 1.17.5 C：第一階段的輸家範本已脫離家庭（id 可能和容器不同）。脫離家庭或同 id 的保留列還在，而且
            // 沒有指派＝刪；還掛著東西的不刪、接回主家庭（比照小孩段）。
            let keeperExists = templates.contains { $0 !== row && $0.id == row.id && !$0.isDeleted }
            if (row.family == nil || keeperExists) && DuplicateFamilyDetector.live(row.assignments).isEmpty {
                context.delete(row)
                result.deleted += 1
            } else {
                if row.family == nil { row.family = families(in: context).primary }
                result.kept += 1
            }
        }
        let rewards = (try? context.fetch(FetchDescriptor<Reward>())) ?? []
        for entry in entries[.reward] ?? [] {
            guard let row = rewards.first(where: { $0.persistentModelID == entry.model }), !row.isDeleted else { continue }
            let keeperExists = rewards.contains { $0 !== row && $0.id == row.id && !$0.isDeleted }
            if (row.family == nil || keeperExists) && DuplicateFamilyDetector.live(row.redemptions).isEmpty {
                context.delete(row)
                result.deleted += 1
            } else {
                if row.family == nil { row.family = families(in: context).primary }
                result.kept += 1
            }
        }
        let families = (try? context.fetch(FetchDescriptor<Family>())) ?? []
        for entry in entries[.family] ?? [] {
            guard let row = families.first(where: { $0.persistentModelID == entry.model }), !row.isDeleted else { continue }
            let empty = DuplicateFamilyDetector.live(row.profiles).isEmpty
                && DuplicateFamilyDetector.live(row.taskTemplates).isEmpty
                && DuplicateFamilyDetector.live(row.rewards).isEmpty
                && DuplicateFamilyDetector.live(row.levelDefinitions).isEmpty
            let otherFamilyExists = families.contains { $0 !== row && !$0.isDeleted }
            if empty && otherFamilyExists {
                context.delete(row)
                result.deleted += 1
            } else {
                result.kept += 1
            }
        }
        do {
            try context.save()
            DuplicateMergeJournal.clear(directory: directory)
        } catch {
            context.rollback()
            return Result(deleted: 0, kept: result.kept + result.deleted, ran: true)
        }
        return result
    }
}
