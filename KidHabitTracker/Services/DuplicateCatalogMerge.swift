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

/// 偵測：**無副作用**，只看主家庭裡 `!isDeleted` 的列。範本／獎勵用和執行端同一個 `sameIdSources`＋
/// `DuplicateFamilyMerge.pairAcrossSources`，但配對的是 `Probe`（只複製配對會看的欄位），merge 回呼照
/// `dedupeTemplates`／`dedupeRewards` 改 Probe 的標題／isActive／updatedAt／builtinKey，真正的列一個欄位都不動。
@MainActor
enum DuplicateCatalogDetector {

    static func scan(family: Family?) -> DuplicateCatalogScan {
        guard let family, !family.isDeleted else { return .empty }
        let templates = (family.taskTemplates ?? []).filter { !$0.isDeleted }
        let rewards = (family.rewards ?? []).filter { !$0.isDeleted }
        let templateGrouping = groups(templates.map {
            Probe(id: $0.id, createdAt: $0.createdAt, updatedAt: $0.updatedAt, builtinKey: $0.builtinKey,
                  title: $0.title, isActive: $0.isActive, row: $0)
        })
        let rewardGrouping = groups(rewards.map {
            Probe(id: $0.id, createdAt: $0.createdAt, updatedAt: $0.updatedAt, builtinKey: $0.builtinKey,
                  title: $0.title, isActive: $0.isActive, row: $0)
        })

        // 範本合併之後每一列會指到哪個容器（指派分組要用合併後的範本 id，同 `runPhaseOne` 先併範本再收指派）。
        var containerIdOf: [ObjectIdentifier: UUID] = [:]
        for probe in templateGrouping {
            for row in probe.members { containerIdOf[ObjectIdentifier(row)] = probe.id }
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
            templateGroups: templateGrouping.filter { $0.members.count > 1 }.map(\.group),
            rewardGroups: rewardGrouping.filter { $0.members.count > 1 }.map(\.group),
            assignmentGroups: assignmentGroups)
    }

    /// 配對用的替身：只帶 `pairAcrossSources` 會看的欄位（id、builtinKey、標題、isActive）與容器順序
    /// （createdAt、updatedAt）。`members`＝併進它的真正的列（含自己）。
    final class Probe {
        let id: UUID
        let createdAt: Date
        var updatedAt: Date
        var builtinKey: String?
        var title: String
        var isActive: Bool
        var members: [AnyObject]

        init(id: UUID, createdAt: Date, updatedAt: Date, builtinKey: String?, title: String, isActive: Bool, row: AnyObject) {
            self.id = id
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.builtinKey = builtinKey
            self.title = title
            self.isActive = isActive
            self.members = [row]
        }

        var group: DuplicateCatalogScan.Group {
            .init(containerId: id, title: title.trimmingCharacters(in: .whitespacesAndNewlines), count: members.count)
        }

        /// 同 `templateOrder`／`rewardOrder`。
        static func order(_ a: Probe, _ b: Probe) -> Bool { (a.createdAt, a.updatedAt) < (b.createdAt, b.updatedAt) }
    }

    /// 跑一次和執行端相同的配對（`sameIdSources`＋`pairAcrossSources`）。回傳留下的容器（照容器順序）。
    private static func groups(_ probes: [Probe]) -> [Probe] {
        var absorbed: Set<ObjectIdentifier> = []
        DuplicateFamilyMerge.pairAcrossSources(
            DuplicateFamilyMerge.sameIdSources(probes, order: Probe.order, id: \.id),
            order: Probe.order, id: \.id, builtinKey: \.builtinKey, title: \.title, isActive: \.isActive
        ) { a, b in
            // 容器選法與欄位取新同 `dedupeTemplates`／`dedupeRewards`（只模擬配對會看的欄位）。
            let (container, loser) = !Probe.order(b, a) ? (a, b) : (b, a)
            if loser.updatedAt > container.updatedAt {
                container.title = loser.title
                container.isActive = loser.isActive
                container.updatedAt = loser.updatedAt
            }
            if container.builtinKey == nil { container.builtinKey = loser.builtinKey }
            container.members += loser.members
            absorbed.insert(ObjectIdentifier(loser))
            return container
        }
        return probes.filter { !absorbed.contains(ObjectIdentifier($0)) }.sorted(by: Probe.order)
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

    /// `proof` 只是型別上的守門（只有 `ParentPINGateSheet` 鑄得出來）。範本／獎勵按 id 分組、每組當一個來源（`sameIdSources`）交給
    /// `runPhaseOne` 同一組 `dedupeTemplates`／`dedupeRewards`（三層規則、容器、欄位取新、指派／兌換改指容器、
    /// 輸家 `family = nil`、不加墓碑全部沿用）；指派用同一個 `collapseDuplicateAssignments`，之後跑同指派同日去重。
    /// 不寫本機備份檔：輸家列只是脫離家庭，第二階段預設關閉、不會被刪。
    @discardableResult
    static func run(family: Family, proof: ParentPINProof, now: Date = Date(), context: ModelContext,
                    journalDirectory: URL? = nil) throws -> Outcome {
        _ = proof
        let before = DuplicateCatalogDetector.scan(family: family)
        let templates = (family.taskTemplates ?? []).filter { !$0.isDeleted }
        let rewards = (family.rewards ?? []).filter { !$0.isDeleted }
        let templateLosers = DuplicateFamilyMerge.dedupeTemplates(
            sources: DuplicateFamilyMerge.sameIdSources(templates, order: DuplicateFamilyMerge.templateOrder, id: \.id),
            keeperFamily: family, now: now)
        let rewardLosers = DuplicateFamilyMerge.dedupeRewards(
            sources: DuplicateFamilyMerge.sameIdSources(rewards, order: DuplicateFamilyMerge.rewardOrder, id: \.id),
            keeperFamily: family, now: now)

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
