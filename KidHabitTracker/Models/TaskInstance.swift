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

    // MARK: 1.9 makeup task fields (約定機制 — 補救任務)
    // A makeup instance is STANDALONE: no assignment/template. It carries its
    // own title/points and anchors on the child via `makeupChild`. All fields
    // have defaults / are optional so the 1.8→1.9 CloudKit lightweight
    // migration is safe and existing instances are untouched.

    /// True for a standalone makeup task spawned by a PenaltyRecord.
    var isMakeup: Bool = false
    /// Display title for a makeup instance (assignment-backed instances
    /// keep reading their template's title).
    var makeupTitle: String = ""
    /// Stars earned back when the makeup task is approved (clamped to the
    /// penalty's remaining stars at redemption time).
    var makeupPointValue: Int = 0
    /// The child a standalone makeup instance belongs to (assignment-backed
    /// instances reach their child through assignment.assignedTo).
    var makeupChild: UserProfile?

    init(assignment: TaskAssignment, date: Date) {
        self.id = UUID()
        self.assignment = assignment
        self.date = date
        self.status = .pending
        self.pointsAwarded = 0
        self.createdAt = Date()
    }

    /// Creates a standalone makeup instance (1.9 約定補救任務).
    init(makeupFor child: UserProfile, title: String, pointValue: Int, date: Date) {
        self.id = UUID()
        self.assignment = nil
        self.date = date
        self.status = .pending
        self.pointsAwarded = 0
        self.createdAt = Date()
        self.isMakeup = true
        self.makeupTitle = title
        self.makeupPointValue = pointValue
        self.makeupChild = child
    }

    var taskTitle: String {
        if isMakeup { return makeupTitle.isEmpty ? String(localized: "補救任務") : makeupTitle }
        return assignment?.template?.title ?? String(localized: "未知任務")
    }

    var taskIcon: String {
        // 🌱-flavoured leaf matches the makeup card accent (lime) in the
        // agreement design; assignment-backed instances keep template icons.
        if isMakeup { return "leaf.fill" }
        return assignment?.template?.iconName ?? "questionmark.circle"
    }

    var taskCategory: TaskCategory {
        assignment?.template?.category ?? .chores
    }

    var maxPoints: Int {
        if isMakeup { return max(1, makeupPointValue) }
        return assignment?.template?.pointValue ?? 1
    }

    /// The child this instance belongs to, regardless of flavour.
    var owningChild: UserProfile? {
        isMakeup ? makeupChild : assignment?.assignedTo
    }

    var childName: String {
        owningChild?.name ?? String(localized: "未知")
    }

    var childAvatar: String {
        owningChild?.avatarName ?? "person.circle"
    }

    var childAvatarImageData: Data? {
        owningChild?.avatarImageData
    }

    var requiresProof: Bool {
        if isMakeup { return false }
        return assignment?.template?.requiresProof ?? false
    }
}
