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
        // 1.17.5 D：合併後脫離家庭的範本不列（`.live`）。
        allTemplates.live.filter { !$0.isActive }
    }

    /// 1.17：和獎勵目錄、小孩的獎勵商店同一個順序（`sortedInCatalogOrder`）。
    private var archivedRewards: [Reward] {
        allRewards.live.sortedInCatalogOrder().filter { !$0.isActive }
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
        .scrollContentBackground(.hidden)
        .background { DoodlePaperBackground() }
        .navigationTitle("已封存的任務與獎勵")
        .navigationBarTitleDisplayMode(.inline)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("已封存的任務與獎勵")
                    .parentFont(.doodleTitle(18))
                    .parentInk()
                    .lineLimit(1)
            }
        }
        .parentTint()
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
                DoodleIconBadge(
                    systemName: "archivebox",
                    tint: theme.inkSoft,
                    fill: theme.cream,
                    size: 64
                )
                Text("目前沒有封存的項目")
                    .parentFont(.doodleHandwrite(18))
                    .parentInk()
                Text("刪除的任務範本與獎勵會保留在這裡，隨時可以重新上架。")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                    .multilineTextAlignment(.center)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
            .doodleCardStyle(background: theme.paper)
            .doodleListRow(vertical: 12)
        }
    }

    private var templateSection: some View {
        Section {
            ForEach(Array(archivedTemplates.enumerated()), id: \.element.id) { index, template in
                DoodleSettingsRow(
                    icon: template.iconName,
                    iconFill: Color.forCategory(template.category).opacity(0.6),
                    title: template.title,
                    subtitle: String(localized: "\(template.category.displayName) · \(template.pointValue) 星")
                ) {
                    DoodleToolbarTextButton(text: String(localized: "重新上架"), fill: theme.green) {
                        restore(template: template)
                    }
                }
                .archivedNoteCard(index: index, theme: theme)
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "任務範本"))
        } footer: {
            DoodleSectionFooter(text: String(localized: "重新上架後範本會回到「新增任務」的範本清單；先前的指派需要重新建立。"))
        }
    }

    private var rewardSection: some View {
        Section {
            ForEach(Array(archivedRewards.enumerated()), id: \.element.id) { index, reward in
                DoodleSettingsRow(
                    icon: reward.iconName,
                    iconFill: theme.primary.opacity(0.45),
                    title: reward.title,
                    subtitle: String(localized: "\(reward.tier.displayName) · \(reward.cost) 星")
                ) {
                    DoodleToolbarTextButton(text: String(localized: "重新上架"), fill: theme.green) {
                        restore(reward: reward)
                    }
                }
                .archivedNoteCard(index: index, theme: theme)
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "獎勵"))
        } footer: {
            DoodleSectionFooter(text: String(localized: "重新上架後獎勵會立即回到小孩的獎勵商店。"))
        }
    }

    // MARK: - Actions

    private func restore(template: TaskTemplate) {
        // 1.17.5 D：只還原還在家庭裡的列（脫離家庭的是合併輸家，等第二階段收）。
        guard template.family != nil else { return }
        template.isActive = true
        template.updatedAt = Date()
        // Drop the deletion tombstone so the next merge doesn't re-retire it.
        families.primary?.removeTombstone(id: template.id, kind: .template)
        persistAndSync()
    }

    private func restore(reward: Reward) {
        guard reward.family != nil else { return }
        reward.isActive = true
        reward.updatedAt = Date()
        families.primary?.removeTombstone(id: reward.id, kind: .reward)
        persistAndSync()
    }

    private func persistAndSync() {
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
            return
        }
        if let family = families.primary {
            CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
        }
    }
}

// MARK: - Alternating sticky-note card treatment

extension View {
    /// Archived rows read as sticky notes pulled off the board: alternating
    /// paper/cream fills with a tiny alternating tilt.
    fileprivate func archivedNoteCard(index: Int, theme: DoodleTheme) -> some View {
        self
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(
                background: index.isMultiple(of: 2) ? theme.paper : theme.cream,
                tilt: index.isMultiple(of: 2) ? -0.4 : 0.4,
                cornerRadius: 16
            )
            .doodleListRow(vertical: 5)
    }
}
