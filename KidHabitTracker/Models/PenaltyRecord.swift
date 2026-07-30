import Foundation
import SwiftData

/// One "約定" record (1.9 agreement mechanism): a star deduction with an
/// optional makeup task that lets the child earn the stars back.
///
/// * Vocabulary is deliberately "約定" (agreement), not "懲罰" (punishment):
///   the consequence still happens, but the framing is a rule both sides
///   agreed on. See DESIGN notes / agreement-page.html.
/// * `stars` is the number of stars ACTUALLY deducted (may be less than the
///   parent asked for when the child's balance hit the 0 floor).
/// * Deduction touches `currentStars` only — `totalStarsEarned` (level
///   progress) never goes backwards.
/// * Synced via snapshot v4 `penalties` (optional field, backward
///   compatible); deletion (撤銷) travels as a `Tombstone.Kind.penalty`.
@Model
final class PenaltyRecord {
    // CloudKit (NSPersistentCloudKitContainer) requires defaults on every
    // non-optional attribute and optional relationships.
    var id: UUID = UUID()
    var child: UserProfile?
    /// Why the agreement was recorded (chip template or free text). Shown to
    /// the child — transparency is part of the design.
    var reason: String = ""
    /// Stars actually deducted (post-floor). 0 is legal: the daily cap or an
    /// empty balance can reduce the deduction to nothing while the record
    /// (and its makeup task) still exists.
    var stars: Int = 0
    /// Stars already earned back through the makeup task (≤ `stars`).
    var redeemedStars: Int = 0
    /// The standalone makeup TaskInstance's id; nil = no makeup assigned.
    var makeupInstanceId: UUID?
    /// Makeup task title, denormalized for record cards (avoids a join and
    /// survives the instance aging out of the sync window).
    var makeupTitle: String = ""
    /// Raw `PenaltyStatus` string — stored raw so a future value never
    /// breaks SwiftData/CloudKit decoding of old rows.
    var status: String = PenaltyStatus.active.rawValue
    var createdAt: Date = Date()
    /// Last local mutation time — merge arbiter (status rank first, then
    /// newer-wins).
    var updatedAt: Date = Date()

    /// Typed view over the raw `status` string (same convention as
    /// TaskAssignment.recurrenceRule / UserProfile.genderEnum).
    @Transient
    var statusEnum: PenaltyStatus {
        get { PenaltyStatus(rawValue: status) ?? .active }
        set { status = newValue.rawValue }
    }

    init(
        child: UserProfile?,
        reason: String,
        stars: Int,
        makeupInstanceId: UUID? = nil,
        makeupTitle: String = ""
    ) {
        self.id = UUID()
        self.child = child
        self.reason = reason
        self.stars = stars
        self.redeemedStars = 0
        self.makeupInstanceId = makeupInstanceId
        self.makeupTitle = makeupTitle
        self.status = PenaltyStatus.active.rawValue
        self.createdAt = Date()
        self.updatedAt = Date()
    }

    /// Stars still outstanding (what a completed makeup task could earn back).
    var remainingStars: Int {
        max(0, stars - redeemedStars)
    }

    /// True when a makeup task was assigned and hasn't been redeemed yet.
    var hasPendingMakeup: Bool {
        makeupInstanceId != nil && statusEnum == .active
    }
}

/// Lifecycle of a PenaltyRecord.
/// active → redeemed is one-way (merge never downgrades — see mergeRank).
/// revoked (撤銷) is modeled as tombstone + hard delete, so a live record
/// normally never carries it; the case exists for wire-format completeness.
enum PenaltyStatus: String, Codable, CaseIterable {
    case active
    case redeemed
    case revoked

    /// Merge priority when two devices disagree about the same record:
    /// deeper progress wins (same idea as TaskStatus.mergeRank), so an
    /// already-redeemed record can't fall back to active.
    var mergeRank: Int {
        switch self {
        case .active:   return 0
        case .redeemed: return 1
        case .revoked:  return 2
        }
    }

    var displayName: String {
        switch self {
        case .active:   return String(localized: "進行中")
        case .redeemed: return String(localized: "已賺回")
        case .revoked:  return String(localized: "已撤銷")
        }
    }
}
