import Foundation
import SwiftData

@Model
final class TaskInstance {
    var id: UUID
    var assignment: TaskAssignment?
    var date: Date
    var status: TaskStatus
    var submittedAt: Date?
    var reviewedAt: Date?
    var proofPhotoPath: String?
    var rejectionReason: String?
    var pointsAwarded: Int
    var createdAt: Date

    init(assignment: TaskAssignment, date: Date) {
        self.id = UUID()
        self.assignment = assignment
        self.date = date
        self.status = .pending
        self.pointsAwarded = 0
        self.createdAt = Date()
    }

    var taskTitle: String {
        assignment?.template?.title ?? "未知任務"
    }

    var taskIcon: String {
        assignment?.template?.iconName ?? "questionmark.circle"
    }

    var taskCategory: TaskCategory {
        assignment?.template?.category ?? .chores
    }

    var maxPoints: Int {
        assignment?.template?.pointValue ?? 1
    }

    var childName: String {
        assignment?.assignedTo?.name ?? "未知"
    }

    var childAvatar: String {
        assignment?.assignedTo?.avatarName ?? "person.circle"
    }

    var requiresProof: Bool {
        assignment?.template?.requiresProof ?? false
    }
}
