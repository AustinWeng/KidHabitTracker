import SwiftUI

struct MyProfileView: View {
    @Environment(AppState.self) private var appState

    private var child: UserProfile? { appState.currentProfile }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Avatar and level
                    profileHeader

                    // Level progress
                    levelSection

                    // Stats
                    statsSection

                    // Badges
                    badgesSection
                }
                .padding()
            }
            .background(Color.appBackground)
            .navigationTitle("我的")
        }
    }

    private var profileHeader: some View {
        VStack(spacing: 12) {
            AvatarView(
                name: child?.name ?? "",
                iconName: child?.avatarName ?? "person.circle",
                size: 80
            )
            Text(child?.level.displayName ?? "")
                .font(.headline)
                .foregroundStyle(Color.appPrimary)
        }
    }

    private var levelSection: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: child?.level.iconName ?? "leaf")
                    .foregroundStyle(Color.appSuccess)
                Text(child?.level.displayName ?? "")
                    .font(.subheadline)
                    .fontWeight(.medium)
                Spacer()
                Text("累計 \(child?.totalStarsEarned ?? 0) 星")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.appPrimary.opacity(0.2))
                        .frame(height: 12)

                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.appPrimary)
                        .frame(width: geo.size.width * (child?.levelProgress ?? 0), height: 12)
                        .animation(.easeInOut, value: child?.levelProgress)
                }
            }
            .frame(height: 12)

            // Next level info
            if let child {
                let allLevels = LevelInfo.allCases
                if let currentIdx = allLevels.firstIndex(of: child.level),
                   currentIdx + 1 < allLevels.count {
                    let next = allLevels[currentIdx + 1]
                    Text("還差 \(next.requiredStars - child.totalStarsEarned) 星升級為「\(next.displayName)」")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

    private var statsSection: some View {
        HStack(spacing: 16) {
            StatCard(
                title: "目前星星",
                value: "\(child?.currentStars ?? 0)",
                icon: "star.fill",
                color: .starGold
            )
            StatCard(
                title: "連續天數",
                value: "\(child?.streakRecord?.currentStreak ?? 0)",
                icon: "flame.fill",
                color: .appSecondary
            )
            StatCard(
                title: "最長紀錄",
                value: "\(child?.streakRecord?.longestStreak ?? 0)",
                icon: "trophy.fill",
                color: .appPrimary
            )
        }
    }

    private var badgesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("成就徽章")
                .font(.headline)

            let earnedIds = Set(child?.achievements.map { $0.badgeId } ?? [])

            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 16) {
                ForEach(BadgeDefinition.all, id: \.id) { badge in
                    let earned = earnedIds.contains(badge.id)
                    VStack(spacing: 4) {
                        Image(systemName: badge.iconName)
                            .font(.title2)
                            .foregroundStyle(earned ? Color.appPrimary : .gray.opacity(0.3))
                        Text(badge.name)
                            .font(.caption2)
                            .foregroundStyle(earned ? .primary : .tertiary)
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
}

struct StatCard: View {
    let title: String
    let value: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
            Text(value)
                .font(.title2)
                .fontWeight(.bold)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.04), radius: 4, y: 2)
        )
    }
}
