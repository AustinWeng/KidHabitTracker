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

                // De-dupe on startOfDay instead of isSameDay so a dup pushed
                // from another device (possibly with a different TZ offset)
                // still matches and we don't create a second instance that
                // could later be approved twice for double points.
                let existingInstances = (assignment.instances ?? []).filter {
                    Calendar.current.isDate($0.date, inSameDayAs: today)
                }
                if !existingInstances.isEmpty {
                    // Keep one canonical instance; drop any extras that a
                    // cross-device race already created. Prefer keeping the
                    // one that has progressed furthest (approved > submitted > pending).
                    let canonical = existingInstances.max { a, b in
                        statusRank(a.status) < statusRank(b.status)
                    }
                    for extra in existingInstances where extra !== canonical {
                        context.delete(extra)
                    }
                    continue
                }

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

    /// Priority order when de-duplicating same-day instances from a
    /// cross-device race: higher rank wins.
    private static func statusRank(_ s: TaskStatus) -> Int {
        switch s {
        case .approved:   return 4
        case .partial:    return 3
        case .submitted:  return 2
        case .rejected, .expired: return 1
        case .pending:    return 0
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
