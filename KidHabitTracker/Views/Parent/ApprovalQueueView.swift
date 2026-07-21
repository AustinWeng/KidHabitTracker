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
            .background(Color.appBackground)
            .navigationTitle("審核任務")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        appState.selectedParentTab = 0
                    } label: {
                        Image(systemName: "house.fill")
                            .foregroundStyle(.secondary)
                    }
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
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 48))
                .foregroundStyle(Color.appSuccess.opacity(0.5))
            Text("沒有待審核的任務")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("小朋友提交任務後會出現在這裡")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var taskList: some View {
        List {
            if !pendingTasks.isEmpty {
                Section("待審核") {
                    ForEach(pendingTasks, id: \.id) { task in
                        ApprovalRow(task: task) { action in
                            handleAction(action, for: task)
                        }
                    }
                }
            }

            if !weekReviewedTasks.isEmpty {
                Section("本週已審核") {
                    ForEach(weekReviewedTasks, id: \.id) { task in
                        ReviewedTaskRow(task: task)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var rejectSheet: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("退回原因")
                    .font(.headline)

                TextField("告訴小朋友哪裡需要改進...", text: $rejectionReason)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)

                Text("例如：碗還沒擦乾喔")
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                Spacer()
            }
            .padding(.top, 20)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        showRejectSheet = false
                        rejectionReason = ""
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("確定退回") {
                        if let task = rejectingTask {
                            rejectTask(task)
                        }
                        showRejectSheet = false
                        rejectionReason = ""
                    }
                    .foregroundStyle(Color.appDanger)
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
                    .font(.body)
                HStack(spacing: 6) {
                    Text(task.childName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let reviewedAt = task.reviewedAt {
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text(reviewLabel(reviewedAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            statusPill
        }
        .padding(.vertical, 2)
    }

    private var statusPill: some View {
        Text(statusLabel)
            .font(.caption2)
            .fontWeight(.medium)
            .foregroundStyle(statusColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(statusColor.opacity(0.15)))
    }

    private var statusLabel: String {
        switch task.status {
        case .approved: return "通過"
        case .rejected: return "退回"
        case .partial: return "部分"
        default: return ""
        }
    }

    private var statusColor: Color {
        switch task.status {
        case .approved: return Color.appSuccess
        case .rejected: return Color.appDanger
        case .partial: return Color.appSecondary
        default: return .gray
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

    var body: some View {
        VStack(spacing: 12) {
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
                        .font(.body)
                        .fontWeight(.medium)
                    HStack(spacing: 8) {
                        Text(task.childName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let time = task.submittedAt {
                            Text(time.timeString)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer()

                // Point value
                HStack(spacing: 2) {
                    ForEach(0..<task.maxPoints, id: \.self) { _ in
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.starGold)
                    }
                }
            }

            // Action buttons — .borderless so each button gets its own hit
            // target inside the List row; otherwise a tap on any of the three
            // triggers the first button's action (reject sheet).
            HStack(spacing: 12) {
                Button {
                    onAction(.reject)
                } label: {
                    Text("退回")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundStyle(Color.appDanger)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.appDanger.opacity(0.1))
                        )
                }
                .buttonStyle(.borderless)

                Button {
                    onAction(.partial)
                } label: {
                    Text("部分")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundStyle(Color.appSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.appSecondary.opacity(0.1))
                        )
                }
                .buttonStyle(.borderless)

                Button {
                    onAction(.approve)
                } label: {
                    Text("通過")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.appSuccess)
                        )
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 8)
    }
}
