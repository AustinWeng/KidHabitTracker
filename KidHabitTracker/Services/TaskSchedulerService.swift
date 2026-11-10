import Foundation
import SwiftData

struct TaskSchedulerService {

    /// Generate today's TaskInstances from active TaskAssignments.
    /// Skips if instances for today already exist.
    ///
    /// 1.13：去重從「每個 assignment 一個」升級為「每個範本一個」——同一
    /// 範本被重複指派給同一小孩時（1.13 前的 UI 沒擋），今天只會有一張卡、
    /// 只能領一份星星。多出來的 assignment 不停用（它可能排在別的日子），
    /// 只是在同一天不再另生實例。
    static func generateTodaysTasks(in context: ModelContext, for family: Family) {
        let today = Date().startOfDay

        for profile in (family.profiles ?? []) where profile.role == .child {
            // Also require a live template: a deleted (isActive == false) or
            // dangling (nil) template must not keep spawning instances.
            let firing = (profile.assignments ?? []).filter { assignment in
                assignment.isActive
                    && assignment.template?.isActive == true
                    && assignmentFires(assignment, on: today)
            }
            let byTemplate = Dictionary(grouping: firing) { $0.template?.id ?? $0.id }

            for group in byTemplate.values {
                // De-dupe on startOfDay instead of isSameDay so a dup pushed
                // from another device (possibly with a different TZ offset)
                // still matches and we don't create a second instance that
                // could later be approved twice for double points.
                let existingInstances = group.flatMap { assignment in
                    (assignment.instances ?? []).filter {
                        Calendar.current.isDate($0.date, inSameDayAs: today)
                    }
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
                        if extra.assignment === canonical?.assignment {
                            // Same-assignment race duplicate (B7): drop it.
                            context.delete(extra)
                        } else if extra.status == .pending {
                            // 1.13 duplicate-assignment leftover: only an
                            // untouched card goes; a submitted / reviewed
                            // one stays as history (its stars are already
                            // out and must remain traceable).
                            context.delete(extra)
                        }
                    }
                    continue
                }

                // Create exactly one instance, on the oldest assignment so
                // every device picks the same owner.
                guard let owner = group.min(by: { a, b in
                    if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                    return a.id.uuidString < b.id.uuidString
                }) else { continue }
                let instance = TaskInstance(assignment: owner, date: today)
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

    /// Whether `rule` fires on `day`. `.once(Date)` returns false from
    /// `includesDay`, so it is compared on the calendar day instead.
    static func ruleFires(_ rule: RecurrenceRule, on day: Date) -> Bool {
        if case .once(let targetDate) = rule {
            return targetDate.isSameDay(as: day)
        }
        return rule.includesDay(day.weekday)
    }

    /// Whether `assignment` should produce an instance on `day`: the rule
    /// fires and the day sits inside the assignment's start / end bounds.
    static func assignmentFires(_ assignment: TaskAssignment, on day: Date) -> Bool {
        guard ruleFires(assignment.recurrenceRule, on: day) else { return false }
        if assignment.startDate.startOfDay > day { return false }
        if let end = assignment.endDate, end.startOfDay < day { return false }
        return true
    }

    // MARK: - 1.13 duplicate assignment guard

    /// Whether two schedules can ever fire on the same day. Used to refuse
    /// assigning a template the child already has (same-day duplicates mean
    /// two identical cards and double stars), while still allowing e.g. two
    /// `.once` assignments of the same template on different dates.
    static func schedulesOverlap(_ a: RecurrenceRule, _ b: RecurrenceRule) -> Bool {
        if case .once(let dayA) = a, case .once(let dayB) = b {
            return dayA.isSameDay(as: dayB)
        }
        return !weekdaySet(of: a).intersection(weekdaySet(of: b)).isEmpty
    }

    private static func weekdaySet(of rule: RecurrenceRule) -> Set<Int> {
        switch rule {
        case .daily: return RecurrenceRule.everydayDaySet
        case .weekdays: return RecurrenceRule.weekdayDaySet
        case .weekends: return RecurrenceRule.weekendDaySet
        case .custom(let days): return Set(days)
        case .once(let date): return [date.weekday]
        }
    }

    /// The child's existing active assignment of `template` whose schedule
    /// overlaps `rule`, if any — the "already assigned" case the creation
    /// sheet must refuse. `excluding` lets an edit sheet skip itself.
    static func conflictingAssignment(
        for child: UserProfile,
        template: TaskTemplate,
        rule: RecurrenceRule,
        excluding excludedId: UUID? = nil
    ) -> TaskAssignment? {
        (child.assignments ?? []).first { assignment in
            assignment.isActive
                && assignment.id != excludedId
                && assignment.template?.id == template.id
                && schedulesOverlap(assignment.recurrenceRule, rule)
        }
    }

    /// Self-healing pass run on launch, before `generateTodaysTasks`:
    /// - Assignments whose template was deleted (isActive == false) get
    ///   deactivated, and their **today + pending** instances are removed.
    ///   Submitted/approved/partial instances are kept so pending reviews and
    ///   history survive.
    /// - WP2（稽核 destructive A15／mirror A7）：template 是 nil 的指派**完全不動**。
    ///   私有庫鏡射分批匯入時，assignment 可能比它的 template 先到，關聯暫時懸空；
    ///   以前這裡會把它停用並寫 updatedAt＝現在，這個較新的時鐘再經鏡射與家庭快照
    ///   贏過所有裝置，孩子的例行任務就在全家消失。generateTodaysTasks 本來就不替
    ///   沒有 template 的指派產生任務，跳過不會讓已刪的範本繼續出任務。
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
                // Dangling (nil) template = relationship not connected yet — leave it alone.
                guard let template = assignment.template else { continue }
                if !template.isActive {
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
    /// `today` is injectable for the streak walk / tests; production
    /// callers leave the default.
    static func todaysTasks(for child: UserProfile, today: Date = Date().startOfDay) -> [TaskInstance] {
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
        // 1.17.6 E-P1-1 補修：`.expired`＝約定被撤銷（只有 `AgreementHistoryView.revoke`
        // 會把補救標成 expired，且它不清 `reviewedAt`），不論 `reviewedAt` 是哪天都不進
        // 今天的清單——否則「當天退回、同一天撤銷」的補救會留在今天、擋住全勤。
        let makeups = (child.makeupInstances ?? [])
            .filter { instance in
                switch instance.status {
                case .pending, .submitted, .rejected:
                    return true
                case .expired:
                    return false
                default:
                    return instance.reviewedAt?.isSameDay(as: today) ?? false
                }
            }
            .sorted { $0.createdAt < $1.createdAt }
        // Makeup first — the agreement is the most current "thing to fix".
        return makeups + regular
    }

    /// A status that closes a task for the day. 1.13: `partial` counts —
    /// the child did part of it and the parent already settled it with
    /// half the stars, so it is no longer "還沒做" (it leaves the "還剩 N 個"
    /// count, and a day of approved + partial tasks is a complete day).
    static func isCompleted(_ status: TaskStatus) -> Bool {
        status == .approved || status == .partial
    }

    /// Count of completed (approved / partial) tasks today for a child.
    static func todaysCompletedCount(for child: UserProfile) -> Int {
        todaysTasks(for: child).filter { isCompleted($0.status) }.count
    }

    /// Count of total tasks today for a child.
    static func todaysTotalCount(for child: UserProfile) -> Int {
        todaysTasks(for: child).count
    }

    /// Whether all of today's tasks are closed (approved / partial).
    static func allTasksCompletedToday(for child: UserProfile) -> Bool {
        let tasks = todaysTasks(for: child)
        guard !tasks.isEmpty else { return false }
        return tasks.allSatisfy { isCompleted($0.status) }
    }

    // MARK: - 1.13 scheduled-day semantics (streak / badges)
    //
    // A "scheduled day" is a day the child had tasks: either an instance
    // exists for it, or a live assignment's rule fires on it (so a day the
    // family never opened the app on still counts as scheduled — and, with
    // no instance, as missed — exactly like the pre-1.13 calendar streak).
    // Days with nothing scheduled (weekends on a 平日 schedule, a gap
    // between assignments) are neutral: they neither break nor extend a run.

    /// Per-call index so multi-day walks don't rescan every instance per day.
    private struct ScheduleIndex {
        let today: Date
        let todaysTasks: [TaskInstance]
        /// startOfDay → instances belonging to that day (assignment-backed
        /// ones with the deleted-template pending filter, plus makeup
        /// instances by their own date).
        let byDay: [Date: [TaskInstance]]
        let liveAssignments: [TaskAssignment]

        /// `category` narrows the index to one task category (used by the
        /// clean_star badge: "days a hygiene task was scheduled"); makeup
        /// instances have no category and are left out of a filtered index.
        init(child: UserProfile, today: Date, category: TaskCategory? = nil) {
            self.today = today
            let matches: (TaskInstance) -> Bool = { instance in
                guard let category else { return true }
                return !instance.isMakeup && instance.assignment?.template?.category == category
            }
            self.todaysTasks = TaskSchedulerService.todaysTasks(for: child, today: today).filter(matches)
            let regular = (child.assignments ?? [])
                .flatMap { $0.instances ?? [] }
                .filter { !($0.status == .pending && $0.assignment?.template?.isActive != true) }
                .filter(matches)
            // 1.17.6 E-P1-1：`.expired` 的補救任務＝約定被撤銷（只有 `AgreementHistoryView.revoke` 會把補救
            // 標成 expired；排程器的過期只走 assignment-backed 實例），「這筆從來不算」——不進排程日索引，
            // 否則那一天永遠是「有排、沒做完」。今天走 `todaysTasks`，它的補救段也明確排除 `.expired`
            // （不看 `reviewedAt`），所以歷史日與今天同一個口徑。
            let makeups = category == nil ? (child.makeupInstances ?? []).filter { $0.status != .expired } : []
            self.byDay = Dictionary(grouping: regular + makeups) { $0.date.startOfDay }
            self.liveAssignments = (child.assignments ?? []).filter {
                $0.isActive && $0.template?.isActive == true
                    && (category == nil || $0.template?.category == category)
            }
        }

        func tasks(on day: Date) -> [TaskInstance] {
            if day.isSameDay(as: today) { return todaysTasks }
            return byDay[day.startOfDay] ?? []
        }

        func isScheduled(_ day: Date) -> Bool {
            if !tasks(on: day).isEmpty { return true }
            return liveAssignments.contains { TaskSchedulerService.assignmentFires($0, on: day) }
        }

        func isComplete(_ day: Date) -> Bool {
            let tasks = tasks(on: day)
            guard !tasks.isEmpty else { return false }
            return tasks.allSatisfy { TaskSchedulerService.isCompleted($0.status) }
        }

        var earliestDay: Date? { byDay.keys.min() }
    }

    /// One scheduled day with its completion state (see the MARK note).
    struct ScheduledDay: Equatable {
        let day: Date
        let isComplete: Bool
    }

    /// Whether `day` is a scheduled day for the child (see the MARK note).
    static func isScheduled(for child: UserProfile, on day: Date, today: Date = Date().startOfDay) -> Bool {
        ScheduleIndex(child: child, today: today).isScheduled(day.startOfDay)
    }

    /// Whether `day` had at least one task and every task is closed
    /// (approved / partial). Today is judged on `todaysTasks` (carried-over
    /// makeup tasks included); past days on the instances dated that day.
    static func isDayComplete(for child: UserProfile, on day: Date, today: Date = Date().startOfDay) -> Bool {
        ScheduleIndex(child: child, today: today).isComplete(day.startOfDay)
    }

    /// Scheduled days strictly after `start` and up to `end` (inclusive),
    /// ascending, each tagged with whether it was completed. `start == nil`
    /// walks from the child's earliest instance. `category` restricts the
    /// question to one task category ("days a hygiene task was scheduled /
    /// all hygiene tasks that day were closed").
    static func scheduledDays(
        for child: UserProfile,
        after start: Date?,
        through end: Date,
        today: Date = Date().startOfDay,
        category: TaskCategory? = nil
    ) -> [ScheduledDay] {
        let index = ScheduleIndex(child: child, today: today, category: category)
        let end = end.startOfDay
        let calendar = Calendar.current
        let first: Date
        if let start {
            guard let next = calendar.date(byAdding: .day, value: 1, to: start.startOfDay) else { return [] }
            first = next
        } else {
            first = index.earliestDay ?? end
        }
        var days: [ScheduledDay] = []
        var cursor = first
        while cursor <= end {
            if index.isScheduled(cursor) {
                days.append(ScheduledDay(day: cursor, isComplete: index.isComplete(cursor)))
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return days
    }

    /// Whether any scheduled day strictly between `start` and `end` was not
    /// completed — the "did the run break?" question behind
    /// `StreakRecord.effectiveStreak`. Days with nothing scheduled are
    /// skipped; `end` itself (normally today, still open) is not judged.
    static func hasMissedScheduledDay(
        for child: UserProfile,
        after start: Date,
        before end: Date,
        today: Date = Date().startOfDay
    ) -> Bool {
        let index = ScheduleIndex(child: child, today: today)
        let calendar = Calendar.current
        let end = end.startOfDay
        guard var cursor = calendar.date(byAdding: .day, value: 1, to: start.startOfDay) else { return false }
        while cursor < end {
            if index.isScheduled(cursor) && !index.isComplete(cursor) { return true }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return false
    }
}
