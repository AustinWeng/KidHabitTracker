import Foundation
import SwiftData
import CryptoKit

@Model
final class Family {
    // Defaults are required for all non-optional attributes so
    // NSPersistentCloudKitContainer can mirror the store to CloudKit without
    // failing schema setup. Without them the `.automatic` ModelConfiguration
    // fails silently and the app falls back to a local-only store.
    var id: UUID = UUID()
    var name: String = ""
    /// Stored as a lowercase hex SHA-256 digest. Legacy installations may still
    /// have a plain-text value; `verifyAndMigratePIN` handles both transparently.
    var parentPIN: String = ""
    var createdAt: Date = Date()

    // MARK: - Daily Completion Bonus Settings
    /// Whether the daily-completion bonus is active. Defaults to false so
    /// existing families keep the same behaviour after upgrading.
    var dailyCompletionBonusEnabled: Bool = false
    /// Extra stars awarded when all of a child's daily tasks are approved.
    /// Only used when `dailyCompletionBonusEnabled` is true.
    var dailyCompletionBonusStars: Int = 1

    // CloudKit requires toMany relationships to be Optional arrays so the
    // schema validator sees them as nullable. `.automatic` CloudKit mode
    // rejects non-optional `[Model] = []` declarations.
    @Relationship(deleteRule: .cascade, inverse: \UserProfile.family)
    var profiles: [UserProfile]? = nil

    @Relationship(deleteRule: .cascade, inverse: \TaskTemplate.family)
    var taskTemplates: [TaskTemplate]? = nil

    @Relationship(deleteRule: .cascade, inverse: \Reward.family)
    var rewards: [Reward]? = nil

    @Relationship(deleteRule: .cascade, inverse: \LevelDefinition.family)
    var levelDefinitions: [LevelDefinition]? = nil

    init(name: String, parentPIN: String) {
        self.id = UUID()
        self.name = name
        self.parentPIN = Family.hashPIN(parentPIN)
        self.createdAt = Date()
    }

    // MARK: - PIN helpers

    /// Returns the lowercase hex SHA-256 digest of `pin`.
    static func hashPIN(_ pin: String) -> String {
        let digest = SHA256.hash(data: Data(pin.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Checks `input` against the stored PIN.
    /// If the stored value is still in legacy plain-text format it is automatically
    /// re-hashed and saved, so the migration is transparent to the user.
    /// Returns `true` when the PIN is correct.
    func verifyAndMigratePIN(_ input: String) -> Bool {
        let hashed = Family.hashPIN(input)
        if parentPIN == hashed {
            return true          // Already in hashed format — match
        }
        if parentPIN == input {
            // Legacy plain-text PIN found — migrate to hashed format now
            parentPIN = hashed
            return true
        }
        return false
    }
}
