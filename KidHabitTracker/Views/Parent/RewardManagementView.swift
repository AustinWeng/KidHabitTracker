import SwiftUI
import SwiftData

struct RewardManagementView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\Reward.sortOrder), SortDescriptor(\Reward.cost)])
    private var allRewards: [Reward]
    /// 1.17.5 D：合併後脫離家庭的獎勵不列（`.live`）。
    private var rewards: [Reward] { allRewards.live }
    @Query(sort: \RewardRedemption.requestedAt) private var allRedemptions: [RewardRedemption]
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    /// WP2：另一台裝置刪除、等家長在總覽決定的小孩先隱藏（PendingChildDeletions）。
    @AppStorage(PendingChildDeletions.key) private var pendingChildDeletionsRaw = ""

    private var pendingRedemptions: [RewardRedemption] {
        let hidden = PendingChildDeletions.parse(pendingChildDeletionsRaw)
        return allRedemptions.filter { redemption in
            redemption.status == .requested
                && !(redemption.redeemedBy.map { hidden.contains($0.id) } ?? false)
        }
    }

    /// 1.17：獎勵目錄的順序和小孩的獎勵商店相同（`sortedInCatalogOrder`）。列表、刪除的
    /// offsets 與拖曳排序（`moveRewards`）都照這一份算，索引才對得上畫面。
    private var activeRewards: [Reward] {
        rewards.sortedInCatalogOrder().filter { $0.isActive }
    }

    @State private var showCreateSheet = false
    @State private var editingReward: Reward?
    @State private var saveError: String?
    /// Ids of rewards awaiting delete confirmation (S2.2.9: ids, not
    /// offsets — a background sync can reorder rows under the open dialog).
    @State private var pendingRewardDeletion: [UUID]?

    /// 1.17.0 (1)：列表、兩個區塊與工具列都是獨立的 struct（見下方「分頁子 View」），
    /// 這裡只留 NavigationStack 和掛在它上面的修飾子——真機主執行緒堆疊只有 1 MB。
    var body: some View {
        NavigationStack {
            RewardManagementList(
                pendingRedemptions: pendingRedemptions,
                activeRewards: activeRewards,
                denyBlock: { denyBlock($0) },
                onDecision: { redemption, approved in
                    handleRedemption(redemption, approved: approved)
                },
                onEdit: { editingReward = $0 },
                onDelete: { requestRewardDeletion(at: $0) },
                onMove: { moveRewards(from: $0, to: $1) }
            )
            .navigationTitle("獎勵管理")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                RewardManagementToolbar(
                    onHome: { appState.selectedParentTab = 0 },
                    onCreate: { showCreateSheet = true }
                )
            }
            .parentTint()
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
                    // 1.17：和第一次存檔同一條路——成功才 commit，失敗就 discard；
                    // 裸 `save()` 會讓星星落地而事件沒了，下一輪重算把它抹掉（F2）。
                    do {
                        try modelContext.save()
                        StarEventRecorder.shared.commit()
                    } catch {
                        StarEventRecorder.shared.discard()
                        saveError = error.localizedDescription
                        if StarEventRecorder.shared.isRecording { modelContext.rollback() }
                    }
                }
                Button("取消", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
        }
    }

    /// 實測前必修 C：這筆兌換的扣星還在總覽的舊世代卡上等家長決定——「拒絕」先反灰。
    /// F30：開關關閉期間，扣星還沒算進家庭星星的兌換（卡上的、被略過的）也反灰（`RedemptionDenyHold`）。
    /// 開關從沒開過的家庭兩個來源都是空的，這裡恆為 nil（畫面與行為逐行等於 1.16）。
    private func denyBlock(_ redemption: RewardRedemption) -> RedemptionDenyGate.Block? {
        #if DEBUG
        if let forced = Self.screenshotDenyBlock { return forced }
        #endif
        return CloudKitSyncService.shared.redemptionDenyBlock(redemptionId: redemption.id)
    }

    #if DEBUG
    /// 截圖掛鉤（WP-Q）：`-screenshotDenyBlocked=card|paused` 讓待處理兌換的「拒絕」反灰並顯示那一種說明
    /// （假狀態；四種風格的畫法與 512 KB 堆疊閘門用）。
    private static var screenshotDenyBlock: RedemptionDenyGate.Block? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-screenshotMode"),
              let arg = args.first(where: { $0.hasPrefix("-screenshotDenyBlocked=") }) else { return nil }
        switch arg.dropFirst("-screenshotDenyBlocked=".count) {
        case "card": return .onCard
        case "paused": return .switchPaused
        default: return nil
        }
    }
    #endif

    private func handleRedemption(_ redemption: RewardRedemption, approved: Bool) {
        // Mirror the ApprovalQueueView guards: a rapid double-tap (or a
        // second parent racing) must not resolve the same request twice,
        // which would refund the stars twice on deny.
        guard redemption.status == .requested else { return }
        // 實測前必修 C：按鈕反灰之外再擋一次（卡片可能在畫面還沒重畫前出現）。
        if !approved, denyBlock(redemption) != nil { return }
        if approved {
            redemption.status = .approved
            // 1.12.2：「第一次兌換」等徽章需要在這裡判定。
            if let child = redemption.redeemedBy {
                AchievementService.checkAchievements(for: child, in: modelContext)
            }
        } else {
            redemption.status = .denied
            if let child = redemption.redeemedBy {
                // 1.17（§4.2）：退回走 `rdm:<id>:refund`，跨裝置只退一次
                // （:148 的 `status == .requested` 只擋得住這一台的連點）。
                // 寫入失敗就把狀態改回 .requested 並且不存檔——星星不能動。
                guard StarEventRecorder.shared.record(writing: child, { session in
                    StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: redemption.id),
                                      child: child.id, dCur: redemption.pointsSpent, dTot: 0,
                                      ep: session.epoch, by: session.by)
                }) != .failed else {
                    redemption.status = .requested
                    StarEventRecorder.shared.discard()
                    modelContext.rollback()
                    saveError = StarEventRecorder.shared.lastFailure
                    return
                }
                child.currentStars += redemption.pointsSpent
                child.updatedAt = Date()
                child.starsUpdatedAt = Date()   // stars-group merge clock (B1)
            }
        }
        redemption.resolvedAt = Date()
        redemption.updatedAt = Date()
        NotificationService.notifyChildRewardResult(rewardTitle: redemption.rewardTitle, approved: approved)
        do {
            try modelContext.save()
            StarEventRecorder.shared.commit()
        } catch {
            StarEventRecorder.shared.discard()
            saveError = error.localizedDescription
            // 1.17（§4.2「原子性」）：退回的退星事件被 `discard()` 丟掉了，
            // 記憶體裡的 `currentStars += pointsSpent` 就不能留（F2）。
            // 開關關閉時不回捲、照樣同步，逐行等於 1.16。
            if StarEventRecorder.shared.isRecording {
                modelContext.rollback()
                return
            }
        }
        if let fam = families.primary {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    /// 獎勵目錄的滑動刪除：先問再移除。
    private func requestRewardDeletion(at offsets: IndexSet) {
        // Ask before removing from the catalog (B1).
        // Offsets are resolved to ids immediately (S2.2.9).
        let active = activeRewards
        pendingRewardDeletion = offsets.compactMap {
            active.indices.contains($0) ? active[$0].id : nil
        }
    }

    private var rewardDeletionMessage: String {
        guard let ids = pendingRewardDeletion else { return "" }
        let titles = rewards
            .filter { ids.contains($0.id) }
            .map { $0.title }
            .joined(separator: String(localized: "、"))
        if titles.isEmpty {
            return String(localized: "將從獎勵目錄移除此獎勵，小孩將無法再兌換。")
        }
        return String(localized: "將從獎勵目錄移除「\(titles)」，小孩將無法再兌換。")
    }

    private func deleteRewards(ids: [UUID]) {
        // Id lookup (S2.2.9) — stale offsets can't retire the wrong reward.
        for reward in rewards where ids.contains(reward.id) && reward.isActive {
            reward.isActive = false
            reward.updatedAt = Date()
            families.primary?.appendTombstone(id: reward.id, kind: .reward)
        }
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
        if let fam = families.primary {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    /// Drag-to-reorder (via EditButton). Rewrite the affected rewards'
    /// sortOrder as consecutive integers so future inserts (max + 1) and the
    /// (sortOrder, cost) sort stay unambiguous.
    private func moveRewards(from source: IndexSet, to destination: Int) {
        var active = activeRewards
        active.move(fromOffsets: source, toOffset: destination)
        for (index, reward) in active.enumerated() {
            if reward.sortOrder != index + 1 {
                reward.sortOrder = index + 1
                reward.updatedAt = Date()
            }
        }
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
        if let fam = families.primary {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }
}

// MARK: - 分頁子 View（1.17.0 (1) 真機主執行緒堆疊溢位）
//
// iOS 27 的 TabView 第一次畫家長頁就把每個分頁的 NavigationStack 一起建起來，各分頁的 root
// body 都在同一條很深的渲染堆疊上求值（真機主執行緒 1 MB）。區塊寫在 body 裡時，外層 closure
// 要把整張列表連同每一層修飾子的中間值都攤在自己的 frame 上，型別名稱也深到 runtime 第一次
// 實例化時 `decodeMangledType` 要遞迴幾十層。拆成具名 struct 後父層只存這幾個小 struct 的值，
// 區塊內容等 SwiftUI 呼叫各自的 `body` 才在另一個 frame 產生。畫面、修飾子順序、動作都和
// 拆之前相同；狀態與動作函式仍留在 `RewardManagementView`。

/// 兌換請求＋獎勵目錄兩個區塊的列表（含列表本身的外觀修飾子）。
private struct RewardManagementList: View {
    let pendingRedemptions: [RewardRedemption]
    let activeRewards: [Reward]
    let denyBlock: (RewardRedemption) -> RedemptionDenyGate.Block?
    let onDecision: (RewardRedemption, Bool) -> Void
    let onEdit: (Reward) -> Void
    let onDelete: (IndexSet) -> Void
    let onMove: (IndexSet, Int) -> Void

    var body: some View {
        List {
            // Pending redemption requests
            if !pendingRedemptions.isEmpty {
                PendingRedemptionsSection(
                    pendingRedemptions: pendingRedemptions,
                    denyBlock: denyBlock,
                    onDecision: onDecision
                )
            }

            // Reward catalog
            RewardCatalogSection(
                activeRewards: activeRewards,
                onEdit: onEdit,
                onDelete: onDelete,
                onMove: onMove
            )
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { DoodlePaperBackground() }
    }
}

/// 待處理兌換請求區塊。
private struct PendingRedemptionsSection: View {
    let pendingRedemptions: [RewardRedemption]
    let denyBlock: (RewardRedemption) -> RedemptionDenyGate.Block?
    let onDecision: (RewardRedemption, Bool) -> Void

    /// Subscribes this section to palette switches (card fills below).
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            ForEach(pendingRedemptions, id: \.id) { redemption in
                RedemptionRequestRow(redemption: redemption,
                                     denyBlock: denyBlock(redemption)) { approved in
                    onDecision(redemption, approved)
                }
                .padding(14)
                .doodleCardStyle(background: theme.cream)
                .doodleListRow()
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "待處理兌換請求"))
        }
    }
}

/// 獎勵目錄區塊（點列編輯、滑動刪除、編輯模式拖曳排序）。
private struct RewardCatalogSection: View {
    let activeRewards: [Reward]
    let onEdit: (Reward) -> Void
    let onDelete: (IndexSet) -> Void
    let onMove: (IndexSet, Int) -> Void

    /// Subscribes this section to palette switches (card fills below).
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            ForEach(
                Array(activeRewards.enumerated()),
                id: \.element.id
            ) { index, reward in
                RewardCatalogRow(reward: reward) {
                    onEdit(reward)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .doodleCardStyle(
                    background: index.isMultiple(of: 2) ? theme.paper : theme.cream,
                    cornerRadius: 16
                )
                .doodleListRow(vertical: 3)
            }
            .onDelete(perform: onDelete)
            .onMove(perform: onMove)
        } header: {
            DoodleSectionHeader(text: String(localized: "獎勵目錄"))
        }
    }
}

/// 獎勵管理的工具列（回總覽、標題、編輯、新增）。
private struct RewardManagementToolbar: ToolbarContent {
    let onHome: () -> Void
    let onCreate: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            DoodleNavCircleButton(systemName: "house.fill", accessibility: String(localized: "回總覽")) {
                onHome()
            }
        }
        ToolbarItem(placement: .principal) {
            Text("獎勵管理")
                .parentFont(.doodleTitle(20))
                .parentInk()
        }
        ToolbarItem(placement: .topBarTrailing) {
            EditButton()
        }
        ToolbarItem(placement: .primaryAction) {
            DoodleNavCircleButton(systemName: "plus", accessibility: String(localized: "新增獎勵")) {
                onCreate()
            }
        }
    }
}

struct RedemptionRequestRow: View {
    let redemption: RewardRedemption
    /// 實測前必修 C：扣星還在總覽的舊世代卡上等決定時，「拒絕」反灰並說明原因
    /// （`RedemptionDenyGate`）；F30：雙向同步暫停中、扣星還沒算進家庭星星時也反灰，說明換一句。
    /// 預設 nil：版面和 1.16 完全相同。
    var denyBlock: RedemptionDenyGate.Block?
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
                        .parentFont(.doodleHandwrite(17))
                        .parentInk()
                    Text("\(redemption.childName) · \(redemption.pointsSpent) 星")
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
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
                    DoodleActionLabel(text: String(localized: "拒絕"), fill: theme.red)
                }
                .buttonStyle(.borderless)
                .disabled(denyBlock != nil)
                // 1.17：40% 半透明只留給經典簡約；B／C 由 DoodleActionLabel 自己畫實色停用樣式（§5.2）。
                .classicDisabledOpacity(denyBlock != nil, 0.4)

                Button {
                    onDecision(true)
                } label: {
                    DoodleActionLabel(text: String(localized: "同意"), fill: theme.green)
                }
                .buttonStyle(.borderless)
            }

            if let denyBlock {
                Text(Self.denyBlockText(denyBlock))
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 反灰的說明：卡片上等決定（實測前必修 C）／雙向同步暫停中（F30）。
    static func denyBlockText(_ block: RedemptionDenyGate.Block) -> String {
        switch block {
        case .onCard:
            return String(localized: "這筆兌換的扣星還在總覽的卡片上等你決定，決定之後才能拒絕。")
        case .switchPaused:
            return String(localized: "雙向同步暫停中：這筆兌換的星星還沒從孩子的星星扣掉，現在拒絕會多還給孩子。等雙向同步恢復之後再拒絕。")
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
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                Text(reward.tier.displayName)
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }

            Spacer()

            HStack(spacing: 3) {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(theme.starIcon)
                Text("\(reward.cost)")
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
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
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("新增獎勵")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "建立"), fill: theme.gold) { createReward() }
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
        guard let family = families.primary else { return }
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
/// 1.17：`ferriswheel` 已不在 iOS 26 起的符號目錄（格子畫成空白），換成 `ticket.fill`；
/// 單元測試（StoredSymbolTests）逐一確認每個名稱在測試用的模擬器上都畫得出來。
let rewardIconOptions = [
    "tv.fill", "fork.knife", "moon.stars.fill", "book.closed.fill",
    "figure.hiking", "teddybear.fill", "ticket.fill",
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
        DoodleFormCard(title: String(localized: "獎勵資訊")) {
            TextField("獎勵名稱", text: $title)
                .parentFont(.doodleHandwrite(16))
                .parentInk()
                .doodleFieldBox(fill: theme.paper)

            DoodleMenuPickerRow(label: String(localized: "等級")) {
                Picker("等級", selection: $tier) {
                    ForEach(RewardTier.allCases, id: \.self) { t in
                        Text(t.displayName).tag(t)
                    }
                }
            }

            HStack(spacing: 10) {
                Text("花費")
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                Spacer()
                TextField("星數", value: $cost, format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .parentFont(.doodleDisplay(18))
                    .parentInk()
                    .frame(maxWidth: 80)
                    .doodleFieldBox(fill: theme.paper)
                Text("星")
                    .parentFont(.doodleBody(14))
                    .parentInkSoft()
            }

            Stepper(value: $cost, in: 1...9999, step: 1) {
                Text("微調 (±1)")
                    .parentFont(.doodleHandwrite(15))
                    .parentInk()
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
        DoodleFormCard(title: String(localized: "圖示"), background: theme.paper) {
            // 經典簡約 7 欄；B／C 6 欄，36pt 小格的 44pt 命中區才不會和隔壁重疊。
            DoodleIconPickerGrid(icons: iconChoices, selection: $iconName)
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
    /// 1.17：舊版存的失效名稱（`ferriswheel`）已有替代符號在格子裡，就不另補一格
    /// （補了會出現兩張一樣的門票）；格子用 `StoredSymbol.canonical` 標出選中。
    private var iconChoices: [String] {
        rewardIconOptions.contains(StoredSymbol.canonical(iconName))
            ? rewardIconOptions : [iconName] + rewardIconOptions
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
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("編輯獎勵")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) { save() }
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
        if let fam = families.primary {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
        dismiss()
    }
}
