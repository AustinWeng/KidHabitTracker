import SwiftUI
import Combine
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
        /// 1.16 旅行共享：開關第一次打開時的一次性說明卡（N 張／約 X MB）。
        case travelShareIntro(photoCount: Int, megabytes: Int)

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
            case .travelShareIntro: return "travelShareIntro"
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
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]
    @Query private var families: [Family]

    @State private var activeSheet: ActiveSheet?
    @State private var showDeleteConfirm = false
    @State private var childToDelete: UserProfile?
    /// Drives the 已封存 push (replaces the plain NavigationLink row so the
    /// row itself can be a doodle card).
    @State private var showArchivedItems = false
    /// 1.11 匯出批：日記備份頁的 push（同 showArchivedItems 的 state-driven hop）。
    @State private var showDiaryExport = false
    @State private var notificationsEnabled = false
    // Persisted (S2.2.5) so the picker reflects the actually-scheduled time
    // across launches, and so the one-day suppression can restore the
    // repeating reminder with the right time.
    @AppStorage(NotificationService.reminderHourKey) private var reminderHour = 16
    @AppStorage(NotificationService.reminderMinuteKey) private var reminderMinute = 0
    @State private var iCloudAvailable = false
    @State private var showDeleteAllConfirm = false
    @State private var saveError: String?
    @AppStorage(TravelShareSettings.iCloudSyncKey) private var iCloudSyncEnabled = true
    @State private var showICloudRestartAlert = false
    @State private var showExporter = false
    @State private var exportData: Data?
    @State private var lastSyncCheck: Date?
    @State private var syncDiagnostics: CloudKitSharingService.SyncDiagnostics?
    @State private var isCheckingSync = false
    /// 1.16 搬遷 PR：主 store 的 1.15 舊旅行列刪不掉時的錯誤（LegacyTravelMigration
    /// 寫進 UserDefaults）。實機 TestFlight 沒接 Xcode，只 print 等於沒回報——隱私承諾
    /// （「刪除所有資料」刪不到主 store 殘留的照片 blob）會一直破著而沒人知道。
    @State private var legacyCleanupError: String?
    @State private var isRetryingLegacyCleanup = false
    @State private var showImporter = false
    @State private var importError: String?
    /// 1.12.1 (3)：加入代碼的錯誤改用當場 alert 呈現。先前借用 importError
    /// 顯示在頁面更下方的「資料管理」區塊，使用者看起來就是「沒反應」。
    @State private var joinErrorAlert: String?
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

    // 1.16 旅行回憶家庭共享（PR2-U）：兩個子開關走契約的 UserDefaults key
    //（TravelShareSettings；缺值＝開／只 Wi-Fi），「共享狀態」列 push 詳情頁。
    @AppStorage(TravelShareSettings.enabledKey) private var travelShareEnabled = true
    @AppStorage(TravelShareSettings.allowsCellularKey) private var travelShareAllowsCellular = false
    /// 說明卡旗標（決策 (a)）：確認前「共享狀態」列點下去先彈說明卡，不 push 詳情頁。
    @AppStorage(TravelShareSettings.introShownKey) private var travelShareIntroShown = false
    @State private var showTravelShareDetail = false
    /// 刪除所有資料：owner 刪共享 zone 失敗的原因（阻止本機刪除並提示，比照私有 zone）。
    @State private var travelShareDeleteError: String?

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

    /// 「雲端資料刪除失敗」括號內的原因：旅行共享 zone 刪不掉優先點名，
    /// 否則沿用家庭同步的錯誤，再退回通用文案。
    private var cloudDeleteFailureDetail: String {
        if let travelShareDeleteError {
            return String(localized: "旅行照片：\(travelShareDeleteError)")
        }
        return syncService.syncError ?? String(localized: "網路或 iCloud 暫時無法連線")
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
                defaultFilename: String(localized: "點點任務匯出")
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
                    importError = String(localized: "無法開啟檔案：\(error.localizedDescription)")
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
            .alert("無法加入家庭", isPresented: Binding(
                get: { joinErrorAlert != nil },
                set: { if !$0 { joinErrorAlert = nil } }
            )) {
                Button("好", role: .cancel) { joinErrorAlert = nil }
            } message: {
                Text(joinErrorAlert ?? "")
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
                    // 1.13：日記只存本機＋私有庫、不進家庭快照——刪小孩會 cascade
                    // 清光且另一台裝置沒有副本，警語必須點名並引導先備份。
                    Text("將會刪除「\(child.name)」的所有任務和記錄；這個小孩的日記（含錄音與照片）也會一併刪除，建議先到「日記備份」匯出。此操作無法復原。")
                }
            }
            .alert("刪除所有家庭資料？", isPresented: $showDeleteAllConfirm) {
                Button("取消", role: .cancel) {}
                Button("全部刪除", role: .destructive) {
                    deleteAllData()
                }
            } message: {
                // 1.16：旅行照片（家庭共享區域）也在刪除範圍內，文案點名。
                Text("本機與雲端共享的所有家庭成員、任務、星星、獎勵紀錄與旅行照片都會被永久刪除，家庭代碼會重新生成。此操作無法復原。")
            }
            .alert("雲端資料刪除失敗", isPresented: $showCloudDeleteFailedAlert) {
                Button("重試") { runCloudDeletionThenLocal() }
                Button("仍要刪除本機", role: .destructive) { deleteLocalData() }
            } message: {
                Text("無法刪除雲端上的家庭資料（\(cloudDeleteFailureDetail)）。你可以重試，或先刪除本機資料——但雲端副本會保留，直到之後成功刪除為止。")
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
        ScrollViewReader { scrollProxy in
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
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { DoodlePaperBackground() }
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.inline)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                DoodleNavCircleButton(systemName: "house.fill", accessibility: String(localized: "回總覽")) {
                    appState.selectedParentTab = 0
                }
            }
            ToolbarItem(placement: .principal) {
                Text("設定")
                    .parentFont(.doodleTitle(20))
                    .parentInk()
            }
        }
        .parentTint()
        // S2.2.3 push destination (was a bare NavigationLink row; the doodle
        // card row keeps the same push behaviour via this state-driven hop).
        .navigationDestination(isPresented: $showArchivedItems) {
            ArchivedItemsView()
        }
        // 1.11 匯出批：日記備份頁。
        .navigationDestination(isPresented: $showDiaryExport) {
            DiaryExportView()
        }
        // 1.16 旅行共享：「共享狀態」列 → 參與者／重新同步／錯誤說明。
        .navigationDestination(isPresented: $showTravelShareDetail) {
            TravelShareDetailView()
        }
        #if DEBUG
        // Same hook family as DashboardView: "-screenshotScroll=bottom"
        // scrolls to the last settings card so simulator captures can verify
        // the lower half (simctl can screenshot but not scroll); "=sync"
        // centers the iCloud card (middle third). "-screenshotPush=archived"
        // / "=fonts" land on the archive page / fonts-license sheet, because
        // simctl can screenshot but not tap.
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            guard args.contains("-screenshotMode") else { return }
            if args.contains("-screenshotScroll=bottom") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    scrollProxy.scrollTo("settingsBottom", anchor: .bottom)
                }
            }
            if args.contains("-screenshotScroll=sync") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    scrollProxy.scrollTo("settingsSync", anchor: .center)
                }
            }
            // 1.16："=travelShare" bottoms the sharing-status row — en/ja copy is
            // longer and "=sync" (centered on the iCloud card) leaves that row
            // under the tab bar.
            if args.contains("-screenshotScroll=travelShare") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    scrollProxy.scrollTo("settingsTravelShare", anchor: .bottom)
                }
            }
            if args.contains("-screenshotPush=archived") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    showArchivedItems = true
                }
            }
            // 1.11 匯出批：日記備份頁截圖（simctl 可截圖但不能點）。
            if args.contains("-screenshotPush=diaryExport") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    showDiaryExport = true
                }
            }
            if args.contains("-screenshotPush=fonts") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    activeSheet = .fontsLicense
                }
            }
            // 1.16 旅行共享：撥假狀態（-screenshotTravelShare=…）＋ push 詳情頁。
            TravelShareScreenshotHook.applyIfRequested()
            if args.contains("-screenshotPush=travelShare") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    showTravelShareDetail = true
                }
            }
            if args.contains("-screenshotPush=travelShareIntro") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    activeSheet = .travelShareIntro(photoCount: 12, megabytes: 6)
                }
            }
        }
        #endif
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
            // 1.13 (#6)：四條編輯路徑儲存成功後立即推送同步（onSaved）。
            case .addChild:
                if let family { AddChildView(family: family, onSaved: syncAfterEdit) }
            case .editChild(let child):
                EditChildView(child: child, onSaved: syncAfterEdit)
            case .editParent(let parent):
                EditParentView(parent: parent, onSaved: syncAfterEdit)
            case .editLevel(let level):
                EditLevelView(level: level, onSaved: syncAfterEdit)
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
            case .travelShareIntro(let photoCount, let megabytes):
                // 1.16：開關第一次打開的一次性說明卡。「開始共享」保持開、觸發
                // 引擎（setEnabled(true) 內部已跑一輪，不再多叫 syncNow）；「先不要」
                // 把開關關回去。兩者都記錄已顯示。
                TravelShareIntroSheet(photoCount: photoCount, megabytes: megabytes) {
                    TravelShareIntro.hasShown = true
                    activeSheet = nil
                    travelShareEnabled = true
                    Task { await TravelShareEngine.shared.setEnabled(true) }
                } onLater: {
                    TravelShareIntro.hasShown = true
                    activeSheet = nil
                    travelShareEnabled = false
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
        legacyCleanupError = UserDefaults.standard.string(forKey: LegacyTravelMigration.cleanupErrorKey)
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

    // MARK: - Appearance Section (doodle theme palette + parent UI style)

    private var appearanceSection: some View {
        Section {
            // The switchers already carry their own doodle card; the
            // list-row treatment just floats them on the ruled paper.
            // (In classic mode both fall back to plain grouped rows.)
            DoodlePaletteSwitcher()
                .doodleListRow()
            ParentStyleSwitcher()
                .doodleListRow()
        } header: {
            DoodleSectionHeader(text: String(localized: "外觀"))
        }
    }

    // MARK: - PIN Section

    private var pinSection: some View {
        Section {
            Button {
                activeSheet = .changePIN
            } label: {
                DoodleSettingsRow(
                    icon: "lock.rotation",
                    iconFill: theme.purple.opacity(0.55),
                    title: String(localized: "變更 PIN 碼")
                ) {
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)
        } header: {
            DoodleSectionHeader(text: String(localized: "家長 PIN 碼"))
        }
    }

    /// Soft trailing chevron for tappable settings rows.
    private var rowChevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.bold))
            .parentInkSoft(0.7)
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
        Section {
            ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                HStack(spacing: 12) {
                    childAvatarThumb(child)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(parentStyle == .classic ? ParentClassicColors.fieldFill : .white))
                        .overlay(Circle().stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 2))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(child.name)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                        Text("\(child.levelName) · \(child.currentStars) 星")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                    }
                    Spacer()
                    Button {
                        activeSheet = .editChild(child)
                    } label: {
                        Image(systemName: "pencil.circle")
                            .font(.title3)
                            .parentInkSoft()
                    }
                    .buttonStyle(.plain)

                    if children.count > 1 {
                        Button {
                            childToDelete = child
                            showDeleteConfirm = true
                        } label: {
                            Image(systemName: "trash.circle")
                                .font(.title3)
                                .foregroundStyle(Color.appDanger)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .settingsCardRow(background: index.isMultiple(of: 2) ? theme.paper : theme.cream)
            }

            if children.count < 4 {
                Button {
                    activeSheet = .addChild
                } label: {
                    DoodleSettingsRow(
                        icon: "plus",
                        iconFill: theme.gold,
                        title: String(localized: "新增小孩")
                    ) {
                        EmptyView()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .settingsCardRow(background: theme.paper)
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "小孩管理"))
        }
    }

    // MARK: - Level (成長等級) Section

    private var sortedLevels: [LevelDefinition] {
        (family?.levelDefinitions ?? []).sorted { $0.order < $1.order }
    }

    private var levelSection: some View {
        Section {
            ForEach(Array(sortedLevels.enumerated()), id: \.element.id) { index, level in
                Button {
                    activeSheet = .editLevel(level)
                } label: {
                    DoodleSettingsRow(
                        icon: level.iconName,
                        iconFill: theme.lime.opacity(0.6),
                        title: level.name,
                        subtitle: String(localized: "\(level.requiredStars) 星升級")
                    ) {
                        Image(systemName: "pencil.circle")
                            .font(.title3)
                            .parentInkSoft()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .settingsCardRow(background: index.isMultiple(of: 2) ? theme.paper : theme.cream)
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "成長等級"))
        } footer: {
            DoodleSectionFooter(text: String(localized: "調整小孩成長樹等級的名稱和升級所需累積星數。"))
        }
    }

    // MARK: - Parent / Sharing Section

    private var parentSection: some View {
        Section {
            familyCodeRow
            inviteAndJoinRows
            syncStatusCard
            parentRows
        } header: {
            DoodleSectionHeader(text: String(localized: "家長帳號共享"))
        } footer: {
            DoodleSectionFooter(text: String(localized: "將「家庭代碼」傳給另一位家長，對方在 App 中輸入代碼即可即時同步家庭資料。兩台裝置使用相同代碼後，任何資料變更都會自動推送。"))
        }
    }

    /// Family code — display and copy.
    private var familyCodeRow: some View {
        DoodleSettingsRow(
            icon: "person.2.fill",
            iconFill: theme.blue.opacity(0.55),
            title: String(localized: "家庭代碼")
        ) {
            if familyCode.isEmpty {
                Text("生成中…")
                    .parentFont(.doodleBody(14))
                    .parentInkSoft()
            } else {
                Text(familyCode)
                    .font(.system(.subheadline, design: .monospaced))
                    .fontWeight(.semibold)
                    .parentInk()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Button {
                    UIPasteboard.general.string = familyCode
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                        .parentInkSoft()
                }
                .buttonStyle(.plain)
            }
        }
        .settingsCardRow(background: theme.cream)
    }

    @ViewBuilder
    private var inviteAndJoinRows: some View {
        // Invite via share sheet
        if !familyCode.isEmpty {
            ShareLink(
                item: String(localized: "使用點點任務 App 加入我們的家庭！代碼：\(familyCode)\n下載 App：https://apps.apple.com/app/id6762136582"),
                subject: Text("點點任務家庭邀請")
            ) {
                DoodleSettingsRow(
                    icon: "square.and.arrow.up",
                    iconFill: theme.blue.opacity(0.55),
                    title: String(localized: "邀請另一位家長")
                ) {
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)
        }

        // Join a different family
        Button {
            showJoinAlert = true
        } label: {
            DoodleSettingsRow(
                icon: "link.badge.plus",
                iconFill: theme.blue.opacity(0.55),
                title: String(localized: "加入其他家庭代碼")
            ) {
                rowChevron
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(syncService.isSyncing)
        .settingsCardRow(background: theme.paper)
    }

    /// Public-DB sync status (+ error / needs-upgrade notes on the same card).
    private var syncStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            DoodleSettingsRow(
                icon: syncService.isSyncing ? "icloud.fill" : "checkmark.icloud",
                iconFill: syncService.syncError != nil
                    ? theme.red.opacity(0.7)
                    : theme.green.opacity(0.6),
                title: syncService.isSyncing ? String(localized: "同步中…") : String(localized: "雲端共享")
            ) {
                if syncService.isSyncing {
                    ProgressView().controlSize(.small).tint(theme.inkSoft)
                } else if let t = syncService.lastSyncTime {
                    Text(t.formatted(date: .omitted, time: .shortened))
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                }
            }

            if let err = syncService.syncError {
                Text(err)
                    .parentFont(.doodleBody(12))
                    .foregroundStyle(Color.appDanger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if syncService.syncBlockedNeedsUpgrade {
                Label("另一台裝置使用較新版本的點點任務，請先更新 App 才能繼續同步。", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                    .parentFont(.doodleBody(12))
                    .foregroundStyle(Color.appDanger)
            }
        }
        .settingsCardRow(background: theme.cream)
    }

    /// Parents list (editable).
    private var parentRows: some View {
        ForEach(parents, id: \.id) { parent in
            DoodleSettingsRow(
                icon: "person.fill",
                iconFill: theme.orange.opacity(0.55),
                title: parent.name
            ) {
                Button {
                    activeSheet = .editParent(parent)
                } label: {
                    Image(systemName: "pencil.circle")
                        .font(.title3)
                        .parentInkSoft()
                }
                .buttonStyle(.plain)
            }
            .settingsCardRow(background: theme.paper)
        }
    }

    // MARK: - Reward Settings Section

    private var rewardSettingsSection: some View {
        Section {
            if let family {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { family.dailyCompletionBonusEnabled },
                        set: { family.dailyCompletionBonusEnabled = $0 }
                    )) {
                        DoodleSettingsRow(
                            icon: "checkmark.seal.fill",
                            iconFill: theme.gold.opacity(0.7),
                            title: String(localized: "每日完成獎勵")
                        ) {
                            EmptyView()
                        }
                    }
                    .tint(theme.primary)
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
                        DoodleDashedLine()
                        Stepper(value: Binding(
                            get: { family.dailyCompletionBonusStars },
                            set: { family.dailyCompletionBonusStars = $0 }
                        ), in: 1...5) {
                            HStack {
                                Text("額外獎勵星數")
                                    .parentFont(.doodleHandwrite(15))
                                    .parentInk()
                                Spacer()
                                HStack(spacing: 2) {
                                    ForEach(0..<family.dailyCompletionBonusStars, id: \.self) { _ in
                                        Image(systemName: "star.fill")
                                            .font(.caption)
                                            .foregroundStyle(theme.gold)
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
                .settingsCardRow(background: theme.paper)

                // 1.9 約定機制：每日扣星上限（比照每日完成獎勵的 UI 模式）
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { family.dailyPenaltyCapEnabled },
                        set: {
                            family.dailyPenaltyCapEnabled = $0
                            family.penaltySettingsUpdatedAt = Date()
                        }
                    )) {
                        DoodleSettingsRow(
                            icon: "hand.raised.fill",
                            iconFill: theme.orange.opacity(0.6),
                            title: String(localized: "每日扣星上限")
                        ) {
                            EmptyView()
                        }
                    }
                    .tint(theme.primary)
                    .onChange(of: family.dailyPenaltyCapEnabled) { _, _ in
                        try? modelContext.save()
                        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
                    }

                    if family.dailyPenaltyCapEnabled {
                        DoodleDashedLine()
                        Stepper(value: Binding(
                            get: { family.dailyPenaltyCap },
                            set: {
                                family.dailyPenaltyCap = $0
                                family.penaltySettingsUpdatedAt = Date()
                            }
                        ), in: 1...10) {
                            HStack {
                                Text("每天最多扣")
                                    .parentFont(.doodleHandwrite(15))
                                    .parentInk()
                                Spacer()
                                HStack(spacing: 3) {
                                    Text("\(family.dailyPenaltyCap)")
                                        .parentFont(.doodleHandwrite(16))
                                        .parentInk()
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(theme.gold)
                                }
                            }
                        }
                        .onChange(of: family.dailyPenaltyCap) { _, _ in
                            try? modelContext.save()
                            syncService.sync(family: family, profiles: allProfiles, context: modelContext)
                        }
                    }
                }
                .settingsCardRow(background: theme.paper)
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "獎勵設定"))
        } footer: {
            if let family {
                let bonusText = family.dailyCompletionBonusEnabled
                    ? String(localized: "小孩完成當日所有任務後，額外獲得 \(family.dailyCompletionBonusStars) 顆星。")
                    : String(localized: "開啟後，小孩完成當日所有任務可獲得額外星星獎勵。")
                let capText = family.dailyPenaltyCapEnabled
                    ? String(localized: "約定扣星每天全家最多 \(family.dailyPenaltyCap) 顆；達上限後仍可記錄約定與指派補救任務。")
                    : String(localized: "每日扣星上限已關閉——約定扣星不設每日總量限制。")
                DoodleSectionFooter(text: bonusText + "\n" + capText)
            }
        }
    }

    // MARK: - Notification Section

    /// Children's names baked into the reminder copy (S2.2.5).
    private var reminderChildNames: [String] {
        children.map(\.name)
    }

    /// 1.13 (#5/#10)：通知開關的副作用只在使用者親手切換時發生。以前掛在
    /// onChange(of: notificationsEnabled)，checkNotificationStatus 非同步回寫
    /// 的程式性狀態也會觸發：回寫 true 就重排每日提醒，把「今天已抑制、只剩
    /// 明天單次」的提醒換回今天也會響的重複提醒；回寫 false（抑制後的單次已
    /// 被消耗、pending 暫時是空的）就 cancelAllNotifications 順手把
    /// dailyReminderEnabled 關掉，之後 restoreDailyReminderIfNeeded 永遠 guard
    /// 掉。現在程式性回寫直接改 @State、不經過這個 setter，也就沒有副作用。
    private var notificationsToggleBinding: Binding<Bool> {
        Binding(
            get: { notificationsEnabled },
            set: { newValue in
                guard newValue != notificationsEnabled else { return }
                notificationsEnabled = newValue
                userDidToggleNotifications(newValue)
            }
        )
    }

    private func userDidToggleNotifications(_ enabled: Bool) {
        if enabled {
            NotificationService.requestPermission()
            NotificationService.scheduleDailyReminder(
                hour: reminderHour, minute: reminderMinute,
                childNames: reminderChildNames
            )
        } else {
            NotificationService.cancelAllNotifications()
        }
    }

    private var notificationSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: notificationsToggleBinding) {
                    DoodleSettingsRow(
                        icon: "bell.fill",
                        iconFill: theme.yellow.opacity(0.7),
                        title: String(localized: "每日任務提醒")
                    ) {
                        EmptyView()
                    }
                }
                .tint(theme.primary)

                if notificationsEnabled {
                    DoodleDashedLine()
                    HStack {
                        Text("提醒時間")
                            .parentFont(.doodleHandwrite(15))
                            .parentInk()
                        Spacer()
                        Picker("小時", selection: $reminderHour) {
                            ForEach(6..<22, id: \.self) { h in
                                Text(String(format: "%02d", h)).tag(h)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(theme.inkSoft)
                        Text(":")
                            .parentFont(.doodleHandwrite(15))
                            .parentInkSoft()
                        Picker("分鐘", selection: $reminderMinute) {
                            ForEach([0, 15, 30, 45], id: \.self) { m in
                                Text(String(format: "%02d", m)).tag(m)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(theme.inkSoft)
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
            .settingsCardRow(background: theme.paper)
        } header: {
            DoodleSectionHeader(text: String(localized: "通知設定"))
        }
    }

    // MARK: - Sync Section

    private var syncSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: $iCloudSyncEnabled) {
                    DoodleSettingsRow(
                        icon: "icloud.fill",
                        iconFill: theme.blue.opacity(0.55),
                        title: String(localized: "啟用 iCloud 同步")
                    ) {
                        EmptyView()
                    }
                }
                .tint(theme.primary)
                .onChange(of: iCloudSyncEnabled) { _, _ in
                    showICloudRestartAlert = true
                    // 1.16：主開關是旅行共享的前提——關掉時引擎那輪會在守門處撥到
                    // disabled（不碰雲端）；打開則照常跑一輪。
                    Task { await TravelShareEngine.shared.syncNow(reason: .settingsChanged) }
                }

                DoodleDashedLine()

                HStack {
                    Text("iCloud 帳號狀態")
                        .parentFont(.doodleHandwrite(15))
                        .parentInk()
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(iCloudAvailable ? theme.green : theme.orange)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 1.5))
                        Text(iCloudAvailable ? String(localized: "已登入") : String(localized: "未登入"))
                            .parentFont(.doodleBody(14))
                            .parentInkSoft()
                    }
                }
            }
            .settingsCardRow(background: theme.paper)
            .id("settingsSync")

            travelShareCard
            travelShareStatusRow
                .id("settingsTravelShare")

            Button {
                runSyncCheck()
            } label: {
                DoodleSettingsRow(
                    icon: "arrow.triangle.2.circlepath.icloud",
                    iconFill: theme.blue.opacity(0.55),
                    title: isCheckingSync ? String(localized: "檢查中…") : String(localized: "立即同步並檢查狀態")
                ) {
                    if isCheckingSync {
                        ProgressView().controlSize(.small).tint(theme.inkSoft)
                    } else {
                        rowChevron
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isCheckingSync || !iCloudSyncEnabled)
            .settingsCardRow(background: theme.paper)

            syncDiagnosticsCard
        } header: {
            DoodleSectionHeader(text: String(localized: "iCloud 同步"))
        } footer: {
            DoodleSectionFooter(text: iCloudSyncEnabled
                 ? String(localized: "資料會自動透過 iCloud 在你的所有裝置間同步。停用後需重啟 App 才能生效。")
                 : String(localized: "iCloud 同步已停用，資料僅儲存於本機。重新啟用後需重啟 App 才能生效。"))
        }
    }

    /// Sync diagnostics card: last-check time, zone diagnostics and the
    /// local-store status share one cream card. The store block (S2.2.1)
    /// stays visible without tapping 立即同步 — the Dashboard fallback
    /// banner deep-links here expecting the reason to already be on screen.
    @ViewBuilder
    private var syncDiagnosticsCard: some View {
        let storeStatus = UserDefaults.standard.string(forKey: KidHabitTrackerApp.cloudKitStatusKey)
        // 1.16 PR1：CloudKit 初始化錯誤與本機（Travel.store）初始化錯誤分兩個 key
        // （工廠保證同時只有一個有值），同一行「錯誤詳情」顯示；哪一種看狀態列。
        let initError = UserDefaults.standard.string(forKey: KidHabitTrackerApp.cloudKitInitErrorKey)
            ?? UserDefaults.standard.string(forKey: KidHabitTrackerApp.localStoreInitErrorKey)
        if lastSyncCheck != nil || syncDiagnostics != nil || storeStatus != nil || initError != nil
            || legacyCleanupError != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let lastSyncCheck {
                    HStack {
                        Text("上次檢查")
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                        Spacer()
                        Text(lastSyncCheck.formatted(date: .abbreviated, time: .shortened))
                            .parentFont(.doodleBody(12))
                            .parentInkSoft()
                    }
                }

                if let diag = syncDiagnostics {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: diag.zoneExists ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(diag.zoneExists ? Color.appSuccess : Color.appSecondary)
                            Text(diag.summary)
                                .parentFont(.doodleHandwrite(15))
                                .parentInk()
                        }
                        if let hint = diag.hint {
                            Text(hint)
                                .parentFont(.doodleBody(12))
                                .parentInkSoft()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                // Local-store diagnostics (S2.2.1): shown unconditionally.
                if let storeStatus {
                    Text("本機儲存：\(storeStatus)")
                        .parentFont(.doodleBody(11))
                        .parentInkSoft(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let initError {
                    Text("錯誤詳情：\(initError)")
                        .parentFont(.doodleBody(11))
                        .foregroundStyle(Color.appDanger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                legacyTravelCleanupBlock
                travelShareDiagnosticsBlock
            }
            .settingsCardRow(background: theme.cream)
        }
    }

    /// 1.16 搬遷 PR：主 store 的 1.15 舊旅行列刪不掉時才出現。連續失敗
    /// `LegacyTravelMigration.maxCleanupAttempts` 次後自動重試會停掉，只剩這顆按鈕。
    @ViewBuilder
    private var legacyTravelCleanupBlock: some View {
        if let legacyCleanupError {
            VStack(alignment: .leading, spacing: 4) {
                DoodleDashedLine()
                    .padding(.vertical, 2)
                Text("舊版旅行資料清理未完成：\(legacyCleanupError)")
                    .parentFont(.doodleBody(11))
                    .foregroundStyle(Color.appDanger)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    retryLegacyTravelCleanup()
                } label: {
                    Text(isRetryingLegacyCleanup ? "清理中…" : "重試清理")
                        .parentFont(.doodleBody(12))
                        .foregroundStyle(theme.blue)
                }
                .buttonStyle(.plain)
                .disabled(isRetryingLegacyCleanup)
            }
        }
    }

    private func retryLegacyTravelCleanup() {
        guard !isRetryingLegacyCleanup else { return }
        isRetryingLegacyCleanup = true
        let container = modelContext.container
        Task {
            _ = await LegacyTravelMigration.retryCleanup(container: container)
            await MainActor.run {
                legacyCleanupError = UserDefaults.standard.string(forKey: LegacyTravelMigration.cleanupErrorKey)
                isRetryingLegacyCleanup = false
            }
        }
    }

    /// 1.16 旅行共享診斷（角色／共享區域／參與者數／最後一輪）：只讀
    /// TravelShareStatus.shared，不碰引擎內部。
    private var travelShareDiagnosticsBlock: some View {
        let status = TravelShareStatus.shared
        let featureOn = iCloudSyncEnabled && travelShareEnabled
        return VStack(alignment: .leading, spacing: 3) {
            DoodleDashedLine()
                .padding(.vertical, 2)
            Text("旅行共享")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
            Text("角色：\(featureOn ? TravelShareUIText.roleText(status.role) : TravelShareUIText.diagnosticsPhaseText(.disabled))")
                .parentFont(.doodleBody(11))
                .parentInkSoft(0.8)
            Text("共享區域：\(TravelShareUIText.zoneText(role: status.role, familyCode: familyCode))")
                .parentFont(.doodleBody(11))
                .parentInkSoft(0.8)
                .fixedSize(horizontal: false, vertical: true)
            Text("參與者：\(status.participantCount) 位")
                .parentFont(.doodleBody(11))
                .parentInkSoft(0.8)
            Text("最後一輪：\(status.lastSyncAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: "尚未同步"))・\(TravelShareUIText.diagnosticsPhaseText(featureOn ? status.phase : .disabled))")
                .parentFont(.doodleBody(11))
                .parentInkSoft(0.8)
                .fixedSize(horizontal: false, vertical: true)
            if status.pendingUploadCount + status.pendingDownloadCount > 0 {
                Text("待上傳 \(status.pendingUploadCount)・待下載 \(status.pendingDownloadCount)")
                    .parentFont(.doodleBody(11))
                    .parentInkSoft(0.8)
            }
        }
    }

    // MARK: - 旅行回憶家庭共享（1.16 PR2-U）

    /// 子開關卡：「旅行回憶家庭共享」（只在 iCloud 同步開啟時可用）＋
    /// 「使用行動網路下載照片」（預設只 Wi-Fi）。
    private var travelShareCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $travelShareEnabled) {
                DoodleSettingsRow(
                    icon: "airplane.departure",
                    iconFill: theme.green.opacity(0.6),
                    title: String(localized: "旅行回憶家庭共享"),
                    subtitle: String(localized: "照片存在建立共享那位家長的 iCloud")
                ) {
                    EmptyView()
                }
            }
            .tint(theme.primary)
            .disabled(!iCloudSyncEnabled)
            .onChange(of: travelShareEnabled) { _, enabled in
                handleTravelShareToggle(enabled)
            }

            DoodleDashedLine()

            Toggle(isOn: $travelShareAllowsCellular) {
                DoodleSettingsRow(
                    icon: "antenna.radiowaves.left.and.right",
                    iconFill: theme.orange.opacity(0.55),
                    title: String(localized: "使用行動網路下載照片"),
                    subtitle: String(localized: "關閉時只在 Wi-Fi 下載另一位家長的照片")
                ) {
                    EmptyView()
                }
            }
            .tint(theme.primary)
            .disabled(!iCloudSyncEnabled || !travelShareEnabled)
            .onChange(of: travelShareAllowsCellular) { _, _ in
                Task { await TravelShareEngine.shared.syncNow(reason: .settingsChanged) }
            }

            DoodleDashedLine()

            // 開關語意：關掉只停這台裝置的同步，不撤回共享、不刪對方看得到的照片。
            Text("關閉只會停止這台裝置的同步：已下載的照片留在這台裝置，共享區域和另一位家長的照片不受影響；要清掉雲端照片請用下方「刪除所有資料」。")
                .parentFont(.doodleBody(12))
                .parentInkSoft(0.8)
                .fixedSize(horizontal: false, vertical: true)
        }
        .opacity(iCloudSyncEnabled ? 1 : 0.55)
        .settingsCardRow(background: theme.paper)
    }

    /// 「共享狀態」列：角色・參與者 N 位・最後同步時間 → 詳情頁。
    /// 說明卡還沒確認（決策 (a)：引擎不會跑）：副標寫「等待你確認共享說明」，點下去
    /// 先彈說明卡（算完 N／X MB）而不是 push 詳情頁。
    private var travelShareStatusRow: some View {
        let status = TravelShareStatus.shared
        let featureOn = iCloudSyncEnabled && travelShareEnabled
        let needsIntro = featureOn && !travelShareIntroShown
        let subtitle: String
        if !featureOn {
            subtitle = String(localized: "同步已停用")
        } else if needsIntro {
            subtitle = TravelShareUIText.waitingForIntroText
        } else {
            subtitle = [TravelShareUIText.roleText(status.role),
                        TravelShareUIText.participantCountText(status.participantCount),
                        TravelShareUIText.lastSyncText(status.lastSyncAt)]
                .joined(separator: String(localized: "・"))   // en 是 " · "
        }
        return Button {
            if needsIntro {
                presentTravelShareIntro()
            } else {
                showTravelShareDetail = true
            }
        } label: {
            DoodleSettingsRow(
                icon: "person.2.fill",
                iconFill: theme.blue.opacity(0.55),
                title: String(localized: "共享狀態"),
                subtitle: subtitle
            ) {
                HStack(spacing: 6) {
                    if case .syncing = status.phase, featureOn {
                        ProgressView().controlSize(.small).tint(theme.inkSoft)
                            .accessibilityLabel(Text("同步中"))
                    } else if case .error = status.phase, featureOn {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.appDanger)
                            .accessibilityLabel(Text("同步發生問題"))
                    } else if status.phase == .waitingForOwner, featureOn {
                        Image(systemName: "hourglass")
                            .parentInkSoft(0.7)
                            .accessibilityLabel(Text("等待建立者"))
                    }
                    rowChevron
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsCardRow(background: theme.paper)
        .id("settingsTravelShare")
    }

    /// 開關切換：打開且還沒看過說明卡 → 先算本機照片張數／大小再彈一次性說明卡
    /// （「開始共享」才真的觸發引擎；「先不要」關回去）；已看過 → 直接通知引擎
    /// （setEnabled(true) 內部已跑一輪，不再多叫 syncNow）。
    private func handleTravelShareToggle(_ enabled: Bool) {
        if enabled, !TravelShareIntro.hasShown {
            presentTravelShareIntro()
            return
        }
        Task { await TravelShareEngine.shared.setEnabled(enabled) }
    }

    /// 背景算本機照片張數／大小 → 彈一次性說明卡。
    private func presentTravelShareIntro() {
        let container = modelContext.container
        Task {
            let stats = await TravelShareIntro.localPhotoStats(container: container)
            activeSheet = .travelShareIntro(
                photoCount: stats.count,
                megabytes: TravelShareUIText.megabytes(fromBytes: stats.bytes)
            )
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
        Section {
            Button {
                exportFamilyData()
            } label: {
                DoodleSettingsRow(
                    icon: "square.and.arrow.up",
                    iconFill: theme.green.opacity(0.6),
                    title: String(localized: "匯出家庭資料")
                ) {
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            Button {
                showImporter = true
            } label: {
                DoodleSettingsRow(
                    icon: "square.and.arrow.down",
                    iconFill: theme.green.opacity(0.6),
                    title: String(localized: "匯入家庭資料")
                ) {
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            if let importError {
                Text(importError)
                    .parentFont(.doodleBody(13))
                    .parentInk()
                    .fixedSize(horizontal: false, vertical: true)
                    .settingsCardRow(background: theme.red)
            }

            // 1.11 匯出批：小孩日記備份（zip＝離線 HTML 相簿＋原聲＋照片）。
            Button {
                showDiaryExport = true
            } label: {
                DoodleSettingsRow(
                    icon: "book.closed.fill",
                    iconFill: theme.blue.opacity(0.6),
                    title: String(localized: "日記備份")
                ) {
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            Button {
                restoreDefaultItems()
            } label: {
                DoodleSettingsRow(
                    icon: "arrow.counterclockwise.circle",
                    iconFill: theme.orange.opacity(0.55),
                    title: String(localized: "恢復預設任務範本與獎勵")
                ) {
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            // S2.2.3: retired (isActive == false) templates/rewards live on
            // for history — this page lets parents un-archive them singly.
            Button {
                showArchivedItems = true
            } label: {
                DoodleSettingsRow(
                    icon: "archivebox",
                    iconFill: theme.orange.opacity(0.55),
                    title: String(localized: "已封存的任務與獎勵")
                ) {
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)
        } header: {
            DoodleSectionHeader(text: String(localized: "資料管理"))
        } footer: {
            DoodleSectionFooter(text: String(localized: "匯出：將完整家庭資料存為 JSON 檔，可透過 AirDrop 或訊息傳給另一位家長。\n匯入：將另一位家長的匯出檔與現有資料合併，較新的變更會被保留，不會整批覆蓋。\n恢復預設：把誤刪的內建任務範本與獎勵補回來，已有的項目不會重複。"))
        }
    }

    // MARK: - About / Legal Section

    private var aboutSection: some View {
        Section {
            Link(destination: Self.privacyPolicyURL) {
                DoodleSettingsRow(
                    icon: "hand.raised.fill",
                    iconFill: theme.purple.opacity(0.55),
                    title: String(localized: "隱私權政策")
                ) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.caption.weight(.bold))
                        .parentInkSoft(0.7)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            Button {
                activeSheet = .termsOfUse
            } label: {
                DoodleSettingsRow(
                    icon: "doc.text.fill",
                    iconFill: theme.purple.opacity(0.55),
                    title: String(localized: "使用條款")
                ) {
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            Button {
                activeSheet = .fontsLicense
            } label: {
                DoodleSettingsRow(
                    icon: "textformat",
                    iconFill: theme.purple.opacity(0.55),
                    title: String(localized: "字型授權")
                ) {
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: theme.paper)

            DoodleSettingsRow(
                icon: "app.badge",
                title: String(localized: "版本")
            ) {
                Text(appVersion)
                    .parentFont(.doodleBody(14))
                    .parentInkSoft()
            }
            .settingsCardRow(background: theme.paper)

            // 危險動作維持 appDanger 紅（pastel red card, ink text）。
            Button {
                activeSheet = .verifyDeletePIN
            } label: {
                DoodleSettingsRow(
                    icon: "trash.fill",
                    iconFill: parentStyle == .classic ? Color.appDanger.opacity(0.35) : .white.opacity(0.75),
                    title: String(localized: "刪除所有家庭資料"),
                    isDestructive: true
                ) {
                    rowChevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsCardRow(background: Color.appDanger)
            .id("settingsBottom")
        } header: {
            DoodleSectionHeader(text: String(localized: "關於與隱私"))
        }
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    // MARK: - Actions

    /// 1.13 (#6)：家長端編輯小孩／家長／等級、新增小孩後立即推送——頁尾承諾
    /// 「任何資料變更都會自動推送」，以前這四條路徑只靠下次進設定頁、其他
    /// mutation 或回前景（60 秒節流）才順便帶上。sync() 本身會合併 in-flight
    /// 的請求並補跑一次，多叫不會重複上傳。
    private func syncAfterEdit() {
        guard let fam = family else { return }
        syncService.sync(family: fam, profiles: allProfiles, context: modelContext)
    }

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

            // 1.16 旅行共享：owner 刪整個共享 zone（zoneNotFound 視為成功；
            // participant 內部只清 state）。失敗比照私有 zone——阻止本機刪除
            // 並提示，不然照片會留在另一位家長看得到的共享區域裡。
            // familyCode 已在 deleteAllData 清掉，所以把保留的 pendingCloudDeleteCode
            // 傳進去（引擎用它載 state；失敗時 state 檔保留給「重試」）。
            do {
                try await TravelShareEngine.shared.wipeSharedZoneIfOwner(familyCode: pendingCloudDeleteCode)
                travelShareDeleteError = nil
            } catch let error as TravelShareError {
                travelShareDeleteError = error.localizedTitle
                cloudOK = false
            } catch {
                travelShareDeleteError = error.localizedDescription
                cloudOK = false
            }

            isDeletingAll = false
            if cloudOK {
                deleteLocalData()
            } else {
                // 1.12.2：雲端刪除失敗且本機資料還在，必須把剛清掉的家庭代碼
                // 還原——否則 handleOnAppear 會生成新代碼，家庭悄悄分裂，
                // 原雲端紀錄也永遠 tombstone 不到。
                familyCode = pendingCloudDeleteCode
                if !pendingCloudDeleteCode.isEmpty {
                    UserDefaults.standard.set(pendingCloudDeleteCode, forKey: "familyCode")
                }
                showCloudDeleteFailedAlert = true
            }
        }
    }

    /// Local phase of delete-all. Runs after the cloud phase succeeded, or
    /// when the user chooses 仍要刪除本機 despite a cloud failure.
    private func deleteLocalData() {
        // 「仍要刪除本機」路徑可能是在代碼已還原後進來的——這裡再清一次。
        familyCode = ""
        UserDefaults.standard.removeObject(forKey: "familyCode")
        for family in families { modelContext.delete(family) }
        for profile in allProfiles { modelContext.delete(profile) }
        do {
            // 1.16 PR1：旅行住獨立的 Travel store，刪家庭不會 cascade 到旅行——
            // 明確整批刪除（旅行→地點→照片），盡量與家庭刪除同一次 save（跨
            // store 不保證原子，見 TravelStore.deleteAllTravelData；1.15 升級裝置
            // 在主 store 殘留的舊旅行列已由首次啟動的 LegacyTravelMigration 清掉）。
            try TravelStore.deleteAllTravelData(in: modelContext)
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
            return
        }

        NotificationService.cancelAllNotifications()
        // Also clear PIN-lockout state so a fresh install on the same
        // device isn't stuck behind the previous install's attempts.
        // （1.13：key 統一由 PINLockoutPolicy 管理，含 1.12.2 新增的
        // pinLastAttemptEpoch。）
        PINLockoutPolicy.clearPersistedState()
        pendingCloudDeleteCode = ""
        // 1.15：Caches 裡的日記／旅行照片縮圖與去過地點的地圖快照一併清掉（隱私）。
        TravelLocalCaches.removeAll()
        // 1.16 旅行共享：本機 engine state 作廢、說明卡重置（下一個家庭再看一次）。
        travelShareDeleteError = nil
        TravelShareIntro.hasShown = false
        Task { await TravelShareEngine.shared.resetState() }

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
            importError = String(localized: "無法存取檔案，請重試。")
            return
        }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            let data = try Data(contentsOf: url)
            // 1.13 (#7)：與雲端同步／加入代碼相同的版本閘門。較新版本的匯出檔
            // 用 synthesized Codable 解會「成功」但靜默丟掉我們不認識的欄位，
            // 再以 v4 格式合併回去——所以先探版本，太新就請使用者更新 App。
            if SnapshotVersionProbe.isFromNewerApp(data) {
                importError = String(localized: "這個匯出檔由較新版本的點點任務建立，請先更新 App 再匯入。")
                return
            }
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
            importError = String(localized: "無法解析匯入檔案，請確認格式正確。")
        }
    }

    private func applyImport(_ snapshot: FamilySnapshotData) {
        guard let currentFamily = families.first else { return }
        do {
            // Both paths (join by code, file import) go through the same
            // merge engine — nothing is wholesale-deleted, newer edits win,
            // and no logout is needed: @Query views refresh in place.
            // 1.16 決策 (b)：檔案匯入（不是加入代碼）在 merge 前把四個 travelShare
            // 欄位剝成 nil——匯出檔不視為家庭代碼等級的信任，不能讓本機引擎去
            // accept 別家的 CKShare 或被較高的 generation 搶走 owner。
            let incoming = pendingJoinCode == nil ? snapshot.strippingTravelShare() : snapshot
            try SnapshotMergeService.mergeRemote(incoming, into: currentFamily, context: modelContext)
            if let code = pendingJoinCode {
                // Join path: only now — after the user confirmed and the
                // merge applied successfully — commit to the new family code.
                familyCode = code
                pendingJoinCode = nil
                // 1.16 旅行共享：換家庭代碼 → 本機 engine state 作廢，本機旅行之後
                // 以新增方式推進新家庭的 zone；說明卡（N 張／約 X MB）再看一次。
                TravelShareIntro.hasShown = false
                Task { await TravelShareEngine.shared.resetState() }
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
            joinErrorAlert = String(localized: "家庭代碼長度不正確（應為 6–12 碼），請再確認。")
            return
        }
        // 1.12.1：與 Onboarding 同一個守門——未登入 iCloud 碰 CloudKit
        // 會在 CKContainer init 直接閃退。
        guard CloudKitSyncService.isICloudSignedIn else {
            joinErrorAlert = String(localized: "這台裝置還沒登入 iCloud。請先到「設定」App 登入 iCloud，再回來加入家庭")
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
                joinErrorAlert = String(localized: "對方的資料由較新版本的點點任務建立，請先更新 App 再加入。")
            } catch {
                joinErrorAlert = String(localized: "找不到代碼「\(code)」的家庭資料，請確認代碼正確。")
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
            restoreResultMessage = String(localized: "內建項目都在，沒有需要恢復的項目。")
        } else {
            restoreResultMessage = String(localized: "已恢復 \(result.templates) 項範本、\(result.rewards) 項獎勵。")
        }
    }

    private func checkNotificationStatus() {
        Task {
            let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
            let pendingHasReminder = requests.contains { $0.identifier == NotificationService.dailyReminderId }
            // 1.13 (#10)：以使用者的偏好（dailyReminderEnabled）為主。抑制後的
            // 「明天單次」被消耗、或還沒拿到通知授權時，pending 會暫時是空的——
            // 那不代表使用者關掉了提醒；restore 路徑會在下次回前景補排。
            let preferenceEnabled = UserDefaults.standard.bool(forKey: NotificationService.reminderEnabledKey)
            await MainActor.run {
                // 程式性回寫：直接改 @State，不經 notificationsToggleBinding，
                // 所以不會重排／取消任何通知。
                notificationsEnabled = preferenceEnabled || pendingHasReminder
            }
        }
    }
}

// MARK: - Settings card-row treatment

extension View {
    /// Standard Settings row: inner paddings + doodle card + list-row
    /// treatment, so every section row floats consistently on the paper.
    /// Classic (1.8 家長介面風格): a plain insetGrouped system row.
    fileprivate func settingsCardRow(background: Color, cornerRadius: CGFloat = 16) -> some View {
        modifier(SettingsCardRowModifier(background: background, cornerRadius: cornerRadius))
    }
}

private struct SettingsCardRowModifier: ViewModifier {
    var background: Color
    var cornerRadius: CGFloat

    @Environment(\.parentUIStyle) private var parentStyle

    func body(content: Content) -> some View {
        if parentStyle == .classic {
            content
        } else {
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .doodleCardStyle(background: background, cornerRadius: cornerRadius)
                .doodleListRow(vertical: 3)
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
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.dismiss) private var dismiss
    /// 1.13 (#9)：新 PIN 要明確 save()，不再只靠 autosave。
    @Environment(\.modelContext) private var modelContext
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
            VStack(spacing: 28) {
                Spacer()

                DoodleIconBadge(
                    systemName: step == 0 ? "lock.fill" : "lock.open.fill",
                    tint: theme.ink,
                    fill: theme.primary.opacity(0.5),
                    size: 74
                )

                Text(stepTitle)
                    .parentFont(.doodleTitle(24))
                    .parentInk()

                if isForcedSetup {
                    Text("你剛加入一個家庭。為保護家庭資料，請先設定這台裝置自己的家長 PIN。")
                        .parentFont(.doodleBody(14))
                        .parentInkSoft()
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                // PIN dots
                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < currentInput.count
                                  ? theme.primary
                                  : (parentStyle == .classic ? ParentClassicColors.fieldFill : theme.paper))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 2))
                    }
                }

                if showError {
                    Text(errorMessage)
                        .parentFont(.doodleHandwrite(15))
                        .foregroundStyle(Color.appDanger)
                }

                // Number pad
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
                    ForEach(1...9, id: \.self) { number in
                        DoodlePINPadKey(label: "\(number)") { appendDigit("\(number)") }
                    }
                    DoodlePINPadKey(label: "") { }.hidden()
                    DoodlePINPadKey(label: "0") { appendDigit("0") }
                    DoodlePINPadKey(label: "⌫") { deleteDigit() }
                }
                .padding(.horizontal, 40)

                Spacer()
            }
            .padding()
            .background { DoodlePaperBackground() }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                if !isForcedSetup {
                    ToolbarItem(placement: .cancellationAction) {
                        DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(isForcedSetup)
    }

    private var stepTitle: String {
        switch step {
        case 0: return String(localized: "輸入目前 PIN")
        case 1: return isForcedSetup ? String(localized: "設定家長 PIN") : String(localized: "輸入新 PIN")
        case 2: return String(localized: "再次確認新 PIN")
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
                    errorMessage = String(localized: "目前 PIN 碼錯誤")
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
                    if confirmPIN == "0000" {
                        // Forced setup exists to get OFF the default PIN —
                        // re-entering it would defeat the whole point.
                        // 1.13 (#9)：一般流程也不准設回 0000——設回預設值等於讓
                        // 下一次 join 再被強制改一次，也讓「預設 PIN」提示重新出現。
                        showError = true
                        errorMessage = String(localized: "請設定 0000 以外的 PIN")
                        newPIN = ""
                        confirmPIN = ""
                        step = 1
                    } else {
                        // 1.13 (#9)：明確儲存。失敗就留在畫面上重來、不呼叫
                        // onCompleted（強制流程靠它清 needsPINSetupAfterJoin）——
                        // 不能讓「以為設好了」的 PIN 只活在記憶體裡。失敗時把
                        // 雜湊與鹽還原，否則使用者看到「儲存失敗」後取消離開，
                        // 留在 context 裡的新 PIN 仍會被下一次 autosave 偷偷寫入。
                        let previousHash = family.parentPIN
                        let previousSalt = family.parentPINSalt
                        family.setPIN(newPIN)
                        do {
                            try modelContext.save()
                            onCompleted?()
                            dismiss()
                        } catch {
                            family.parentPIN = previousHash
                            family.parentPINSalt = previousSalt
                            showError = true
                            errorMessage = String(localized: "PIN 儲存失敗，請再試一次")
                            newPIN = ""
                            confirmPIN = ""
                            step = 1
                        }
                    }
                } else {
                    showError = true
                    errorMessage = String(localized: "兩次輸入不一致")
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
    /// 1.13 (#6)：儲存成功後由設定頁立即推送同步。
    var onSaved: (() -> Void)? = nil
    /// Subscribes this view to palette switches so the Color.app* snapshot
    /// aliases below re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var name: String = ""
    @State private var requiredStars: Int = 0
    @State private var iconName: String = "leaf"
    @State private var saveError: String?

    /// 其他階的門檻（不含自己）——驗證「嚴格遞增」用（1.13 #1）。
    private var siblingLadder: [(order: Int, requiredStars: Int)] {
        LevelDefinition.ladder(excluding: level, in: level.family?.levelDefinitions ?? [])
    }

    private var thresholdBounds: LevelDefinition.ThresholdBounds {
        LevelDefinition.thresholdBounds(forOrder: level.order, ladder: siblingLadder)
    }

    /// nil = 目前輸入的門檻合法。
    private var thresholdError: LevelDefinition.ThresholdError? {
        LevelDefinition.thresholdError(for: requiredStars, order: level.order, ladder: siblingLadder)
    }

    private func thresholdErrorMessage(_ error: LevelDefinition.ThresholdError) -> String {
        switch error {
        case .baseMustBeZero:
            return String(localized: "最低等級固定從 0 星開始，無法修改。")
        case .notAbovePrevious(let previous):
            return String(localized: "門檻必須大於上一級的 \(previous) 星")
        case .notBelowNext(let next):
            return String(localized: "門檻必須小於下一級的 \(next) 星")
        case .neighboursInverted(let previous, let next):
            return String(localized: "上一級（\(previous) 星）已不低於下一級（\(next) 星），請先修正相鄰等級。")
        }
    }

    private var thresholdHint: String {
        let bounds = thresholdBounds
        if let maximum = bounds.maximum {
            return String(localized: "可設定範圍：\(bounds.minimum)～\(maximum) 星")
        }
        return String(localized: "至少 \(bounds.minimum) 星")
    }

    /// Icon choices appropriate for a growth ladder.
    private let iconOptions = [
        "leaf", "leaf.fill", "tree", "tree.fill", "tree.circle.fill",
        "star.circle.fill", "sparkles", "flame.fill",
        "crown.fill", "trophy.fill"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DoodleFormCard(title: String(localized: "等級名稱")) {
                        TextField("例如：小種子", text: $name)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                    }
                    .doodleListRow()
                }

                Section {
                    DoodleFormCard(title: String(localized: "升級所需累積星數"), background: theme.paper) {
                        HStack(spacing: 10) {
                            TextField("星數", value: $requiredStars, format: .number)
                                .keyboardType(.numberPad)
                                .parentFont(.doodleDisplay(18))
                                .parentInk()
                                .doodleFieldBox(fill: theme.cream)
                                // 1.13 (#1)：order 0 存檔時本來就鎖 0，欄位不該還能打字。
                                .disabled(level.order == 0)
                            Text("星")
                                .parentFont(.doodleBody(14))
                                .parentInkSoft()
                        }
                        if level.order == 0 {
                            Text("最低等級固定從 0 星開始，無法修改。")
                                .parentFont(.doodleBody(13))
                                .parentInkSoft()
                        } else {
                            Stepper(value: $requiredStars, in: 1...9999, step: 1) {
                                Text("微調 (±1)")
                                    .parentFont(.doodleHandwrite(15))
                                    .parentInk()
                            }
                            // 1.13 (#1)：門檻必須依等級嚴格遞增——不合法就當場說明
                            // 並擋下儲存（以前只做 max(1, n)，可以存成 0/50/40/…）。
                            if let thresholdError {
                                Text(thresholdErrorMessage(thresholdError))
                                    .parentFont(.doodleBody(13))
                                    .foregroundStyle(Color.appDanger)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text(thresholdHint)
                                    .parentFont(.doodleBody(13))
                                    .parentInkSoft()
                            }
                        }
                    }
                    .doodleListRow()
                }

                Section {
                    DoodleFormCard(title: String(localized: "圖示"), background: theme.paper) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 12) {
                            ForEach(iconOptions, id: \.self) { option in
                                Button {
                                    iconName = option
                                } label: {
                                    DoodleIconPickerCell(systemName: option, isSelected: iconName == option, size: 44)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .doodleListRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("編輯等級")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("編輯等級")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || thresholdError != nil)
                }
            }
            .parentTint()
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
        // 1.13 (#1)：不合法的門檻不儲存（按鈕已 disabled，這裡是第二道防線）。
        guard !trimmed.isEmpty, thresholdError == nil else { return }
        level.name = trimmed
        // Order-0 tier is pinned at 0 so existing kids don't suddenly fall
        // off the bottom of the ladder.
        level.requiredStars = level.order == 0 ? 0 : max(1, requiredStars)
        level.iconName = iconName
        level.updatedAt = Date()
        do {
            try modelContext.save()
            onSaved?()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - Edit Parent View

struct EditParentView: View {
    let parent: UserProfile
    /// 1.13 (#6)：儲存成功後由設定頁立即推送同步。
    var onSaved: (() -> Void)? = nil
    /// Subscribes this view to palette switches so the doodle colors below
    /// re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// 1.13 (#6)：改完明確 save() 再同步，不再只靠 autosave。
    @Environment(\.modelContext) private var modelContext
    @State private var name: String = ""
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DoodleFormCard(title: String(localized: "家長名稱")) {
                        TextField("名字", text: $name)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                    }
                    .doodleListRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("編輯家長")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("編輯家長")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { name = parent.name }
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
        parent.name = trimmed
        parent.updatedAt = Date()
        do {
            try modelContext.save()
            onSaved?()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - Edit Child View

struct EditChildView: View {
    let child: UserProfile
    /// 1.13 (#6)：儲存成功後由設定頁立即推送同步。
    var onSaved: (() -> Void)? = nil
    /// Subscribes this view to palette switches so the doodle colors below
    /// re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// 1.13 (#6)：改完明確 save() 再同步，不再只靠 autosave。
    @Environment(\.modelContext) private var modelContext
    @State private var name: String = ""
    @State private var selectedAvatar: String = ""
    @State private var hasBirthDate: Bool = false
    @State private var birthDate: Date = Date()
    @State private var gender: Gender?
    @State private var saveError: String?

    private let avatarOptions = ChildAvatarCatalog.options

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DoodleFormCard(title: String(localized: "名字")) {
                        TextField("小孩名字", text: $name)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                    }
                    .doodleListRow()
                }
                Section {
                    DoodleFormCard(title: String(localized: "頭像"), background: theme.paper) {
                        AvatarPickerGrid(
                            options: avatarOptions,
                            selection: $selectedAvatar
                        )
                    }
                    .doodleListRow()
                }
                ChildBirthdayFormSection(hasBirthDate: $hasBirthDate, birthDate: $birthDate)
                GenderPickerSection(gender: $gender)
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("編輯小孩")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("編輯小孩")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "儲存"), fill: theme.gold) { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .parentTint()
            .onAppear {
                name = child.name
                selectedAvatar = child.avatarName
                hasBirthDate = child.birthDate != nil
                birthDate = child.birthDate ?? Calendar.current.date(byAdding: .year, value: -5, to: Date()) ?? Date()
                gender = child.genderEnum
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
        child.name = trimmed
        child.avatarName = selectedAvatar
        child.birthDate = hasBirthDate ? birthDate : nil
        child.genderEnum = gender
        child.updatedAt = Date()
        do {
            try modelContext.save()
            onSaved?()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// Shared 生日 form section — doodle card with the birth-date toggle and
/// picker, used by both AddChildView and EditChildView.
struct ChildBirthdayFormSection: View {
    @Binding var hasBirthDate: Bool
    @Binding var birthDate: Date

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            DoodleFormCard(title: String(localized: "生日")) {
                Toggle(isOn: $hasBirthDate) {
                    Text("設定出生年月日")
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                }
                .tint(theme.primary)
                if hasBirthDate {
                    DatePicker(
                        "出生日期",
                        selection: $birthDate,
                        in: ...Date(),
                        displayedComponents: .date
                    )
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                    .tint(theme.primary)
                }
            }
            .doodleListRow()
        }
    }
}

/// Shared 性別 form section (S3.1.2). Kept as its own small view so the
/// SettingsView forms stay type-checker friendly. Percentiles in the growth
/// feature need it; 未設定 keeps working with charts hidden.
struct GenderPickerSection: View {
    @Binding var gender: Gender?

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Section {
            DoodleFormCard(title: String(localized: "性別"), background: theme.paper) {
                DoodleSegmentedPicker(
                    options: [
                        (Gender?.none, String(localized: "未設定")),
                        (Gender?.some(.female), Gender.female.displayName),
                        (Gender?.some(.male), Gender.male.displayName)
                    ],
                    selection: $gender
                )
                Text("用於成長紀錄的 WHO 生長百分位比對。")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
            }
            .doodleListRow()
        }
    }
}

// MARK: - Add Child View

struct AddChildView: View {
    let family: Family
    /// 1.13 (#6)：新增成功後由設定頁立即推送同步。
    var onSaved: (() -> Void)? = nil
    /// Subscribes this view to palette switches so the doodle colors below
    /// re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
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
                Section {
                    DoodleFormCard(title: String(localized: "名字")) {
                        TextField("小孩名字", text: $name)
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                            .doodleFieldBox(fill: theme.paper)
                    }
                    .doodleListRow()
                }
                Section {
                    DoodleFormCard(title: String(localized: "頭像"), background: theme.paper) {
                        AvatarPickerGrid(
                            options: avatarOptions,
                            selection: $selectedAvatar
                        )
                    }
                    .doodleListRow()
                }
                ChildBirthdayFormSection(hasBirthDate: $hasBirthDate, birthDate: $birthDate)
                GenderPickerSection(gender: $gender)
            }
            .scrollContentBackground(.hidden)
            .background { DoodlePaperBackground() }
            .navigationTitle("新增小孩")
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Text("新增小孩")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "新增"), fill: theme.gold) {
                        addChild()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .parentTint()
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

        // Assign default tasks (stable keys, not titles — titles become
        // locale-dependent in 1.10; a renamed built-in still matches).
        for key in DataSeeder.defaultChildTaskKeys {
            if let template = (family.taskTemplates ?? []).first(where: { $0.builtinKey == key }) {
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
            onSaved?()
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

// MARK: - Terms of Use View

struct TermsOfUseView: View {
    /// Subscribes this view to palette switches so the doodle colors below
    /// re-resolve (see the reactivity note in ColorTheme.swift).
    @Environment(\.doodleTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("使用條款")
                            .parentFont(.doodleTitle(26))
                            .parentInk()
                        Text("最後更新日期：2026 年 4 月")
                            .parentFont(.doodleBody(13))
                            .parentInkSoft()
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        termsSection(
                            title: String(localized: "1. 接受條款"),
                            body: String(localized: "使用本 App 即表示你同意遵守以下條款。若不同意，請停止使用本 App。")
                        )

                        termsSection(
                            title: String(localized: "2. 使用範圍"),
                            body: String(localized: "本 App 為家庭內部使用的任務管理工具。請家長負責設定 PIN 碼並妥善保管，避免兒童在未經允許下變更設定或兌換獎勵。")
                        )

                        termsSection(
                            title: String(localized: "3. 資料責任"),
                            body: String(localized: "你需自行負責備份重要資料。我們不保證 iCloud 同步或資料持久儲存，建議定期在家長裝置上確認資料完整性。")
                        )

                        termsSection(
                            title: String(localized: "4. 免責聲明"),
                            body: String(localized: "本 App 依「現狀」提供，不提供任何明示或暗示的保證。在法律允許的最大範圍內，開發者不對任何直接或間接損失負責。")
                        )

                        termsSection(
                            title: String(localized: "5. 條款變更"),
                            body: String(localized: "我們可能會不定期更新本條款。變更後繼續使用 App 即表示你接受新條款。")
                        )
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .doodleCardStyle(background: theme.paper)
                    .padding(.trailing, DoodleTokens.shadowOffset.width)
                    .padding(.bottom, DoodleTokens.shadowOffset.height)
                }
                .padding(20)
            }
            .background { DoodlePaperBackground() }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("使用條款")
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
                ToolbarItem(placement: .confirmationAction) {
                    DoodleToolbarTextButton(text: String(localized: "完成"), fill: theme.gold) { dismiss() }
                }
            }
        }
    }

    private func termsSection(title: String, body text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .parentFont(.doodleHeadline(17))
                .parentInk()
            Text(text)
                .parentFont(.doodleBody(15))
                .parentInk(0.85)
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
    @Environment(\.parentUIStyle) private var parentStyle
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
            VStack(spacing: 22) {
                Spacer()

                DoodleIconBadge(
                    systemName: isPermanentlyLocked ? "lock.slash.fill" : "exclamationmark.shield.fill",
                    tint: theme.ink,
                    fill: theme.red.opacity(0.65),
                    size: 74
                )

                VStack(spacing: 8) {
                    Text("確認家長身份")
                        .parentFont(.doodleTitle(24))
                        .parentInk()
                    Text("刪除所有家庭資料前，請再次輸入家長 PIN。")
                        .parentFont(.doodleBody(14))
                        .parentInkSoft()
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < pin.count
                                  ? Color.appDanger
                                  : (parentStyle == .classic ? ParentClassicColors.fieldFill : theme.paper))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 2))
                    }
                }
                .padding(.vertical, 8)

                if isPermanentlyLocked {
                    VStack(spacing: 4) {
                        Text("PIN 已鎖定")
                            .parentFont(.doodleHandwrite(16))
                            .foregroundStyle(Color.appDanger)
                        Text("請關閉後重新開啟以解鎖")
                            .parentFont(.doodleBody(13))
                            .parentInkSoft()
                    }
                } else if let unlockAt = lockedUntil {
                    VStack(spacing: 4) {
                        Text("輸入錯誤次數過多")
                            .parentFont(.doodleHandwrite(16))
                            .foregroundStyle(Color.appDanger)
                        Text("請等待 \(cooldownSecondsLeft) 秒後重試")
                            .parentFont(.doodleBody(14))
                            .foregroundStyle(Color.appDanger)
                            .monospacedDigit()
                    }
                    .onAppear { cooldownSecondsLeft = max(0, Int(unlockAt.timeIntervalSinceNow)) }
                } else if showError {
                    Text("PIN 碼錯誤，請重試（剩餘嘗試：\(5 - attempts)）")
                        .parentFont(.doodleHandwrite(15))
                        .foregroundStyle(Color.appDanger)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
                    ForEach(1...9, id: \.self) { number in
                        DoodlePINPadKey(label: "\(number)") {
                            appendDigit("\(number)")
                        }
                        .disabled(isInputDisabled)
                    }
                    DoodlePINPadKey(label: "") { }.hidden()
                    DoodlePINPadKey(label: "0") { appendDigit("0") }
                        .disabled(isInputDisabled)
                    DoodlePINPadKey(label: "⌫") { deleteDigit() }
                        .disabled(isInputDisabled)
                }
                .padding(.horizontal, 40)

                Spacer()
            }
            .padding()
            .background { DoodlePaperBackground() }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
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


