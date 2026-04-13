import Foundation
import SwiftData

@Model
final class TaskAssignment {
    var id: UUID
    var template: TaskTemplate?
    var assignedTo: UserProfile?
    var recurrenceRule: RecurrenceRule
    var startDate: Date
    var endDate: Date?
    var isActive: Bool
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \TaskInstance.assignment)
    var instances: [TaskInstance] = []

    init(
        template: TaskTemplate,
        assignedTo: UserProfile,
        recurrenceRule: RecurrenceRule,
        startDate: Date = Date(),
        endDate: Date? = nil
    ) {
        self.id = UUID()
        self.template = template
        self.assignedTo = assignedTo
        self.recurrenceRule = recurrenceRule
        self.startDate = startDate
        self.endDate = endDate
        self.isActive = true
        self.createdAt = Date()
    }
}
