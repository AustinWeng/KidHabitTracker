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
    var createdAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \TaskAssignment.template)
    var assignments: [TaskAssignment]? = nil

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
