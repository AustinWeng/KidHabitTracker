import XCTest
@testable import KidHabitTracker

/// 1.15 旅行回憶 — 「當時」年齡貼紙文案（TravelAgeLabel，純函數）。
/// 用固定時區（Asia/Taipei）的 Calendar，結果不隨機器時區漂。
final class TravelAgeLabelTests: XCTestCase {

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
        calendar.locale = Locale(identifier: "zh_TW")
        return calendar
    }()

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testSevenYearsZeroMonths() {
        // SPEC 示範：阿倢 2018-07-15 生，2025-07-21 沖繩 → 7 歲 0 個月
        let text = TravelAgeLabel.text(
            name: "阿倢", birthDate: day(2018, 7, 15), at: day(2025, 7, 21), calendar: calendar
        )
        XCTAssertEqual(text, "阿倢 7 歲 0 個月")
    }

    func testThreeYearsFourMonths() {
        // 沛沛 2022-03-10 生，2025-07-21 → 3 歲 4 個月
        let text = TravelAgeLabel.text(
            name: "沛沛", birthDate: day(2022, 3, 10), at: day(2025, 7, 21), calendar: calendar
        )
        XCTAssertEqual(text, "沛沛 3 歲 4 個月")
    }

    func testDayBeforeBirthdayStillCountsPreviousYear() {
        // 生日前一天：6 歲 11 個月，不能提前進位
        let text = TravelAgeLabel.text(
            name: "阿倢", birthDate: day(2018, 7, 15), at: day(2025, 7, 14), calendar: calendar
        )
        XCTAssertEqual(text, "阿倢 6 歲 11 個月")
    }

    func testUnderOneYearOmitsYears() {
        // 未滿 1 歲只寫「N 個月」
        let text = TravelAgeLabel.text(
            name: "沛沛", birthDate: day(2025, 1, 10), at: day(2025, 7, 21), calendar: calendar
        )
        XCTAssertEqual(text, "沛沛 6 個月")
    }

    func testNewbornIsZeroMonths() {
        let text = TravelAgeLabel.text(
            name: "沛沛", birthDate: day(2025, 7, 1), at: day(2025, 7, 21), calendar: calendar
        )
        XCTAssertEqual(text, "沛沛 0 個月")
    }

    func testNilBirthDateReturnsNil() {
        XCTAssertNil(TravelAgeLabel.text(name: "阿倢", birthDate: nil, at: day(2025, 7, 21), calendar: calendar))
    }

    func testTripBeforeBirthReturnsNil() {
        // 孩子還沒出生的旅行：不顯示貼紙
        XCTAssertNil(TravelAgeLabel.text(
            name: "沛沛", birthDate: day(2022, 3, 10), at: day(2021, 8, 1), calendar: calendar
        ))
    }

    func testTimeOfDayDoesNotAffectResult() {
        // 同一天不同時刻（含跨越 UTC 日界）結果一致
        let early = TravelAgeLabel.text(
            name: "阿倢", birthDate: day(2018, 7, 15, hour: 23), at: day(2025, 7, 15, hour: 1), calendar: calendar
        )
        XCTAssertEqual(early, "阿倢 7 歲 0 個月")
    }

    // MARK: 月底生日／閏日

    func testMonthEndBirthdayClampsToShortMonthEnd() {
        // 01-31 生：Foundation 把「滿一個月」定在短月的月底（02-28），03-01 仍是 1 個月
        //（不會提早進到 2 個月）。這是 Calendar.dateComponents 的既定規則，這裡把它釘住。
        let feb27 = TravelAgeLabel.text(
            name: "沛沛", birthDate: day(2025, 1, 31), at: day(2025, 2, 27), calendar: calendar
        )
        XCTAssertEqual(feb27, "沛沛 0 個月")
        let feb28 = TravelAgeLabel.text(
            name: "沛沛", birthDate: day(2025, 1, 31), at: day(2025, 2, 28), calendar: calendar
        )
        XCTAssertEqual(feb28, "沛沛 1 個月")
        let mar1 = TravelAgeLabel.text(
            name: "沛沛", birthDate: day(2025, 1, 31), at: day(2025, 3, 1), calendar: calendar
        )
        XCTAssertEqual(mar1, "沛沛 1 個月")
        // 隔年 01-30 還是 11 個月，01-31 才滿 1 歲
        let dayBefore = TravelAgeLabel.text(
            name: "沛沛", birthDate: day(2025, 1, 31), at: day(2026, 1, 30), calendar: calendar
        )
        XCTAssertEqual(dayBefore, "沛沛 11 個月")
        let birthday = TravelAgeLabel.text(
            name: "沛沛", birthDate: day(2025, 1, 31), at: day(2026, 1, 31), calendar: calendar
        )
        XCTAssertEqual(birthday, "沛沛 1 歲 0 個月")
    }

    func testLeapDayBirthdayInNonLeapYear() {
        // 02-29 生：平年 02-27 還是 11 個月，02-28（Foundation 把 02-29 夾到當月月底）就滿 1 歲，03-01 也是
        let feb27 = TravelAgeLabel.text(
            name: "阿倢", birthDate: day(2020, 2, 29), at: day(2021, 2, 27), calendar: calendar
        )
        XCTAssertEqual(feb27, "阿倢 11 個月")
        let feb28 = TravelAgeLabel.text(
            name: "阿倢", birthDate: day(2020, 2, 29), at: day(2021, 2, 28), calendar: calendar
        )
        XCTAssertEqual(feb28, "阿倢 1 歲 0 個月")
        let mar1 = TravelAgeLabel.text(
            name: "阿倢", birthDate: day(2020, 2, 29), at: day(2021, 3, 1), calendar: calendar
        )
        XCTAssertEqual(mar1, "阿倢 1 歲 0 個月")
        // 閏年當天滿 4 歲
        let leap = TravelAgeLabel.text(
            name: "阿倢", birthDate: day(2020, 2, 29), at: day(2024, 2, 29), calendar: calendar
        )
        XCTAssertEqual(leap, "阿倢 4 歲 0 個月")
    }
}
