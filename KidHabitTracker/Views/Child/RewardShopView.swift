import SwiftUI
import SwiftData

struct RewardShopView: View {
    @Environment(AppState.self) private var appState
    /// Subscribes this view to palette switches so the Color.app*/doodle*
    /// snapshot aliases below re-resolve (see the note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    /// 1.17 雙風格（DESIGN_1.17_STYLES.md §3.1「RewardShopView」）：糖果貼紙／清爽繪本走
    /// `styledBody`（B-rewards／C-rewards 的結構）；手繪塗鴉（所有人的預設）與經典簡約
    /// （`isLegacyLook`）走 `legacyBody`＝1.16（970e021）原樣——系統大標、傾斜餘額卡、
    /// 本週兩張系統白卡在獎勵格上方、±1.5° 的獎勵卡。兩條路只共用資料層（`activeRewards`、
    /// 本週統計、已申請清單）、外殼（`ShopChrome`：工具列、兩個 alert、全勤加星）與
    /// 點卡／兌換流程（`handleRewardTap`、`redeemSelected`），畫面各自獨立、互不影響。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\Reward.sortOrder), SortDescriptor(\Reward.cost)])
    private var allRewards: [Reward]
    /// 1.17.5 D：合併後脫離家庭的獎勵不列（`.live`）。
    private var rewards: [Reward] { allRewards.live }
    @Query(sort: \TaskInstance.reviewedAt, order: .reverse)
    private var allTaskInstances: [TaskInstance]
    @Query(sort: \RewardRedemption.requestedAt, order: .reverse)
    private var allRedemptions: [RewardRedemption]
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    @State private var showRedeemConfirm = false
    @State private var selectedReward: Reward?
    @State private var saveError: String?
    /// S2.2.4: reward tapped without enough stars — drives the doodle
    /// "not yet!" toast. Auto-clears after a short beat.
    @State private var insufficientReward: Reward?
    /// Monotonic token so a rapid second tap extends the toast instead of
    /// the first tap's timer hiding the second toast early.
    @State private var insufficientToastToken = 0

    private var child: UserProfile? {
        guard let id = appState.currentProfile?.id else { return nil }
        // 1.17.4（P1-1）：不看孤兒列、同 id 多列取優先那一列。
        return allProfiles.liveRow(id: id)
    }
    private var balance: Int { child?.currentStars ?? 0 }

    /// 1.17：和家長的獎勵目錄同一個順序（`sortedInCatalogOrder`，同星數再比建立時間、id）。
    private var activeRewards: [Reward] {
        rewards.sortedInCatalogOrder().filter { $0.isActive }
    }

    /// This child's approved tasks reviewed within the past 7 days.
    /// Used to show "本週獲得的星星" so the kid can see what earned them
    /// each star.
    private var weeklyEarnedTasks: [TaskInstance] {
        guard let child else { return [] }
        let weekStart = Calendar.current.date(
            byAdding: .day,
            value: -7,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        return allTaskInstances.filter { instance in
            instance.status == .approved
                && instance.pointsAwarded > 0
                && instance.assignment?.assignedTo?.id == child.id
                && (instance.reviewedAt ?? Date.distantPast) >= weekStart
        }
    }

    private var weeklyEarnedTotal: Int {
        weeklyEarnedTasks.reduce(0) { $0 + $1.pointsAwarded }
    }

    /// This child's approved redemptions in the past 7 days (by request date,
    /// since that's when the star cost was deducted).
    private var weeklyRedemptions: [RewardRedemption] {
        guard let child else { return [] }
        let weekStart = Calendar.current.date(
            byAdding: .day,
            value: -7,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        return allRedemptions.filter { redemption in
            redemption.status == .approved
                && redemption.redeemedBy?.id == child.id
                && redemption.requestedAt >= weekStart
        }
    }

    private var weeklySpentTotal: Int {
        weeklyRedemptions.reduce(0) { $0 + $1.pointsSpent }
    }

    /// Bonus-award entries from the child's actual history within the past 7 days.
    /// Reads from `streak.bonusHistory` (written by PointsService.checkDailyBonus),
    /// so the value always matches what was actually credited to `currentStars`.
    private var weeklyBonusRecords: [(date: Date, amount: Int)] {
        guard let child, let streak = child.streakRecord else { return [] }
        let weekStart = Calendar.current.date(
            byAdding: .day, value: -7,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        return streak.parsedBonusHistory.filter { $0.date >= weekStart }
    }

    private var weeklyBonusDayCount: Int { weeklyBonusRecords.count }
    private var weeklyBonusTotal: Int { weeklyBonusRecords.reduce(0) { $0 + $1.amount } }

    /// 已申請、還在等家長確認的兌換（申請當下就扣星，拒絕才退回 —
    /// PointsService.swift:66／RewardManagementView.swift:159）。
    private var pendingRedemptions: [RewardRedemption] {
        guard let child else { return [] }
        return allRedemptions.filter {
            $0.status == .requested && $0.redeemedBy?.id == child.id
        }
    }

    /// 已申請的獎勵 id —— B／C 的獎勵卡改畫成「等爸媽確認」狀態；塗鴉卡照 1.16 不畫標記，
    /// 但同樣不再讓小孩重複申請（`LegacyRewardCardView`）。
    private var pendingRewardIDs: Set<UUID> {
        Set(pendingRedemptions.compactMap { $0.reward?.id })
    }

    /// 本週區間（過去 7 天）的顯示字串，例如 `9/14 – 9/20`。
    private var weekRangeText: String {
        let today = Calendar.current.startOfDay(for: Date())
        let start = Calendar.current.date(byAdding: .day, value: -6, to: today) ?? today
        let f = DateFormatter()
        f.calendar = Calendar.current
        f.locale = .current
        f.setLocalizedDateFormatFromTemplate("Md")
        return "\(f.string(from: start)) – \(f.string(from: today))"
    }

    var body: some View {
        switch Self.bodyVariant(for: visualStyle) {
        case .legacy:
            legacyBody
        case .styled:
            styledBody
        }
    }

    /// 哪一條 body：手繪塗鴉與經典簡約（`isLegacyLook`）走 1.16 原樣的 `legacyBody`，
    /// 糖果貼紙／清爽繪本走 `styledBody`。抽成純函數讓測試鎖住這個對應
    /// （RewardShopLegacyLookTests）。
    enum BodyVariant: Equatable {
        case legacy, styled
    }

    nonisolated static func bodyVariant(for style: VisualStyle) -> BodyVariant {
        style.isLegacyLook ? .legacy : .styled
    }

    // MARK: - 兩條 body 共用的外殼

    /// 外殼（1.16 與 1.17 一樣）：左上回選人頁、右上兌換紀錄、儲存失敗（可重試）與
    /// 兌換確認兩個 alert、進頁時的全勤加星。只有兌換紀錄圖示的顏色兩條路不同。
    private func chrome(historyTint: Color) -> ShopChrome {
        ShopChrome(
            historyTint: historyTint,
            child: child,
            family: families.primary,
            saveError: $saveError,
            showRedeemConfirm: $showRedeemConfirm,
            selectedReward: selectedReward,
            redeem: redeemSelected
        )
    }

    // MARK: - 1.17 糖果貼紙／清爽繪本（styledBody）

    private var styledBody: some View {
        NavigationStack {
            ZStack {
                DoodleAtmosphere()
                ScrollView {
                VStack(spacing: 14) {
                    // 標題列（星寶＋獎勵商店＋星星數膠囊）
                    shopHeader

                    // 本週星星（賺到／用掉兩格）
                    weeklyStarsCard

                    // 已申請、等爸媽確認的兌換
                    ForEach(pendingRedemptions, id: \.id) { redemption in
                        pendingRedemptionBanner(redemption)
                    }

                    StyleSectionHeader(title: "可以換的獎勵", trailing: "爸媽確認後就能兌換")

                    // Rewards grid
                    LazyVGrid(columns: [
                        GridItem(.flexible()),
                        GridItem(.flexible())
                    ], spacing: 12) {
                        ForEach(Array(activeRewards.enumerated()), id: \.element.id) { index, reward in
                            RewardCardView(
                                reward: reward,
                                index: index,
                                canAfford: balance >= reward.cost,
                                balance: balance,
                                isPending: pendingRewardIDs.contains(reward.id)
                            ) {
                                handleRewardTap(reward)
                            }
                        }
                    }

                    // 明細（設計稿只畫了上面的兩格總計，明細保留但改用新卡片樣式）
                    if !weeklyEarnedTasks.isEmpty {
                        weeklyEarnedSection
                    }
                    if !weeklyRedemptions.isEmpty {
                        weeklyRedeemedSection
                    }
                }
                .padding()
                }

                // S2.2.4: doodle toast for "not enough stars yet".
                if let reward = insufficientReward {
                    insufficientStarsToast(for: reward)
                }
            }
            // 1.17：大標改由內容的 shopHeader 承擔（設計稿頂列＝返回鈕＋星星膠囊），
            // 導覽列只留 inline 的兩顆工具鈕。
            .navigationBarTitleDisplayMode(.inline)
            .modifier(chrome(historyTint: tokens.inkSoft))
        }
    }

    // MARK: - 1.17 標題列與本週星星

    /// 設計稿頂列（B-rewards／C-rewards）：星寶＋「獎勵商店／用星星換好玩的！」＋星星膠囊。
    private var shopHeader: some View {
        HStack(spacing: 10) {
            MascotView(mood: .happy, size: 52)
                .rotationEffect(.degrees(visualStyle == .candy ? -8 : 0))

            VStack(alignment: .leading, spacing: 2) {
                Text("獎勵商店")
                    .font(.styleDisplay(26))
                    .foregroundStyle(tokens.ink)
                    .highlighterMark()
                Text("用星星換好玩的！")
                    .font(.styleBody(14))
                    .foregroundStyle(tokens.inkSoft)
            }
            Spacer(minLength: 8)
            StarBadge(count: balance)
        }
    }

    /// 賺到／用掉兩格。B＝萊姆綠＋暖橘實心格、墨色字；C＝薄荷／杏色淡底＋語意字色。
    private var weeklyStarsCard: some View {
        VStack(spacing: 8) {
            HStack {
                Text("本週星星")
                    .font(.styleTitle(visualStyle == .candy ? 16 : 15))
                    .foregroundStyle(tokens.ink)
                Spacer()
                Text(verbatim: weekRangeText)
                    .font(.styleNumber(13))
                    .foregroundStyle(tokens.inkSoft)
            }
            .padding(.horizontal, 4)

            HStack(spacing: visualStyle == .candy ? 8 : 10) {
                starTile(
                    title: "賺到",
                    amount: weeklyEarnedTotal + weeklyBonusTotal,
                    positive: true
                )
                starTile(
                    title: "用掉",
                    amount: weeklySpentTotal,
                    positive: false
                )
            }
        }
        .padding(.horizontal, visualStyle == .candy ? 10 : 14)
        .padding(.top, visualStyle == .candy ? 8 : 12)
        .padding(.bottom, visualStyle == .candy ? 10 : 14)
        .frame(maxWidth: .infinity)
        .doodleCardStyle(cornerRadius: 24)
    }

    /// C 的賺到／用掉固定色（§1.3 `earn` / `spend`），不跟主題色走。
    private static let storybookEarn = (bg: Color(hex: "E2F7F1"), ink: Color(hex: "0E7C66"))
    private static let storybookSpend = (bg: Color(hex: "FFF1E3"), ink: Color(hex: "A0421A"))

    private func starTile(title: LocalizedStringKey, amount: Int, positive: Bool) -> some View {
        let candy = visualStyle == .candy
        let fill: Color = {
            if candy { return positive ? tokens.doneFill : tokens.orange }
            return positive ? Self.storybookEarn.bg : Self.storybookSpend.bg
        }()
        let ink: Color = {
            if candy { return tokens.ink }
            return positive ? Self.storybookEarn.ink : Self.storybookSpend.ink
        }()

        return HStack {
            Text(title)
                .font(.styleTitle(candy ? 15 : 14))
                .foregroundStyle(ink)
            Spacer()
            HStack(spacing: 3) {
                Text(verbatim: positive ? "+\(amount)" : "−\(amount)")
                    .font(.styleNumber(24))
                    .foregroundStyle(ink)
                StyleStar(size: 16)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
        .background(
            RoundedRectangle(cornerRadius: tokens.tileRadius, style: .continuous).fill(fill)
        )
        .accessibilityElement(children: .combine)
    }

    /// 已申請的兌換橫幅：B 天空藍卡＋白色沙漏章；C `agreement` 暖黃色組。
    private func pendingRedemptionBanner(_ redemption: RewardRedemption) -> some View {
        let candy = visualStyle == .candy
        return HStack(spacing: 12) {
            Image(storedSymbol: redemption.rewardIcon)
                .font(.system(size: candy ? 22 : 18, weight: .bold))
                .foregroundStyle(candy ? tokens.ink : Color(hex: "9A6700"))
                .frame(width: candy ? 46 : 38, height: candy ? 46 : 38)
                .background(Circle().fill(tokens.surface))

            VStack(alignment: .leading, spacing: 3) {
                Text("已申請：\(redemption.rewardTitle)")
                    .font(.styleTitle(candy ? 17 : 15))
                    .foregroundStyle(tokens.ink)
                Text("等爸媽確認・已先扣 \(redemption.pointsSpent) 顆，沒通過會退回")
                    .font(.styleBody(candy ? 14 : 13))
                    .foregroundStyle(candy ? tokens.ink : Color(hex: "6B5A3A"))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Image(systemName: "hourglass")
                .font(.system(size: 19, weight: .heavy))
                .foregroundStyle(candy ? tokens.ink : Color(hex: "9A6700"))
                .frame(width: 44, height: 44)
                .background(Circle().fill(candy ? tokens.surface : Color(hex: "FFF4D6")))
                .accessibilityElement()
                .accessibilityLabel(Text("等爸媽確認"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .doodleCardStyle(
            background: candy ? tokens.reviewFill : Color(hex: "FFF7E3"),
            cornerRadius: tokens.bannerRadius,
            border: candy ? nil : Color(hex: "FBE2A6"),
            flat: !candy
        )
    }

    private var weeklyEarnedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "star.circle.fill")
                    .foregroundStyle(tokens.starFill)
                Text("本週獲得的星星")
                    .font(.styleTitle(16))
                    .foregroundStyle(tokens.ink)
                Spacer()
                HStack(spacing: 2) {
                    StyleStar(size: 13)
                    Text(verbatim: "+\(weeklyEarnedTotal + weeklyBonusTotal)")
                        .font(.styleNumber(16))
                        .foregroundStyle(tokens.text)
                }
            }

            VStack(spacing: 10) {
                ForEach(weeklyEarnedTasks, id: \.id) { task in
                    HStack(spacing: 12) {
                        Image(storedSymbol: task.taskIcon)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(tokens.categoryIcon(task.taskCategory).icon)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(tokens.categoryIcon(task.taskCategory).fill)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.taskTitle)
                                .font(.styleBody(15))
                                .foregroundStyle(tokens.ink)
                            if let reviewedAt = task.reviewedAt {
                                Text(reviewedAt.relativeString)
                                    .font(.styleCaption(12.5))
                                    .foregroundStyle(tokens.inkSoft)
                            }
                        }
                        Spacer()
                        HStack(spacing: 2) {
                            StyleStar(size: 12)
                            Text(verbatim: "+\(task.pointsAwarded)")
                                .font(.styleNumber(15))
                                .foregroundStyle(tokens.text)
                        }
                    }
                    if task.id != weeklyEarnedTasks.last?.id || weeklyBonusTotal > 0 {
                        Divider()
                    }
                }

                // Daily completion bonus row(s)
                if weeklyBonusTotal > 0 {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(tokens.text)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(tokens.tint)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("每日完成獎勵")
                                .font(.styleBody(15))
                                .foregroundStyle(tokens.ink)
                            Text("完成全部任務 ×\(weeklyBonusDayCount) 天")
                                .font(.styleCaption(12.5))
                                .foregroundStyle(tokens.inkSoft)
                        }
                        Spacer()
                        HStack(spacing: 2) {
                            StyleStar(size: 12)
                            Text(verbatim: "+\(weeklyBonusTotal)")
                                .font(.styleNumber(15))
                                .foregroundStyle(tokens.text)
                        }
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(cornerRadius: 24)
    }

    private var weeklyRedeemedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "gift.fill")
                    .foregroundStyle(tokens.text)
                Text("本週已兌換的獎勵")
                    .font(.styleTitle(16))
                    .foregroundStyle(tokens.ink)
                Spacer()
                HStack(spacing: 2) {
                    StyleStar(size: 13)
                    Text(verbatim: "−\(weeklySpentTotal)")
                        .font(.styleNumber(16))
                        .foregroundStyle(tokens.text)
                }
            }

            VStack(spacing: 10) {
                ForEach(weeklyRedemptions, id: \.id) { redemption in
                    HStack(spacing: 12) {
                        Image(storedSymbol: redemption.rewardIcon)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(tokens.text)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(tokens.tint)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(redemption.rewardTitle)
                                .font(.styleBody(15))
                                .foregroundStyle(tokens.ink)
                            Text(redemption.requestedAt.relativeString)
                                .font(.styleCaption(12.5))
                                .foregroundStyle(tokens.inkSoft)
                        }
                        Spacer()
                        HStack(spacing: 2) {
                            StyleStar(size: 12)
                            Text(verbatim: "−\(redemption.pointsSpent)")
                                .font(.styleNumber(15))
                                .foregroundStyle(tokens.text)
                        }
                    }
                    if redemption.id != weeklyRedemptions.last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(cornerRadius: 24)
    }

    /// Doodle-style bottom toast: mascot + "再存 N 顆" encouragement.
    private func insufficientStarsToast(for reward: Reward) -> some View {
        VStack {
            Spacer()
            DoodleCard(cornerRadius: 24) {
                HStack(spacing: 12) {
                    MascotView(mood: .happy, size: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("星星還不夠喔！")
                            .font(.styleTitle(17))
                            .foregroundStyle(tokens.ink)
                        Text("再存 \(reward.cost - balance) 顆就可以換「\(reward.title)」了！")
                            .font(.styleBody(13))
                            .foregroundStyle(tokens.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.2)) { insufficientReward = nil }
        }
        .allowsHitTesting(true)
    }

    // MARK: - 兩條 body 共用的流程（點卡、兌換）

    /// S2.2.4: tapping an unaffordable reward gives kid-friendly feedback
    /// (doodle toast + error haptic) instead of a dead, untappable card.
    /// 已申請、等家長確認的獎勵不再受理（兩種卡的 Button 都已經不轉發；這裡是兩條路
    /// 共用的第二道關，畫面不動）。
    private func handleRewardTap(_ reward: Reward) {
        guard !pendingRewardIDs.contains(reward.id) else { return }
        if balance >= reward.cost {
            selectedReward = reward
            showRedeemConfirm = true
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            insufficientToastToken += 1
            let token = insufficientToastToken
            withAnimation(.spring(duration: 0.3)) {
                insufficientReward = reward
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                // Only the latest tap's timer may dismiss the toast.
                guard insufficientToastToken == token else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    insufficientReward = nil
                }
            }
        }
    }

    /// 兌換（兩條路共用；塗鴉路也走這裡，不再用 1.16 的裸 `modelContext.save()`）。
    private func redeemSelected() {
        guard let reward = selectedReward, let child else { return }
        if let _ = PointsService.redeemReward(reward, for: child, in: modelContext) {
            do {
                try modelContext.save()
                StarEventRecorder.shared.commit()
                let impact = UINotificationFeedbackGenerator()
                impact.notificationOccurred(.success)
                if let fam = families.primary {
                    CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
                }
            } catch {
                StarEventRecorder.shared.discard()
                // 開關關閉時 1.16 只顯示錯誤、保留記憶體變更，所以不回捲。
                if StarEventRecorder.shared.isRecording { modelContext.rollback() }
                saveError = error.localizedDescription
            }
        } else if StarEventRecorder.shared.transactionFailed {
            // 1.17：`redeemReward` 回 nil 有三種原因，這一種不是「星星不夠」，
            // 是星星紀錄寫不進去——文案要分開，不然家長會以為小孩星星被吃掉。
            StarEventRecorder.shared.discard()
            saveError = StarEventRecorder.shared.lastFailure
        }
        selectedReward = nil
    }

    // MARK: - 1.16 手繪塗鴉／經典簡約（legacyBody，照 970e021 原樣）

    /// 1.16 的獎勵商店：系統大標「獎勵商店」、−1.5° 傾斜的餘額卡（星寶 60pt 轉 +3°、
    /// `doodleDisplay(34)` 大數字）、本週獲得／已兌換兩張 `Color(.systemBackground)` 白卡在
    /// 獎勵格上方、±1.5° 的獎勵卡（`LegacyRewardCardView`）、外層間距 20、格距 16。
    /// 畫面一個像素都不動，只接 1.17 的行為修正：獎勵順序走 `activeRewards`
    /// （`sortedInCatalogOrder`）、已申請的卡不畫標記但擋重複申請、圖示走
    /// `Image(storedSymbol:)`、存檔走 `ShopChrome`／`redeemSelected` 的 `StarEventRecorder` 流程。
    /// 1.17 新增的本週星星兩格、「已申請」橫幅、「可以換的獎勵」標題照 1.16 不顯示。
    private var legacyBody: some View {
        NavigationStack {
            ZStack {
                DoodleAtmosphere()
                ScrollView {
                VStack(spacing: 20) {
                    // Balance header
                    legacyBalanceHeader

                    // Weekly earned tasks
                    if !weeklyEarnedTasks.isEmpty {
                        legacyWeeklyEarnedSection
                    }

                    // Weekly redeemed rewards
                    if !weeklyRedemptions.isEmpty {
                        legacyWeeklyRedeemedSection
                    }

                    // Rewards grid
                    LazyVGrid(columns: [
                        GridItem(.flexible()),
                        GridItem(.flexible())
                    ], spacing: 16) {
                        ForEach(activeRewards, id: \.id) { reward in
                            LegacyRewardCardView(
                                reward: reward,
                                canAfford: balance >= reward.cost,
                                balance: balance,
                                isPending: pendingRewardIDs.contains(reward.id)
                            ) {
                                handleRewardTap(reward)
                            }
                        }
                    }
                }
                .padding()
                }

                // S2.2.4: doodle toast for "not enough stars yet".
                if let reward = insufficientReward {
                    legacyInsufficientStarsToast(for: reward)
                }
            }
            .navigationTitle("獎勵商店")
            .modifier(chrome(historyTint: Color.appPrimary))
        }
    }

    private var legacyBalanceHeader: some View {
        DoodleCard(tilt: -1.5) {
            HStack(spacing: 14) {
                MascotView(mood: .happy, size: 60, accent: Color.doodleCreamDeep)
                    .rotationEffect(.degrees(3))
                VStack(alignment: .leading, spacing: 4) {
                    Text("我的星星")
                        .font(.doodleBody(14))
                        .foregroundStyle(Color.doodleInkSoft)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.doodleDisplay(28))
                            .foregroundStyle(Color.starGold)
                        Text("\(balance)")
                            .font(.doodleDisplay(34))
                            .foregroundStyle(Color.doodleInk)
                    }
                }
                Spacer()
            }
            .padding(18)
        }
    }

    private var legacyWeeklyEarnedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "star.circle.fill")
                    .foregroundStyle(Color.starGold)
                Text("本週獲得的星星")
                    .font(.headline)
                Spacer()
                HStack(spacing: 2) {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(Color.starGold)
                    Text("+\(weeklyEarnedTotal + weeklyBonusTotal)")
                        .font(.subheadline)
                        .fontWeight(.bold)
                        .foregroundStyle(Color.appSuccess)
                }
            }

            VStack(spacing: 10) {
                ForEach(weeklyEarnedTasks, id: \.id) { task in
                    HStack(spacing: 12) {
                        // 1.17 行為修正：任務圖示走 storedSymbol（這台裝置沒有的符號畫備用圖示，不留白）。
                        Image(storedSymbol: task.taskIcon)
                            .font(.title3)
                            .foregroundStyle(Color.forCategory(task.taskCategory))
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(Color.forCategory(task.taskCategory).opacity(0.15))
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.taskTitle)
                                .font(.subheadline)
                                .fontWeight(.medium)
                            if let reviewedAt = task.reviewedAt {
                                Text(reviewedAt.relativeString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.starGold)
                            Text("+\(task.pointsAwarded)")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.appSuccess)
                        }
                    }
                    if task.id != weeklyEarnedTasks.last?.id || weeklyBonusTotal > 0 {
                        Divider()
                    }
                }

                // Daily completion bonus row(s)
                if weeklyBonusTotal > 0 {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title3)
                            .foregroundStyle(Color.appPrimary)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(Color.appPrimary.opacity(0.15))
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("每日完成獎勵")
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text("完成全部任務 ×\(weeklyBonusDayCount) 天")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.starGold)
                            Text("+\(weeklyBonusTotal)")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.appSuccess)
                        }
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

    private var legacyWeeklyRedeemedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "gift.fill")
                    .foregroundStyle(Color.appPrimary)
                Text("本週已兌換的獎勵")
                    .font(.headline)
                Spacer()
                HStack(spacing: 2) {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(Color.starGold)
                    Text("-\(weeklySpentTotal)")
                        .font(.subheadline)
                        .fontWeight(.bold)
                        .foregroundStyle(Color.appPrimary)
                }
            }

            VStack(spacing: 10) {
                ForEach(weeklyRedemptions, id: \.id) { redemption in
                    HStack(spacing: 12) {
                        // 1.17 行為修正：獎勵圖示走 storedSymbol（`ferriswheel` 這類已失效的名稱畫替代符號）。
                        Image(storedSymbol: redemption.rewardIcon)
                            .font(.title3)
                            .foregroundStyle(Color.appPrimary)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle().fill(Color.appPrimary.opacity(0.12))
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(redemption.rewardTitle)
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text(redemption.requestedAt.relativeString)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.starGold)
                            Text("-\(redemption.pointsSpent)")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.appPrimary)
                        }
                    }
                    if redemption.id != weeklyRedemptions.last?.id {
                        Divider()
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

    /// 1.16 的「星星還不夠」提示：−1° 傾斜卡、奶油色星寶、手寫字。
    private func legacyInsufficientStarsToast(for reward: Reward) -> some View {
        VStack {
            Spacer()
            DoodleCard(tilt: -1) {
                HStack(spacing: 12) {
                    MascotView(mood: .happy, size: 46, accent: Color.doodleCreamDeep)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("星星還不夠喔！")
                            .font(.doodleHandwrite(17))
                            .foregroundStyle(Color.doodleInk)
                        Text("再存 \(reward.cost - balance) 顆就可以換「\(reward.title)」了！")
                            .font(.doodleBody(13))
                            .foregroundStyle(Color.doodleInkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.2)) { insufficientReward = nil }
        }
        .allowsHitTesting(true)
    }
}

// MARK: - 兩條 body 共用的外殼

/// 左上回選人頁、右上兌換紀錄、儲存失敗（可重試）與兌換確認兩個 alert、進頁時的全勤加星。
/// 1.16 與 1.17 只差兌換紀錄圖示的顏色（`historyTint`：1.16 是 `Color.appPrimary`，B／C 是
/// `tokens.inkSoft`），所以 `legacyBody` 與 `styledBody` 都掛同一個修飾器。兩處存檔都走
/// 1.17 的 `StarEventRecorder` commit／discard／rollback，塗鴉路也不再用 1.16 的裸 `save()`。
private struct ShopChrome: ViewModifier {
    let historyTint: Color
    let child: UserProfile?
    let family: Family?
    @Binding var saveError: String?
    @Binding var showRedeemConfirm: Bool
    let selectedReward: Reward?
    let redeem: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        appState.logout()
                    } label: {
                        Image(systemName: "house.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        RedemptionHistoryView(childFilter: child)
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(historyTint)
                    }
                }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("重試") {
                    // 1.17：重試走的是和第一次存檔同一條路——成功才 commit，失敗就 discard。
                    // 裸 `save()` 會讓星星落地而事件留在 `p` 永遠送不出去，下一輪重算再把它抹掉（F2）。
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
            .task {
                // Proactively award the daily-completion bonus if all tasks
                // are done today and the bonus hasn't been issued yet.
                // checkDailyBonus is idempotent (deduplicates on lastDailyBonusDate),
                // so calling it here is always safe.
                if let c = child, let fam = family {
                    let bonus = PointsService.checkDailyBonus(for: c, family: fam)
                    if bonus > 0 {
                        // 1.17：存檔成功才把全勤事件標成已確認；存檔失敗就整個丟掉
                        // （事件送出去、動作卻沒發生＝幽靈加星）。
                        do {
                            try modelContext.save()
                            StarEventRecorder.shared.commit()
                        } catch {
                            StarEventRecorder.shared.discard()
                            // 開關關閉時這裡是 1.16 的 `try? modelContext.save()`：
                            // 靜默忽略、記憶體變更留著。rollback 只在有記錄事件時才做。
                            if StarEventRecorder.shared.isRecording { modelContext.rollback() }
                        }
                    } else if StarEventRecorder.shared.transactionFailed {
                        StarEventRecorder.shared.discard()
                    }
                }
            }
            .alert("確定要兌換嗎？", isPresented: $showRedeemConfirm) {
                Button("兌換") { redeem() }
                Button("取消", role: .cancel) { }
            } message: {
                if let reward = selectedReward {
                    Text("使用 \(reward.cost) 顆星星兌換「\(reward.title)」")
                }
            }
    }
}

/// 獎勵卡（DESIGN_1.17_STYLES.md §3.1「RewardCardView」）。
///
/// 三種狀態都靠底色＋框線樣式＋底部元件區分，**不再用半透明**（1.16 的
/// `opacity(0.55)` 只留在塗鴉路的 `LegacyRewardCardView`）；買不起的卡仍可點，
/// 點了給「還差 N 顆」提示（S2.2.4）。
/// - B 糖果貼紙：卡片依清單順序輪替四個糖果色＋4pt 白邊；白色圖示圓、白色價格膠囊、
///   白色「我要換」膠囊鈕；已申請＝天空藍卡＋白色虛線等待膠囊；不足＝白色進度格。
/// - C 清爽繪本：白卡＋1.5pt 邊；64pt 淡色圖示框（價格標疊右上角）、外框「我要換」鈕；
///   已申請＝暖黃虛線卡＋淡黃等待膠囊；不足＝`hero` 底進度格。
struct RewardCardView: View {
    let reward: Reward
    /// 卡片色輪替用的順序（B 的糖果色、C 的圖示框淡底）。
    let index: Int
    let canAfford: Bool
    /// 目前星星數 —— 買不起時畫「還差 N 顆」的進度。
    let balance: Int
    /// 已申請、等家長確認。
    let isPending: Bool
    let onTap: () -> Void

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var candy: Bool { visualStyle == .candy }
    private var remaining: Int { max(0, reward.cost - balance) }
    private var fillRatio: Double {
        reward.cost > 0 ? min(1, Double(balance) / Double(reward.cost)) : 1
    }

    /// 已申請、等家長確認的卡不再轉發點擊（擋重複申請）；畫面照舊（B／C 本來就畫
    /// 「等爸媽確認」膠囊）。1.16 塗鴉卡（`LegacyRewardCardView`）用同一條規則。
    nonisolated static func forwardsTap(isPending: Bool) -> Bool {
        !isPending
    }

    var body: some View {
        Button {
            if Self.forwardsTap(isPending: isPending) { onTap() }
        } label: {
            VStack(alignment: .leading, spacing: candy ? 6 : 8) {
                iconRow
                Text(reward.title)
                    .font(.styleTitle(candy ? 17 : 16))
                    .foregroundStyle(tokens.ink)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, candy ? 0 : 4)
                Spacer(minLength: 4)
                footer
            }
            .padding(candy ? 10 : 8)
            .padding(.bottom, candy ? 0 : 2)
            .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
            .doodleCardStyle(
                background: cardFill,
                cornerRadius: candy ? 26 : 24,
                shadowLarge: true,
                border: cardBorder,
                flat: !candy && isPending,
                borderDash: !candy && isPending
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var cardFill: Color {
        if candy { return isPending ? tokens.reviewFill : tokens.rewardAccent(index) }
        return tokens.surface
    }

    private var cardBorder: Color? {
        if candy { return nil }
        return isPending ? Color(hex: "F2C766") : nil
    }

    /// B：52pt 白圓＋右上白色價格膠囊；C：64pt 高的淡色圖示框，價格標疊在右上角。
    @ViewBuilder
    private var iconRow: some View {
        if candy {
            HStack(alignment: .top) {
                Image(storedSymbol: reward.iconName)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(tokens.ink)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(tokens.surface))
                Spacer(minLength: 4)
                pricePill
            }
        } else {
            ZStack(alignment: .topTrailing) {
                Image(storedSymbol: reward.iconName)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(tokens.rewardAccentInk(index))
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(tokens.rewardAccent(index))
                    )
                pricePill
                    .padding(6)
            }
        }
    }

    private var pricePill: some View {
        HStack(spacing: 3) {
            StyleStar(size: candy ? 15 : 13)
            Text("\(reward.cost)")
                .font(.styleNumber(candy ? 18 : 15))
                .foregroundStyle(candy ? tokens.ink : tokens.starPillText)
        }
        .padding(.leading, candy ? 7 : 6)
        .padding(.trailing, candy ? 10 : 8)
        .padding(.vertical, candy ? 3 : 2)
        .background(Capsule().fill(tokens.surface))
        .fixedSize()
    }

    @ViewBuilder
    private var footer: some View {
        if isPending {
            waitingPill
        } else if canAfford {
            redeemButton
        } else {
            shortfallTile
        }
    }

    /// 已申請：B 白色 3pt 虛線膠囊＋`#D4F1FF` 底；C `#FFF4D6` 膠囊。
    private var waitingPill: some View {
        HStack(spacing: 6) {
            Image(systemName: "hourglass")
                .font(.system(size: 14, weight: .heavy))
            Text("等爸媽確認")
                .font(.styleTitle(15))
        }
        .foregroundStyle(candy ? tokens.ink : tokens.reviewText)
        .frame(maxWidth: .infinity)
        .frame(height: candy ? 46 : 44)
        .background(
            Capsule().fill(candy ? Color(hex: "D4F1FF") : Color(hex: "FFF4D6"))
        )
        .overlay(
            Capsule().strokeBorder(
                candy ? Color.white : Color.clear,
                style: StrokeStyle(lineWidth: 3, dash: candy ? [7, 5] : [])
            )
        )
    }

    /// 可兌換：B 白色膠囊鈕；C 白底＋2.5pt 按鈕色框、文字色字。
    private var redeemButton: some View {
        HStack(spacing: 6) {
            Image(systemName: "gift.fill")
                .font(.system(size: 14, weight: .heavy))
            Text("我要換")
                .font(.styleTitle(candy ? 17 : 16))
        }
        .foregroundStyle(candy ? tokens.ink : tokens.text)
        .frame(maxWidth: .infinity)
        .frame(height: candy ? 46 : 44)
        .background(
            Capsule()
                .fill(tokens.surface)
                .shadow(color: tokens.shadowTint.opacity(candy ? 0.30 : 0.14),
                        radius: 5, x: 0, y: 4)
        )
        .overlay(
            Capsule().strokeBorder(candy ? Color.clear : tokens.button, lineWidth: candy ? 0 : 2.5)
        )
    }

    /// 星星不足：底部改成「還差 N 顆」＋進度條（取代 1.16 的半透明整張卡）。
    private var shortfallTile: some View {
        VStack(spacing: 5) {
            HStack {
                Text("還差 \(remaining) 顆")
                    .font(.styleTitle(candy ? 15 : 14))
                    .foregroundStyle(candy ? tokens.ink : tokens.text)
                Spacer(minLength: 4)
                Text(verbatim: "\(balance)/\(reward.cost)")
                    .font(.styleNumber(candy ? 13 : 12))
                    .foregroundStyle(tokens.inkSoft)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(candy ? tokens.ringTrack : tokens.track)
                    Capsule()
                        .fill(candy ? tokens.ringStrong : tokens.vivid)
                        .frame(width: max(0, geo.size.width * fillRatio))
                }
            }
            .frame(height: 8)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .frame(height: candy ? 46 : 44)
        .background(
            RoundedRectangle(cornerRadius: candy ? 18 : 16, style: .continuous)
                .fill(candy ? tokens.surface : tokens.hero)
        )
    }

    private var accessibilityText: Text {
        Self.accessibilityText(reward: reward, balance: balance, canAfford: canAfford, isPending: isPending)
    }

    /// 三態朗讀文字（1.17 行為修正）：B／C 卡與 1.16 塗鴉卡（`LegacyRewardCardView`）共用，
    /// 不影響畫面。
    static func accessibilityText(reward: Reward, balance: Int, canAfford: Bool, isPending: Bool) -> Text {
        if isPending {
            return Text("\(reward.title)・等爸媽確認")
        }
        if canAfford {
            return Text("我要換：\(reward.title)，用 \(reward.cost) 顆星")
        }
        return Text("\(reward.title)・還差 \(max(0, reward.cost - balance)) 顆")
    }
}

/// 1.16（970e021）的獎勵卡原樣：可換＝粉色卡轉 −1.5°，買不起＝奶油色卡轉 +1.5° 且整張
/// 0.55 半透明（仍可點，點了給「再存 N 顆」提示）；墨框圖示圓、墨框價格膠囊、手寫字。
/// 只給 `legacyBody`；`RewardCardView` 是 1.17 B／C 的重寫版，兩者互不影響。
///
/// 接上的 1.17 行為修正（畫面不動）：圖示走 `Image(storedSymbol:)`；已申請（`isPending`）
/// 照 1.16 不畫標記、但點了不再轉發（擋重複申請）；整張卡合併成一個 VoiceOver 元素，
/// 三態文字和 B／C 卡相同。
struct LegacyRewardCardView: View {
    let reward: Reward
    let canAfford: Bool
    /// 目前星星數 —— 只用在朗讀文字「還差 N 顆」。
    let balance: Int
    /// 已申請、等家長確認：畫面不變，點擊不轉發。
    let isPending: Bool
    let onTap: () -> Void
    @Environment(\.doodleTheme) private var theme

    private var accent: Color {
        canAfford ? theme.pink : theme.creamDeep
    }

    /// 已申請的卡不再轉發點擊（擋重複申請）。和 B／C 卡同一條規則，抽成純函數讓測試鎖住。
    nonisolated static func forwardsTap(isPending: Bool) -> Bool {
        RewardCardView.forwardsTap(isPending: isPending)
    }

    var body: some View {
        Button {
            if Self.forwardsTap(isPending: isPending) { onTap() }
        } label: {
            DoodleCard(background: accent, tilt: canAfford ? -1.5 : 1.5) {
                VStack(spacing: 10) {
                    Image(storedSymbol: reward.iconName)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(theme.ink)
                        .padding(10)
                        .background(Circle().fill(theme.paper))
                        .overlay(Circle().stroke(theme.ink, lineWidth: 2.5))

                    Text(reward.title)
                        .font(.doodleHandwrite(16))
                        .foregroundStyle(theme.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(theme.gold)
                        Text("\(reward.cost)")
                            .font(.doodleHandwrite(16))
                            .foregroundStyle(theme.ink)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(theme.paper))
                    .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
                }
                .frame(maxWidth: .infinity)
                .padding(14)
            }
        }
        .buttonStyle(.plain)
        // S2.2.4: unaffordable cards stay TAPPABLE — the tap explains what's
        // missing (toast + haptic) instead of silently ignoring the kid.
        .opacity(canAfford ? 1.0 : 0.55)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(RewardCardView.accessibilityText(
            reward: reward, balance: balance, canAfford: canAfford, isPending: isPending
        ))
    }
}
