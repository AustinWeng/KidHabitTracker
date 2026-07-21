import SwiftUI
import SwiftData

/// S2.2.3 — "已封存的任務與獎勵".
///
/// Deleting a template/reward only retires it (`isActive = false`) so
/// history keeps rendering; this page lists those retired items and lets a
/// parent re-shelve them one at a time. Re-shelving bumps `updatedAt` and
/// removes the matching deletion tombstone, so the revival propagates to
/// other devices instead of losing the tombstone arbitration.
struct ArchivedItemsView: View {
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\TaskTemplate.sortOrder), SortDescriptor(\TaskTemplate.createdAt)])
    private var allTemplates: [TaskTemplate]
    @Query(sort: [SortDescriptor(\Reward.sortOrder), SortDescriptor(\Reward.cost)])
    private var allRewards: [Reward]
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    @State private var saveError: String?

    private var archivedTemplates: [TaskTemplate] {
        allTemplates.filter { !$0.isActive }
    }

    private var archivedRewards: [Reward] {
        allRewards.filter { !$0.isActive }
    }

    var body: some View {
        List {
            if archivedTemplates.isEmpty && archivedRewards.isEmpty {
                emptyState
            } else {
                if !archivedTemplates.isEmpty {
                    templateSection
                }
                if !archivedRewards.isEmpty {
                    rewardSection
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("已封存的任務與獎勵")
        .navigationBarTitleDisplayMode(.inline)
        .alert("儲存失敗", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("確定", role: .cancel) { saveError = nil }
        } message: {
            Text("儲存資料時發生錯誤，請重試。")
        }
    }

    private var emptyState: some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: "archivebox")
                    .font(.system(size: 40))
                    .foregroundStyle(.tertiary)
                Text("目前沒有封存的項目")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text("刪除的任務範本與獎勵會保留在這裡，隨時可以重新上架。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .listRowBackground(Color.clear)
        }
    }

    private var templateSection: some View {
        Section {
            ForEach(archivedTemplates, id: \.id) { template in
                HStack(spacing: 12) {
                    Image(systemName: template.iconName)
                        .foregroundStyle(Color.forCategory(template.category))
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(template.title)
                            .font(.body)
                        Text("\(template.category.displayName) · \(template.pointValue) 星")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("重新上架") {
                        restore(template: template)
                    }
                    .font(.subheadline)
                    .buttonStyle(.bordered)
                    .tint(Color.appPrimary)
                }
            }
        } header: {
            Text("任務範本")
        } footer: {
            Text("重新上架後範本會回到「新增任務」的範本清單；先前的指派需要重新建立。")
                .font(.caption)
        }
    }

    private var rewardSection: some View {
        Section {
            ForEach(archivedRewards, id: \.id) { reward in
                HStack(spacing: 12) {
                    Image(systemName: reward.iconName)
                        .foregroundStyle(Color.appPrimary)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(reward.title)
                            .font(.body)
                        Text("\(reward.tier.displayName) · \(reward.cost) 星")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("重新上架") {
                        restore(reward: reward)
                    }
                    .font(.subheadline)
                    .buttonStyle(.bordered)
                    .tint(Color.appPrimary)
                }
            }
        } header: {
            Text("獎勵")
        } footer: {
            Text("重新上架後獎勵會立即回到小孩的獎勵商店。")
                .font(.caption)
        }
    }

    // MARK: - Actions

    private func restore(template: TaskTemplate) {
        template.isActive = true
        template.updatedAt = Date()
        // Drop the deletion tombstone so the next merge doesn't re-retire it.
        families.first?.removeTombstone(id: template.id, kind: .template)
        persistAndSync()
    }

    private func restore(reward: Reward) {
        reward.isActive = true
        reward.updatedAt = Date()
        families.first?.removeTombstone(id: reward.id, kind: .reward)
        persistAndSync()
    }

    private func persistAndSync() {
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
            return
        }
        if let family = families.first {
            CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
        }
    }
}
