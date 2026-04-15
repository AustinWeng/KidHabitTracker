import SwiftUI
import SwiftData

struct DashboardView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    @Query private var allTaskInstances: [TaskInstance]
    @Query(sort: \RewardRedemption.requestedAt, order: .reverse)
    private var allRedemptions: [RewardRedemption]

    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }
    }

    private var pendingApprovals: [TaskInstance] {
        allTaskInstances.filter { $0.status == .submitted }
    }

    private var pendingRedemptions: [RewardRedemption] {
        allRedemptions.filter { $0.status == .requested }
    }

    private var recentRedemptions: [RewardRedemption] {
        Array(allRedemptions.prefix(10))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Pending approvals banner
                    if !pendingApprovals.isEmpty {
                        pendingBanner
                    }

                    // Pending redemption banner
                    if !pendingRedemptions.isEmpty {
                        pendingRedemptionBanner
                    }

                    // Children progress
                    ForEach(children, id: \.id) { child in
                        childProgressCard(child)
                    }

                    // Weekly summary
                    weeklySummaryCard

                    // Monthly history (with year+month picker)
                    monthlyHistoryCard

                    // Redemption history
                    redemptionHistorySection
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
        Button {
            appState.selectedParentTab = 1
        } label: {
            bannerContent(
                icon: "bell.badge.fill",
                title: "\(pendingApprovals.count) 個任務等待審核",
                subtitle: "點擊前往審核頁面",
                tint: Color.appSecondary
            )
        }
        .buttonStyle(.plain)
    }

    private var pendingRedemptionBanner: some View {
        Button {
            // Rewards tab is index 3 (Dashboard, Approval, Tasks, Rewards, Settings)
            appState.selectedParentTab = 3
        } label: {
            bannerContent(
                icon: "gift.fill",
                title: "\(pendingRedemptions.count) 個獎勵兌換待處理",
                subtitle: "點擊前往獎勵管理",
                tint: Color.appPrimary
            )
        }
        .buttonStyle(.plain)
    }

    private func bannerContent(icon: String, title: String, subtitle: String, tint: Color) -> some View {
        HStack {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
            VStack(alignment: .leading) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(tint)
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(tint.opacity(0.1))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(tint.opacity(0.3), lineWidth: 1)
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
                AvatarView(name: child.name, iconName: child.avatarName, size: 40, showLabel: false, imageData: child.avatarImageData)
                VStack(alignment: .leading, spacing: 2) {
                    Text(child.name)
                        .font(.headline)
                    Text("\(child.levelName) · \(child.currentStars) 星")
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

    private var monthlyHistoryCard: some View {
        NavigationLink {
            MonthlySummaryView(childFilter: nil)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "calendar")
                    .font(.title3)
                    .foregroundStyle(Color.appPrimary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.appPrimary.opacity(0.15)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("月曆紀錄")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text("挑選任一年某月，查看該月所有活動")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding()
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(.systemBackground))
                    .shadow(color: .black.opacity(0.05), radius: 8, y: 4)
            )
        }
        .buttonStyle(.plain)
    }

    private var weeklySummaryCard: some View {
        NavigationLink {
            WeeklySummaryView(childFilter: nil)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("本週概況")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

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
        .buttonStyle(.plain)
    }

    private var redemptionHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("兌換紀錄")
                    .font(.headline)
                Spacer()
                if !allRedemptions.isEmpty {
                    NavigationLink {
                        RedemptionHistoryView(childFilter: nil)
                    } label: {
                        Text("全部")
                            .font(.caption)
                            .foregroundStyle(Color.appPrimary)
                    }
                }
            }

            if recentRedemptions.isEmpty {
                Text("還沒有兌換紀錄")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                VStack(spacing: 10) {
                    ForEach(recentRedemptions, id: \.id) { redemption in
                        RedemptionHistoryRow(redemption: redemption, showChildName: true)
                        if redemption.id != recentRedemptions.last?.id {
                            Divider()
                        }
                    }
                }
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
        return children.flatMap { ($0.assignments ?? []).flatMap { $0.instances ?? [] } }
            .filter { $0.status == .approved && ($0.reviewedAt ?? Date.distantPast) >= weekAgo }
            .count
    }

    private var weeklyRedemptionCount: Int {
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        return children.flatMap { $0.redemptions ?? [] }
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
