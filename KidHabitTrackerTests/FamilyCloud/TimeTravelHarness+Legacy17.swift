import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

// MARK: - ≤1.7 的舊版裝置（1.17.4，`DESIGN_dup_children_guard.md` 第 4 節 G20）
//
// 1.7.1（`dba69fa^`，78dae68）已上架、改不了的兩個行為，照原始碼逐行抄成測試內副本：
//
//   writeLegacyV3 ── 1.7 的 `syncNow` → `upload`：version 3、沒有任何時鐘、`children` 取**整個 store** 的小孩
//                    （1.7 傳的是 `allProfiles`，跨 Family 全部帶上），`saveOverwriting` 盲寫（ext 欄位保留）。
//                    記錄的最後寫入者＝`asUser`（G22）：同一個 Apple ID 寫的時候伺服器回 `__defaultOwner__`。
//   apply17 ──────── 1.7 的「收到同步資料」［套用］＝`applyFamilySnapshot`：等級全刪重插（新 UUID、沒有 builtinKey）、
//                    獎勵與範本全刪重插（id 保留，範本 cascade 帶走指派與實例）、快照裡沒有的小孩直接刪、
//                    星星直接寫入不推時鐘。
//   l17ShowsSyncAlert ─ 1.7 冷啟動要不要跳「收到同步資料」（`fetchIfUpdatedByOtherDevice`）：記錄的 `deviceName`
//                    和那台自己的識別碼**不同**（或沒有）就跳。
//
// 來源：`git show "dba69fa^:KidHabitTracker/Views/Parent/SettingsView.swift"` 1629-1745（格式）、1762-1880（套用）；
// `git show "dba69fa^:KidHabitTracker/Services/CloudKitSyncService.swift"` 70-92（upload）、124-141（判斷）。
// 這裡用的是**現在的** model（欄位多了也照 1.7 的寫法只碰 1.7 認得的那幾個）。

/// 1.7 的 `FamilySnapshotData`（version 3）。名字加前綴，和現在的 `FamilySnapshotData` 分開。
struct Legacy17Snapshot: Codable {
    let version: Int
    let exportedAt: Date
    let familyName: String
    let parentPINHash: String?
    let parentPINSalt: String?
    let levelDefinitions: [LevelSnap]
    let taskTemplates: [TemplateSnap]
    let rewards: [RewardSnap]
    let children: [ChildSnap]

    struct LevelSnap: Codable {
        let order: Int
        let name: String
        let requiredStars: Int
        let iconName: String
    }

    struct TemplateSnap: Codable {
        let id: UUID?
        let title: String
        let taskDescription: String?
        let iconName: String
        let category: String
        let difficulty: String
        let pointValue: Int
        let requiresProof: Bool
        let sortOrder: Int?
    }

    struct RewardSnap: Codable {
        let id: UUID?
        let title: String
        let iconName: String
        let cost: Int
        let tier: String
        let rewardDescription: String?
        let sortOrder: Int?
    }

    struct ChildSnap: Codable {
        let id: UUID?
        let name: String
        let avatarName: String
        let currentStars: Int
        let totalStarsEarned: Int
        let currentStreak: Int
        let longestStreak: Int
        let assignments: [AssignmentSnap]
    }

    struct AssignmentSnap: Codable {
        let templateId: UUID?
        let templateTitle: String
        let recurrenceRule: String
        let isActive: Bool
    }

    /// L17:SettingsView.swift:1690-1723 逐行照抄（`profiles` 是 1.7 傳進來的 `allProfiles`）。
    init(from family: Family, profiles: [UserProfile]) {
        self.version = 3
        self.exportedAt = Date()
        self.familyName = family.name
        self.parentPINHash = family.parentPIN
        self.parentPINSalt = family.parentPINSalt

        self.levelDefinitions = (family.levelDefinitions ?? [])
            .sorted { $0.order < $1.order }
            .map { LevelSnap(order: $0.order, name: $0.name, requiredStars: $0.requiredStars, iconName: $0.iconName) }

        self.taskTemplates = (family.taskTemplates ?? [])
            .filter { $0.isActive }
            .map { TemplateSnap(id: $0.id, title: $0.title, taskDescription: $0.taskDescription, iconName: $0.iconName,
                                category: $0.category.rawValue, difficulty: $0.difficulty.rawValue,
                                pointValue: $0.pointValue, requiresProof: $0.requiresProof, sortOrder: $0.sortOrder) }

        self.rewards = (family.rewards ?? [])
            .filter { $0.isActive }
            .map { RewardSnap(id: $0.id, title: $0.title, iconName: $0.iconName, cost: $0.cost, tier: $0.tier.rawValue,
                              rewardDescription: $0.rewardDescription, sortOrder: $0.sortOrder) }

        self.children = profiles
            .filter { $0.role == .child }
            .map { child in
                let assignments = (child.assignments ?? [])
                    .map { AssignmentSnap(templateId: $0.template?.id, templateTitle: $0.template?.title ?? "",
                                          recurrenceRule: $0.recurrenceRuleRaw, isActive: $0.isActive) }
                return ChildSnap(
                    id: child.id,
                    name: child.name,
                    avatarName: child.avatarName,
                    currentStars: child.currentStars,
                    totalStarsEarned: child.totalStarsEarned,
                    currentStreak: child.streakRecord?.currentStreak ?? 0,
                    longestStreak: child.streakRecord?.longestStreak ?? 0,
                    assignments: assignments
                )
            }
    }

    /// 1.7 的 `upload` 用的 encoder（iso8601，沒有 sortedKeys）。
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

@MainActor
extension TimeTravelSyncHarness {

    // MARK: G20：1.7 的盲寫

    /// 同一個 Apple ID 的 ≤1.7 裝置寫 family-<code>：`device` 的 store 匯出成 v3（小孩取整個 store），經
    /// `saveOverwritingFamilyRecord` 疊上 1.16 的四個 key（ext 保留），最後寫入者設成 `asUser`（G22）。
    /// `family` nil＝`device.family`（1.7 用的是 `families.first`，多 Family 的劇本自己指定）。
    /// 權限：1.7 和建立者同一個 Apple ID（公開庫 `_creator`＝Write），所以以記錄的建立者身分寫，寫完把身分換回來。
    @discardableResult
    func writeLegacyV3(from device: TimeTravelDevice, family: Family? = nil, deviceName: String,
                       asUser: String?) async throws -> Legacy17Snapshot {
        let source = family ?? device.family
        let allProfiles = try device.context.fetch(FetchDescriptor<UserProfile>())
        let snapshot = Legacy17Snapshot(from: source, profiles: allProfiles)
        let data = try Legacy17Snapshot.encoder.encode(snapshot)
        let restoreMe = current?.me
        await gateway.setMe(creatorId)
        try await gateway.saveOverwritingFamilyRecord(name: familyName, fields: [
            "familyCode": .string(code),
            "dataJSON": .data(data),
            "updatedAt": .date(Date()),
            "deviceName": .string(deviceName)
        ], lastModifier: asUser)
        await gateway.setMe(restoreMe)
        return snapshot
    }

    /// 伺服器上目前的 dataJSON 以 1.7 的格式解出來（1.7 讀 v4 也是這樣：認得的欄位照讀、其他丟掉）。
    func serverSnapshotAs17() async throws -> Legacy17Snapshot {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        return try Legacy17Snapshot.decoder.decode(Legacy17Snapshot.self, from: data)
    }

    /// 1.7 冷啟動會不會跳「收到同步資料」（L17:CloudKitSyncService.swift:124-141）：記錄的 `deviceName` 和
    /// 那台自己的識別碼相同才不跳；沒有 `deviceName` 一樣會跳。
    func l17ShowsSyncAlert(ownDeviceName: String) async -> Bool {
        let deviceName = await gateway.fields(of: familyName)["deviceName"]?.stringValue
        if let deviceName, deviceName == ownDeviceName { return false }
        return true
    }

    // MARK: G20：1.7 的［套用］

    /// L17:SettingsView.swift:1762-1880 `applyFamilySnapshot` 的測試內副本（套用到 `family`，1.7 用的是
    /// `families.first`）。等級沒有 builtinKey、新 UUID；獎勵與範本 id 保留；快照沒有的小孩（id 與名字都對不上）刪掉；
    /// 星星直接寫、不推時鐘。只在 `device` 的 context 動手。
    func apply17(_ snapshot: Legacy17Snapshot, on device: TimeTravelDevice, family: Family) throws {
        let modelContext = device.context
        family.name = snapshot.familyName

        for ld in (family.levelDefinitions ?? []) { modelContext.delete(ld) }
        for lvl in snapshot.levelDefinitions {
            let ld = LevelDefinition(family: family, order: lvl.order,
                                     name: lvl.name, requiredStars: lvl.requiredStars, iconName: lvl.iconName)
            modelContext.insert(ld)
        }

        for rwd in (family.rewards ?? []) { modelContext.delete(rwd) }
        for rwd in snapshot.rewards {
            let tier = RewardTier(rawValue: rwd.tier) ?? .small
            let r = Reward(family: family, title: rwd.title, rewardDescription: rwd.rewardDescription,
                           iconName: rwd.iconName, cost: rwd.cost, tier: tier, sortOrder: rwd.sortOrder ?? 0)
            if let id = rwd.id { r.id = id }
            modelContext.insert(r)
        }

        for tmpl in (family.taskTemplates ?? []) { modelContext.delete(tmpl) }
        var templatesByTitle: [String: TaskTemplate] = [:]
        var templatesById: [UUID: TaskTemplate] = [:]
        for tmpl in snapshot.taskTemplates {
            let cat = TaskCategory(rawValue: tmpl.category) ?? .chores
            let diff = Difficulty(rawValue: tmpl.difficulty) ?? .easy
            let t = TaskTemplate(family: family, title: tmpl.title, taskDescription: tmpl.taskDescription,
                                 iconName: tmpl.iconName, category: cat, difficulty: diff,
                                 requiresProof: tmpl.requiresProof, sortOrder: tmpl.sortOrder ?? 0)
            if let id = tmpl.id {
                t.id = id
                templatesById[id] = t
            }
            modelContext.insert(t)
            templatesByTitle[tmpl.title] = t
        }

        let existingChildren = (family.profiles ?? []).filter { $0.role == .child }
        let importedIds = Set(snapshot.children.compactMap { $0.id })
        let importedNames = Set(snapshot.children.map { $0.name })
        if !(snapshot.children.isEmpty && !existingChildren.isEmpty) {
            for child in existingChildren
            where !importedIds.contains(child.id) && !importedNames.contains(child.name) {
                modelContext.delete(child)
            }
        }
        for childSnap in snapshot.children {
            let child: UserProfile
            if let snapId = childSnap.id,
               let existing = existingChildren.first(where: { $0.id == snapId }) {
                child = existing
                child.name = childSnap.name
            } else if let existing = existingChildren.first(where: {
                $0.name == childSnap.name && !importedIds.contains($0.id)
            }) {
                child = existing
            } else {
                child = UserProfile(family: family, name: childSnap.name, role: .child, avatarName: childSnap.avatarName)
                if let snapId = childSnap.id { child.id = snapId }
                modelContext.insert(child)
                let streak = StreakRecord(child: child)
                modelContext.insert(streak)
            }
            child.currentStars = childSnap.currentStars
            child.totalStarsEarned = childSnap.totalStarsEarned
            if let streak = child.streakRecord {
                streak.currentStreak = childSnap.currentStreak
                streak.longestStreak = childSnap.longestStreak
            }
            for asnSnap in childSnap.assignments where asnSnap.isActive {
                let template: TaskTemplate?
                if let tid = asnSnap.templateId, let byId = templatesById[tid] {
                    template = byId
                } else {
                    template = templatesByTitle[asnSnap.templateTitle]
                }
                guard let template else { continue }
                let rule = RecurrenceRule.decode(asnSnap.recurrenceRule)
                let assignment = TaskAssignment(template: template, assignedTo: child, recurrenceRule: rule)
                modelContext.insert(assignment)
            }
        }

        try modelContext.save()
        TaskSchedulerService.reconcileAssignments(in: modelContext, for: family)
        TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
    }
}
