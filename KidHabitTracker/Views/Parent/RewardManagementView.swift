import SwiftUI
import SwiftData

struct RewardManagementView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Reward.cost) private var rewards: [Reward]
    @Query(sort: \RewardRedemption.requestedAt) private var allRedemptions: [RewardRedemption]

    private var pendingRedemptions: [RewardRedemption] {
        allRedemptions.filter { $0.status == .requested }
    }

    @State private var showCreateSheet = false

    var body: some View {
        NavigationStack {
            List {
                // Pending redemption requests
                if !pendingRedemptions.isEmpty {
                    Section("��處理兌換請求") {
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
        }
    }

    private func handleRedemption(_ redemption: RewardRedemption, approved: Bool) {
        if approved {
            redemption.status = .approved
        } else {
            redemption.status = .denied
            // Refund stars
            if let child = redemption.redeemedBy {
                child.currentStars += redemption.pointsSpent
            }
        }
        redemption.resolvedAt = Date()
        try? modelContext.save()
    }

    private func deleteRewards(at offsets: IndexSet) {
        let active = rewards.filter { $0.isActive }
        for index in offsets {
            active[index].isActive = false
        }
        try? modelContext.save()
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

    private let iconOptions = [
        "tv.fill", "fork.knife", "moon.stars.fill", "book.closed.fill",
        "figure.hiking", "teddybear.fill", "ferriswheel.fill",
        "gamecontroller.fill", "star.fill", "gift.fill", "cart.fill",
        "cup.and.saucer.fill", "birthday.cake.fill", "popcorn.fill"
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

                    Stepper("花費：\(cost) 星", value: $cost, in: 5...500, step: 5)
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
            .navigationTitle("新增獎���")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("���消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("建立") { createReward() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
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
        try? modelContext.save()
        dismiss()
    }
}
