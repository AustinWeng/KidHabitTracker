import XCTest
@testable import KidHabitTracker

/// Unit tests for the 1.9 agreement notice bookkeeping
/// (AgreementNoticeTracker): the local "already notified" ledger — same-day
/// dedupe, cross-day reset (ids never accumulate), the "created today"
/// filter shared by the Today agreement card, and the UserDefaults
/// round-trip. Pure functions, no SwiftData.
final class AgreementNoticeTrackerTests: XCTestCase {

    private let idA = UUID()
    private let idB = UUID()
    private let idC = UUID()

    // MARK: unnotifiedIds — 同日去重

    func testUnnotifiedAllWhenNoLedger() {
        let pending = AgreementNoticeTracker.unnotifiedIds(
            todaysRecordIds: [idA, idB], ledger: nil, today: "20260728"
        )
        XCTAssertEqual(pending, [idA, idB])
    }

    func testUnnotifiedFiltersSeenSameDayAndKeepsOrder() {
        let ledger = AgreementNoticeLedger(date: "20260728", ids: [idB])
        let pending = AgreementNoticeTracker.unnotifiedIds(
            todaysRecordIds: [idA, idB, idC], ledger: ledger, today: "20260728"
        )
        XCTAssertEqual(pending, [idA, idC])

        // Everything already notified → nothing to show.
        let allSeen = AgreementNoticeLedger(date: "20260728", ids: [idA, idB, idC])
        XCTAssertTrue(AgreementNoticeTracker.unnotifiedIds(
            todaysRecordIds: [idA, idB, idC], ledger: allSeen, today: "20260728"
        ).isEmpty)
    }

    // MARK: unnotifiedIds — 跨日重置

    func testUnnotifiedResetsAcrossDays() {
        // Yesterday's ledger says idA was notified — a NEW day ignores it
        // entirely (per-day ledger, not a forever-list).
        let stale = AgreementNoticeLedger(date: "20260727", ids: [idA])
        let pending = AgreementNoticeTracker.unnotifiedIds(
            todaysRecordIds: [idA, idB], ledger: stale, today: "20260728"
        )
        XCTAssertEqual(pending, [idA, idB])
    }

    // MARK: marking — 同日聯集去重、跨日整包重建

    func testMarkingCreatesFreshLedgerWhenNone() {
        let ledger = AgreementNoticeTracker.marking(
            ids: [idA], into: nil, today: "20260728"
        )
        XCTAssertEqual(ledger, AgreementNoticeLedger(date: "20260728", ids: [idA]))
    }

    func testMarkingMergesSameDayWithoutDuplicates() {
        let existing = AgreementNoticeLedger(date: "20260728", ids: [idA])
        let merged = AgreementNoticeTracker.marking(
            ids: [idA, idB], into: existing, today: "20260728"
        )
        XCTAssertEqual(merged.date, "20260728")
        XCTAssertEqual(merged.ids, [idA, idB])   // idA 不重複出現
    }

    func testMarkingDropsStaleIdsOnNewDay() {
        // 防無限累積：跨日標記把舊 ids 全數丟掉、只留今天的。
        let stale = AgreementNoticeLedger(date: "20260727", ids: [idA, idB])
        let fresh = AgreementNoticeTracker.marking(
            ids: [idC], into: stale, today: "20260728"
        )
        XCTAssertEqual(fresh, AgreementNoticeLedger(date: "20260728", ids: [idC]))
    }

    // MARK: isCreatedToday — 「當日」filter（今日約定卡口徑）

    func testIsCreatedTodayBoundaries() {
        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)

        // 今天 00:00:00 算今天。
        XCTAssertTrue(AgreementNoticeTracker.isCreatedToday(
            startOfToday, now: now, calendar: calendar
        ))
        // 昨天 23:59:59 不算（隔日自動消失）。
        XCTAssertFalse(AgreementNoticeTracker.isCreatedToday(
            startOfToday.addingTimeInterval(-1), now: now, calendar: calendar
        ))
        // 昨天同一時刻不算。
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        XCTAssertFalse(AgreementNoticeTracker.isCreatedToday(
            yesterday, now: now, calendar: calendar
        ))
        // 明天 00:00:00 不算（時鐘倒退／跨裝置時差的防禦）。
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday)!
        XCTAssertFalse(AgreementNoticeTracker.isCreatedToday(
            startOfTomorrow, now: now, calendar: calendar
        ))
    }

    // MARK: UserDefaults round-trip

    func testLedgerRoundTripThroughDefaults() throws {
        let suite = "AgreementNoticeTrackerTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let childId = UUID()
        XCTAssertNil(AgreementNoticeTracker.loadLedger(childId: childId, defaults: defaults))

        let ledger = AgreementNoticeLedger(date: "20260728", ids: [idA, idB])
        AgreementNoticeTracker.save(ledger, childId: childId, defaults: defaults)
        XCTAssertEqual(
            AgreementNoticeTracker.loadLedger(childId: childId, defaults: defaults),
            ledger
        )

        // Per-child isolation: another child's ledger is untouched.
        XCTAssertNil(AgreementNoticeTracker.loadLedger(childId: UUID(), defaults: defaults))
    }
}
