import SwiftUI
import SwiftData

struct TaskManagementView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \TaskTemplate.title) private var templates: [TaskTemplate]
    @Query private var allProfiles: [UserProfile]
    @Query private var families: [Family]

    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }
    }
    @State private var showCreateSheet = false
    @State private var editingAssignment: TaskAssignment?

    var body: some View {
        NavigationStack {
            List {
                // Active assignments by child
                ForEach(children, id: \.id) { child in
                    Section(child.name) {
                        ForEach((child.assignments ?? []).filter { $0.isActive }, id: \.id) { assignment in
                            AssignmentRow(assignment: assignment)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    editingAssignment = assignment
                                }
                        }
                        .onDelete { offsets in
                            deleteAssignments(for: child, at: offsets)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("任務管理")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        appState.selectedParentTab = 0
                    } label: {
                        Image(systemName: "house.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showCreateSheet = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                }
            }
            .sheet(isPresented: $showCreateSheet) {
                TaskCreationView()
            }
            .sheet(item: $editingAssignment) { assignment in
                EditAssignmentView(assignment: assignment)
            }
        }
    }

    private func deleteAssignments(for child: UserProfile, at offsets: IndexSet) {
        let activeAssignments = (child.assignments ?? []).filter { $0.isActive }
        for index in offsets {
            activeAssignments[index].isActive = false
        }
        try? modelContext.save()
        if let fam = families.first {
            CloudKitSyncService.shared.syncNow(family: fam, profiles: allProfiles)
        }
    }
}

struct AssignmentRow: View {
    let assignment: TaskAssignment

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: assignment.template?.iconName ?? "circle")
                .foregroundStyle(Color.forCategory(assignment.template?.category ?? .chores))

            VStack(alignment: .leading, spacing: 2) {
                Text(assignment.template?.title ?? "")
                    .font(.body)
                Text(assignment.recurrenceRule.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 2) {
                ForEach(0..<(assignment.template?.pointValue ?? 1), id: \.self) { _ in
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.starGold)
                }
            }

            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

struct TaskCreationView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<TaskTemplate> { $0.isActive == true },
           sort: \TaskTemplate.title) private var templates: [TaskTemplate]
    @Query private var allProfiles: [UserProfile]

    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }
    }
    @Query private var families: [Family]

    @State private var title = ""
    @State private var selectedCategory: TaskCategory = .chores
    @State private var selectedDifficulty: Difficulty = .easy
    @State private var selectedChild: UserProfile?
    @State private var scheduleType: ScheduleType = .daily
    @State private var selectedWeekday: Int = 2   // 1=Sun … 7=Sat; default Monday
    @State private var onceDate: Date = Date()
    @State private var useExistingTemplate = true
    @State private var selectedTemplate: TaskTemplate?

    var body: some View {
        NavigationStack {
            Form {
                modeSection
                contentSection
                assignmentSection
            }
            .navigationTitle("新增任務")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if useExistingTemplate { EditButton() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("建立") { createTask() }
                        .disabled(!canCreate)
                }
            }
        }
    }

    private var modeSection: some View {
        Section {
            Picker("建立方式", selection: $useExistingTemplate) {
                Text("選用範本").tag(true)
                Text("自訂任務").tag(false)
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private var contentSection: some View {
        if useExistingTemplate {
            templatePickerSection
        } else {
            customTaskSection
        }
    }

    private var templatePickerSection: some View {
        Section("選擇範本") {
            ForEach(templates, id: \.id) { template in
                TemplateSelectorRow(
                    template: template,
                    isSelected: selectedTemplate?.id == template.id
                ) {
                    selectedTemplate = template
                }
            }
            .onDelete(perform: deleteTemplates)
        }
    }

    private func deleteTemplates(at offsets: IndexSet) {
        for index in offsets {
            let template = templates[index]
            template.isActive = false
            if selectedTemplate?.id == template.id { selectedTemplate = nil }
        }
        try? modelContext.save()
    }

    private var customTaskSection: some View {
        Section("任務資訊") {
            TextField("任務名稱", text: $title)
            Picker("類別", selection: $selectedCategory) {
                ForEach(TaskCategory.allCases, id: \.self) { cat in
                    Text(cat.displayName).tag(cat)
                }
            }
            Picker("難度", selection: $selectedDifficulty) {
                ForEach(Difficulty.allCases, id: \.self) { diff in
                    Text("\(diff.displayName) (\(diff.pointValue)星)").tag(diff)
                }
            }
        }
    }

    private var assignmentSection: some View {
        Section("指派設定") {
            Picker("指派給", selection: $selectedChild) {
                Text("請選擇").tag(nil as UserProfile?)
                ForEach(children, id: \.id) { child in
                    Text(child.name).tag(child as UserProfile?)
                }
            }

            Picker("排程", selection: $scheduleType) {
                ForEach(ScheduleType.allCases, id: \.self) { type in
                    Text(type.rawValue).tag(type)
                }
            }
            .pickerStyle(.segmented)

            if scheduleType == .weekly {
                Picker("星期", selection: $selectedWeekday) {
                    Text("週日").tag(1)
                    Text("週一").tag(2)
                    Text("週二").tag(3)
                    Text("週三").tag(4)
                    Text("週四").tag(5)
                    Text("週五").tag(6)
                    Text("週六").tag(7)
                }
            } else if scheduleType == .once {
                DatePicker("日期", selection: $onceDate,
                           in: Date()...,
                           displayedComponents: .date)
            }
        }
    }

    private var canCreate: Bool {
        guard selectedChild != nil else { return false }
        if useExistingTemplate {
            return selectedTemplate != nil
        } else {
            return !title.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func createTask() {
        guard let child = selectedChild, let family = families.first else { return }

        let template: TaskTemplate
        if useExistingTemplate, let existing = selectedTemplate {
            template = existing
        } else {
            template = TaskTemplate(
                family: family,
                title: title,
                iconName: selectedCategory.iconName,
                category: selectedCategory,
                difficulty: selectedDifficulty
            )
            modelContext.insert(template)
        }

        let finalRule: RecurrenceRule
        switch scheduleType {
        case .daily:  finalRule = .daily
        case .weekly: finalRule = .custom([selectedWeekday])
        case .once:   finalRule = .once(onceDate)
        }

        let assignment = TaskAssignment(
            template: template,
            assignedTo: child,
            recurrenceRule: finalRule
        )
        modelContext.insert(assignment)
        try? modelContext.save()

        // Generate today's instance if applicable
        TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
        CloudKitSyncService.shared.syncNow(family: family, profiles: allProfiles)
        dismiss()
    }
}

// MARK: - Schedule picker state helper (shared by Create & Edit sheets)

enum ScheduleType: String, CaseIterable {
    case daily  = "每天"
    case weekly = "每週"
    case once   = "單次"
}

// MARK: - Edit Assignment Sheet

struct EditAssignmentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    let assignment: TaskAssignment

    @State private var selectedDifficulty: Difficulty
    @State private var scheduleType: ScheduleType
    @State private var selectedWeekday: Int   // 1=Sun … 7=Sat
    @State private var onceDate: Date

    init(assignment: TaskAssignment) {
        self.assignment = assignment
        _selectedDifficulty = State(initialValue: assignment.template?.difficulty ?? .easy)

        switch assignment.recurrenceRule {
        case .custom(let days):
            _scheduleType = State(initialValue: .weekly)
            _selectedWeekday = State(initialValue: days.first ?? 2)
            _onceDate = State(initialValue: Date())
        case .once(let date):
            _scheduleType = State(initialValue: .once)
            _selectedWeekday = State(initialValue: 2)
            _onceDate = State(initialValue: date)
        default:
            // daily / weekdays / weekends → treat as daily
            _scheduleType = State(initialValue: .daily)
            _selectedWeekday = State(initialValue: 2)
            _onceDate = State(initialValue: Date())
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("難度") {
                    Picker("難度", selection: $selectedDifficulty) {
                        ForEach(Difficulty.allCases, id: \.self) { diff in
                            Text("\(diff.displayName)（\(diff.pointValue) 顆星）").tag(diff)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("排程") {
                    Picker("排程", selection: $scheduleType) {
                        ForEach(ScheduleType.allCases, id: \.self) { type in
                            Text(type.rawValue).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)

                    if scheduleType == .weekly {
                        weekdayPicker
                    } else if scheduleType == .once {
                        DatePicker("日期", selection: $onceDate,
                                   in: Date()...,
                                   displayedComponents: .date)
                    }
                }
            }
            .navigationTitle(assignment.template?.title ?? "編輯任務")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") { save() }
                }
            }
        }
    }

    private var weekdayPicker: some View {
        Picker("星期", selection: $selectedWeekday) {
            Text("週日").tag(1)
            Text("週一").tag(2)
            Text("週二").tag(3)
            Text("週三").tag(4)
            Text("週四").tag(5)
            Text("週五").tag(6)
            Text("週六").tag(7)
        }
    }

    private func save() {
        // If the template is shared with other assignments (e.g. another
        // child also has this task), mutating its `difficulty` in place
        // would silently change everyone's point value. Clone the template
        // first so this edit only affects the current assignment.
        if let tmpl = assignment.template, tmpl.difficulty != selectedDifficulty {
            let assignmentsUsing = (tmpl.assignments ?? []).filter { $0 !== assignment }
            if !assignmentsUsing.isEmpty {
                let clone = TaskTemplate(
                    family: tmpl.family ?? families.first!,
                    title: tmpl.title,
                    taskDescription: tmpl.taskDescription,
                    iconName: tmpl.iconName,
                    category: tmpl.category,
                    difficulty: selectedDifficulty,
                    requiresProof: tmpl.requiresProof
                )
                modelContext.insert(clone)
                assignment.template = clone
            } else {
                tmpl.difficulty = selectedDifficulty
                tmpl.pointValue = selectedDifficulty.pointValue
            }
        }
        switch scheduleType {
        case .daily:
            assignment.recurrenceRule = .daily
        case .weekly:
            assignment.recurrenceRule = .custom([selectedWeekday])
        case .once:
            assignment.recurrenceRule = .once(onceDate)
        }
        try? modelContext.save()
        if let fam = families.first {
            CloudKitSyncService.shared.syncNow(family: fam, profiles: allProfiles)
        }
        dismiss()
    }
}

// MARK: - Template Selector Row

struct TemplateSelectorRow: View {
    let template: TaskTemplate
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        HStack {
            Image(systemName: template.iconName)
                .foregroundStyle(Color.forCategory(template.category))
            Text(template.title)
                .foregroundStyle(.primary)
            Spacer()
            if isSelected {
                Image(systemName: "checkmark")
                    .foregroundStyle(Color.appPrimary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}
