import SwiftUI
import SwiftData

struct ApprovalQueueView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \TaskInstance.submittedAt) private var allTaskInstances: [TaskInstance]

    private var pendingTasks: [TaskInstance] {
        allTaskInstances.filter { $0.status == .submitted }
    }

    @State private var showRejectSheet = false
    @State private var rejectingTask: TaskInstance?
    @State private var rejectionReason = ""

    var body: some View {
        NavigationStack {
            Group {
                if pendingTasks.isEmpty {
                    emptyState
                } else {
                    taskList
                }
            }
            .background(Color.appBackground)
            .navigationTitle("審核任務")
            .sheet(isPresented: $showRejectSheet) {
                rejectSheet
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
            ForEach(pendingTasks, id: \.id) { task in
                ApprovalRow(task: task) { action in
                    handleAction(action, for: task)
                }
            }
        }
        .listStyle(.plain)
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
        task.status = .approved
        task.reviewedAt = Date()
        if let child = task.assignment?.assignedTo {
            PointsService.awardPoints(for: task, child: child)
            // Check if all tasks done today -> update streak
            if TaskSchedulerService.allTasksCompletedToday(for: child) {
                PointsService.updateStreak(for: child)
                _ = PointsService.checkDailyBonus(for: child)
            }
        }
        try? modelContext.save()
    }

    private func rejectTask(_ task: TaskInstance) {
        task.status = .rejected
        task.rejectionReason = rejectionReason.isEmpty ? nil : rejectionReason
        task.reviewedAt = Date()
        try? modelContext.save()
    }

    private func partialApproveTask(_ task: TaskInstance) {
        task.status = .partial
        task.reviewedAt = Date()
        if let child = task.assignment?.assignedTo {
            PointsService.awardPoints(for: task, child: child, partial: true)
        }
        try? modelContext.save()
    }
}

enum ApprovalAction {
    case approve, reject, partial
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
                    showLabel: false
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

            // Action buttons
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
            }
        }
        .padding(.vertical, 8)
    }
}
