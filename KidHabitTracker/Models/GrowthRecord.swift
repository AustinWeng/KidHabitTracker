import Foundation
import SwiftData

/// One height/weight measurement of a child (S3 growth tracking).
///
/// * `date` is the measurement day, normalized to start-of-day — the UI
///   never records a time of day and the WHO percentile math only needs
///   whole-day ages.
/// * `heightCm`/`weightKg` are each optional, but the entry UI guarantees
///   at least one is present. BMI is derived (never stored) and only when
///   both values exist on the same record.
/// * Synced via snapshot v4 `ChildSnap.growthRecords`; deletion is recorded
///   as a `Tombstone.Kind.growth` so other devices delete instead of
///   resurrecting the record on their next merge.
@Model
final class GrowthRecord {
    // CloudKit (NSPersistentCloudKitContainer) requires defaults on every
    // non-optional attribute and optional relationships.
    var id: UUID = UUID()
    var child: UserProfile?
    /// Measurement day (start-of-day).
    var date: Date = Date()
    var heightCm: Double?
    var weightKg: Double?
    var note: String?
    var createdAt: Date = Date()
    /// Last local mutation time — merge arbiter (newer wins).
    var updatedAt: Date = Date()

    init(
        child: UserProfile?,
        date: Date,
        heightCm: Double? = nil,
        weightKg: Double? = nil,
        note: String? = nil
    ) {
        self.id = UUID()
        self.child = child
        self.date = Calendar.current.startOfDay(for: date)
        self.heightCm = heightCm
        self.weightKg = weightKg
        self.note = note
        self.createdAt = Date()
        self.updatedAt = Date()
    }

    /// BMI derived from same-record height+weight; nil when either is absent.
    var bmi: Double? {
        guard let heightCm, let weightKg, heightCm > 0 else { return nil }
        let heightM = heightCm / 100
        return weightKg / (heightM * heightM)
    }

    /// Child's age in whole days at measurement, given a birth date.
    func ageDays(birthDate: Date) -> Int? {
        let days = Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: birthDate),
            to: Calendar.current.startOfDay(for: date)
        ).day
        guard let days, days >= 0 else { return nil }
        return days
    }
}
