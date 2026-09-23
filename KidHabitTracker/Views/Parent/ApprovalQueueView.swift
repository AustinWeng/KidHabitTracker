import SwiftUI
import SwiftData
import StoreKit

struct ApprovalQueueView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.requestReview) private var requestReview
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \TaskInstance.submittedAt) private var allTaskInstances: [TaskInstance]
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    /// WP2：另一台裝置刪除、等家長在總覽決定的小孩先隱藏（PendingChildDeletions）。
    @AppStorage(PendingChildDeletions.key) private var pendingChildDeletionsRaw = ""

    /// WP2：隱藏中的小孩的任務也不出現在審核清單。
    private func isVisible(_ task: TaskInstance) -> Bool {
        guard let owner = task.owningChild else { return true }
        return !PendingChildDeletions.parse(pendingChildDeletionsRaw).contains(owner.id)
    }

    private var pendingTasks: [TaskInstance] {
        allTaskInstances.filter { $0.status == .submitted && isVisible($0) }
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
            .filter { reviewedStatuses.contains($0.status) && isVisible($0) }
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
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    DoodleNavCircleButton(systemName: "house.fill", accessibility: String(localized: "回總覽")) {
                        appState.selectedParentTab = 0
                    }
                }
                ToolbarItem(placement: .principal) {
                    Text("審核任務")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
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
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 44))
                .foregroundStyle(theme.greenText)
            Text("沒有待審核的任務")
                .parentFont(.doodleHandwrite(18))
                .parentInk()
            Text("小朋友提交任務後會出現在這裡")
                .parentFont(.doodleBody(14))
                .parentInkSoft()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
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
                    DoodleSectionHeader(text: String(localized: "待審核"))
                }
            }

            if !weekReviewedTasks.isEmpty {
                Section {
                    ForEach(Array(weekReviewedTasks.enumerated()), id: \.element.id) { index, task in
                        ReviewedTaskRow(
                            task: task,
                            onApprove: task.status == .rejected ? { approveTask(task) } : nil
                        )
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .doodleCardStyle(
                                background: index.isMultiple(of: 2) ? theme.paper : theme.cream,
                                cornerRadius: 16
                            )
                            .doodleListRow(vertical: 3)
                    }
                } header: {
                    DoodleSectionHeader(text: String(localized: "本週已審核"))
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
                    DoodleFormCard(title: String(localized: "退回原因")) {
                        TextField("告訴小朋友哪裡需要改進...", text: $rejectionReason)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                        Text("例如：碗還沒擦乾喔")
                            .parentFont(.doodleBody(13))
                            .parentInkSoft()
                    }
                    Spacer()
                }
                .padding(20)
            }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) {
                        showRejectSheet = false
                        rejectionReason = ""
                    }
                }
                ToolbarItem(placement: .principal) {
                    Text("退回任務")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "確定退回"), fill: theme.red) {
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
        // 1.12.2：退回的任務可由家長改判通過（誤退回不再是死路）。
        // awardPoints 有 pointsAwarded == 0 守門，不會重複給星。
        guard task.status == .submitted || task.status == .rejected else { return }
        // 1.17（§4.2）：星星事件寫不進 outbox 時要把這次核准整個回捲，所以先記下原狀態。
        let previousStatus = task.status
        task.status = .approved
        task.rejectionReason = nil
        task.reviewedAt = Date()
        task.updatedAt = Date()
        if task.isMakeup {
            // 補救任務（1.9 約定）：通過＝觸發賺回，不走 awardPoints
            // （賺回只補 currentStars、totalStarsEarned 不動，等級不因
            // 補救而虛增）。redeemPenalty 冪等且 clamp 到剩餘扣數。
            if let child = task.makeupChild {
                if let record = (child.penaltyRecords ?? [])
                    .first(where: { $0.makeupInstanceId == task.id }) {
                    let giveBack = PointsService.redeemPenalty(
                        record: record, child: child,
                        makeupPointValue: task.makeupPointValue
                    )
                    // 1.17：事件寫失敗時 redeemPenalty 什麼都沒改，這次核准整個放棄。
                    guard !StarEventRecorder.shared.transactionFailed else {
                        abortStarChange(restoring: previousStatus, on: task)
                        return
                    }
                    task.pointsAwarded = giveBack
                }
                // 補救任務也是「今天的任務」：完成後照常檢查全完成。
                if TaskSchedulerService.allTasksCompletedToday(for: child) {
                    PointsService.updateStreak(for: child)
                    _ = PointsService.checkDailyBonus(for: child, family: families.first)
                }
            }
        } else if let child = task.assignment?.assignedTo {
            guard PointsService.awardPoints(for: task, child: child) else {
                abortStarChange(restoring: previousStatus, on: task)
                return
            }
            if TaskSchedulerService.allTasksCompletedToday(for: child) {
                PointsService.updateStreak(for: child)
                _ = PointsService.checkDailyBonus(for: child, family: families.first)
            }
        }
        // 1.17：全勤獎勵（checkDailyBonus）那一筆事件也可能寫失敗——一樣整個放棄，
        // 星星寧可不加，也不要「加了卻沒有紀錄」（下一輪重算會把它抹掉，F2）。
        guard !StarEventRecorder.shared.transactionFailed else {
            abortStarChange(restoring: previousStatus, on: task)
            return
        }
        // 1.12.2：成就徽章判定原本沒有任何呼叫點，整個徽章功能是死的。
        if let child = task.makeupChild ?? task.assignment?.assignedTo {
            AchievementService.checkAchievements(for: child, in: modelContext)
        }
        suppressDailyReminderIfEveryoneDone()
        NotificationService.notifyChildTaskReviewed(taskTitle: task.taskTitle, approved: true)
        do {
            try modelContext.save()
            StarEventRecorder.shared.commit()
        } catch {
            StarEventRecorder.shared.discard()
            saveError = error.localizedDescription
            // 1.17（§4.2「原子性」）：`discard()` 把事件丟掉了，星星也一定要跟著回捲，
            // 否則星星留在記憶體、事件沒了，下一輪重算就把它抹掉（F2）。
            // **開關關閉時逐行回到 1.16**：1.16 這裡是「顯示錯誤、保留記憶體變更、照樣同步」，
            // 所以 rollback／return 只在真的有在記錄事件時才做。
            if StarEventRecorder.shared.isRecording {
                modelContext.rollback()
                return
            }
        }
        if let fam = families.first { CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext) }
        // 延遲 1.5 秒讓核准的視覺回饋先落定，再讓系統評分框出場，
        // 避免兩個動作疊在同一瞬間。
        if ReviewPromptService.recordApprovalAndShouldPrompt() {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                requestReview()
            }
        }
    }

    /// 1.17（§4.2「原子性」）：星星事件寫不進 outbox 時的回捲。
    /// 「寫入失敗就不改星星」——已經改到 model 的部分用 `rollback()` 丟掉，
    /// outbox 裡這次交易的事件也一起移除，這次核准完全沒有發生過。
    private func abortStarChange(restoring status: TaskStatus, on task: TaskInstance) {
        StarEventRecorder.shared.discard()
        modelContext.rollback()
        task.status = status
        saveError = StarEventRecorder.shared.lastFailure
    }

    /// S2.2.5: once EVERY child's tasks for today are approved, today's
    /// "還沒完成喔" reminder is pointless noise — withdraw it. Children with
    /// no tasks scheduled today don't block the check.
    private func suppressDailyReminderIfEveryoneDone() {
        // 1.17：提醒裡的名字照家人順序（`sortedInFamilyOrder`），和設定頁排的提醒一致。
        let children = allProfiles.filter { $0.role == .child }
            .excludingPendingDeletion(pendingChildDeletionsRaw)
            .sortedInFamilyOrder()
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
        let previousStatus = task.status
        task.status = .partial
        task.reviewedAt = Date()
        task.updatedAt = Date()
        if let child = task.assignment?.assignedTo {
            // 1.17：部分完成和完成共用同一個事件 id（`asg:<指派>:<日期>:award`，§4.2），
            // 所以兩台一台部分、一台完成時只套用一次。
            guard PointsService.awardPoints(for: task, child: child, partial: true) else {
                abortStarChange(restoring: previousStatus, on: task)
                return
            }
            // 1.13：部分通過也算結案——當天其餘都過時照樣更新連續天數、檢查
            // 每日獎勵（allTasksCompletedToday 已把 partial 視為完成）。
            if TaskSchedulerService.allTasksCompletedToday(for: child) {
                PointsService.updateStreak(for: child)
                _ = PointsService.checkDailyBonus(for: child, family: families.first)
            }
            AchievementService.checkAchievements(for: child, in: modelContext)
        }
        guard !StarEventRecorder.shared.transactionFailed else {
            abortStarChange(restoring: previousStatus, on: task)
            return
        }
        suppressDailyReminderIfEveryoneDone()
        do {
            try modelContext.save()
            StarEventRecorder.shared.commit()
        } catch {
            StarEventRecorder.shared.discard()
            saveError = error.localizedDescription
            // 同 `approveTask`：事件丟掉了，星星就不能留在記憶體裡（F2）。
            // 開關關閉時不回捲、照樣同步，逐行等於 1.16。
            if StarEventRecorder.shared.isRecording {
                modelContext.rollback()
                return
            }
        }
        if let fam = families.first { CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext) }
    }
}

enum ApprovalAction {
    case approve, reject, partial
}

/// Read-only row used in the "this week reviewed" section.
struct ReviewedTaskRow: View {
    let task: TaskInstance
    /// 退回的任務提供「改判通過」（1.12.2）。
    var onApprove: (() -> Void)? = nil

    @Environment(\.doodleTheme) private var theme
    /// 1.17 第 5 批：B／C 的「改判通過」是通過色組的小膠囊鈕（沒有墨框、手寫字）。
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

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
                Text(task.isMakeup ? "🤝 \(task.taskTitle)" : task.taskTitle)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                HStack(spacing: 6) {
                    Text(task.childName)
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                    if let reviewedAt = task.reviewedAt {
                        Text("·")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft(0.7)
                        Text(reviewLabel(reviewedAt))
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                    }
                }
            }

            Spacer()

            // 語意色貼紙：通過綠、退回紅、部分橘
            VStack(alignment: .trailing, spacing: 6) {
                DoodleStickerChip(
                    text: statusLabel,
                    fill: statusFill,
                    textColor: theme.ink,
                    font: .doodleHandwrite(12)
                )
                if task.status == .rejected, let onApprove, parentStyle != .classic && visualStyle != .classic {
                    Button(action: onApprove) {
                        StyleChipFace("改判通過", kind: .positive)
                            .styleHitArea()
                    }
                    .buttonStyle(.plain)
                } else if task.status == .rejected, let onApprove {
                    Button(action: onApprove) {
                        Text("改判通過")
                            .font(.doodleHandwrite(12))
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(theme.green))
                            .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var statusLabel: String {
        switch task.status {
        case .approved: return String(localized: "通過")
        case .rejected: return String(localized: "退回")
        case .partial: return String(localized: "部分")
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
        // Locale-aware month/day + time (1.10): follows the user's locale
        // and 12/24-hour preference instead of the old zh-locked "M/d HH:mm".
        date.formatted(
            .dateTime.month(.defaultDigits).day().hour().minute()
        )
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
                    // 補救任務（1.9 約定）帶 🤝 前綴。
                    Text(task.isMakeup ? "🤝 \(task.taskTitle)" : task.taskTitle)
                        .parentFont(.doodleHandwrite(17))
                        .parentInk()
                    HStack(spacing: 8) {
                        Text(task.childName)
                            .parentFont(.doodleBody(13))
                            .parentInkSoft()
                        if task.isMakeup {
                            Text("補救任務・通過後賺回星星")
                                .parentFont(.doodleBody(12))
                                .parentInkSoft(0.8)
                        }
                        if let time = task.submittedAt {
                            Text(time.timeString)
                                .parentFont(.doodleBody(13))
                                .parentInkSoft(0.7)
                        }
                    }
                }

                Spacer()

                // Point value
                HStack(spacing: 2) {
                    if task.isMakeup {
                        Text("+\(task.maxPoints)")
                            .parentFont(.doodleHandwrite(14))
                            .parentInk()
                    }
                    ForEach(0..<min(task.maxPoints, 5), id: \.self) { _ in
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(theme.starIcon)
                    }
                }
            }

            // Action buttons — .borderless so each button gets its own hit
            // target inside the List row; otherwise a tap on any of the three
            // triggers the first button's action (reject sheet). The doodle
            // face lives in the label (DoodleActionLabel), not a ButtonStyle,
            // to keep that hit-target behaviour intact. Semantic hues stay:
            // reject red / partial orange / approve green.
            // 補救任務只有 退回／通過 —— 「部分」對賺回語意不成立
            // （賺回數已在記約定時定案，不做部分折半）。
            HStack(spacing: 12) {
                Button {
                    onAction(.reject)
                } label: {
                    DoodleActionLabel(text: String(localized: "退回"), fill: theme.red)
                }
                .buttonStyle(.borderless)

                if !task.isMakeup {
                    Button {
                        onAction(.partial)
                    } label: {
                        DoodleActionLabel(text: String(localized: "部分"), fill: theme.orange)
                    }
                    .buttonStyle(.borderless)
                }

                Button {
                    onAction(.approve)
                } label: {
                    DoodleActionLabel(text: String(localized: "通過"), fill: theme.green)
                }
                .buttonStyle(.borderless)
            }
        }
    }
}
