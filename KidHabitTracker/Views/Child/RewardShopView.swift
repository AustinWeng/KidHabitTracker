import SwiftUI
import SwiftData

struct RewardShopView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Reward.cost) private var rewards: [Reward]
    @State private var showRedeemConfirm = false
    @State private var selectedReward: Reward?

    private var child: UserProfile? { appState.currentProfile }
    private var balance: Int { child?.currentStars ?? 0 }

    private var activeRewards: [Reward] {
        rewards.filter { $0.isActive }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Balance header
                    balanceHeader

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
                                selectedReward = reward
                                showRedeemConfirm = true
                            }
                        }
                    }
                }
                .padding()
            }
            .background(Color.appBackground)
            .navigationTitle("獎勵商店")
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

    private var balanceHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("我的星星")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                StarCountView(count: balance, fontSize: .title)
            }
            Spacer()
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 8, y: 4)
        )
    }

    private func redeemSelected() {
        guard let reward = selectedReward, let child else { return }
        if let _ = PointsService.redeemReward(reward, for: child, in: modelContext) {
            try? modelContext.save()
            let impact = UINotificationFeedbackGenerator()
            impact.notificationOccurred(.success)
        }
        selectedReward = nil
    }
}

struct RewardCardView: View {
    let reward: Reward
    let canAfford: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 12) {
                Image(systemName: reward.iconName)
                    .font(.system(size: 32))
                    .foregroundStyle(canAfford ? Color.appPrimary : .gray)

                Text(reward.title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                HStack(spacing: 2) {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(Color.starGold)
                    Text("\(reward.cost)")
                        .font(.subheadline)
                        .fontWeight(.bold)
                }
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(.systemBackground))
                    .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(canAfford ? Color.starGold : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
        .disabled(!canAfford)
        .opacity(canAfford ? 1.0 : 0.6)
    }
}
