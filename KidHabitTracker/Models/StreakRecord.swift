import Foundation
import SwiftData

@Model
final class StreakRecord {
    var id: UUID
    var child: UserProfile?
    var currentStreak: Int
    var longestStreak: Int
    var lastCompletedDate: Date?

    init(child: UserProfile) {
        self.id = UUID()
        self.child = child
        self.currentStreak = 0
        self.longestStreak = 0
    }
}
