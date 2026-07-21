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
                }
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
        }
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

    private var progressSection: some View {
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
                }
                Spacer()
            }
            .padding(16)
        }
    }

    private var progressMessage: String {
        if totalCount == 0 { return "今天沒有任務" }
        if completedCount == totalCount { return "全部完成！" }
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
                }
            }
        }
    }

    private func submitTask(_ task: TaskInstance) {
        guard task.status == .pending else { return }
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

        // Show celebration if all submitted/approved
        let allDone = todaysTasks.allSatisfy { $0.status == .submitted || $0.status == .approved }
        if allDone {
            showCelebration = true
        }
    }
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
                    Text(task.taskTitle)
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
            Image(systemName: "arrow.uturn.left")
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(theme.ink)
                .frame(width: 48, height: 48)
                .background(Circle().fill(theme.red))
                .overlay(Circle().stroke(theme.ink, lineWidth: 3))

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

    var body: some View {
        ZStack {
            theme.ink.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { onDismiss() }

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
