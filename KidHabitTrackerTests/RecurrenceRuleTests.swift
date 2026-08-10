import XCTest
@testable import KidHabitTracker

/// S4 unit tests for `RecurrenceRule`'s compact string wire format and the
/// canonical weekday sets (S2.2.8 single source of truth).
final class RecurrenceRuleTests: XCTestCase {

    // MARK: once — local-time-zone round-trip

    func testOnceRoundTripsInLocalTimeZoneIncludingEarlyMorning() throws {
        // 05:30 local — the exact case the old GMT encoder got wrong: in
        // UTC+8, 05:30 local is 21:30 UTC *yesterday*, so "once:" used to
        // serialize the previous calendar day.
        var comps = DateComponents()
        comps.year = 2026; comps.month = 1; comps.day = 15
        comps.hour = 5; comps.minute = 30
        let earlyMorning = try XCTUnwrap(Calendar.current.date(from: comps))

        let stored = RecurrenceRule.once(earlyMorning).storedValue
        XCTAssertEqual(stored, "once:2026-01-15", "encoder must use the local calendar day")

        guard case .once(let decoded) = RecurrenceRule.decode(stored) else {
            return XCTFail("decode(\(stored)) did not return .once")
        }
        XCTAssertTrue(Calendar.current.isDate(decoded, inSameDayAs: earlyMorning),
                      "round-trip must land on the same local calendar day")

        // And a mid-day time for good measure.
        comps.hour = 14; comps.minute = 0
        let afternoon = try XCTUnwrap(Calendar.current.date(from: comps))
        guard case .once(let decoded2) = RecurrenceRule.decode(RecurrenceRule.once(afternoon).storedValue) else {
            return XCTFail("afternoon round-trip did not return .once")
        }
        XCTAssertTrue(Calendar.current.isDate(decoded2, inSameDayAs: afternoon))
    }

    func testOnceLegacyGMTStringDecodesToSameLocalDay() {
        // A string persisted by the old GMT-based formatter. The new local
        // parser must map "once:2026-03-10" onto local 2026-03-10 — for a
        // positive-UTC-offset zone (Asia/Taipei, +8) that is the same
        // calendar day the legacy GMT parser scheduled (GMT midnight ==
        // 08:00 local, same date).
        guard case .once(let decoded) = RecurrenceRule.decode("once:2026-03-10") else {
            return XCTFail("legacy once string did not decode to .once")
        }
        let ymd = Calendar.current.dateComponents([.year, .month, .day], from: decoded)
        XCTAssertEqual(ymd.year, 2026)
        XCTAssertEqual(ymd.month, 3)
        XCTAssertEqual(ymd.day, 10)
    }

    // MARK: custom — empty/garbage fallback and round-trip

    func testCustomEmptyOrInvalidDaySetFallsBackToDaily() {
        // "custom:" with no valid day would never match any weekday and the
        // task would silently stop generating — must fall back to .daily.
        XCTAssertEqual(RecurrenceRule.decode("custom:"), .daily)
        XCTAssertEqual(RecurrenceRule.decode("custom:0,8"), .daily)   // out of 1...7
        XCTAssertEqual(RecurrenceRule.decode("custom:abc"), .daily)
        // Unknown strings degrade to .daily too.
        XCTAssertEqual(RecurrenceRule.decode("someFutureRule"), .daily)
        // Valid days survive; out-of-range members are filtered out.
        XCTAssertEqual(RecurrenceRule.decode("custom:1,7"), .custom([1, 7]))
        XCTAssertEqual(RecurrenceRule.decode("custom:9,3"), .custom([3]))
    }

    func testCustomAndFixedRulesRoundTripThroughStoredValue() {
        for rule: RecurrenceRule in [.daily, .weekdays, .weekends, .custom([2, 4, 6])] {
            XCTAssertEqual(RecurrenceRule.decode(rule.storedValue), rule)
        }
    }

    // MARK: includesDay — all cases

    func testIncludesDayAllCases() {
        for day in 1...7 {
            XCTAssertTrue(RecurrenceRule.daily.includesDay(day))
            XCTAssertEqual(RecurrenceRule.weekdays.includesDay(day), (2...6).contains(day))
            XCTAssertEqual(RecurrenceRule.weekends.includesDay(day), day == 1 || day == 7)
            XCTAssertEqual(RecurrenceRule.custom([3, 5]).includesDay(day), day == 3 || day == 5)
            // once is handled by date comparison in TaskSchedulerService,
            // never by weekday membership.
            XCTAssertFalse(RecurrenceRule.once(Date()).includesDay(day))
        }
    }

    // MARK: Canonical day sets — single source of truth (S2.2.8)

    func testCanonicalDaySetsAreTheSingleSourceOfTruth() {
        XCTAssertEqual(RecurrenceRule.everydayDaySet, Set(1...7))
        XCTAssertEqual(RecurrenceRule.weekdayDaySet, Set(2...6))
        XCTAssertEqual(RecurrenceRule.weekendDaySet, [1, 7])

        // WeekdayPickerView's shortcut chips forward the enum's constants —
        // the two UIs can never drift apart.
        XCTAssertEqual(WeekdayPickerView.everydayDays, RecurrenceRule.everydayDaySet)
        XCTAssertEqual(WeekdayPickerView.weekdayDays, RecurrenceRule.weekdayDaySet)
        XCTAssertEqual(WeekdayPickerView.weekendDays, RecurrenceRule.weekendDaySet)

        // displayName recognizes the canonical sets emitted by the picker.
        // 1.10: labels go through the String Catalog, so assert structurally
        // (canonical custom sets collapse onto the fixed cases' labels) —
        // this holds in ANY app language, unlike a hardcoded zh literal.
        XCTAssertEqual(RecurrenceRule.custom(Array(RecurrenceRule.everydayDaySet)).displayName,
                       RecurrenceRule.daily.displayName)
        XCTAssertEqual(RecurrenceRule.custom(Array(RecurrenceRule.weekdayDaySet)).displayName,
                       RecurrenceRule.weekdays.displayName)
        XCTAssertEqual(RecurrenceRule.custom(Array(RecurrenceRule.weekendDaySet)).displayName,
                       RecurrenceRule.weekends.displayName)
        // Non-canonical sets render as the "每週…" list — the displayName
        // must embed the locale-aware weekday list for the current locale.
        XCTAssertTrue(
            RecurrenceRule.custom([2, 4]).displayName
                .contains(RecurrenceRule.weekdayListLabel(for: [2, 4]))
        )
    }

    // MARK: Locale-aware weekday list (1.10 — replaces the hardcoded zh array)

    func testWeekdayListLabelPerLocale() {
        let cal = Calendar(identifier: .gregorian)
        // zh-Hant: veryShort symbols 日一二三四五六 joined with 頓號 —
        // 1.10 review ruling (ICU narrow list gave "一和三", a regression
        // from the original "每週一、三" rendering).
        XCTAssertEqual(
            RecurrenceRule.weekdayListLabel(for: [2, 4], calendar: cal, locale: Locale(identifier: "zh_TW")),
            "一、三"
        )
        // Days are sorted regardless of input order, Sunday(1) sorts first.
        XCTAssertEqual(
            RecurrenceRule.weekdayListLabel(for: [7, 1], calendar: cal, locale: Locale(identifier: "zh_TW")),
            "日、六"
        )
        // ja: veryShort 月/水 joined with the nakaguro (毎週火・木 style).
        XCTAssertEqual(
            RecurrenceRule.weekdayListLabel(for: [2, 4], calendar: cal, locale: Locale(identifier: "ja_JP")),
            "月・水"
        )
        // en: short symbols ("Mon"/"Wed" — single letters were ambiguous),
        // comma-joined per the review ruling ("Every Tue, Thu").
        XCTAssertEqual(
            RecurrenceRule.weekdayListLabel(for: [2, 4], calendar: cal, locale: Locale(identifier: "en_US")),
            "Mon, Wed"
        )
    }
}
