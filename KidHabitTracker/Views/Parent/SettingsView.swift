import SwiftUI
import SwiftData
import UserNotifications

    enum ActiveSheet: Identifiable {
        case changePIN
        /// Post-join mandatory PIN setup (S2.1.1): no current-PIN step, no
        /// cancel, not swipe-dismissable.
        case forcedSetPIN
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
            case .forcedSetPIN: return "forcedSetPIN"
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
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    @Query private var families: [Family]

    @State private var activeSheet: ActiveSheet?
    @State private var showDeleteConfirm = false
    @State private var childToDelete: UserProfile?
    @State private var notificationsEnabled = false
    // Persisted (S2.2.5) so the picker reflects the actually-scheduled time
    // across launches, and so the one-day suppression can restore the
    // repeating reminder with the right time.
    @AppStorage(NotificationService.reminderHourKey) private var reminderHour = 16
    @AppStorage(NotificationService.reminderMinuteKey) private var reminderMinute = 0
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
    /// into `familyCode` only after the user confirms AND the snapshot merges
    /// successfully — persisting it any earlier means a cancelled join leaves
    /// this device pointed at the other family, so the next sync() would
    /// write our data into *their* cloud record.
    @State private var pendingJoinCode: String?
    @AppStorage("familyCode") private var familyCode: String = ""
    @State private var showJoinAlert = false
    @State private var joinCode = ""
    @State private var isDeletingAll = false
    /// Family code held across delete-all retries (familyCode itself is
    /// cleared eagerly to close the resurrect-by-concurrent-sync race).
    @State private var pendingCloudDeleteCode = ""
    @State private var showCloudDeleteFailedAlert = false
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

    // The modifier stack is split into layers (each a separate computed
    // property) so the type-checker verifies each chain independently — the
    // single flat chain blew its time budget once S2 added more alerts
    // (known pre-existing risk in this file).
    var body: some View {
        NavigationStack {
            listWithFilePorts
                .onAppear(perform: handleOnAppear)
        }
    }

    /// Layer 3: file export/import + import/join alerts.
    private var listWithFilePorts: some View {
        listWithDataAlerts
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
                Button("匯入並合併") {
                    if let snapshot = pendingImportSnapshot {
                        applyImport(snapshot)
                        pendingImportSnapshot = nil
                    }
                }
            } message: {
                if let snapshot = pendingImportSnapshot {
                    Text("將把「\(snapshot.familyName)」的資料（匯出於 \(snapshot.exportedAt.formatted(date: .abbreviated, time: .shortened))）與現有資料合併：任務、星星與獎勵會以較新的變更為準，不會整批覆蓋。")
                }
            }
            .alert("恢復預設項目", isPresented: restoreResultAlertBinding) {
                Button("好", role: .cancel) { restoreResultMessage = nil }
            } message: {
                Text(restoreResultMessage ?? "")
            }
            .alert("加入家庭", isPresented: $showJoinAlert) {
                TextField("家庭代碼（英大寫 + 數字）", text: $joinCode)
                    .autocorrectionDisabled()
                Button("加入") { performJoin() }
                Button("取消", role: .cancel) { joinCode = "" }
            } message: {
                Text("輸入另一位家長分享的家庭代碼（6–12 碼），即可同步對方的家庭資料。")
            }
    }

    /// Layer 2: deletion / save / restart alerts.
    private var listWithDataAlerts: some View {
        listWithSheet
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
            .alert("雲端資料刪除失敗", isPresented: $showCloudDeleteFailedAlert) {
                Button("重試") { runCloudDeletionThenLocal() }
                Button("仍要刪除本機", role: .destructive) { deleteLocalData() }
            } message: {
                Text("無法刪除雲端上的家庭資料（\(syncService.syncError ?? "網路或 iCloud 暫時無法連線")）。你可以重試，或先刪除本機資料——但雲端副本會保留，直到之後成功刪除為止。")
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
    }

    /// Layer 1: the settings list itself + navigation chrome + sheet host.
    private var listWithSheet: some View {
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
            case .forcedSetPIN:
                if let family {
                    ChangePINView(family: family, isForcedSetup: true) {
                        // B5: PIN set — retire the persistent post-join flag
                        // (same semantics as the onboarding join path).
                        UserDefaults.standard.removeObject(forKey: "needsPINSetupAfterJoin")
                    }
                }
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
    }

    /// Hoisted out of `body` — the inline closure pushed the modifier chain
    /// past what the type-checker handles in reasonable time (same reason
    /// the alert bindings above are hoisted).
    private func handleOnAppear() {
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
        // Full sync pass (fetch → merge → push). The 1.7 build did an
        // unconditional upload here, which could clobber the cloud
        // with stale local state; read-merge-write can't.
        if let fam = family {
            syncService.sync(family: fam, profiles: allProfiles, context: modelContext)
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

            if syncService.syncBlockedNeedsUpgrade {
                Label("另一台裝置使用較新版本的點點任務，請先更新 App 才能繼續同步。", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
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
                    syncService.sync(family: family, profiles: allProfiles, context: modelContext)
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
                        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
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

    /// Children's names baked into the reminder copy (S2.2.5).
    private var reminderChildNames: [String] {
        children.map(\.name)
    }

    private var notificationSection: some View {
        Section("通知設定") {
            Toggle(isOn: $notificationsEnabled) {
                Label("每日任務提醒", systemImage: "bell.fill")
            }
            .onChange(of: notificationsEnabled) { _, newValue in
                if newValue {
                    NotificationService.requestPermission()
                    NotificationService.scheduleDailyReminder(
                        hour: reminderHour, minute: reminderMinute,
                        childNames: reminderChildNames
                    )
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
                    NotificationService.scheduleDailyReminder(
                        hour: reminderHour, minute: reminderMinute,
                        childNames: reminderChildNames
                    )
                }
                .onChange(of: reminderMinute) { _, _ in
                    NotificationService.scheduleDailyReminder(
                        hour: reminderHour, minute: reminderMinute,
                        childNames: reminderChildNames
                    )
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
                        .foregroundStyle(Color.appSuccess)
                } else {
                    Text("未登入")
                        .font(.subheadline)
                        .foregroundStyle(Color.appSecondary)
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
                }
                .padding(.vertical, 4)
            }

            // Local-store diagnostics (S2.2.1): shown unconditionally — the
            // Dashboard fallback banner deep-links here, so the reason must
            // be visible without first tapping "立即同步並檢查狀態".
            storeDiagnosticsBlock

            Text(iCloudSyncEnabled
                 ? "資料會自動透過 iCloud 在你的所有裝置間同步。停用後需重啟 App 才能生效。"
                 : "iCloud 同步已停用，資料僅儲存於本機。重新啟用後需重啟 App 才能生效。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// ModelContainer init status + error, straight from the UserDefaults
    /// keys the container factory writes. Hoisted out of `syncSection` (and
    /// kept as a small standalone view) for type-checker friendliness.
    @ViewBuilder
    private var storeDiagnosticsBlock: some View {
        let storeStatus = UserDefaults.standard.string(forKey: KidHabitTrackerApp.cloudKitStatusKey)
        let initError = UserDefaults.standard.string(forKey: KidHabitTrackerApp.cloudKitInitErrorKey)
        if storeStatus != nil || initError != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let storeStatus {
                    Text("本機儲存：\(storeStatus)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let initError {
                    Text("錯誤詳情：\(initError)")
                        .font(.caption2)
                        .foregroundStyle(Color.appDanger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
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

            // S2.2.3: retired (isActive == false) templates/rewards live on
            // for history — this page lets parents un-archive them singly.
            NavigationLink {
                ArchivedItemsView()
            } label: {
                Label("已封存的任務與獎勵", systemImage: "archivebox")
            }

            Text("匯出：將完整家庭資料存為 JSON 檔，可透過 AirDrop 或訊息傳給另一位家長。\n匯入：將另一位家長的匯出檔與現有資料合併，較新的變更會被保留，不會整批覆蓋。\n恢復預設：把誤刪的內建任務範本與獎勵補回來，已有的項目不會重複。")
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
        // Record the tombstone BEFORE deleting so the other parent's device
        // deletes the child too instead of resurrecting them on next merge.
        family?.appendTombstone(id: child.id, kind: .profile)
        modelContext.delete(child)
        do { try modelContext.save() } catch { saveError = error.localizedDescription }
        if let fam = family {
            syncService.sync(family: fam, profiles: allProfiles, context: modelContext)
        }
    }

    private func deleteAllData() {
        // Re-entrancy guard — destructive alerts can re-fire if taps
        // register twice while the alert dismisses.
        guard !isDeletingAll else { return }

        pendingCloudDeleteCode = familyCode

        // Eagerly clear the family code FIRST so any concurrent sync()
        // from onAppear / scene-active observers short-circuits and cannot
        // upload a fresh snapshot while we're tearing down. This closes
        // the race window that would otherwise resurrect the family.
        familyCode = ""
        UserDefaults.standard.removeObject(forKey: "familyCode")

        runCloudDeletionThenLocal()
    }

    /// Cloud phase of delete-all (S2.1.3): tombstone the public record (when
    /// a family code exists) and ALWAYS attempt the private-zone wipe —
    /// photos/PIN hashes mirror to the private zone even for families that
    /// never shared a code. Failures surface a retry alert instead of being
    /// silently swallowed; local deletion only proceeds on success or on the
    /// user's explicit "delete local anyway".
    private func runCloudDeletionThenLocal() {
        guard !isDeletingAll else { return }
        isDeletingAll = true
        Task { @MainActor in
            var cloudOK = true
            if !pendingCloudDeleteCode.isEmpty {
                cloudOK = await syncService.markRemoteAsDeleted(code: pendingCloudDeleteCode)
            }
            // Unconditional: zoneNotFound counts as success inside.
            let zoneOK = await syncService.wipePrivateZone()
            cloudOK = cloudOK && zoneOK

            isDeletingAll = false
            if cloudOK {
                deleteLocalData()
            } else {
                showCloudDeleteFailedAlert = true
            }
        }
    }

    /// Local phase of delete-all. Runs after the cloud phase succeeded, or
    /// when the user chooses 仍要刪除本機 despite a cloud failure.
    private func deleteLocalData() {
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
        pendingCloudDeleteCode = ""

        appState.logout()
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
            // Both paths (join by code, file import) go through the same
            // merge engine — nothing is wholesale-deleted, newer edits win,
            // and no logout is needed: @Query views refresh in place.
            try SnapshotMergeService.mergeRemote(snapshot, into: currentFamily, context: modelContext)
            if let code = pendingJoinCode {
                // Join path: only now — after the user confirmed and the
                // merge applied successfully — commit to the new family code.
                familyCode = code
                pendingJoinCode = nil
                // S2.1.1: snapshots don't carry the parent PIN anymore, so a
                // join must not leave this device on the well-known default.
                // Delay past the confirm-alert dismissal animation, same
                // trick as the delete flow.
                if currentFamily.isUsingDefaultPIN {
                    // B5: same persistent flag as the onboarding join path —
                    // killing the app before (or while) the forced sheet is
                    // up must not skip PIN setup; ProfilePickerView and
                    // ParentTabView both re-present on next arrival while
                    // the flag stands and the PIN is still the default.
                    UserDefaults.standard.set(true, forKey: "needsPINSetupAfterJoin")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        activeSheet = .forcedSetPIN
                    }
                }
            }
            // Push the merged result up (fetch → merge → conditional save).
            // Safe even right after a join: the upload is built from the
            // merged store, so it carries the other family's children rather
            // than clobbering them (the 1.7 poisoned-upload bug class).
            syncService.sync(family: currentFamily, profiles: allProfiles, context: modelContext)
        } catch {
            saveError = error.localizedDescription
            pendingJoinCode = nil
        }
    }

    private func performJoin() {
        let code = joinCode.uppercased().trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty else { return }
        joinCode = ""
        // 6-char legacy codes and 10-char (1.8+) codes are both valid.
        guard CloudKitSyncService.familyCodeAcceptedLengths.contains(code.count) else {
            importError = "家庭代碼長度不正確（應為 6–12 碼），請再確認。"
            return
        }
        Task {
            do {
                let snapshot = try await CloudKitSyncService.shared.fetchSnapshot(code: code)
                // Don't persist the code yet — see `pendingJoinCode`.
                pendingJoinCode = code
                pendingImportSnapshot = snapshot
                showImportConfirm = true
            } catch CloudKitSyncService.SyncError.needsUpgrade {
                importError = "對方的資料由較新版本的點點任務建立，請先更新 App 再加入。"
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
        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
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
    /// S2.1.1 forced-setup mode (used right after joining a family): skips
    /// the current-PIN step (the PIN is the known default), hides 取消 and
    /// blocks swipe-dismiss so the default "0000" can't survive a join.
    var isForcedSetup: Bool = false
    /// Invoked after the new PIN has been saved (forced mode uses this to
    /// clear the needs-setup flag).
    var onCompleted: (() -> Void)? = nil
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var currentPIN = ""
    @State private var newPIN = ""
    @State private var confirmPIN = ""
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var step: Int // 0=verify current, 1=enter new, 2=confirm new

    init(family: Family, isForcedSetup: Bool = false, onCompleted: (() -> Void)? = nil) {
        self.family = family
        self.isForcedSetup = isForcedSetup
        self.onCompleted = onCompleted
        _step = State(initialValue: isForcedSetup ? 1 : 0)
    }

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

                if isForcedSetup {
                    Text("你剛加入一個家庭。為保護家庭資料，請先設定這台裝置自己的家長 PIN。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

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
                if !isForcedSetup {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(isForcedSetup)
    }

    private var stepTitle: String {
        switch step {
        case 0: return "輸入目前 PIN"
        case 1: return isForcedSetup ? "設定家長 PIN" : "輸入新 PIN"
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
                    if isForcedSetup && confirmPIN == "0000" {
                        // Forced setup exists to get OFF the default PIN —
                        // re-entering it would defeat the whole point.
                        showError = true
                        errorMessage = "請設定 0000 以外的 PIN"
                        newPIN = ""
                        confirmPIN = ""
                        step = 1
                    } else {
                        family.setPIN(newPIN)
                        onCompleted?()
                        dismiss()
                    }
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
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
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
        level.updatedAt = Date()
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
                            parent.updatedAt = Date()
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
    @State private var gender: Gender?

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
                GenderPickerSection(gender: $gender)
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
                            child.genderEnum = gender
                            child.updatedAt = Date()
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
                gender = child.genderEnum
            }
        }
    }
}

/// Shared 性別 form section (S3.1.2). Kept as its own small view so the
/// SettingsView forms stay type-checker friendly. Percentiles in the growth
/// feature need it; 未設定 keeps working with charts hidden.
struct GenderPickerSection: View {
    @Binding var gender: Gender?

    var body: some View {
        Section {
            Picker("性別", selection: $gender) {
                Text("未設定").tag(Gender?.none)
                Text(Gender.female.displayName).tag(Gender?.some(.female))
                Text(Gender.male.displayName).tag(Gender?.some(.male))
            }
            .pickerStyle(.segmented)
        } header: {
            Text("性別")
        } footer: {
            Text("用於成長紀錄的 WHO 生長百分位比對。")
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
    @State private var gender: Gender?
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
                GenderPickerSection(gender: $gender)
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
        child.genderEnum = gender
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
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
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
                    .foregroundStyle(isPermanentlyLocked ? Color.appDanger : Color.appPrimary)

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

// MARK: - Family Snapshot
// The snapshot DTO (FamilySnapshotData, schema v4) lives in
// Services/SnapshotSchema.swift; the merge/apply engine lives in
// Services/SnapshotMergeService.swift. The 1.7-era wholesale
// delete-and-recreate `applyFamilySnapshot` is gone — every import path
// (cloud sync, join, file import) now merges.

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


