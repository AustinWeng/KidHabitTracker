import Foundation
import SwiftData

@Model
final class TaskTemplate {
    var id: UUID
    var family: Family?
    var title: String
    var taskDescription: String?
    var iconName: String
    var category: TaskCategory
    var difficulty: Difficulty
    var pointValue: Int
    var requiresProof: Bool
    var isActive: Bool
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \TaskAssignment.template)
    var assignments: [TaskAssignment] = []

    init(
        family: Family,
        title: String,
        taskDescription: String? = nil,
        iconName: String,
        category: TaskCategory,
        difficulty: Difficulty,
        requiresProof: Bool = false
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
        self.createdAt = Date()
    }
}
