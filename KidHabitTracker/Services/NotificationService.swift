import UserNotifications
import SwiftData

struct NotificationService {

    static func requestPermission() {
        #if !targetEnvironment(simulator)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in }
        #endif
    }

    /// Schedule daily task reminder at specified hour/minute
    static func scheduleDailyReminder(hour: Int = 16, minute: Int = 0) {
        let center = UNUserNotificationCenter.current()

        // Remove old daily reminders
        center.removePendingNotificationRequests(withIdentifiers: ["daily-reminder"])

        let content = UNMutableNotificationContent()
        content.title = "點點任務"
        content.body = "今天的任務還沒完成喔！快來看看有哪些任務吧 ⭐"
        content.sound = .default

        var dateComponents = DateComponents()
        dateComponents.hour = hour
        dateComponents.minute = minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: dateComponents, repeats: true)

        let request = UNNotificationRequest(identifier: "daily-reminder", content: content, trigger: trigger)
        center.add(request)
    }

    /// Notify parent that a child submitted a task for review
    static func notifyParentTaskSubmitted(childName: String, taskTitle: String) {
        let content = UNMutableNotificationContent()
        content.title = "有新的待審核任務"
        content.body = "\(childName) 完成了「\(taskTitle)」，等待你的審核！"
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
        content.title = approved ? "任務通過！" : "任務被退回"
        content.body = approved
            ? "「\(taskTitle)」已通過審核，星星已入帳！"
            : "「\(taskTitle)」被退回了，再試一次吧！"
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
        content.title = approved ? "獎勵已兌換！" : "獎勵兌換被拒絕"
        content.body = approved
            ? "「\(rewardTitle)」已經獲得同意囉！"
            : "「\(rewardTitle)」的兌換被拒絕了。"
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(
            identifier: "reward-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request)
    }

    static func cancelAllNotifications() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }
}
