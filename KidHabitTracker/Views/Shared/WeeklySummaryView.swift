import SwiftUI
import SwiftData

// MARK: - Shared summary maths (1.13 #3)

/// 週／月摘要與總覽「本週概況」共用的統計口徑。
///
/// 三個畫面以前各算各的：總覽只走 child.assignments→instances（漏掉掛在
/// UserProfile.makeupInstances 的補救任務）；小孩端明細用
/// assignment?.assignedTo 篩選（補救任務的 assignment 是 nil，被排除；家長端
/// 反而全收）；時間窗也是一個用 Date()-7 天、一個用今天 00:00-7 天。現在統一：
/// - 歸屬用 `TaskInstance.owningChild`（一般任務與補救任務都認得）。
/// - 「本週」＝今天 00:00 往前 7 天起（沿用明細頁既有口徑，總覽改用同一起點）。
/// - 月份區間左閉右開（沿用月曆紀錄頁）。
enum ActivitySummary {
    /// 「本週」往回看的天數，從今天 00:00 起算（所以含今天共 8 個日曆日）。
    static let weekLookbackDays = 7

    static func weekStart(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -weekLookbackDays, to: today) ?? today
    }

    /// 含 `anchor` 的那個月：[start, end)。
    static func monthRange(containing anchor: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        let start = calendar.startOfMonth(for: anchor)
        let end = calendar.date(byAdding: .month, value: 1, to: start) ?? start
        return (start, end)
    }

    /// 已通過的任務：reviewedAt 落在 [start, end) 內（end 為 nil 時不設上限）；
    /// `child` 為 nil 時不篩小孩。
    static func approvedTasks(
        in instances: [TaskInstance],
        from start: Date,
        before end: Date? = nil,
        child: UserProfile? = nil
    ) -> [TaskInstance] {
        instances.filter { instance in
            guard instance.status == .approved,
                  let reviewedAt = instance.reviewedAt,
                  reviewedAt >= start,
                  end.map({ reviewedAt < $0 }) ?? true
            else { return false }
            return matches(instance.owningChild, filter: child)
        }
    }

    /// 已批准的兌換：requestedAt 落在 [start, end) 內。
    static func approvedRedemptions(
        in redemptions: [RewardRedemption],
        from start: Date,
        before end: Date? = nil,
        child: UserProfile? = nil
    ) -> [RewardRedemption] {
        redemptions.filter { redemption in
            guard redemption.status == .approved,
                  redemption.requestedAt >= start,
                  end.map({ redemption.requestedAt < $0 }) ?? true
            else { return false }
            return matches(redemption.redeemedBy, filter: child)
        }
    }

    private static func matches(_ profile: UserProfile?, filter: UserProfile?) -> Bool {
        guard let filter else { return true }
        return profile?.id == filter.id
    }
}

/// Lists this week's approved tasks and redeemed rewards.
/// Pass `childFilter = nil` from parent-side to see everyone; pass a specific
/// child from child-side to scope to that child only.
struct WeeklySummaryView: View {
    let childFilter: UserProfile?

    @Query(sort: \TaskInstance.reviewedAt, order: .reverse)
    private var allTaskInstances: [TaskInstance]

    @Query(sort: \RewardRedemption.requestedAt, order: .reverse)
    private var allRedemptions: [RewardRedemption]

    private var weekStart: Date {
        ActivitySummary.weekStart()
    }

    private var approvedTasks: [TaskInstance] {
        ActivitySummary.approvedTasks(in: allTaskInstances, from: weekStart, child: childFilter)
    }

    private var redemptions: [RewardRedemption] {
        ActivitySummary.approvedRedemptions(in: allRedemptions, from: weekStart, child: childFilter)
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    statBlock(
                        label: String(localized: "完成任務"),
                        value: "\(approvedTasks.count)",
                        icon: "checkmark.circle.fill",
                        color: .appSuccess
                    )
                    statBlock(
                        label: String(localized: "兌換獎勵"),
                        value: "\(redemptions.count)",
                        icon: "gift.fill",
                        color: .appPrimary
                    )
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .padding(.vertical, 4)
            }

            if !approvedTasks.isEmpty {
                Section("完成的任務") {
                    ForEach(approvedTasks, id: \.id) { task in
                        CompletedTaskRow(task: task, showChildName: childFilter == nil)
                    }
                }
            }

            if !redemptions.isEmpty {
                Section("兌換過的獎勵") {
                    ForEach(redemptions, id: \.id) { redemption in
                        RedemptionHistoryRow(
                            redemption: redemption,
                            showChildName: childFilter == nil
                        )
                    }
                }
            }

            if approvedTasks.isEmpty && redemptions.isEmpty {
                Section {
                    Text("本週還沒有活動紀錄")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .background(Color.appBackground)
        .navigationTitle("本週總覽")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func statBlock(label: String, value: String, icon: String, color: Color) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
            Text(value)
                .font(.title)
                .fontWeight(.bold)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
        )
    }
}

struct CompletedTaskRow: View {
    let task: TaskInstance
    var showChildName: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: task.taskIcon)
                .font(.title3)
                .foregroundStyle(Color.forCategoryText(task.taskCategory))
                .frame(width: 36, height: 36)
                .background(
                    Circle().fill(Color.forCategory(task.taskCategory).opacity(0.15))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(task.taskTitle)
                    .font(.body)
                    .fontWeight(.medium)
                HStack(spacing: 6) {
                    if showChildName {
                        Text(task.childName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    if let reviewedAt = task.reviewedAt {
                        Text(reviewedAt.relativeString)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            HStack(spacing: 2) {
                Image(systemName: "star.fill")
                    .font(.caption2)
                    .foregroundStyle(Color.starGold)
                Text("\(task.pointsAwarded)")
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }
        }
        .padding(.vertical, 2)
    }
}
