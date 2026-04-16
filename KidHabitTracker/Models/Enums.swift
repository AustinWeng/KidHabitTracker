import Foundation

enum UserRole: String, Codable, CaseIterable {
    case parent
    case child
}

enum TaskCategory: String, Codable, CaseIterable {
    case academics  // 課業
    case chores     // 家事
    case hygiene    // 衛生
    case exercise   // 運動
    case character  // 品格

    var displayName: String {
        switch self {
        case .academics: return "課業"
        case .chores: return "家事"
        case .hygiene: return "衛生"
        case .exercise: return "運動"
        case .character: return "品格"
        }
    }

    var iconName: String {
        switch self {
        case .academics: return "book.fill"
        case .chores: return "house.fill"
        case .hygiene: return "sparkles"
        case .exercise: return "figure.run"
        case .character: return "heart.fill"
        }
    }

    var color: String {
        switch self {
        case .academics: return "categoryAcademics"
        case .chores: return "categoryChores"
        case .hygiene: return "categoryHygiene"
        case .exercise: return "categoryExercise"
        case .character: return "categoryCharacter"
        }
    }
}

enum Difficulty: String, Codable, CaseIterable {
    case easy
    case medium
    case hard

    var displayName: String {
        switch self {
        case .easy: return "簡單"
        case .medium: return "普通"
        case .hard: return "困難"
        }
    }

    var pointValue: Int {
        switch self {
        case .easy: return 1
        case .medium: return 2
        case .hard: return 3
        }
    }
}

enum TaskStatus: String, Codable {
    case pending    // 待完成
    case submitted  // 已提交，待審核
    case approved   // 已通過
    case rejected   // 已退回
    case partial    // 部分完成
    case expired    // 已過期（超過7天仍未提交）
}

enum RewardTier: String, Codable, CaseIterable {
    case small
    case medium
    case large
    case epic

    var displayName: String {
        switch self {
        case .small: return "小獎勵"
        case .medium: return "中獎勵"
        case .large: return "大獎勵"
        case .epic: return "超級大獎"
        }
    }

    var costRange: ClosedRange<Int> {
        switch self {
        case .small: return 10...20
        case .medium: return 30...50
        case .large: return 80...150
        case .epic: return 200...500
        }
    }
}

enum RedemptionStatus: String, Codable {
    case requested
    case approved
    case denied
}

/// Recurrence encoded as a compact string so SwiftData stores it as a plain
/// `String` attribute — enums with associated values fail CloudKit schema
/// validation when the containing @Model is mirrored via
/// NSPersistentCloudKitContainer.
///
/// Wire format:
///   - "daily"                          → every day
///   - "weekdays" / "weekends"          → legacy; decoded but not shown in UI
///   - "custom:1,2,3"  (1=Sun … 7=Sat) → once a week on the chosen day(s)
///   - "once:2024-12-25"                → one-time task on a specific date
enum RecurrenceRule: Equatable, Hashable {
    case daily
    case weekdays   // legacy — kept for backward-compat decoding only
    case weekends   // legacy — kept for backward-compat decoding only
    case custom([Int]) // 1=Sunday, 7=Saturday; used for "每週" weekly tasks
    case once(Date)    // one-time task on a specific calendar date

    var displayName: String {
        switch self {
        case .daily: return "每天"
        case .weekdays: return "平日"
        case .weekends: return "週末"
        case .custom(let days):
            let dayNames = ["日", "一", "二", "三", "四", "五", "六"]
            let selected = days.map { dayNames[$0 - 1] }.joined(separator: "、")
            return "每週\(selected)"
        case .once(let date):
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            formatter.locale = Locale(identifier: "zh_TW")
            return formatter.string(from: date)
        }
    }

    func includesDay(_ weekday: Int) -> Bool {
        switch self {
        case .daily: return true
        case .weekdays: return (2...6).contains(weekday)
        case .weekends: return weekday == 1 || weekday == 7
        case .custom(let days): return days.contains(weekday)
        case .once: return false  // handled separately in TaskSchedulerService
        }
    }

    // MARK: - String storage helpers

    var storedValue: String {
        switch self {
        case .daily: return "daily"
        case .weekdays: return "weekdays"
        case .weekends: return "weekends"
        case .custom(let days):
            return "custom:" + days.map(String.init).joined(separator: ",")
        case .once(let date):
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withFullDate]
            return "once:" + iso.string(from: date)
        }
    }

    static func decode(_ raw: String) -> RecurrenceRule {
        switch raw {
        case "daily": return .daily
        case "weekdays": return .weekdays
        case "weekends": return .weekends
        default:
            if raw.hasPrefix("custom:") {
                let body = String(raw.dropFirst("custom:".count))
                let days = body
                    .split(separator: ",")
                    .compactMap { Int($0) }
                    .filter { (1...7).contains($0) }
                return .custom(days)
            }
            if raw.hasPrefix("once:") {
                let dateStr = String(raw.dropFirst("once:".count))
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withFullDate]
                if let date = iso.date(from: dateStr) {
                    return .once(date)
                }
            }
            return .daily
        }
    }
}

enum LevelInfo: CaseIterable {
    case seed, sprout, sapling, tree, forest

    var displayName: String {
        switch self {
        case .seed: return "小種子"
        case .sprout: return "小幼苗"
        case .sapling: return "小樹"
        case .tree: return "大樹"
        case .forest: return "大森林"
        }
    }

    var iconName: String {
        switch self {
        case .seed: return "leaf"
        case .sprout: return "leaf.fill"
        case .sapling: return "tree"
        case .tree: return "tree.fill"
        case .forest: return "tree.circle.fill"
        }
    }

    var requiredStars: Int {
        switch self {
        case .seed: return 0
        case .sprout: return 50
        case .sapling: return 150
        case .tree: return 400
        case .forest: return 1000
        }
    }

    static func level(forTotalStars stars: Int) -> LevelInfo {
        if stars >= 1000 { return .forest }
        if stars >= 400 { return .tree }
        if stars >= 150 { return .sapling }
        if stars >= 50 { return .sprout }
        return .seed
    }

    static func progress(forTotalStars stars: Int) -> Double {
        let current = level(forTotalStars: stars)
        let allCases = LevelInfo.allCases
        guard let currentIndex = allCases.firstIndex(of: current) else { return 0 }
        let nextIndex = allCases.index(after: currentIndex)
        guard nextIndex < allCases.endIndex else { return 1.0 }
        let next = allCases[nextIndex]
        let range = Double(next.requiredStars - current.requiredStars)
        let progress = Double(stars - current.requiredStars) / range
        return min(max(progress, 0), 1)
    }
}
