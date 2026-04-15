import Foundation
import SwiftData

@Model
final class StreakRecord {
    var id: UUID = UUID()
    var child: UserProfile?
    var currentStreak: Int = 0
    var longestStreak: Int = 0
    var lastCompletedDate: Date?

    init(child: UserProfile) {
        self.id = UUID()
        self.child = child
        self.currentStreak = 0
        self.longestStreak = 0
    }
}
