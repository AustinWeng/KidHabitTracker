import SwiftUI
import SwiftData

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
        Calendar.current.date(
            byAdding: .day,
            value: -7,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
    }

    private var approvedTasks: [TaskInstance] {
        allTaskInstances.filter { instance in
            instance.status == .approved &&
            (instance.reviewedAt ?? Date.distantPast) >= weekStart &&
            matchesChildFilter(instance.assignment?.assignedTo)
        }
    }

    private var redemptions: [RewardRedemption] {
        allRedemptions.filter { redemption in
            redemption.status == .approved &&
            redemption.requestedAt >= weekStart &&
            matchesChildFilter(redemption.redeemedBy)
        }
    }

    private func matchesChildFilter(_ profile: UserProfile?) -> Bool {
        guard let childFilter else { return true }
        return profile?.id == childFilter.id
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
                .foregroundStyle(Color.forCategory(task.taskCategory))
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
