import Foundation
import SwiftData

@Model
final class Family {
    var id: UUID
    var name: String
    var parentPIN: String
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \UserProfile.family)
    var profiles: [UserProfile] = []

    @Relationship(deleteRule: .cascade, inverse: \TaskTemplate.family)
    var taskTemplates: [TaskTemplate] = []

    @Relationship(deleteRule: .cascade, inverse: \Reward.family)
    var rewards: [Reward] = []

    init(name: String, parentPIN: String) {
        self.id = UUID()
        self.name = name
        self.parentPIN = parentPIN
        self.createdAt = Date()
    }
}
