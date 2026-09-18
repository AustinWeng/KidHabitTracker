// STUB — 合併時以對方版本為準
import Foundation

/// 「當時」年齡貼紙文案（U1 實作正式版）：「阿倢 7 歲 0 個月」；birthDate nil 回 nil。
enum TravelAgeLabel {
    static func text(name: String, birthDate: Date?, at date: Date, calendar: Calendar = .current) -> String? {
        guard let birthDate else { return nil }
        let from = calendar.startOfDay(for: birthDate)
        let to = calendar.startOfDay(for: date)
        guard to >= from else { return nil }
        let components = calendar.dateComponents([.year, .month], from: from, to: to)
        let years = components.year ?? 0
        let months = components.month ?? 0
        return String(localized: "\(name) \(years) 歲 \(months) 個月")
    }
}
