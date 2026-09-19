import Foundation

/// 1.15 旅行回憶：「當時」年齡貼紙文案（「阿倢 7 歲 0 個月」）。純函數。
///
/// 產品鐵則：一人一顆貼紙、只描述那個孩子當時幾歲，不拿來做手足比較。
enum TravelAgeLabel {
    /// - Parameters:
    ///   - name: 孩子名字（貼紙前綴）。
    ///   - birthDate: 生日；nil → 回 nil（沒生日就不顯示貼紙）。
    ///   - date: 旅行日期（通常是 trip.startDate 或 place.visitedAt）。
    ///   - calendar: 算整年／整月用的曆；預設 .current，測試傳固定時區。
    /// - Returns: 「〇〇 7 歲 0 個月」；未滿 1 歲只寫「〇〇 6 個月」；
    ///   旅行早於出生（孩子還沒出生）回 nil。
    static func text(
        name: String,
        birthDate: Date?,
        at date: Date,
        calendar: Calendar = .current
    ) -> String? {
        guard let birthDate else { return nil }
        let start = calendar.startOfDay(for: birthDate)
        let end = calendar.startOfDay(for: date)
        guard end >= start else { return nil }
        let components = calendar.dateComponents([.year, .month], from: start, to: end)
        let years = max(components.year ?? 0, 0)
        let months = max(components.month ?? 0, 0)
        if years == 0 {
            return String(localized: "\(name) \(months) 個月")
        }
        return String(localized: "\(name) \(years) 歲 \(months) 個月")
    }
}
