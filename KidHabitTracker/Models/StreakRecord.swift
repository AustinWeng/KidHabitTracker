import Foundation
import SwiftData

@Model
final class StreakRecord {
    var id: UUID = UUID()
    var child: UserProfile?
    var currentStreak: Int = 0
    var longestStreak: Int = 0
    var lastCompletedDate: Date?

    /// 有效連續天數（1.12.2；1.13 改為排程日語意）：上一次全完成之後，只要有
    /// 一個「有排任務的日子」沒做完，連續其實已經斷了，顯示與星星加成都不該
    /// 再用舊數字；`updateStreak` 會在下一個全完成日歸位。沒排任務的日子
    /// （平日限定排程的週末、還沒指派任務的空檔）是中性的，不會讓連續歸零。
    var effectiveStreak: Int {
        guard let last = lastCompletedDate else { return 0 }
        let today = Date().startOfDay
        // 昨天或今天完成：中間沒有任何一天可能漏掉，免掃任務資料。
        if today.daysFrom(last) <= 1 { return currentStreak }
        // 沒有 child 可查任務（孤兒記錄）：退回 1.12.2 的保守規則。
        guard let child else { return 0 }
        return TaskSchedulerService.hasMissedScheduledDay(for: child, after: last, before: today)
            ? 0 : currentStreak
    }
    /// Date the daily-completion bonus was last awarded.
    /// Used to prevent double-awarding when a task is rejected and
    /// re-approved on the same day.
    var lastDailyBonusDate: Date? = nil
    /// Number of bonus stars awarded on `lastDailyBonusDate`.
    /// Stored so the bonus can be revoked or adjusted if the family setting
    /// is changed after the bonus was already issued today.
    var lastDailyBonusAmount: Int = 0
    /// Pipe-separated record of every daily-completion bonus actually
    /// awarded: "YYYYMMDD:amount|YYYYMMDD:amount|...".
    /// Written by PointsService.checkDailyBonus; read by RewardShopView
    /// to display an accurate history rather than a task-completion estimate.
    var bonusHistory: String = ""
    /// Last local mutation time — merge arbiter for the streak field group
    /// (newer wins whole group; longestStreak additionally max-protected).
    var updatedAt: Date = Date()

    init(child: UserProfile) {
        self.id = UUID()
        self.child = child
        self.currentStreak = 0
        self.longestStreak = 0
    }
}

// MARK: - Bonus history helpers

extension StreakRecord {
    /// Returns all recorded bonus awards as (date, amount) tuples,
    /// newest first.
    var parsedBonusHistory: [(date: Date, amount: Int)] {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        return bonusHistory
            .split(separator: "|")
            .compactMap { entry -> (date: Date, amount: Int)? in
                let parts = entry.split(separator: ":")
                guard parts.count == 2,
                      let date = fmt.date(from: String(parts[0])),
                      let amount = Int(parts[1]) else { return nil }
                return (date: date, amount: amount)
            }
            .sorted { $0.date > $1.date }
    }

    /// Appends (or updates) a bonus-award entry for `date`.
    func appendBonusAward(amount: Int, on date: Date) {
        let key = bonusDateKey(date)
        var entries = bonusHistory.split(separator: "|").map(String.init)
        entries.removeAll { $0.hasPrefix(key + ":") }
        entries.append("\(key):\(amount)")
        // Prune entries older than 30 days.
        let cutoffKey = bonusDateKey(
            Calendar.current.date(byAdding: .day, value: -30, to: date) ?? date
        )
        entries = entries.filter { ($0.split(separator: ":").first.map(String.init) ?? "") >= cutoffKey }
        bonusHistory = entries.joined(separator: "|")
    }

    /// Removes the bonus-award entry for `date` (if any).
    func removeBonusAward(on date: Date) {
        let key = bonusDateKey(date)
        bonusHistory = bonusHistory
            .split(separator: "|")
            .map(String.init)
            .filter { !$0.hasPrefix(key + ":") }
            .joined(separator: "|")
    }

    /// Updates the bonus-award entry for `date` to a new `amount`.
    func updateBonusAward(to amount: Int, on date: Date) {
        removeBonusAward(on: date)
        appendBonusAward(amount: amount, on: date)
    }

    private func bonusDateKey(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd"
        return fmt.string(from: date)
    }
}
