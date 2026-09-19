import Foundation
import SwiftData

struct AchievementService {

    /// Check all badge criteria for a child and award any newly earned badges.
    static func checkAchievements(for child: UserProfile, in context: ModelContext) {
        // toMany relationships are Optional arrays (CloudKit requirement) —
        // default to [] when nil so downstream logic stays simple.
        let earnedIds = Set((child.achievements ?? []).map { $0.badgeId })
        let allInstances = (child.assignments ?? []).flatMap { $0.instances ?? [] }
        let approvedInstances = allInstances.filter { $0.status == .approved }
        let today = Date().startOfDay

        // early_bird (1.13 — the badge had no award logic at all): 5
        // consecutive scheduled days, each with a task submitted before
        // 08:00 that was later approved. Scheduled-day semantics match the
        // streak: days with nothing scheduled are skipped, a scheduled day
        // without an early approved submission breaks the run.
        if !earnedIds.contains("early_bird") {
            let earlyDays = Set(approvedInstances.compactMap { instance -> Date? in
                guard let submitted = instance.submittedAt, isBeforeEight(submitted) else { return nil }
                return instance.date.startOfDay
            })
            let scheduled = TaskSchedulerService
                .scheduledDays(for: child, after: nil, through: today)
                .map(\.day)
            if longestRun(over: scheduled, today: today, qualifies: { earlyDays.contains($0) }) >= 5 {
                awardBadge("early_bird", to: child, in: context)
            }
        }

        // streak_3: 3-day streak
        if !earnedIds.contains("streak_3"),
           (child.streakRecord?.currentStreak ?? 0) >= 3 {
            awardBadge("streak_3", to: child, in: context)
        }

        // habit_master: 7-day streak
        if !earnedIds.contains("habit_master"),
           (child.streakRecord?.currentStreak ?? 0) >= 7 {
            awardBadge("habit_master", to: child, in: context)
        }

        // streak_14: 14-day streak
        if !earnedIds.contains("streak_14"),
           (child.streakRecord?.currentStreak ?? 0) >= 14 {
            awardBadge("streak_14", to: child, in: context)
        }

        // busy_bee: 50 total approved tasks
        if !earnedIds.contains("busy_bee"),
           approvedInstances.count >= 50 {
            awardBadge("busy_bee", to: child, in: context)
        }

        // bookworm: 20 reading tasks. Primary signal is the stable
        // builtinKey (survives renames and, from 1.10 on, localized titles).
        // The title.contains("閱讀") fallback is kept ON PURPOSE: before
        // 1.10, parent-created tasks whose title mentions 閱讀 also counted
        // toward this badge — dropping the substring check would silently
        // roll back those children's progress on upgrade. Accepted cost:
        // zh-titled custom reading tasks keep counting, en/ja ones don't
        // (they never did).
        if !earnedIds.contains("bookworm") {
            let readingCount = approvedInstances.filter {
                let template = $0.assignment?.template
                return template?.builtinKey == "read_30min"
                    || (template?.title.contains("閱讀") ?? false)
            }.count
            if readingCount >= 20 {
                awardBadge("bookworm", to: child, in: context)
            }
        }

        // helper: 10 character category tasks
        if !earnedIds.contains("helper") {
            let characterCount = approvedInstances.filter {
                $0.assignment?.template?.category == .character
            }.count
            if characterCount >= 10 {
                awardBadge("helper", to: child, in: context)
            }
        }

        // clean_star: 14 consecutive hygiene days (1.13 — the description
        // has always said 連續 14 天, but the check counted 14 hygiene
        // approvals in total). The sequence is the days a hygiene task was
        // scheduled (instance present, or a live hygiene assignment's rule
        // fires — same scheduled-day rule as the streak); a scheduled day
        // whose hygiene tasks weren't all closed breaks the run, days with
        // no hygiene task are skipped.
        if !earnedIds.contains("clean_star") {
            let hygieneDays = TaskSchedulerService
                .scheduledDays(for: child, after: nil, through: today, category: .hygiene)
            let completeDays = Set(hygieneDays.filter(\.isComplete).map(\.day))
            let run = longestRun(over: hygieneDays.map(\.day), today: today) { completeDays.contains($0) }
            if run >= 14 {
                awardBadge("clean_star", to: child, in: context)
            }
        }

        // first_reward: first redemption
        if !earnedIds.contains("first_reward"),
           !(child.redemptions ?? []).filter({ $0.status == .approved }).isEmpty {
            awardBadge("first_reward", to: child, in: context)
        }

        // all_categories: 5+ in each category
        if !earnedIds.contains("all_categories") {
            let categoryCounts = Dictionary(grouping: approvedInstances) {
                $0.assignment?.template?.category ?? .chores
            }.mapValues { $0.count }
            let allMet = TaskCategory.allCases.allSatisfy { (categoryCounts[$0] ?? 0) >= 5 }
            if allMet {
                awardBadge("all_categories", to: child, in: context)
            }
        }

        try? context.save()
    }

    private static func awardBadge(_ badgeId: String, to child: UserProfile, in context: ModelContext) {
        let achievement = Achievement(child: child, badgeId: badgeId)
        context.insert(achievement)
    }

    /// Longest run of consecutive entries in `days` (ascending) that satisfy
    /// `qualifies`. A non-qualifying day breaks the run — except today,
    /// which is still open and is simply not counted yet.
    static func longestRun(over days: [Date], today: Date, qualifies: (Date) -> Bool) -> Int {
        var best = 0
        var run = 0
        for day in days {
            if qualifies(day) {
                run += 1
                best = max(best, run)
            } else if !day.isSameDay(as: today) {
                run = 0
            }
        }
        return best
    }

    /// "早上 8 點前" in the device's local time.
    static func isBeforeEight(_ date: Date) -> Bool {
        Calendar.current.component(.hour, from: date) < 8
    }
}
