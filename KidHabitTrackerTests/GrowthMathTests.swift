import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.13 成長: pure-logic tests for `GrowthMath` — the summary-card
/// comparison windows, the same-day tie-breaker, unchanged-edit detection,
/// the measurement date range, percentile labels and negative-zero deltas.
///
/// Records live in an in-memory SwiftData store (same pattern as
/// StreakExpiryTests); the container must stay in a local variable for the
/// duration of each test or the context traps.
@MainActor
final class GrowthMathTests: XCTestCase {

    private let calendar = Calendar.current

    /// Fixed anchor so the day arithmetic doesn't depend on the wall clock.
    private var anchor: Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: 15))!
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        return try ModelContainer(for: schema,
                                  configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }

    private func seedChild(in context: ModelContext) throws -> UserProfile {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "小孩", role: .child, avatarName: "figure.child")
        context.insert(child)
        try context.save()
        return child
    }

    private func daysAgo(_ n: Int) -> Date {
        calendar.date(byAdding: .day, value: -n, to: anchor)!
    }

    @discardableResult
    private func record(
        _ child: UserProfile, daysAgo n: Int, h: Double?, w: Double?,
        in context: ModelContext
    ) -> GrowthRecord {
        let r = GrowthRecord(child: child, date: daysAgo(n), heightCm: h, weightKg: w)
        context.insert(r)
        return r
    }

    // MARK: Comparison windows (fix 1)

    func testMonthWindowPicksTheRecordClosestToThirtyDays() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let child = try seedChild(in: context)
        let r60 = record(child, daysAgo: 60, h: 120.0, w: 20.0, in: context)
        let r35 = record(child, daysAgo: 35, h: 121.0, w: 20.5, in: context)
        record(child, daysAgo: 3, h: 121.8, w: 20.9, in: context)   // too close: outside 20–40
        let latest = record(child, daysAgo: 0, h: 122.0, w: 21.0, in: context)
        try context.save()

        let delta = try XCTUnwrap(GrowthMath.delta(records: child.growthRecords ?? [], window: .oneMonth))
        XCTAssertEqual(delta.baselineID, r35.id)
        XCTAssertNotEqual(delta.baselineID, r60.id)
        XCTAssertEqual(try XCTUnwrap(delta.height), latest.heightCm! - r35.heightCm!, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(delta.weight), 0.5, accuracy: 1e-9)
    }

    func testNothingInsideTheWindowGivesNilInsteadOfNearest() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let child = try seedChild(in: context)
        // Two records 3 days apart: the old code called the 3-day-old one
        // both "last month" and "six months ago" (+0.5 on both lines).
        record(child, daysAgo: 3, h: 120.0, w: 20.0, in: context)
        record(child, daysAgo: 0, h: 120.5, w: 20.2, in: context)
        try context.save()

        let both = GrowthMath.comparisons(records: child.growthRecords ?? [])
        XCTAssertNil(both.month)
        XCTAssertNil(both.halfYear)

        // Three years apart: also nothing to compare with.
        let container2 = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context2 = container2.mainContext
        let child2 = try seedChild(in: context2)
        record(child2, daysAgo: 3 * 365, h: 90.0, w: 12.0, in: context2)
        record(child2, daysAgo: 0, h: 120.0, w: 21.0, in: context2)
        try context2.save()
        let far = GrowthMath.comparisons(records: child2.growthRecords ?? [])
        XCTAssertNil(far.month)
        XCTAssertNil(far.halfYear)
    }

    func testHalfYearWindowAndTieGoesToTheMoreRecentRecord() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let child = try seedChild(in: context)
        record(child, daysAgo: 240, h: 116.0, w: 18.0, in: context)   // outside 150–210
        let r200 = record(child, daysAgo: 200, h: 117.0, w: 18.5, in: context)   // |200−180| = 20
        record(child, daysAgo: 150, h: 118.0, w: 19.0, in: context)   // |150−180| = 30
        record(child, daysAgo: 0, h: 122.0, w: 21.0, in: context)
        try context.save()
        let half = try XCTUnwrap(GrowthMath.delta(records: child.growthRecords ?? [], window: .sixMonths))
        XCTAssertEqual(half.baselineID, r200.id)
        XCTAssertEqual(try XCTUnwrap(half.height), 5.0, accuracy: 1e-9)

        // Exact tie (25 vs 35 days, both 5 off target) → the more recent one.
        let container2 = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context2 = container2.mainContext
        let child2 = try seedChild(in: context2)
        record(child2, daysAgo: 35, h: 120.0, w: 20.0, in: context2)
        let r25 = record(child2, daysAgo: 25, h: 120.4, w: 20.2, in: context2)
        record(child2, daysAgo: 0, h: 121.0, w: 20.5, in: context2)
        try context2.save()
        let month = try XCTUnwrap(GrowthMath.delta(records: child2.growthRecords ?? [], window: .oneMonth))
        XCTAssertEqual(month.baselineID, r25.id)
    }

    func testTheTwoLinesNeverShareABaseline() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let child = try seedChild(in: context)
        let r180 = record(child, daysAgo: 180, h: 118.0, w: 19.0, in: context)
        let r30 = record(child, daysAgo: 30, h: 121.0, w: 20.5, in: context)
        record(child, daysAgo: 0, h: 122.0, w: 21.0, in: context)
        try context.save()
        let records = child.growthRecords ?? []

        let both = GrowthMath.comparisons(records: records)
        XCTAssertEqual(both.month?.baselineID, r30.id)
        XCTAssertEqual(both.halfYear?.baselineID, r180.id)
        XCTAssertNotEqual(both.month?.baselineID, both.halfYear?.baselineID)

        // The exclusion set really removes a baseline (the guarantee the
        // half-year line relies on if the windows ever overlap).
        XCTAssertNil(GrowthMath.delta(records: records, window: .oneMonth, excluding: [r30.id]))
    }

    func testDeltaKeepsBothSidesWhenTheLatestRecordLacksHeight() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let child = try seedChild(in: context)
        record(child, daysAgo: 30, h: 127.9, w: 26.5, in: context)
        record(child, daysAgo: 0, h: nil, w: 27.0, in: context)   // weight-only entry
        try context.save()

        let delta = try XCTUnwrap(GrowthMath.delta(records: child.growthRecords ?? [], window: .oneMonth))
        XCTAssertNil(delta.height)                 // can't compare…
        XCTAssertNil(delta.latestHeight)
        XCTAssertEqual(delta.baselineHeight, 127.9) // …but the UI knows why ("身高 —")
        XCTAssertEqual(try XCTUnwrap(delta.weight), 0.5, accuracy: 1e-9)
    }

    // MARK: Ordering + same-day detection (fix 3)

    func testChronologicalBreaksSameDayTiesByUpdatedAtThenId() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let child = try seedChild(in: context)
        // Inserted newest-updated first, so insertion order would be wrong.
        let later = record(child, daysAgo: 0, h: 128.5, w: nil, in: context)
        later.updatedAt = anchor.addingTimeInterval(3600)
        let earlier = record(child, daysAgo: 0, h: 128.0, w: nil, in: context)
        earlier.updatedAt = anchor.addingTimeInterval(60)
        let yesterday = record(child, daysAgo: 1, h: 127.9, w: nil, in: context)
        yesterday.updatedAt = anchor.addingTimeInterval(7200)   // touched last, but an older day
        try context.save()

        let ordered = GrowthMath.chronological([later, earlier, yesterday])
        XCTAssertEqual(ordered.map(\.id), [yesterday.id, earlier.id, later.id])
        XCTAssertEqual(ordered.last?.heightCm, 128.5)

        // Same day and same updatedAt → id decides, in both input orders.
        let a = record(child, daysAgo: 5, h: 1, w: nil, in: context)
        let b = record(child, daysAgo: 5, h: 2, w: nil, in: context)
        let stamp = anchor.addingTimeInterval(10)
        a.updatedAt = stamp
        b.updatedAt = stamp
        let expected = [a, b].sorted { $0.id.uuidString < $1.id.uuidString }.map(\.id)
        XCTAssertEqual(GrowthMath.chronological([a, b]).map(\.id), expected)
        XCTAssertEqual(GrowthMath.chronological([b, a]).map(\.id), expected)
    }

    func testSameDayRecordDetectionIgnoresTimeOfDayAndTheEditedRecord() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let child = try seedChild(in: context)
        let existing = record(child, daysAgo: 0, h: 128.0, w: 26.0, in: context)
        record(child, daysAgo: 1, h: 127.9, w: 26.0, in: context)
        try context.save()
        let records = child.growthRecords ?? []

        // Same calendar day, later in the afternoon → found.
        let afternoon = anchor.addingTimeInterval(15 * 3600)
        XCTAssertEqual(GrowthMath.sameDayRecord(in: records, on: afternoon)?.id, existing.id)
        // Editing that very record must not flag itself.
        XCTAssertNil(GrowthMath.sameDayRecord(in: records, on: afternoon, excluding: existing.id))
        // A free day.
        XCTAssertNil(GrowthMath.sameDayRecord(in: records, on: daysAgo(2)))
    }

    // MARK: Unchanged edit (fix 4)

    func testSameAtTenthComparesAtDisplayPrecision() {
        XCTAssertTrue(GrowthMath.sameAtTenth(nil, nil))
        XCTAssertFalse(GrowthMath.sameAtTenth(nil, 128.5))
        XCTAssertFalse(GrowthMath.sameAtTenth(128.5, nil))
        XCTAssertTrue(GrowthMath.sameAtTenth(128.456, 128.5))   // what the form showed
        XCTAssertTrue(GrowthMath.sameAtTenth(26.5, 26.5))
        XCTAssertFalse(GrowthMath.sameAtTenth(128.44, 128.5))
        XCTAssertFalse(GrowthMath.sameAtTenth(128.5, 128.6))
    }

    func testIsUnchangedDetectsAnUntouchedEditAndAnyRealChange() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let child = try seedChild(in: context)
        let stored = GrowthRecord(child: child, date: daysAgo(0), heightCm: 128.456, weightKg: 26.5, note: "在家量")
        context.insert(stored)
        try context.save()

        // Re-submitting exactly what the form displayed (128.5 / 26.5).
        XCTAssertTrue(GrowthMath.isUnchanged(
            record: stored, date: daysAgo(0), heightCm: 128.5, weightKg: 26.5, note: "  在家量 "))
        XCTAssertFalse(GrowthMath.isUnchanged(
            record: stored, date: daysAgo(0), heightCm: 128.6, weightKg: 26.5, note: "在家量"))
        XCTAssertFalse(GrowthMath.isUnchanged(
            record: stored, date: daysAgo(0), heightCm: 128.5, weightKg: nil, note: "在家量"))
        XCTAssertFalse(GrowthMath.isUnchanged(
            record: stored, date: daysAgo(1), heightCm: 128.5, weightKg: 26.5, note: "在家量"))
        XCTAssertFalse(GrowthMath.isUnchanged(
            record: stored, date: daysAgo(0), heightCm: 128.5, weightKg: 26.5, note: "學校量"))

        // Empty note ⇄ nil note are the same thing.
        stored.note = nil
        XCTAssertTrue(GrowthMath.isUnchanged(
            record: stored, date: daysAgo(0), heightCm: 128.5, weightKg: 26.5, note: "   "))
        XCTAssertNil(GrowthMath.normalizedNote("   "))
        XCTAssertEqual(GrowthMath.normalizedNote(" x "), "x")
    }

    // MARK: Measurement date range (fix 5)

    func testMeasurementDateRangeStartsAtTheBirthday() {
        let now = anchor.addingTimeInterval(10 * 3600)
        let open = GrowthMath.measurementDateRange(birthDate: nil, now: now)
        XCTAssertEqual(open.lowerBound, Date.distantPast)
        XCTAssertEqual(open.upperBound, now)

        let birth = daysAgo(100).addingTimeInterval(5 * 3600)   // stored with a time of day
        let bounded = GrowthMath.measurementDateRange(birthDate: birth, now: now)
        XCTAssertEqual(bounded.lowerBound, calendar.startOfDay(for: birth))
        XCTAssertEqual(bounded.upperBound, now)
        XCTAssertFalse(bounded.contains(daysAgo(101)))
        XCTAssertTrue(bounded.contains(daysAgo(100)))

        // A birthday in the future (bad data) must not build an invalid range.
        let future = GrowthMath.measurementDateRange(birthDate: now.addingTimeInterval(86_400 * 30), now: now)
        XCTAssertEqual(future.lowerBound, now)
        XCTAssertEqual(future.upperBound, now)
    }

    // MARK: Percentile labels + negative zero (fix 6)

    func testRoundedTenthNeverPrintsNegativeZero() {
        XCTAssertEqual(String(format: "%+.1f", GrowthMath.roundedTenth(-0.04)), "+0.0")
        XCTAssertEqual(String(format: "%+.1f", GrowthMath.roundedTenth(26.50 - 26.54)), "+0.0")
        XCTAssertEqual(String(format: "%+.1f", GrowthMath.roundedTenth(0)), "+0.0")
        XCTAssertEqual(String(format: "%+.1f", GrowthMath.roundedTenth(-0.06)), "-0.1")
        XCTAssertEqual(String(format: "%+.1f", GrowthMath.roundedTenth(1.26)), "+1.3")
        XCTAssertEqual(String(format: "%+.1f", GrowthMath.roundedTenth(-1.25)), "-1.3")
    }

    func testPercentileLabelBandsAgreeWithPercentileInt() {
        XCTAssertEqual(GrowthMath.percentileLabel(0.6), "<P3")
        XCTAssertEqual(GrowthMath.percentileLabel(2.4), "<P3")
        XCTAssertEqual(GrowthMath.percentileLabel(2.6), "P3")
        XCTAssertEqual(GrowthMath.percentileLabel(50), "P50")
        XCTAssertEqual(GrowthMath.percentileLabel(62.4), "P62")
        XCTAssertEqual(GrowthMath.percentileLabel(97.4), "P97")
        XCTAssertEqual(GrowthMath.percentileLabel(97.6), ">P97")
        XCTAssertEqual(GrowthMath.percentileLabel(99.4), ">P97")
        XCTAssertEqual(GrowthMath.percentileInt(99.4), 99)
        XCTAssertEqual(GrowthMath.percentileInt(0.2), 1)
        XCTAssertEqual(GrowthMath.percentileInt(100), 99)

        // The chip band and the "贏過約 N%" integer are decided on the same
        // number, so they can never contradict each other.
        for tenth in stride(from: 0.0, through: 100.0, by: 0.1) {
            let label = GrowthMath.percentileLabel(tenth)
            let n = GrowthMath.percentileInt(tenth)
            switch label {
            case "<P3": XCTAssertLessThan(n, 3, "p=\(tenth)")
            case ">P97": XCTAssertGreaterThan(n, 97, "p=\(tenth)")
            default: XCTAssertEqual(label, "P\(n)", "p=\(tenth)")
            }
        }
    }
}
