import Foundation
import SwiftData

// MARK: - 1.17.4 D2：同一個家庭的重複資料合併——API 骨架（紅燈 commit 用；下一個 commit 換成實作）

struct DuplicateScan {
    struct ChildGroup: Identifiable {
        let childId: UUID
        let rows: [UserProfile]
        var id: UUID { childId }
    }
    struct SameNameGroup: Identifiable {
        let name: String
        let childIds: [UUID]
        var id: String { name }
    }
    let familyGroup: [Family]
    let duplicateChildren: [ChildGroup]
    let sameNameDifferentId: [SameNameGroup]
    var hasMultipleFamilies: Bool { familyGroup.count > 1 }
    var needsMerge: Bool { hasMultipleFamilies || !duplicateChildren.isEmpty }
    static var empty: DuplicateScan { DuplicateScan(familyGroup: [], duplicateChildren: [], sameNameDifferentId: []) }
}

enum DuplicateFamilyDetector {
    static func scan(families: [Family]) -> DuplicateScan { .empty }
    static func relationsAreEmpty(_ child: UserProfile) -> Bool { false }
    static func keeperRow(_ rows: [UserProfile]) -> UserProfile? { nil }
    static func defaultStarsRow(_ rows: [UserProfile]) -> UserProfile? { nil }
}

struct DuplicateStarChoice: Equatable, Sendable {
    let currentStars: Int
    let totalStarsEarned: Int
}

struct DuplicateMergePlan {
    struct ChildMerge {
        let childId: UUID
        let keeper: UserProfile
        let losers: [UserProfile]
        let defaultStars: DuplicateStarChoice
        var rows: [UserProfile] { [keeper] + losers }
    }
    let keeperFamily: Family
    let loserFamilies: [Family]
    let children: [ChildMerge]
    let undecidedChildIds: [UUID]
    var familiesForPIN: [Family] { [keeperFamily] + loserFamilies }
    static func make(scan: DuplicateScan) -> DuplicateMergePlan? { nil }
    func verifyPIN(_ pin: String, now: Date = .now) -> ParentPINProof? { nil }
}

struct DuplicateMergeOutcome {
    let keeperFamily: Family
    let replacements: [PersistentIdentifier: UserProfile]
    let backupURL: URL?
    let starAdjustFailures: [UUID]
    func replacement(for profile: UserProfile) -> UserProfile? { replacements[profile.persistentModelID] }
}

enum DuplicateMergeError: Error, Equatable {
    case backupFailed(String)
    case saveFailed(String)
}

@MainActor
enum DuplicateFamilyMerge {
    @discardableResult
    static func runPhaseOne(
        _ plan: DuplicateMergePlan, proof: ParentPINProof, starChoices: [UUID: DuplicateStarChoice] = [:],
        code: String, context: ModelContext, backupDirectory: URL? = nil, journalDirectory: URL? = nil,
        now: Date = Date()
    ) throws -> DuplicateMergeOutcome {
        throw DuplicateMergeError.saveFailed("not implemented")
    }
}

struct DuplicateMergeJournal: Codable {
    var phaseOneAt: Date
    var exportSeenAt: Date?
    static func load(directory: URL? = nil) -> DuplicateMergeJournal? { nil }
}

@MainActor
enum DuplicateMergePhaseTwo {
    static let delay: TimeInterval = 600
    static let enabledKey = "duplicateMerge.phaseTwoEnabled"
    struct Result: Equatable {
        var deleted = 0
        var kept = 0
        var ran = false
    }
    static func noteMirrorExport(startedAt: Date?, endedAt: Date, succeeded: Bool, directory: URL? = nil) {}
    static func isDue(now: Date = Date(), mirroringActive: Bool, defaults: UserDefaults = .standard,
                      directory: URL? = nil) -> Bool { false }
    @discardableResult
    static func runIfDue(context: ModelContext, now: Date = Date(), mirroringActive: Bool,
                         defaults: UserDefaults = .standard, directory: URL? = nil) -> Result { Result() }
}
