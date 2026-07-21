import SwiftUI
import SwiftData

struct RewardManagementView: View {
    @Environment(AppState.self) private var appState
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
                        RewardCatalogRow(reward: reward) {
                            editingReward = reward
                        }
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
                        ForEach(iconChoices, id: \.self) { icon in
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
            .navigationTitle("編輯獎勵")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") { save() }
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
