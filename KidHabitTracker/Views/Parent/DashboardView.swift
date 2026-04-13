import SwiftUI
import SwiftData

struct DashboardView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    @Query private var allTaskInstances: [TaskInstance]

    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }
    }

    private var pendingApprovals: [TaskInstance] {
        allTaskInstances.filter { $0.status == .submitted }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Pending approvals banner
                    if !pendingApprovals.isEmpty {
                        pendingBanner
                    }

                    // Children progress
                    ForEach(children, id: \.id) { child in
                        childProgressCard(child)
                    }

                    // Weekly summary
                    weeklySummary
                }
                .padding()
            }
            .background(Color.appBackground)
            .navigationTitle("家長管理台")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        appState.logout()
                    } label: {
                        Image(systemName: "arrow.left.circle")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var pendingBanner: some View {
        HStack {
            Image(systemName: "bell.badge.fill")
                .font(.title3)
                .foregroundStyle(Color.appSecondary)
            VStack(alignment: .leading) {
                Text("\(pendingApprovals.count) 個任務等待審核")
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text("點擊「審核」分頁查看")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.appSecondary.opacity(0.1))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.appSecondary.opacity(0.3), lineWidth: 1)
                )
        )
    }

    private func childProgressCard(_ child: UserProfile) -> some View {
        let tasks = TaskSchedulerService.todaysTasks(for: child)
        let completed = tasks.filter { $0.status == .approved }.count
        let submitted = tasks.filter { $0.status == .submitted }.count
        let total = tasks.count
        let progress = total > 0 ? Double(completed) / Double(total) : 0

        return VStack(spacing: 12) {
            HStack {
                AvatarView(name: child.name, iconName: child.avatarName, size: 40, showLabel: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(child.name)
                        .font(.headline)
                    Text("\(child.level.displayName) · \(child.currentStars) 星")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StreakBadgeView(streak: child.streakRecord?.currentStreak ?? 0)
            }

            // Progress bar
            HStack(spacing: 8) {
                ProgressRingView(progress: progress, lineWidth: 6, size: 40)
                    .overlay {
                        Text("\(completed)/\(total)")
                            .font(.system(size: 10))
                            .fontWeight(.medium)
                    }

                VStack(alignment: .leading, spacing: 2) {
                    Text("已通過 \(completed) · 待審核 \(submitted) · 共 \(total)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 8, y: 4)
        )
    }

    private var weeklySummary: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("本週概況")
                .font(.headline)

            HStack(spacing: 16) {
                SummaryStatView(
                    label: "總完成",
                    value: "\(weeklyCompletedCount)",
                    icon: "checkmark.circle.fill",
                    color: .appSuccess
                )
                SummaryStatView(
                    label: "總兌換",
                    value: "\(weeklyRedemptionCount)",
                    icon: "gift.fill",
                    color: .appPrimary
                )
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 8, y: 4)
        )
    }

    private var weeklyCompletedCount: Int {
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        return children.flatMap { $0.assignments.flatMap { $0.instances } }
            .filter { $0.status == .approved && ($0.reviewedAt ?? Date.distantPast) >= weekAgo }
            .count
    }

    private var weeklyRedemptionCount: Int {
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        return children.flatMap { $0.redemptions }
            .filter { $0.status == .approved && $0.requestedAt >= weekAgo }
            .count
    }
}

struct SummaryStatView: View {
    let label: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading) {
                Text(value)
                    .font(.title3)
                    .fontWeight(.bold)
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
