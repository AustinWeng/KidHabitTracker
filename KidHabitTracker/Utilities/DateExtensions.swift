import Foundation

extension Date {
    var startOfDay: Date {
        Calendar.current.startOfDay(for: self)
    }

    var isToday: Bool {
        Calendar.current.isDateInToday(self)
    }

    var isYesterday: Bool {
        Calendar.current.isDateInYesterday(self)
    }

    var weekday: Int {
        Calendar.current.component(.weekday, from: self)
    }

    /// Locale-aware "M/d (weekday)" — zh-Hant "7/30（週四）", en "Thu, 7/30",
    /// ja "7/30(木)". Was a hardcoded zh formatter pre-1.10.
    var shortDateString: String {
        formatted(.dateTime.month(.defaultDigits).day().weekday(.abbreviated))
    }

    /// Locale-aware clock time that follows the system 12/24-hour setting
    /// (was a hardcoded zh "HH:mm" formatter pre-1.10).
    var timeString: String {
        formatted(date: .omitted, time: .shortened)
    }

    var relativeString: String {
        // 1.10 smoke-test strings for the String Catalog pipeline — the keys
        // are the zh-Hant source strings (sourceLanguage: zh-Hant), with
        // en/ja values in Resources/Localizable.xcstrings.
        if isToday { return String(localized: "今天") }
        if isYesterday { return String(localized: "昨天") }
        return shortDateString
    }

    func isSameDay(as other: Date) -> Bool {
        Calendar.current.isDate(self, inSameDayAs: other)
    }

    func daysFrom(_ other: Date) -> Int {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: other)
        let end = calendar.startOfDay(for: self)
        return calendar.dateComponents([.day], from: start, to: end).day ?? 0
    }
}
