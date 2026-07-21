import Foundation
import SwiftData

@Model
final class TaskTemplate {
    var id: UUID = UUID()
    var family: Family?
    var title: String = ""
    var taskDescription: String?
    var iconName: String = "circle"
    var category: TaskCategory = TaskCategory.chores
    var difficulty: Difficulty = Difficulty.easy
    var pointValue: Int = 1
    var requiresProof: Bool = false
    var isActive: Bool = true
    /// Manual display order set by the parent (drag to reorder). Existing
    /// records default to 0, so consumers sort by (sortOrder, createdAt) to
    /// stay stable before the user ever reorders anything.
    var sortOrder: Int = 0
    var createdAt: Date = Date()
    /// Last local mutation time — the arbiter for cross-device snapshot
    /// merges (newer wins). Every write path must bump this; a missed bump
    /// makes that edit lose to older remote data. Default keeps CloudKit
    /// schema mirroring happy for pre-1.8 records.
    var updatedAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \TaskAssignment.template)
    var assignments: [TaskAssignment]? = nil

    init(
        family: Family,
        title: String,
        taskDescription: String? = nil,
        iconName: String,
        category: TaskCategory,
        difficulty: Difficulty,
        requiresProof: Bool = false,
        sortOrder: Int = 0
    ) {
        self.id = UUID()
        self.family = family
        self.title = title
        self.taskDescription = taskDescription
        self.iconName = iconName
        self.category = category
        self.difficulty = difficulty
        self.pointValue = difficulty.pointValue
        self.requiresProof = requiresProof
        self.isActive = true
        self.sortOrder = sortOrder
        self.createdAt = Date()
    }
}
