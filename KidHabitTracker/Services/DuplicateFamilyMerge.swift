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
//   第二階段：只刪日誌裡、而且再確認一次「沒有任何關係、同 id 的保留列還在」的列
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
    /// 審查補修 P3-1（骨架）：同 id、保留列存在、不屬於任何家庭、八種關係全空的孤兒列。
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
                             duplicateChildren: duplicates, sameNameDifferentId: sameName)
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

    /// 星星群組預設採哪一列：星星時鐘（`starsUpdatedAt ?? updatedAt`）最新（不取 max、不加總）。
    static func defaultStarsRow(_ rows: [UserProfile]) -> UserProfile? {
        rows.max { lhs, rhs in
            let l = lhs.starsUpdatedAt ?? lhs.updatedAt, r = rhs.starsUpdatedAt ?? rhs.updatedAt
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

    /// PIN 接受群組裡任何一個 Family 的密碼。
    func verifyPIN(_ pin: String, now: Date = .now) -> ParentPINProof? {
        for family in familiesForPIN {
            if let proof = ParentPINProof.verify(pin: pin, family: family, now: now) { return proof }
        }
        return nil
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

        // 2. 範本／獎勵／等級同 id 去重。
        journalTemplates = dedupeTemplates(in: keeperFamily)
        journalRewards = dedupeRewards(in: keeperFamily)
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
            dedupeLeaves(of: merge.keeper, context: context)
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
        journal.save(directory: journalDirectory)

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

    /// 同 id 範本：容器＝`createdAt` 最早；欄位取 `updatedAt` 新者；`builtinKey` 非 nil 勝。輸家的指派改指容器，
    /// 輸家本身（有 cascade 關係）記日誌、第二階段刪。
    private static func dedupeTemplates(in family: Family) -> [TaskTemplate] {
        var losers: [TaskTemplate] = []
        let groups = Dictionary(grouping: family.taskTemplates ?? [], by: \.id).filter { $0.value.count > 1 }
        for (_, rows) in groups {
            let sorted = rows.sorted { ($0.createdAt, $0.updatedAt) < ($1.createdAt, $1.updatedAt) }
            let container = sorted[0]
            let newest = rows.max { $0.updatedAt < $1.updatedAt } ?? container
            let key = rows.compactMap(\.builtinKey).first
            if newest !== container {
                container.title = newest.title
                container.taskDescription = newest.taskDescription
                container.iconName = newest.iconName
                container.category = newest.category
                container.difficulty = newest.difficulty
                container.pointValue = newest.pointValue
                container.requiresProof = newest.requiresProof
                container.isActive = newest.isActive
                container.sortOrder = newest.sortOrder
                container.updatedAt = newest.updatedAt
            }
            if container.builtinKey == nil { container.builtinKey = key }
            for loser in sorted.dropFirst() {
                for a in loser.assignments ?? [] { a.template = container }
                losers.append(loser)
            }
        }
        return losers
    }

    private static func dedupeRewards(in family: Family) -> [Reward] {
        var losers: [Reward] = []
        let groups = Dictionary(grouping: family.rewards ?? [], by: \.id).filter { $0.value.count > 1 }
        for (_, rows) in groups {
            let sorted = rows.sorted { ($0.createdAt, $0.updatedAt) < ($1.createdAt, $1.updatedAt) }
            let container = sorted[0]
            let newest = rows.max { $0.updatedAt < $1.updatedAt } ?? container
            let key = rows.compactMap(\.builtinKey).first
            if newest !== container {
                container.title = newest.title
                container.rewardDescription = newest.rewardDescription
                container.iconName = newest.iconName
                container.cost = newest.cost
                container.tier = newest.tier
                container.isActive = newest.isActive
                container.sortOrder = newest.sortOrder
                container.updatedAt = newest.updatedAt
            }
            if container.builtinKey == nil { container.builtinKey = key }
            for loser in sorted.dropFirst() {
                for r in loser.redemptions ?? [] { r.reward = container }
                losers.append(loser)
            }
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
    /// （`updatedAt` 新者）、徽章（同 `badgeId` 留 `earnedAt` 早者）。日記不收。
    private static func dedupeLeaves(of keeper: UserProfile, context: ModelContext) {
        let instances = (keeper.assignments ?? []).flatMap { $0.instances ?? [] } + (keeper.makeupInstances ?? [])
        for (_, rows) in Dictionary(grouping: instances, by: \.id) where rows.count > 1 {
            let winner = instanceWinner(rows)
            for row in rows where row !== winner { context.delete(row) }
        }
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
/// 錄音照片本體）。位置與保留期比照 `PreActivationBackup`（同一個目錄、`<code>-` 開頭：離開／只清除這台時
/// `PreActivationBackup.clear(code:)` 一起清掉，設定頁「雙向同步前的備份」也列得出來）。
enum DuplicateMergeBackup {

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
        let kind: String
        let createdAt: Date
        let families: [FamilyCopy]
        let children: [ChildRow]
        let diary: [DiaryItem]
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
            }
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
        let prefix = code.isEmpty ? "local" : code
        let url = directory.appendingPathComponent("\(prefix)-merge-\(formatter.string(from: now)).json")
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
        let target = Self.url(in: directory)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder.snapshotEncoder.encode(self) {
            try? data.write(to: target, options: .atomic)
        }
    }

    /// 審查補修 P3-1（骨架）：最近一次日誌寫入失敗的說明（診斷用）。
    static let lastWriteErrorKey = "duplicateMerge.lastJournalError"
    static func lastWriteError(defaults: UserDefaults = .standard) -> String? { nil }
    func write(directory: URL? = nil) throws { save(directory: directory) }

    static func clear(directory: URL? = nil) {
        try? FileManager.default.removeItem(at: url(in: directory))
    }
}

/// D2-6：第二階段（刪空列）。
@MainActor
enum DuplicateMergePhaseTwo {

    /// 觀察到匯出之後再等多久。
    static let delay: TimeInterval = 600
    /// 本機開關（預設開）。關掉＝第二階段整個不跑（日誌留著，空殼也留著）。
    static let enabledKey = "duplicateMerge.phaseTwoEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) == nil ? true : defaults.bool(forKey: enabledKey)
    }

    struct Result: Equatable {
        var deleted = 0
        /// 再確認時還有內容（或保留列不見了）而留下的列。
        var kept = 0
        var ran = false
    }

    /// `KidHabitTrackerApp.handleMirrorEvent` 收到匯出事件結束時呼叫。
    @discardableResult
    static func noteMirrorExport(startedAt: Date?, endedAt: Date, succeeded: Bool, directory: URL? = nil) -> Bool {
        guard succeeded, var journal = DuplicateMergeJournal.load(directory: directory),
              journal.exportSeenAt == nil,
              let startedAt, startedAt > journal.phaseOneAt else { return true }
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

    private static func families(in context: ModelContext) -> [Family] {
        ((try? context.fetch(FetchDescriptor<Family>())) ?? []).filter { !$0.isDeleted }
    }

    /// 時機到了就刪：只刪日誌裡、而且再確認一次「沒有任何關係、同 id 的保留列還在」的列。有東西的不刪（下次
    /// 偵測會再找到它們）。跑完清掉日誌。
    @discardableResult
    static func runIfDue(context: ModelContext, now: Date = Date(), mirroringActive: Bool,
                         defaults: UserDefaults = .standard, directory: URL? = nil) -> Result {
        guard isDue(now: now, mirroringActive: mirroringActive, defaults: defaults, directory: directory),
              let journal = DuplicateMergeJournal.load(directory: directory) else { return Result() }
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
            let keeperExists = templates.contains { $0 !== row && $0.id == row.id && !$0.isDeleted }
            if keeperExists && DuplicateFamilyDetector.live(row.assignments).isEmpty {
                context.delete(row)
                result.deleted += 1
            } else {
                result.kept += 1
            }
        }
        let rewards = (try? context.fetch(FetchDescriptor<Reward>())) ?? []
        for entry in entries[.reward] ?? [] {
            guard let row = rewards.first(where: { $0.persistentModelID == entry.model }), !row.isDeleted else { continue }
            let keeperExists = rewards.contains { $0 !== row && $0.id == row.id && !$0.isDeleted }
            if keeperExists && DuplicateFamilyDetector.live(row.redemptions).isEmpty {
                context.delete(row)
                result.deleted += 1
            } else {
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
