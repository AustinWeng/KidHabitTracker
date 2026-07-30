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

    var shortDateString: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh-Hant_TW")
        formatter.dateFormat = "M/d (E)"
        return formatter.string(from: self)
    }

    var timeString: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh-Hant_TW")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: self)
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
