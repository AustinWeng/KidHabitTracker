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
    var totalStarsEarned: Int = 0
    var currentStars: Int = 0
    var createdAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \TaskAssignment.assignedTo)
    var assignments: [TaskAssignment]? = nil

    @Relationship(deleteRule: .cascade, inverse: \StreakRecord.child)
    var streakRecord: StreakRecord?

    @Relationship(deleteRule: .cascade, inverse: \Achievement.child)
    var achievements: [Achievement]? = nil

    @Relationship(deleteRule: .cascade, inverse: \RewardRedemption.redeemedBy)
    var redemptions: [RewardRedemption]? = nil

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
        return LevelDefinition.defaults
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

    var age: Int? {
        guard let birthDate else { return nil }
        return Calendar.current.dateComponents([.year], from: birthDate, to: Date()).year
    }

    /// Age rendered as "X 歲 Y 個月" (or just months when under 1yo).
    /// Returns nil when no birthdate is set.
    var ageYearsMonthsString: String? {
        guard let birthDate else { return nil }
        let components = Calendar.current.dateComponents([.year, .month], from: birthDate, to: Date())
        let years = max(components.year ?? 0, 0)
        let months = max(components.month ?? 0, 0)
        if years == 0 {
            return "\(months) 個月"
        }
        if months == 0 {
            return "\(years) 歲"
        }
        return "\(years) 歲 \(months) 個月"
    }
}
