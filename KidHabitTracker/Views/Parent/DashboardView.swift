import SwiftUI
import SwiftData

struct DashboardView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Query private var allProfiles: [UserProfile]
    @Query private var allTaskInstances: [TaskInstance]
    @Query(sort: \RewardRedemption.requestedAt, order: .reverse)
    private var allRedemptions: [RewardRedemption]
    /// 1.15 旅行回憶：家庭層級的旅行（入口卡的迷你地圖與合計）。
    @Query(sort: \TravelTrip.startDate, order: .reverse)
    private var trips: [TravelTrip]

    #if DEBUG
    /// Drives the S4 smoke-test deep link ("-screenshotTab=growth").
    @State private var screenshotPushGrowth = false
    /// 1.15: "-screenshotTab=travel" lands directly on TravelMemoryView.
    @State private var screenshotPushTravel = false
    #endif

    /// Non-nil presents the agreement sheet for that child (1.9 約定).
    @State private var agreementChild: UserProfile?
    /// WP2：另一台裝置刪除、等這台家長決定的小孩（PendingChildDeletions）。
    @AppStorage(PendingChildDeletions.key) private var pendingChildDeletionsRaw = ""

    private var hiddenChildIds: Set<UUID> {
        PendingChildDeletions.parse(pendingChildDeletionsRaw)
    }

    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }.excludingPendingDeletion(pendingChildDeletionsRaw)
    }

    /// WP2：總覽頂端的決定卡——只列 store 裡還在的小孩。
    private var childrenAwaitingDeletionDecision: [UserProfile] {
        let hidden = hiddenChildIds
        guard !hidden.isEmpty else { return [] }
        return allProfiles
            .filter { $0.role == .child && hidden.contains($0.id) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    private var pendingApprovals: [TaskInstance] {
        let hidden = hiddenChildIds
        return allTaskInstances.filter { instance in
            instance.status == .submitted && !(instance.owningChild.map { hidden.contains($0.id) } ?? false)
        }
    }

    private var pendingRedemptions: [RewardRedemption] {
        let hidden = hiddenChildIds
        return allRedemptions.filter { redemption in
            redemption.status == .requested && !(redemption.redeemedBy.map { hidden.contains($0.id) } ?? false)
        }
    }

    private var recentRedemptions: [RewardRedemption] {
        Array(allRedemptions.prefix(10))
    }

    /// S2.2.1: true when the ModelContainer factory recorded a CloudKit init
    /// failure and silently fell back to a local-only store — the one state
    /// where the user thinks they're synced but aren't. Deliberate local
    /// mode (simulator default, user-disabled toggle) writes no error key
    /// and shows no banner.
    private var cloudKitFellBack: Bool {
        UserDefaults.standard.string(forKey: KidHabitTrackerApp.cloudKitInitErrorKey) != nil
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(spacing: 18) {
                    // CloudKit silently degraded to local-only — persistent
                    // until the underlying init failure is resolved.
                    if cloudKitFellBack {
                        cloudKitFallbackBanner
                    }

                    // WP2：另一台裝置刪除的小孩，等這台家長決定（刪除／保留）。
                    ForEach(childrenAwaitingDeletionDecision, id: \.id) { child in
                        PendingChildDeletionCard(child: child)
                    }

                    // Pending approvals banner
                    if !pendingApprovals.isEmpty {
                        pendingBanner
                    }

                    // Pending redemption banner
                    if !pendingRedemptions.isEmpty {
                        pendingRedemptionBanner
                    }

                    // Children progress
                    ForEach(children, id: \.id) { child in
                        childProgressCard(child)
                    }

                    // Weekly summary
                    weeklySummaryCard

                    // Growth tracking (S3.4.1)
                    growthCard

                    // Travel memories (1.15 旅行回憶)
                    travelCard
                        .id("travelCard")

                    // Agreements (1.9 約定機制)
                    agreementCard

                    // Monthly history (with year+month picker)
                    monthlyHistoryCard

                    // Redemption history
                    redemptionHistorySection
                        .id("redemptionHistory")
                }
                .padding(20)
            }
            .background { DoodlePaperBackground() }
            .navigationTitle("家長管理台")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    DoodleNavCircleButton(systemName: "arrow.left", accessibility: String(localized: "離開家長模式")) {
                        appState.logout()
                    }
                }
                ToolbarItem(placement: .principal) {
                    Text("家長管理台")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
            }
            // Agreement sheet (1.9): themed with the RECORDED child's palette
            // so chips/CTA/makeup accents follow the kid's personal colors —
            // the parent's own palette elsewhere is untouched.
            // 1.17：風格仍是家長自己的（\.visualStyle 不換），只換主題色；
            // doodleTheme 與 styleTokens 一起換，元件拿到的色票才一致。
            .sheet(item: $agreementChild) { child in
                let childPalette = ThemeManager.storedPalette(forOwnerID: child.id.uuidString)
                AgreementSheetView(child: child)
                    .environment(
                        \.doodleTheme,
                        DoodleTheme.resolve(style: visualStyle, palette: childPalette)
                    )
                    .environment(
                        \.styleTokens,
                        StyleTokens.resolve(style: visualStyle, palette: childPalette)
                    )
                    .environment(
                        \.doodlePalette,
                        ThemeManager.storedPalette(forOwnerID: child.id.uuidString)
                    )
            }
            #if DEBUG
            // S4 smoke-test hook (an extension of -screenshotMode):
            // launching with "-screenshotTab=growth" lands directly on
            // GrowthTrackingView, because `simctl` can screenshot but not
            // tap. DEBUG-only launch argument — zero release impact.
            .navigationDestination(isPresented: $screenshotPushGrowth) {
                // 固定開大的孩子（@Query 未排序，children.first 每次重裝可能不同）
                GrowthTrackingView(initialChild: children.first(where: { $0.name == DataSeeder.demoElderChildName }))
            }
            .navigationDestination(isPresented: $screenshotPushTravel) {
                TravelMemoryView()
            }
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   ProcessInfo.processInfo.arguments.contains("-screenshotTab=growth") {
                    screenshotPushGrowth = true
                }
                // 1.15 旅行回憶：同一家族的鉤子，直接落在 TravelMemoryView
                // （再由它讀 -screenshotTravel=… 決定分頁／sheet）。
                if ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   ProcessInfo.processInfo.arguments.contains("-screenshotTab=travel") {
                    screenshotPushTravel = true
                }
                // 約定 sheet 驗證鉤子：-screenshotAgreement=sheet 直接打開
                // 第一位小孩的約定 sheet（simctl 可截圖但不能點）。
                if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-screenshotAgreement=sheet") }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        agreementChild = children.first
                    }
                }
                // Same family of hooks: "-screenshotScroll=bottom" scrolls to
                // the last dashboard card so captures can verify the lower
                // half (simctl can screenshot but not scroll).
                if ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   ProcessInfo.processInfo.arguments.contains("-screenshotScroll=bottom") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        scrollProxy.scrollTo("redemptionHistory", anchor: .bottom)
                    }
                }
                // 1.15: "-screenshotScroll=travel" centres the travel entry
                // card so the mini map snapshot can be captured whole.
                if ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   ProcessInfo.processInfo.arguments.contains("-screenshotScroll=travel") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        scrollProxy.scrollTo("travelCard", anchor: .center)
                    }
                }
            }
            #endif
            }
        }
    }

    private var cloudKitFallbackBanner: some View {
        Button {
            // Settings tab hosts the iCloud diagnostics block.
            appState.selectedParentTab = 4
        } label: {
            bannerContent(
                icon: "icloud.slash.fill",
                title: String(localized: "iCloud 同步未啟用"),
                subtitle: String(localized: "資料目前僅存在本機——點我看原因"),
                tint: theme.red
            )
        }
        .buttonStyle(.plain)
    }

    private var pendingBanner: some View {
        Button {
            appState.selectedParentTab = 1
        } label: {
            bannerContent(
                icon: "bell.badge.fill",
                title: String(localized: "\(pendingApprovals.count) 個任務等待審核"),
                subtitle: String(localized: "點擊前往審核頁面"),
                tint: theme.orange
            )
        }
        .buttonStyle(.plain)
    }

    private var pendingRedemptionBanner: some View {
        Button {
            // Rewards tab is index 3 (Dashboard, Approval, Tasks, Rewards, Settings)
            appState.selectedParentTab = 3
        } label: {
            bannerContent(
                icon: "gift.fill",
                title: String(localized: "\(pendingRedemptions.count) 個獎勵兌換待處理"),
                subtitle: String(localized: "點擊前往獎勵管理"),
                tint: theme.primary
            )
        }
        .buttonStyle(.plain)
    }

    /// Doodle banner card: the semantic hue (danger red / warning orange /
    /// primary) becomes the card fill, with ink text and a white icon stamp.
    /// The hue carries meaning, so classic keeps it as the card fill too
    /// (the pastels read like native tinted banners).
    private func bannerContent(icon: String, title: String, subtitle: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            DoodleIconBadge(systemName: icon, tint: theme.ink, fill: .white.opacity(0.75), size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .parentFont(.doodleHandwrite(17))
                    .parentInk()
                Text(subtitle)
                    .parentFont(.doodleBody(13))
                    .parentInk(0.72)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .parentInk(0.7)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: tint, classicBackground: tint)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    private func childProgressCard(_ child: UserProfile) -> some View {
        let tasks = TaskSchedulerService.todaysTasks(for: child)
        let completed = tasks.filter { $0.status == .approved }.count
        let submitted = tasks.filter { $0.status == .submitted }.count
        let total = tasks.count
        let progress = total > 0 ? Double(completed) / Double(total) : 0
        let streak = child.streakRecord?.effectiveStreak ?? 0
        // 1.11 匯出批：日記篇數小計數（有日記才顯示；點擊不做事 V1）。
        let diaryCount = child.diaryEntries?.count ?? 0

        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                AvatarView(name: child.name, iconName: child.avatarName, size: 40, showLabel: false, imageData: child.avatarImageData)
                VStack(alignment: .leading, spacing: 2) {
                    Text(child.name)
                        .parentFont(.doodleHandwrite(18))
                        .parentInk()
                    Text("\(child.levelName) · \(child.currentStars) 星")
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                        // 1.17：B／C 的 SF Rounded 比手寫字寬，右邊兩顆膠囊並排時
                        // 「星」會被擠到第二行；只在非經典簡約時限一行、允許縮小。
                        .lineLimit(parentStyle == .classic ? nil : 1)
                        .minimumScaleFactor(parentStyle == .classic ? 1 : 0.8)
                }
                Spacer()
                if diaryCount > 0 {
                    // fixedSize：兩個 pill 並排時 HStack 壓縮的是這顆
                    // （streak pill 文字短壓不到），別讓「日記 N 篇」折行。
                    DoodlePill(
                        label: String(localized: "日記 \(diaryCount) 篇"),
                        icon: "book.fill",
                        fill: theme.blue
                    )
                    .fixedSize()
                }
                if streak > 0 {
                    // 連續天數：7 天以上升級成紅色火焰（同舊版語意）
                    DoodlePill(
                        label: "\(streak)",
                        icon: "flame.fill",
                        fill: streak >= 7 ? theme.red : theme.orange
                    )
                }
            }

            // Progress ring + counts
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(theme.ink.opacity(0.15), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    Circle()
                        .trim(from: 0, to: max(0, min(1, progress)))
                        .stroke(theme.green, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(completed)/\(total)")
                        .parentFont(.doodleHandwrite(12))
                        .parentInk()
                }
                .frame(width: 44, height: 44)

                Text("已通過 \(completed) · 待審核 \(submitted) · 共 \(total)")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                Spacer()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .doodleCardStyle(background: theme.cream)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    /// S3.4.1: per-child latest measurement + height percentile chip; each
    /// row links into GrowthTrackingView pre-selected on that child.
    /// Doodle-styled (方案 A) so the entry card matches the growth page.
    private var growthCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if parentStyle == .classic {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.headline)
                        .foregroundStyle(theme.primaryText)
                } else {
                    StarShape()
                        .fill(theme.starIcon)
                        .overlay(
                            StarShape().stroke(theme.ink, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                        )
                        .frame(width: 26, height: 26)
                        .rotationEffect(.degrees(-8))
                }
                Text("成長紀錄")
                    .parentFont(.doodleTitle(18))
                    .parentInk()
                Spacer()
            }
            VStack(spacing: 10) {
                ForEach(children, id: \.id) { child in
                    NavigationLink {
                        GrowthTrackingView(initialChild: child)
                    } label: {
                        GrowthDashboardRow(child: child)
                    }
                    .buttonStyle(.plain)
                    if child.id != children.last?.id {
                        growthRowDivider
                    }
                }
            }
        }
        .padding()
        .doodleCardStyle(background: theme.cream)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    /// 1.15 旅行回憶 entry card (Dashboard artboard): title row with a map
    /// icon badge, then one NavigationLink covering the mini map snapshot,
    /// the family-level totals ("我們家去過 N 個國家／地區・M 個地方"), the
    /// latest trip line, the flag row and a chevron. No trips: a single
    /// invitation line ("還沒有旅行回憶，來加第一趟吧") + chevron.
    private var travelCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if parentStyle == .classic {
                    Image(systemName: "map.fill")
                        .font(.headline)
                        .foregroundStyle(theme.primaryText)
                } else {
                    DoodleIconBadge(systemName: "map.fill", tint: theme.ink, fill: theme.creamDeep)
                        .rotationEffect(.degrees(-6))
                }
                Text("旅行回憶")
                    .parentFont(.doodleTitle(18))
                    .parentInk()
                Spacer()
            }
            // VoiceOver：不覆寫 label，讓「我們家去過 N 個國家／地區・M 個地方」
            //「最近一趟…」與國旗（各旗有 localizedString(forRegionCode:) 標籤）
            // 合併朗讀；「打開旅行回憶」只當 hint。
            NavigationLink {
                TravelMemoryView()
            } label: {
                TravelDashboardEntry(trips: trips)
            }
            .buttonStyle(.plain)
            .accessibilityHint("打開旅行回憶")
        }
        .padding()
        .doodleCardStyle(background: theme.paper)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    @ViewBuilder
    private var growthRowDivider: some View {
        if parentStyle == .classic {
            Divider()
        } else {
            GrowthDashDividerLine()
                .stroke(theme.ink.opacity(0.22), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
                .frame(height: 1.5)
        }
    }

    /// 1.9 約定機制 entry: one row per child (same pattern as the growth
    /// card) opening the agreement sheet in that child's palette.
    private var agreementCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if parentStyle == .classic {
                    Image(systemName: "hands.clap.fill")
                        .font(.headline)
                        .foregroundStyle(theme.primaryText)
                } else {
                    Text("🤝")
                        .font(.system(size: 22))
                        .rotationEffect(.degrees(-6))
                }
                Text("約定")
                    .parentFont(.doodleTitle(18))
                    .parentInk()
                Spacer()
            }
            VStack(spacing: 10) {
                ForEach(children, id: \.id) { child in
                    Button {
                        agreementChild = child
                    } label: {
                        AgreementDashboardRow(child: child)
                    }
                    .buttonStyle(.plain)
                    if child.id != children.last?.id {
                        growthRowDivider
                    }
                }
            }
        }
        .padding()
        .doodleCardStyle(background: theme.cream)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    private var monthlyHistoryCard: some View {
        NavigationLink {
            MonthlySummaryView(childFilter: nil)
        } label: {
            HStack(spacing: 12) {
                DoodleIconBadge(systemName: "calendar", tint: theme.ink, fill: theme.creamDeep, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("月曆紀錄")
                        .parentFont(.doodleHandwrite(17))
                        .parentInk()
                    Text("挑選任一年某月，查看該月所有活動")
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .parentInkSoft(0.7)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(background: theme.paper)
            .padding(.trailing, DoodleTokens.shadowOffset.width)
            .padding(.bottom, DoodleTokens.shadowOffset.height)
        }
        .buttonStyle(.plain)
    }

    private var weeklySummaryCard: some View {
        NavigationLink {
            WeeklySummaryView(childFilter: nil)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("本週概況")
                        .parentFont(.doodleTitle(18))
                        .parentInk()
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .parentInkSoft(0.7)
                }

                HStack(spacing: 16) {
                    SummaryStatView(
                        label: String(localized: "總完成"),
                        value: "\(weeklyCompletedCount)",
                        icon: "checkmark.circle.fill",
                        color: theme.green
                    )
                    SummaryStatView(
                        label: String(localized: "總兌換"),
                        value: "\(weeklyRedemptionCount)",
                        icon: "gift.fill",
                        color: theme.primary
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(background: theme.paper)
            .padding(.trailing, DoodleTokens.shadowOffset.width)
            .padding(.bottom, DoodleTokens.shadowOffset.height)
        }
        .buttonStyle(.plain)
    }

    private var redemptionHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("兌換紀錄")
                    .parentFont(.doodleTitle(18))
                    .parentInk()
                Spacer()
                if !allRedemptions.isEmpty {
                    NavigationLink {
                        RedemptionHistoryView(childFilter: nil)
                    } label: {
                        DoodlePill(label: String(localized: "全部"), fill: theme.creamDeep, font: .doodleHandwrite(13))
                    }
                    .buttonStyle(.plain)
                }
            }

            if recentRedemptions.isEmpty {
                Text("還沒有兌換紀錄")
                    .parentFont(.doodleBody(14))
                    .parentInkSoft()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                VStack(spacing: 10) {
                    ForEach(recentRedemptions, id: \.id) { redemption in
                        DoodleRedemptionRow(redemption: redemption)
                        if redemption.id != recentRedemptions.last?.id {
                            DoodleDashedLine()
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
    }

    // 1.13 (#3)：與 WeeklySummaryView 共用同一個計算函式與時間窗（今天 00:00
    // 往前 7 天）。以前這裡只走 child.assignments→instances 且用 Date()-7 天，
    // 補救任務（掛在 makeupInstances）被漏掉、起點也和明細頁差一段。
    private var weeklyCompletedCount: Int {
        ActivitySummary.approvedTasks(in: allTaskInstances, from: ActivitySummary.weekStart()).count
    }

    private var weeklyRedemptionCount: Int {
        ActivitySummary.approvedRedemptions(in: allRedemptions, from: ActivitySummary.weekStart()).count
    }
}

/// Straight horizontal line — stroked with a dash pattern it becomes the
/// hand-drawn divider inside the doodle growth card.
private struct GrowthDashDividerLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.width, y: rect.midY))
        return p
    }
}

/// One child's line inside the dashboard agreement card (1.9): pending
/// agreement count / redeemed summary, plus a chip when a makeup task is
/// still open.
private struct AgreementDashboardRow: View {
    let child: UserProfile

    @Environment(\.doodleTheme) private var theme

    private var records: [PenaltyRecord] { child.penaltyRecords ?? [] }

    private var activeRecords: [PenaltyRecord] {
        records.filter { $0.statusEnum == .active }
    }

    private var pendingMakeupCount: Int {
        activeRecords.filter { $0.makeupInstanceId != nil }.count
    }

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(
                name: child.name, iconName: child.avatarName,
                size: 32, showLabel: false, imageData: child.avatarImageData
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(child.name)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                Text(subtitle)
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
            }
            Spacer()
            if pendingMakeupCount > 0 {
                DoodleStickerChip(
                    text: String(localized: "補救中 \(pendingMakeupCount)"),
                    fill: theme.lime,
                    textColor: theme.ink,
                    tilt: -1.2,
                    font: .doodleHandwrite(13)
                )
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .parentInkSoft(0.7)
        }
    }

    private var subtitle: String {
        if records.isEmpty { return String(localized: "記錄一個新約定") }
        if activeRecords.isEmpty { return String(localized: "沒有進行中的約定") }
        return String(localized: "進行中的約定 \(activeRecords.count) 筆")
    }
}

/// One child's line inside the dashboard growth card: latest height/weight,
/// measurement date, and a WHO height-percentile chip (needs gender+birth).
private struct GrowthDashboardRow: View {
    let child: UserProfile

    /// 1.13: deterministic order (date → updatedAt → id, same as the growth
    /// page), and everything on the row — values, date, percentile — comes
    /// from this one record, so the date never carries an older record's
    /// numbers. A value it lacks prints "身高 —" / "體重 —".
    private var latestRecord: GrowthRecord? {
        GrowthMath.chronological(child.growthRecords ?? []).last
    }

    private var heightPercentile: Double? {
        guard let gender = child.genderEnum,
              let birthDate = child.birthDate,
              let record = latestRecord,
              let height = record.heightCm,
              let ageDays = record.ageDays(birthDate: birthDate)
        else { return nil }
        return GrowthStandardsService.percentile(
            kind: .height, value: height, ageDays: ageDays, gender: gender
        )
    }

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(
                name: child.name, iconName: child.avatarName,
                size: 32, showLabel: false, imageData: child.avatarImageData
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(child.name)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                subtitle
            }
            Spacer()
            if let p = heightPercentile {
                DoodleStickerChip(
                    text: String(localized: "身高 \(GrowthMath.percentileLabel(p))"),
                    tilt: -1.2,
                    font: .doodleHandwrite(13)
                )
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .parentInkSoft(0.7)
        }
    }

    @ViewBuilder
    private var subtitle: some View {
        if latestRecord == nil {
            Text("尚未有紀錄")
                .parentFont(.doodleBody(13))
                .parentInkSoft()
        } else {
            Text(measurementSummary)
                .parentFont(.doodleBody(13))
                .parentInkSoft()
        }
    }

    private var measurementSummary: String {
        guard let record = latestRecord else { return "" }
        let height = record.heightCm.map { String(format: "%.1f cm", $0) }
            ?? String(localized: "身高 —")
        let weight = record.weightKg.map { String(format: "%.1f kg", $0) }
            ?? String(localized: "體重 —")
        let values = "\(height)・\(weight)"
        return String(localized: "\(values)（\(record.date.formatted(date: .abbreviated, time: .omitted))）")
    }
}

/// 1.15 旅行回憶 entry body (everything under the title row is one link):
/// mini map snapshot + totals + latest trip + flags + chevron.
private struct TravelDashboardEntry: View {
    let trips: [TravelTrip]

    @Environment(\.doodleTheme) private var theme

    private var placeCount: Int { trips.reduce(0) { $0 + $1.placeCount } }
    private var countryCodes: [String] { TravelText.countryCodes(in: trips) }

    /// 「我們家去過 2 個國家／地區・8 個地方」；沒有國碼時只講地方數。
    private var summaryLine: String {
        if countryCodes.isEmpty {
            return String(localized: "我們家去過 \(placeCount) 個地方")
        }
        return String(localized: "我們家去過 \(countryCodes.count) 個國家／地區・\(placeCount) 個地方")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !trips.isEmpty {
                TravelMiniMapView(trips: trips)
            }
            // 國旗列＋chevron 只和總數那行並排；「最近一趟」獨占整行寬——
            // 經典風字型較寬，擠在國旗列左邊會被 lineLimit(1) 截成「2026 年…」。
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 12) {
                    if trips.isEmpty {
                        Text("還沒有旅行回憶，來加第一趟吧")
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                    } else {
                        Text(summaryLine)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            // 直接當 HStack 子項時，塗鴉手寫字型的兩行高度會被
                            // 提案高度砍成「…」；鎖直向 ideal 才會照寬度完整換行。
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if !countryCodes.isEmpty {
                        TravelFlagRow(countryCodes: Array(countryCodes.prefix(3)))
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .parentInkSoft(0.7)
                        .accessibilityHidden(true)
                }
                if !trips.isEmpty, let recent = TravelText.recentTripLine(in: trips) {
                    Text(recent)
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                        .lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

/// Doodle stat block: icon stamp + doodleDisplay number. `color` keeps the
/// semantic hue (success green / primary) as the stamp fill.
struct SummaryStatView: View {
    let label: String
    let value: String
    let icon: String
    let color: Color

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            DoodleIconBadge(systemName: icon, tint: theme.ink, fill: color, size: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text(value)
                    .parentFont(.doodleDisplay(24))
                    .parentInk()
                Text(label)
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Dashboard-local redemption row in the doodle language. The shared
/// RedemptionHistoryRow (used by the Weekly/Monthly/History pages, which are
/// out of this restyle's scope) stays untouched.
private struct DoodleRedemptionRow: View {
    let redemption: RewardRedemption

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            DoodleIconBadge(
                systemName: redemption.rewardIcon,
                tint: theme.ink,
                fill: statusFill.opacity(0.55),
                size: 34
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(redemption.rewardTitle)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                Text("\(redemption.childName) · \(dateLabel)")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 3) {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(theme.starIcon)
                    Text("\(redemption.pointsSpent)")
                        .parentFont(.doodleHandwrite(15))
                        .parentInk()
                }
                DoodleStickerChip(
                    text: statusLabel,
                    fill: statusFill,
                    textColor: theme.ink,
                    font: .doodleHandwrite(12)
                )
            }
        }
    }

    private var statusLabel: String {
        switch redemption.status {
        case .requested: return String(localized: "待處理")
        case .approved: return String(localized: "已兌換")
        case .denied: return String(localized: "已拒絕")
        }
    }

    /// Semantic pastels: pending orange / approved green / denied red.
    private var statusFill: Color {
        switch redemption.status {
        case .requested: return theme.orange
        case .approved: return theme.green
        case .denied: return theme.red
        }
    }

    private var dateLabel: String {
        // Locale-aware month/day + time (1.10): follows the user's locale
        // and 12/24-hour preference instead of the hard-coded "M/d HH:mm".
        let date = redemption.resolvedAt ?? redemption.requestedAt
        return date.formatted(
            .dateTime.month(.defaultDigits).day().hour().minute()
        )
    }
}
