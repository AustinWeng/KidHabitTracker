import Foundation
import SwiftData

struct TaskSchedulerService {

    /// Generate today's TaskInstances from active TaskAssignments.
    /// Skips if instances for today already exist.
    static func generateTodaysTasks(in context: ModelContext, for family: Family) {
        let today = Date().startOfDay
        let weekday = today.weekday

        for profile in (family.profiles ?? []) where profile.role == .child {
            for assignment in (profile.assignments ?? []) where assignment.isActive {
                // Check recurrence rule.
                // .once(Date) returns false from includesDay, so handle it separately.
                if case .once(let targetDate) = assignment.recurrenceRule {
                    guard targetDate.isSameDay(as: today) else { continue }
                } else {
                    guard assignment.recurrenceRule.includesDay(weekday) else { continue }
                }

                // Check date bounds
                if assignment.startDate.startOfDay > today { continue }
                if let end = assignment.endDate, end.startOfDay < today { continue }

                // Check if instance already exists for today
                let existsForToday = (assignment.instances ?? []).contains { instance in
                    instance.date.isSameDay(as: today)
                }
                guard !existsForToday else { continue }

                // Create new instance
                let instance = TaskInstance(assignment: assignment, date: today)
                context.insert(instance)
            }
        }

        do {
            try context.save()
        } catch {
            print("[TaskSchedulerService] Failed to save generated tasks: \(error)")
        }
    }

    /// Mark pending TaskInstances older than `daysThreshold` days as `.expired`.
    /// Called on every app launch so stale tasks don't accumulate silently.
    static func expireOldPendingTasks(
        in context: ModelContext,
        for family: Family,
        daysThreshold: Int = 7
    ) {
        guard let cutoff = Calendar.current.date(
            byAdding: .day,
            value: -daysThreshold,
            to: Date().startOfDay
        ) else { return }

        var changed = false
        for profile in (family.profiles ?? []) where profile.role == .child {
            for assignment in (profile.assignments ?? []) {
                for instance in (assignment.instances ?? [])
                where instance.status == .pending && instance.date < cutoff {
                    instance.status = .expired
                    changed = true
                }
            }
        }

        if changed {
            do {
                try context.save()
            } catch {
                print("[TaskSchedulerService] Failed to save expired tasks: \(error)")
            }
        }
    }

    /// Get today's task instances for a specific child.
    static func todaysTasks(for child: UserProfile) -> [TaskInstance] {
        let today = Date().startOfDay
        return (child.assignments ?? [])
            .flatMap { $0.instances ?? [] }
            .filter { $0.date.isSameDay(as: today) }
            .sorted { ($0.assignment?.template?.category.rawValue ?? "") < ($1.assignment?.template?.category.rawValue ?? "") }
    }

    /// Count of completed tasks today for a child.
    static func todaysCompletedCount(for child: UserProfile) -> Int {
        todaysTasks(for: child).filter { $0.status == .approved }.count
    }

    /// Count of total tasks today for a child.
    static func todaysTotalCount(for child: UserProfile) -> Int {
        todaysTasks(for: child).count
    }

    /// Whether all of today's tasks are approved.
    static func allTasksCompletedToday(for child: UserProfile) -> Bool {
        let tasks = todaysTasks(for: child)
        guard !tasks.isEmpty else { return false }
        return tasks.allSatisfy { $0.status == .approved }
    }
}
