import Foundation
import SwiftData

@Model
final class UserProfile {
    // CloudKit (NSPersistentCloudKitContainer) requires defaults on every
    // non-optional attribute so the mirror can bootstrap the schema.
    var id: UUID = UUID()
    var family: Family?
    var name: String = ""
    var role: UserRole = UserRole.child
    var avatarName: String = "person.fill"
    /// Optional photo picked by the child/parent. When non-nil, UIs render
    /// this image clipped to a circle in place of the SF Symbol avatar.
    @Attribute(.externalStorage) var avatarImageData: Data?
    var birthDate: Date?
    /// "male"/"female"; nil = 未設定. Drives which WHO LMS table the growth
    /// percentile math uses (S3). Stored as a raw string (not an enum) so a
    /// future value never breaks SwiftData/CloudKit decoding of old rows.
    var gender: String?
    var totalStarsEarned: Int = 0
    var currentStars: Int = 0
    var createdAt: Date = Date()
    /// Last local mutation time — merge arbiter (newer wins). Bumped on
    /// profile edits AND on star-count changes (award/redeem/bonus), so the
    /// device that last touched the stars wins the currentStars group.
    var updatedAt: Date = Date()
    /// Arbitrates ONLY the stars group (currentStars + totalStarsEarned) in
    /// merge. Bumped exclusively by real star mutations (award / redeem /
    /// daily bonus / deny-refund) — NEVER by profile edits (avatar, name,
    /// birthday, gender), so a child changing their doodle avatar can't make
    /// this device "win" the stars group and clobber a fresh star award from
    /// the other device (B1). Optional with nil default so CloudKit schema
    /// migration is safe; nil falls back to `updatedAt` in merge, which is
    /// exactly the pre-1.8 arbitration behaviour.
    var starsUpdatedAt: Date? = nil

    @Relationship(deleteRule: .cascade, inverse: \TaskAssignment.assignedTo)
    var assignments: [TaskAssignment]? = nil

    @Relationship(deleteRule: .cascade, inverse: \StreakRecord.child)
    var streakRecord: StreakRecord?

    @Relationship(deleteRule: .cascade, inverse: \Achievement.child)
    var achievements: [Achievement]? = nil

    @Relationship(deleteRule: .cascade, inverse: \RewardRedemption.redeemedBy)
    var redemptions: [RewardRedemption]? = nil

    @Relationship(deleteRule: .cascade, inverse: \GrowthRecord.child)
    var growthRecords: [GrowthRecord]? = nil

    /// 1.9 agreement records (扣星＋補救). Optional array per CloudKit rules.
    @Relationship(deleteRule: .cascade, inverse: \PenaltyRecord.child)
    var penaltyRecords: [PenaltyRecord]? = nil

    /// Standalone makeup TaskInstances (1.9) — instances with no assignment,
    /// anchored directly on the child. Optional array per CloudKit rules.
    @Relationship(deleteRule: .cascade, inverse: \TaskInstance.makeupChild)
    var makeupInstances: [TaskInstance]? = nil

    /// 1.11 語音日記。Optional array per CloudKit rules；只走本機＋私有庫，
    /// 絕不進家庭公有快照（SnapshotSchema 不認識 DiaryEntry）。
    @Relationship(deleteRule: .cascade, inverse: \DiaryEntry.child)
    var diaryEntries: [DiaryEntry]? = nil

    init(family: Family, name: String, role: UserRole, avatarName: String, birthDate: Date? = nil) {
        self.id = UUID()
        self.family = family
        self.name = name
        self.role = role
        self.avatarName = avatarName
        self.birthDate = birthDate
        self.totalStarsEarned = 0
        self.currentStars = 0
        self.createdAt = Date()
    }

    /// Sorted family levels; falls back to the built-in defaults when the
    /// family has none (e.g. pre-feature installs or synced data that hasn't
    /// landed yet).
    private var sortedLevels: [(order: Int, name: String, required: Int, icon: String)] {
        if let family, let levels = family.levelDefinitions, !levels.isEmpty {
            return levels
                .sorted { $0.order < $1.order }
                .map { ($0.order, $0.name, $0.requiredStars, $0.iconName) }
        }
        // Display fallback only — run the zh-Hant catalog constants through
        // the String Catalog so pre-feature installs see localized tier names.
        return LevelDefinition.defaults.map {
            ($0.order, String(localized: String.LocalizationValue($0.name)), $0.required, $0.icon)
        }
    }

    var currentLevelIndex: Int {
        let levels = sortedLevels
        // Pick the highest tier whose threshold is already met.
        var idx = 0
        for (i, level) in levels.enumerated() where totalStarsEarned >= level.required {
            idx = i
        }
        return idx
    }

    var levelName: String {
        let levels = sortedLevels
        guard levels.indices.contains(currentLevelIndex) else { return "" }
        return levels[currentLevelIndex].name
    }

    /// 1.17.1 第二輪（F5）：累積星星改成 `total` 時的等級名稱（校正星星的預覽「累積星星會變成 N（等級 X）」）。
    /// 規則同 `currentLevelIndex`：門檻已達到的最高一級。
    func levelName(forTotal total: Int) -> String {
        let levels = sortedLevels
        var idx = 0
        for (i, level) in levels.enumerated() where total >= level.required {
            idx = i
        }
        guard levels.indices.contains(idx) else { return "" }
        return levels[idx].name
    }

    var levelIcon: String {
        let levels = sortedLevels
        guard levels.indices.contains(currentLevelIndex) else { return "leaf" }
        return levels[currentLevelIndex].icon
    }

    /// Tier above the current one, or nil when already at the top.
    var nextLevelTier: (name: String, required: Int, icon: String)? {
        let levels = sortedLevels
        let nextIdx = currentLevelIndex + 1
        guard levels.indices.contains(nextIdx) else { return nil }
        let next = levels[nextIdx]
        return (next.name, next.required, next.icon)
    }

    var levelProgress: Double {
        let levels = sortedLevels
        guard levels.indices.contains(currentLevelIndex) else { return 0 }
        let current = levels[currentLevelIndex]
        let nextIdx = currentLevelIndex + 1
        guard levels.indices.contains(nextIdx) else { return 1.0 }
        let next = levels[nextIdx]
        let range = Double(next.required - current.required)
        guard range > 0 else { return 1.0 }
        let progress = Double(totalStarsEarned - current.required) / range
        return min(max(progress, 0), 1)
    }

    /// Typed view over the raw `gender` string; unknown values read as nil.
    var genderEnum: Gender? {
        get { gender.flatMap(Gender.init(rawValue:)) }
        set { gender = newValue?.rawValue }
    }

    /// Growth records sorted oldest → newest (charts and deltas want
    /// chronological order).
    var sortedGrowthRecords: [GrowthRecord] {
        (growthRecords ?? []).sorted { $0.date < $1.date }
    }

    var age: Int? {
        guard let birthDate else { return nil }
        return Calendar.current.dateComponents([.year], from: birthDate, to: Date()).year
    }

    /// Age rendered as "X 歲 Y 個月" (or just months when under 1yo).
    /// Returns nil when no birthdate is set.
    var ageYearsMonthsString: String? {
        guard let birthDate else { return nil }
        return Self.ageYearsMonthsString(from: birthDate)
    }

    /// Single source of truth for the "N 歲 N 個月" age label (1.10) —
    /// used by `ageYearsMonthsString`, the child-side birth-date sheet's
    /// live preview and the profile-picker age pill. `now` is injectable
    /// for tests/previews.
    static func ageYearsMonthsString(from birthDate: Date, to now: Date = Date()) -> String {
        let components = Calendar.current.dateComponents([.year, .month], from: birthDate, to: now)
        let years = max(components.year ?? 0, 0)
        let months = max(components.month ?? 0, 0)
        if years == 0 {
            return String(localized: "\(months) 個月")
        }
        if months == 0 {
            return String(localized: "\(years) 歲")
        }
        return String(localized: "\(years) 歲 \(months) 個月")
    }
}

extension Sequence where Element == UserProfile {
    /// 1.17：列出小孩的共同順序——依建立時間，同一時間再比 id。
    ///
    /// `@Query` 沒有排序時，順序是資料庫的列順序；同一次存檔插入的幾筆（新手引導一次建好幾個小孩、
    /// 加入家庭時合併雲端快照、匯入備份、同一個 Apple ID 的 iCloud 鏡射）列順序不固定，設定、成長、
    /// 任務等畫面就和依建立時間排的選人頁、總覽對不起來。所有列出小孩的地方都用這一個排序（沿用
    /// a407232 選人頁的建立時間；同時間改比 id——名字可以改、也可能重複）。
    func sortedInFamilyOrder() -> [UserProfile] {
        sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }
}
