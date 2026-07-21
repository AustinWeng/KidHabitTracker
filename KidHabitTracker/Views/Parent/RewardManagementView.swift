import SwiftUI
import SwiftData

struct RewardManagementView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\Reward.sortOrder), SortDescriptor(\Reward.cost)])
    private var rewards: [Reward]
    @Query(sort: \RewardRedemption.requestedAt) private var allRedemptions: [RewardRedemption]
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    private var pendingRedemptions: [RewardRedemption] {
        allRedemptions.filter { $0.status == .requested }
    }

    @State private var showCreateSheet = false
    @State private var editingReward: Reward?
    @State private var saveError: String?
    /// Ids of rewards awaiting delete confirmation (S2.2.9: ids, not
    /// offsets — a background sync can reorder rows under the open dialog).
    @State private var pendingRewardDeletion: [UUID]?

    var body: some View {
        NavigationStack {
            List {
                // Pending redemption requests
                if !pendingRedemptions.isEmpty {
                    Section {
                        ForEach(pendingRedemptions, id: \.id) { redemption in
                            RedemptionRequestRow(redemption: redemption) { approved in
                                handleRedemption(redemption, approved: approved)
                            }
                            .padding(14)
                            .doodleCardStyle(background: theme.cream)
                            .doodleListRow()
                        }
                    } header: {
                        DoodleSectionHeader(text: "待處理兌換請求")
                    }
                }

                // Reward catalog
                Section {
                    ForEach(
                        Array(rewards.filter { $0.isActive }.enumerated()),
                        id: \.element.id
                    ) { index, reward in
                        RewardCatalogRow(reward: reward) {
                            editingReward = reward
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .doodleCardStyle(
                            background: index.isMultiple(of: 2) ? theme.paper : theme.cream,
                            cornerRadius: 16
                        )
                        .doodleListRow(vertical: 3)
                    }
                    .onDelete { offsets in
                        // Ask before removing from the catalog (B1).
                        // Offsets are resolved to ids immediately (S2.2.9).
                        let active = rewards.filter { $0.isActive }
                        pendingRewardDeletion = offsets.compactMap {
                            active.indices.contains($0) ? active[$0].id : nil
                        }
                    }
                    .onMove(perform: moveRewards)
                } header: {
                    DoodleSectionHeader(text: "獎勵目錄")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("獎勵管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.paper, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    DoodleNavCircleButton(systemName: "house.fill", accessibility: "回總覽") {
                        appState.selectedParentTab = 0
                    }
                }
                ToolbarItem(placement: .principal) {
                    Text("獎勵管理")
                        .font(.doodleTitle(20))
                        .foregroundStyle(theme.ink)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
                ToolbarItem(placement: .primaryAction) {
                    DoodleNavCircleButton(systemName: "plus", accessibility: "新增獎勵") {
                        showCreateSheet = true
                    }
                }
            }
            .tint(theme.ink)
            .sheet(isPresented: $showCreateSheet) {
                RewardCreationView()
            }
            .sheet(item: $editingReward) { reward in
                RewardEditView(reward: reward)
            }
            .confirmationDialog(
                "刪除獎勵？",
                isPresented: Binding(
                    get: { pendingRewardDeletion != nil },
                    set: { if !$0 { pendingRewardDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("刪除獎勵", role: .destructive) {
                    if let ids = pendingRewardDeletion {
                        deleteRewards(ids: ids)
                    }
                    pendingRewardDeletion = nil
                }
                Button("取消", role: .cancel) { pendingRewardDeletion = nil }
            } message: {
                Text(rewardDeletionMessage)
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
        // Mirror the ApprovalQueueView guards: a rapid double-tap (or a
        // second parent racing) must not resolve the same request twice,
        // which would refund the stars twice on deny.
        guard redemption.status == .requested else { return }
        if approved {
            redemption.status = .approved
        } else {
            redemption.status = .denied
            if let child = redemption.redeemedBy {
                child.currentStars += redemption.pointsSpent
                child.updatedAt = Date()
                child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
            }
        }
        redemption.resolvedAt = Date()
        redemption.updatedAt = Date()
        NotificationService.notifyChildRewardResult(rewardTitle: redemption.rewardTitle, approved: approved)
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
        if let fam = families.first {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    private var rewardDeletionMessage: String {
        guard let ids = pendingRewardDeletion else { return "" }
        let titles = rewards
            .filter { ids.contains($0.id) }
            .map { $0.title }
            .joined(separator: "、")
        if titles.isEmpty {
            return "將從獎勵目錄移除此獎勵，小孩將無法再兌換。"
        }
        return "將從獎勵目錄移除「\(titles)」，小孩將無法再兌換。"
    }

    private func deleteRewards(ids: [UUID]) {
        // Id lookup (S2.2.9) — stale offsets can't retire the wrong reward.
        for reward in rewards where ids.contains(reward.id) && reward.isActive {
            reward.isActive = false
            reward.updatedAt = Date()
            families.first?.appendTombstone(id: reward.id, kind: .reward)
        }
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
        if let fam = families.first {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    /// Drag-to-reorder (via EditButton). Rewrite the affected rewards'
    /// sortOrder as consecutive integers so future inserts (max + 1) and the
    /// (sortOrder, cost) sort stay unambiguous.
    private func moveRewards(from source: IndexSet, to destination: Int) {
        var active = rewards.filter { $0.isActive }
        active.move(fromOffsets: source, toOffset: destination)
        for (index, reward) in active.enumerated() {
            if reward.sortOrder != index + 1 {
                reward.sortOrder = index + 1
                reward.updatedAt = Date()
            }
        }
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
        if let fam = families.first {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }
}

struct RedemptionRequestRow: View {
    let redemption: RewardRedemption
    let onDecision: (Bool) -> Void
    /// Subscribes this row to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                DoodleIconBadge(
                    systemName: redemption.rewardIcon,
                    tint: theme.ink,
                    fill: theme.primary.opacity(0.45),
                    size: 34
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(redemption.rewardTitle)
                        .font(.doodleHandwrite(17))
                        .foregroundStyle(theme.ink)
                    Text("\(redemption.childName) · \(redemption.pointsSpent) 星")
                        .font(.doodleBody(13))
                        .foregroundStyle(theme.inkSoft)
                }
                Spacer()
            }

            // .borderless keeps each button its own hit target inside the
            // List row; the doodle face lives in DoodleActionLabel. Semantic
            // hues stay: deny red / approve green.
            HStack(spacing: 12) {
                Button {
                    onDecision(false)
                } label: {
                    DoodleActionLabel(text: "拒絕", fill: theme.red)
                }
                .buttonStyle(.borderless)

                Button {
                    onDecision(true)
                } label: {
                    DoodleActionLabel(text: "同意", fill: theme.green)
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

struct RewardCatalogRow: View {
    let reward: Reward
    let onTap: () -> Void
    // Read inside the row (a child of the List) so EditButton's toggling is
    // actually observed — reading it in RewardManagementView itself would
    // only see the environment *outside* its own NavigationStack.
    @Environment(\.editMode) private var editMode
    /// Subscribes this row to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            DoodleIconBadge(
                systemName: reward.iconName,
                tint: theme.primary,
                fill: .white,
                size: 34
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(reward.title)
                    .font(.doodleHandwrite(16))
                    .foregroundStyle(theme.ink)
                Text(reward.tier.displayName)
                    .font(.doodleBody(12))
                    .foregroundStyle(theme.inkSoft)
            }

            Spacer()

            HStack(spacing: 3) {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(theme.gold)
                Text("\(reward.cost)")
                    .font(.doodleHandwrite(16))
                    .foregroundStyle(theme.ink)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // In edit mode taps are for reordering/deleting, not editing —
            // opening the sheet mid-drag would fight the List gestures.
            guard editMode?.wrappedValue.isEditing != true else { return }
            onTap()
        }
    }
}

struct RewardCreationView: View {
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    @State private var title = ""
    @State private var iconName = "gift.fill"
    @State private var cost = 20
    @State private var tier: RewardTier = .small
    @State private var saveError: String?

    private let iconOptions = rewardIconOptions

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RewardFormFieldsCard(
                        title: $title,
                        tier: $tier,
                        cost: $cost
                    )
                    .doodleListRow()
                }

                Section {
                    RewardIconGridCard(iconName: $iconName, iconChoices: iconOptions)
                        .doodleListRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("新增獎勵")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.paper, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: "取消") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("新增獎勵")
                        .font(.doodleTitle(20))
                        .foregroundStyle(theme.ink)
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: "建立", fill: theme.gold) { createReward() }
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
            // The text field accepts any number — clamp so a typo can't
            // create a free (0-star) reward.
            cost: max(cost, 1),
            tier: tier,
            sortOrder: ((family.rewards ?? []).map(\.sortOrder).max() ?? 0) + 1
        )
        modelContext.insert(reward)
        do {
            try modelContext.save()
            // Push right away, same as every other mutation in this file.
            CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// Icon choices shared by the reward create & edit sheets.
private let rewardIconOptions = [
    "tv.fill", "fork.knife", "moon.stars.fill", "book.closed.fill",
    "figure.hiking", "teddybear.fill", "ferriswheel",
    "gamecontroller.fill", "star.fill", "gift.fill", "cart.fill",
    "cup.and.saucer.fill", "birthday.cake", "popcorn.fill"
]

// MARK: - Shared doodle form cards (create & edit sheets)

/// 獎勵資訊 card: name field, tier menu, cost field + stepper — one doodle
/// card shared by RewardCreationView and RewardEditView.
private struct RewardFormFieldsCard: View {
    @Binding var title: String
    @Binding var tier: RewardTier
    @Binding var cost: Int

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        DoodleFormCard(title: "獎勵資訊") {
            TextField("獎勵名稱", text: $title)
                .font(.doodleHandwrite(16))
                .foregroundStyle(theme.ink)
                .doodleFieldBox(fill: theme.paper)

            DoodleMenuPickerRow(label: "等級") {
                Picker("等級", selection: $tier) {
                    ForEach(RewardTier.allCases, id: \.self) { t in
                        Text(t.displayName).tag(t)
                    }
                }
            }

            HStack(spacing: 10) {
                Text("花費")
                    .font(.doodleHandwrite(16))
                    .foregroundStyle(theme.ink)
                Spacer()
                TextField("星數", value: $cost, format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .font(.doodleDisplay(18))
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: 80)
                    .doodleFieldBox(fill: theme.paper)
                Text("星")
                    .font(.doodleBody(14))
                    .foregroundStyle(theme.inkSoft)
            }

            Stepper(value: $cost, in: 1...9999, step: 1) {
                Text("微調 (±1)")
                    .font(.doodleHandwrite(15))
                    .foregroundStyle(theme.ink)
            }
        }
    }
}

/// 圖示 card: the icon grid with a doodle "stamp" for the picked icon.
private struct RewardIconGridCard: View {
    @Binding var iconName: String
    let iconChoices: [String]

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        DoodleFormCard(title: "圖示", background: theme.paper) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 12) {
                ForEach(iconChoices, id: \.self) { icon in
                    Button {
                        iconName = icon
                    } label: {
                        Image(systemName: icon)
                            .font(.body.weight(.bold))
                            .foregroundStyle(iconName == icon ? theme.ink : theme.inkSoft.opacity(0.6))
                            .frame(width: 36, height: 36)
                            .background(
                                Circle()
                                    .fill(iconName == icon ? theme.primary.opacity(0.5) : theme.cream)
                            )
                            .overlay(
                                Circle()
                                    .stroke(theme.ink, lineWidth: iconName == icon ? 2 : 0)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Reward Edit Sheet

struct RewardEditView: View {
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    let reward: Reward

    @State private var title: String
    @State private var iconName: String
    @State private var cost: Int
    @State private var tier: RewardTier
    @State private var saveError: String?

    /// Keep a reward's existing icon selectable even if it isn't in the
    /// preset grid (e.g. it was created by an older version).
    private var iconChoices: [String] {
        rewardIconOptions.contains(iconName) ? rewardIconOptions : [iconName] + rewardIconOptions
    }

    init(reward: Reward) {
        self.reward = reward
        _title = State(initialValue: reward.title)
        _iconName = State(initialValue: reward.iconName)
        _cost = State(initialValue: reward.cost)
        _tier = State(initialValue: reward.tier)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RewardFormFieldsCard(
                        title: $title,
                        tier: $tier,
                        cost: $cost
                    )
                    .doodleListRow()
                }

                Section {
                    RewardIconGridCard(iconName: $iconName, iconChoices: iconChoices)
                        .doodleListRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("編輯獎勵")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.paper, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: "取消") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("編輯獎勵")
                        .font(.doodleTitle(20))
                        .foregroundStyle(theme.ink)
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: "儲存", fill: theme.gold) { save() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("重試") { save() }
                Button("取消", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
        }
    }

    private func save() {
        reward.title = title.trimmingCharacters(in: .whitespaces)
        reward.iconName = iconName
        // Clamp — the text field accepts any number, and a 0-star reward
        // would be redeemable for free.
        reward.cost = max(cost, 1)
        reward.tier = tier
        reward.updatedAt = Date()
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
            return
        }
        if let fam = families.first {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
        dismiss()
    }
}
