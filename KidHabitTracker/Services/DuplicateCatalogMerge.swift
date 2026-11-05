import Foundation
import SwiftData

// MARK: - 1.17.5 第二段：主家庭內的重複範本／獎勵／指派（家長確認後才整理）

struct DuplicateCatalogScan {
    struct Group: Identifiable {
        let containerId: UUID
        let title: String
        let count: Int
        var id: UUID { containerId }
    }

    struct AssignmentGroup: Identifiable {
        let childId: UUID
        let templateId: UUID
        let count: Int
        var id: String { "\(childId.uuidString)-\(templateId.uuidString)-\(count)" }
    }

    let templateGroups: [Group]
    let rewardGroups: [Group]
    let assignmentGroups: [AssignmentGroup]

    var duplicateAssignmentCount: Int { assignmentGroups.reduce(0) { $0 + $1.count - 1 } }
    var needsTidy: Bool { !templateGroups.isEmpty || !rewardGroups.isEmpty || !assignmentGroups.isEmpty }

    static var empty: DuplicateCatalogScan { DuplicateCatalogScan(templateGroups: [], rewardGroups: [], assignmentGroups: []) }
}

/// 偵測：**無副作用**，只看主家庭裡 `!isDeleted` 的列。範本／獎勵用和 `runPhaseOne` 同一個
/// `DuplicateFamilyMerge.pairAcrossSources`（每一列當成自己的來源），merge 回呼只記分組、不改任何欄位。
@MainActor
enum DuplicateCatalogDetector {

    static func scan(family: Family?) -> DuplicateCatalogScan {
        guard let family, !family.isDeleted else { return .empty }
        let templates = (family.taskTemplates ?? []).filter { !$0.isDeleted }
        let rewards = (family.rewards ?? []).filter { !$0.isDeleted }
        let templateGrouping = groups(templates, order: DuplicateFamilyMerge.templateOrder,
                                      id: \.id, builtinKey: \.builtinKey, title: \.title, isActive: \.isActive)
        let rewardGrouping = groups(rewards, order: DuplicateFamilyMerge.rewardOrder,
                                    id: \.id, builtinKey: \.builtinKey, title: \.title, isActive: \.isActive)

        // 範本合併之後每一列會指到哪個容器（指派分組要用合併後的範本 id，同 `runPhaseOne` 先併範本再收指派）。
        var containerIdOf: [ObjectIdentifier: UUID] = [:]
        for (container, members) in templateGrouping.all {
            for row in members { containerIdOf[ObjectIdentifier(row)] = container.id }
        }

        var assignmentGroups: [DuplicateCatalogScan.AssignmentGroup] = []
        let children = (family.profiles ?? []).filter { $0.role == .child && !$0.isDeleted }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        for child in children {
            let active = (child.assignments ?? []).filter {
                $0.isActive && !$0.isDeleted && $0.template != nil && $0.assignedTo === child
            }
            let byTemplate = Dictionary(grouping: active) { a -> UUID in
                let t = a.template!
                return containerIdOf[ObjectIdentifier(t)] ?? t.id
            }
            for (templateId, group) in byTemplate.sorted(by: { $0.key.uuidString < $1.key.uuidString })
            where group.count > 1 {
                // 1.17.5 B 同一條：組內再按 `sameSchedule` 分（排程不同的兩筆都留，不算重複）。
                let sorted = group.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
                var buckets: [[TaskAssignment]] = []
                for row in sorted {
                    if let i = buckets.firstIndex(where: { DuplicateFamilyMerge.sameSchedule($0[0], row) }) {
                        buckets[i].append(row)
                    } else {
                        buckets.append([row])
                    }
                }
                for bucket in buckets where bucket.count > 1 {
                    assignmentGroups.append(.init(childId: child.id, templateId: templateId, count: bucket.count))
                }
            }
        }

        return DuplicateCatalogScan(
            templateGroups: templateGrouping.duplicates.map { .init(containerId: $0.0.id, title: $0.0.title, count: $0.1.count) },
            rewardGroups: rewardGrouping.duplicates.map { .init(containerId: $0.0.id, title: $0.0.title, count: $0.1.count) },
            assignmentGroups: assignmentGroups)
    }

    /// 用 `pairAcrossSources` 跑一次（每列一個來源）、只記「誰併進誰」。回傳每個容器與它的成員（含自己），
    /// `duplicates` 只留成員 > 1 的、照容器順序排。
    private static func groups<Row: AnyObject>(
        _ rows: [Row],
        order: @escaping (Row, Row) -> Bool,
        id: (Row) -> UUID,
        builtinKey: (Row) -> String?,
        title: (Row) -> String,
        isActive: (Row) -> Bool
    ) -> (all: [(Row, [Row])], duplicates: [(Row, [Row])]) {
        let sorted = rows.sorted(by: order)
        var members: [ObjectIdentifier: [Row]] = [:]
        for row in sorted { members[ObjectIdentifier(row)] = [row] }
        DuplicateFamilyMerge.pairAcrossSources(
            sorted.map { [$0] }, order: order, id: id, builtinKey: builtinKey, title: title, isActive: isActive
        ) { a, b in
            // 容器選法同 `dedupeTemplates`／`dedupeRewards`。
            let (container, loser) = !order(b, a) ? (a, b) : (b, a)
            members[ObjectIdentifier(container), default: [container]] += members[ObjectIdentifier(loser)] ?? [loser]
            members[ObjectIdentifier(loser)] = nil
            return container
        }
        let all = sorted.compactMap { row in members[ObjectIdentifier(row)].map { (row, $0) } }
        return (all, all.filter { $0.1.count > 1 })
    }
}

// MARK: - 執行（家長按［整理］＋PIN）

@MainActor
enum DuplicateCatalogMerge {

    struct Outcome: Equatable {
        let templatesMerged: Int
        let rewardsMerged: Int
        let assignmentsRetired: Int
    }

    /// `proof` 只是型別上的守門（只有 `ParentPINGateSheet` 鑄得出來）。範本／獎勵每一列當成自己的來源交給
    /// `runPhaseOne` 同一組 `dedupeTemplates`／`dedupeRewards`（三層規則、容器、欄位取新、指派／兌換改指容器、
    /// 輸家 `family = nil`、不加墓碑全部沿用）；指派用同一個 `collapseDuplicateAssignments`，之後跑同指派同日去重。
    /// 不寫本機備份檔：輸家列只是脫離家庭，第二階段預設關閉、不會被刪。
    @discardableResult
    static func run(family: Family, proof: ParentPINProof, now: Date = Date(), context: ModelContext,
                    journalDirectory: URL? = nil) throws -> Outcome {
        _ = proof
        let before = DuplicateCatalogDetector.scan(family: family)
        let templates = (family.taskTemplates ?? []).filter { !$0.isDeleted }.sorted(by: DuplicateFamilyMerge.templateOrder)
        let rewards = (family.rewards ?? []).filter { !$0.isDeleted }.sorted(by: DuplicateFamilyMerge.rewardOrder)
        let templateLosers = DuplicateFamilyMerge.dedupeTemplates(sources: templates.map { [$0] }, keeperFamily: family, now: now)
        let rewardLosers = DuplicateFamilyMerge.dedupeRewards(sources: rewards.map { [$0] }, keeperFamily: family, now: now)

        var retired: [TaskAssignment] = []
        let children = (family.profiles ?? []).filter { $0.role == .child && !$0.isDeleted }
        for child in children {
            retired += DuplicateFamilyMerge.collapseDuplicateAssignments(of: child, keeperFamily: family, now: now,
                                                                         context: context)
            DuplicateFamilyMerge.dedupeSameDayInstances(of: child, context: context)
        }

        do {
            try context.save()
        } catch {
            context.rollback()
            throw DuplicateMergeError.saveFailed(String(describing: error))
        }

        // 日誌：同一個 `DuplicateMergeJournal`（既有就接著寫）。比照第一階段重設 `phaseOneAt`／`exportSeenAt`，
        // 第二階段要等這次整理之後的匯出才動手。寫不成時 `write` 會記診斷（同步實驗室顯示），整理本身已存檔。
        if !templateLosers.isEmpty || !rewardLosers.isEmpty || !retired.isEmpty {
            var journal = DuplicateMergeJournal.load(directory: journalDirectory)
                ?? DuplicateMergeJournal(phaseOneAt: now, exportSeenAt: nil, entries: [])
            journal.phaseOneAt = now
            journal.exportSeenAt = nil
            journal.entries += templateLosers.map { .init(kind: .template, model: $0.persistentModelID, entityId: $0.id) }
            journal.entries += rewardLosers.map { .init(kind: .reward, model: $0.persistentModelID, entityId: $0.id) }
            journal.entries += retired.map { .init(kind: .assignment, model: $0.persistentModelID, entityId: $0.id) }
            try? journal.write(directory: journalDirectory)
        }

        return Outcome(templatesMerged: before.templateGroups.count, rewardsMerged: before.rewardGroups.count,
                       assignmentsRetired: retired.count)
    }
}
