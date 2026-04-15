import SwiftUI
import SwiftData
import UserNotifications
import CloudKit
import AuthenticationServices

    enum ActiveSheet: Identifiable {
        case changePIN
        case addChild
        case editChild(UserProfile)
        case editParent(UserProfile)
        case editLevel(LevelDefinition)
        case cloudKitShare
        case termsOfUse

        var id: String {
            switch self {
            case .changePIN: return "changePIN"
            case .addChild: return "addChild"
            case .editChild(let p): return "editChild-\(p.id)"
            case .editParent(let p): return "editParent-\(p.id)"
            case .editLevel(let l): return "editLevel-\(l.id)"
            case .cloudKitShare: return "cloudKitShare"
            case .termsOfUse: return "termsOfUse"
            }
        }
    }

struct SettingsView: View {
    /// Hosted Privacy Policy URL (also set in App Store Connect metadata).
    static let privacyPolicyURL = URL(string: "https://www.privacypolicies.com/live/1362d73e-1319-4a7c-88e8-ca1e6eb9fdb0")!

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    @Query private var families: [Family]

    @State private var activeSheet: ActiveSheet?
    @State private var showDeleteConfirm = false
    @State private var childToDelete: UserProfile?
    @State private var notificationsEnabled = false
    @State private var reminderHour = 16
    @State private var reminderMinute = 0
    @State private var currentShare: CKShare?
    @State private var iCloudAvailable = false
    @State private var sharingError: String?
    @State private var isPreparingShare = false
    @State private var showStopSharingConfirm = false
    @State private var isStoppingShare = false
    @State private var showDeleteAllConfirm = false
    @State private var saveError: String?
    @AppStorage("iCloudSyncEnabled") private var iCloudSyncEnabled = true
    @State private var showICloudRestartAlert = false
    @State private var showExporter = false
    @State private var exportData: Data?
    @State private var lastSyncCheck: Date?
    @State private var syncDiagnostics: CloudKitSharingService.SyncDiagnostics?
    @State private var isCheckingSync = false

    private var family: Family? { families.first }

    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }
    }

    private var parents: [UserProfile] {
        allProfiles.filter { $0.role == .parent }
    }

    var body: some View {
        NavigationStack {
            List {
                pinSection
                childrenSection
                parentSection
                levelSection
                notificationSection
                syncSection
                dataSection
                aboutSection
            }
            .navigationTitle("設定")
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
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .changePIN:
                    if let family { ChangePINView(family: family) }
                case .addChild:
                    if let family { AddChildView(family: family) }
                case .editChild(let child):
                    EditChildView(child: child)
                case .editParent(let parent):
                    EditParentView(parent: parent)
                case .editLevel(let level):
                    EditLevelView(level: level)
                case .cloudKitShare:
                    if let share = currentShare {
                        CloudKitSharingView(
                            share: share,
                            container: CloudKitSharingService.shared.container,
                            onDismiss: { activeSheet = nil }
                        )
                    }
                case .termsOfUse:
                    TermsOfUseView()
                }
            }
            .alert("確定要刪除嗎？", isPresented: $showDeleteConfirm) {
                Button("取消", role: .cancel) {}
                Button("刪除", role: .destructive) {
                    if let child = childToDelete {
                        deleteChild(child)
                    }
                }
            } message: {
                if let child = childToDelete {
                    Text("將會刪除「\(child.name)」的所有任務和記錄，此操作無法復原。")
                }
            }
            .alert("停止共享？", isPresented: $showStopSharingConfirm) {
                Button("取消", role: .cancel) {}
                Button("停止共享", role: .destructive) {
                    stopSharing()
                }
            } message: {
                Text("其他家長將無法再看見或編輯家庭資料，但你本機的資料會保留。")
            }
            .alert("刪除所有資料？", isPresented: $showDeleteAllConfirm) {
                Button("取消", role: .cancel) {}
                Button("全部刪除", role: .destructive) {
                    deleteAllData()
                }
            } message: {
                Text("所有家庭成員、任務、星星與獎勵記錄都會被永久刪除，此操作無法復原。")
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
            .alert("需要重新啟動", isPresented: $showICloudRestartAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text("iCloud 同步設定已更新，請重新啟動 App 讓變更生效。")
            }
            .fileExporter(
                isPresented: $showExporter,
                document: exportData.map { FamilyExportDocument(data: $0) },
                contentType: .json,
                defaultFilename: "點點任務匯出"
            ) { _ in
                exportData = nil
            }
            .onAppear {
                checkNotificationStatus()
                Task {
                    iCloudAvailable = await CloudKitSharingService.shared.checkAccountStatus()
                }
            }
        }
    }

    // MARK: - PIN Section

    private var pinSection: some View {
        Section("家長 PIN 碼") {
            Button {
                activeSheet = .changePIN
            } label: {
                HStack {
                    Label("變更 PIN 碼", systemImage: "lock.rotation")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .tint(.primary)
        }
    }

    // MARK: - Children Section

    /// Small avatar thumbnail for the children list — prefers the picked
    /// photo (clipped to a circle) and falls back to the SF Symbol icon.
    @ViewBuilder
    private func childAvatarThumb(_ child: UserProfile) -> some View {
        if let data = child.avatarImageData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .clipShape(Circle())
        } else {
            Image(systemName: child.avatarName)
                .foregroundStyle(Color.appPrimary)
        }
    }

    private var childrenSection: some View {
        Section("小孩管理") {
            ForEach(children, id: \.id) { child in
                HStack {
                    childAvatarThumb(child)
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading) {
                        Text(child.name)
                            .font(.body)
                        Text("\(child.levelName) · \(child.currentStars) 星")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        activeSheet = .editChild(child)
                    } label: {
                        Image(systemName: "pencil.circle")
                            .foregroundStyle(Color.appPrimary)
                    }
                    .buttonStyle(.plain)

                    if children.count > 1 {
                        Button {
                            childToDelete = child
                            showDeleteConfirm = true
                        } label: {
                            Image(systemName: "trash.circle")
                                .foregroundStyle(Color.appDanger)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if children.count < 4 {
                Button {
                    activeSheet = .addChild
                } label: {
                    Label("新增小孩", systemImage: "plus.circle.fill")
                        .foregroundStyle(Color.appPrimary)
                }
            }
        }
    }

    // MARK: - Level (成長等級) Section

    private var sortedLevels: [LevelDefinition] {
        (family?.levelDefinitions ?? []).sorted { $0.order < $1.order }
    }

    private var levelSection: some View {
        Section {
            ForEach(sortedLevels, id: \.id) { level in
                Button {
                    activeSheet = .editLevel(level)
                } label: {
                    HStack {
                        Image(systemName: level.iconName)
                            .foregroundStyle(Color.appSuccess)
                            .frame(width: 30)
                        VStack(alignment: .leading) {
                            Text(level.name)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text("\(level.requiredStars) 星升級")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "pencil.circle")
                            .foregroundStyle(Color.appPrimary)
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("成長等級")
        } footer: {
            Text("調整小孩成長樹等級的名稱和升級所需累積星數。")
                .font(.caption)
        }
    }

    // MARK: - Parent / Sharing Section

    private var parentSection: some View {
        Section("家長管理與共享") {
            // Pass the UserProfile inside the ActiveSheet enum so the sheet
            // is guaranteed to see it — the previous pattern set a separate
            // `@State editingParent` and `activeSheet` in the same tap, which
            // raced the sheet closure on iOS 26 and showed a blank page.
            ForEach(parents, id: \.id) { parent in
                HStack {
                    Image(systemName: "person.fill")
                        .foregroundStyle(Color.appPrimary)
                        .frame(width: 30)
                    Text(parent.name)
                    Spacer()
                    Button {
                        activeSheet = .editParent(parent)
                    } label: {
                        Image(systemName: "pencil.circle")
                            .foregroundStyle(Color.appPrimary)
                    }
                    .buttonStyle(.plain)
                }
            }

            // iCloud sharing status
            if iCloudAvailable {
                Button {
                    prepareAndShowShare()
                } label: {
                    HStack {
                        Label("邀請家長共享資料", systemImage: "person.badge.plus")
                            .foregroundStyle(Color.appPrimary)
                        Spacer()
                        if isPreparingShare {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(isPreparingShare)

                if currentShare != nil {
                    let participantCount = currentShare?.participants.count ?? 0
                    if participantCount > 1 {
                        HStack {
                            Image(systemName: "checkmark.icloud.fill")
                                .foregroundStyle(.green)
                            Text("已與 \(participantCount - 1) 位家長共享")
                                .font(.subheadline)
                        }
                    }

                    Button(role: .destructive) {
                        showStopSharingConfirm = true
                    } label: {
                        HStack {
                            Label("停止共享", systemImage: "person.crop.circle.badge.xmark")
                            Spacer()
                            if isStoppingShare {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(isStoppingShare)
                }

                if let error = sharingError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(Color.appDanger)
                }
            } else {
                HStack {
                    Image(systemName: "exclamationmark.icloud")
                        .foregroundStyle(.orange)
                    Text("請登入 iCloud 以啟用家長共享")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Text("透過 iCloud 邀請另一位家長，雙方裝置上的任務、星星、獎勵將自動同步。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Notification Section

    private var notificationSection: some View {
        Section("通知設定") {
            Toggle(isOn: $notificationsEnabled) {
                Label("每日任務提醒", systemImage: "bell.fill")
            }
            .onChange(of: notificationsEnabled) { _, newValue in
                if newValue {
                    NotificationService.requestPermission()
                    NotificationService.scheduleDailyReminder(hour: reminderHour, minute: reminderMinute)
                } else {
                    NotificationService.cancelAllNotifications()
                }
            }

            if notificationsEnabled {
                HStack {
                    Label("提醒時間", systemImage: "clock.fill")
                    Spacer()
                    Picker("小時", selection: $reminderHour) {
                        ForEach(6..<22, id: \.self) { h in
                            Text(String(format: "%02d", h)).tag(h)
                        }
                    }
                    .pickerStyle(.menu)
                    Text(":")
                    Picker("分鐘", selection: $reminderMinute) {
                        ForEach([0, 15, 30, 45], id: \.self) { m in
                            Text(String(format: "%02d", m)).tag(m)
                        }
                    }
                    .pickerStyle(.menu)
                }
                .onChange(of: reminderHour) { _, _ in
                    NotificationService.scheduleDailyReminder(hour: reminderHour, minute: reminderMinute)
                }
                .onChange(of: reminderMinute) { _, _ in
                    NotificationService.scheduleDailyReminder(hour: reminderHour, minute: reminderMinute)
                }
            }
        }
    }

    // MARK: - Sync Section

    private var syncSection: some View {
        Section("iCloud 同步") {
            Toggle(isOn: $iCloudSyncEnabled) {
                Label("啟用 iCloud 同步", systemImage: "icloud.fill")
            }
            .onChange(of: iCloudSyncEnabled) { _, _ in
                showICloudRestartAlert = true
            }

            HStack {
                Label("iCloud 帳號狀態", systemImage: "person.icloud.fill")
                Spacer()
                if iCloudAvailable {
                    Text("已登入")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                } else {
                    Text("未登入")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            }

            Button {
                runSyncCheck()
            } label: {
                HStack {
                    Label(
                        isCheckingSync ? "檢查中…" : "立即同步並檢查狀態",
                        systemImage: "arrow.triangle.2.circlepath.icloud"
                    )
                    Spacer()
                    if isCheckingSync {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(isCheckingSync || !iCloudSyncEnabled)

            if let lastSyncCheck {
                HStack {
                    Text("上次檢查")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(lastSyncCheck.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let diag = syncDiagnostics {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: diag.zoneExists ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(diag.zoneExists ? Color.appSuccess : Color.appSecondary)
                        Text(diag.summary)
                            .font(.subheadline)
                            .fontWeight(.medium)
                    }
                    if let hint = diag.hint {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let storeStatus = UserDefaults.standard.string(forKey: KidHabitTrackerApp.cloudKitStatusKey) {
                        Text("本機儲存：\(storeStatus)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let initError = UserDefaults.standard.string(forKey: KidHabitTrackerApp.cloudKitInitErrorKey) {
                        Text("錯誤詳情：\(initError)")
                            .font(.caption2)
                            .foregroundStyle(Color.appDanger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }

            Text(iCloudSyncEnabled
                 ? "資料會自動透過 iCloud 在你的所有裝置間同步。停用後需重啟 App 才能生效。"
                 : "iCloud 同步已停用，資料僅儲存於本機。重新啟用後需重啟 App 才能生效。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Saves any pending local changes (wakes up SwiftData's CloudKit exporter)
    /// and then fetches diagnostics so the user can see sync state. There's no
    /// public "push now" API on NSPersistentCloudKitContainer, but saving is
    /// what triggers the background exporter in practice.
    private func runSyncCheck() {
        isCheckingSync = true
        // 1) Flush local context — this enqueues any pending changes for upload.
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
        }
        Task {
            let diag = await CloudKitSharingService.shared.fetchSyncDiagnostics()
            await MainActor.run {
                syncDiagnostics = diag
                iCloudAvailable = diag.isAccountAvailable
                lastSyncCheck = Date()
                isCheckingSync = false
            }
        }
    }

    // MARK: - Data Section

    private var dataSection: some View {
        Section("資料管理") {
            Button {
                exportFamilyData()
            } label: {
                Label("匯出資料", systemImage: "square.and.arrow.up")
            }
            Text("將家庭資料（成員、任務、星星、獎勵）匯出為 JSON 檔案，儲存至 Files App 或 iCloud 雲端硬碟。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - About / Legal Section

    private var aboutSection: some View {
        Section("關於與隱私") {
            Link(destination: Self.privacyPolicyURL) {
                HStack {
                    Label("隱私權政策", systemImage: "hand.raised.fill")
                    Spacer()
                    Image(systemName: "arrow.up.right.square")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .tint(.primary)

            Button {
                activeSheet = .termsOfUse
            } label: {
                HStack {
                    Label("使用條款", systemImage: "doc.text.fill")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .tint(.primary)

            HStack {
                Label("版本", systemImage: "app.badge")
                Spacer()
                Text(appVersion)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button(role: .destructive) {
                showDeleteAllConfirm = true
            } label: {
                Label("刪除所有資料", systemImage: "trash.fill")
            }
        }
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    // MARK: - Actions

    private func deleteChild(_ child: UserProfile) {
        modelContext.delete(child)
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
    }

    private func stopSharing() {
        isStoppingShare = true
        sharingError = nil
        Task {
            do {
                try await CloudKitSharingService.shared.removeShare()
                currentShare = nil
            } catch {
                sharingError = error.localizedDescription
            }
            isStoppingShare = false
        }
    }

    private func deleteAllData() {
        // Delete all profiles, tasks, rewards etc. SwiftData cascades via model relationships
        for family in families {
            modelContext.delete(family)
        }
        for profile in allProfiles {
            modelContext.delete(profile)
        }
        do {
            try modelContext.save()
            appState.logout()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func prepareAndShowShare() {
        guard iCloudAvailable else {
            sharingError = "請先在設定中登入 iCloud 帳號，才能使用家長共享功能。"
            return
        }
        isPreparingShare = true
        sharingError = nil
        Task {
            do {
                let share = try await CloudKitSharingService.shared.getOrCreateShare()
                currentShare = share
                activeSheet = .cloudKitShare
            } catch let ckError as CKError {
                sharingError = ckError.chineseFriendlyMessage
            } catch {
                sharingError = error.localizedDescription
            }
            isPreparingShare = false
        }
    }

    private func exportFamilyData() {
        guard let family = families.first else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let export = FamilyExportData(from: family, profiles: allProfiles)
        if let data = try? encoder.encode(export) {
            exportData = data
            showExporter = true
        }
    }

    private func checkNotificationStatus() {
        Task {
            let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
            await MainActor.run {
                notificationsEnabled = requests.contains { $0.identifier == "daily-reminder" }
            }
        }
    }
}

// MARK: - Change PIN View

struct ChangePINView: View {
    let family: Family
    @Environment(\.dismiss) private var dismiss
    @State private var currentPIN = ""
    @State private var newPIN = ""
    @State private var confirmPIN = ""
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var step = 0 // 0=verify current, 1=enter new, 2=confirm new

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Spacer()

                Image(systemName: step == 0 ? "lock.circle.fill" : "lock.open.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(Color.appPrimary)

                Text(stepTitle)
                    .font(.title2)
                    .fontWeight(.semibold)

                // PIN dots
                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < currentInput.count ? Color.appPrimary : Color.gray.opacity(0.3))
                            .frame(width: 16, height: 16)
                    }
                }

                if showError {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(Color.appDanger)
                }

                // Number pad
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
                    ForEach(1...9, id: \.self) { number in
                        PINButton(label: "\(number)") { appendDigit("\(number)") }
                    }
                    PINButton(label: "") { }.hidden()
                    PINButton(label: "0") { appendDigit("0") }
                    PINButton(label: "⌫") { deleteDigit() }
                }
                .padding(.horizontal, 40)

                Spacer()
            }
            .padding()
            .background(Color.appBackground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private var stepTitle: String {
        switch step {
        case 0: return "輸入目前 PIN"
        case 1: return "輸入新 PIN"
        case 2: return "再次確認新 PIN"
        default: return ""
        }
    }

    private var currentInput: String {
        switch step {
        case 0: return currentPIN
        case 1: return newPIN
        case 2: return confirmPIN
        default: return ""
        }
    }

    private func appendDigit(_ digit: String) {
        showError = false
        switch step {
        case 0:
            guard currentPIN.count < 4 else { return }
            currentPIN += digit
            if currentPIN.count == 4 {
                if family.verifyAndMigratePIN(currentPIN) {
                    step = 1
                } else {
                    showError = true
                    errorMessage = "目前 PIN 碼錯誤"
                    currentPIN = ""
                }
            }
        case 1:
            guard newPIN.count < 4 else { return }
            newPIN += digit
            if newPIN.count == 4 { step = 2 }
        case 2:
            guard confirmPIN.count < 4 else { return }
            confirmPIN += digit
            if confirmPIN.count == 4 {
                if confirmPIN == newPIN {
                    family.parentPIN = Family.hashPIN(newPIN)
                    dismiss()
                } else {
                    showError = true
                    errorMessage = "兩次輸入不一致"
                    confirmPIN = ""
                }
            }
        default: break
        }
    }

    private func deleteDigit() {
        showError = false
        switch step {
        case 0: if !currentPIN.isEmpty { currentPIN.removeLast() }
        case 1: if !newPIN.isEmpty { newPIN.removeLast() }
        case 2: if !confirmPIN.isEmpty { confirmPIN.removeLast() }
        default: break
        }
    }
}

// MARK: - Edit Level View

struct EditLevelView: View {
    let level: LevelDefinition
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var name: String = ""
    @State private var requiredStars: Int = 0
    @State private var iconName: String = "leaf"
    @State private var saveError: String?

    /// Icon choices appropriate for a growth ladder.
    private let iconOptions = [
        "leaf", "leaf.fill", "tree", "tree.fill", "tree.circle.fill",
        "star.circle.fill", "sparkles", "flame.fill",
        "crown.fill", "trophy.fill"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("等級名稱") {
                    TextField("例如：小種子", text: $name)
                }

                Section("升級所需累積星數") {
                    HStack {
                        TextField("星數", value: $requiredStars, format: .number)
                            .keyboardType(.numberPad)
                        Text("星")
                            .foregroundStyle(.secondary)
                    }
                    if level.order == 0 {
                        Text("最低等級固定從 0 星開始，無法修改。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Stepper("微調 (±1)", value: $requiredStars, in: 1...9999, step: 1)
                    }
                }

                Section("圖示") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 12) {
                        ForEach(iconOptions, id: \.self) { option in
                            Button {
                                iconName = option
                            } label: {
                                Image(systemName: option)
                                    .font(.title3)
                                    .foregroundStyle(iconName == option ? Color.appPrimary : .gray)
                                    .frame(width: 44, height: 44)
                                    .background(
                                        Circle()
                                            .fill(iconName == option ? Color.appPrimary.opacity(0.15) : Color.clear)
                                    )
                                    .overlay(
                                        Circle().stroke(iconName == option ? Color.appPrimary : Color.clear, lineWidth: 2)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("編輯等級")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                name = level.name
                requiredStars = level.requiredStars
                iconName = level.iconName
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("確定", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        level.name = trimmed
        // Order-0 tier is pinned at 0 so existing kids don't suddenly fall
        // off the bottom of the ladder.
        level.requiredStars = level.order == 0 ? 0 : max(1, requiredStars)
        level.iconName = iconName
        do {
            try modelContext.save()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - Edit Parent View

struct EditParentView: View {
    let parent: UserProfile
    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("家長名稱") {
                    TextField("名字", text: $name)
                }
            }
            .navigationTitle("編輯家長")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        if !trimmed.isEmpty {
                            parent.name = trimmed
                            dismiss()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { name = parent.name }
        }
    }
}

// MARK: - Edit Child View

struct EditChildView: View {
    let child: UserProfile
    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var selectedAvatar: String = ""
    @State private var hasBirthDate: Bool = false
    @State private var birthDate: Date = Date()

    private let avatarOptions = ChildAvatarCatalog.options

    var body: some View {
        NavigationStack {
            Form {
                Section("名字") {
                    TextField("小孩名字", text: $name)
                }
                Section("頭像") {
                    AvatarPickerGrid(
                        options: avatarOptions,
                        selection: $selectedAvatar
                    )
                }
                Section("生日") {
                    Toggle("設定出生年月日", isOn: $hasBirthDate)
                    if hasBirthDate {
                        DatePicker(
                            "出生日期",
                            selection: $birthDate,
                            in: ...Date(),
                            displayedComponents: .date
                        )
                    }
                }
            }
            .navigationTitle("編輯小孩")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        if !trimmed.isEmpty {
                            child.name = trimmed
                            child.avatarName = selectedAvatar
                            child.birthDate = hasBirthDate ? birthDate : nil
                            dismiss()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                name = child.name
                selectedAvatar = child.avatarName
                hasBirthDate = child.birthDate != nil
                birthDate = child.birthDate ?? Calendar.current.date(byAdding: .year, value: -5, to: Date()) ?? Date()
            }
        }
    }
}

// MARK: - Add Child View

struct AddChildView: View {
    let family: Family
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selectedAvatar = "figure.child"
    @State private var hasBirthDate = false
    @State private var birthDate: Date = Calendar.current.date(byAdding: .year, value: -5, to: Date()) ?? Date()
    @State private var saveError: String?

    private let avatarOptions = ChildAvatarCatalog.options

    var body: some View {
        NavigationStack {
            Form {
                Section("名字") {
                    TextField("小孩名字", text: $name)
                }
                Section("頭像") {
                    AvatarPickerGrid(
                        options: avatarOptions,
                        selection: $selectedAvatar
                    )
                }
                Section("生日") {
                    Toggle("設定出生年月日", isOn: $hasBirthDate)
                    if hasBirthDate {
                        DatePicker(
                            "出生日期",
                            selection: $birthDate,
                            in: ...Date(),
                            displayedComponents: .date
                        )
                    }
                }
            }
            .navigationTitle("新增小孩")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("新增") {
                        addChild()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .alert("儲存失敗", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("重試") { addChild() }
                Button("取消", role: .cancel) { saveError = nil }
            } message: {
                Text("儲存資料時發生錯誤，請重試。")
            }
        }
    }

    private func addChild() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        let child = UserProfile(
            family: family,
            name: trimmed,
            role: .child,
            avatarName: selectedAvatar,
            birthDate: hasBirthDate ? birthDate : nil
        )
        modelContext.insert(child)

        let streak = StreakRecord(child: child)
        modelContext.insert(streak)

        // Assign default tasks
        let defaultTasks = ["刷牙", "整理房間"]
        for title in defaultTasks {
            if let template = (family.taskTemplates ?? []).first(where: { $0.title == title }) {
                let assignment = TaskAssignment(
                    template: template,
                    assignedTo: child,
                    recurrenceRule: .daily
                )
                modelContext.insert(assignment)
            }
        }

        do {
            try modelContext.save()
            TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - Terms of Use View

struct TermsOfUseView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("使用條款")
                        .font(.largeTitle)
                        .fontWeight(.bold)

                    Text("最後更新日期：2026 年 4 月")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    termsSection(
                        title: "1. 接受條款",
                        body: "使用本 App 即表示你同意遵守以下條款。若不同意，請停止使用本 App。"
                    )

                    termsSection(
                        title: "2. 使用範圍",
                        body: "本 App 為家庭內部使用的任務管理工具。請家長負責設定 PIN 碼並妥善保管，避免兒童在未經允許下變更設定或兌換獎勵。"
                    )

                    termsSection(
                        title: "3. 資料責任",
                        body: "你需自行負責備份重要資料。我們不保證 iCloud 同步或資料持久儲存，建議定期在家長裝置上確認資料完整性。"
                    )

                    termsSection(
                        title: "4. 免責聲明",
                        body: "本 App 依「現狀」提供，不提供任何明示或暗示的保證。在法律允許的最大範圍內，開發者不對任何直接或間接損失負責。"
                    )

                    termsSection(
                        title: "5. 條款變更",
                        body: "我們可能會不定期更新本條款。變更後繼續使用 App 即表示你接受新條款。"
                    )
                }
                .padding()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func termsSection(title: String, body text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
            Text(text)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Export Data Models

struct FamilyExportData: Encodable {
    let exportedAt: Date
    let familyName: String
    let children: [ChildExport]
    let rewards: [RewardExport]

    init(from family: Family, profiles: [UserProfile]) {
        exportedAt = Date()
        familyName = family.name
        children = profiles
            .filter { $0.role == .child }
            .map { ChildExport(from: $0) }
        rewards = (family.rewards ?? [])
            .filter { $0.isActive }
            .map { RewardExport(from: $0) }
    }
}

struct ChildExport: Encodable {
    let name: String
    let currentStars: Int
    let totalStarsEarned: Int
    let currentStreak: Int
    let longestStreak: Int
    let tasks: [TaskExport]
    let redemptions: [RedemptionExport]

    init(from child: UserProfile) {
        name = child.name
        currentStars = child.currentStars
        totalStarsEarned = child.totalStarsEarned
        currentStreak = child.streakRecord?.currentStreak ?? 0
        longestStreak = child.streakRecord?.longestStreak ?? 0
        let allInstances = (child.assignments ?? []).flatMap { $0.instances ?? [] }
        tasks = allInstances.map { TaskExport(from: $0) }
        redemptions = (child.redemptions ?? []).map { RedemptionExport(from: $0) }
    }
}

struct TaskExport: Encodable {
    let title: String
    let category: String
    let date: Date
    let status: String
    let pointsAwarded: Int

    init(from instance: TaskInstance) {
        title = instance.taskTitle
        category = instance.taskCategory.rawValue
        date = instance.date
        status = instance.status.rawValue
        pointsAwarded = instance.pointsAwarded
    }
}

struct RedemptionExport: Encodable {
    let rewardTitle: String
    let pointsSpent: Int
    let requestedAt: Date
    let status: String

    init(from redemption: RewardRedemption) {
        rewardTitle = redemption.rewardTitle
        pointsSpent = redemption.pointsSpent
        requestedAt = redemption.requestedAt
        status = redemption.status.rawValue
    }
}

struct RewardExport: Encodable {
    let title: String
    let cost: Int
    let tier: String

    init(from reward: Reward) {
        title = reward.title
        cost = reward.cost
        tier = reward.tier.rawValue
    }
}

// MARK: - FileDocument wrapper for export

import UniformTypeIdentifiers

struct FamilyExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

