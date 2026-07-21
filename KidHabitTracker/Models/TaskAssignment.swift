import Foundation
import SwiftData

@Model
final class TaskAssignment {
    var id: UUID = UUID()
    var template: TaskTemplate?
    var assignedTo: UserProfile?
    /// Stored as a plain `String` so CloudKit schema can index it. Use the
    /// computed `recurrenceRule` for type-safe access.
    var recurrenceRuleRaw: String = "daily"
    var startDate: Date = Date()
    var endDate: Date?
    var isActive: Bool = true
    var createdAt: Date = Date()
    /// Last local mutation time — merge arbiter (newer wins). Bumped on
    /// schedule edits and activate/deactivate flips.
    var updatedAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \TaskInstance.assignment)
    var instances: [TaskInstance]? = nil

    /// Transient accessor that decodes `recurrenceRuleRaw` into the enum and
    /// writes back its `storedValue` on set. Marked `@Transient` so SwiftData
    /// doesn't try to persist it (and try to create a CloudKit column for an
    /// enum-with-associated-values, which is what we're avoiding).
    @Transient
    var recurrenceRule: RecurrenceRule {
        get { RecurrenceRule.decode(recurrenceRuleRaw) }
        set { recurrenceRuleRaw = newValue.storedValue }
    }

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
        self.recurrenceRuleRaw = recurrenceRule.storedValue
        self.startDate = startDate
        self.endDate = endDate
        self.isActive = true
        self.createdAt = Date()
    }
}
