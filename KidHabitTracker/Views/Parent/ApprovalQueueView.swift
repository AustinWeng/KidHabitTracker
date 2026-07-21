import SwiftUI
import SwiftData

struct ApprovalQueueView: View {
    @Environment(AppState.self) private var appState
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \TaskInstance.submittedAt) private var allTaskInstances: [TaskInstance]
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    private var pendingTasks: [TaskInstance] {
        allTaskInstances.filter { $0.status == .submitted }
    }

    /// Tasks reviewed (approved/rejected/partial) within the current week,
    /// newest first.
    private var weekReviewedTasks: [TaskInstance] {
        let weekStart = Calendar.current.date(
            byAdding: .day,
            value: -7,
            to: Calendar.current.startOfDay(for: Date())
        ) ?? Date()
        let reviewedStatuses: Set<TaskStatus> = [.approved, .rejected, .partial]
        return allTaskInstances
            .filter { reviewedStatuses.contains($0.status) }
            .filter { ($0.reviewedAt ?? Date.distantPast) >= weekStart }
            .sorted { ($0.reviewedAt ?? Date.distantPast) > ($1.reviewedAt ?? Date.distantPast) }
    }

    @State private var showRejectSheet = false
    @State private var rejectingTask: TaskInstance?
    @State private var rejectionReason = ""
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Group {
                if pendingTasks.isEmpty && weekReviewedTasks.isEmpty {
                    emptyState
                } else {
                    taskList
                }
            }
            .background { DoodlePaperBackground() }
            .navigationTitle("審核任務")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.paper, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    DoodleNavCircleButton(systemName: "house.fill", accessibility: "回總覽") {
                        appState.selectedParentTab = 0
                    }
                }
                ToolbarItem(placement: .principal) {
                    Text("審核任務")
                        .font(.doodleTitle(20))
                        .foregroundStyle(theme.ink)
                }
            }
            .sheet(isPresented: $showRejectSheet) {
                rejectSheet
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

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 44))
                .foregroundStyle(theme.green)
            Text("沒有待審核的任務")
                .font(.doodleHandwrite(18))
                .foregroundStyle(theme.ink)
            Text("小朋友提交任務後會出現在這裡")
                .font(.doodleBody(14))
                .foregroundStyle(theme.inkSoft)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .doodleCardStyle(background: theme.cream)
        .padding(.trailing, DoodleTokens.shadowOffset.width)
        .padding(.bottom, DoodleTokens.shadowOffset.height)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var taskList: some View {
        List {
            if !pendingTasks.isEmpty {
                Section {
                    ForEach(pendingTasks, id: \.id) { task in
                        ApprovalRow(task: task) { action in
                            handleAction(action, for: task)
                        }
                        .padding(14)
                        .doodleCardStyle(background: theme.cream)
                        .doodleListRow()
                    }
                } header: {
                    DoodleSectionHeader(text: "待審核")
                }
            }

            if !weekReviewedTasks.isEmpty {
                Section {
                    ForEach(Array(weekReviewedTasks.enumerated()), id: \.element.id) { index, task in
                        ReviewedTaskRow(task: task)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .doodleCardStyle(
                                background: index.isMultiple(of: 2) ? theme.paper : theme.cream,
                                cornerRadius: 16
                            )
                            .doodleListRow(vertical: 3)
                    }
                } header: {
                    DoodleSectionHeader(text: "本週已審核")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    private var rejectSheet: some View {
        NavigationStack {
            ZStack {
                DoodlePaperBackground()
                VStack(spacing: 16) {
                    DoodleFormCard(title: "退回原因") {
                        TextField("告訴小朋友哪裡需要改進...", text: $rejectionReason)
                            .font(.doodleHandwrite(16))
                            .foregroundStyle(theme.ink)
                            .doodleFieldBox(fill: theme.paper)
                        Text("例如：碗還沒擦乾喔")
                            .font(.doodleBody(13))
                            .foregroundStyle(theme.inkSoft)
                    }
                    Spacer()
                }
                .padding(20)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.paper, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: "取消") {
                        showRejectSheet = false
                        rejectionReason = ""
                    }
                }
                ToolbarItem(placement: .principal) {
                    Text("退回任務")
                        .font(.doodleTitle(20))
                        .foregroundStyle(theme.ink)
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: "確定退回", fill: theme.red) {
                        if let task = rejectingTask {
                            rejectTask(task)
                        }
                        showRejectSheet = false
                        rejectionReason = ""
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func handleAction(_ action: ApprovalAction, for task: TaskInstance) {
        switch action {
        case .approve:
            approveTask(task)
        case .reject:
            rejectingTask = task
            showRejectSheet = true
        case .partial:
            partialApproveTask(task)
        }
    }

    private func approveTask(_ task: TaskInstance) {
        guard task.status == .submitted else { return }
        task.status = .approved
        task.reviewedAt = Date()
        task.updatedAt = Date()
        if let child = task.assignment?.assignedTo {
            PointsService.awardPoints(for: task, child: child)
            if TaskSchedulerService.allTasksCompletedToday(for: child) {
                PointsService.updateStreak(for: child)
                _ = PointsService.checkDailyBonus(for: child, family: families.first)
            }
        }
        suppressDailyReminderIfEveryoneDone()
        NotificationService.notifyChildTaskReviewed(taskTitle: task.taskTitle, approved: true)
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
        if let fam = families.first { CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext) }
    }

    /// S2.2.5: once EVERY child's tasks for today are approved, today's
    /// "還沒完成喔" reminder is pointless noise — withdraw it. Children with
    /// no tasks scheduled today don't block the check.
    private func suppressDailyReminderIfEveryoneDone() {
        let children = allProfiles.filter { $0.role == .child }
        guard !children.isEmpty else { return }
        let everyoneDone = children.allSatisfy { child in
            TaskSchedulerService.todaysTotalCount(for: child) == 0
                || TaskSchedulerService.allTasksCompletedToday(for: child)
        }
        if everyoneDone {
            NotificationService.suppressDailyReminderForToday(childNames: children.map(\.name))
        }
    }

    private func rejectTask(_ task: TaskInstance) {
        // Mirror the approve/partial guards so a re-tapped rejected task
        // doesn't re-send a notification or clobber the original rejection reason.
        guard task.status == .submitted else { return }
        task.status = .rejected
        task.rejectionReason = rejectionReason.isEmpty ? nil : rejectionReason
        task.reviewedAt = Date()
        task.updatedAt = Date()
        NotificationService.notifyChildTaskReviewed(taskTitle: task.taskTitle, approved: false)
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
        if let fam = families.first { CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext) }
    }

    private func partialApproveTask(_ task: TaskInstance) {
        guard task.status == .submitted else { return }
        task.status = .partial
        task.reviewedAt = Date()
        task.updatedAt = Date()
        if let child = task.assignment?.assignedTo {
            PointsService.awardPoints(for: task, child: child, partial: true)
        }
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
        if let fam = families.first { CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext) }
    }
}

enum ApprovalAction {
    case approve, reject, partial
}

/// Read-only row used in the "this week reviewed" section.
struct ReviewedTaskRow: View {
    let task: TaskInstance

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(
                name: task.childName,
                iconName: task.childAvatar,
                size: 32,
                showLabel: false,
                imageData: task.childAvatarImageData
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(task.taskTitle)
                    .font(.doodleHandwrite(16))
                    .foregroundStyle(theme.ink)
                HStack(spacing: 6) {
                    Text(task.childName)
                        .font(.doodleBody(12))
                        .foregroundStyle(theme.inkSoft)
                    if let reviewedAt = task.reviewedAt {
                        Text("·")
                            .font(.doodleBody(12))
                            .foregroundStyle(theme.inkSoft.opacity(0.7))
                        Text(reviewLabel(reviewedAt))
                            .font(.doodleBody(12))
                            .foregroundStyle(theme.inkSoft)
                    }
                }
            }

            Spacer()

            // 語意色貼紙：通過綠、退回紅、部分橘
            DoodleStickerChip(
                text: statusLabel,
                fill: statusFill,
                textColor: theme.ink,
                font: .doodleHandwrite(12)
            )
        }
    }

    private var statusLabel: String {
        switch task.status {
        case .approved: return "通過"
        case .rejected: return "退回"
        case .partial: return "部分"
        default: return ""
        }
    }

    private var statusFill: Color {
        switch task.status {
        case .approved: return theme.green
        case .rejected: return theme.red
        case .partial: return theme.orange
        default: return theme.paper
        }
    }

    private func reviewLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh-Hant_TW")
        formatter.dateFormat = "M/d HH:mm"
        return formatter.string(from: date)
    }
}

struct ApprovalRow: View {
    let task: TaskInstance
    let onAction: (ApprovalAction) -> Void

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(spacing: 14) {
            // Task info
            HStack(spacing: 12) {
                AvatarView(
                    name: task.childName,
                    iconName: task.childAvatar,
                    size: 36,
                    showLabel: false,
                    imageData: task.childAvatarImageData
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(task.taskTitle)
                        .font(.doodleHandwrite(17))
                        .foregroundStyle(theme.ink)
                    HStack(spacing: 8) {
                        Text(task.childName)
                            .font(.doodleBody(13))
                            .foregroundStyle(theme.inkSoft)
                        if let time = task.submittedAt {
                            Text(time.timeString)
                                .font(.doodleBody(13))
                                .foregroundStyle(theme.inkSoft.opacity(0.7))
                        }
                    }
                }

                Spacer()

                // Point value
                HStack(spacing: 2) {
                    ForEach(0..<task.maxPoints, id: \.self) { _ in
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(theme.gold)
                    }
                }
            }

            // Action buttons — .borderless so each button gets its own hit
            // target inside the List row; otherwise a tap on any of the three
            // triggers the first button's action (reject sheet). The doodle
            // face lives in the label (DoodleActionLabel), not a ButtonStyle,
            // to keep that hit-target behaviour intact. Semantic hues stay:
            // reject red / partial orange / approve green.
            HStack(spacing: 12) {
                Button {
                    onAction(.reject)
                } label: {
                    DoodleActionLabel(text: "退回", fill: theme.red)
                }
                .buttonStyle(.borderless)

                Button {
                    onAction(.partial)
                } label: {
                    DoodleActionLabel(text: "部分", fill: theme.orange)
                }
                .buttonStyle(.borderless)

                Button {
                    onAction(.approve)
                } label: {
                    DoodleActionLabel(text: "通過", fill: theme.green)
                }
                .buttonStyle(.borderless)
            }
        }
    }
}
