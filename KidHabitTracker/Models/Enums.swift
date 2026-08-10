import Foundation

enum UserRole: String, Codable, CaseIterable {
    case parent
    case child
}

/// Child gender, used to pick the WHO growth-standard table (S3).
/// `UserProfile.gender` stores the raw string (nil = 未設定) so an unknown
/// future value degrades to "unset" instead of breaking model decode.
enum Gender: String, Codable, CaseIterable {
    case male
    case female

    var displayName: String {
        switch self {
        case .male: return String(localized: "男生")
        case .female: return String(localized: "女生")
        }
    }
}

enum TaskCategory: String, Codable, CaseIterable {
    case academics  // 課業
    case chores     // 家事
    case hygiene    // 衛生
    case exercise   // 運動
    case character  // 品格

    var displayName: String {
        switch self {
        case .academics: return String(localized: "課業")
        case .chores: return String(localized: "家事")
        case .hygiene: return String(localized: "衛生")
        case .exercise: return String(localized: "運動")
        case .character: return String(localized: "品格")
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
        case .easy: return String(localized: "簡單")
        case .medium: return String(localized: "普通")
        case .hard: return String(localized: "困難")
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

    /// Priority when two devices disagree about the same task instance
    /// (same-day de-dup in TaskSchedulerService AND cross-device snapshot
    /// merge in SnapshotMergeService): deeper progress wins.
    /// approved > partial > submitted > rejected/expired > pending.
    var mergeRank: Int {
        switch self {
        case .approved:   return 4
        case .partial:    return 3
        case .submitted:  return 2
        case .rejected, .expired: return 1
        case .pending:    return 0
        }
    }
}

enum RewardTier: String, Codable, CaseIterable {
    case small
    case medium
    case large
    case epic

    var displayName: String {
        switch self {
        case .small: return String(localized: "小獎勵")
        case .medium: return String(localized: "中獎勵")
        case .large: return String(localized: "大獎勵")
        case .epic: return String(localized: "超級大獎")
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

    // MARK: Canonical day sets (single source of truth — S2.2.8)
    // Everything that needs to know what 每天/平日/週末 mean (this enum's
    // displayName/includesDay AND WeekdayPickerView's shortcut chips) refers
    // to these three constants. 1 = Sunday … 7 = Saturday.
    static let everydayDaySet: Set<Int> = [1, 2, 3, 4, 5, 6, 7]
    static let weekdayDaySet:  Set<Int> = [2, 3, 4, 5, 6]
    static let weekendDaySet:  Set<Int> = [1, 7]

    var displayName: String {
        switch self {
        case .daily: return String(localized: "每天")
        case .weekdays: return String(localized: "平日")
        case .weekends: return String(localized: "週末")
        case .custom(let days):
            // Recognize the canonical sets the weekday picker emits so the
            // list shows "平日" instead of the verbose "每週一、二、三、四、五".
            let daySet = Set(days)
            if daySet == Self.everydayDaySet { return String(localized: "每天") }
            if daySet == Self.weekdayDaySet { return String(localized: "平日") }
            if daySet == Self.weekendDaySet { return String(localized: "週末") }
            return String(localized: "每週\(Self.weekdayListLabel(for: days))")
        case .once(let date):
            // Locale-aware (was hardcoded zh_TW dateStyle .medium — same
            // rendering for zh-Hant, natural formats everywhere else).
            return date.formatted(date: .abbreviated, time: .omitted)
        }
    }

    /// Locale-aware weekday list for the "每週…" label — zh "二、四",
    /// en "Tue, Thu", ja "火・木". Symbols come from the calendar (index 0 =
    /// Sunday — matches this enum's 1=Sun…7=Sat convention). Per the 1.10
    /// review ruling: en uses shortWeekdaySymbols (single letters like
    /// "T, T" are ambiguous), zh/ja keep veryShort; the shipped locales get
    /// deterministic separators (ICU's zh narrow list rendered "一和三",
    /// a regression from the original 頓號 join). Calendar/locale are
    /// injectable so unit tests can pin each locale deterministically.
    static func weekdayListLabel(
        for days: [Int],
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        var cal = calendar
        cal.locale = locale
        let language = locale.language.languageCode?.identifier ?? ""
        let symbols = language == "en"
            ? cal.shortWeekdaySymbols
            : cal.veryShortWeekdaySymbols
        let names = days.sorted().compactMap { day in
            symbols.indices.contains(day - 1) ? symbols[day - 1] : nil
        }
        switch language {
        case "zh": return names.joined(separator: "、")
        case "ja": return names.joined(separator: "・")
        case "en": return names.joined(separator: ", ")
        default:
            return names.formatted(.list(type: .and, width: .narrow).locale(locale))
        }
    }

    func includesDay(_ weekday: Int) -> Bool {
        switch self {
        case .daily: return true
        case .weekdays: return Self.weekdayDaySet.contains(weekday)
        case .weekends: return Self.weekendDaySet.contains(weekday)
        case .custom(let days): return days.contains(weekday)
        case .once: return false  // handled separately in TaskSchedulerService
        }
    }

    // MARK: - String storage helpers

    /// Formatter for the "once:YYYY-MM-DD" payload. Runs in the device's
    /// local time zone — ISO8601DateFormatter defaults to GMT, which made a
    /// one-time task created before 08:00 in UTC+8 serialize as *yesterday's*
    /// date. Old GMT-encoded strings still decode onto the same local
    /// calendar day for positive-UTC-offset zones (see decode note below).
    private static var onceDateFormatter: ISO8601DateFormatter {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate]
        iso.timeZone = .current
        return iso
    }

    var storedValue: String {
        switch self {
        case .daily: return "daily"
        case .weekdays: return "weekdays"
        case .weekends: return "weekends"
        case .custom(let days):
            return "custom:" + days.map(String.init).joined(separator: ",")
        case .once(let date):
            return "once:" + Self.onceDateFormatter.string(from: date)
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
                // "custom:" with no valid day would never match any weekday
                // and the task silently stops generating — fall back to daily.
                return days.isEmpty ? .daily : .custom(days)
            }
            if raw.hasPrefix("once:") {
                let dateStr = String(raw.dropFirst("once:".count))
                // Parse in the local time zone: "YYYY-MM-DD" → local midnight.
                // Backward compat: a legacy GMT-encoded string decoded here
                // yields local midnight of the same YYYY-MM-DD, which in
                // UTC+8 is the same calendar day the old GMT parser produced
                // (GMT midnight == local 08:00) — scheduling is unchanged.
                if let date = Self.onceDateFormatter.date(from: dateStr) {
                    return .once(date)
                }
            }
            return .daily
        }
    }
}

// NOTE (S2.2.7): the old hardcoded `LevelInfo` ladder enum was removed in
// 1.8 — it had no remaining callers. All level names/thresholds/progress
// come from the per-family `LevelDefinition` models (see
// UserProfile.levelName / levelProgress and DataSeeder.ensureLevelDefinitions).
