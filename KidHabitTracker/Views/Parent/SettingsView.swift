import SwiftUI
import SwiftData
import UserNotifications

    enum ActiveSheet: Identifiable {
        case changePIN
        case addChild
        case editChild(UserProfile)
        case editParent(UserProfile)
        case editLevel(LevelDefinition)
        case termsOfUse
        case fontsLicense
        case verifyDeletePIN

        var id: String {
            switch self {
            case .changePIN: return "changePIN"
            case .addChild: return "addChild"
            case .editChild(let p): return "editChild-\(p.id)"
            case .editParent(let p): return "editParent-\(p.id)"
            case .editLevel(let l): return "editLevel-\(l.id)"
            case .termsOfUse: return "termsOfUse"
            case .fontsLicense: return "fontsLicense"
            case .verifyDeletePIN: return "verifyDeletePIN"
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
    @State private var iCloudAvailable = false
    @State private var showDeleteAllConfirm = false
    @State private var saveError: String?
    @AppStorage("iCloudSyncEnabled") private var iCloudSyncEnabled = true
    @State private var showICloudRestartAlert = false
    @State private var showExporter = false
    @State private var exportData: Data?
    @State private var lastSyncCheck: Date?
    @State private var syncDiagnostics: CloudKitSharingService.SyncDiagnostics?
    @State private var isCheckingSync = false
    @State private var showImporter = false
    @State private var importError: String?
    @State private var pendingImportSnapshot: FamilySnapshotData?
    @State private var showImportConfirm = false
    /// Join flow only: the fetched-but-not-yet-confirmed family code. Written
    /// into `familyCode` only after the user confirms AND the snapshot applies
    /// successfully — persisting it any earlier means a cancelled join leaves
    /// this device pointed at the other family, so the next syncNow would
    /// overwrite *their* cloud record with our data.
    @State private var pendingJoinCode: String?
    @AppStorage("familyCode") private var familyCode: String = ""
    @State private var showJoinAlert = false
    @State private var joinCode = ""
    @State private var isDeletingAll = false
    @State private var restoreResultMessage: String?
    private let syncService = CloudKitSyncService.shared

    private var family: Family? { families.first }

    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }
    }

    private var parents: [UserProfile] {
        allProfiles.filter { $0.role == .parent }
    }

    // Bindings for the message-carrying alerts, hoisted out of `body` — the
    // inline Binding(get:set:) closures pushed the modifier chain past what
    // the type-checker can handle in reasonable time.
    private var saveErrorAlertBinding: Binding<Bool> {
        Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )
    }

    private var restoreResultAlertBinding: Binding<Bool> {
        Binding(
            get: { restoreResultMessage != nil },
            set: { if !$0 { restoreResultMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                appearanceSection
                pinSection
                childrenSection
                parentSection
                levelSection
                rewardSettingsSection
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
                case .termsOfUse:
                    TermsOfUseView()
                case .fontsLicense:
                    FontsLicenseView()
                case .verifyDeletePIN:
                    if let family {
                        VerifyDeletePINView(family: family) {
                            // Defer the destructive alert past the sheet
                            // dismissal animation so SwiftUI doesn't swallow
                            // the `isPresented` change during the transition.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                showDeleteAllConfirm = true
                            }
                        }
                    }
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
            .alert("刪除所有家庭資料？", isPresented: $showDeleteAllConfirm) {
                Button("取消", role: .cancel) {}
                Button("全部刪除", role: .destructive) {
                    deleteAllData()
                }
            } message: {
                Text("本機與雲端共享的所有家庭成員、任務、星星、獎勵紀錄都會被永久刪除，家庭代碼會重新生成。此操作無法復原。")
            }
            .alert("儲存失敗", isPresented: saveErrorAlertBinding) {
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
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { importFamilyData(from: url) }
                case .failure(let error):
                    importError = "無法開啟檔案：\(error.localizedDescription)"
                }
            }
            .alert("確認匯入", isPresented: $showImportConfirm) {
                Button("取消", role: .cancel) {
                    pendingImportSnapshot = nil
                    // Cancelled join: keep the original familyCode untouched.
                    pendingJoinCode = nil
                }
                Button("匯入並覆蓋", role: .destructive) {
                    if let snapshot = pendingImportSnapshot {
                        applyImport(snapshot)
                        pendingImportSnapshot = nil
                    }
                }
            } message: {
                if let snapshot = pendingImportSnapshot {
                    Text("將以「\(snapshot.familyName)」的資料（匯出於 \(snapshot.exportedAt.formatted(date: .abbreviated, time: .shortened))）覆蓋現有任務、星星與獎勵設定，此操作無法復原。")
                }
            }
            .alert("恢復預設項目", isPresented: restoreResultAlertBinding) {
                Button("好", role: .cancel) { restoreResultMessage = nil }
            } message: {
                Text(restoreResultMessage ?? "")
            }
            .alert("加入家庭", isPresented: $showJoinAlert) {
                TextField("6 位代碼（英大寫 + 數字）", text: $joinCode)
                    .autocorrectionDisabled()
                Button("加入") { performJoin() }
                Button("取消", role: .cancel) { joinCode = "" }
            } message: {
                Text("輸入另一位家長分享的 6 位家庭代碼，即可同步對方的家庭資料。")
            }
            .onAppear {
                checkNotificationStatus()
                // Generate family code on first launch
                if familyCode.isEmpty {
                    familyCode = syncService.generateFamilyCode()
                }
                // Screenshot mode: skip CloudKit network calls so the UI never
                // shows sync errors ("CREATE operation not permitted" etc.) in
                // App Store marketing screenshots taken on the simulator.
                let isScreenshotMode = ProcessInfo.processInfo.arguments.contains("-screenshotMode")
                if isScreenshotMode {
                    syncService.syncError = nil
                    return
                }
                Task {
                    iCloudAvailable = await CloudKitSharingService.shared.checkAccountStatus()
                }
                // Upload current state so the other parent's device can fetch it
                if let fam = family {
                    syncService.syncNow(family: fam, profiles: allProfiles)
                }
            }
        }
    }

    // MARK: - Appearance Section (doodle theme palette)

    private var appearanceSection: some View {
        Section("外觀") {
            DoodlePaletteSwitcher()
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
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
        Section("家長帳號共享") {
            // Family code — display and copy
            HStack {
                Label("家庭代碼", systemImage: "person.2.fill")
                Spacer()
                if familyCode.isEmpty {
                    Text("生成中…")
                        .foregroundStyle(.secondary)
                } else {
                    Text(familyCode)
                        .font(.system(.body, design: .monospaced))
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.appPrimary)
                    Button {
                        UIPasteboard.general.string = familyCode
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .foregroundStyle(Color.appPrimary)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Invite via share sheet
            if !familyCode.isEmpty {
                ShareLink(
                    item: "使用點點任務 App 加入我們的家庭！代碼：\(familyCode)",
                    subject: Text("點點任務家庭邀請")
                ) {
                    Label("邀請另一位家長", systemImage: "square.and.arrow.up")
                }
            }

            // Join a different family
            Button {
                showJoinAlert = true
            } label: {
                Label("加入其他家庭代碼", systemImage: "link.badge.plus")
            }
            .disabled(syncService.isSyncing)

            // Public-DB sync status
            HStack {
                Label(
                    syncService.isSyncing ? "同步中…" : "雲端共享",
                    systemImage: syncService.isSyncing ? "icloud.fill" : "checkmark.icloud"
                )
                .foregroundStyle(syncService.syncError != nil ? Color.appDanger : .primary)
                Spacer()
                if syncService.isSyncing {
                    ProgressView().controlSize(.small)
                } else if let t = syncService.lastSyncTime {
                    Text(t.formatted(date: .omitted, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let err = syncService.syncError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(Color.appDanger)
            }

            // Parents list (editable)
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

            Text("將「家庭代碼」傳給另一位家長，對方在 App 中輸入代碼即可即時同步家庭資料。兩台裝置使用相同代碼後，任何資料變更都會自動推送。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Reward Settings Section

    private var rewardSettingsSection: some View {
        Section {
            if let family {
                Toggle(isOn: Binding(
                    get: { family.dailyCompletionBonusEnabled },
                    set: { family.dailyCompletionBonusEnabled = $0 }
                )) {
                    Label("每日完成獎勵", systemImage: "checkmark.seal.fill")
                }
                .onChange(of: family.dailyCompletionBonusEnabled) { _, newValue in
                    // Revoke or restore today's bonus for every child so
                    // currentStars is immediately correct in all child views.
                    for child in children {
                        PointsService.revokeOrAdjustTodayBonus(for: child, family: family)
                    }
                    if newValue {
                        // Feature just re-enabled: proactively award the bonus
                        // to any child who completed all tasks today but hadn't
                        // received it yet (e.g., feature was off at approval time).
                        for child in children {
                            _ = PointsService.checkDailyBonus(for: child, family: family)
                        }
                    }
                    try? modelContext.save()
                    syncService.syncNow(family: family, profiles: allProfiles)
                }

                if family.dailyCompletionBonusEnabled {
                    Stepper(value: Binding(
                        get: { family.dailyCompletionBonusStars },
                        set: { family.dailyCompletionBonusStars = $0 }
                    ), in: 1...5) {
                        HStack {
                            Text("額外獎勵星數")
                            Spacer()
                            HStack(spacing: 2) {
                                ForEach(0..<family.dailyCompletionBonusStars, id: \.self) { _ in
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(Color.starGold)
                                }
                            }
                        }
                    }
                    .onChange(of: family.dailyCompletionBonusStars) { _, _ in
                        // Adjust today's bonus amount for every child.
                        for child in children {
                            PointsService.revokeOrAdjustTodayBonus(for: child, family: family)
                        }
                        try? modelContext.save()
                        syncService.syncNow(family: family, profiles: allProfiles)
                    }
                }
            }
        } header: {
            Text("獎勵設定")
        } footer: {
            if let family {
                if family.dailyCompletionBonusEnabled {
                    Text("小孩完成當日所有任務後，額外獲得 \(family.dailyCompletionBonusStars) 顆星。")
                } else {
                    Text("開啟後，小孩完成當日所有任務可獲得額外星星獎勵。")
                }
            }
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
                Label("匯出家庭資料", systemImage: "square.and.arrow.up")
            }

            Button {
                showImporter = true
            } label: {
                Label("匯入家庭資料", systemImage: "square.and.arrow.down")
            }

            if let importError {
                Text(importError)
                    .font(.caption)
                    .foregroundStyle(Color.appDanger)
            }

            Button {
                restoreDefaultItems()
            } label: {
                Label("恢復預設任務範本與獎勵", systemImage: "arrow.counterclockwise.circle")
            }

            Text("匯出：將完整家庭資料存為 JSON 檔，可透過 AirDrop 或訊息傳給另一位家長。\n匯入：以另一位家長的匯出檔還原任務、星星與獎勵（現有資料將被覆蓋）。\n恢復預設：把誤刪的內建任務範本與獎勵補回來，已有的項目不會重複。")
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

            Button {
                activeSheet = .fontsLicense
            } label: {
                HStack {
                    Label("字型授權", systemImage: "textformat")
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
                activeSheet = .verifyDeletePIN
            } label: {
                Label("刪除所有家庭資料", systemImage: "trash.fill")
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
        if let fam = family {
            syncService.syncNow(family: fam, profiles: allProfiles)
        }
    }

    private func deleteAllData() {
        // Re-entrancy guard — destructive alerts can re-fire if taps
        // register twice while the alert dismisses.
        guard !isDeletingAll else { return }
        isDeletingAll = true

        let codeToDelete = familyCode

        // 1) Eagerly clear the family code FIRST so any concurrent syncNow()
        //    from onAppear / scene-active observers short-circuits and cannot
        //    upload a fresh snapshot while we're tearing down. This closes
        //    the race window that would otherwise resurrect the family.
        familyCode = ""
        UserDefaults.standard.removeObject(forKey: "familyCode")

        // 2) Await tombstone + private zone wipe BEFORE logging out, so the
        //    "deleted" state is actually durable in CloudKit — not just a
        //    fire-and-forget that might never land on a flaky network.
        Task { @MainActor in
            defer { isDeletingAll = false }

            if !codeToDelete.isEmpty {
                await syncService.markRemoteAsDeleted(code: codeToDelete)
                // Also remove the SwiftData mirror's private zone so photos
                // and PIN hashes don't survive on iCloud after "delete all".
                await syncService.wipePrivateZone()
            }

            // 3) Local SwiftData (cascade via model relationships).
            for family in families { modelContext.delete(family) }
            for profile in allProfiles { modelContext.delete(profile) }
            do {
                try modelContext.save()
            } catch {
                saveError = error.localizedDescription
                return
            }

            NotificationService.cancelAllNotifications()
            // Also clear PIN-lockout state so a fresh install on the same
            // device isn't stuck behind the previous install's attempts.
            UserDefaults.standard.removeObject(forKey: "pinAttempts")
            UserDefaults.standard.removeObject(forKey: "pinLockedUntilEpoch")
            UserDefaults.standard.removeObject(forKey: "pinPermanentLock")

            appState.logout()
        }
    }

    private func exportFamilyData() {
        guard let family = families.first else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let snapshot = FamilySnapshotData(from: family, profiles: allProfiles)
        if let data = try? encoder.encode(snapshot) {
            exportData = data
            showExporter = true
        }
    }

    private func importFamilyData(from url: URL) {
        guard url.startAccessingSecurityScopedResource() else {
            importError = "無法存取檔案，請重試。"
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let snapshot = try decoder.decode(FamilySnapshotData.self, from: data)
            pendingImportSnapshot = snapshot
            // File import is not a join — make sure a stale join code from an
            // earlier aborted join can't leak into this confirmation.
            pendingJoinCode = nil
            importError = nil
            showImportConfirm = true
        } catch {
            importError = "無法解析匯入檔案，請確認格式正確。"
        }
    }

    private func applyImport(_ snapshot: FamilySnapshotData) {
        guard let currentFamily = families.first else { return }
        do {
            try applyFamilySnapshot(snapshot, family: currentFamily, profiles: allProfiles, into: modelContext)
            if let code = pendingJoinCode {
                // Join path: only now — after the user confirmed and the
                // snapshot applied successfully — commit to the new family
                // code. And deliberately NO immediate upload: the snapshot
                // came from the cloud so there's nothing new to push, and a
                // snapshot built from the stale `allProfiles` query (which
                // hasn't seen the just-imported children yet) would poison
                // the other family's record with a missing-children state.
                familyCode = code
                pendingJoinCode = nil
            } else {
                // File-import path: push the imported data to our own record.
                syncService.syncNow(family: currentFamily, profiles: allProfiles)
            }
        } catch {
            saveError = error.localizedDescription
            pendingJoinCode = nil
        }
        appState.logout()
    }

    private func performJoin() {
        let code = joinCode.uppercased().trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty else { return }
        joinCode = ""
        Task {
            do {
                let snapshot = try await CloudKitSyncService.shared.fetchSnapshot(code: code)
                // Don't persist the code yet — see `pendingJoinCode`.
                pendingJoinCode = code
                pendingImportSnapshot = snapshot
                showImportConfirm = true
            } catch {
                importError = "找不到代碼「\(code)」的家庭資料，請確認代碼正確。"
            }
        }
    }

    /// Settings action for B2: bring back deleted built-in templates/rewards.
    private func restoreDefaultItems() {
        guard let family else { return }
        let result = DataSeeder.restoreDefaultTemplatesAndRewards(for: family, in: modelContext)
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
            return
        }
        syncService.syncNow(family: family, profiles: allProfiles)
        if result.templates == 0 && result.rewards == 0 {
            restoreResultMessage = "內建項目都在，沒有需要恢復的項目。"
        } else {
            restoreResultMessage = "已恢復 \(result.templates) 項範本、\(result.rewards) 項獎勵。"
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
                    family.setPIN(newPIN)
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
            TaskSchedulerService.reconcileAssignments(in: modelContext, for: family)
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

// MARK: - Verify PIN for Delete

/// Secondary PIN verification required before wiping all family data.
/// Mirrors `PINEntryView`'s UX (cooldown + hard lockout) but is scoped to
/// one destructive action and hands control back via `onVerified`.
struct VerifyDeletePINView: View {
    let family: Family
    let onVerified: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var pin = ""
    @State private var showError = false
    @State private var attempts = 0
    @State private var lockedUntil: Date?
    @State private var isPermanentlyLocked = false
    @State private var cooldownSecondsLeft = 0
    private let cooldownTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var isInputDisabled: Bool {
        isPermanentlyLocked || lockedUntil != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                Image(systemName: isPermanentlyLocked ? "lock.slash.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(isPermanentlyLocked ? Color.appDanger : Color.appDanger)

                VStack(spacing: 8) {
                    Text("確認家長身份")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text("刪除所有家庭資料前，請再次輸入家長 PIN。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < pin.count ? Color.appDanger : Color.gray.opacity(0.3))
                            .frame(width: 16, height: 16)
                    }
                }
                .padding(.vertical, 8)

                if isPermanentlyLocked {
                    VStack(spacing: 4) {
                        Text("PIN 已鎖定")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.appDanger)
                        Text("請關閉後重新開啟以解鎖")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let unlockAt = lockedUntil {
                    VStack(spacing: 4) {
                        Text("輸入錯誤次數過多")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.appDanger)
                        Text("請等待 \(cooldownSecondsLeft) 秒後重試")
                            .font(.subheadline)
                            .foregroundStyle(Color.appDanger)
                            .monospacedDigit()
                    }
                    .onAppear { cooldownSecondsLeft = max(0, Int(unlockAt.timeIntervalSinceNow)) }
                } else if showError {
                    Text("PIN 碼錯誤，請重試（剩餘嘗試：\(5 - attempts)）")
                        .font(.subheadline)
                        .foregroundStyle(Color.appDanger)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
                    ForEach(1...9, id: \.self) { number in
                        PINButton(label: "\(number)") {
                            appendDigit("\(number)")
                        }
                        .disabled(isInputDisabled)
                    }
                    PINButton(label: "") { }.hidden()
                    PINButton(label: "0") { appendDigit("0") }
                        .disabled(isInputDisabled)
                    PINButton(label: "⌫") { deleteDigit() }
                        .disabled(isInputDisabled)
                }
                .padding(.horizontal, 40)
                .opacity(isInputDisabled ? 0.4 : 1.0)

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
            .onReceive(cooldownTimer) { _ in
                guard let unlockAt = lockedUntil else { return }
                let remaining = Int(unlockAt.timeIntervalSinceNow)
                if remaining <= 0 {
                    lockedUntil = nil
                    cooldownSecondsLeft = 0
                    showError = false
                } else {
                    cooldownSecondsLeft = remaining
                }
            }
        }
    }

    private func appendDigit(_ digit: String) {
        guard !isInputDisabled, pin.count < 4 else { return }
        pin += digit
        showError = false
        if pin.count == 4 { verifyPIN() }
    }

    private func deleteDigit() {
        guard !isInputDisabled, !pin.isEmpty else { return }
        pin.removeLast()
        showError = false
    }

    private func verifyPIN() {
        if family.verifyAndMigratePIN(pin) {
            onVerified()
            dismiss()
        } else {
            showError = true
            pin = ""
            attempts += 1
            if attempts >= 5 {
                isPermanentlyLocked = true
            } else if attempts >= 3 {
                lockedUntil = Date().addingTimeInterval(30)
                cooldownSecondsLeft = 30
            }
        }
    }
}

// MARK: - Family Snapshot (Export / Import)

struct FamilySnapshotData: Codable {
    let version: Int
    let exportedAt: Date
    let familyName: String
    // PIN hash + salt so Join flow can inherit the existing parent PIN
    // instead of silently resetting it to "0000" (which would give anyone
    // with the 6-char family code parent-mode access on first join).
    // Optional for backward compatibility with pre-1.5(4) snapshots.
    let parentPINHash: String?
    let parentPINSalt: String?
    let levelDefinitions: [LevelSnap]
    let taskTemplates: [TemplateSnap]
    let rewards: [RewardSnap]
    let children: [ChildSnap]

    struct LevelSnap: Codable {
        let order: Int
        let name: String
        let requiredStars: Int
        let iconName: String
    }

    // v3 fields (`id`, `templateId`, `taskDescription`, `sortOrder`) are all
    // optional so pre-v3 snapshots still decode (missing key → nil) and old
    // clients simply ignore the extra keys. When an id is present, import
    // matches by id instead of by title/name, so renames no longer break the
    // link between devices.

    struct TemplateSnap: Codable {
        let id: UUID?
        let title: String
        let taskDescription: String?
        let iconName: String
        let category: String
        let difficulty: String
        let pointValue: Int
        let requiresProof: Bool
        let sortOrder: Int?
    }

    struct RewardSnap: Codable {
        let id: UUID?
        let title: String
        let iconName: String
        let cost: Int
        let tier: String
        let rewardDescription: String?
        let sortOrder: Int?
    }

    struct ChildSnap: Codable {
        let id: UUID?
        let name: String
        let avatarName: String
        let currentStars: Int
        let totalStarsEarned: Int
        let currentStreak: Int
        let longestStreak: Int
        let assignments: [AssignmentSnap]
    }

    struct AssignmentSnap: Codable {
        let templateId: UUID?
        let templateTitle: String
        let recurrenceRule: String
        let isActive: Bool
    }

    init(from family: Family, profiles: [UserProfile]) {
        self.version = 3
        self.exportedAt = Date()
        self.familyName = family.name
        self.parentPINHash = family.parentPIN
        self.parentPINSalt = family.parentPINSalt

        self.levelDefinitions = (family.levelDefinitions ?? [])
            .sorted { $0.order < $1.order }
            .map { LevelSnap(order: $0.order, name: $0.name, requiredStars: $0.requiredStars, iconName: $0.iconName) }

        self.taskTemplates = (family.taskTemplates ?? [])
            .filter { $0.isActive }
            .map { TemplateSnap(id: $0.id, title: $0.title, taskDescription: $0.taskDescription, iconName: $0.iconName, category: $0.category.rawValue, difficulty: $0.difficulty.rawValue, pointValue: $0.pointValue, requiresProof: $0.requiresProof, sortOrder: $0.sortOrder) }

        self.rewards = (family.rewards ?? [])
            .filter { $0.isActive }
            .map { RewardSnap(id: $0.id, title: $0.title, iconName: $0.iconName, cost: $0.cost, tier: $0.tier.rawValue, rewardDescription: $0.rewardDescription, sortOrder: $0.sortOrder) }

        self.children = profiles
            .filter { $0.role == .child }
            .map { child in
                let assignments = (child.assignments ?? [])
                    .map { AssignmentSnap(templateId: $0.template?.id, templateTitle: $0.template?.title ?? "", recurrenceRule: $0.recurrenceRuleRaw, isActive: $0.isActive) }
                return ChildSnap(
                    id: child.id,
                    name: child.name,
                    avatarName: child.avatarName,
                    currentStars: child.currentStars,
                    totalStarsEarned: child.totalStarsEarned,
                    currentStreak: child.streakRecord?.currentStreak ?? 0,
                    longestStreak: child.streakRecord?.longestStreak ?? 0,
                    assignments: assignments
                )
            }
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

// MARK: - Apply Family Snapshot (shared by SettingsView + ContentView)

/// Replaces the entire family content (levels, rewards, task templates, children
/// and their star counts / assignments) with the decoded `snapshot`.
/// **Does not** call `appState.logout()` – that is the caller's responsibility.
@MainActor
func applyFamilySnapshot(
    _ snapshot: FamilySnapshotData,
    family: Family,
    profiles: [UserProfile],
    into modelContext: ModelContext
) throws {
    family.name = snapshot.familyName

    // Level definitions
    for ld in (family.levelDefinitions ?? []) { modelContext.delete(ld) }
    for lvl in snapshot.levelDefinitions {
        let ld = LevelDefinition(
            family: family, order: lvl.order,
            name: lvl.name, requiredStars: lvl.requiredStars, iconName: lvl.iconName
        )
        modelContext.insert(ld)
    }

    // Rewards — recreated from the snapshot; when the snap carries an id
    // (v3+) the rebuilt reward keeps that UUID so its identity stays stable
    // across devices.
    for rwd in (family.rewards ?? []) { modelContext.delete(rwd) }
    for rwd in snapshot.rewards {
        let tier = RewardTier(rawValue: rwd.tier) ?? .small
        let r = Reward(
            family: family, title: rwd.title,
            rewardDescription: rwd.rewardDescription, iconName: rwd.iconName,
            cost: rwd.cost, tier: tier, sortOrder: rwd.sortOrder ?? 0
        )
        if let id = rwd.id { r.id = id }
        modelContext.insert(r)
    }

    // Task templates (cascade-deletes assignments + instances). Same id
    // stabilization as rewards; assignments below look templates up by id
    // first and only fall back to title for pre-v3 snapshots.
    for tmpl in (family.taskTemplates ?? []) { modelContext.delete(tmpl) }
    var templatesByTitle: [String: TaskTemplate] = [:]
    var templatesById: [UUID: TaskTemplate] = [:]
    for tmpl in snapshot.taskTemplates {
        let cat  = TaskCategory(rawValue: tmpl.category) ?? .chores
        let diff = Difficulty(rawValue: tmpl.difficulty) ?? .easy
        let t = TaskTemplate(
            family: family, title: tmpl.title,
            taskDescription: tmpl.taskDescription, iconName: tmpl.iconName,
            category: cat, difficulty: diff, requiresProof: tmpl.requiresProof,
            sortOrder: tmpl.sortOrder ?? 0
        )
        if let id = tmpl.id {
            t.id = id
            templatesById[id] = t
        }
        modelContext.insert(t)
        templatesByTitle[tmpl.title] = t
    }

    // Children — match by id (v3+; rename-safe), falling back to name for
    // old snapshots; update stars; create if new; delete if removed.
    let existingChildren = (family.profiles ?? []).filter { $0.role == .child }
    let importedIds   = Set(snapshot.children.compactMap { $0.id })
    let importedNames = Set(snapshot.children.map { $0.name })
    // Zero-children guard: a snapshot with no children while this device has
    // some is almost certainly a poisoned upload (e.g. built right after a
    // join, before the local @Query saw the imported kids) — never let it
    // delete every child. Templates/rewards/levels still apply normally.
    if !(snapshot.children.isEmpty && !existingChildren.isEmpty) {
        for child in existingChildren
        where !importedIds.contains(child.id) && !importedNames.contains(child.name) {
            modelContext.delete(child)
        }
    }
    for childSnap in snapshot.children {
        let child: UserProfile
        if let snapId = childSnap.id,
           let existing = existingChildren.first(where: { $0.id == snapId }) {
            child = existing
            // id matched — carry over a rename instead of deleting/recreating.
            child.name = childSnap.name
        } else if let existing = existingChildren.first(where: {
            // Exclude children that some other snap entry owns by id, so a
            // "rename A + add new child with A's old name" import doesn't
            // write the new child's stars into the renamed child's profile.
            $0.name == childSnap.name && !importedIds.contains($0.id)
        }) {
            child = existing
        } else {
            child = UserProfile(
                family: family, name: childSnap.name,
                role: .child, avatarName: childSnap.avatarName
            )
            if let snapId = childSnap.id { child.id = snapId }
            modelContext.insert(child)
            let streak = StreakRecord(child: child)
            modelContext.insert(streak)
        }
        child.currentStars     = childSnap.currentStars
        child.totalStarsEarned = childSnap.totalStarsEarned
        if let streak = child.streakRecord {
            streak.currentStreak = childSnap.currentStreak
            streak.longestStreak = childSnap.longestStreak
        }
        for asnSnap in childSnap.assignments where asnSnap.isActive {
            let template: TaskTemplate?
            if let tid = asnSnap.templateId, let byId = templatesById[tid] {
                template = byId
            } else {
                template = templatesByTitle[asnSnap.templateTitle]
            }
            guard let template else { continue }
            let rule = RecurrenceRule.decode(asnSnap.recurrenceRule)
            let assignment = TaskAssignment(template: template, assignedTo: child, recurrenceRule: rule)
            modelContext.insert(assignment)
        }
    }

    try modelContext.save()
    TaskSchedulerService.reconcileAssignments(in: modelContext, for: family)
    TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
}

