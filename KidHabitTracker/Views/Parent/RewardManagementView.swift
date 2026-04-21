import SwiftUI
import SwiftData

struct RewardManagementView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Reward.cost) private var rewards: [Reward]
    @Query(sort: \RewardRedemption.requestedAt) private var allRedemptions: [RewardRedemption]

    private var pendingRedemptions: [RewardRedemption] {
        allRedemptions.filter { $0.status == .requested }
    }

    @State private var showCreateSheet = false
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            List {
                // Pending redemption requests
                if !pendingRedemptions.isEmpty {
                    Section("待處理兌換請求") {
                        ForEach(pendingRedemptions, id: \.id) { redemption in
                            RedemptionRequestRow(redemption: redemption) { approved in
                                handleRedemption(redemption, approved: approved)
                            }
                        }
                    }
                }

                // Reward catalog
                Section("獎勵目錄") {
                    ForEach(rewards.filter { $0.isActive }, id: \.id) { reward in
                        RewardCatalogRow(reward: reward)
                    }
                    .onDelete(perform: deleteRewards)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("獎勵管理")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        appState.selectedParentTab = 0
                    } label: {
                        Image(systemName: "house.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showCreateSheet = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                }
            }
            .sheet(isPresented: $showCreateSheet) {
                RewardCreationView()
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
        }
    }

    private func handleRedemption(_ redemption: RewardRedemption, approved: Bool) {
        if approved {
            redemption.status = .approved
        } else {
            redemption.status = .denied
            if let child = redemption.redeemedBy {
                child.currentStars += redemption.pointsSpent
            }
        }
        redemption.resolvedAt = Date()
        NotificationService.notifyChildRewardResult(rewardTitle: redemption.rewardTitle, approved: approved)
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
    }

    private func deleteRewards(at offsets: IndexSet) {
        let active = rewards.filter { $0.isActive }
        for index in offsets {
            active[index].isActive = false
        }
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
    }
}

struct RedemptionRequestRow: View {
    let redemption: RewardRedemption
    let onDecision: (Bool) -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: redemption.rewardIcon)
                    .foregroundStyle(Color.appPrimary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(redemption.rewardTitle)
                        .font(.body)
                        .fontWeight(.medium)
                    Text("\(redemption.childName) · \(redemption.pointsSpent) 星")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 12) {
                Button {
                    onDecision(false)
                } label: {
                    Text("拒絕")
                        .font(.subheadline)
                        .foregroundStyle(Color.appDanger)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.appDanger.opacity(0.1)))
                }
                .buttonStyle(.borderless)

                Button {
                    onDecision(true)
                } label: {
                    Text("同意")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.appSuccess))
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }
}

struct RewardCatalogRow: View {
    let reward: Reward

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: reward.iconName)
                .font(.title3)
                .foregroundStyle(Color.appPrimary)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(reward.title)
                    .font(.body)
                Text(reward.tier.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 2) {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(Color.starGold)
                Text("\(reward.cost)")
                    .font(.subheadline)
                    .fontWeight(.medium)
            }
        }
    }
}

struct RewardCreationView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var families: [Family]

    @State private var title = ""
    @State private var iconName = "gift.fill"
    @State private var cost = 20
    @State private var tier: RewardTier = .small
    @State private var saveError: String?

    private let iconOptions = [
        "tv.fill", "fork.knife", "moon.stars.fill", "book.closed.fill",
        "figure.hiking", "teddybear.fill", "ferriswheel",
        "gamecontroller.fill", "star.fill", "gift.fill", "cart.fill",
        "cup.and.saucer.fill", "birthday.cake", "popcorn.fill"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("獎勵資訊") {
                    TextField("獎勵名稱", text: $title)

                    Picker("等級", selection: $tier) {
                        ForEach(RewardTier.allCases, id: \.self) { t in
                            Text(t.displayName).tag(t)
                        }
                    }

                    HStack {
                        Text("花費")
                        Spacer()
                        TextField("星數", value: $cost, format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 80)
                        Text("星")
                            .foregroundStyle(.secondary)
                    }
                    Stepper("微調 (±1)", value: $cost, in: 1...9999, step: 1)
                }

                Section("圖示") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 12) {
                        ForEach(iconOptions, id: \.self) { icon in
                            Button {
                                iconName = icon
                            } label: {
                                Image(systemName: icon)
                                    .font(.title3)
                                    .foregroundStyle(iconName == icon ? Color.appPrimary : .gray)
                                    .frame(width: 36, height: 36)
                                    .background(
                                        Circle()
                                            .fill(iconName == icon ? Color.appPrimary.opacity(0.15) : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("新增獎勵")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("建立") { createReward() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("重試") { createReward() }
                Button("取消", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
        }
    }

    private func createReward() {
        guard let family = families.first else { return }
        let reward = Reward(
            family: family,
            title: title,
            iconName: iconName,
            cost: cost,
            tier: tier
        )
        modelContext.insert(reward)
        do {
            try modelContext.save()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
