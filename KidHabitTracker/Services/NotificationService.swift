import UserNotifications
import SwiftData

struct NotificationService {

    // MARK: - Daily reminder bookkeeping (S2.2.5)

    static let dailyReminderId = "daily-reminder"
    /// UserDefaults keys persisting the reminder settings so the reminder can
    /// be restored after a one-day suppression (and so Settings reflects the
    /// actually-scheduled time across launches).
    static let reminderEnabledKey = "dailyReminderEnabled"
    static let reminderHourKey    = "dailyReminderHour"
    static let reminderMinuteKey  = "dailyReminderMinute"

    static func requestPermission() {
        #if !targetEnvironment(simulator)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in }
        #endif
    }

    /// Reminder copy, personalised with the children's names when available.
    /// Strings resolve to the app language AT SCHEDULING TIME — a later
    /// language switch keeps already-scheduled reminders in the old language
    /// until the next (re)schedule. Accepted for 1.10 (no pending-request
    /// re-localization pass).
    private static func dailyReminderContent(childNames: [String]) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "點點任務")
        let names = childNames.filter { !$0.isEmpty }
        if names.isEmpty {
            content.body = String(localized: "今天的任務還沒完成喔！快來看看有哪些任務吧 ⭐")
        } else {
            // Locale-aware name list (was a hardcoded "、" join): zh
            // "阿倢和沛沛", en "Emma and Liam", ja "アンと リン".
            let nameList = names.formatted(.list(type: .and, width: .standard))
            content.body = String(localized: "\(nameList)，今天的任務還沒完成喔！快來看看有哪些任務吧 ⭐")
        }
        content.sound = .default
        return content
    }

    /// Schedule the repeating daily task reminder at hour/minute and persist
    /// the settings for later restore.
    static func scheduleDailyReminder(hour: Int = 16, minute: Int = 0, childNames: [String] = []) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [dailyReminderId])

        var dateComponents = DateComponents()
        dateComponents.hour = hour
        dateComponents.minute = minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: dateComponents, repeats: true)

        let request = UNNotificationRequest(
            identifier: dailyReminderId,
            content: dailyReminderContent(childNames: childNames),
            trigger: trigger
        )
        center.add(request)

        let defaults = UserDefaults.standard
        defaults.set(true, forKey: reminderEnabledKey)
        defaults.set(hour, forKey: reminderHourKey)
        defaults.set(minute, forKey: reminderMinuteKey)
    }

    /// Every child finished every task today — drop today's pending reminder
    /// and replace it with a one-shot for tomorrow at the same time (iOS has
    /// no "repeating, but skip today" trigger). The repeating schedule is
    /// re-established by `restoreDailyReminderIfNeeded` on a later launch.
    static func suppressDailyReminderForToday(childNames: [String] = []) {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: reminderEnabledKey) else { return }
        let hour = defaults.object(forKey: reminderHourKey) as? Int ?? 16
        let minute = defaults.object(forKey: reminderMinuteKey) as? Int ?? 0

        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [dailyReminderId])

        guard let tomorrowBase = Calendar.current.date(byAdding: .day, value: 1, to: Date()) else { return }
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: tomorrowBase)
        comps.hour = hour
        comps.minute = minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(
            identifier: dailyReminderId,
            content: dailyReminderContent(childNames: childNames),
            trigger: trigger
        )
        center.add(request)
    }

    /// Re-arms the repeating reminder when the user has it enabled but no
    /// pending request exists (e.g. the post-suppression one-shot already
    /// fired). Called from app foregrounding; cheap no-op otherwise.
    static func restoreDailyReminderIfNeeded(childNames: [String] = []) {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: reminderEnabledKey) else { return }
        let hour = defaults.object(forKey: reminderHourKey) as? Int ?? 16
        let minute = defaults.object(forKey: reminderMinuteKey) as? Int ?? 0
        UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
            guard !requests.contains(where: { $0.identifier == dailyReminderId }) else { return }
            scheduleDailyReminder(hour: hour, minute: minute, childNames: childNames)
        }
    }

    /// Notify parent that a child submitted a task for review
    static func notifyParentTaskSubmitted(childName: String, taskTitle: String) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "有新的待審核任務")
        content.body = String(localized: "\(childName) 完成了「\(taskTitle)」，等待你的審核！")
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(
            identifier: "task-submitted-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Notify child that their task was reviewed
    static func notifyChildTaskReviewed(taskTitle: String, approved: Bool) {
        let content = UNMutableNotificationContent()
        content.title = approved ? String(localized: "任務通過！") : String(localized: "任務被退回")
        content.body = approved
            ? String(localized: "「\(taskTitle)」已通過審核，星星已入帳！")
            : String(localized: "「\(taskTitle)」被退回了，再試一次吧！")
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(
            identifier: "task-reviewed-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Notify child about reward redemption result
    static func notifyChildRewardResult(rewardTitle: String, approved: Bool) {
        let content = UNMutableNotificationContent()
        content.title = approved ? String(localized: "獎勵已兌換！") : String(localized: "獎勵兌換被拒絕")
        content.body = approved
            ? String(localized: "「\(rewardTitle)」已經獲得同意囉！")
            : String(localized: "「\(rewardTitle)」的兌換被拒絕了。")
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(
            identifier: "reward-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// 1.14：前景顯示策略——所有本地通知都以橫幅＋通知中心＋聲音呈現（app 在
    /// 前景時系統預設不顯示）。抽成純函式供測試；identifier 目前不影響結果，
    /// 保留參數給未來分流。
    static func foregroundPresentationOptions(for identifier: String) -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    static func cancelAllNotifications() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        // The daily reminder is gone too — record that so the restore path
        // doesn't resurrect it behind the user's back.
        UserDefaults.standard.set(false, forKey: reminderEnabledKey)
    }
}
