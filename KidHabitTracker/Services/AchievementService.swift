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

        // clean_star: 14 days of hygiene tasks
        if !earnedIds.contains("clean_star") {
            let hygieneCount = approvedInstances.filter {
                $0.assignment?.template?.category == .hygiene
            }.count
            if hygieneCount >= 14 {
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
}
