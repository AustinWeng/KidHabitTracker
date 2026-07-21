import SwiftUI
import SwiftData

struct DashboardView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Query private var allProfiles: [UserProfile]
    @Query private var allTaskInstances: [TaskInstance]
    @Query(sort: \RewardRedemption.requestedAt, order: .reverse)
    private var allRedemptions: [RewardRedemption]

    #if DEBUG
    /// Drives the S4 smoke-test deep link ("-screenshotTab=growth").
    @State private var screenshotPushGrowth = false
    #endif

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

    /// S2.2.1: true when the ModelContainer factory recorded a CloudKit init
    /// failure and silently fell back to a local-only store — the one state
    /// where the user thinks they're synced but aren't. Deliberate local
    /// mode (simulator default, user-disabled toggle) writes no error key
    /// and shows no banner.
    private var cloudKitFellBack: Bool {
        UserDefaults.standard.string(forKey: KidHabitTrackerApp.cloudKitInitErrorKey) != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // CloudKit silently degraded to local-only — persistent
                    // until the underlying init failure is resolved.
                    if cloudKitFellBack {
                        cloudKitFallbackBanner
                    }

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

                    // Growth tracking (S3.4.1)
                    growthCard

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
            #if DEBUG
            // S4 smoke-test hook (an extension of -screenshotMode):
            // launching with "-screenshotTab=growth" lands directly on
            // GrowthTrackingView, because `simctl` can screenshot but not
            // tap. DEBUG-only launch argument — zero release impact.
            .navigationDestination(isPresented: $screenshotPushGrowth) {
                GrowthTrackingView()
            }
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   ProcessInfo.processInfo.arguments.contains("-screenshotTab=growth") {
                    screenshotPushGrowth = true
                }
            }
            #endif
        }
    }

    private var cloudKitFallbackBanner: some View {
        Button {
            // Settings tab hosts the iCloud diagnostics block.
            appState.selectedParentTab = 4
        } label: {
            bannerContent(
                icon: "icloud.slash.fill",
                title: "iCloud 同步未啟用",
                subtitle: "資料目前僅存在本機——點我看原因",
                tint: Color.appDanger
            )
        }
        .buttonStyle(.plain)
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

    /// S3.4.1: per-child latest measurement + height percentile chip; each
    /// row links into GrowthTrackingView pre-selected on that child.
    /// Doodle-styled (方案 A) so the entry card matches the growth page.
    private var growthCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                StarShape()
                    .fill(theme.gold)
                    .overlay(
                        StarShape().stroke(theme.ink, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                    )
                    .frame(width: 26, height: 26)
                    .rotationEffect(.degrees(-8))
                Text("成長紀錄")
                    .font(.doodleTitle(18))
                    .foregroundStyle(theme.ink)
                Spacer()
            }
            VStack(spacing: 10) {
                ForEach(children, id: \.id) { child in
                    NavigationLink {
                        GrowthTrackingView(initialChild: child)
                    } label: {
                        GrowthDashboardRow(child: child)
                    }
                    .buttonStyle(.plain)
                    if child.id != children.last?.id {
                        growthRowDivider
                    }
                }
            }
        }
        .padding()
        .doodleCardStyle(background: theme.cream)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    private var growthRowDivider: some View {
        GrowthDashDividerLine()
            .stroke(theme.ink.opacity(0.22), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
            .frame(height: 1.5)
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

/// Straight horizontal line — stroked with a dash pattern it becomes the
/// hand-drawn divider inside the doodle growth card.
private struct GrowthDashDividerLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.width, y: rect.midY))
        return p
    }
}

/// One child's line inside the dashboard growth card: latest height/weight,
/// measurement date, and a WHO height-percentile chip (needs gender+birth).
private struct GrowthDashboardRow: View {
    let child: UserProfile

    private var latestRecord: GrowthRecord? {
        child.sortedGrowthRecords.last
    }

    private var latestHeight: GrowthRecord? {
        child.sortedGrowthRecords.last(where: { $0.heightCm != nil })
    }

    private var latestWeight: GrowthRecord? {
        child.sortedGrowthRecords.last(where: { $0.weightKg != nil })
    }

    private var heightPercentile: Double? {
        guard let gender = child.genderEnum,
              let birthDate = child.birthDate,
              let record = latestHeight,
              let height = record.heightCm,
              let ageDays = record.ageDays(birthDate: birthDate)
        else { return nil }
        return GrowthStandardsService.percentile(
            kind: .height, value: height, ageDays: ageDays, gender: gender
        )
    }

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(
                name: child.name, iconName: child.avatarName,
                size: 32, showLabel: false, imageData: child.avatarImageData
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(child.name)
                    .font(.doodleHandwrite(16))
                    .foregroundStyle(theme.ink)
                subtitle
            }
            Spacer()
            if let p = heightPercentile {
                DoodleStickerChip(
                    text: "身高 \(GrowthMath.percentileLabel(p))",
                    tilt: -1.2,
                    font: .doodleHandwrite(13)
                )
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(theme.inkSoft.opacity(0.7))
        }
    }

    @ViewBuilder
    private var subtitle: some View {
        if latestRecord == nil {
            Text("尚未有紀錄")
                .font(.doodleBody(13))
                .foregroundStyle(theme.inkSoft)
        } else {
            Text(measurementSummary)
                .font(.doodleBody(13))
                .foregroundStyle(theme.inkSoft)
        }
    }

    private var measurementSummary: String {
        var parts: [String] = []
        if let h = latestHeight?.heightCm { parts.append(String(format: "%.1f cm", h)) }
        if let w = latestWeight?.weightKg { parts.append(String(format: "%.1f kg", w)) }
        let values = parts.joined(separator: "・")
        if let date = latestRecord?.date {
            return "\(values)（\(date.formatted(date: .abbreviated, time: .omitted))）"
        }
        return values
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
