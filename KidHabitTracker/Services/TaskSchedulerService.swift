import Foundation
import SwiftData

struct TaskSchedulerService {

    /// Generate today's TaskInstances from active TaskAssignments.
    /// Skips if instances for today already exist.
    static func generateTodaysTasks(in context: ModelContext, for family: Family) {
        let today = Date().startOfDay
        let weekday = today.weekday

        for profile in (family.profiles ?? []) where profile.role == .child {
            // Also require a live template: a deleted (isActive == false) or
            // dangling (nil) template must not keep spawning instances.
            for assignment in (profile.assignments ?? [])
            where assignment.isActive && assignment.template?.isActive == true {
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
                    // Equal rank → deterministic tie-break on id (B7): both
                    // devices must converge on the SAME keeper, otherwise
                    // each deletes the other's survivor and the duplicate
                    // ping-pongs across syncs forever.
                    let canonical = existingInstances.max { a, b in
                        if a.status.mergeRank != b.status.mergeRank {
                            return a.status.mergeRank < b.status.mergeRank
                        }
                        return a.id.uuidString < b.id.uuidString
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

    // Same-day de-dup priority lives on TaskStatus.mergeRank so the snapshot
    // merge engine (SnapshotMergeService) and this scheduler share one truth.

    /// Self-healing pass run on launch, before `generateTodaysTasks`:
    /// - Assignments whose template was deleted (isActive == false) or is
    ///   dangling (nil) get deactivated, and their **today + pending**
    ///   instances are removed. Submitted/approved/partial instances are
    ///   kept so pending reviews and history survive.
    /// - Today's pending instances whose recurrence rule no longer includes
    ///   today are removed, so schedule edits take effect the same day.
    /// - Today's pending instances left behind by an already-deactivated
    ///   assignment are removed (historic leftovers self-heal).
    static func reconcileAssignments(in context: ModelContext, for family: Family) {
        let today = Date().startOfDay
        let weekday = today.weekday
        var changed = false

        for profile in (family.profiles ?? []) where profile.role == .child {
            for assignment in (profile.assignments ?? []) where !assignment.isActive {
                // Deactivated assignments (swipe-deleted before the cleanup
                // shipped, or deactivated on another device) can leave a
                // today+pending instance behind — the visibility filter only
                // checks template.isActive, so sweep those up here too.
                for instance in (assignment.instances ?? [])
                where instance.status == .pending && instance.date.isSameDay(as: today) {
                    context.delete(instance)
                    changed = true
                }
            }
            for assignment in (profile.assignments ?? []) where assignment.isActive {
                if assignment.template?.isActive != true {
                    assignment.isActive = false
                    assignment.updatedAt = Date()
                    for instance in (assignment.instances ?? [])
                    where instance.status == .pending && instance.date.isSameDay(as: today) {
                        context.delete(instance)
                    }
                    changed = true
                    continue
                }

                // .once(Date) returns false from includesDay, so handle it
                // separately (same convention as generateTodaysTasks).
                let includesToday: Bool
                if case .once(let targetDate) = assignment.recurrenceRule {
                    includesToday = targetDate.isSameDay(as: today)
                } else {
                    includesToday = assignment.recurrenceRule.includesDay(weekday)
                }
                if !includesToday {
                    for instance in (assignment.instances ?? [])
                    where instance.status == .pending && instance.date.isSameDay(as: today) {
                        context.delete(instance)
                        changed = true
                    }
                }
            }
        }

        if changed {
            do {
                try context.save()
            } catch {
                print("[TaskSchedulerService] Failed to save reconciled assignments: \(error)")
            }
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
                    instance.updatedAt = Date()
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
    /// Includes 1.9 makeup instances (標 🤝): an unfinished makeup task
    /// carries over day after day until it's approved — "it IS today's
    /// task" — so it counts toward the progress ring AND the all-done
    /// (fireworks / daily-bonus) check like any other task.
    static func todaysTasks(for child: UserProfile) -> [TaskInstance] {
        let today = Date().startOfDay
        let regular = (child.assignments ?? [])
            .flatMap { $0.instances ?? [] }
            .filter { $0.date.isSameDay(as: today) }
            // Hide not-yet-started instances whose template was deleted;
            // in-progress / finished ones stay visible for review & history.
            .filter { !($0.status == .pending && $0.assignment?.template?.isActive != true) }
            // Parent-defined order first (sortOrder), template age as tiebreak
            // so untouched lists (all sortOrder == 0) keep a stable order.
            .sorted {
                let lhs = ($0.assignment?.template?.sortOrder ?? 0,
                           $0.assignment?.template?.createdAt ?? Date.distantPast)
                let rhs = ($1.assignment?.template?.sortOrder ?? 0,
                           $1.assignment?.template?.createdAt ?? Date.distantPast)
                return lhs < rhs
            }
        // Makeup tasks: unresolved ones show regardless of creation date
        // (carried over until done — the scheduler never expires/deletes
        // them, see reconcileAssignments/expireOldPendingTasks which only
        // walk assignment-backed instances). Resolved ones show on the day
        // they were reviewed so the child sees the ✓ land, then retire.
        let makeups = (child.makeupInstances ?? [])
            .filter { instance in
                switch instance.status {
                case .pending, .submitted, .rejected:
                    return true
                default:
                    return instance.reviewedAt?.isSameDay(as: today) ?? false
                }
            }
            .sorted { $0.createdAt < $1.createdAt }
        // Makeup first — the agreement is the most current "thing to fix".
        return makeups + regular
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
