import SwiftUI
import SwiftData

struct RedemptionHistoryView: View {
    /// When set, only this child's redemptions are listed (child-side).
    /// When nil, all redemptions across the family are listed (parent-side).
    let childFilter: UserProfile?

    @Query(sort: \RewardRedemption.requestedAt, order: .reverse)
    private var allRedemptions: [RewardRedemption]

    private var redemptions: [RewardRedemption] {
        guard let childFilter else { return allRedemptions }
        return allRedemptions.filter { $0.redeemedBy?.id == childFilter.id }
    }

    var body: some View {
        Group {
            if redemptions.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(redemptions, id: \.id) { redemption in
                        RedemptionHistoryRow(
                            redemption: redemption,
                            showChildName: childFilter == nil
                        )
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .background(Color.appBackground)
        .navigationTitle("兌換紀錄")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "gift")
                .font(.system(size: 48))
                .foregroundStyle(Color.appPrimary.opacity(0.4))
            Text("還沒有兌換紀錄")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("兌換獎勵後會出現在這裡")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.appBackground)
    }
}

struct RedemptionHistoryRow: View {
    let redemption: RewardRedemption
    var showChildName: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: redemption.rewardIcon)
                .font(.title3)
                .foregroundStyle(iconTint)
                .frame(width: 36, height: 36)
                .background(
                    Circle().fill(iconTint.opacity(0.12))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(redemption.rewardTitle)
                    .font(.body)
                    .fontWeight(.medium)
                HStack(spacing: 6) {
                    if showChildName {
                        Text(redemption.childName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Text(dateLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 2) {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.starGold)
                    Text("\(redemption.pointsSpent)")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                }
                statusPill
            }
        }
        .padding(.vertical, 4)
    }

    private var statusPill: some View {
        Text(statusLabel)
            .font(.caption2)
            .fontWeight(.medium)
            .foregroundStyle(iconTint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(iconTint.opacity(0.15))
            )
    }

    private var statusLabel: String {
        switch redemption.status {
        case .requested: return "待處理"
        case .approved: return "已兌換"
        case .denied: return "已拒絕"
        }
    }

    private var iconTint: Color {
        switch redemption.status {
        case .requested: return Color.appSecondary
        case .approved: return Color.appSuccess
        case .denied: return Color.appDanger
        }
    }

    private var dateLabel: String {
        let date = redemption.resolvedAt ?? redemption.requestedAt
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d HH:mm"
        return formatter.string(from: date)
    }
}
