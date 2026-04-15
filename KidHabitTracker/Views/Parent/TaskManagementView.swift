import SwiftUI
import SwiftData

struct TaskManagementView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \TaskTemplate.title) private var templates: [TaskTemplate]
    @Query private var allProfiles: [UserProfile]

    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }
    }
    @State private var showCreateSheet = false

    var body: some View {
        NavigationStack {
            List {
                // Active assignments by child
                ForEach(children, id: \.id) { child in
                    Section(child.name) {
                        ForEach((child.assignments ?? []).filter { $0.isActive }, id: \.id) { assignment in
                            AssignmentRow(assignment: assignment)
                        }
                        .onDelete { offsets in
                            deleteAssignments(for: child, at: offsets)
                        }
                    }
                }

                // Template library
                Section("任務範本庫") {
                    ForEach(TaskCategory.allCases, id: \.self) { category in
                        let categoryTemplates = templates.filter { $0.category == category && $0.isActive }
                        if !categoryTemplates.isEmpty {
                            DisclosureGroup {
                                ForEach(categoryTemplates, id: \.id) { template in
                                    TemplateRow(template: template)
                                }
                            } label: {
                                Label(category.displayName, systemImage: category.iconName)
                                    .foregroundStyle(Color.forCategory(category))
                            }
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
        }
    }

    private func deleteAssignments(for child: UserProfile, at offsets: IndexSet) {
        let activeAssignments = (child.assignments ?? []).filter { $0.isActive }
        for index in offsets {
            activeAssignments[index].isActive = false
        }
        try? modelContext.save()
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
        }
    }
}

struct TemplateRow: View {
    let template: TaskTemplate

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: template.iconName)
                .foregroundStyle(Color.forCategory(template.category))

            Text(template.title)
                .font(.body)

            Spacer()

            Text(template.difficulty.displayName)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct TaskCreationView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \TaskTemplate.title) private var templates: [TaskTemplate]
    @Query private var allProfiles: [UserProfile]

    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }
    }
    @Query private var families: [Family]

    @State private var title = ""
    @State private var selectedCategory: TaskCategory = .chores
    @State private var selectedDifficulty: Difficulty = .easy
    @State private var selectedChild: UserProfile?
    @State private var selectedRule: RecurrenceRule = .daily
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
        }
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
            Picker("排程", selection: $selectedRule) {
                Text("每天").tag(RecurrenceRule.daily)
                Text("平日").tag(RecurrenceRule.weekdays)
                Text("週末").tag(RecurrenceRule.weekends)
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

        let assignment = TaskAssignment(
            template: template,
            assignedTo: child,
            recurrenceRule: selectedRule
        )
        modelContext.insert(assignment)
        try? modelContext.save()

        // Generate today's instance if applicable
        TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
        dismiss()
    }
}

struct TemplateSelectorRow: View {
    let template: TaskTemplate
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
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
        }
    }
}
