import SwiftUI
import SwiftData

struct RewardShopView: View {
    @Environment(AppState.self) private var appState
    /// Subscribes this view to palette switches so the Color.app*/doodle*
    /// snapshot aliases below re-resolve (see the note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\Reward.sortOrder), SortDescriptor(\Reward.cost)])
    private var rewards: [Reward]
    @Query(sort: \TaskInstance.reviewedAt, order: .reverse)
    private var allTaskInstances: [TaskInstance]
    @Query(sort: \RewardRedemption.requestedAt, order: .reverse)
    private var allRedemptions: [RewardRedemption]
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    @State private var showRedeemConfirm = false
    @State private var selectedReward: Reward?
    @State private var saveError: String?
    /// S2.2.4: reward tapped without enough stars — drives the doodle
    /// "not yet!" toast. Auto-clears after a short beat.
    @State private var insufficientReward: Reward?
    /// Monotonic token so a rapid second tap extends the toast instead of
    /// the first tap's timer hiding the second toast early.
    @State private var insufficientToastToken = 0

    private var child: UserProfile? {
        guard let id = appState.currentProfile?.id else { return nil }
        return allProfiles.first { $0.id == id }
    }
    private var balance: Int { child?.currentStars ?? 0 }

    private var activeRewards: [Reward] {
        rewards.filter { $0.isActive }
    }

    /// This child's approved tasks reviewed within the past 7 days.
    /// Used to show "本週獲得的星星" so the kid can see what earned them
    /// each star.
    private var weeklyEarnedTasks: [TaskInstance] {
        guard let child else { return [] }
        let weekStart = Calendar.current.date(
            byAdding: .day,
            value: -7,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        return allTaskInstances.filter { instance in
            instance.status == .approved
                && instance.pointsAwarded > 0
                && instance.assignment?.assignedTo?.id == child.id
                && (instance.reviewedAt ?? Date.distantPast) >= weekStart
        }
    }

    private var weeklyEarnedTotal: Int {
        weeklyEarnedTasks.reduce(0) { $0 + $1.pointsAwarded }
    }

    /// This child's approved redemptions in the past 7 days (by request date,
    /// since that's when the star cost was deducted).
    private var weeklyRedemptions: [RewardRedemption] {
        guard let child else { return [] }
        let weekStart = Calendar.current.date(
            byAdding: .day,
            value: -7,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        return allRedemptions.filter { redemption in
            redemption.status == .approved
                && redemption.redeemedBy?.id == child.id
                && redemption.requestedAt >= weekStart
        }
    }

    private var weeklySpentTotal: Int {
        weeklyRedemptions.reduce(0) { $0 + $1.pointsSpent }
    }

    /// Bonus-award entries from the child's actual history within the past 7 days.
    /// Reads from `streak.bonusHistory` (written by PointsService.checkDailyBonus),
    /// so the value always matches what was actually credited to `currentStars`.
    private var weeklyBonusRecords: [(date: Date, amount: Int)] {
        guard let child, let streak = child.streakRecord else { return [] }
        let weekStart = Calendar.current.date(
            byAdding: .day, value: -7,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        return streak.parsedBonusHistory.filter { $0.date >= weekStart }
    }

    private var weeklyBonusDayCount: Int { weeklyBonusRecords.count }
    private var weeklyBonusTotal: Int { weeklyBonusRecords.reduce(0) { $0 + $1.amount } }

    var body: some View {
        NavigationStack {
            ZStack {
                DoodleAtmosphere()
                ScrollView {
                VStack(spacing: 20) {
                    // Balance header
                    balanceHeader

                    // Weekly earned tasks
                    if !weeklyEarnedTasks.isEmpty {
                        weeklyEarnedSection
                    }

                    // Weekly redeemed rewards
                    if !weeklyRedemptions.isEmpty {
                        weeklyRedeemedSection
                    }

                    // Rewards grid
                    LazyVGrid(columns: [
                        GridItem(.flexible()),
                        GridItem(.flexible())
                    ], spacing: 16) {
                        ForEach(activeRewards, id: \.id) { reward in
                            RewardCardView(
                                reward: reward,
                                canAfford: balance >= reward.cost
                            ) {
                                handleRewardTap(reward)
                            }
                        }
                    }
                }
                .padding()
                }

                // S2.2.4: doodle toast for "not enough stars yet".
                if let reward = insufficientReward {
                    insufficientStarsToast(for: reward)
                }
            }
            .navigationTitle("獎勵商店")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        appState.logout()
                    } label: {
                        Image(systemName: "house.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        RedemptionHistoryView(childFilter: child)
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(Color.appPrimary)
                    }
                }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("重試") {
                    do { try modelContext.save() } catch { saveError = error.localizedDescription }
                }
                Button("取消", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
            .task {
                // Proactively award the daily-completion bonus if all tasks
                // are done today and the bonus hasn't been issued yet.
                // checkDailyBonus is idempotent (deduplicates on lastDailyBonusDate),
                // so calling it here is always safe.
                if let c = child, let fam = families.first {
                    let bonus = PointsService.checkDailyBonus(for: c, family: fam)
                    if bonus > 0 { try? modelContext.save() }
                }
            }
            .alert("確定要兌換嗎？", isPresented: $showRedeemConfirm) {
                Button("兌換") { redeemSelected() }
                Button("取消", role: .cancel) { }
            } message: {
                if let reward = selectedReward {
                    Text("使用 \(reward.cost) 顆星星兌換「\(reward.title)」")
                }
            }
        }
    }

    private var weeklyEarnedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "star.circle.fill")
                    .foregroundStyle(Color.starGold)
                Text("本週獲得的星星")
                    .font(.headline)
                Spacer()
                HStack(spacing: 2) {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(Color.starGold)
                    Text("+\(weeklyEarnedTotal + weeklyBonusTotal)")
                        .font(.subheadline)
                        .fontWeight(.bold)
                        .foregroundStyle(Color.appSuccess)
                }
            }

            VStack(spacing: 10) {
                ForEach(weeklyEarnedTasks, id: \.id) { task in
                    HStack(spacing: 12) {
                        Image(systemName: task.taskIcon)
                            .font(.title3)
                            .foregroundStyle(Color.forCategoryText(task.taskCategory))
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(Color.forCategory(task.taskCategory).opacity(0.15))
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.taskTitle)
                                .font(.subheadline)
                                .fontWeight(.medium)
                            if let reviewedAt = task.reviewedAt {
                                Text(reviewedAt.relativeString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.starGold)
                            Text("+\(task.pointsAwarded)")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.appSuccess)
                        }
                    }
                    if task.id != weeklyEarnedTasks.last?.id || weeklyBonusTotal > 0 {
                        Divider()
                    }
                }

                // Daily completion bonus row(s)
                if weeklyBonusTotal > 0 {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title3)
                            .foregroundStyle(Color.appPrimary)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(Color.appPrimary.opacity(0.15))
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("每日完成獎勵")
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text("完成全部任務 ×\(weeklyBonusDayCount) 天")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.starGold)
                            Text("+\(weeklyBonusTotal)")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.appSuccess)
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

    private var weeklyRedeemedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "gift.fill")
                    .foregroundStyle(Color.appPrimary)
                Text("本週已兌換的獎勵")
                    .font(.headline)
                Spacer()
                HStack(spacing: 2) {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(Color.starGold)
                    Text("-\(weeklySpentTotal)")
                        .font(.subheadline)
                        .fontWeight(.bold)
                        .foregroundStyle(Color.appPrimary)
                }
            }

            VStack(spacing: 10) {
                ForEach(weeklyRedemptions, id: \.id) { redemption in
                    HStack(spacing: 12) {
                        Image(systemName: redemption.rewardIcon)
                            .font(.title3)
                            .foregroundStyle(Color.appPrimary)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(Color.appPrimary.opacity(0.12))
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(redemption.rewardTitle)
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text(redemption.requestedAt.relativeString)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.starGold)
                            Text("-\(redemption.pointsSpent)")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.appPrimary)
                        }
                    }
                    if redemption.id != weeklyRedemptions.last?.id {
                        Divider()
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

    private var balanceHeader: some View {
        DoodleCard(tilt: -1.5) {
            HStack(spacing: 14) {
                MascotView(mood: .happy, size: 60, accent: Color.doodleCreamDeep)
                    .rotationEffect(.degrees(3))
                VStack(alignment: .leading, spacing: 4) {
                    Text("我的星星")
                        .font(.doodleBody(14))
                        .foregroundStyle(Color.doodleInkSoft)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.doodleDisplay(28))
                            .foregroundStyle(Color.starGold)
                        Text("\(balance)")
                            .font(.doodleDisplay(34))
                            .foregroundStyle(Color.doodleInk)
                    }
                }
                Spacer()
            }
            .padding(18)
        }
    }

    /// S2.2.4: tapping an unaffordable reward gives kid-friendly feedback
    /// (doodle toast + error haptic) instead of a dead, untappable card.
    private func handleRewardTap(_ reward: Reward) {
        if balance >= reward.cost {
            selectedReward = reward
            showRedeemConfirm = true
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            insufficientToastToken += 1
            let token = insufficientToastToken
            withAnimation(.spring(duration: 0.3)) {
                insufficientReward = reward
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                // Only the latest tap's timer may dismiss the toast.
                guard insufficientToastToken == token else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    insufficientReward = nil
                }
            }
        }
    }

    /// Doodle-style bottom toast: mascot + "再存 N 顆" encouragement.
    private func insufficientStarsToast(for reward: Reward) -> some View {
        VStack {
            Spacer()
            DoodleCard(tilt: -1) {
                HStack(spacing: 12) {
                    MascotView(mood: .happy, size: 46, accent: Color.doodleCreamDeep)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("星星還不夠喔！")
                            .font(.doodleHandwrite(17))
                            .foregroundStyle(Color.doodleInk)
                        Text("再存 \(reward.cost - balance) 顆就可以換「\(reward.title)」了！")
                            .font(.doodleBody(13))
                            .foregroundStyle(Color.doodleInkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.2)) { insufficientReward = nil }
        }
        .allowsHitTesting(true)
    }

    private func redeemSelected() {
        guard let reward = selectedReward, let child else { return }
        if let _ = PointsService.redeemReward(reward, for: child, in: modelContext) {
            do {
                try modelContext.save()
                let impact = UINotificationFeedbackGenerator()
                impact.notificationOccurred(.success)
                if let fam = families.first {
                    CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
                }
            } catch {
                saveError = error.localizedDescription
            }
        }
        selectedReward = nil
    }
}

struct RewardCardView: View {
    let reward: Reward
    let canAfford: Bool
    let onTap: () -> Void
    @Environment(\.doodleTheme) private var theme

    private var accent: Color {
        canAfford ? theme.pink : theme.creamDeep
    }

    var body: some View {
        Button(action: onTap) {
            DoodleCard(background: accent, tilt: canAfford ? -1.5 : 1.5) {
                VStack(spacing: 10) {
                    Image(systemName: reward.iconName)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(theme.ink)
                        .padding(10)
                        .background(Circle().fill(theme.paper))
                        .overlay(Circle().stroke(theme.ink, lineWidth: 2.5))

                    Text(reward.title)
                        .font(.doodleHandwrite(16))
                        .foregroundStyle(theme.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(theme.starIcon)
                        Text("\(reward.cost)")
                            .font(.doodleHandwrite(16))
                            .foregroundStyle(theme.ink)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(theme.paper))
                    .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
                }
                .frame(maxWidth: .infinity)
                .padding(14)
            }
        }
        .buttonStyle(.plain)
        // S2.2.4: unaffordable cards stay TAPPABLE — the tap explains what's
        // missing (toast + haptic) instead of silently ignoring the kid.
        .opacity(canAfford ? 1.0 : 0.55)
    }
}
