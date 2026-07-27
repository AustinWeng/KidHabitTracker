import SwiftUI
import SwiftData

struct TodayView: View {
    @Environment(AppState.self) private var appState
    /// Subscribes this view to palette switches so the Color.doodle*
    /// snapshot aliases below re-resolve (see the note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    @Query private var families: [Family]
    @State private var showCelebration = false
    @State private var saveError: String?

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
        return allProfiles.first { $0.id == id }
    }

    private var todaysTasks: [TaskInstance] {
        guard let child else { return [] }
        return TaskSchedulerService.todaysTasks(for: child)
    }

    private var completedCount: Int {
        todaysTasks.filter { $0.status == .approved }.count
    }

    private var totalCount: Int {
        todaysTasks.count
    }

    private var progress: Double {
        guard totalCount > 0 else { return 0 }
        return Double(completedCount) / Double(totalCount)
    }

    /// 全完成判定：今天有任務，且每一個都經家長核可（approved）。
    /// 煙火大秀等「真正的 100%」—— 小孩提交完只是交卷，家長檢查完
    /// 才慶祝。自動首播（autoCelebrateIfNeeded）與進度卡重播共用此判定。
    private var allTasksDone: Bool {
        totalCount > 0 && todaysTasks.allSatisfy { $0.status == .approved }
    }

    /// 全部交卷判定：每一個任務都已提交或已核可（沒有還能動手做的）。
    /// 用來在小孩交出最後一項時給溫和回饋（進度卡文案），不放煙火。
    private var allSubmitted: Bool {
        totalCount > 0 && todaysTasks.allSatisfy { $0.status == .submitted || $0.status == .approved }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DoodleAtmosphere()
                ScrollView {
                    VStack(spacing: 20) {
                        // Header
                        headerSection

                        // Progress
                        progressSection

                        // Task list
                        taskListSection
                    }
                    .padding()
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
                        StarCountView(count: child?.currentStars ?? 0, fontSize: .body)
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
                    }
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
                // fireworks＝直接呈現全完成慶祝 overlay；fountain＝循環播放星星噴泉；
                // complete＝今日任務全數改為已核可 —— 資料變成全 approved 後
                // 會經 autoCelebrateIfNeeded 自動放一次煙火（同正式邏輯），
                // dismiss 後可驗 100% 進度卡＋「點我再看煙火」提示。
                let args = ProcessInfo.processInfo.arguments
                if let arg = args.first(where: { $0.hasPrefix("-screenshotCelebration=") }) {
                    switch String(arg.dropFirst("-screenshotCelebration=".count)) {
                    case "fireworks": showCelebration = true
                    case "fountain": fountainLoopMode = true
                    case "complete": approveAllTodaysTasks()
                    default: break
                    }
                }
                #endif
                // 進頁保底檢查：家長在別的畫面審完、或跨裝置 sync 已入庫時，
                // 小孩切回今天頁就補放當日首播煙火。
                autoCelebrateIfNeeded()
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
        floatingLabel = FloatingLabel(id: UUID(), text: "+\(event.points) ⭐️ 待確認")
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            MascotView(mood: completedCount == totalCount && totalCount > 0 ? .cheer : .happy, size: 56)
                .rotationEffect(.degrees(-3))

            VStack(alignment: .leading, spacing: 4) {
                Text("哈囉，\(child?.name ?? "")！")
                    .font(.doodleDisplay(26))
                    .foregroundStyle(Color.doodleInk)
                Text("今天有 \(totalCount) 個任務")
                    .font(.doodleBody(15))
                    .foregroundStyle(Color.doodleInkSoft)
            }
            Spacer()
            if let streak = child?.streakRecord {
                StreakBadgeView(streak: streak.currentStreak)
            }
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

    private var progressCard: some View {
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
                        WigglyText(text: "全部完成！", font: .doodleScribble(22), color: Color.appSuccess)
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
        if totalCount == 0 { return "今天沒有任務" }
        if completedCount == totalCount { return "今天太棒了！" }
        // 全部交卷、還在等家長檢查：溫和告知（取代誤導的「還剩 N 個」），
        // 也是提交最後一項當下的即時回饋（不彈窗、不放煙火）。
        if allSubmitted { return "都交出去了！等家長檢查～" }
        if completedCount == 0 { return "加油，開始做任務吧！" }
        return "繼續加油，還剩 \(totalCount - completedCount) 個！"
    }

    private var taskListSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("今天的任務")
                    .font(.doodleDisplay(22))
                    .foregroundStyle(Color.doodleInk)
                    .scribbleUnderline()
                Spacer()
            }
            .padding(.top, 4)

            VStack(spacing: 12) {
                ForEach(todaysTasks, id: \.id) { task in
                    TaskCardView(task: task) {
                        submitTask(task)
                    }
                    // 卡片位置錨點：星星噴泉的噴出座標
                    .anchorPreference(key: TaskCardAnchorsKey.self, value: .bounds) {
                        [task.id: $0]
                    }
                }
            }
        }
    }

    private func submitTask(_ task: TaskInstance) {
        // Makeup tasks (1.9) can be re-submitted after a rejection — the
        // agreement stays open until the child earns the stars back.
        let resubmittableMakeup = task.isMakeup && task.status == .rejected
        guard task.status == .pending || resubmittableMakeup else { return }
        task.status = .submitted
        task.submittedAt = Date()
        task.updatedAt = Date()
        do {
            try modelContext.save()
            // Push the submission to the shared record so a parent on another
            // device actually sees it — without this the cross-device parent
            // never gets the pending review.
            if let fam = families.first {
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
        guard allTasksDone, let childId = child?.id else { return }
        let key = "fireworksCelebratedDate-\(childId.uuidString)"
        let today = Self.celebrationDayFormatter.string(from: Date())
        guard UserDefaults.standard.string(forKey: key) != today else { return }
        UserDefaults.standard.set(today, forKey: key)
        showCelebration = true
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
    /// -screenshotCelebration=complete：把今日任務全部改為已核可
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

    var body: some View {
        DoodleCard(background: task.status == .approved ? theme.lime.opacity(0.35) : theme.paper) {
            HStack(spacing: 14) {
                // Category icon — 56pt hard-bordered circle
                Image(systemName: task.taskIcon)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(theme.ink)
                    .frame(width: 56, height: 56)
                    .background(
                        Circle().fill(Color.forCategory(task.taskCategory).opacity(0.5))
                    )
                    .overlay(
                        Circle().stroke(theme.ink, lineWidth: 3)
                    )

                // Task info
                VStack(alignment: .leading, spacing: 6) {
                    // 補救任務（1.9 約定）帶 🤝 前綴，其餘外觀同一般任務卡。
                    Text(task.isMakeup ? "🤝 \(task.taskTitle)" : task.taskTitle)
                        .font(.doodleDisplay(19))
                        .foregroundStyle(theme.ink)
                        .strikethrough(task.status == .approved)

                    HStack(spacing: 8) {
                        // Stars
                        HStack(spacing: 2) {
                            ForEach(0..<task.maxPoints, id: \.self) { _ in
                                Image(systemName: "star.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(theme.gold)
                            }
                        }
                        statusBadge
                    }
                }

                Spacer()

                // Action button
                statusView
            }
            .padding(14)
        }
        .opacity(task.status == .approved ? 0.65 : 1.0)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch task.status {
        case .submitted:
            Text("審核中…")
                .font(.doodleHandwrite(13))
                .foregroundStyle(theme.orange)
        case .approved:
            Text("✓ 完成")
                .font(.doodleHandwrite(13))
                .foregroundStyle(theme.green)
        case .rejected:
            Text("再試試")
                .font(.doodleHandwrite(13))
                .foregroundStyle(theme.red)
        case .expired:
            Text("過期了")
                .font(.doodleHandwrite(13))
                .foregroundStyle(theme.inkSoft)
        case .partial:
            Text("部分完成")
                .font(.doodleHandwrite(13))
                .foregroundStyle(theme.orange)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch task.status {
        case .pending:
            Button(action: onComplete) {
                Image(systemName: "checkmark")
                    .font(.system(size: 22, weight: .heavy))
                    .foregroundStyle(theme.ink)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(theme.lime))
                    .overlay(Circle().stroke(theme.ink, lineWidth: 3))
                    .background(Circle().fill(theme.ink).offset(x: 2, y: 3))
            }
            .buttonStyle(.plain)

        case .submitted:
            Image(systemName: "hourglass")
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(theme.ink)
                .frame(width: 48, height: 48)
                .background(Circle().fill(theme.orange))
                .overlay(Circle().stroke(theme.ink, lineWidth: 3))

        case .approved:
            Image(systemName: "checkmark")
                .font(.system(size: 22, weight: .heavy))
                .foregroundStyle(theme.ink)
                .frame(width: 48, height: 48)
                .background(Circle().fill(theme.green))
                .overlay(Circle().stroke(theme.ink, lineWidth: 3))

        case .rejected:
            if task.isMakeup {
                // 補救任務被退回可直接重做（1.9）——按鈕重新提交。
                Button(action: onComplete) {
                    Image(systemName: "arrow.uturn.left")
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(theme.ink)
                        .frame(width: 48, height: 48)
                        .background(Circle().fill(theme.red))
                        .overlay(Circle().stroke(theme.ink, lineWidth: 3))
                        .background(Circle().fill(theme.ink).offset(x: 2, y: 3))
                }
                .buttonStyle(.plain)
            } else {
                Image(systemName: "arrow.uturn.left")
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundStyle(theme.ink)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(theme.red))
                    .overlay(Circle().stroke(theme.ink, lineWidth: 3))
            }

        case .partial:
            Image(systemName: "questionmark")
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(theme.ink)
                .frame(width: 48, height: 48)
                .background(Circle().fill(theme.orange))
                .overlay(Circle().stroke(theme.ink, lineWidth: 3))

        case .expired:
            Image(systemName: "clock.badge.xmark")
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(theme.inkSoft)
                .frame(width: 48, height: 48)
                .background(Circle().fill(theme.creamDeep))
                .overlay(Circle().stroke(theme.inkSoft, lineWidth: 3))
        }
    }
}

struct CelebrationView: View {
    let onDismiss: () -> Void
    @Environment(\.doodleTheme) private var theme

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

            DoodleCard(background: theme.paper, tilt: -2.5, shadowLarge: true) {
                VStack(spacing: 14) {
                    MascotView(mood: .cheer, size: 96, accent: theme.yellow)
                    WigglyText(text: "太棒了！", font: .doodleDisplay(36))
                    Text("全部任務都完成了！")
                        .font(.doodleHandwrite(18))
                        .foregroundStyle(theme.inkSoft)

                    Button("繼續") { onDismiss() }
                        .buttonStyle(.doodle(.primary))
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
