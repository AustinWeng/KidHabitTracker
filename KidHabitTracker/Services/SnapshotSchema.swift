import Foundation
import SwiftData

// MARK: - Family Snapshot DTO (wire format, schema v4)
//
// The single JSON payload synced through the CloudKit public database
// (record "family-<code>", field dataJSON) and written by file export.
//
// Version history:
//   v2  — templates/rewards/children by title/name, no ids
//   v3  — 1.7.1: UUID identity (`id`, `templateId`), taskDescription, sortOrder
//   v4  — 1.8: updatedAt on every snap, tombstones, task instances (30d),
//         redemptions (90d), achievements, full streak fields, gender &
//         growth records (fields defined now, populated in Stage S3)
//
// Backward compatibility rules (hard requirements):
//   * Every v4-only field is Optional, so v2/v3 JSON still decodes here
//     (missing key → nil) and v4 JSON decodes on 1.7 clients (unknown keys
//     ignored). A 1.7 client that syncs after a v4 client will still
//     overwrite the cloud record wholesale (last-writer-wins) — we cannot
//     change shipped behaviour. The v4 client compensates on its next sync:
//     read-merge-write restores anything the old client clobbered, because
//     the v4 device still holds the full local state plus tombstones. Once
//     every family device runs 1.8+, merging is fully stable.
//   * Do not rename or change the type of any existing key.
struct FamilySnapshotData: Codable {
    /// Current schema version written by this build.
    static let currentVersion = 4

    let version: Int
    let exportedAt: Date
    let familyName: String
    // PRIVACY (S2.1.1): the parent PIN hash/salt is deliberately NOT part of
    // the wire format anymore. v2–v3 (and S1-era v4) snapshots carried
    // `parentPINHash`/`parentPINSalt` so Join could inherit the PIN; since
    // 1.8 the fields are gone from this struct, so decoding any old snapshot
    // silently drops them (unknown JSON keys are ignored) and exports never
    // write them. Join instead forces the joining device to set its own
    // parent PIN (see ProfilePickerView / SettingsView join flows).
    let levelDefinitions: [LevelSnap]
    let taskTemplates: [TemplateSnap]
    let rewards: [RewardSnap]
    let children: [ChildSnap]

    // MARK: v4 fields (all optional — see compatibility rules above)

    /// Deletion markers; union-merged across devices. See `Tombstone`.
    let tombstones: [TombstoneSnap]?
    /// Task instances from the last 30 days. Photo proof assets are
    /// deliberately NOT included (`proofPhotoPath` is a device-local file
    /// path; the picture itself never leaves the device via this channel).
    let instances: [InstanceSnap]?
    /// Reward redemptions from the last 90 days.
    let redemptions: [RedemptionSnap]?
    /// Earned badges (small, unbounded set — synced whole).
    let achievements: [AchievementSnap]?
    /// 1.9 agreement records (扣星＋補救), synced whole (a family logs a
    /// few dozen a year; revocations travel as `penalty` tombstones).
    /// Optional so 1.8-era v4 snapshots still decode (missing key → nil)
    /// and 1.8 clients ignore the unknown key.
    let penalties: [PenaltySnap]?
    /// 1.9 family agreement settings (每日扣星上限). All optional — see
    /// compatibility rules above. Arbitrated by `penaltySettingsUpdatedAt`
    /// (newer wins; nil loses to any set value).
    let penaltyCapEnabled: Bool?
    let penaltyCap: Int?
    let penaltySettingsUpdatedAt: Date?
    /// 1.16 旅行回憶家庭共享（TRAVEL_SHARE_1.16_SPEC 決策 3／4）：owner 建好
    /// zone-wide CKShare 後把 URL／owner／世代寫進 Family，隨快照傳給其他裝置。
    /// 全 optional、版本號維持 4（見上方相容規則）：1.15 快照缺 key → nil；
    /// 1.15 裝置 last-writer-wins 覆寫雲端紀錄時會剝掉這幾欄，所以 merge 規則
    /// 是「remote nil 輸給本機非 nil」，1.16 裝置下一輪讀-併-寫就補回。
    /// 仲裁：`travelShareGeneration` 高者贏；同 generation 以
    /// `travelShareUpdatedAt` **較早**者贏（先建好 share 的人是 owner）。
    let travelShareURL: String?
    let travelShareUpdatedAt: Date?
    let travelShareGeneration: Int?
    let travelOwnerRecordName: String?

    struct LevelSnap: Codable {
        /// v4; v3 and earlier levels have no id — merge falls back to `order`.
        let id: UUID?
        let order: Int
        let name: String
        let requiredStars: Int
        let iconName: String
        let updatedAt: Date?
        /// 1.10: stable built-in identity key. Optional + defaulted init so
        /// pre-1.10 snapshots decode (missing key → nil) and 1.8/1.9 clients
        /// ignore the unknown key — same additive pattern as `penalties`.
        let builtinKey: String?

        init(
            id: UUID?, order: Int, name: String, requiredStars: Int,
            iconName: String, updatedAt: Date?, builtinKey: String? = nil
        ) {
            self.id = id
            self.order = order
            self.name = name
            self.requiredStars = requiredStars
            self.iconName = iconName
            self.updatedAt = updatedAt
            self.builtinKey = builtinKey
        }
    }

    // v3 fields (`id`, `templateId`, `taskDescription`, `sortOrder`) are all
    // optional so pre-v3 snapshots still decode (missing key → nil) and old
    // clients simply ignore the extra keys. When an id is present, import
    // matches by id instead of by title/name, so renames no longer break the
    // link between devices.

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
        let updatedAt: Date?
        /// 1.10: stable built-in identity key — see LevelSnap.builtinKey.
        let builtinKey: String?

        init(
            id: UUID?, title: String, taskDescription: String?,
            iconName: String, category: String, difficulty: String,
            pointValue: Int, requiresProof: Bool, sortOrder: Int?,
            updatedAt: Date?, builtinKey: String? = nil
        ) {
            self.id = id
            self.title = title
            self.taskDescription = taskDescription
            self.iconName = iconName
            self.category = category
            self.difficulty = difficulty
            self.pointValue = pointValue
            self.requiresProof = requiresProof
            self.sortOrder = sortOrder
            self.updatedAt = updatedAt
            self.builtinKey = builtinKey
        }
    }

    struct RewardSnap: Codable {
        let id: UUID?
        let title: String
        let iconName: String
        let cost: Int
        let tier: String
        let rewardDescription: String?
        let sortOrder: Int?
        let updatedAt: Date?
        /// 1.10: stable built-in identity key — see LevelSnap.builtinKey.
        let builtinKey: String?

        init(
            id: UUID?, title: String, iconName: String, cost: Int,
            tier: String, rewardDescription: String?, sortOrder: Int?,
            updatedAt: Date?, builtinKey: String? = nil
        ) {
            self.id = id
            self.title = title
            self.iconName = iconName
            self.cost = cost
            self.tier = tier
            self.rewardDescription = rewardDescription
            self.sortOrder = sortOrder
            self.updatedAt = updatedAt
            self.builtinKey = builtinKey
        }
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
        // v4:
        let updatedAt: Date?
        /// Arbitrates the streak field group independently of the profile.
        let streakUpdatedAt: Date?
        /// Arbitrates the stars group (currentStars + totalStarsEarned)
        /// independently of the profile (B1) — bumped only by real star
        /// mutations, never by avatar/birthday/name edits. nil (old
        /// snapshots / never mutated) loses to a clocked side in merge and
        /// falls back to `updatedAt` only against another nil (`ChildStarsClock`).
        let starsUpdatedAt: Date?
        let lastCompletedDate: Date?
        let lastDailyBonusDate: Date?
        let lastDailyBonusAmount: Int?
        let bonusHistory: String?
        let birthDate: Date?
        /// "male"/"female"; nil = 未設定 (`UserProfile.gender`).
        let gender: String?
        /// Growth tracking records (S3) — synced whole (a family logs at
        /// most a few dozen per child; no time window needed).
        let growthRecords: [GrowthSnap]?
    }

    struct AssignmentSnap: Codable {
        /// v4; v3 assignments have no id — merge falls back to
        /// (child, templateId/templateTitle).
        let id: UUID?
        let templateId: UUID?
        let templateTitle: String
        let recurrenceRule: String
        let isActive: Bool
        let updatedAt: Date?
    }

    struct TombstoneSnap: Codable {
        let id: UUID
        /// Raw `Tombstone.Kind` string: template/reward/profile/assignment/level/growth.
        let kind: String
        let deletedAt: Date
    }

    struct InstanceSnap: Codable {
        let id: UUID
        let assignmentId: UUID?
        let date: Date
        /// TaskStatus rawValue.
        let status: String
        let pointsAwarded: Int
        let submittedAt: Date?
        let reviewedAt: Date?
        let updatedAt: Date?
        // 1.9 makeup-task fields — all optional so pre-1.9 snapshots decode
        // (missing key → nil) and 1.8 clients skip these instances entirely
        // (their apply guards on a resolvable assignmentId, which is nil
        // for a makeup instance).
        let isMakeup: Bool?
        let makeupTitle: String?
        let makeupPointValue: Int?
        /// Owning child for a standalone makeup instance.
        let childId: UUID?
        /// WP2（1.16）：退回原因——退回終於會跟著同步到小孩那台（稽核 snapshot A7），原因也一起帶。
        /// 只在 rejected 時寫：""＝這次退回沒有寫原因；nil＝舊版裝置寫的（不知道），套用時不動本機的值。
        /// optional 新 key：舊快照解碼成 nil，1.13／1.16.0 (1) 解碼時忽略。
        let rejectionReason: String?

        init(
            id: UUID, assignmentId: UUID?, date: Date, status: String,
            pointsAwarded: Int, submittedAt: Date?, reviewedAt: Date?,
            updatedAt: Date?,
            isMakeup: Bool? = nil, makeupTitle: String? = nil,
            makeupPointValue: Int? = nil, childId: UUID? = nil,
            rejectionReason: String? = nil
        ) {
            self.id = id
            self.assignmentId = assignmentId
            self.date = date
            self.status = status
            self.pointsAwarded = pointsAwarded
            self.submittedAt = submittedAt
            self.reviewedAt = reviewedAt
            self.updatedAt = updatedAt
            self.isMakeup = isMakeup
            self.makeupTitle = makeupTitle
            self.makeupPointValue = makeupPointValue
            self.childId = childId
            self.rejectionReason = rejectionReason
        }
    }

    struct RedemptionSnap: Codable {
        let id: UUID
        let childId: UUID?
        let rewardId: UUID?
        /// Display fallback so history renders even when the reward itself
        /// can't be resolved on the receiving device.
        let rewardTitle: String?
        let pointsSpent: Int
        /// RedemptionStatus rawValue.
        let status: String
        let requestedAt: Date
        /// Maps to `RewardRedemption.resolvedAt` — non-nil means a parent
        /// has decided; decided beats undecided in merge.
        let decidedAt: Date?
        let updatedAt: Date?
    }

    struct AchievementSnap: Codable {
        let id: UUID
        let childId: UUID?
        let badgeId: String
        let earnedAt: Date
    }

    struct GrowthSnap: Codable {
        let id: UUID
        let date: Date
        let heightCm: Double?
        let weightKg: Double?
        let note: String?
        let updatedAt: Date?
    }

    /// 1.9 agreement record (PenaltyRecord wire form).
    struct PenaltySnap: Codable {
        let id: UUID
        let childId: UUID?
        let reason: String
        /// Stars actually deducted.
        let stars: Int
        /// Stars already earned back (≤ stars).
        let redeemedStars: Int
        /// Standalone makeup TaskInstance id; nil = no makeup assigned.
        let makeupInstanceId: UUID?
        let makeupTitle: String?
        /// PenaltyStatus rawValue (active/redeemed/revoked).
        let status: String
        let createdAt: Date
        let updatedAt: Date?
    }
}

// MARK: - 匯入檔剝掉旅行共享欄位（1.16 決策 (b)）

extension FamilySnapshotData {
    /// 檔案匯入（SettingsView.applyImport 的非加入代碼路徑）在 merge 前把四個
    /// travelShare 欄位剝成 nil：匯出檔不視為家庭代碼等級的信任——否則帶著別人家
    /// URL／generation 的 JSON 會讓本機引擎去 accept 別家的 CKShare，或以較高的
    /// generation 搶走 owner。欄位是 `let`，只能重建一份。
    func strippingTravelShare() -> FamilySnapshotData {
        FamilySnapshotData(
            version: version,
            exportedAt: exportedAt,
            familyName: familyName,
            levelDefinitions: levelDefinitions,
            taskTemplates: taskTemplates,
            rewards: rewards,
            children: children,
            tombstones: tombstones,
            instances: instances,
            redemptions: redemptions,
            achievements: achievements,
            penalties: penalties,
            penaltyCapEnabled: penaltyCapEnabled,
            penaltyCap: penaltyCap,
            penaltySettingsUpdatedAt: penaltySettingsUpdatedAt,
            travelShareURL: nil,
            travelShareUpdatedAt: nil,
            travelShareGeneration: nil,
            travelOwnerRecordName: nil
        )
    }

    /// 1.17 §2.4：`contentHash` 是「dataJSON 去掉 `exportedAt`」之後的 SHA-256。
    /// `exportedAt` 每次匯出都是 `now`（:382），所以算 hash 前要先換成固定值，
    /// 否則內容沒變也會每一輪都重寫成員記錄。欄位是 `let`，同樣只能重建一份。
    func withExportedAt(_ date: Date) -> FamilySnapshotData {
        FamilySnapshotData(
            version: version,
            exportedAt: date,
            familyName: familyName,
            levelDefinitions: levelDefinitions,
            taskTemplates: taskTemplates,
            rewards: rewards,
            children: children,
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

// MARK: - Export (model → snapshot)

extension FamilySnapshotData {
    /// How far back task instances travel in the snapshot.
    static let instanceWindowDays = 30
    /// WP2：rejected 才帶原因（沒寫原因＝""，讓收到的一方分得出「沒寫」和「舊版不知道」）。
    static func exportedRejectionReason(of instance: TaskInstance) -> String? {
        instance.status == .rejected ? (instance.rejectionReason ?? "") : nil
    }

    /// How far back redemptions travel in the snapshot.
    static let redemptionWindowDays = 90

    /// Builds the v4 snapshot of the family's current local state.
    /// `profiles` is passed by callers holding a @Query; it must contain the
    /// family's profiles (parents are skipped, children exported).
    /// `hiddenChildIds`（WP2）：另一台裝置刪除、還在等這台家長決定的小孩——不上傳、
    /// 不匯出（連同他們的任務紀錄、兌換、約定、徽章）。預設讀 `PendingChildDeletions`，
    /// 所以同步上傳與「匯出家庭資料」都自動排除；mergeRemote 自己過濾後傳 []。
    init(
        from family: Family,
        profiles: [UserProfile],
        hiddenChildIds: Set<UUID> = PendingChildDeletions.ids()
    ) {
        let now = Date()
        self.version = Self.currentVersion
        self.exportedAt = now
        self.familyName = family.name

        self.levelDefinitions = (family.levelDefinitions ?? [])
            .sorted { $0.order < $1.order }
            .map {
                LevelSnap(
                    id: $0.id, order: $0.order, name: $0.name,
                    requiredStars: $0.requiredStars, iconName: $0.iconName,
                    updatedAt: $0.updatedAt, builtinKey: $0.builtinKey
                )
            }

        // Retired (isActive == false) templates/rewards stay out of the
        // snapshot — their deletion travels via tombstones instead.
        self.taskTemplates = (family.taskTemplates ?? [])
            .filter { $0.isActive }
            .map {
                TemplateSnap(
                    id: $0.id, title: $0.title, taskDescription: $0.taskDescription,
                    iconName: $0.iconName, category: $0.category.rawValue,
                    difficulty: $0.difficulty.rawValue, pointValue: $0.pointValue,
                    requiresProof: $0.requiresProof, sortOrder: $0.sortOrder,
                    updatedAt: $0.updatedAt, builtinKey: $0.builtinKey
                )
            }

        self.rewards = (family.rewards ?? [])
            .filter { $0.isActive }
            .map {
                RewardSnap(
                    id: $0.id, title: $0.title, iconName: $0.iconName,
                    cost: $0.cost, tier: $0.tier.rawValue,
                    rewardDescription: $0.rewardDescription, sortOrder: $0.sortOrder,
                    updatedAt: $0.updatedAt, builtinKey: $0.builtinKey
                )
            }

        // 1.17.4 D0：同一個 id 只匯出一列（`ChildSnapCollapse` 的規則；被略過的列連同它的任務紀錄、兌換照舊
        // 留在本機，只是不匯出）。1.17 以前同一個 Family 裡有兩列同 id 時這裡照樣匯出兩筆。
        let children = ChildSnapCollapse.collapseRows(
            profiles.filter { $0.role == .child && !hiddenChildIds.contains($0.id) }
        )

        self.children = children.map { child in
            // All assignments are exported (active AND retired) so an
            // isActive=false flip propagates by updatedAt arbitration.
            let assignments = (child.assignments ?? []).map {
                AssignmentSnap(
                    id: $0.id,
                    templateId: $0.template?.id,
                    templateTitle: $0.template?.title ?? "",
                    recurrenceRule: $0.recurrenceRuleRaw,
                    isActive: $0.isActive,
                    updatedAt: $0.updatedAt
                )
            }
            return ChildSnap(
                id: child.id,
                name: child.name,
                avatarName: child.avatarName,
                currentStars: child.currentStars,
                totalStarsEarned: child.totalStarsEarned,
                currentStreak: child.streakRecord?.currentStreak ?? 0,
                longestStreak: child.streakRecord?.longestStreak ?? 0,
                assignments: assignments,
                updatedAt: child.updatedAt,
                streakUpdatedAt: child.streakRecord?.updatedAt,
                starsUpdatedAt: child.starsUpdatedAt,
                lastCompletedDate: child.streakRecord?.lastCompletedDate,
                lastDailyBonusDate: child.streakRecord?.lastDailyBonusDate,
                lastDailyBonusAmount: child.streakRecord?.lastDailyBonusAmount,
                bonusHistory: child.streakRecord?.bonusHistory,
                birthDate: child.birthDate,
                gender: child.gender,
                growthRecords: (child.growthRecords ?? [])
                    .sorted { $0.date < $1.date }
                    .map {
                        GrowthSnap(
                            id: $0.id, date: $0.date,
                            // 1.12.2 第二道防線：非有限值（inf/nan）會讓 JSON 編碼 throw、
                            // 整個家庭停止上傳——匯出時直接視為未填。
                            heightCm: $0.heightCm.flatMap { $0.isFinite ? $0 : nil },
                            weightKg: $0.weightKg.flatMap { $0.isFinite ? $0 : nil },
                            note: $0.note, updatedAt: $0.updatedAt
                        )
                    }
            )
        }

        self.tombstones = family.tombstones.map {
            TombstoneSnap(id: $0.id, kind: $0.kind, deletedAt: $0.deletedAt)
        }

        let instanceCutoff = Calendar.current.date(
            byAdding: .day, value: -Self.instanceWindowDays, to: now.startOfDay
        ) ?? now
        let regularInstances = children
            .flatMap { $0.assignments ?? [] }
            .flatMap { assignment in
                (assignment.instances ?? [])
                    .filter { $0.date >= instanceCutoff }
                    .map {
                        InstanceSnap(
                            id: $0.id,
                            assignmentId: assignment.id,
                            date: $0.date,
                            status: $0.status.rawValue,
                            pointsAwarded: $0.pointsAwarded,
                            submittedAt: $0.submittedAt,
                            reviewedAt: $0.reviewedAt,
                            updatedAt: $0.updatedAt,
                            rejectionReason: Self.exportedRejectionReason(of: $0)
                        )
                    }
            }
        // Makeup instances (1.9): unresolved ones travel regardless of age
        // (they carry over until done); resolved ones follow the normal
        // 30-day window like any other instance.
        let makeupInstances = children.flatMap { child in
            (child.makeupInstances ?? [])
                .filter { instance in
                    switch instance.status {
                    case .pending, .submitted, .rejected: return true
                    default: return instance.date >= instanceCutoff
                    }
                }
                .map {
                    InstanceSnap(
                        id: $0.id,
                        assignmentId: nil,
                        date: $0.date,
                        status: $0.status.rawValue,
                        pointsAwarded: $0.pointsAwarded,
                        submittedAt: $0.submittedAt,
                        reviewedAt: $0.reviewedAt,
                        updatedAt: $0.updatedAt,
                        isMakeup: true,
                        makeupTitle: $0.makeupTitle,
                        makeupPointValue: $0.makeupPointValue,
                        childId: child.id,
                        rejectionReason: Self.exportedRejectionReason(of: $0)
                    )
                }
        }
        self.instances = regularInstances + makeupInstances

        let redemptionCutoff = Calendar.current.date(
            byAdding: .day, value: -Self.redemptionWindowDays, to: now.startOfDay
        ) ?? now
        self.redemptions = children
            .flatMap { child in
                (child.redemptions ?? [])
                    .filter { $0.requestedAt >= redemptionCutoff }
                    .map {
                        RedemptionSnap(
                            id: $0.id,
                            childId: child.id,
                            rewardId: $0.reward?.id,
                            rewardTitle: $0.reward?.title ?? $0.rewardTitleSnapshot,
                            pointsSpent: $0.pointsSpent,
                            status: $0.status.rawValue,
                            requestedAt: $0.requestedAt,
                            decidedAt: $0.resolvedAt,
                            updatedAt: $0.updatedAt
                        )
                    }
            }

        self.achievements = children
            .flatMap { child in
                (child.achievements ?? []).map {
                    AchievementSnap(id: $0.id, childId: child.id, badgeId: $0.badgeId, earnedAt: $0.earnedAt)
                }
            }

        // 1.9 agreement records — synced whole (small set; deletions travel
        // via `penalty` tombstones).
        self.penalties = children
            .flatMap { child in
                (child.penaltyRecords ?? []).map {
                    PenaltySnap(
                        id: $0.id,
                        childId: child.id,
                        reason: $0.reason,
                        stars: $0.stars,
                        redeemedStars: $0.redeemedStars,
                        makeupInstanceId: $0.makeupInstanceId,
                        makeupTitle: $0.makeupTitle,
                        status: $0.status,
                        createdAt: $0.createdAt,
                        updatedAt: $0.updatedAt
                    )
                }
            }

        // 1.9 family agreement settings.
        self.penaltyCapEnabled = family.dailyPenaltyCapEnabled
        self.penaltyCap = family.dailyPenaltyCap
        self.penaltySettingsUpdatedAt = family.penaltySettingsUpdatedAt

        // 1.16 旅行回憶共享欄位——Family 直出（全 nil = 還沒有裝置建過共享）。
        self.travelShareURL = family.travelShareURL
        self.travelShareUpdatedAt = family.travelShareUpdatedAt
        self.travelShareGeneration = family.travelShareGeneration
        self.travelOwnerRecordName = family.travelOwnerRecordName
    }
}
