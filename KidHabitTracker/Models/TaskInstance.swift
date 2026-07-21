import Foundation
import SwiftData

@Model
final class TaskInstance {
    var id: UUID = UUID()
    var assignment: TaskAssignment?
    var date: Date = Date()
    var status: TaskStatus = TaskStatus.pending
    var submittedAt: Date?
    var reviewedAt: Date?
    var proofPhotoPath: String?
    var rejectionReason: String?
    var pointsAwarded: Int = 0
    var createdAt: Date = Date()
    /// Last local mutation time. Instances merge primarily on statusRank
    /// (deeper progress wins); updatedAt breaks equal-rank ties. Bumped on
    /// submit / review / expire.
    var updatedAt: Date = Date()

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

    var childAvatarImageData: Data? {
        assignment?.assignedTo?.avatarImageData
    }

    var requiresProof: Bool {
        assignment?.template?.requiresProof ?? false
    }
}
