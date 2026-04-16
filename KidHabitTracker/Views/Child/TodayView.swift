import SwiftUI
import SwiftData

struct TodayView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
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
            .background(Color.appBackground)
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
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("哈囉，\(child?.name ?? "")！")
                    .font(.title2)
                    .fontWeight(.bold)
                Text("今天有 \(totalCount) 個任務等你完成")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let streak = child?.streakRecord {
                StreakBadgeView(streak: streak.currentStreak)
            }
        }
    }

    private var progressSection: some View {
        HStack(spacing: 16) {
            ProgressRingView(progress: progress, lineWidth: 8, size: 56)
                .overlay {
                    Text("\(completedCount)/\(totalCount)")
                        .font(.caption)
                        .fontWeight(.semibold)
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(progressMessage)
                    .font(.subheadline)
                    .fontWeight(.medium)
                if completedCount == totalCount && totalCount > 0 {
                    Text("太棒了！全部完成！")
                        .font(.caption)
                        .foregroundStyle(Color.appSuccess)
                }
            }
            Spacer()
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 8, y: 4)
        )
    }

    private var progressMessage: String {
        if totalCount == 0 { return "今天沒有任務" }
        if completedCount == totalCount { return "全部完成！" }
        if completedCount == 0 { return "加油，開始做任務吧！" }
        return "繼續加油，還剩 \(totalCount - completedCount) 個！"
    }

    private var taskListSection: some View {
        VStack(spacing: 12) {
            ForEach(todaysTasks, id: \.id) { task in
                TaskCardView(task: task) {
                    submitTask(task)
                }
            }
        }
    }

    private func submitTask(_ task: TaskInstance) {
        guard task.status == .pending else { return }
        task.status = .submitted
        task.submittedAt = Date()
        do { try modelContext.save() } catch { saveError = error.localizedDescription }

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

    var body: some View {
        HStack(spacing: 12) {
            // Category icon
            Image(systemName: task.taskIcon)
                .font(.title2)
                .foregroundStyle(Color.forCategory(task.taskCategory))
                .frame(width: 44, height: 44)
                .background(
                    Circle()
                        .fill(Color.forCategory(task.taskCategory).opacity(0.15))
                )

            // Task info
            VStack(alignment: .leading, spacing: 4) {
                Text(task.taskTitle)
                    .font(.body)
                    .fontWeight(.medium)
                    .strikethrough(task.status == .approved)

                // Stars
                HStack(spacing: 2) {
                    ForEach(0..<task.maxPoints, id: \.self) { _ in
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.starGold)
                    }
                }
            }

            Spacer()

            // Status / action button
            statusView
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.04), radius: 6, y: 3)
        )
        .opacity(task.status == .approved ? 0.7 : 1.0)
    }

    @ViewBuilder
    private var statusView: some View {
        switch task.status {
        case .pending:
            Button(action: onComplete) {
                Image(systemName: "checkmark.circle")
                    .font(.title)
                    .foregroundStyle(Color.appSuccess)
            }
            .frame(width: 44, height: 44)

        case .submitted:
            Image(systemName: "clock.fill")
                .font(.title2)
                .foregroundStyle(Color.appSecondary)

        case .approved:
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(Color.appSuccess)

        case .rejected:
            VStack(spacing: 2) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.appDanger)
                if let reason = task.rejectionReason {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(Color.appDanger)
                }
            }

        case .partial:
            Image(systemName: "checkmark.circle.badge.questionmark")
                .font(.title2)
                .foregroundStyle(Color.appSecondary)

        case .expired:
            Image(systemName: "clock.badge.xmark")
                .font(.title2)
                .foregroundStyle(Color.gray)
        }
    }
}

struct CelebrationView: View {
    let onDismiss: () -> Void
    @State private var particles: [(id: Int, x: CGFloat, y: CGFloat, color: Color)] = []

    var body: some View {
        ZStack {
            Color.black.opacity(0.3)
                .ignoresSafeArea()
                .onTapGesture { onDismiss() }

            VStack(spacing: 16) {
                Text("🎉")
                    .font(.system(size: 64))
                Text("太棒了！")
                    .font(.largeTitle)
                    .fontWeight(.bold)
                    .foregroundStyle(.white)
                Text("全部任務都完成了！")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.8))

                Button("繼續") { onDismiss() }
                    .font(.headline)
                    .foregroundStyle(Color.appPrimary)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(.white))
                    .padding(.top, 16)
            }
        }
        .transition(.opacity)
        .onAppear {
            let impact = UINotificationFeedbackGenerator()
            impact.notificationOccurred(.success)
        }
    }
}
