import SwiftUI
import SwiftData

struct TodayView: View {
    @Environment(AppState.self) private var appState
    /// Subscribes this view to palette switches so the Color.doodle*
    /// snapshot aliases below re-resolve (see the note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    /// 1.17 雙風格（DESIGN_1.17_STYLES.md §3.1）：招呼列、進度卡、任務卡
    /// 依風格分支；`.classic` 一律維持 1.16。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    @Query private var families: [Family]
    /// 1.9 約定：今日約定卡＋扣星提示的資料源。直查 PenaltyRecord —
    /// 撤銷（delete）時 @Query 立即重發，今日卡即時消失。
    @Query(sort: \PenaltyRecord.createdAt) private var allPenalties: [PenaltyRecord]
    @State private var showCelebration = false
    @State private var saveError: String?

    // 扣星提示（1.9 約定）：非 nil＝全螢幕 AgreementNoticeView 顯示中。
    // 持值快照不持 @Model 參照（顯示期間記錄可能被跨裝置撤銷刪除）。
    @State private var agreementNotice: [AgreementNoticeItem]?
    /// -screenshotAgreement=notice 的強制彈出旗標（等 @Query 資料到位）
    @State private var forceAgreementNotice = false
    /// 非 nil＝下一幀把任務清單捲到這張任務卡（notice 的補救 CTA 用）
    @State private var pendingScrollTaskId: UUID?

    // 星星噴泉入帳（單一任務完成的慶祝動畫）
    @State private var fountains: [FountainEvent] = []
    @State private var floatingLabel: FloatingLabel?
    @State private var starBounce = false
    /// toolbar 星星數顯示的 global frame（金星飛入的錨點）
    @State private var starAnchorFrame: CGRect = .zero
    /// -screenshotCelebration=fountain 的循環播放旗標
    @State private var fountainLoopMode = false

    private struct FloatingLabel: Identifiable, Equatable {
        let id: UUID
        let text: String
    }

    /// 任務卡 bounds 的 anchor preference（噴泉的噴出點）
    private struct TaskCardAnchorsKey: PreferenceKey {
        static var defaultValue: [UUID: Anchor<CGRect>] { [:] }
        static func reduce(value: inout [UUID: Anchor<CGRect>],
                           nextValue: () -> [UUID: Anchor<CGRect>]) {
            value.merge(nextValue()) { _, new in new }
        }
    }

    private var child: UserProfile? {
        guard let id = appState.currentProfile?.id else { return nil }
        // 1.17.4（P1-1）：不看孤兒列、同 id 多列取優先那一列。
        return allProfiles.liveRow(id: id)
    }

    private var todaysTasks: [TaskInstance] {
        guard let child else { return [] }
        return TaskSchedulerService.todaysTasks(for: child)
    }

    /// 已完成數：approved ＋ partial（1.13——部分通過已由家長結案、拿了一半
    /// 星星，不再算在「還剩 N 個」裡）。與 TaskSchedulerService.isCompleted 同口徑。
    private var completedCount: Int {
        todaysTasks.filter { TaskSchedulerService.isCompleted($0.status) }.count
    }

    private var totalCount: Int {
        todaysTasks.count
    }

    private var progress: Double {
        guard totalCount > 0 else { return 0 }
        return Double(completedCount) / Double(totalCount)
    }

    /// 全完成判定：今天有任務，且每一個都經家長結案（approved / partial）。
    /// 煙火大秀等「真正的 100%」—— 小孩提交完只是交卷，家長檢查完
    /// 才慶祝。自動首播（autoCelebrateIfNeeded）與進度卡重播共用此判定。
    private var allTasksDone: Bool {
        totalCount > 0 && todaysTasks.allSatisfy { TaskSchedulerService.isCompleted($0.status) }
    }

    /// 全部交卷判定：每一個任務都已提交或已結案（沒有還能動手做的）。
    /// 用來在小孩交出最後一項時給溫和回饋（進度卡文案），不放煙火。
    private var allSubmitted: Bool {
        totalCount > 0 && todaysTasks.allSatisfy {
            $0.status == .submitted || TaskSchedulerService.isCompleted($0.status)
        }
    }

    /// 當日建立的約定（1.9）：今日約定卡逐筆顯示（建立序），也是扣星
    /// 提示的偵測範圍。active 或 redeemed 皆算 — 已賺回但沒看過也要告知；
    /// 隔日自動退出此清單（歷史留在「我的」頁）。
    private var todaysAgreements: [PenaltyRecord] {
        guard let childId = child?.id else { return [] }
        return allPenalties.filter {
            $0.child?.id == childId && AgreementNoticeTracker.isCreatedToday($0.createdAt)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DoodleAtmosphere()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 20) {
                            // Header（1.17.1 第二輪 M1：這台要家長完成 §6 時，上面多一張橫幅）
                            headerSection
                                .modifier(ChildActivationEntry())

                            // Progress
                            progressSection

                            // 今日約定卡（1.9）：進度卡下方、任務清單上方
                            todayAgreementSection

                            // Task list
                            taskListSection

                            #if DEBUG
                            // 1.17 截圖鉤子的底部錨點（比照 SettingsView 的
                            // "settingsBottom"）。只在 DEBUG 編進去，Release 版面不受影響。
                            Color.clear.frame(height: 1).id("todayBottom")
                            #endif
                        }
                        .padding()
                    }
                    // 扣星提示 CTA「去做補救任務」→ 捲到該 🤝 補救卡
                    .onChange(of: pendingScrollTaskId) { _, target in
                        guard let target else { return }
                        withAnimation(.easeInOut(duration: 0.55)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                        pendingScrollTaskId = nil
                    }
                    #if DEBUG
                    // 同 DashboardView／SettingsView 的鉤子家族：
                    // -screenshotScroll=bottom 捲到任務清單底部，讓退回／部分完成／
                    // 過期這些排在後面的卡也能入鏡（simctl 能截圖但不能捲）。
                    .onAppear {
                        let args = ProcessInfo.processInfo.arguments
                        guard args.contains("-screenshotMode"),
                              args.contains("-screenshotScroll=bottom") else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            proxy.scrollTo("todayBottom", anchor: .bottom)
                        }
                    }
                    #endif
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        appState.logout()
                    } label: {
                        Image(systemName: "arrow.left.circle")
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // Tapping the star count takes the child to the reward
                    // shop (tab index 1 on ChildTabView).
                    Button {
                        appState.selectedChildTab = 1
                    } label: {
                        // 1.17：頂列星星數改成設計稿的膠囊（B 黃底白邊／C 白底暖黃邊）。
                        if visualStyle.isLegacyLook {
                            StarCountView(count: child?.currentStars ?? 0, fontSize: .body)
                        } else {
                            StarBadge(count: child?.currentStars ?? 0)
                        }
                    }
                    .buttonStyle(.plain)
                    // 金星入帳時的彈跳（Reduce Motion 時不觸發，見 handleGoldStarArrival）
                    .scaleEffect(starBounce ? 1.3 : 1.0)
                    // toolbar 內容另掛在 UIKit bar 上，preference 不會冒泡到
                    // NavigationStack —— 用 GeometryReader 直接記下 global frame
                    // 當作金星飛入的錨點。
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { starAnchorFrame = geo.frame(in: .global) }
                                .onChange(of: geo.frame(in: .global)) { _, frame in
                                    starAnchorFrame = frame
                                }
                        }
                    )
                }
            }
            // 星星噴泉層：覆蓋整頁但不擋操作，位置從任務卡 anchor 解析
            .overlayPreferenceValue(TaskCardAnchorsKey.self) { anchors in
                fountainOverlay(anchors: anchors)
            }
            .overlay {
                if showCelebration {
                    CelebrationView {
                        showCelebration = false
                        // 互斥順延的另一半：煙火收場後補查是否有還沒
                        // 告知的約定（正常順序是約定先講，這裡保底）。
                        presentAgreementNoticeIfNeeded()
                    }
                }
            }
            // 扣星提示（1.9）：蓋在最上層；與煙火互斥（見
            // presentAgreementNoticeIfNeeded / autoCelebrateIfNeeded）
            .overlay {
                if let items = agreementNotice {
                    AgreementNoticeView(
                        items: items,
                        onGoMakeup: { makeupId in
                            dismissAgreementNotice()
                            // 等 overlay 淡出後再捲到該 🤝 補救卡
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                pendingScrollTaskId = makeupId
                            }
                        },
                        onDismiss: { dismissAgreementNotice() }
                    )
                }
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
            .onAppear {
                #if DEBUG
                // 慶祝動畫驗證鉤子（比照 -screenshotMode / -screenshotTab）：
                // fireworks＝先核可今日任務，再呈現與背景進度一致的慶祝畫面；
                // fountain＝循環播放星星噴泉；
                // complete＝今日任務全數改為已核可 —— 資料變成全 approved 後
                // 會經 autoCelebrateIfNeeded 自動放一次煙火（同正式邏輯），
                // dismiss 後可驗 100% 進度卡＋「點我再看煙火」提示。
                let args = ProcessInfo.processInfo.arguments
                if let arg = args.first(where: { $0.hasPrefix("-screenshotCelebration=") }) {
                    switch String(arg.dropFirst("-screenshotCelebration=".count)) {
                    case "fireworks":
                        approveAllTodaysTasks()
                        showCelebration = allTasksDone
                    case "fountain": fountainLoopMode = true
                    case "complete": approveAllTodaysTasks()
                    default: break
                    }
                }
                // 約定提示驗證鉤子：-screenshotAgreement=notice 直接呈現
                // 當日約定的全螢幕扣星提示（不寫已提示帳本，可重複截圖）。
                if args.contains(where: { $0.hasPrefix("-screenshotAgreement=notice") }) {
                    forceAgreementNotice = true
                    presentForcedAgreementNoticeIfNeeded()
                }
                #endif
                // 進頁保底檢查（順序＝約定先講再慶祝）：先偵測「當日建立、
                // 本機尚未提示過」的約定彈告知，再看是否補放當日首播煙火
                // （約定提示顯示中 autoCelebrateIfNeeded 會讓路）。
                presentAgreementNoticeIfNeeded()
                autoCelebrateIfNeeded()
            }
            // 當日約定集合變化（家長剛記一筆／跨裝置 sync 進來／撤銷）→
            // 檢查是否要彈扣星提示；撤銷的即時消失由 @Query 重發 body 承接。
            .onChange(of: todaysAgreements.map(\.id)) { _, _ in
                presentForcedAgreementNoticeIfNeeded()
                presentAgreementNoticeIfNeeded()
            }
            // 任務狀態變化（@Query reactive）→ 今日「變成」全 approved 的當下
            // 自動放一次煙火。涵蓋：(a) 同機家長審完切回小孩端
            // (b) 跨裝置 sync 拉到 approved 更新。
            .onChange(of: allTasksDone) { _, isDone in
                if isDone { autoCelebrateIfNeeded() }
            }
            .task(id: fountainLoopMode) {
                // -screenshotCelebration=fountain：每 2.6s 重發一次噴泉便於截圖。
                // 取清單第一張卡（未捲動時必在畫面內），噴出點才拍得到。
                guard fountainLoopMode else { return }
                try? await Task.sleep(for: .seconds(0.8))   // 等首幀 layout 拿到卡片 anchor
                while !Task.isCancelled {
                    if let task = todaysTasks.first {
                        spawnFountain(for: task)
                    }
                    try? await Task.sleep(for: .seconds(2.6))
                }
            }
        }
    }

    // MARK: - 星星噴泉

    /// 噴泉覆蓋層：解析任務卡 anchor 與 toolbar 星星數 frame，
    /// 逐一渲染進行中的噴泉與「+N ⭐️ 待確認」浮字。不攔截任何觸控。
    private func fountainOverlay(anchors: [UUID: Anchor<CGRect>]) -> some View {
        GeometryReader { proxy in
            let globalOrigin = proxy.frame(in: .global).origin
            let target: CGPoint = starAnchorFrame == .zero
                // 找不到錨點：飛向右上角固定點
                ? CGPoint(x: proxy.size.width - 56, y: 30)
                : CGPoint(x: starAnchorFrame.midX - globalOrigin.x,
                          y: starAnchorFrame.midY - globalOrigin.y)

            ZStack {
                ForEach(fountains) { event in
                    let origin: CGPoint = {
                        if let anchor = anchors[event.taskID] {
                            let rect = proxy[anchor]
                            // 勾勾按鈕在卡片右緣內側
                            return CGPoint(x: rect.maxX - 38, y: rect.midY)
                        }
                        return CGPoint(x: proxy.size.width / 2, y: proxy.size.height * 0.6)
                    }()
                    StarFountain(
                        event: event,
                        origin: origin,
                        target: target,
                        onGoldStarArrived: { handleGoldStarArrival(event) },
                        onFinished: { fountains.removeAll { $0.id == event.id } }
                    )
                }

                if let label = floatingLabel {
                    PendingStarsFloatLabel(text: label.text) {
                        if floatingLabel?.id == label.id { floatingLabel = nil }
                    }
                    .position(x: min(target.x, proxy.size.width - 64), y: target.y + 36)
                    .id(label.id)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// 提交成功後發射一次噴泉（覆蓋層不擋操作、絕不彈窗）。
    private func spawnFountain(for task: TaskInstance) {
        fountains.append(FountainEvent(
            id: UUID(), taskID: task.id, points: task.maxPoints, startDate: Date()
        ))
    }

    /// 金星到達：星星數顯示彈跳一下＋浮出「+N ⭐️ 待確認」。
    /// 半透明金星與「待確認」字樣＝提交待審、家長核可才入帳。
    private func handleGoldStarArrival(_ event: FountainEvent) {
        if !UIAccessibility.isReduceMotionEnabled {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.48)) {
                starBounce = true
            } completion: {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.62)) {
                    starBounce = false
                }
            }
        }
        floatingLabel = FloatingLabel(id: UUID(), text: String(localized: "+\(event.points) ⭐️ 待確認"))
    }

    /// 招呼列（§3.1 TodayView:330-346）：B 星寶 52pt 傾 −8°、標題 24/900；
    /// C 星寶 52pt 不轉、標題 26/900。classic 維持 1.16 的 56pt −3°／26 顯示字。
    private var headerSection: some View {
        HStack(alignment: .center, spacing: visualStyle.isLegacyLook ? 12 : 10) {
            MascotView(
                mood: completedCount == totalCount && totalCount > 0 ? .cheer : .happy,
                size: visualStyle.isLegacyLook ? 56 : 52
            )
            .rotationEffect(.degrees(mascotTilt))

            VStack(alignment: .leading, spacing: visualStyle.isLegacyLook ? 4 : 2) {
                Text("哈囉，\(child?.name ?? "")！")
                    .font(headerTitleFont)
                    .foregroundStyle(visualStyle.isLegacyLook ? Color.doodleInk : tokens.ink)
                Text("今天有 \(totalCount) 個任務")
                    .font(visualStyle.isLegacyLook
                          ? .doodleBody(15)
                          : .styleBody(visualStyle == .candy ? 15 : 14))
                    .foregroundStyle(visualStyle.isLegacyLook ? Color.doodleInkSoft : tokens.inkSoft)
            }
            Spacer(minLength: 8)
            if let streak = child?.streakRecord {
                StreakBadgeView(streak: streak.effectiveStreak)
            }
        }
    }

    /// B 的星寶保留設計稿的三種小角度之一（−8°）；C 完全不旋轉。
    private var mascotTilt: Double {
        switch visualStyle {
        case .candy:     return -8
        case .storybook: return 0
        case .classic, .doodle: return -3
        }
    }

    private var headerTitleFont: Font {
        switch visualStyle {
        case .candy:     return .styleDisplay(24)
        case .storybook: return .styleDisplay(26)
        case .classic, .doodle: return .doodleDisplay(26)
        }
    }

    /// 全完成時進度卡可點 —— 重播煙火大秀；輕微脈動暗示可點
    /// （Reduce Motion 停用脈動）。未全完成不掛手勢，點按無反應。
    @ViewBuilder
    private var progressSection: some View {
        if allTasksDone {
            Group {
                if UIAccessibility.isReduceMotionEnabled {
                    progressCard
                } else {
                    progressCard
                        .phaseAnimator([false, true]) { view, pulsing in
                            view.scaleEffect(pulsing ? 1.02 : 0.98)
                        } animation: { _ in
                            .easeInOut(duration: 1.1)
                        }
                }
            }
            .onTapGesture { replayCelebration() }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("再看一次煙火慶祝")
        } else {
            progressCard
        }
    }

    @ViewBuilder
    private var progressCard: some View {
        switch visualStyle {
        case .candy:     candyProgressCard
        case .storybook: storybookProgressCard
        case .classic, .doodle: legacyProgressCard
        }
    }

    /// B 糖果貼紙（B-today 進度卡）：整張糖果色、白色 4pt 邊、76pt 白圓盤環，
    /// 「2 / 6 完成」放在白色小膠囊裡。
    private var candyProgressCard: some View {
        DoodleCard(background: tokens.candy, cornerRadius: 26, shadowLarge: true) {
            HStack(spacing: 14) {
                DoodleProgressRing(progress: progress, size: 76, lineWidth: 9, disc: true)

                VStack(alignment: .leading, spacing: 6) {
                    Text(progressMessage)
                        .font(.styleTitle(18))
                        .foregroundStyle(tokens.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(completedCount) / \(totalCount) 完成")
                        .font(.styleBody(14))
                        .foregroundStyle(tokens.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(tokens.surface))
                    if completedCount == totalCount && totalCount > 0 {
                        WigglyText(
                            text: String(localized: "全部完成！"),
                            font: .styleTitle(17),
                            color: tokens.doneCheck
                        )
                    }
                    if allTasksDone {
                        Text("點我再看煙火 🎆")
                            .font(.styleCaption(13))
                            .foregroundStyle(tokens.ink)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 10)
            .padding(.trailing, 16)
            .padding(.vertical, 10)
        }
    }

    /// C 清爽繪本（C-today 進度卡）：白卡＋80pt 環（無圓盤）＋一列分段條。
    private var storybookProgressCard: some View {
        DoodleCard(cornerRadius: 24) {
            HStack(spacing: 16) {
                DoodleProgressRing(progress: progress, size: 80, lineWidth: 11)

                VStack(alignment: .leading, spacing: 8) {
                    Text(progressMessage)
                        .font(.styleTitle(17))
                        .foregroundStyle(tokens.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    segmentedProgressBar
                    Text("\(completedCount) / \(totalCount) 完成")
                        .font(.styleCaption(13))
                        .foregroundStyle(tokens.inkSoft)
                    if completedCount == totalCount && totalCount > 0 {
                        WigglyText(
                            text: String(localized: "全部完成！"),
                            font: .styleTitle(16),
                            color: tokens.text
                        )
                    }
                    if allTasksDone {
                        Text("點我再看煙火 🎆")
                            .font(.styleCaption(12.5))
                            .foregroundStyle(tokens.inkSoft)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 18)
        }
    }

    /// C 的 8pt 分段條：一格一個任務。任務多於 8 個時退回單一長條
    /// （每格會細到看不出來）。
    @ViewBuilder
    private var segmentedProgressBar: some View {
        if totalCount > 0 && totalCount <= 8 {
            HStack(spacing: 4) {
                ForEach(0..<totalCount, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(index < completedCount ? tokens.vivid : tokens.track)
                        .frame(height: 8)
                }
            }
            .accessibilityHidden(true)
        } else if totalCount > 0 {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(tokens.track)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(tokens.vivid)
                        .frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
        }
    }

    /// 1.16 原樣。
    private var legacyProgressCard: some View {
        DoodleCard(tilt: -1.5) {
            HStack(spacing: 18) {
                DoodleProgressRing(progress: progress, size: 110, lineWidth: 12)

                VStack(alignment: .leading, spacing: 8) {
                    Text(progressMessage)
                        .font(.doodleHandwrite(18))
                        .foregroundStyle(Color.doodleInk)
                    Text("\(completedCount) / \(totalCount) 完成")
                        .font(.doodleBody(14))
                        .foregroundStyle(Color.doodleInkSoft)
                    if completedCount == totalCount && totalCount > 0 {
                        WigglyText(text: String(localized: "全部完成！"), font: .doodleScribble(22), color: Color.appSuccess)
                    }
                    if allTasksDone {
                        Text("點我再看煙火 🎆")
                            .font(.doodleHandwrite(13))
                            .foregroundStyle(Color.doodleInkSoft)
                    }
                }
                Spacer()
            }
            .padding(16)
        }
    }

    /// 點進度卡重播全完成慶祝：輕 haptic ＋ 重新蓋上 CelebrationView。
    private func replayCelebration() {
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
        showCelebration = true
    }

    private var progressMessage: String {
        if totalCount == 0 { return String(localized: "今天沒有任務") }
        if completedCount == totalCount { return String(localized: "今天太棒了！") }
        // 全部交卷、還在等家長檢查：溫和告知（取代誤導的「還剩 N 個」），
        // 也是提交最後一項當下的即時回饋（不彈窗、不放煙火）。
        if allSubmitted { return String(localized: "都交出去了！等家長檢查～") }
        if completedCount == 0 { return String(localized: "加油，開始做任務吧！") }
        return String(localized: "繼續加油，還剩 \(totalCount - completedCount) 個！")
    }

    // MARK: - 今日約定卡（1.9）

    /// 當日約定逐筆各一張（通常 1-2 筆）；隔日自動消失、撤銷即時消失。
    /// 點卡＝切到「我的」tab 並捲至約定記錄區（token 由 MyProfileView 消費）。
    @ViewBuilder
    private var todayAgreementSection: some View {
        if !todaysAgreements.isEmpty {
            VStack(spacing: 12) {
                ForEach(todaysAgreements, id: \.id) { record in
                    TodayAgreementCard(record: record) {
                        appState.scrollToAgreementsToken = UUID()
                        appState.selectedChildTab = 3   // 「我的」頁（1.11 日記 tab 插在 2）
                    }
                }
            }
        }
    }

    private var taskListSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            StyleSectionHeader(title: "今天的任務", trailing: "完成就有星星")

            VStack(spacing: visualStyle.isLegacyLook ? 12 : 10) {
                ForEach(todaysTasks, id: \.id) { task in
                    TaskCardView(task: task) {
                        submitTask(task)
                    }
                    // 卡片位置錨點：星星噴泉的噴出座標
                    .anchorPreference(key: TaskCardAnchorsKey.self, value: .bounds) {
                        [task.id: $0]
                    }
                    // 捲動錨點：扣星提示 CTA「去做補救任務」的目的地
                    .id(task.id)
                }
            }
        }
    }

    private func submitTask(_ task: TaskInstance) {
        // Makeup tasks (1.9) can be re-submitted after a rejection — the
        // agreement stays open until the child earns the stars back.
        // 1.12.2：所有被退回的任務都可以重做重交（原本只有補救任務可以，
        // 一般任務退回後是死路——與設計文件「退回讓孩子再試一次」相違）。
        guard task.status == .pending || task.status == .rejected else { return }
        if task.status == .rejected { task.rejectionReason = nil }
        task.status = .submitted
        task.submittedAt = Date()
        task.updatedAt = Date()
        do {
            try modelContext.save()
            // Push the submission to the shared record so a parent on another
            // device actually sees it — without this the cross-device parent
            // never gets the pending review.
            if let fam = families.primary {
                CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
            }
        } catch {
            saveError = error.localizedDescription
        }

        // Notify parent
        NotificationService.notifyParentTaskSubmitted(
            childName: child?.name ?? "",
            taskTitle: task.taskTitle
        )

        // Trigger haptic
        let impact = UIImpactFeedbackGenerator(style: .medium)
        impact.impactOccurred()

        // 星星噴泉入帳：多彩小星星從卡片噴出，半透明金星飛向星星數顯示。
        // 提交最後一項不再放煙火 —— 煙火留給家長審核完的「真正 100%」
        // （autoCelebrateIfNeeded 自動觸發）；交完卷的溫和回饋由進度卡
        // 文案「都交出去了！等家長檢查～」承接（progressMessage）。
        spawnFountain(for: task)
    }

    /// 今日任務「變成」全 approved 時的自動首播煙火。
    /// 每個小孩每天只自動放一次（UserDefaults 記當日日期防重複）；
    /// 手動點 100% 進度卡重播（replayCelebration)不受此限制。
    private func autoCelebrateIfNeeded() {
        // 與扣星提示互斥：提示顯示中不搶戲（此時當日日期還沒寫入，
        // 提示 dismiss 後補呼叫本函數，煙火只是順延不會消失）。
        guard agreementNotice == nil else { return }
        guard allTasksDone, let childId = child?.id else { return }
        let key = "fireworksCelebratedDate-\(childId.uuidString)"
        let today = Self.celebrationDayFormatter.string(from: Date())
        guard UserDefaults.standard.string(forKey: key) != today else { return }
        UserDefaults.standard.set(today, forKey: key)
        showCelebration = true
    }

    // MARK: - 扣星提示（1.9 約定）

    /// 偵測「當日建立、本機尚未提示過」的約定（active 或 redeemed 皆算 —
    /// 已賺回但沒看過也要告知）→ 彈全螢幕 AgreementNoticeView。
    /// 防重複＝UserDefaults 本機帳本（per child 單一 key、跨日重置 ids、
    /// 不同步 — 比照煙火 fireworksCelebratedDate 慣例）。
    /// 與煙火互斥：煙火放映中先不彈（煙火收場時補查）；反向由
    /// autoCelebrateIfNeeded 讓路 — 同時滿足時永遠是約定先講。
    private func presentAgreementNoticeIfNeeded() {
        guard !showCelebration, agreementNotice == nil,
              let childId = child?.id else { return }
        #if DEBUG
        // 截圖掛鉤：-screenshotSkipAgreementNotice 不彈約定提示（示範資料每次
        // 重裝都有「今天的約定」，會整頁蓋住今天頁，拍不到任務卡）。
        if ProcessInfo.processInfo.arguments.contains("-screenshotSkipAgreementNotice") { return }
        #endif
        let todays = todaysAgreements
        guard !todays.isEmpty else { return }

        let today = AgreementNoticeTracker.dayString()
        let ledger = AgreementNoticeTracker.loadLedger(childId: childId)
        let pendingIds = AgreementNoticeTracker.unnotifiedIds(
            todaysRecordIds: todays.map(\.id), ledger: ledger, today: today
        )
        guard !pendingIds.isEmpty else { return }

        // 彈出當下即標記（同煙火慣例：先記帳再放），app 中途被殺也不重複轟炸
        AgreementNoticeTracker.save(
            AgreementNoticeTracker.marking(ids: pendingIds, into: ledger, today: today),
            childId: childId
        )
        let pendingSet = Set(pendingIds)
        withAnimation(.easeOut(duration: 0.3)) {
            agreementNotice = todays.filter { pendingSet.contains($0.id) }
                .map(AgreementNoticeItem.init)
        }
    }

    /// -screenshotAgreement=notice：@Query 資料到位後強制彈出當日全部約定
    /// （不寫帳本、不受防重複限制，可重複截圖）。release build 恆為 no-op。
    private func presentForcedAgreementNoticeIfNeeded() {
        guard forceAgreementNotice, agreementNotice == nil else { return }
        let todays = todaysAgreements
        guard !todays.isEmpty else { return }
        forceAgreementNotice = false
        agreementNotice = todays.map(AgreementNoticeItem.init)
    }

    /// 收掉扣星提示，並補查被讓路的當日首播煙火（互斥順延的正向半邊）。
    private func dismissAgreementNotice() {
        withAnimation(.easeOut(duration: 0.25)) {
            agreementNotice = nil
        }
        autoCelebrateIfNeeded()
    }

    /// 自動慶祝防重複用的「當日」簽名（per child 單一 key 存日期字串，
    /// 不隨日子累積 key）。
    private static let celebrationDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        f.calendar = Calendar.current
        f.timeZone = .current
        return f
    }()

    #if DEBUG
    /// -screenshotCelebration=complete / fireworks：把今日任務全部改為已核可
    /// （比照 DataSeeder demo 口徑補 reviewedAt / pointsAwarded），
    /// 讓進度卡的 100% 態＋「點我再看煙火」提示入鏡。
    /// 只改資料、不自動彈慶祝 —— overlay 本身由 fireworks 鉤子驗。
    private func approveAllTodaysTasks() {
        for task in todaysTasks where task.status != .approved {
            task.status = .approved
            task.reviewedAt = Date()
            task.pointsAwarded = task.maxPoints
            task.updatedAt = Date()
        }
        try? modelContext.save()
    }
    #endif
}

struct TaskCardView: View {
    let task: TaskInstance
    let onComplete: () -> Void
    @Environment(\.doodleTheme) private var theme
    /// 1.17：已完成卡改用依風格的明亮完成樣式（不再蓋 0.65 半透明遮罩）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isApproved: Bool { task.status == .approved }
    /// 糖果貼紙／清爽繪本走新畫法；手繪塗鴉與 `.classic` 維持 1.16 畫法。
    private var isStyled: Bool { !visualStyle.isLegacyLook }
    private var isSubmitted: Bool { task.status == .submitted }

    /// 六種狀態的卡片填色（§3.1 TodayView:602／690-752）。
    /// B：已完成萊姆綠、審核中天空藍、退回淡粉、部分完成暖橘、過期與待完成白。
    /// C：已完成主題淡底、審核中白＋暖黃虛線、退回白、部分完成 `#FFF1E3`、過期白。
    private var cardBackground: Color {
        guard isStyled else {
            return isApproved ? theme.lime.opacity(0.35) : theme.paper
        }
        switch (visualStyle, task.status) {
        case (_, .approved):          return tokens.doneFill
        case (.candy, .submitted):    return tokens.reviewFill
        case (.candy, .rejected):     return tokens.dangerFill
        case (.candy, .partial):      return tokens.orange
        case (.storybook, .partial):  return Color(hex: "FFF1E3")
        default:                      return tokens.surface
        }
    }

    /// 非預設描邊：已完成（C 用淡描邊）、審核中（C 用暖黃虛線）、退回（C 用淡粉）。
    private var cardBorder: Color? {
        guard isStyled else { return nil }
        switch (visualStyle, task.status) {
        case (_, .approved):          return tokens.doneBorder
        case (_, .submitted):         return tokens.reviewBorder
        case (.storybook, .rejected): return Color(hex: "FFD0DA")
        default:                      return nil
        }
    }

    /// C 的已完成與審核中列不加陰影（§2.3）。
    private var cardFlat: Bool {
        visualStyle == .storybook && (isApproved || isSubmitted)
    }

    /// C 的審核中卡用 1.5pt 暖黃虛線框。
    private var cardBorderDash: Bool {
        visualStyle == .storybook && isSubmitted
    }

    /// 類別圖示圓的底色：待完成用類別淡色；已完成／審核中改白圓
    /// （C 的審核中用暖橘淡底，對照 C-today 第四張卡）。
    private var iconCircle: (fill: Color, icon: Color) {
        guard isStyled else {
            return (Color.forCategory(task.taskCategory).opacity(0.5), theme.ink)
        }
        let category = tokens.categoryIcon(task.taskCategory)
        switch (visualStyle, task.status) {
        case (_, .approved):         return (tokens.surface, tokens.ink)
        case (.candy, .submitted):   return (tokens.surface, tokens.ink)
        case (.storybook, .submitted): return (Color(hex: "FFF1E3"), Color(hex: "B4471A"))
        default:                     return category
        }
    }

    var body: some View {
        DoodleCard(
            background: cardBackground,
            cornerRadius: isStyled ? (visualStyle == .candy ? 24 : 22) : nil,
            border: cardBorder,
            flat: cardFlat,
            borderDash: cardBorderDash
        ) {
            HStack(spacing: isStyled ? 12 : 14) {
                // Category icon — 1.17：46pt 無框圓（1.16 是 56pt＋3pt 墨框）
                Image(storedSymbol: task.taskIcon)
                    .font(.system(size: isStyled ? 22 : 26, weight: .bold))
                    .foregroundStyle(isStyled ? iconCircle.icon : theme.ink)
                    .frame(width: isStyled ? 46 : 56, height: isStyled ? 46 : 56)
                    .background(
                        Circle().fill(iconCircle.fill)
                    )
                    .overlay(
                        Circle().stroke(theme.ink, lineWidth: isStyled ? 0 : 3)
                    )

                // Task info
                VStack(alignment: .leading, spacing: isStyled ? 4 : 6) {
                    // 補救任務（1.9 約定）在 classic 帶 🤝 前綴；B／C 依設計稿
                    // （B-today.dc.html:116）改成星星後面的「賺回星星」膠囊，
                    // 標題本身不再加 emoji。
                    // 1.17：B／C 不再畫刪除線，完成改由整張卡換色＋徽章表示。
                    Text(task.isMakeup && !isStyled ? "🤝 \(task.taskTitle)" : task.taskTitle)
                        .font(titleFont)
                        .foregroundStyle(isStyled ? tokens.ink : theme.ink)
                        .strikethrough(isApproved && !isStyled)

                    HStack(spacing: isStyled ? 6 : 8) {
                        // Stars
                        HStack(spacing: 2) {
                            ForEach(0..<task.maxPoints, id: \.self) { _ in
                                if isStyled {
                                    StyleStar(size: 14)
                                } else {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(theme.starIcon)
                                }
                            }
                        }
                        .accessibilityElement()
                        .accessibilityLabel(Text("\(task.maxPoints) 顆星"))
                        if isStyled, task.isMakeup {
                            makeupPill
                        }
                        statusBadge
                    }

                    // 家長填的退回理由，原本從未顯示（1.12.2）。
                    if task.status == .rejected, let reason = task.rejectionReason, !reason.isEmpty {
                        Text("💬 \(reason)")
                            .font(isStyled ? .styleCaption(12.5) : .doodleHandwrite(13))
                            .foregroundStyle(isStyled ? tokens.inkSoft : theme.inkSoft)
                            .lineLimit(2)
                    }

                    // 1.13：部分通過不再是只有「?」的死路——說明已結案、拿到一半星星。
                    if task.status == .partial {
                        Text("👍 做了一部分，先拿一半星星")
                            .font(isStyled ? .styleCaption(12.5) : .doodleHandwrite(13))
                            .foregroundStyle(isStyled ? tokens.ink : theme.inkSoft)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 0)

                // Action button
                statusView
            }
            .padding(.vertical, isStyled ? 9 : 14)
            .padding(.leading, isStyled ? 10 : 14)
            .padding(.trailing, isStyled ? 10 : 14)
        }
        // 1.16 的半透明遮罩只留給 classic（小孩端實際上不會走到）。
        .opacity(isApproved && !isStyled ? 0.65 : 1.0)
    }

    private var titleFont: Font {
        switch visualStyle {
        case .candy:     return .styleTitle(18)
        case .storybook: return .styleTitle(17)
        case .classic, .doodle: return .doodleDisplay(19)
        }
    }

    /// B 的已完成徽章 −8°／+6° 交錯（§1.1 `done`）。用 UUID 的第一個位元組決定，
    /// 同一張卡每次啟動都倒向同一邊（`hashValue` 每個 process 不同，不能用）。
    private var doneBadgeTilt: Double {
        task.id.uuid.0.isMultiple(of: 2) ? -8 : 6
    }

    /// 補救任務（1.9 約定）的「賺回星星」膠囊——設計稿 B-today.dc.html:116
    /// 的 `#FFE0EC` 粉底 12/700；C 沒有對應元件，改用同語意的 exercise 淡底
    /// `#FFEDF1`＋`#C92F55` 字，和 C 其他狀態膠囊同一畫法（無框、無旋轉）。
    private var makeupPill: some View {
        Text("賺回星星")
            .font(.styleCaption(12))
            .foregroundStyle(visualStyle == .candy ? tokens.ink : Color(hex: "C92F55"))
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color(hex: visualStyle == .candy ? "FFE0EC" : "FFEDF1")))
            .fixedSize()
    }

    /// 狀態小字（§3.1 TodayView:662-688）。B 一律墨色 13/900（糖果色底上
    /// `inkSoft` 對比不足）；C 用語意字色，審核中再加一顆淡黃膠囊。
    @ViewBuilder
    private var statusBadge: some View {
        if isStyled {
            switch task.status {
            case .submitted:
                if visualStyle == .candy {
                    styledBadgeText("審核中…", color: tokens.ink)
                } else {
                    styledBadgeText("審核中…", color: tokens.reviewText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color(hex: "FFF4D6")))
                }
            case .approved:
                styledBadgeText("完成了！", color: tokens.doneText)
            case .rejected:
                styledBadgeText("再試試", color: visualStyle == .candy ? tokens.ink : tokens.dangerText)
            case .expired:
                styledBadgeText("過期了", color: tokens.inkSoft)
            case .partial:
                styledBadgeText("部分完成", color: visualStyle == .candy ? tokens.ink : Color(hex: "A0421A"))
            default:
                EmptyView()
            }
        } else {
            legacyStatusBadge
        }
    }

    private func styledBadgeText(_ key: LocalizedStringKey, color: Color) -> some View {
        Text(key)
            .font(.styleTitle(visualStyle == .candy ? 13 : 12))
            .foregroundStyle(color)
    }

    /// 1.16 原樣。
    @ViewBuilder
    private var legacyStatusBadge: some View {
        switch task.status {
        case .submitted:
            Text("審核中…")
                .font(.doodleHandwrite(13))
                .foregroundStyle(theme.orangeText)
        case .approved:
            Text("✓ 完成")
                .font(.doodleHandwrite(13))
                .foregroundStyle(theme.greenText)
        case .rejected:
            Text("再試試")
                .font(.doodleHandwrite(13))
                .foregroundStyle(theme.redText)
        case .expired:
            Text("過期了")
                .font(.doodleHandwrite(13))
                .foregroundStyle(theme.inkSoft)
        case .partial:
            Text("部分完成")
                .font(.doodleHandwrite(13))
                .foregroundStyle(theme.orangeText)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch task.status {
        case .pending:
            Button(action: onComplete) {
                switch visualStyle {
                case .candy:
                    // B（B-today）：52pt 糖果色圓＋4pt 白邊＋帶色柔影、墨色勾。
                    // 和已完成的白色徽章（綠勾）底色相反，不會被看成已完成。
                    Image(systemName: "checkmark")
                        .font(.system(size: 20, weight: .black))
                        .foregroundStyle(tokens.ink)
                        .frame(width: 52, height: 52)
                        .background(
                            Circle()
                                .fill(tokens.candy)
                                .shadow(color: tokens.shadowTint.opacity(0.40), radius: 6, x: 0, y: 6)
                        )
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 4))
                case .storybook:
                    // C（C-today）：52pt 白圓＋2.5pt 按鈕色框、按鈕色勾、淡柔影。
                    Image(systemName: "checkmark")
                        .font(.system(size: 20, weight: .black))
                        .foregroundStyle(tokens.button)
                        .frame(width: 52, height: 52)
                        .background(
                            Circle()
                                .fill(tokens.surface)
                                .shadow(color: tokens.shadowTint.opacity(0.18), radius: 5, x: 0, y: 4)
                        )
                        .overlay(Circle().strokeBorder(tokens.button, lineWidth: 2.5))
                case .classic, .doodle:
                    Image(systemName: "checkmark")
                        .font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(theme.ink)
                        .frame(width: 48, height: 48)
                        .background(Circle().fill(theme.lime))
                        .overlay(Circle().stroke(theme.ink, lineWidth: 3))
                        .background(Circle().fill(theme.ink).offset(x: 2, y: 3))
                }
            }
            .buttonStyle(.plain)

        case .submitted:
            if isStyled {
                // B：白色沙漏徽章；C：淡黃圓＋深黃沙漏（§1.5「審核中」）。
                styledStatusBadgeCircle(
                    icon: "hourglass",
                    fill: visualStyle == .candy ? tokens.surface : Color(hex: "FFF4D6"),
                    iconColor: visualStyle == .candy ? tokens.ink : Color(hex: "9A6700")
                )
                .accessibilityLabel(Text("等爸媽確認"))
            } else {
                Image(systemName: "hourglass")
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundStyle(theme.ink)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(theme.orange))
                    .overlay(Circle().stroke(theme.ink, lineWidth: 3))
            }

        case .approved:
            switch visualStyle {
            case .candy:
                // B：44pt 白色徽章＋深綠勾 #1F7A3A，旋轉 −8°、綠色柔影。
                Image(systemName: "checkmark")
                    .font(.system(size: 20, weight: .black))
                    .foregroundStyle(tokens.doneCheck)
                    .frame(width: 44, height: 44)
                    .background(
                        Circle()
                            .fill(tokens.doneBadgeFill)
                            .shadow(color: Color(red: 70 / 255, green: 170 / 255, blue: 60 / 255).opacity(0.30),
                                    radius: 5, x: 0, y: 4)
                    )
                    .rotationEffect(.degrees(doneBadgeTilt))
                    .frame(width: 52, height: 52)
                    .accessibilityElement()
                    .accessibilityLabel(Text("已完成"))
            case .storybook:
                // C：44pt 主題按鈕色實心圓＋白勾，右上角小星星。
                Image(systemName: "checkmark")
                    .font(.system(size: 20, weight: .black))
                    .foregroundStyle(tokens.doneCheck)
                    .frame(width: 44, height: 44)
                    .background(
                        Circle()
                            .fill(tokens.doneBadgeFill)
                            .shadow(color: tokens.shadowTint.opacity(0.30), radius: 5, x: 0, y: 4)
                    )
                    .frame(width: 52, height: 52)
                    .overlay(alignment: .topTrailing) {
                        StarShape()
                            .fill(tokens.starFill)
                            .frame(width: 12, height: 12)
                    }
                    .accessibilityElement()
                    .accessibilityLabel(Text("已完成"))
            case .classic, .doodle:
                Image(systemName: "checkmark")
                    .font(.system(size: 22, weight: .heavy))
                    .foregroundStyle(theme.ink)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(theme.green))
                    .overlay(Circle().stroke(theme.ink, lineWidth: 3))
            }

        case .rejected:
            // 被退回的任務（一般或補救）都可直接重做——按鈕重新提交（1.12.2）。
            Button(action: onComplete) {
                if isStyled {
                    // 設計稿沒畫「退回」；依 §3.1 的建議配色：B 白圓＋深紅迴轉鈕、
                    // C 白圓＋1.5pt 淡粉框＋深紅圖示。點擊範圍維持 52pt。
                    Image(systemName: "arrow.uturn.left")
                        .font(.system(size: 20, weight: .black))
                        .foregroundStyle(tokens.dangerText)
                        .frame(width: 52, height: 52)
                        .background(
                            Circle()
                                .fill(tokens.surface)
                                .shadow(color: tokens.cardShadowColor, radius: 5, x: 0, y: 4)
                        )
                        .overlay(
                            Circle().strokeBorder(
                                visualStyle == .candy ? Color.white : tokens.dangerBorder,
                                lineWidth: visualStyle == .candy ? 4 : 1.5
                            )
                        )
                } else {
                    Image(systemName: "arrow.uturn.left")
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(theme.ink)
                        .frame(width: 48, height: 48)
                        .background(Circle().fill(theme.red))
                        .overlay(Circle().stroke(theme.ink, lineWidth: 3))
                        .background(Circle().fill(theme.ink).offset(x: 2, y: 3))
                }
            }
            .buttonStyle(.plain)

        case .partial:
            // 半顆星＝「做了一部分、拿一半星星」，已結案（1.13 取代原本的「?」）。
            if isStyled {
                styledStatusBadgeCircle(
                    icon: "star.leadinghalf.filled",
                    fill: tokens.surface,
                    iconColor: visualStyle == .candy ? tokens.ink : Color(hex: "A0421A")
                )
                .accessibilityLabel(Text("部分完成"))
            } else {
                Image(systemName: "star.leadinghalf.filled")
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundStyle(theme.ink)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(theme.orange))
                    .overlay(Circle().stroke(theme.ink, lineWidth: 3))
            }

        case .expired:
            if isStyled {
                // 1.17：過期不可再用半透明（§5.2），改成淡底圓＋次要色時鐘。
                styledStatusBadgeCircle(
                    icon: "clock.badge.xmark",
                    fill: visualStyle == .candy ? tokens.bg : tokens.warmGray,
                    iconColor: tokens.inkSoft
                )
                .accessibilityLabel(Text("過期了"))
            } else {
                Image(systemName: "clock.badge.xmark")
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundStyle(theme.inkSoft)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(theme.creamDeep))
                    .overlay(Circle().stroke(theme.inkSoft, lineWidth: 3))
            }
        }
    }

    /// B／C 共用的 44pt 狀態徽章（外框 52pt 保持和完成按鈕同寬、行高對齊）。
    private func styledStatusBadgeCircle(
        icon: String,
        fill: Color,
        iconColor: Color
    ) -> some View {
        Image(systemName: icon)
            .font(.system(size: 19, weight: .heavy))
            .foregroundStyle(iconColor)
            .frame(width: 44, height: 44)
            .background(Circle().fill(fill))
            .frame(width: 52, height: 52)
            .accessibilityElement()
    }
}

struct CelebrationView: View {
    let onDismiss: () -> Void
    @Environment(\.doodleTheme) private var theme
    /// 1.17（§3「CelebrationView」）：夜空遮罩保留，卡片改白底、不旋轉；
    /// B 4pt 白邊＋黃柔影，C 1.5pt 邊；按鈕 B `.primary`／C `.darkInk`。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { !visualStyle.isLegacyLook }

    /// Reduce Motion：煙火退化為靜態 ScatteredStars＋卡片
    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    var body: some View {
        ZStack {
            // 夜空 ink 遮罩：慶典固定深紫夜空（深色底煙火才有發光感）
            CelebrationFX.nightSky
                .opacity(0.94)
                .ignoresSafeArea()
                .onTapGesture { onDismiss() }

            // 煙火層（遮罩與卡片之間）：四發交錯連放循環
            Group {
                if reduceMotion {
                    ScatteredStars(count: 14)
                } else {
                    DoodleFireworksView()
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            DoodleCard(
                background: isStyled ? tokens.surface : theme.paper,
                tilt: isStyled ? 0 : -2.5,
                shadowLarge: true
            ) {
                VStack(spacing: 14) {
                    MascotView(mood: .cheer, size: 96, accent: theme.yellow)
                    WigglyText(
                        text: String(localized: "太棒了！"),
                        font: isStyled ? .styleDisplay(32) : .doodleDisplay(36)
                    )
                    Text("全部任務都完成了！")
                        .font(isStyled ? .styleBody(16) : .doodleHandwrite(18))
                        .foregroundStyle(isStyled ? tokens.inkSoft : theme.inkSoft)

                    Button("繼續") { onDismiss() }
                        .buttonStyle(.doodle(visualStyle == .storybook ? .darkInk : .primary))
                        .padding(.top, 8)
                }
                .padding(28)
            }
            .padding(32)
        }
        .transition(.opacity)
        .onAppear {
            let impact = UINotificationFeedbackGenerator()
            impact.notificationOccurred(.success)
        }
    }
}
