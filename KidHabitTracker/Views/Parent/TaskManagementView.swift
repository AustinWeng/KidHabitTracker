import SwiftUI
import SwiftData

struct TaskManagementView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\TaskTemplate.sortOrder), SortDescriptor(\TaskTemplate.createdAt)])
    private var allTemplates: [TaskTemplate]
    /// 1.17.5 D：合併後脫離家庭的範本不列（`.live`）。
    private var templates: [TaskTemplate] { allTemplates.live }
    @Query private var allProfiles: [UserProfile]
    @Query private var families: [Family]
    /// WP2：另一台裝置刪除、等家長在總覽決定的小孩先隱藏（PendingChildDeletions）。
    @AppStorage(PendingChildDeletions.key) private var pendingChildDeletionsRaw = ""

    /// 1.17：和其他列出小孩的畫面同一個順序（`sortedInFamilyOrder`）。
    private var children: [UserProfile] {
        allProfiles.liveChildren.excludingPendingDeletion(pendingChildDeletionsRaw)
            .sortedInFamilyOrder()
    }
    @State private var showCreateSheet = false
    @State private var editingAssignment: TaskAssignment?
    @State private var pendingAssignmentDeletion: PendingAssignmentDeletion?

    /// Swipe-to-delete target held while the confirmation dialog is up.
    /// Stores entity ids, not the IndexSet (S2.2.9): a background snapshot
    /// merge can reorder/shrink the @Query rows while the dialog sits open,
    /// and stale offsets would then delete the wrong task.
    private struct PendingAssignmentDeletion {
        let child: UserProfile
        let assignmentIds: [UUID]
    }

    /// 1.17.0 (1)：列表、每個小孩的區塊與工具列都是獨立的 struct（見下方「分頁子 View」），
    /// 這裡只留 NavigationStack 和掛在它上面的修飾子——真機主執行緒堆疊只有 1 MB。
    var body: some View {
        NavigationStack {
            TaskAssignmentList(
                children: children,
                onEdit: { editingAssignment = $0 },
                onDelete: { child, offsets in
                    requestAssignmentDeletion(for: child, at: offsets)
                }
            )
            .navigationTitle("任務管理")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                TaskManagementToolbar(
                    onHome: { appState.selectedParentTab = 0 },
                    onCreate: { showCreateSheet = true }
                )
            }
            .sheet(isPresented: $showCreateSheet) {
                TaskCreationView()
            }
            .sheet(item: $editingAssignment) { assignment in
                EditAssignmentView(assignment: assignment)
            }
            .confirmationDialog(
                "移除任務？",
                isPresented: Binding(
                    get: { pendingAssignmentDeletion != nil },
                    set: { if !$0 { pendingAssignmentDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("移除任務", role: .destructive) {
                    if let pending = pendingAssignmentDeletion {
                        deleteAssignments(for: pending.child, ids: pending.assignmentIds)
                    }
                    pendingAssignmentDeletion = nil
                }
                Button("取消", role: .cancel) { pendingAssignmentDeletion = nil }
            } message: {
                Text(assignmentDeletionMessage)
            }
        }
    }

    /// 小孩區塊的滑動刪除：先問再移除這個小孩的任務。
    private func requestAssignmentDeletion(for child: UserProfile, at offsets: IndexSet) {
        // Ask before removing the child's task (B1).
        // Resolve offsets → ids NOW, while they still
        // match the rows the user swiped (S2.2.9).
        let active = (child.assignments ?? []).filter { $0.isActive }
        let ids = offsets.compactMap { active.indices.contains($0) ? active[$0].id : nil }
        pendingAssignmentDeletion = PendingAssignmentDeletion(child: child, assignmentIds: ids)
    }

    private var assignmentDeletionMessage: String {
        guard let pending = pendingAssignmentDeletion else { return "" }
        let titles = (pending.child.assignments ?? [])
            .filter { pending.assignmentIds.contains($0.id) }
            .compactMap { $0.template?.title }
            .joined(separator: String(localized: "、"))
        if titles.isEmpty {
            return String(localized: "將移除 \(pending.child.name) 的這項任務。")
        }
        return String(localized: "將移除 \(pending.child.name) 的「\(titles)」任務。")
    }

    private func deleteAssignments(for child: UserProfile, ids: [UUID]) {
        let today = Date().startOfDay
        // Look up by id (S2.2.9) — immune to reordering between the swipe
        // and the confirmation tap.
        let victims = (child.assignments ?? []).filter { ids.contains($0.id) && $0.isActive }
        for assignment in victims {
            assignment.isActive = false
            assignment.updatedAt = Date()
            // Tombstone so the other parent's device retires it too instead
            // of merging it back to life.
            families.primary?.appendTombstone(id: assignment.id, kind: .assignment)
            // Also drop today's not-yet-started instance — the child list
            // only filters on template.isActive, so without this the task
            // would keep showing until tomorrow (B3).
            for instance in (assignment.instances ?? [])
            where instance.status == .pending && instance.date.isSameDay(as: today) {
                modelContext.delete(instance)
            }
        }
        try? modelContext.save()
        if let fam = families.primary {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }
}

// MARK: - 分頁子 View（1.17.0 (1) 真機主執行緒堆疊溢位）
//
// iOS 27 的 TabView 第一次畫家長頁就把每個分頁的 NavigationStack 一起建起來，各分頁的 root
// body 都在同一條很深的渲染堆疊上求值（真機主執行緒 1 MB）。區塊寫在 body 裡時，外層 closure
// 要把整張列表連同每一層修飾子的中間值都攤在自己的 frame 上，型別名稱也深到 runtime 第一次
// 實例化時 `decodeMangledType` 要遞迴幾十層。拆成具名 struct 後父層只存這幾個小 struct 的值，
// 區塊內容等 SwiftUI 呼叫各自的 `body` 才在另一個 frame 產生。畫面、修飾子順序、動作都和
// 拆之前相同；狀態與動作函式仍留在 `TaskManagementView`／`TaskCreationView`。

/// 依小孩分區的任務列表（含列表本身的外觀修飾子）。
private struct TaskAssignmentList: View {
    let children: [UserProfile]
    let onEdit: (TaskAssignment) -> Void
    let onDelete: (UserProfile, IndexSet) -> Void

    var body: some View {
        List {
            // Active assignments by child
            ForEach(children, id: \.id) { child in
                ChildAssignmentsSection(
                    child: child,
                    onEdit: onEdit,
                    onDelete: { offsets in onDelete(child, offsets) }
                )
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { DoodlePaperBackground() }
    }
}

/// 一個小孩的任務區塊（點列編輯、滑動刪除）。
private struct ChildAssignmentsSection: View {
    let child: UserProfile
    let onEdit: (TaskAssignment) -> Void
    let onDelete: (IndexSet) -> Void

    /// Subscribes this section to palette switches (card fills below).
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            ForEach(
                Array((child.assignments ?? []).filter { $0.isActive }.enumerated()),
                id: \.element.id
            ) { index, assignment in
                AssignmentRow(assignment: assignment)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .doodleCardStyle(
                        background: index.isMultiple(of: 2) ? theme.paper : theme.cream,
                        cornerRadius: 16
                    )
                    .doodleListRow(vertical: 3)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onEdit(assignment)
                    }
            }
            .onDelete(perform: onDelete)
        } header: {
            DoodleSectionHeader(text: child.name, font: .doodleHandwrite(18))
        }
    }
}

/// 任務管理的工具列（回總覽、標題、新增）。
private struct TaskManagementToolbar: ToolbarContent {
    let onHome: () -> Void
    let onCreate: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            DoodleNavCircleButton(systemName: "house.fill", accessibility: String(localized: "回總覽")) {
                onHome()
            }
        }
        ToolbarItem(placement: .principal) {
            Text("任務管理")
                .parentFont(.doodleTitle(20))
                .parentInk()
        }
        ToolbarItem(placement: .primaryAction) {
            DoodleNavCircleButton(systemName: "plus", accessibility: String(localized: "新增任務")) {
                onCreate()
            }
        }
    }
}

struct AssignmentRow: View {
    let assignment: TaskAssignment

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            // 類別色圖章（category hues are shared pastels across palettes）
            DoodleIconBadge(
                systemName: assignment.template?.iconName ?? "circle",
                tint: theme.ink,
                fill: Color.forCategory(assignment.template?.category ?? .chores).opacity(0.6),
                size: 34
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(assignment.template?.title ?? "")
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                Text(assignment.recurrenceRule.displayName)
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }

            Spacer()

            HStack(spacing: 2) {
                ForEach(0..<(assignment.template?.pointValue ?? 1), id: \.self) { _ in
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(theme.starIcon)
                }
            }

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .parentInkSoft(0.7)
        }
    }
}

struct TaskCreationView: View {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    private static let templateSort: [SortDescriptor<TaskTemplate>] = [
        SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)
    ]
    @Query(filter: #Predicate<TaskTemplate> { $0.isActive == true },
           sort: templateSort)
    private var allTemplates: [TaskTemplate]
    /// 1.17.5 D：合併後脫離家庭的範本不列（`.live`）。
    private var templates: [TaskTemplate] { allTemplates.live }
    @Query private var allProfiles: [UserProfile]
    /// WP2：另一台裝置刪除、等家長在總覽決定的小孩先隱藏（PendingChildDeletions）。
    @AppStorage(PendingChildDeletions.key) private var pendingChildDeletionsRaw = ""

    /// 1.17：和其他列出小孩的畫面同一個順序（`sortedInFamilyOrder`）。
    private var children: [UserProfile] {
        allProfiles.liveChildren.excludingPendingDeletion(pendingChildDeletionsRaw)
            .sortedInFamilyOrder()
    }
    @Query private var families: [Family]

    @State private var title = ""
    @State private var selectedCategory: TaskCategory = .chores
    @State private var selectedDifficulty: Difficulty = .easy
    @State private var selectedChild: UserProfile?
    @State private var scheduleType: ScheduleType = .daily
    @State private var customDays: Set<Int> = []  // 1=Sun … 7=Sat, for 自訂
    @State private var onceDate: Date = Date()
    @State private var useExistingTemplate = true
    @State private var selectedTemplate: TaskTemplate?
    @State private var editingTemplate: TaskTemplate?
    /// Ids of templates awaiting delete confirmation (S2.2.9: ids, not
    /// offsets — the @Query can shift under an open dialog).
    @State private var pendingTemplateDeletion: [UUID]?

    /// 1.17.0 (1)：表單的每個區塊都是獨立的 struct（見下方「新增任務表單的區塊」），
    /// 不再用 `some View` 計算屬性把整段型別攤進這個 body。
    var body: some View {
        NavigationStack {
            Form {
                TaskCreationModeSection(useExistingTemplate: $useExistingTemplate)
                if useExistingTemplate {
                    TaskTemplatePickerSection(
                        templates: templates,
                        selectedChild: selectedChild,
                        selectedTemplate: $selectedTemplate,
                        isAlreadyAssigned: { isAlreadyAssigned($0) },
                        onEdit: { editingTemplate = $0 },
                        onDelete: { requestTemplateDeletion(at: $0) },
                        onMove: { moveTemplates(from: $0, to: $1) }
                    )
                } else {
                    TaskCustomInfoSection(
                        title: $title,
                        selectedCategory: $selectedCategory,
                        selectedDifficulty: $selectedDifficulty
                    )
                }
                TaskAssignmentSettingsSection(
                    children: children,
                    selectedChild: $selectedChild,
                    scheduleType: $scheduleType,
                    customDays: $customDays,
                    onceDate: $onceDate,
                    conflictingAssignment: conflictingAssignment
                )
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("新增任務")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("新增任務")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if useExistingTemplate { EditButton() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "建立"), fill: theme.gold) { createTask() }
                        .disabled(!canCreate)
                }
            }
            .parentTint()
            .sheet(item: $editingTemplate) { template in
                TaskTemplateEditView(template: template)
            }
            .confirmationDialog(
                "刪除範本？",
                isPresented: Binding(
                    get: { pendingTemplateDeletion != nil },
                    set: { if !$0 { pendingTemplateDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("刪除範本", role: .destructive) {
                    if let ids = pendingTemplateDeletion {
                        deleteTemplates(ids: ids)
                    }
                    pendingTemplateDeletion = nil
                }
                Button("取消", role: .cancel) { pendingTemplateDeletion = nil }
            } message: {
                Text(templateDeletionMessage)
            }
        }
    }

    /// Spell out the blast radius before the parent confirms: how many kids
    /// currently have this template assigned (their task + today's unfinished
    /// record disappear together with it).
    private var templateDeletionMessage: String {
        guard let ids = pendingTemplateDeletion else { return "" }
        let victims = templates.filter { ids.contains($0.id) }
        let childCount = Set(
            victims.flatMap { template in
                (template.assignments ?? [])
                    .filter { $0.isActive }
                    .compactMap { $0.assignedTo?.id }
            }
        ).count
        if childCount == 0 {
            return String(localized: "此範本目前沒有指派給任何小孩，刪除後不再出現在範本清單。")
        }
        return String(localized: "將同時移除 \(childCount) 位小孩的這項任務與今日尚未完成的紀錄。")
    }

    /// 1.13：這個範本在目前的小孩 + 排程下已經指派過（會撞日）→ 選單裡
    /// 灰掉不可選。列表仍保留全部範本，編輯 / 拖曳排序 / 滑動刪除的
    /// offsets 才不會對不上 `templates`。
    private func isAlreadyAssigned(_ template: TaskTemplate) -> Bool {
        guard let child = selectedChild,
              let rule = scheduleType.recurrenceRule(customDays: customDays, onceDate: onceDate)
        else { return false }
        return TaskSchedulerService.conflictingAssignment(for: child, template: template, rule: rule) != nil
    }

    /// The existing assignment that makes the current selection a duplicate
    /// (selected child already has the selected template on an overlapping
    /// schedule); nil when the selection is fine or incomplete.
    private var conflictingAssignment: TaskAssignment? {
        guard useExistingTemplate, let child = selectedChild, let template = selectedTemplate,
              let rule = scheduleType.recurrenceRule(customDays: customDays, onceDate: onceDate)
        else { return nil }
        return TaskSchedulerService.conflictingAssignment(for: child, template: template, rule: rule)
    }

    /// 範本清單的滑動刪除：先問再退役。
    private func requestTemplateDeletion(at offsets: IndexSet) {
        // Ask before retiring — deletion also strips the template's
        // active assignments and today's pending instances (B1).
        // Offsets are resolved to ids immediately (S2.2.9).
        pendingTemplateDeletion = offsets.compactMap {
            templates.indices.contains($0) ? templates[$0].id : nil
        }
    }

    /// Drag-to-reorder (via EditButton). Rewrite the affected templates'
    /// sortOrder as consecutive integers so future inserts (max + 1) and the
    /// (sortOrder, createdAt) sort stay unambiguous.
    private func moveTemplates(from source: IndexSet, to destination: Int) {
        var reordered = templates
        reordered.move(fromOffsets: source, toOffset: destination)
        for (index, template) in reordered.enumerated() {
            if template.sortOrder != index + 1 {
                template.sortOrder = index + 1
                template.updatedAt = Date()
            }
        }
        try? modelContext.save()
        if let fam = families.primary {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    private func deleteTemplates(ids: [UUID]) {
        let today = Date().startOfDay
        // Id lookup (S2.2.9): a background snapshot apply reordering the
        // @Query between swipe and confirm can no longer retire the wrong row.
        for template in templates where ids.contains(template.id) {
            template.isActive = false
            template.updatedAt = Date()
            families.primary?.appendTombstone(id: template.id, kind: .template)
            // Retire every active assignment still pointing at this template
            // and drop today's not-yet-started instances, so the task
            // disappears from the child's list immediately. Submitted /
            // approved / partial instances are kept so pending reviews and
            // history survive.
            for assignment in (template.assignments ?? []) where assignment.isActive {
                assignment.isActive = false
                assignment.updatedAt = Date()
                families.primary?.appendTombstone(id: assignment.id, kind: .assignment)
                for instance in (assignment.instances ?? [])
                where instance.status == .pending && instance.date.isSameDay(as: today) {
                    modelContext.delete(instance)
                }
            }
            if selectedTemplate?.id == template.id { selectedTemplate = nil }
        }
        try? modelContext.save()
        if let fam = families.primary {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    private var canCreate: Bool {
        guard selectedChild != nil else { return false }
        // 自訂 with no day chosen would produce a rule that never fires.
        if scheduleType == .custom && customDays.isEmpty { return false }
        if useExistingTemplate {
            return selectedTemplate != nil && conflictingAssignment == nil
        } else {
            return !title.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func createTask() {
        guard let child = selectedChild, let family = families.primary else { return }
        // Last line of defense for the duplicate guard (建立 is disabled
        // whenever this is non-nil, so normally unreachable).
        guard conflictingAssignment == nil else { return }

        let template: TaskTemplate
        if useExistingTemplate, let existing = selectedTemplate {
            template = existing
        } else {
            template = TaskTemplate(
                family: family,
                title: title,
                iconName: selectedCategory.iconName,
                category: selectedCategory,
                difficulty: selectedDifficulty,
                sortOrder: ((family.taskTemplates ?? []).map(\.sortOrder).max() ?? 0) + 1
            )
            modelContext.insert(template)
        }

        guard let finalRule = scheduleType.recurrenceRule(customDays: customDays, onceDate: onceDate) else {
            return  // empty 自訂 selection; 建立 is disabled so this is unreachable
        }

        let assignment = TaskAssignment(
            template: template,
            assignedTo: child,
            recurrenceRule: finalRule
        )
        modelContext.insert(assignment)
        try? modelContext.save()

        // Generate today's instance if applicable
        TaskSchedulerService.reconcileAssignments(in: modelContext, for: family)
        TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
        CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
        dismiss()
    }
}

// MARK: - 新增任務表單的區塊（1.17.0 (1)）
//
// 原本是 `TaskCreationView` 的 `some View` 計算屬性，型別會整段攤進外層 body；理由同上方
// 「分頁子 View」。狀態仍在 `TaskCreationView`，這裡用 `@Binding` 改、用 closure 回報動作。

/// 選用範本／自訂任務的切換。
private struct TaskCreationModeSection: View {
    @Binding var useExistingTemplate: Bool

    var body: some View {
        Section {
            DoodleSegmentedPicker(
                options: [
                    (true, String(localized: "選用範本")),
                    (false, String(localized: "自訂任務"))
                ],
                selection: $useExistingTemplate
            )
            .doodleListRow()
        }
    }
}

/// 範本清單（點列選取、筆形鈕編輯、滑動刪除、編輯模式拖曳排序）。
private struct TaskTemplatePickerSection: View {
    let templates: [TaskTemplate]
    let selectedChild: UserProfile?
    @Binding var selectedTemplate: TaskTemplate?
    let isAlreadyAssigned: (TaskTemplate) -> Bool
    let onEdit: (TaskTemplate) -> Void
    let onDelete: (IndexSet) -> Void
    let onMove: (IndexSet, Int) -> Void

    /// Subscribes this section to palette switches (card fills below).
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            ForEach(Array(templates.enumerated()), id: \.element.id) { index, template in
                TemplateSelectorRow(
                    template: template,
                    isSelected: selectedTemplate?.id == template.id,
                    assignedTo: isAlreadyAssigned(template) ? selectedChild?.name : nil,
                    onTap: {
                        guard !isAlreadyAssigned(template) else { return }
                        selectedTemplate = template
                    },
                    onEdit: { onEdit(template) }
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .doodleCardStyle(
                    background: index.isMultiple(of: 2) ? theme.paper : theme.cream,
                    cornerRadius: 16
                )
                .doodleListRow(vertical: 3)
            }
            .onDelete(perform: onDelete)
            .onMove(perform: onMove)
        } header: {
            DoodleSectionHeader(text: String(localized: "選擇範本"))
        }
    }
}

/// 自訂任務的名稱／類別／難度。
private struct TaskCustomInfoSection: View {
    @Binding var title: String
    @Binding var selectedCategory: TaskCategory
    @Binding var selectedDifficulty: Difficulty

    /// Subscribes this section to palette switches (field fill below).
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            DoodleFormCard(title: String(localized: "任務資訊")) {
                TextField("任務名稱", text: $title)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                    .doodleFieldBox(fill: theme.paper)
                DoodleMenuPickerRow(label: String(localized: "類別")) {
                    Picker("類別", selection: $selectedCategory) {
                        ForEach(TaskCategory.allCases, id: \.self) { cat in
                            Text(cat.displayName).tag(cat)
                        }
                    }
                }
                DoodleMenuPickerRow(label: String(localized: "難度")) {
                    Picker("難度", selection: $selectedDifficulty) {
                        ForEach(Difficulty.allCases, id: \.self) { diff in
                            Text("\(diff.displayName) (\(diff.pointValue)星)").tag(diff)
                        }
                    }
                }
            }
            .doodleListRow()
        }
    }
}

/// 指派對象、排程與重複指派的說明。
private struct TaskAssignmentSettingsSection: View {
    let children: [UserProfile]
    @Binding var selectedChild: UserProfile?
    @Binding var scheduleType: ScheduleType
    @Binding var customDays: Set<Int>
    @Binding var onceDate: Date
    /// `TaskCreationView.conflictingAssignment`（nil＝沒有撞到已有的指派）。
    let conflictingAssignment: TaskAssignment?

    /// Subscribes this section to palette switches (card / text colors below).
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            DoodleFormCard(title: String(localized: "指派設定"), background: theme.paper) {
                DoodleMenuPickerRow(label: String(localized: "指派給")) {
                    Picker("指派給", selection: $selectedChild) {
                        Text("請選擇").tag(nil as UserProfile?)
                        ForEach(children, id: \.id) { child in
                            Text(child.name).tag(child as UserProfile?)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("排程")
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                    DoodleSegmentedPicker(
                        options: ScheduleType.allCases.map { ($0, $0.displayName) },
                        selection: $scheduleType
                    )
                }

                if scheduleType == .custom {
                    WeekdayPickerView(selectedDays: $customDays)
                } else if scheduleType == .once {
                    DatePicker("日期", selection: $onceDate,
                               in: Date()...,
                               displayedComponents: .date)
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                        .tint(theme.primaryText)
                }

                // 1.13：同一範本重複指派給同一小孩會出現兩張相同任務卡、
                // 可領兩份星星——建立鈕停用並說明原因。
                if let conflict = conflictingAssignment, let child = selectedChild {
                    Text("\(child.name) 已經有「\(conflict.template?.title ?? "")」這個任務了")
                        .parentFont(.doodleBody(13))
                        .foregroundStyle(theme.redText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .doodleListRow()
        }
    }
}

// MARK: - Schedule picker state helper (shared by Create & Edit sheets)

enum ScheduleType: String, CaseIterable {
    case daily
    case weekdays
    case weekends
    case custom
    case once

    /// UI label (1.10): the enum used to carry Chinese rawValues that the
    /// pickers displayed directly. Nothing ever persisted the rawValue (the
    /// stored form is RecurrenceRule), so the cases are now plain English
    /// identifiers and the display string is localized here.
    var displayName: String {
        switch self {
        case .daily:    return String(localized: "每天")
        case .weekdays: return String(localized: "平日")
        case .weekends: return String(localized: "週末")
        case .custom:   return String(localized: "自訂")
        case .once:     return String(localized: "單次")
        }
    }

    /// Build the rule to persist. 平日/週末 are stored as their canonical
    /// custom day sets (the enum's .weekdays/.weekends cases are legacy,
    /// kept for backward-compat decoding only). Returns nil for an empty
    /// custom selection — callers disable save in that state, this is just
    /// the last line of defense.
    func recurrenceRule(customDays: Set<Int>, onceDate: Date) -> RecurrenceRule? {
        switch self {
        case .daily:    return .daily
        case .weekdays: return .custom(WeekdayPickerView.weekdayDays.sorted())
        case .weekends: return .custom(WeekdayPickerView.weekendDays.sorted())
        case .custom:
            guard !customDays.isEmpty else { return nil }
            return .custom(customDays.sorted())
        case .once:     return .once(onceDate)
        }
    }

    /// Backfill picker state from a stored rule, covering every case so the
    /// edit sheet no longer silently rewrites 平日/週末 (or a custom day set)
    /// as 每天 when the parent opens it and taps 儲存.
    static func backfill(from rule: RecurrenceRule) -> (type: ScheduleType, customDays: Set<Int>, onceDate: Date) {
        switch rule {
        case .daily:
            return (.daily, [], Date())
        case .weekdays:
            return (.weekdays, [], Date())
        case .weekends:
            return (.weekends, [], Date())
        case .custom(let days):
            let daySet = Set(days)
            if daySet == WeekdayPickerView.everydayDays { return (.daily, [], Date()) }
            if daySet == WeekdayPickerView.weekdayDays { return (.weekdays, [], Date()) }
            if daySet == WeekdayPickerView.weekendDays { return (.weekends, [], Date()) }
            return (.custom, daySet, Date())
        case .once(let date):
            return (.once, [], date)
        }
    }
}

// MARK: - Edit Assignment Sheet

struct EditAssignmentView: View {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    let assignment: TaskAssignment

    @State private var selectedDifficulty: Difficulty
    @State private var scheduleType: ScheduleType
    @State private var customDays: Set<Int>   // 1=Sun … 7=Sat, for 自訂
    @State private var onceDate: Date

    init(assignment: TaskAssignment) {
        self.assignment = assignment
        _selectedDifficulty = State(initialValue: assignment.template?.difficulty ?? .easy)

        // Backfill every rule case faithfully — the old mapping collapsed
        // 平日/週末 (and multi-day custom sets) into 每天, so just opening
        // this sheet and tapping 儲存 silently rewrote the schedule.
        let backfill = ScheduleType.backfill(from: assignment.recurrenceRule)
        _scheduleType = State(initialValue: backfill.type)
        _customDays = State(initialValue: backfill.customDays)
        _onceDate = State(initialValue: backfill.onceDate)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DoodleFormCard(title: String(localized: "難度")) {
                        DoodleSegmentedPicker(
                            options: Difficulty.allCases.map { ($0, $0.displayName) },
                            selection: $selectedDifficulty
                        )
                        // 段落塞不下完整「（n 顆星）」，星數改在下行說明
                        Text("完成可獲得 \(selectedDifficulty.pointValue) 顆星")
                            .parentFont(.doodleBody(13))
                            .parentInkSoft()
                    }
                    .doodleListRow()
                }

                Section {
                    DoodleFormCard(title: String(localized: "排程"), background: theme.paper) {
                        DoodleSegmentedPicker(
                            options: ScheduleType.allCases.map { ($0, $0.displayName) },
                            selection: $scheduleType
                        )

                        if scheduleType == .custom {
                            WeekdayPickerView(selectedDays: $customDays)
                        } else if scheduleType == .once {
                            DatePicker("日期", selection: $onceDate,
                                       in: Date()...,
                                       displayedComponents: .date)
                                .parentFont(.doodleHandwrite(16))
                                .parentInk()
                                .tint(theme.primaryText)
                        }
                    }
                    .doodleListRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle(assignment.template?.title ?? String(localized: "編輯任務"))
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text(assignment.template?.title ?? String(localized: "編輯任務"))
                        .parentFont(.doodleTitle(18))
                        .parentInk()
                        .lineLimit(1)
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) { save() }
                        .disabled(scheduleType == .custom && customDays.isEmpty)
                }
            }
        }
    }

    private func save() {
        // If the template is shared with other assignments (e.g. another
        // child also has this task), mutating its `difficulty` in place
        // would silently change everyone's point value. Clone the template
        // first so this edit only affects the current assignment.
        if let tmpl = assignment.template, tmpl.difficulty != selectedDifficulty {
            // Only *active* co-users matter — a retired assignment must not
            // force a needless template clone.
            let assignmentsUsing = (tmpl.assignments ?? []).filter { $0 !== assignment && $0.isActive }
            if !assignmentsUsing.isEmpty {
                let clone = TaskTemplate(
                    family: tmpl.family ?? families.primary!,
                    title: tmpl.title,
                    taskDescription: tmpl.taskDescription,
                    iconName: tmpl.iconName,
                    category: tmpl.category,
                    difficulty: selectedDifficulty,
                    requiresProof: tmpl.requiresProof,
                    // Inherit the original position so the task doesn't jump
                    // to the end of the child's list after a difficulty edit.
                    sortOrder: tmpl.sortOrder,
                    // A difficulty-variant clone keeps its built-in lineage:
                    // restore must keep treating this built-in as present
                    // (same as the pre-1.10 title-based check did).
                    builtinKey: tmpl.builtinKey
                )
                modelContext.insert(clone)
                assignment.template = clone
            } else {
                tmpl.difficulty = selectedDifficulty
                tmpl.pointValue = selectedDifficulty.pointValue
                tmpl.updatedAt = Date()
            }
        }
        guard let newRule = scheduleType.recurrenceRule(customDays: customDays, onceDate: onceDate) else {
            return  // empty 自訂 selection; 儲存 is disabled so this is unreachable
        }
        assignment.recurrenceRule = newRule
        assignment.updatedAt = Date()
        try? modelContext.save()
        if let fam = families.primary {
            // Make the schedule change take effect the same day: reconcile
            // removes today's pending instance if today is no longer included,
            // generate creates one if today is newly included.
            TaskSchedulerService.reconcileAssignments(in: modelContext, for: fam)
            TaskSchedulerService.generateTodaysTasks(in: modelContext, for: fam)
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
        dismiss()
    }
}

// MARK: - Template Selector Row

struct TemplateSelectorRow: View {
    let template: TaskTemplate
    let isSelected: Bool
    /// 1.13：非 nil ＝ 這個範本已指派給該小孩（同排程會撞日）→ 灰掉、不可選。
    var assignedTo: String? = nil
    let onTap: () -> Void
    let onEdit: () -> Void
    // Read inside the row (a child of the List) so EditButton's toggling is
    // actually observed — the edit sheet must not open mid-reorder/delete.
    @Environment(\.editMode) private var editMode
    /// Subscribes this row to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    /// 1.17 B／C：已指派（不可選）的列改實色停用樣式——圖示章換淡底（B 分隔線藍、
    /// C 暖灰）＋次要色圖示、標題換次要色，不再 45% 半透明（§5.2）。經典簡約兩條路照舊。
    private var styledAssigned: Bool {
        assignedTo != nil && parentStyle != .classic && !visualStyle.isLegacyLook
    }

    var body: some View {
        HStack(spacing: 12) {
            DoodleIconBadge(
                systemName: template.iconName,
                tint: styledAssigned ? tokens.inkSoft : theme.ink,
                fill: styledAssigned
                    ? (visualStyle == .candy ? tokens.divider : tokens.warmGray)
                    : Color.forCategory(template.category).opacity(0.6),
                size: 32
            )
            VStack(alignment: .leading, spacing: 2) {
                if styledAssigned {
                    Text(template.title)
                        .parentFont(.doodleHandwrite(16))
                        .parentInkSoft()
                } else {
                    Text(template.title)
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                }
                if let assignedTo {
                    Text("已指派給 \(assignedTo)")
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                }
            }
            .classicDisabledOpacity(assignedTo != nil, 0.45)
            Spacer()
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.heavy))
                    .foregroundStyle(theme.primaryText)
            }
            // Tapping the row still selects the template for assignment, so
            // editing gets its own trailing affordance.
            Button {
                guard editMode?.wrappedValue.isEditing != true else { return }
                onEdit()
            } label: {
                Image(systemName: "pencil.circle")
                    .font(.title3)
                    .parentInkSoft()
            }
            .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

// MARK: - Template Edit Sheet

struct TaskTemplateEditView: View {
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    let template: TaskTemplate

    @State private var title: String
    @State private var taskDescription: String
    @State private var iconName: String
    @State private var selectedCategory: TaskCategory
    @State private var selectedDifficulty: Difficulty
    @State private var requiresProof: Bool
    @State private var saveError: String?

    /// Task-flavored icon choices (superset of the seeded templates' icons).
    /// （1.17：internal，StoredSymbolTests 逐一確認每個名稱都畫得出來。）
    static let iconOptions = [
        "list.bullet.clipboard.fill", "book.fill", "character.textbox",
        "a.circle.fill", "pencil", "sink.fill", "trash.fill", "tablecells",
        "bed.double.fill", "tshirt.fill", "sparkles", "house.fill",
        "mouth.fill", "shower.fill", "backpack.fill", "comb.fill",
        "figure.run", "figure.jumprope", "bicycle", "soccerball",
        "heart.fill", "hand.wave.fill", "person.2.fill", "star.fill"
    ]

    /// Keep a template's existing icon selectable even if it isn't in the
    /// preset grid (e.g. it was created by an older version).
    private var iconChoices: [String] {
        Self.iconOptions.contains(iconName) ? Self.iconOptions : [iconName] + Self.iconOptions
    }

    init(template: TaskTemplate) {
        self.template = template
        _title = State(initialValue: template.title)
        _taskDescription = State(initialValue: template.taskDescription ?? "")
        _iconName = State(initialValue: template.iconName)
        _selectedCategory = State(initialValue: template.category)
        _selectedDifficulty = State(initialValue: template.difficulty)
        _requiresProof = State(initialValue: template.requiresProof)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DoodleFormCard(title: String(localized: "任務資訊")) {
                        TextField("任務名稱", text: $title)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                        TextField("說明（選填）", text: $taskDescription)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                        DoodleMenuPickerRow(label: String(localized: "類別")) {
                            Picker("類別", selection: $selectedCategory) {
                                ForEach(TaskCategory.allCases, id: \.self) { cat in
                                    Text(cat.displayName).tag(cat)
                                }
                            }
                        }
                        DoodleMenuPickerRow(label: String(localized: "難度")) {
                            Picker("難度", selection: $selectedDifficulty) {
                                ForEach(Difficulty.allCases, id: \.self) { diff in
                                    Text("\(diff.displayName) (\(diff.pointValue)星)").tag(diff)
                                }
                            }
                        }
                        Toggle(isOn: $requiresProof) {
                            Text("需要拍照證明")
                                .parentFont(.doodleHandwrite(16))
                                .parentInk()
                        }
                        .tint(theme.primaryText)
                    }
                    .doodleListRow()
                }

                Section {
                    DoodleFormCard(title: String(localized: "圖示"), background: theme.paper) {
                        // 經典簡約 7 欄；B／C 6 欄，36pt 小格的 44pt 命中區才不會和隔壁重疊。
                        DoodleIconPickerGrid(icons: iconChoices, selection: $iconName)
                    }
                    .doodleListRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("編輯範本")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("編輯範本")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) { save() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("重試") { save() }
                Button("取消", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
        }
    }

    private func save() {
        template.title = title.trimmingCharacters(in: .whitespaces)
        let trimmedDescription = taskDescription.trimmingCharacters(in: .whitespaces)
        template.taskDescription = trimmedDescription.isEmpty ? nil : trimmedDescription
        template.iconName = iconName
        template.category = selectedCategory
        if template.difficulty != selectedDifficulty {
            // Keep pointValue in lockstep with difficulty, same as creation.
            template.difficulty = selectedDifficulty
            template.pointValue = selectedDifficulty.pointValue
        }
        template.requiresProof = requiresProof
        template.updatedAt = Date()
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
            return
        }
        if let fam = families.primary {
            CloudKitSyncService.shared.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
        dismiss()
    }
}
