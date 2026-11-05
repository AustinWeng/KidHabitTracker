import SwiftUI
import SwiftData

struct DashboardView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    // 1.17.0 (1)：卡片拆成檔案下方的 struct 子 View 後，父層 body 不再直接讀 `theme`／`tokens`。
    // 照舊宣告：主題色或風格切換時，總覽本身和拆之前同一個時機重畫。
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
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
    /// 1.17 §5.3：橫幅點進「最近刪除」（建立者路線）。
    @AppStorage("familyCode") private var familyCode = ""
    @State private var showRecentDeletions = false
    @State private var recentDeletionsModel: RecentDeletionsModel?

    private var syncService: CloudKitSyncService { .shared }

    private var hiddenChildIds: Set<UUID> {
        PendingChildDeletions.parse(pendingChildDeletionsRaw)
    }

    /// 1.17：依建立時間（同時間再比 id）固定順序，和選人畫面與其他列出小孩的畫面同一個排序
    ///（`sortedInFamilyOrder`）。`@Query` 本身沒有順序，以前每次重開總覽小孩卡的位置可能不同；
    /// 第 4 批改成兩欄格狀後更明顯。
    /// 「依家人順序、不排序不比較」——不照完成率排，也不加名次。
    /// 1.17.4：不屬於任何家庭的列（重複資料合併後等第二階段刪除的空列）不列。
    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child && $0.family != nil }
            .excludingPendingDeletion(pendingChildDeletionsRaw)
            .sortedInFamilyOrder()
    }

    /// WP2：總覽頂端的決定卡——只列 store 裡還在的小孩。
    private var childrenAwaitingDeletionDecision: [UserProfile] {
        let hidden = hiddenChildIds
        guard !hidden.isEmpty else { return [] }
        return allProfiles
            .filter { $0.role == .child && hidden.contains($0.id) }
            .sortedInFamilyOrder()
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
                // 1.17.0 (1) 真機主執行緒堆疊溢位（1 MB）：這裡每個項目都是獨立的 struct 子 View。
                // 以前卡片是 `some View` 計算屬性／函式，整張卡的 view 值與型別都攤進這個 closure
                //（Release 單一 frame 129 KB），現在只放各卡片 struct 的輸入值，卡片內容等 SwiftUI
                // 另外呼叫各自的 `body` 才產生。新增卡片也要寫成 struct——`@ViewBuilder` 函式或
                // `some View` 計算屬性的型別一樣會攤進來。
                VStack(spacing: 18) {
                    // CloudKit silently degraded to local-only — persistent
                    // until the underlying init failure is resolved.
                    if cloudKitFellBack {
                        CloudKitFallbackBanner()
                    }

                    // 1.17 §5.3／§5.4（建立者路線）：成員發起的新刪除（一次性）與延遲發布中的小孩。
                    if let banner = syncService.creatorNewDeletionBanner {
                        MemberDeletionBanner(banner: banner, onOpenRecentDeletions: { openRecentDeletions() })
                    }
                    ForEach(syncService.creatorHeldDeletions, id: \.childId) { held in
                        HeldDeletionBanner(
                            held: held,
                            childName: heldChildName(held),
                            hasLegacyDevice: hasLegacyDevice,
                            now: Date(),
                            onOpenRecentDeletions: { openRecentDeletions() }
                        )
                    }

                    // 1.17.4 D3：同一個家庭／同一個小孩在這台有多份（同一個 Apple ID 的另一台經 iCloud 帶來的）。
                    DuplicateMergeBanner()

                    // 1.17.5：主家庭內有重複的範本或獎勵（已經合併過的家庭）。
                    DuplicateCatalogBanner()

                    // PR7 §2：四種確認卡（舊版覆寫、無法解釋差異、舊世代事件、夾到 0）＋
                    // §4.6 重建資訊卡。開關關閉時資料來源全部是初始值 → 一張都不出現。
                    SyncConfirmationCardsView()

                    // WP2：另一台裝置刪除的小孩，等這台家長決定（刪除／保留）。
                    // PR7 §5.2：刪除紀錄查得到發起者暱稱時補「由 X 發起」（開關關閉時
                    // `creatorDeletionLog` 永遠空 → 行為不變）。
                    ForEach(childrenAwaitingDeletionDecision, id: \.id) { child in
                        PendingChildDeletionCard(
                            child: child,
                            initiatorLabel: RecentDeletionRows.initiatorLabel(
                                childId: child.id, in: syncService.creatorDeletionLog))
                    }

                    // 雙向開啟 G1：用家庭代碼加入的裝置等這台允許（名單上是 pending）。點了到「設定 → 家庭成員」。
                    // 開關關閉時 `creatorRoster` 永遠 nil（只有建立者路線會設）→ 一格都不長。
                    if let request = MemberJoinRequestSummary.pending(
                        in: syncService.creatorRoster,
                        queuedMemberIds: Set(syncService.pendingRosterDecisions.map(\.memberId))) {
                        MemberJoinRequestBanner(request: request)
                    }

                    // 1.17.1 第二輪（D）：成員裝置——建立家庭的裝置 7 天以上沒發布、這台還有星星在等它合併。
                    // 只有成員路線會設 `memberCreatorQuiet`（開關關閉時永遠 nil → 一格都不長）。
                    if let quiet = syncService.memberCreatorQuiet, quiet.showsBanner {
                        CreatorQuietBanner(quiet: quiet)
                    }

                    // Pending approvals banner
                    if !pendingApprovals.isEmpty {
                        PendingApprovalBanner(pendingCount: pendingApprovals.count)
                    }

                    // Pending redemption banner
                    if !pendingRedemptions.isEmpty {
                        PendingRedemptionBanner(pendingCount: pendingRedemptions.count)
                    }

                    // Children progress
                    ChildrenProgressSection(children: children, isStyled: isStyled)

                    // Weekly summary
                    WeeklySummaryCard(completed: weeklyCompletedCount, redeemed: weeklyRedemptionCount)

                    // Growth tracking (S3.4.1)
                    GrowthCard(children: children)
                        .id("growthCard")

                    // Travel memories (1.15 旅行回憶)
                    TravelCard(trips: trips)
                        .id("travelCard")

                    // Agreements (1.9 約定機制)
                    AgreementCard(children: children, agreementChild: $agreementChild)

                    // Monthly history (with year+month picker)
                    MonthlyHistoryCard()

                    // Redemption history
                    RedemptionHistorySection(
                        recentRedemptions: recentRedemptions,
                        allRedemptionsIsEmpty: allRedemptions.isEmpty
                    )
                    .id("redemptionHistory")
                }
                .padding(20)
            }
            .background { DoodlePaperBackground() }
            .navigationTitle("家長管理台")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                // 1.17（§3.1 126、132）：B／C 的返回鈕放右上白圓；經典簡約與
                // 1.16 手繪 A 維持左上，位置一格不動。
                ToolbarItem(placement: isStyled ? .topBarTrailing : .topBarLeading) {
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
            // 1.17 §5.3：橫幅 → 「最近刪除（30 天）」。
            .navigationDestination(isPresented: $showRecentDeletions) {
                if let recentDeletionsModel {
                    RecentDeletionsView(model: recentDeletionsModel)
                }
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
                // 1.17 §5.3／§5.4：-screenshotDeletionBanner 撥出「媽媽的 iPhone 刪除了 2 項」橫幅
                // 與「沛沛延遲發布中（剩 18 小時）」那一行（假狀態，不碰檔案）。
                if ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   ProcessInfo.processInfo.arguments.contains("-screenshotDeletionBanner") {
                    let mom = String(localized: "媽媽的 iPhone")
                    syncService.creatorNewDeletionBanner = DeletionBanner(byLabel: mom, count: 2, keys: [])
                    if let younger = children.first(where: { $0.name == DataSeeder.demoYoungerChildName }) {
                        let tombstoneAt = Date().addingTimeInterval(-6 * 3_600)
                        syncService.creatorHeldDeletions = [
                            HeldTombstone(childId: younger.id, tombstoneAt: tombstoneAt,
                                          heldUntil: tombstoneAt.addingTimeInterval(24 * 3_600),
                                          byMemberId: "_member_demo", byLabel: mom)
                        ]
                    }
                }
                // 雙向開啟 G1：-screenshotMemberRequestBanner 撥出「「媽媽的 iPhone」想同步修改」橫幅（假名單，不碰檔案）；
                // =two 是兩台的那一種；=open 再過一秒照點橫幅的同一條路切到「設定 → 家庭成員」
                // （simctl 截得到、點不到）。
                if ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-screenshotMemberRequestBanner") }) {
                    let now = Date()
                    var members: [FamilyRosterPayload.Member] = [
                        .init(memberId: "member-demo-pending", recordName: "demo-pending",
                              label: String(localized: "媽媽的 iPhone"), status: MemberRosterStatus.pending,
                              firstSeenAt: now.addingTimeInterval(-600))
                    ]
                    if arg.hasSuffix("=two") {
                        members.append(.init(memberId: "member-demo-pending-2", recordName: "demo-pending-2",
                                             label: "iPad mini", status: MemberRosterStatus.pending,
                                             firstSeenAt: now.addingTimeInterval(-300)))
                    }
                    syncService.twoWaySyncRoute = .creator
                    syncService.creatorRoster = FamilyRosterPayload(members: members)
                    if arg.hasSuffix("=open") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            MemberJoinRequestBanner.open(appState)
                        }
                    }
                }
                // 1.17 PR7 §2：-screenshotSyncCards=rebuilt|legacy|unexplained|oldgen|clamp
                // 撥出對應的確認卡（假狀態；UserDefaults 的兩個 store 先清再種，避免殘留互串）。
                if ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-screenshotSyncCards=") }) {
                    let kind = String(arg.dropFirst("-screenshotSyncCards=".count))
                    let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
                    let now = Date()
                    LegacyOverwriteStore.save(LegacyOverwriteStore.State(), code: code)
                    UnexplainedStarStore.clear(code: code)
                    let elder = children.first(where: { $0.name == DataSeeder.demoElderChildName })
                    let younger = children.first(where: { $0.name == DataSeeder.demoYoungerChildName })
                    switch kind {
                    case "rebuilt":
                        syncService.creatorRebuiltNoticeEpoch = "demo-epoch"
                    case "legacy":
                        if let elder {
                            var state = LegacyOverwriteStore.State()
                            state.children[elder.id.uuidString.uppercased()] = LegacyOverwriteStore.ChildEntry(
                                recorded: StarsWrittenEntry(currentStars: 42, totalStarsEarned: 127,
                                                            starsUpdatedAt: now.addingTimeInterval(-86_400)),
                                current: StarsWrittenEntry(currentStars: 37, totalStarsEarned: 127,
                                                           starsUpdatedAt: now.addingTimeInterval(-1_800)),
                                deviceName: String(localized: "媽媽的 iPhone"),
                                writtenAt: now.addingTimeInterval(-1_800),
                                detectedAt: now)
                            LegacyOverwriteStore.save(state, code: code)
                        }
                    case "unexplained", "unexplainedlocked":
                        if let elder {
                            UnexplainedStarStore.save([elder.id: UnexplainedStarDiff(
                                childId: elder.id, firstSeenAt: now.addingTimeInterval(-3_600),
                                successfulReadsSince: 3,
                                localValue: StarsValue(currentStars: 45, totalStarsEarned: 130,
                                                       starsUpdatedAt: now),
                                canonicalPlusPending: StarsValue(currentStars: 42, totalStarsEarned: 127,
                                                                 starsUpdatedAt: now.addingTimeInterval(-7_200)))],
                                code: code)
                            // PR7 驗收必修 1：［加進家庭］的金額＝本機 − 出處。`unexplained` 種一份比本機
                            // 少 3 顆的出處（兩顆按鈕）；`unexplainedlocked` 不種（只有［以家庭資料為準］）。
                            StarSiblingWriters.clear(code: code)
                            SelfWrittenStars.clear(code: code)
                            if kind == "unexplained" {
                                SelfWrittenStars.record([elder.id: StarsValue(
                                    currentStars: elder.currentStars - 3,
                                    totalStarsEarned: elder.totalStarsEarned - 3,
                                    starsUpdatedAt: now.addingTimeInterval(-7_200))], code: code)
                            }
                        }
                    case "oldgen":
                        if let elder, let younger {
                            syncService.creatorPendingConfirmations = [
                                StarEvent.general(src: "demo:oldgen:1", child: elder.id, dCur: 3, dTot: 3,
                                                  ep: "old-epoch", by: "member-demo",
                                                  at: now.addingTimeInterval(-3 * 86_400)),
                                StarEvent.general(src: "demo:oldgen:2", child: elder.id, dCur: -5, dTot: 0,
                                                  ep: "old-epoch", by: "member-demo",
                                                  at: now.addingTimeInterval(-2 * 86_400)),
                                StarEvent.bonusSet(child: younger.id, dayKey: "2026-09-20", amount: 2,
                                                   ep: "old-epoch", by: "member-demo",
                                                   at: now.addingTimeInterval(-86_400))
                            ]
                        }
                    case "clamp":
                        if let younger {
                            syncService.creatorClampAlerts = [DeletionLogEntry(
                                kind: DeletionLogEntry.starsClampedKind,
                                entityId: younger.id.uuidString,
                                deletedAt: now.addingTimeInterval(-600),
                                title: "3")]
                        }
                    default:
                        break
                    }
                    // UserDefaults 不是 Observable：戳一下讓 SyncConfirmationCardsView reload。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        syncService.lastDownloadSyncTime = Date()
                    }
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
                // 1.17: "-screenshotScroll=growth" centres the growth card.
                // 成長卡在 =bottom 的捲動終點之上、被半透明分頁列壓住，
                // 需要自己的錨點才能整張入鏡。
                if ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   ProcessInfo.processInfo.arguments.contains("-screenshotScroll=growth") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        scrollProxy.scrollTo("growthCard", anchor: .center)
                    }
                }
            }
            #endif
            }
        }
    }

    // MARK: - 1.17 §5.3／§5.4 成員發起的刪除（建立者路線）

    private func openRecentDeletions() {
        recentDeletionsModel = syncService.makeRecentDeletionsModel(code: familyCode)
        showRecentDeletions = true
    }

    /// 延遲刪除橫幅上的小孩名字（store 裡查不到就寫「小孩」）。
    private func heldChildName(_ held: HeldTombstone) -> String {
        allProfiles.first(where: { $0.id == held.childId })?.name ?? String(localized: "小孩")
    }

    /// 分鐘級的倒數（`RecentDeletionsView.heldText` 同一種切法：≥1 小時講小時、否則講分鐘）。
    static func heldBannerTitle(name: String, heldUntil: Date, now: Date) -> String {
        let remaining = heldUntil.timeIntervalSince(now)
        if remaining >= 3_600 {
            let hours = Int((remaining / 3_600).rounded(.up))
            return String(localized: "「\(name)」將在 \(hours) 小時後從全家刪除")
        }
        let minutes = max(1, Int((remaining / 60).rounded(.up)))
        return String(localized: "「\(name)」將在 \(minutes) 分鐘後從全家刪除")
    }

    /// PR7 B5-2：最近 30 天偵測過建立者 Apple ID 上的舊版裝置。
    private var hasLegacyDevice: Bool {
        syncService.creatorLegacyOverwrite != nil
            || (!familyCode.isEmpty && LegacyOverwriteStore.hasRecentDetection(code: familyCode))
    }

    // MARK: - 風格與本週數字

    /// B 糖果貼紙／C 清爽繪本。下方各卡片 struct 用同一個公式自己算。
    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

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

// MARK: - 總覽的卡片（1.17.0 (1)：從 DashboardView 的計算屬性拆成 struct 子 View）
//
// 真機主執行緒只有 1 MB。以前每張卡片是 `some View` 計算屬性，外層 VStack 的 closure 要把
// 所有卡片的完整 view 值放在自己的堆疊上，型別也深到 Swift runtime 第一次實例化時遞迴很多層。
// 拆成 nominal struct 後，外層只存這些 struct 的輸入值（幾個 let／Binding／closure），
// 卡片內容等 SwiftUI 另外呼叫各自的 `body` 時才在另一個 frame 產生。
// 畫面逐像素照舊：view 程式碼原樣搬過來，只把讀父層狀態的地方改成輸入值。

// MARK: 橫幅

/// S2.2.1：CloudKit 初始化失敗、默默退回本機的橫幅；點了到「設定」看原因。
private struct CloudKitFallbackBanner: View {
    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Button {
            // Settings tab hosts the iCloud diagnostics block.
            appState.selectedParentTab = 4
        } label: {
            DashboardBannerContent(
                icon: "icloud.slash.fill",
                title: String(localized: "iCloud 同步未啟用"),
                subtitle: String(localized: "資料目前僅存在本機——點我看原因"),
                tint: theme.red,
                kind: .danger,
                action: nil
            )
        }
        .buttonStyle(.plain)
    }
}

/// 「媽媽的 iPhone 刪除了 2 項，可在「最近刪除」復原」：點卡片進清單，右側 X 關閉（之後不再顯示）。
private struct MemberDeletionBanner: View {
    let banner: DeletionBanner
    /// 父層的 `openRecentDeletions()`（建好 model 再推「最近刪除」）。
    let onOpenRecentDeletions: () -> Void

    @Environment(\.doodleTheme) private var theme

    private var syncService: CloudKitSyncService { .shared }

    var body: some View {
        let who = banner.byLabel ?? String(localized: "另一位家長")
        return HStack(alignment: .center, spacing: 8) {
            Button {
                onOpenRecentDeletions()
            } label: {
                DashboardBannerContent(
                    icon: "trash.slash.fill",
                    title: String(localized: "\(who) 刪除了 \(banner.count) 項"),
                    subtitle: String(localized: "可在「最近刪除」復原"),
                    tint: theme.orange,
                    kind: .review,
                    action: nil
                )
            }
            .buttonStyle(.plain)
            Button {
                syncService.dismissNewDeletionBanner()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .parentInkSoft()
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "關閉"))
        }
    }
}

/// 「『沛沛』將在 18 小時後從全家刪除（媽媽的 iPhone 發起），可在「最近刪除」撤銷」。
/// PR7 §1.6：剩餘時間和「最近刪除」同一把尺（不到一小時講分鐘）；家裡有舊版裝置時補一句警示。
private struct HeldDeletionBanner: View {
    let held: HeldTombstone
    /// 被刪小孩的名字（父層從 `allProfiles` 查，查不到是「小孩」）。
    let childName: String
    /// PR7 B5-2：最近 30 天偵測過建立者 Apple ID 上的舊版裝置（父層 `hasLegacyDevice`）。
    let hasLegacyDevice: Bool
    /// 倒數的基準時間：父層每次重畫給一個新的 `Date()`，和拆成 struct 之前同一個時機。
    let now: Date
    /// 父層的 `openRecentDeletions()`。
    let onOpenRecentDeletions: () -> Void

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        let who = held.byLabel ?? String(localized: "另一位家長")
        var subtitle = String(localized: "\(who) 發起，可在「最近刪除」撤銷")
        if hasLegacyDevice {
            subtitle += " " + String(localized: "有舊版裝置，發布後會立刻永久刪除。")
        }
        return Button {
            onOpenRecentDeletions()
        } label: {
            DashboardBannerContent(
                icon: "clock.badge.exclamationmark.fill",
                title: DashboardView.heldBannerTitle(name: childName, heldUntil: held.heldUntil, now: now),
                subtitle: subtitle,
                tint: theme.orange,
                kind: .review,
                action: nil
            )
        }
        .buttonStyle(.plain)
    }
}

/// 待審核橫幅：點了到「審核」分頁。
private struct PendingApprovalBanner: View {
    /// 待審核的任務數（父層 `pendingApprovals.count`）。
    let pendingCount: Int

    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        // 1.17（§3.1 258-279）：設計稿的「待審核」橫幅有一顆深墨「去審核」膠囊。
        // 整張卡仍然可點（1.16 行為），膠囊只是把入口講清楚，點它走同一條路。
        Button {
            appState.selectedParentTab = 1
        } label: {
            DashboardBannerContent(
                icon: "bell.badge.fill",
                title: isStyled
                    ? String(localized: "待審核 \(pendingCount) 件")
                    : String(localized: "\(pendingCount) 個任務等待審核"),
                subtitle: isStyled
                    ? String(localized: "孩子完成任務，等你確認")
                    : String(localized: "點擊前往審核頁面"),
                tint: theme.orange,
                kind: .review,
                action: String(localized: "去審核")
            )
        }
        .buttonStyle(.plain)
    }
}

/// 待處理的獎勵兌換橫幅：點了到「獎勵」分頁。
private struct PendingRedemptionBanner: View {
    /// 待處理的兌換數（父層 `pendingRedemptions.count`）。
    let pendingCount: Int

    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Button {
            // Rewards tab is index 3 (Dashboard, Approval, Tasks, Rewards, Settings)
            appState.selectedParentTab = 3
        } label: {
            DashboardBannerContent(
                icon: "gift.fill",
                title: String(localized: "\(pendingCount) 個獎勵兌換待處理"),
                subtitle: String(localized: "點擊前往獎勵管理"),
                tint: theme.primary,
                kind: .review,
                action: nil
            )
        }
        .buttonStyle(.plain)
    }
}

/// 雙向開啟 G1：總覽「有裝置想同步修改」橫幅要顯示的內容（純判定）。
///
/// 名單上 `pending`、家長還沒在「家庭成員」頁按過決定（決定佇列裡沒有它）的成員。一台時標題寫那台的暱稱
/// （沒取就是「未命名的裝置」，和「家庭成員」頁的核准卡同一句），兩台以上寫台數。
struct MemberJoinRequestSummary: Equatable {
    let count: Int
    /// 只有一台時是那台的暱稱（沒取＝nil）；兩台以上是 nil。
    let singleLabel: String?

    static func pending(in roster: FamilyRosterPayload?, queuedMemberIds: Set<String>) -> MemberJoinRequestSummary? {
        let waiting = FamilyRoster(roster).members.filter {
            $0.status == MemberRosterStatus.pending && !queuedMemberIds.contains($0.memberId)
        }
        guard !waiting.isEmpty else { return nil }
        let label = waiting.count == 1 ? waiting[0].label.flatMap { $0.isEmpty ? nil : $0 } : nil
        return MemberJoinRequestSummary(count: waiting.count, singleLabel: label)
    }

    var title: String {
        guard count == 1 else { return String(localized: "有 \(count) 台裝置想同步修改") }
        let name = singleLabel ?? String(localized: "未命名的裝置")
        return String(localized: "「\(name)」想同步修改")
    }

    static var subtitle: String { String(localized: "在「家庭成員」允許之後，才會合併那邊的修改") }
}

/// 雙向開啟 G1：「有裝置想同步修改」橫幅——點了切到「設定」分頁並推「家庭成員」（核准卡在那一頁）。
/// 四種風格走 `DashboardBannerContent`：手繪塗鴉／經典簡約是 1.16 的橫幅畫法（圖示章＋手寫標題＋橘色卡），
/// 糖果貼紙／清爽繪本是黃貼紙卡＋深墨膠囊（和「待審核」同一組）。
private struct MemberJoinRequestBanner: View {
    let request: MemberJoinRequestSummary

    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Button {
            Self.open(appState)
        } label: {
            DashboardBannerContent(
                icon: "person.badge.clock.fill",
                title: request.title,
                subtitle: MemberJoinRequestSummary.subtitle,
                tint: theme.orange,
                kind: .review,
                action: String(localized: "去查看")
            )
        }
        .buttonStyle(.plain)
    }

    /// 切到「設定」分頁，由 `SettingsView` 推「家庭成員」（`AppState.pendingFamilyMembersPush`）。
    static func open(_ appState: AppState) {
        appState.pendingFamilyMembersPush = true
        appState.selectedParentTab = 4
    }
}

/// 1.17.1 第二輪（D）：「建立家庭的裝置已超過 N 天沒同步」橫幅（和設定頁同步卡同一句，拆成標題與說明）。
/// 點了切到「設定」分頁，同步狀態卡在那裡。四種風格走 `DashboardBannerContent`（同 G1 橫幅）。
private struct CreatorQuietBanner: View {
    let quiet: MemberCreatorQuiet

    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Button {
            appState.selectedParentTab = 4
        } label: {
            DashboardBannerContent(
                icon: "clock.badge.exclamationmark",
                title: TwoWaySyncNoticeText.creatorQuietTitle(days: quiet.days),
                subtitle: TwoWaySyncNoticeText.creatorQuietDetail(stars: quiet.stars),
                tint: theme.orange,
                kind: .review,
                action: nil
            )
        }
        .buttonStyle(.plain)
    }
}

/// Doodle banner card: the semantic hue (danger red / warning orange /
/// primary) becomes the card fill, with ink text and a white icon stamp.
/// The hue carries meaning, so classic keeps it as the card fill too
/// (the pastels read like native tinted banners).
///
/// 總覽各橫幅共用的卡片本體（以前是 `DashboardView.bannerContent`／`styledBanner`）。
private struct DashboardBannerContent: View {
    let icon: String
    let title: String
    let subtitle: String
    let tint: Color
    let kind: Kind
    let action: String?

    /// 1.17 橫幅的色組：`review`＝B 黃貼紙／C 暖黃 `agreement` 色組；
    /// `danger`＝B `#FFE0EC`／C `#FFEDF1`（語意色仍當卡片填色，和 1.16 同構）。
    enum Kind { case review, danger }

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        if isStyled {
            styledBanner
        } else {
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
            .doodleShadowOffsetPadding()
        }
    }

    /// B：`#FFE066` 卡＋白色 46pt 圖示圓＋深墨「去審核」膠囊（§1.1 `yellow`）；
    /// C：`agreement` 色組（底 `#FFF7E3`／邊 `#FBE2A6`／副字 `#6B5A3A`）＋深墨鈕。
    private var styledBanner: some View {
        let candy = visualStyle == .candy
        let fill: Color = {
            switch kind {
            case .review:  return candy ? tokens.yellow : Color(hex: "FFF7E3")
            case .danger:  return tokens.dangerFill
            }
        }()
        let border: Color? = candy ? nil : (kind == .review ? Color(hex: "FBE2A6") : tokens.dangerBorder)
        let subtitleColor: Color = {
            if candy {
                // 糖果色底不可用 inkSoft（§5.2）：黃底改 inkOnYellow，粉底用 ink。
                return kind == .review ? Color(hex: "3A3F55") : tokens.dangerText
            }
            return kind == .review ? Color(hex: "6B5A3A") : tokens.dangerText
        }()

        return HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: candy ? 20 : 19, weight: .bold))
                .foregroundStyle(kind == .danger ? tokens.dangerText : tokens.ink)
                .frame(width: candy ? 46 : 44, height: candy ? 46 : 44)
                .background(Circle().fill(tokens.surface))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.styleTitle(candy ? 17 : 16))
                    .foregroundStyle(kind == .danger ? tokens.dangerText : tokens.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.styleCaption(candy ? 13 : 12.5))
                    .foregroundStyle(subtitleColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)

            if let action {
                HStack(spacing: 4) {
                    Text(action)
                        .font(.styleTitle(15))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .black))
                }
                .foregroundStyle(tokens.inkButtonText)
                .padding(.leading, 14)
                .padding(.trailing, 12)
                .frame(height: candy ? 48 : 44)
                .background(
                    Capsule()
                        .fill(tokens.inkButtonFill)
                        .shadow(
                            color: tokens.inkButtonFill.opacity(candy ? 0.25 : 0.18),
                            radius: 6, x: 0, y: 4
                        )
                )
                .overlay(
                    Capsule().strokeBorder(candy ? Color.white : Color.clear, lineWidth: 3)
                )
                .fixedSize()
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .black))
                    .foregroundStyle(kind == .danger ? tokens.dangerText : tokens.inkSoft)
            }
        }
        .padding(.leading, candy ? 10 : 14)
        .padding(.trailing, action == nil ? 14 : (candy ? 10 : 12))
        .padding(.vertical, candy ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: fill, cornerRadius: candy ? 24 : 22, border: border)
    }
}

// MARK: 今天的進度（每個小孩一張，用他自己的主題色）

/// 今日進度卡一個小孩要顯示的值。兩種進度卡只讀這個和環境值，不直接讀 `UserProfile`。
///
/// 拆成 struct 之前，整張進度卡是總覽每次重畫都當場重算的（任一個 `@Query` 變動，例如在
/// 「任務」分頁指派新任務、在約定 sheet 加補救任務、另一台裝置的變更經 CloudKit 鏡像合併進來）。
/// 這些值有的依 `Date()` 判斷今天，有的走 SwiftData 的反向關聯（任務實例、補救任務、日記、
/// 等級表都是從 to-one 那側掛上去的）；連名字、頭像、星星數這類直接屬性，鏡像合併時也不經過
/// setter。卡片 struct 自己在 body 裡讀的話，不保證會被通知重畫。所以照舊在總覽重畫的當下取值
///（`ChildrenProgressSection.init` 在 `DashboardView.body` 的 `ScrollViewReader` closure 裡執行），
/// 當 `let` 傳給卡片：任何一個顯示值變了卡片就重畫，都沒變的卡片 SwiftUI 也不會白畫。
private struct ChildProgressEntry {
    /// 小孩的 id（`ForEach` 的識別，和拆之前的 `\.id` 同一個值）。
    let id: UUID
    let name: String
    let avatarName: String
    let avatarImageData: Data?
    /// 今天已通過／待審核／總共幾個任務（`TaskSchedulerService.todaysTasks`）。
    let completed: Int
    let submitted: Int
    let total: Int
    /// 該小孩自己存的主題色（B／C 卡的整張卡色）。經典卡用不到；只是讀一次 UserDefaults，一起讀。
    let palette: DoodlePalette
    /// 以下只有經典卡用（副標的等級名與星星數、日記膠囊、連續天數膠囊）。B／C 卡和拆之前一樣不算。
    let levelName: String
    let currentStars: Int
    let streak: Int
    let diaryCount: Int

    @MainActor
    init(child: UserProfile, isStyled: Bool) {
        id = child.id
        name = child.name
        avatarName = child.avatarName
        avatarImageData = child.avatarImageData
        let tasks = TaskSchedulerService.todaysTasks(for: child)
        completed = tasks.filter { $0.status == .approved }.count
        submitted = tasks.filter { $0.status == .submitted }.count
        total = tasks.count
        palette = ThemeManager.storedPalette(forOwnerID: child.id.uuidString)
        if isStyled {
            levelName = ""
            currentStars = 0
            streak = 0
            diaryCount = 0
        } else {
            levelName = child.levelName
            currentStars = child.currentStars
            streak = child.streakRecord?.effectiveStreak ?? 0
            // 1.11 匯出批：日記篇數小計數（有日記才顯示；點擊不做事 V1）。
            diaryCount = child.diaryEntries?.count ?? 0
        }
    }
}

/// 「今天的進度」區：B／C 是區塊標題＋兩欄小卡；經典簡約／1.16 手繪是一列一張卡。
private struct ChildrenProgressSection: View {
    /// 父層的 `isStyled`（和算 `entries` 用的是同一個值）。
    let isStyled: Bool
    let entries: [ChildProgressEntry]

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    /// 總覽重畫、建這個值的當下，就把每個小孩要顯示的值取好（見 `ChildProgressEntry`）。
    init(children: [UserProfile], isStyled: Bool) {
        self.isStyled = isStyled
        self.entries = children.map { ChildProgressEntry(child: $0, isStyled: isStyled) }
    }

    var body: some View {
        if isStyled {
            VStack(spacing: 12) {
                HStack(alignment: .bottom, spacing: 10) {
                    Text("今天的進度")
                        .font(.styleHeadline(visualStyle == .candy ? 21 : 20))
                        .foregroundStyle(tokens.ink)
                        // C 的家長端 h2 波浪用墨色（§2.5），不用主題 vivid。
                        .scribbleUnderline(visualStyle == .storybook ? tokens.ink.opacity(0.8) : nil)
                    Spacer(minLength: 8)
                    Text("每個孩子各自的一天")
                        .font(.styleCaption(13))
                        .foregroundStyle(tokens.inkSoft)
                }
                // 依家人順序（@Query 的既有順序），不排序、不比較
                //（「點點任務不做排行榜」原則）。
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                    ],
                    spacing: 12
                ) {
                    ForEach(entries, id: \.id) { entry in
                        StyledChildProgressCard(entry: entry)
                    }
                }
            }
        } else {
            ForEach(entries, id: \.id) { entry in
                ClassicChildProgressCard(entry: entry)
            }
        }
    }
}

/// 設計稿 B-parent／C-parent 的今日進度卡：頭像＋名字一列，64pt 進度環＋
/// 「完成 N 個」「還有 N 個」一列。整張卡用**該小孩自己的**主題色。
private struct StyledChildProgressCard: View {
    let entry: ChildProgressEntry

    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        let t = StyleTokens.resolve(
            style: visualStyle,
            palette: entry.palette
        )
        let candy = visualStyle == .candy
        let completed = entry.completed
        let submitted = entry.submitted
        let total = entry.total
        let remaining = max(0, total - completed)
        let progress = total > 0 ? Double(completed) / Double(total) : 0

        return VStack(alignment: .leading, spacing: candy ? 8 : 10) {
            HStack(spacing: 8) {
                // 頭像也要吃這個小孩自己的色（§5.2）：B 是糖果卡上的白圓＋深色
                // 圖示（`B-parent.dc.html:90`），C 是白卡上的 `tint` 圓＋`text`
                // 圖示（`C-parent.dc.html:52`）。不傳的話 AvatarView 會回頭讀全域
                // `Color.appPrimary`，四個小孩就都同色。
                AvatarView(
                    name: entry.name, iconName: entry.avatarName,
                    size: candy ? 38 : 36, showLabel: false,
                    imageData: entry.avatarImageData,
                    tint: candy ? t.ringStrong : t.text,
                    background: candy ? .white : t.tint
                )
                Text(entry.name)
                    .font(.styleTitle(candy ? 18 : 17))
                    .foregroundStyle(t.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 0)
            }

            HStack(spacing: candy ? 8 : 10) {
                // 64pt 進度環（§2.4「家長卡 64」）。中央寫「完成數/總數」而不是
                // 百分比（設計稿 2/6），所以不共用 DoodleProgressRing。
                ChildProgressRing(
                    progress: progress,
                    label: "\(completed)/\(total)",
                    tokens: t,
                    candy: candy
                )

                VStack(alignment: .leading, spacing: candy ? 4 : 2) {
                    if candy {
                        Text("完成 \(completed) 個")
                            .font(.styleTitle(13))
                            .foregroundStyle(t.ink)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(t.surface))
                    } else {
                        Text("完成 \(completed) 個")
                            .font(.styleTitle(14))
                            .foregroundStyle(t.text)
                    }
                    Text("還有 \(remaining) 個")
                        .font(.styleCaption(candy ? 13 : 12.5))
                        .foregroundStyle(candy ? t.ink : t.inkSoft)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, candy ? 10 : 12)
        .padding(.top, candy ? 10 : 12)
        .padding(.bottom, candy ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(
            background: candy ? t.candy : t.surface,
            cornerRadius: candy ? 26 : 24,
            shadowLarge: true
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(entry.name)，共 \(total) 個任務，已通過 \(completed) 個，待審核 \(submitted) 個"))
    }
}

/// B：白圓盤＋`ringTrack` 軌道＋`ringStrong` 環（線寬 7）；
/// C：無圓盤，`track` 軌道＋`vivid` 環（線寬 8.8 ＝ 64 × 0.1375）。
private struct ChildProgressRing: View {
    let progress: Double
    let label: String
    /// 該小孩自己的主題色算出的 token（不是環境裡家長自己的 `styleTokens`）。
    let tokens: StyleTokens
    let candy: Bool

    var body: some View {
        let t = tokens
        let lineWidth: CGFloat = candy ? 7 : 8.8
        return ZStack {
            if candy {
                Circle().fill(t.surface)
            }
            Circle()
                .stroke(
                    candy ? t.ringTrack : t.track,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .padding(lineWidth / 2)
            Circle()
                .trim(from: 0, to: max(0, min(1, progress)))
                .stroke(
                    candy ? t.ringStrong : t.vivid,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .padding(lineWidth / 2)
                .rotationEffect(.degrees(-90))
            Text(label)
                .font(.styleNumber(17))
                .foregroundStyle(t.ink)
        }
        .frame(width: 64, height: 64)
    }
}

/// 經典簡約／1.16 手繪的今日進度卡（一列一張）。
private struct ClassicChildProgressCard: View {
    let entry: ChildProgressEntry

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    /// 同父層 `isStyled`：B 糖果貼紙／C 清爽繪本。
    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        let completed = entry.completed
        let submitted = entry.submitted
        let total = entry.total
        let progress = total > 0 ? Double(completed) / Double(total) : 0
        let streak = entry.streak
        // 1.11 匯出批：日記篇數小計數（有日記才顯示；點擊不做事 V1）。
        let diaryCount = entry.diaryCount

        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                AvatarView(name: entry.name, iconName: entry.avatarName, size: 40, showLabel: false, imageData: entry.avatarImageData)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .parentFont(.doodleHandwrite(18))
                        .parentInk()
                    Text("\(entry.levelName) · \(entry.currentStars) 星")
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                        // 1.17：B／C 的 SF Rounded 比手寫字寬，右邊兩顆膠囊並排時
                        // 「星」會被擠到第二行；只在 B／C 限一行、允許縮小（手繪塗鴉與
                        // 經典簡約照 1.16 不限）。
                        .lineLimit(isStyled ? 1 : nil)
                        .minimumScaleFactor(isStyled ? 0.8 : 1)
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
        .doodleShadowOffsetPadding()
    }
}

// MARK: 其他卡片

/// 本週概況（點了到 `WeeklySummaryView`）。
private struct WeeklySummaryCard: View {
    /// 本週（今天 00:00 往前 7 天）通過的任務數與兌換數，父層算好傳進來。
    let completed: Int
    let redeemed: Int

    @Environment(\.doodleTheme) private var theme

    var body: some View {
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
                        value: "\(completed)",
                        icon: "checkmark.circle.fill",
                        color: theme.green
                    )
                    SummaryStatView(
                        label: String(localized: "總兌換"),
                        value: "\(redeemed)",
                        icon: "gift.fill",
                        color: theme.primary
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(background: theme.paper)
            .doodleShadowOffsetPadding()
        }
        .buttonStyle(.plain)
    }
}

/// S3.4.1: per-child latest measurement + height percentile chip; each
/// row links into GrowthTrackingView pre-selected on that child.
/// Doodle-styled (方案 A) so the entry card matches the growth page.
private struct GrowthCard: View {
    let children: [UserProfile]

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if parentStyle == .classic {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.headline)
                        .foregroundStyle(theme.primaryText)
                } else {
                    StarShape()
                        .fill(isStyled ? tokens.starFill : theme.starIcon)
                        .overlay(
                            StarShape().stroke(
                                isStyled ? tokens.starStroke : theme.ink,
                                style: StrokeStyle(lineWidth: 2, lineJoin: .round)
                            )
                        )
                        .frame(width: 26, height: 26)
                        // 1.17（§3.1 354-390）：B／C 不旋轉。
                        .rotationEffect(.degrees(isStyled ? 0 : -8))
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
                        DashboardRowDivider()
                    }
                }
            }
        }
        .padding()
        .doodleCardStyle(
            background: isStyled ? growthEntryFill : theme.cream,
            border: isStyled ? growthEntryBorder : nil
        )
        .doodleShadowOffsetPadding()
    }

    // 1.17（§3.1 314）：旅行與成長兩個入口用固定的裝飾色，不跟家長的主題色走
    //（和獎勵卡的 rewardAccent 同一個做法，兩張卡並排才分得出來）。
    /// 成長紀錄：B 橘 `#FFC98A`；C 紫 `#F1EAFF`＋`#DCCCFF`。
    private var growthEntryFill: Color {
        visualStyle == .candy ? tokens.orange : Color(hex: "F1EAFF")
    }
    private var growthEntryBorder: Color? {
        visualStyle == .candy ? nil : Color(hex: "DCCCFF")
    }
}

/// 1.15 旅行回憶 entry card (Dashboard artboard): title row with a map
/// icon badge, then one NavigationLink covering the mini map snapshot,
/// the family-level totals ("我們家去過 N 個國家／地區・M 個地方"), the
/// latest trip line, the flag row and a chevron. No trips: a single
/// invitation line ("還沒有旅行回憶，來加第一趟吧") + chevron.
private struct TravelCard: View {
    let trips: [TravelTrip]

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if parentStyle == .classic {
                    Image(systemName: "map.fill")
                        .font(.headline)
                        .foregroundStyle(theme.primaryText)
                } else {
                    DoodleIconBadge(
                        systemName: "map.fill",
                        tint: theme.ink,
                        fill: isStyled ? tokens.surface : theme.creamDeep
                    )
                    // 1.17：B／C 不旋轉（§2.3）。
                    .rotationEffect(.degrees(isStyled ? 0 : -6))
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
        .doodleCardStyle(
            background: isStyled ? travelEntryFill : theme.paper,
            border: isStyled ? travelEntryBorder : nil
        )
        .doodleShadowOffsetPadding()
    }

    /// 旅行回憶：B 紫 `#C9B6FF`；C 綠 `#E2F7F1`＋`#BDEBDD`（固定裝飾色，見 `GrowthCard`）。
    private var travelEntryFill: Color {
        visualStyle == .candy ? Color(hex: "C9B6FF") : Color(hex: "E2F7F1")
    }
    private var travelEntryBorder: Color? {
        visualStyle == .candy ? nil : Color(hex: "BDEBDD")
    }
}

/// 成長紀錄、約定兩張卡裡小孩列之間的分隔線。
private struct DashboardRowDivider: View {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        if parentStyle == .classic {
            Divider()
        } else if isStyled {
            // 1.17（§3.1 434-441）：墨色虛線改 1pt 實線（B #D6E6F5、C #ECE6DC）。
            Rectangle()
                .fill(tokens.divider)
                .frame(height: 1)
        } else {
            GrowthDashDividerLine()
                .stroke(theme.ink.opacity(0.22), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
                .frame(height: 1.5)
        }
    }
}

/// 1.9 約定機制 entry: one row per child (same pattern as the growth
/// card) opening the agreement sheet in that child's palette.
private struct AgreementCard: View {
    let children: [UserProfile]
    /// 父層的 `agreementChild`：設成哪個小孩，父層就開他的約定 sheet。
    @Binding var agreementChild: UserProfile?

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if parentStyle == .classic {
                    Image(systemName: "hands.clap.fill")
                        .font(.headline)
                        .foregroundStyle(theme.primaryText)
                } else {
                    Text("🤝")
                        .font(.system(size: 22))
                        // 1.17：B／C 不旋轉（§3.1 446-478）。
                        .rotationEffect(.degrees(isStyled ? 0 : -6))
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
                        DashboardRowDivider()
                    }
                }
            }
        }
        .padding()
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }
}

/// 月曆紀錄入口（挑任一年某月，看該月所有活動）。
private struct MonthlyHistoryCard: View {
    @Environment(\.doodleTheme) private var theme

    var body: some View {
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
            .doodleShadowOffsetPadding()
        }
        .buttonStyle(.plain)
    }
}

/// 兌換紀錄（最近 10 筆，右上「全部」進完整清單）。
private struct RedemptionHistorySection: View {
    /// 最近 10 筆（父層 `recentRedemptions`）。
    let recentRedemptions: [RewardRedemption]
    /// 一筆兌換紀錄都沒有時，不出現右上的「全部」。
    let allRedemptionsIsEmpty: Bool

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("兌換紀錄")
                    .parentFont(.doodleTitle(18))
                    .parentInk()
                Spacer()
                if !allRedemptionsIsEmpty {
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
        .doodleShadowOffsetPadding()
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

/// 家長總覽「約定」「成長紀錄」兩張卡裡的小列頭像色（1.17 §5.2）。
///
/// `AvatarView` 不傳色時讀的是全域 `Color.appPrimary`＝**目前登入的這個人**的
/// 調色盤，所以每一列都會同色、而且整排跟著家長自己的主題色變。這裡改用該小孩
/// 自己存的調色盤算 token。兩張卡在 B／C 都是白卡，所以圓底用該小孩的淡色
///（B `ringTrack`、C `tint`，兩者在 token 裡同值），圖示用深色：
/// B `ringStrong` 對 `ringTrack` 3.26–4.32:1、C `text` 對 `tint` 4.59–5.43:1，
/// 圖形判準 ≥ 3.0 全數通過。經典簡約回 `(nil, nil)`，畫法逐像素不變。
@MainActor
private func rowAvatarColors(
    for child: UserProfile,
    style: VisualStyle
) -> (tint: Color?, background: Color?) {
    guard let t = rowStyleTokens(for: child, style: style) else { return (nil, nil) }
    return (style == .candy ? t.ringStrong : t.text, t.tint)
}

/// 成長列右側「身高 PXX」膠囊的色（1.17 §5.2 一致性收尾）。
///
/// `DoodleStickerChip` 不傳色時讀環境裡的 `styleTokens`＝**家長自己的**調色盤，
/// 於是同一張卡裡頭像已經是各小孩的色、緊鄰的膠囊卻整排同色。這裡改用和頭像
/// 同一組 token：B 是該小孩的 `candy` 底＋`ink` 字（墨字 `#1F2A44` 對四個糖果色
/// 7.43–9.35:1）、C 是該小孩的 `tint` 底＋`text` 字（4.59–5.43:1），都過 §1.3 的
/// 4.5 門檻。經典簡約回 `(nil, nil)`，膠囊走原本的 `classicBody`，逐像素不變。
@MainActor
private func rowChipColors(
    for child: UserProfile,
    style: VisualStyle
) -> (fill: Color?, text: Color?) {
    guard let t = rowStyleTokens(for: child, style: style) else { return (nil, nil) }
    return style == .candy ? (t.candy, t.ink) : (t.tint, t.text)
}

/// 該小孩自己存的調色盤算出的 token；手繪塗鴉與經典簡約回 nil（呼叫端一律回傳
/// 「不指定色」，畫法逐像素不變）。
@MainActor
private func rowStyleTokens(
    for child: UserProfile,
    style: VisualStyle
) -> StyleTokens? {
    guard !style.isLegacyLook else { return nil }
    return StyleTokens.resolve(
        style: style,
        palette: ThemeManager.storedPalette(forOwnerID: child.id.uuidString)
    )
}

/// One child's line inside the dashboard agreement card (1.9): pending
/// agreement count / redeemed summary, plus a chip when a makeup task is
/// still open.
///
/// 1.17 §5.2：白卡上的小頭像也要吃該小孩自己的顏色，見 `rowAvatarColors`。
private struct AgreementDashboardRow: View {
    let child: UserProfile

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle

    private var records: [PenaltyRecord] { child.penaltyRecords ?? [] }

    private var activeRecords: [PenaltyRecord] {
        records.filter { $0.statusEnum == .active }
    }

    private var pendingMakeupCount: Int {
        activeRecords.filter { $0.makeupInstanceId != nil }.count
    }

    var body: some View {
        let avatar = rowAvatarColors(for: child, style: visualStyle)
        return HStack(spacing: 12) {
            AvatarView(
                name: child.name, iconName: child.avatarName,
                size: 32, showLabel: false, imageData: child.avatarImageData,
                tint: avatar.tint, background: avatar.background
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
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        let avatar = rowAvatarColors(for: child, style: visualStyle)
        // 膠囊和頭像吃同一組 token，同一張卡裡兩個小孩才不會頭像各色、膠囊同色。
        let chip = rowChipColors(for: child, style: visualStyle)
        return HStack(spacing: 12) {
            AvatarView(
                name: child.name, iconName: child.avatarName,
                size: 32, showLabel: false, imageData: child.avatarImageData,
                tint: avatar.tint, background: avatar.background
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
                    fill: chip.fill,
                    textColor: chip.text,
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
        if let record = latestRecord {
            let parts = GrowthMeasurementSummaryText.parts(for: record)
            GrowthMeasurementSummaryText(values: parts.values, date: parts.date)
                .parentFont(.doodleBody(13))
                .parentInkSoft()
        } else {
            Text("尚未有紀錄")
                .parentFont(.doodleBody(13))
                .parentInkSoft()
        }
    }
}

/// 家長總覽「成長紀錄」列的副標：「127.9 cm・26.5 kg（2026年9月13日）」。
///
/// 1.17：原本整句是一個會自動換行的 `Text`，iPhone 放不下時會從日期中間斷開（商店截圖 08：
/// 中文「2026年9」「月13日)」、日文「2026年9月」「13日）」、英文「(Sep」「13, 2026)」；
/// 經典簡約三語也一樣）。改成：一行放得下就照原本的一行（iPad）；放不下時日期整段移到第二行
/// （數值一行、日期一行），不從日期中間斷開。兩行版是同一個 `Text` 用換行字元分行，
/// 行高和原本自動斷成兩行時相同，列高不變、版面不會跳動。
/// 兩行版不限行數：經典簡約的 `.footnote`、日文兩種新風格的 Zen Maru 都跟著系統字級放大，
/// 大字級時數值那段自己就會斷成兩三行；限兩行會把日期整段截掉（寬 150pt 從 AX1 起、190pt 從
/// AX3 起）。預設字級在 iPhone 上仍是剛好兩行，畫面和限兩行時逐像素相同。
/// 沒改用整行縮小：6.9 吋 iPhone 上中文要縮到約 80%、英日文約 90% 才塞得進一行，都低於設計稿
/// 次要說明 12.5–13pt 的字級。
struct GrowthMeasurementSummaryText: View {
    /// 「127.9 cm・26.5 kg」
    let values: String
    /// 「2026年9月13日」／「Sep 13, 2026」／「2026/09/13」
    let date: String

    /// 一行版的完整句子（在地化格式，和 1.16 起的字串相同）。
    var oneLine: String {
        Self.oneLine(values: values, date: date)
    }

    static func oneLine(values: String, date: String) -> String {
        String(localized: "\(values)（\(date)）")
    }

    /// 兩行版：數值一行、日期一行（日期不加括號，換行已經把它和數值分開）。
    var twoLines: String {
        "\(values)\n\(date)"
    }

    /// 從一筆紀錄組出兩段字（缺的值寫「身高 —」「體重 —」）。
    static func parts(for record: GrowthRecord) -> (values: String, date: String) {
        let height = record.heightCm.map { String(format: "%.1f cm", $0) }
            ?? String(localized: "身高 —")
        let weight = record.weightKg.map { String(format: "%.1f kg", $0) }
            ?? String(localized: "體重 —")
        return ("\(height)・\(weight)", record.date.formatted(date: .abbreviated, time: .omitted))
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(oneLine)
                .lineLimit(1)
            // 同一個 Text 換行（不是兩個 Text 疊起來）：兩個段落的行距和一個段落斷成兩行不同，
            // 疊起來列高會差幾 pt，下面的卡片跟著位移。
            // 不加 lineLimit：大字級時照寬度換到第三、四行，日期不會被截掉。minimumScaleFactor
            // 只在外層給了固定高度時才會作用（先縮字，不直接截）。
            Text(twoLines)
                .minimumScaleFactor(0.8)
        }
        // VoiceOver 仍念原本那一整句。
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(oneLine)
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
