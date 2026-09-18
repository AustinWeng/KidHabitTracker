import SwiftUI
import SwiftData
import CloudKit
import UserNotifications
#if DEBUG
import CoreData
#endif

@main
struct KidHabitTrackerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var appState = AppState()

    static let iCloudContainerID = "iCloud.com.austinweng.KidHabitTracker"

    init() {
        #if DEBUG
        // CloudKit development schema 初始化鉤子：
        //   xcrun simctl launch <UDID> com.austinweng.KidHabitTracker -initializeCloudKitSchema
        // 用 NSPersistentCloudKitContainer.initializeCloudKitSchema 把完整
        // SwiftData schema（含新 model／新欄位）推上 CloudKit *development*
        // 環境，供 Console「Deploy Schema Changes to Production」使用。
        // 平常 app 在模擬器鎖 cloudKitDatabase: .none、真機又只在使用者操作到
        // 的 model 上 just-in-time 建 schema，新 model 永遠到不了 development
        // ——這個鉤子一次補齊。印出結果後直接結束程序，不進 UI。
        if ProcessInfo.processInfo.arguments.contains("-initializeCloudKitSchema") {
            Self.pushSchemaToCloudKitDevelopment()
        }
        #endif
    }

    #if DEBUG
    private static func pushSchemaToCloudKitDevelopment() -> Never {
        // 1.16 PR1：只推主 store 的 13 個 model。旅行三個 model 住獨立的
        // Travel store（cloudKitDatabase .none），不再鏡射到私有庫。
        let modelTypes = ModelStoreLayout.primaryModelTypes
        guard let mom = NSManagedObjectModel.makeManagedObjectModel(for: modelTypes) else {
            print("❌ initializeCloudKitSchema: makeManagedObjectModel 失敗")
            exit(1)
        }
        // 用暫存 store，絕不碰 app 正式資料庫。
        let tmpStore = FileManager.default.temporaryDirectory
            .appendingPathComponent("CKSchemaInit-\(UUID().uuidString).sqlite")
        let description = NSPersistentStoreDescription(url: tmpStore)
        description.cloudKitContainerOptions =
            NSPersistentCloudKitContainerOptions(containerIdentifier: iCloudContainerID)
        let container = NSPersistentCloudKitContainer(
            name: "KidHabitTracker", managedObjectModel: mom)
        container.persistentStoreDescriptions = [description]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError {
            print("❌ initializeCloudKitSchema: loadPersistentStores 失敗: \(String(reflecting: loadError))")
            exit(1)
        }
        do {
            try container.initializeCloudKitSchema(options: [])
            print("✅ initializeCloudKitSchema: 完整 schema 已推上 development 環境")
            exit(0)
        } catch {
            print("❌ initializeCloudKitSchema 失敗: \(String(reflecting: error))")
            exit(1)
        }
    }
    #endif

    /// UserDefaults key the diagnostics UI reads to show the last init result.
    /// Written in a single place (the ModelContainer factory below) so it
    /// reflects the mode the app is actually running in — not what we tried.
    static let cloudKitStatusKey = "ModelContainerCloudKitStatus"
    /// Human-readable error from the CloudKit-enabled init attempt, if any.
    static let cloudKitInitErrorKey = "ModelContainerCloudKitInitError"
    /// 1.16 PR1：本機模式（primary .none＋Travel.store）也開不起來時的錯誤——
    /// 通常是 Travel.store 損毀／權限。與 CloudKit 的錯分開記，診斷頁才不會把它
    /// 歸因成 CloudKit 初始化失敗；工廠保證兩個 error key 同時只有一個有值。
    static let localStoreInitErrorKey = "ModelContainerLocalStoreInitError"

    /// `SwiftDataError.loadIssueModelContainer(_explanation: nil)` by itself
    /// hides the underlying CoreData error. Use String(reflecting:) + NSError
    /// bridging so the real message reaches the diagnostic UI.
    private static func describeContainerError(_ error: Error) -> String {
        let nsError = error as NSError
        var details: [String] = []
        details.append("localizedDescription: \(nsError.localizedDescription)")
        if let failure = nsError.userInfo[NSLocalizedFailureReasonErrorKey] as? String {
            details.append("failureReason: \(failure)")
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            details.append("underlying: \(underlying.localizedDescription)")
            if let ufr = underlying.userInfo[NSLocalizedFailureReasonErrorKey] as? String {
                details.append("underlyingReason: \(ufr)")
            }
        }
        details.append("raw: \(String(reflecting: error))")
        details.append("userInfo: \(nsError.userInfo)")
        return details.joined(separator: "\n")
    }

    let container: ModelContainer = {
        // 1.16 PR1：容器 schema 是 16 個 model 的聯集，但拆成兩個 store——
        // 主 store（13 個家庭 model，私有庫鏡射）＋ Travel store（旅行三個
        // model，永遠 .none）。清單與 configuration 都在 ModelStoreLayout。
        let schema = ModelStoreLayout.fullSchema()

        // 1.16 家庭刪除修正（R3，FAMILY_DELETE_1.16_SPEC）：同一個 Apple ID 的
        // 「離開家庭／只清除這台裝置」把清除延到這裡——在讀 iCloud 開關、偵測舊旅行列、
        // 建立任何 ModelContainer 之前，直接刪 store 檔（arm 時已把 iCloud 同步關掉）。
        // 沒有 coordinator 載入過這些檔，persistent history 跟著檔案消失，鏡射沒有任何
        // 刪除可以匯出到共用的私有庫。沒有待清除時只讀一個 Bool。
        if DeviceLocalWipe.isEnabledForThisProcess {
            let outcome = DeviceLocalWipe.performIfPending(
                primaryURL: ModelStoreLayout.primaryConfiguration(cloudKitDatabase: .none).url,
                travelURL: ModelStoreLayout.travelConfiguration().url
            )
            if outcome != .notPending {
                print("[DeviceLocalWipe] \(outcome)")
            }
        }

        // Read persisted iCloud sync preference. Defaults to true when the key is absent.
        let iCloudEnabled = UserDefaults.standard.object(forKey: "iCloudSyncEnabled") as? Bool ?? true

        // Simulators usually lack a proper iCloud container provisioning. Default to
        // local-only there so the app can boot for previews / screenshots.
        #if targetEnvironment(simulator)
        // 模擬器預設不開 CloudKit；啟動參數 -forceCloudKitOnSimulator 可強制走
        // .automatic（iOS 27 相容性實驗用：驗證「無 iCloud 帳號」時鏡像初始化
        // 失敗後 app 仍正常存檔，見 IOS27_COMPAT_2026-09.md）。
        let cloudKitRequested = ProcessInfo.processInfo.arguments.contains("-forceCloudKitOnSimulator")
        let cloudKitSkippedReason: String? = cloudKitRequested ? nil : "Running on simulator (CloudKit disabled for stability)."
        #else
        let cloudKitRequested = iCloudEnabled
        let cloudKitSkippedReason: String? = iCloudEnabled ? nil : String(localized: "iCloud 同步在設定中已被關閉。")
        #endif
        let cloudKitMode: ModelConfiguration.CloudKitDatabase = cloudKitRequested ? .automatic : .none

        let primary = ModelStoreLayout.primaryConfiguration(cloudKitDatabase: cloudKitMode)
        // 旅行 store 不隨 iCloud 開關變動：1.16 的雲端路徑是第二個容器的
        // CKShare 共享區域（PR2 的同步引擎），不走鏡射。
        let travel = ModelStoreLayout.travelConfiguration()
        // 1.16 搬遷 PR：這裡**只**用 sqlite 查一次「主 store 三張旅行表有沒有列」並記一個
        // Bool（App Store 使用者永遠是 0 列）。讀照片 bytes、寫 Travel.store、刪主 store
        // 舊列全部在 ContentView.onAppear 的背景 Task——容器工廠在靜音推播的背景啟動也會
        // 跑，那裡讀進來的 bytes 會掛著整個 process 生命期卻永遠等不到 onAppear 去用掉
        //（設計與 crash-safe 順序見 LegacyTravelMigration）。
        if LegacyTravelMigration.isEnabledForThisProcess {
            LegacyTravelMigration.noteLegacyRowsAtLaunch(primaryURL: primary.url)
        }
        // Try with CloudKit first. Surface the error via UserDefaults so the
        // settings-page diagnostics can tell the user if initialization
        // silently fell back to a local-only store (common cause: @Model
        // property missing a default value, which prevents CloudKit schema
        // setup).
        do {
            let container = try ModelContainer(for: schema, configurations: [primary, travel])
            // 1.13 (#2)：以工廠實際要求的模式回報。CloudKitDatabase 不是
            // Equatable，舊法對 String(describing:) 做 contains("automatic")——
            // 但 .none 的描述「CloudKitDatabase(_automatic: false, _none: true, …)」
            // 也含這個字，模擬器與關閉 iCloud 同步的實機都被誤報成已啟用。
            let status = CloudKitSharingService.cloudKitStatusText(
                isAutomatic: cloudKitRequested, skippedReason: cloudKitSkippedReason
            )
            UserDefaults.standard.set(status, forKey: Self.cloudKitStatusKey)
            UserDefaults.standard.removeObject(forKey: Self.cloudKitInitErrorKey)
            UserDefaults.standard.removeObject(forKey: Self.localStoreInitErrorKey)
            return container
        } catch {
            let fullError = Self.describeContainerError(error)
            UserDefaults.standard.set(
                String(localized: "CloudKit 初始化失敗，已切回本機模式"),
                forKey: Self.cloudKitStatusKey
            )
            UserDefaults.standard.set(fullError, forKey: Self.cloudKitInitErrorKey)
            UserDefaults.standard.removeObject(forKey: Self.localStoreInitErrorKey)
            print("⚠️ ModelContainer CloudKit init failed:\n\(fullError)")
        }

        // Fallback 1: same named config without CloudKit（Travel store 照帶）.
        let local = ModelStoreLayout.primaryConfiguration(cloudKitDatabase: .none)
        do {
            return try ModelContainer(for: schema, configurations: [local, travel])
        } catch {
            // 本機模式也開不起來 → 上面那次失敗就不是 CloudKit 的錯（1.16 PR1 起
            // 多了一個可失敗的檔案 Travel.store：損毀／磁碟權限）。錯誤改記到本機
            // store 的 key、拿掉 CloudKit 的，診斷頁才不會歸因錯誤。
            let fullError = Self.describeContainerError(error)
            UserDefaults.standard.set(
                String(localized: "旅行回憶資料庫開啟失敗，本次啟動的旅行資料不會保存"),
                forKey: Self.cloudKitStatusKey
            )
            UserDefaults.standard.removeObject(forKey: Self.cloudKitInitErrorKey)
            UserDefaults.standard.set(fullError, forKey: Self.localStoreInitErrorKey)
            print("⚠️ ModelContainer local init failed (Travel.store?):\n\(fullError)")
        }

        // Fallback 2: Travel store 改記憶體模式——家庭資料照常開，旅行資料本次啟動
        // 看不到也不保存（不自動刪檔重建，那是使用者資料）。連這樣都失敗＝主 store
        // 本身損毀，與 1.15 的行為對等（crash）。TravelStoreSplitTests 驗這條路。
        return try! ModelContainer(
            for: schema,
            configurations: [local, ModelStoreLayout.travelInMemoryConfiguration()]
        )
    }()

    var body: some Scene {
        WindowGroup {
            DoodleThemeHost {
                ContentView()
            }
            .environment(appState)
        }
        .modelContainer(container)
    }
}

/// 1.14：接 UNUserNotificationCenterDelegate——app 在前景時本地通知（任務已審核／
/// 獎勵結果／每日提醒）預設不會顯示；同一台裝置家長審完交給小孩看時剛好就是
/// 前景。willPresent 回 banner＋通知中心＋聲音（策略在 NotificationService）。
class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        NotificationService.foregroundPresentationOptions(for: notification.request.identifier)
    }
}

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    /// 家庭被刪除、這台清完本機後的提示（依標記種類，見 RemoteDeletionStatus.wipeNotice）。
    @State private var remoteDeletionNotice: String?
    /// 1.16（審查 DS-5）：這台是建立家庭的裝置，刪除卻不是這台發出的——不自動清，
    /// 讓使用者選保留（改用新代碼）或清除。值是被刪除的那個代碼。
    @State private var foreignDeletionCode: String?
    @AppStorage("familyCode") private var familyCode: String = ""
    /// 1.16 家庭刪除修正（R3）：同 Apple ID 的「離開／只清除這台」已確認、等重新開啟
    /// 在容器建立前刪檔。期間整棵樹換成 DeviceWipePendingView，所有會寫 store 的
    /// 前景工作（產生今日任務、家庭同步、旅行引擎、提醒）都不跑。
    @AppStorage(DeviceLocalWipe.pendingKey) private var localWipePending = false

    /// True when this process is merely hosting XCTest (unit tests run
    /// inside the app via TEST_HOST). CloudKit side effects must be skipped
    /// then: the simulator has no iCloud account, so CKContainer init traps
    /// — and tests must stay deterministic anyway. Always false in a normal
    /// app run (XCTest isn't linked), so release behaviour is unchanged.
    private var isRunningUnitTests: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var body: some View {
        Group {
            if localWipePending {
                DeviceWipePendingView()
            } else if families.isEmpty {
                OnboardingView()
            } else if appState.currentProfile == nil {
                ProfilePickerView(family: families[0])
            } else if appState.isParentMode {
                ParentTabView()
            } else {
                ChildTabView()
            }
        }
        // 這裡刻意「不」掛 .animation(value: currentProfile?.id)：
        // 整樹隱式動畫會把剛插入頁面（ChildTabView→TodayView 等）的
        // 首幀佈局一起動畫化 —— 進度卡等內容從 navbar/tab bar 尚未定位的
        // 偏下位置「滑上來」，切換身分時整棵樹跟著動畫也造成卡頓。
        // 移除後切換直接呈現最終佈局（TabView 切 tab 本來就是硬切，一致）。
        .alert("家庭已被刪除", isPresented: remoteDeletionNoticeBinding) {
            Button("好", role: .cancel) { remoteDeletionNotice = nil }
        } message: {
            // 1.16：只有資料記錄已不在的刪除才會走到這裡（RemoteDeletionStatus）；
            // 舊版／unverified 標記不說是誰刪的。
            Text(remoteDeletionNotice ?? "")
        }
        .alert("家庭的雲端資料已被刪除", isPresented: foreignDeletionBinding, presenting: foreignDeletionCode) { code in
            Button("保留並使用新代碼") { keepFamilyWithNewCode(replacing: code) }
            Button("清除這台的資料", role: .destructive) {
                wipeAllLocalDataDueToRemoteDelete(status: .deletedLegacy, notify: false)
            }
        } message: { _ in
            Text("刪除不是從這台建立家庭的裝置發出的（可能是使用同一個 Apple ID 的其他裝置，或舊版點點任務）。這台的資料還在：可以保留並改用新的家庭代碼（其他家人需要用新代碼重新加入），或一起清除這台的資料。")
        }
        .onChange(of: scenePhase) { _, phase in
            // On every return to the foreground: check the remote-deletion
            // tombstone (wipe if found), then run a throttled read-merge-write
            // pass so cross-device edits land without any user action.
            // Throttle: skipped when a sync started less than 60s ago.
            // 1.16（R3）：等重新開啟完成清除的期間什麼都不做（不寫 store）。
            if phase == .active, !localWipePending {
                regenerateTodaysTasks()
                checkForRemoteDeletionAndWipe()
                if !ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   !isRunningUnitTests {
                    // B4: re-arm the repeating daily reminder on EVERY
                    // foregrounding, not just cold start. After a one-day
                    // suppression the schedule is a one-shot for tomorrow;
                    // if the app then lives in the background for days
                    // (never relaunched), onAppear never fires again and
                    // reminders would silently stop — this is the restore
                    // point the NotificationService doc comment promises.
                    let childNames = allProfiles.filter { $0.role == .child }.map(\.name)
                    NotificationService.restoreDailyReminderIfNeeded(childNames: childNames)
                    if let family = families.first {
                        CloudKitSyncService.shared.syncIfStale(
                            family: family, profiles: allProfiles, context: modelContext
                        )
                    }
                    // 1.16：旅行回憶家庭共享——回前景排一輪（引擎自己 60 秒節流；
                    // 開關關／未登入 iCloud 在 poke 裡擋掉）。
                    TravelShareEngine.poke(.appForeground)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .receive(on: DispatchQueue.main)) { _ in
            guard !localWipePending else { return }
            regenerateTodaysTasks()
        }
        .onAppear {
            // 1.16（R3）：容器工廠刪檔失敗、旗標還在時，這次啟動停在重新開啟畫面，
            // 不產生任務、不同步、不啟動旅行引擎。
            guard !localWipePending else { return }
            #if DEBUG
            let isScreenshotMode = ProcessInfo.processInfo.arguments.contains("-screenshotMode")
            // Write a throwaway FamilySync record so CloudKit registers the
            // record type in the Development schema. Harmless in Production
            // (the record is deleted immediately after save succeeds). Skip
            // in screenshot mode — the simulator has no iCloud account and
            // CKContainer init crashes before the app renders. Skip while
            // hosting unit tests for the same reason (S4).
            if !isScreenshotMode && !isRunningUnitTests {
                Task {
                    let publicDB = CKContainer(identifier: "iCloud.com.austinweng.KidHabitTracker")
                        .publicCloudDatabase
                    let testID = CKRecord.ID(recordName: "schema-init-test")
                    let rec = CKRecord(recordType: "FamilySync", recordID: testID)
                    rec["familyCode"] = "TEST00" as NSString
                    rec["dataJSON"]   = Data() as NSData
                    rec["updatedAt"]  = Date() as NSDate
                    rec["deviceName"] = "schema-init" as NSString
                    do {
                        _ = try await publicDB.save(rec)
                        try await publicDB.deleteRecord(withID: testID)
                        print("[CloudKit] FamilySync schema initialized in Development ✓")
                    } catch {
                        print("[CloudKit] Schema init: \(error)")
                    }
                }
            }
            if isScreenshotMode && families.isEmpty {
                DataSeeder.seedScreenshotDemoData(in: modelContext)
            }
            #else
            let isScreenshotMode = false
            #endif
            if let family = families.first {
                // Self-heal before generating: retire assignments pointing at
                // deleted templates and drop stale pending instances, so users
                // hit by the old "template won't delete" bug recover on launch.
                TaskSchedulerService.reconcileAssignments(in: modelContext, for: family)
                TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
                TaskSchedulerService.expireOldPendingTasks(in: modelContext, for: family)
                // Backfill level definitions for installs that predate the
                // feature so UserProfile.levelName has something to return
                // from the database instead of the hardcoded fallback.
                DataSeeder.ensureLevelDefinitions(for: family, in: modelContext)
                // 1.10: claim stable builtinKeys on pre-1.10 rows (idempotent;
                // matches by exact original zh-Hant title, leaves renamed /
                // parent-created rows nil, never bumps updatedAt).
                DataSeeder.backfillBuiltinKeys(for: family, in: modelContext)
            }
            // S2.1.5: the cold-start notification permission prompt is gone.
            // The system dialog is now requested once, in context, when the
            // parent first lands on ParentTabView (plus the existing
            // Settings-toggle request). Here we only re-arm the repeating
            // daily reminder if a one-day suppression consumed it.
            if !isScreenshotMode && !isRunningUnitTests {
                let childNames = allProfiles.filter { $0.role == .child }.map(\.name)
                NotificationService.restoreDailyReminderIfNeeded(childNames: childNames)
            }
            #if DEBUG
            if isScreenshotMode, let family = families.first {
                let args = ProcessInfo.processInfo.arguments
                if let mode = args.first(where: { $0.hasPrefix("-screenshotRole=") }) {
                    let value = String(mode.dropFirst("-screenshotRole=".count))
                    if value == "parent", let parent = (family.profiles ?? []).first(where: { $0.role == .parent }) {
                        appState.switchToParent(parent)
                    } else if value == "child", let child = (family.profiles ?? []).first(where: { $0.role == .child && $0.name == DataSeeder.demoElderChildName }) {
                        appState.switchToChild(child)
                    } else if value == "child_young", let child = (family.profiles ?? []).first(where: { $0.role == .child && $0.name == DataSeeder.demoYoungerChildName }) {
                        appState.switchToChild(child)
                    }
                }
                // 慶祝動畫驗證鉤子：-screenshotCelebration=… 若未指定角色，
                // 自動以小孩身分進入（TodayView 端會呈現對應的慶祝動畫）。
                if args.contains(where: { $0.hasPrefix("-screenshotCelebration=") }),
                   appState.currentProfile == nil {
                    let children = (family.profiles ?? []).filter { $0.role == .child }
                    if let child = children.first(where: { $0.name == DataSeeder.demoElderChildName }) ?? children.first {
                        appState.switchToChild(child)
                    }
                }
                // 語音日記驗證鉤子（1.11，比照 -screenshotAgreement）：
                //   list    → 阿倢身分進日記 tab（demo 日記時間軸入鏡）
                //   record  → 日記 tab＋直接呈現錄音頁（展示模式不碰麥克風）
                //   compose → 日記 tab＋直接呈現完成編輯頁（demo 文字/照片/心情）
                // record/compose 的畫面切換由 DiaryListView / DiaryCaptureFlowView
                // 讀同一個引數自行呈現，這裡只負責身分＋tab。
                if args.contains(where: { $0.hasPrefix("-screenshotDiary=") }),
                   appState.currentProfile == nil {
                    let children = (family.profiles ?? []).filter { $0.role == .child }
                    if let child = children.first(where: { $0.name == DataSeeder.demoElderChildName }) ?? children.first {
                        appState.switchToChild(child)
                        appState.selectedChildTab = 2   // 日記 tab
                    }
                }
                // 日記備份頁截圖（1.11 匯出批）：-screenshotPush=diaryExport
                // 需要家長身分＋設定 tab（SettingsView 端讀同引數自行 push）。
                // 搭配 -screenshotRole=parent 時上面已切好身分，這裡只補 tab。
                if args.contains("-screenshotPush=diaryExport"), appState.isParentMode {
                    appState.selectedParentTab = 4
                }
                // 約定機制驗證鉤子（1.9，比照 -screenshotCelebration）：
                //   sheet   → 家長身分進總覽，DashboardView 端自動開約定 sheet
                //   records → 阿倢身分進「我的」頁（約定記錄區入鏡）
                //   notice  → 阿倢身分進今天頁（TodayView 端彈全螢幕扣星提示）
                if let arg = args.first(where: { $0.hasPrefix("-screenshotAgreement=") }),
                   appState.currentProfile == nil {
                    let mode = String(arg.dropFirst("-screenshotAgreement=".count))
                    let children = (family.profiles ?? []).filter { $0.role == .child }
                    if mode == "sheet",
                       let parent = (family.profiles ?? []).first(where: { $0.role == .parent }) {
                        appState.switchToParent(parent)
                    } else if mode == "records" || mode == "notice",
                              let child = children.first(where: { $0.name == DataSeeder.demoElderChildName }) ?? children.first {
                        appState.switchToChild(child)
                        if mode == "records" {
                            appState.selectedChildTab = 3   // 「我的」頁（1.11 日記 tab 插在 2）
                        }
                    }
                }
            }
            #endif
            // Cold start: first check for a remote-delete tombstone
            // (auto-wipe local if another parent deleted the family), then
            // run a silent read-merge-write sync pass — the 1.7 "apply
            // remote snapshot?" alert + forced logout flow is gone; merging
            // happens in place and losing nothing means asking nothing.
            if !isScreenshotMode && !isRunningUnitTests {
                // 1.16：旅行回憶家庭共享引擎拿容器（冪等）；冷啟動那一輪在下面的
                // 家庭快照 sync 之後才排（owner 選舉要讀 merge 後的 Family）。
                let container = modelContext.container
                Task {
                    // 1.16 搬遷 PR：把 1.15 殘留在主 store 的旅行列逐趟讀進 Travel.store、
                    // 再刪主 store 舊列（啟動時沒偵測到殘留就立刻返回）。放在引擎
                    // configure 之前——第一輪 push 才會帶上搬進來的旅行。
                    await LegacyTravelMigration.runIfNeeded(container: container)
                    await TravelShareEngine.shared.configure(container: container)
                    #if DEBUG
                    // `-seedTravelShareSchema`：在 travel 容器的 Development 環境寫齊三種
                    // record type 的全部欄位再刪 zone，讓 Console 能 Deploy to Production
                    //（真機 Debug build＋登入 iCloud 才有作用；1.16 起容器已在 entitlements，
                    // 之後每次加欄位都要重跑一次再部署）。
                    if ProcessInfo.processInfo.arguments.contains("-seedTravelShareSchema") {
                        do {
                            let count = try await TravelShareEngine.shared.seedDevelopmentSchema()
                            print("[TravelShare] schema seed wrote \(count) record types")
                        } catch {
                            print("[TravelShare] schema seed failed: \(error)")
                        }
                    }
                    #endif
                    // 冷啟動：configure 之後才 poke（同一個 Task，不會 poke 先到、container
                    // 還是 nil）。家庭快照的 sync() 仍是 fire-and-forget——引擎的 ensureRole
                    // 在 Family 沒有 claim 時會自己 await 一輪家庭同步再決定要不要選舉。
                    let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
                    guard !code.isEmpty else { return }
                    // 1.16（R5）：只有資料記錄已不在的刪除才算（被忽略的標記照常同步）；
                    // 建立者裝置遇到不是自己發出的刪除先問（DS-5）。
                    let check = await CloudKitSyncService.shared.remoteDeletionCheck(code: code)
                    if await MainActor.run(body: { handleRemoteDeletion(check, code: code) }) {
                        return
                    }
                    if let family = families.first {
                        CloudKitSyncService.shared.sync(
                            family: family, profiles: allProfiles, context: modelContext
                        )
                    }
                    TravelShareEngine.poke(.appForeground)
                }
            }
        }
    }

    /// Fires on every scene → active transition. Polls CloudKit for the
    /// deletion tombstone and wipes local data if found. Skipped when the
    /// user has no family yet (fresh install / post-wipe onboarding state).
    /// 1.12.2：跨日後在前景（NSCalendarDayChanged）或回前景時重新生成今日
    /// 任務。原本只在冷啟動做一次，本機模式的家庭隔天會看到「今天沒有任務」
    /// 直到殺掉重開。三個呼叫都是冪等的。
    private func regenerateTodaysTasks() {
        guard let family = families.first else { return }
        TaskSchedulerService.reconcileAssignments(in: modelContext, for: family)
        TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
        TaskSchedulerService.expireOldPendingTasks(in: modelContext, for: family)
    }

    private func checkForRemoteDeletionAndWipe() {
        let code = familyCode
        guard !code.isEmpty, !families.isEmpty else { return }
        // Simulators lack an iCloud account; CKContainer init trap-asserts.
        // Screenshot mode / unit-test hosting are the only paths that reach
        // here in a sim.
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") || isRunningUnitTests { return }
        Task {
            // 1.16（R5）：同冷啟動。
            let check = await CloudKitSyncService.shared.remoteDeletionCheck(code: code)
            _ = await MainActor.run(body: { handleRemoteDeletion(check, code: code) })
        }
    }

    /// 回傳 true＝家庭已被刪除（已清本機，或已問建立者），呼叫端不要再同步。
    @MainActor
    private func handleRemoteDeletion(_ check: RemoteDeletionCheck, code: String) -> Bool {
        // 等待期間代碼換了（加入別的家庭、刪除進行中）就不處理。
        guard familyCode == code, !localWipePending else { return false }
        switch RemoteDeletionReaction.decide(
            status: check.status,
            storedRole: FamilyRoleStore.stored(),
            issuedByThisDevice: check.issuedByThisDevice
        ) {
        case .none:
            return false
        case .wipe:
            wipeAllLocalDataDueToRemoteDelete(status: check.status, notify: true)
            return true
        case .askCreator:
            if foreignDeletionCode == nil { foreignDeletionCode = code }
            return true
        }
    }

    /// 建立者選「保留」：舊代碼的公開記錄已被刪，不去跟那次刪除搶（不撤標記、不重建舊
    /// 記錄）；這台保留資料、以新代碼重新上傳，角色維持 creator。舊家庭的旅行共享 claim
    /// 指向已刪除家庭的共享區域，清掉讓新代碼重新選 owner；這台若是舊區域的 owner，
    /// 刪掉它（失敗排進待清單，回前景重試）。
    @MainActor
    private func keepFamilyWithNewCode(replacing oldCode: String) {
        guard familyCode == oldCode, !localWipePending else { return }
        for family in families {
            family.travelShareURL = nil
            family.travelShareUpdatedAt = nil
            family.travelShareGeneration = nil
            family.travelOwnerRecordName = nil
        }
        do {
            try modelContext.save()
        } catch {
            print("[RemoteDelete] clearing travel share claim failed: \(error)")
        }
        familyCode = CloudKitSyncService.shared.generateFamilyCode()
        TravelShareIntro.hasShown = false
        Task {
            do {
                try await TravelShareEngine.shared.wipeSharedZoneIfOwner(familyCode: oldCode, deferOnFailure: true)
            } catch {
                print("[RemoteDelete] old travel share zone wipe queued for retry: \(error)")
                await TravelShareEngine.shared.resetState()
            }
        }
        if let family = families.first {
            CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
        }
    }

    private var remoteDeletionNoticeBinding: Binding<Bool> {
        Binding(
            get: { remoteDeletionNotice != nil },
            set: { if !$0 { remoteDeletionNotice = nil } }
        )
    }

    private var foreignDeletionBinding: Binding<Bool> {
        Binding(
            get: { foreignDeletionCode != nil },
            set: { if !$0 { foreignDeletionCode = nil } }
        )
    }

    /// Mirrors SettingsView.deleteAllData minus the tombstone upsert —
    /// the creator's device has already written the tombstone and deleted the
    /// family record; this device just needs to bring its local state in line.
    /// 1.16：本機刪除照舊經鏡射匯出——公開庫的家庭資料記錄已不在（只有建立者的
    /// Apple ID 刪得掉它），同 Apple ID 的其他裝置本來也要清。
    @MainActor
    private func wipeAllLocalDataDueToRemoteDelete(status: RemoteDeletionStatus, notify: Bool) {
        guard !localWipePending else { return }
        for family in families { modelContext.delete(family) }
        for profile in allProfiles { modelContext.delete(profile) }
        do {
            // 1.16 PR1：旅行住獨立的 Travel store，刪家庭不會 cascade 到旅行——
            // 明確整批刪除，盡量與家庭刪除同一次 save（跨 store 不保證原子，
            // 見 TravelStore.deleteAllTravelData）。
            try TravelStore.deleteAllTravelData(in: modelContext)
            try modelContext.save()
        } catch {
            // If save fails the user will see stale data until next launch;
            // there isn't a useful recovery here.
            print("[RemoteDelete] modelContext.save failed: \(error)")
            return
        }
        let wipedCode = familyCode
        familyCode = ""
        UserDefaults.standard.removeObject(forKey: "familyCode")
        // 1.16：角色跟著家庭走；加入後待設 PIN 的旗標也作廢。
        FamilyRoleStore.clear()
        UserDefaults.standard.removeObject(forKey: FamilyRoleStore.needsPINSetupAfterJoinKey)
        NotificationService.cancelAllNotifications()
        // 1.15：縮圖與地圖快照也跟資料一起清（隱私）。
        TravelLocalCaches.removeAll()
        // 1.16 旅行共享：比照 SettingsView.deleteLocalData——若這台在 tombstone 前已自行
        // 選成 owner，把自己私有庫的 zone 刪掉。本機資料已經清了，不能像設定頁那樣阻止
        // 並讓人重試，所以失敗時引擎把 zoneID 記進待清單（deferOnFailure），下次回前景
        // 由 TravelShareEngine.retryPendingZoneWipes 重試；state 檔與 asset 暫存作廢；
        // 說明卡旗標重置，下一個家庭再看一次。
        TravelShareIntro.hasShown = false
        Task {
            do {
                try await TravelShareEngine.shared.wipeSharedZoneIfOwner(familyCode: wipedCode, deferOnFailure: true)
            } catch {
                print("[RemoteDelete] travel share zone wipe failed, queued for retry: \(error)")
            }
            await TravelShareEngine.shared.resetState()
        }
        appState.logout()
        if notify { remoteDeletionNotice = status.wipeNotice }
    }
}
