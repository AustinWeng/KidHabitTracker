import Foundation
import SwiftData

@Model
final class UserProfile {
    var id: UUID
    var family: Family?
    var name: String
    var role: UserRole
    var avatarName: String
    var birthDate: Date?
    var totalStarsEarned: Int
    var currentStars: Int
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \TaskAssignment.assignedTo)
    var assignments: [TaskAssignment] = []

    @Relationship(deleteRule: .cascade, inverse: \StreakRecord.child)
    var streakRecord: StreakRecord?

    @Relationship(deleteRule: .cascade, inverse: \Achievement.child)
    var achievements: [Achievement] = []

    @Relationship(deleteRule: .cascade, inverse: \RewardRedemption.redeemedBy)
    var redemptions: [RewardRedemption] = []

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

    var level: LevelInfo {
        LevelInfo.level(forTotalStars: totalStarsEarned)
    }

    var levelProgress: Double {
        LevelInfo.progress(forTotalStars: totalStarsEarned)
    }

    var age: Int? {
        guard let birthDate else { return nil }
        return Calendar.current.dateComponents([.year], from: birthDate, to: Date()).year
    }
}
