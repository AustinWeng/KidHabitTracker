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

    /// 1.17 第 5 批：B／C 的清單與空狀態（同週／月總覽）；經典簡約兩條路維持系統清單。
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if parentStyle != .classic && !visualStyle.isLegacyLook {
            styledBody
        } else {
            legacyBody
        }
    }

    private var styledBody: some View {
        Group {
            if redemptions.isEmpty {
                VStack(spacing: 14) {
                    DoodleIconBadge(systemName: "gift", size: 72)
                    Text("還沒有兌換紀錄")
                        .font(.styleTitle(visualStyle == .candy ? 18 : 17))
                        .foregroundStyle(tokens.ink)
                    Text("兌換獎勵後會出現在這裡")
                        .font(.styleBody(visualStyle == .candy ? 15 : 14))
                        .foregroundStyle(tokens.inkSoft)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(redemptions, id: \.id) { redemption in
                        RedemptionHistoryRow(
                            redemption: redemption,
                            showChildName: childFilter == nil
                        )
                        .summaryCardRow()
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
        }
        .background { StyleBackdrop(band: childFilter == nil ? .parent : .hero) }
        .navigationTitle("兌換紀錄")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                SummaryNavTitle(text: String(localized: "兌換紀錄"))
            }
        }
    }

    /// 1.16 原樣。
    private var legacyBody: some View {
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

    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if parentStyle != .classic && !visualStyle.isLegacyLook {
            styledBody
        } else {
            legacyBody
        }
    }

    /// 1.17 B／C：狀態用 §1 的語意色組——待處理＝審核中（B 天空藍＋墨字、C 淡黃＋
    /// `#8A5A00`）、已兌換＝通過色組、已拒絕＝危險色組；§2.5 字型、§1.5 星星。
    private var styledBody: some View {
        let candy = visualStyle == .candy
        let face = styledFace
        return HStack(spacing: 12) {
            Image(storedSymbol: redemption.rewardIcon)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(face.text)
                .frame(width: 38, height: 38)
                .background(Circle().fill(face.fill))

            VStack(alignment: .leading, spacing: 2) {
                Text(redemption.rewardTitle)
                    .font(.styleTitle(candy ? 16 : 15))
                    .foregroundStyle(tokens.ink)
                HStack(spacing: 6) {
                    if showChildName {
                        Text(redemption.childName)
                        Text(verbatim: "·")
                    }
                    Text(dateLabel)
                }
                .font(.styleCaption(candy ? 13 : 12.5))
                .foregroundStyle(tokens.inkSoft)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 3) {
                    StyleStar(size: 14)
                    Text("\(redemption.pointsSpent)")
                        .font(.styleNumber(16))
                        .foregroundStyle(tokens.ink)
                }
                Text(statusLabel)
                    .font(.styleCaption(12))
                    .foregroundStyle(face.text)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(face.fill))
            }
        }
    }

    private var styledFace: (fill: Color, text: Color) {
        switch redemption.status {
        case .requested:
            return visualStyle == .candy
                ? (tokens.reviewFill, tokens.ink)
                : (Color(hex: "FFF4D6"), tokens.reviewText)
        case .approved:
            let face = tokens.positiveFace
            return (face.fill, face.text)
        case .denied:
            let face = tokens.negativeFace
            return (face.fill, face.text)
        }
    }

    /// 1.16 原樣（系統清單列）。
    private var legacyBody: some View {
        HStack(spacing: 12) {
            Image(storedSymbol: redemption.rewardIcon)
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
        case .requested: return String(localized: "待處理")
        case .approved: return String(localized: "已兌換")
        case .denied: return String(localized: "已拒絕")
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
        // Locale-aware month/day + clock (was a fixed "M/d HH:mm" pattern):
        // zh "7/30 下午3:05", en "7/30, 3:05 PM"; follows the 12/24h setting.
        let date = redemption.resolvedAt ?? redemption.requestedAt
        return date.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
    }
}
