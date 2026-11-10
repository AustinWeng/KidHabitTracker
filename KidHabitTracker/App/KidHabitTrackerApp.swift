import SwiftUI
import SwiftData
import CloudKit
import UserNotifications
// WP1：NSPersistentCloudKitContainer 的鏡射事件（首次啟動等 iCloud 匯入）；DEBUG 的
// initializeCloudKitSchema 鉤子也用它。
import CoreData

@main
struct KidHabitTrackerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var appState = AppState()
    /// WP1 item 5：store 空的時候鏡射把資料匯入了、畫面上的 @Query 卻沒刷新（救援時實測停在
    /// Onboarding，重開才出現）——ContentView 回報後換一個 id 重建它，@Query 重新抓。
    @State private var rootGeneration = 0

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
        // 1.17 星星事件（SYNC_1.17_SPEC.md §4.2、PR4 設計 §3.2）：記錄器的 priming。
        // **只讀 UserDefaults**（`MemberSyncState.<code>`，§2.6）——不等網路、不碰 CloudKit、
        // 不增加啟動延遲。沒有這一步，冷啟動到第一輪 performSync 之間的加星完全沒有事件，
        // 下一輪重算（V ＝ canonical ＋ Σ事件）會把那些星星抹掉（F2 最大的來源）。
        // 開關關閉時那個 key 不存在（1.16 從來沒有人寫過它），這一行是 no-op。
        StarEventRecorder.shared.prime()
        // 1.17 遠端開關（SYNC_1.17_SPEC.md §7.3 讀取時機第 1 列；SYNC_PR6A_DESIGN.md §7.1 A）：
        // AppConfig 的讀取放在**同步路徑之外**——冷啟動讀一次（快取 ≤ 1 小時就不讀），
        // `performSync` 完全不碰 AppConfig（開關值只從本機快取讀）。fire-and-forget：不擋啟動。
        // TEST_HOST 裡不做：模擬器沒有 iCloud 帳號，測試也不該有背景副作用。
        if !TravelShareEnvironment.isRunningUnitTests {
            Task { @MainActor in await CloudKitSyncService.shared.refreshAppConfigIfStale() }
            // 1.17 §3.5（PR7 驗收必修 2）：離線時離開家庭留下、還沒刪掉的自己的成員記錄。
            // **不看有沒有家庭代碼**（離開後代碼已清，同步那一輪根本不會跑）；佇列空的時候
            // 只有一次 UserDefaults 讀取，開關從沒開過的家庭永遠是空的。
            Task { @MainActor in await CloudKitSyncService.shared.retryPendingMemberRecordCleanup() }
        }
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
                travelURL: ModelStoreLayout.travelConfiguration().url,
                travelShareStateDirectory: TravelShareStateStore.default().directory,
                preActivationBackupDirectory: PreActivationBackup.defaultDirectory()
            )
            if outcome != .notPending {
                print("[DeviceLocalWipe] \(outcome)")
            }
            // 第四輪審查：「這個家庭已被刪除」頁選了「關閉 iCloud 同步並保留這台的資料」、上一個 process
            // 請使用者重新開啟——這次讀到的開關已是關閉（主 store 以 .none 開），旗標功成身退。
            if FamilyDetach.consumeRelaunchPending() {
                print("[FamilyDetach] relaunched with iCloud sync off; local data kept")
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
        var firstFailure: String?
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
            // WP1 item 5：ContentView 據此決定 store 空時要不要先等 iCloud 匯入。
            UserDefaults.standard.set(cloudKitRequested, forKey: ICloudImportGate.mirroringActiveKey)
            UserDefaults.standard.removeObject(forKey: Self.cloudKitInitErrorKey)
            UserDefaults.standard.removeObject(forKey: Self.localStoreInitErrorKey)
            return container
        } catch {
            let fullError = Self.describeContainerError(error)
            firstFailure = fullError
            UserDefaults.standard.set(
                String(localized: "CloudKit 初始化失敗，已切回本機模式"),
                forKey: Self.cloudKitStatusKey
            )
            UserDefaults.standard.set(fullError, forKey: Self.cloudKitInitErrorKey)
            UserDefaults.standard.removeObject(forKey: Self.localStoreInitErrorKey)
            print("⚠️ ModelContainer CloudKit init failed:\n\(fullError)")
        }

        // WP3（同步安全稽核 mirror A10）：只有 Travel.store 壞掉（損毀、磁碟快滿、將來旅行 model
        // 遷移失敗）時，主 store 照樣以鏡射模式開、Travel 改記憶體。以前直接掉到下面兩個 .none
        // fallback：每次啟動家庭資料都不再備份到 iCloud、同 Apple ID 的其他裝置也收不到更新，
        // 而且不會自己恢復。跟第一次只差 Travel 那一組——這次成功就代表壞的是 Travel.store；
        // CloudKit 本身的問題照樣失敗、照舊退到本機模式。旅行共享引擎看到記憶體模式會整個停手
        //（TravelStoreHealth，稽核 travel A1）。
        if cloudKitRequested {
            do {
                let container = try ModelContainer(
                    for: schema,
                    configurations: [primary, ModelStoreLayout.travelInMemoryConfiguration()]
                )
                UserDefaults.standard.set(
                    String(localized: "旅行回憶資料庫開啟失敗：這次啟動的旅行資料不會保存，旅行共享先暫停；家庭資料照常備份與同步"),
                    forKey: Self.cloudKitStatusKey
                )
                UserDefaults.standard.set(true, forKey: ICloudImportGate.mirroringActiveKey)
                UserDefaults.standard.removeObject(forKey: Self.cloudKitInitErrorKey)
                UserDefaults.standard.set(firstFailure, forKey: Self.localStoreInitErrorKey)
                print("⚠️ Travel.store failed to open; family data keeps mirroring, travel runs in memory")
                return container
            } catch {
                // 主 store 的鏡射本身也開不起來：照舊退到本機模式。
            }
        }

        // Fallback 1: same named config without CloudKit（Travel store 照帶）.
        UserDefaults.standard.set(false, forKey: ICloudImportGate.mirroringActiveKey)
        let local = ModelStoreLayout.primaryConfiguration(cloudKitDatabase: .none)
        do {
            return try ModelContainer(for: schema, configurations: [local, travel])
        } catch {
            // 本機模式也開不起來 → 上面那次失敗就不是 CloudKit 的錯（1.16 PR1 起
            // 多了一個可失敗的檔案 Travel.store：損毀／磁碟權限）。錯誤改記到本機
            // store 的 key、拿掉 CloudKit 的，診斷頁才不會歸因錯誤。
            let fullError = Self.describeContainerError(error)
            UserDefaults.standard.set(
                String(localized: "旅行回憶資料庫開啟失敗：這次啟動的旅行資料不會保存，旅行共享先暫停"),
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
                ContentView(onRemoteDataArrived: { rootGeneration += 1 })
                    .id(rootGeneration)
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
    @AppStorage("familyCode") private var familyCode: String = ""
    /// 1.16 家庭刪除修正（R3）：同 Apple ID 的「離開／只清除這台」已確認、等重新開啟
    /// 在容器建立前刪檔。期間整棵樹換成 DeviceWipePendingView，所有會寫 store 的
    /// 前景工作（產生今日任務、家庭同步、旅行引擎、提醒）都不跑。
    @AppStorage(DeviceLocalWipe.pendingKey) private var localWipePending = false
    /// 第四輪審查：同一個 Apple ID 發出的刪除，使用者選了「關閉 iCloud 同步並保留這台的資料」——
    /// 要重新開啟 App 才會停止鏡射匯入，期間整棵樹換成 KeepDataRelaunchView（不寫 store）。
    @AppStorage(FamilyDetach.relaunchPendingKey) private var detachRelaunchPending = false
    /// WP1 item 1：偵測到遠端刪除時**不再自動清空**，改存這個狀態、整棵樹換成
    /// FamilyDeletedView（冷啟動離線時仍擋著；家庭同步與旅行引擎期間停手）。
    @AppStorage(FamilyDeletedNotice.key) private var deletedNoticeData: Data?
    /// 第四輪審查：「已被刪除」頁的「稍後再說」——這次開啟先不擋（家庭同步照樣停手），
    /// 下次冷啟動再顯示。不寫 UserDefaults，所以不會永久略過。
    @State private var deletedPageDeferred = false
    /// 1.17 §3.5（PR7）：「你已被移出這個家庭」頁按過［保留離線副本］——本次啟動立刻收起
    /// （持久的已讀在 `RemovedNoticeAcknowledged.<code>`，UserDefaults 不觸發重繪，用這個補）。
    @State private var removedNoticeDismissed = false
    /// WP2：另一台裝置刪除、等這台家長決定的小孩（PendingChildDeletions）。正在用這台的
    /// 小孩剛好被放進去時回到「誰在使用？」（那個小孩在這台先隱藏）。
    @AppStorage(PendingChildDeletions.key) private var pendingChildDeletionsRaw = ""
    /// WP1 item 5：store 空的時候先等 iCloud 匯入（ICloudImportGate）。
    @State private var importWait: ICloudImportGate.Phase = .idle
    /// WP1 item 3：建立者的 Apple ID 處理了不是建立者發出的刪除之後的提示。
    @State private var repairNotice: RepairNotice?

    /// store 空的時候鏡射把 Family 匯入了、@Query 卻還是空的：請 App 重建這個 view。
    var onRemoteDataArrived: () -> Void = {}

    private struct RepairNotice: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// True when this process is merely hosting XCTest (unit tests run
    /// inside the app via TEST_HOST). CloudKit side effects must be skipped
    /// then: the simulator has no iCloud account, so CKContainer init traps
    /// — and tests must stay deterministic anyway. Always false in a normal
    /// app run (XCTest isn't linked), so release behaviour is unchanged.
    private var isRunningUnitTests: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// 這個家庭現在停在「這個家庭已被刪除」頁（本機還有家庭資料時才擋；資料已經不在——
    /// 例如同 Apple ID 的其他裝置刪除後經鏡射清空——就交給 Onboarding）。
    private var blockingDeletedNotice: FamilyDeletedNotice? {
        guard !deletedPageDeferred, !families.isEmpty, let notice = FamilyDeletedNotice.decode(deletedNoticeData),
              !notice.code.isEmpty, notice.code == familyCode else { return nil }
        return notice
    }

    /// 等重新開啟（清除這台／關閉同步保留資料）：不做任何會寫 store 的前景工作。
    private var isHaltedForRelaunch: Bool { localWipePending || detachRelaunchPending }

    /// 1.17 §3.5（PR7）：成員路線讀到自己 status=removed → 全螢幕「已被移出」頁。
    /// 按過［保留離線副本］（PIN）就不再擋；**開關關閉時 `memberRemovedFromFamily`
    /// 永遠是 false**（只有成員路線會設），這個分支一行都不會執行。
    private var showsRemovedFromFamily: Bool {
        !removedNoticeDismissed
            && !families.isEmpty
            && CloudKitSyncService.shared.memberRemovedFromFamily
            && !RemovedNoticeAcknowledged.isAcknowledged(code: familyCode)
    }

    /// 1.17 §6 檢視畫面的截圖驗證入口：只有 DEBUG 且帶 `-screenshotMemberActivation`
    /// 啟動參數時才不是 nil（正式 build 連這個判斷都編不進去）。正式的呈現在
    /// `ParentTabView` 的 fullScreenCover（自動跳出＋設定頁入口，PR7 驗收必修 5）；
    /// 要驗那一條路徑用 `-screenshotMemberActivationCover`。
    private var memberActivationScreenshotFamily: Family? {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-screenshotMemberActivation"),
              let family = families.primary else { return nil }
        return family
        #else
        return nil
        #endif
    }

    var body: some View {
        Group {
            if localWipePending {
                DeviceWipePendingView()
            } else if detachRelaunchPending {
                KeepDataRelaunchView()
            } else if let notice = blockingDeletedNotice {
                FamilyDeletedView(notice: notice) { deletedPageDeferred = true }
            } else if showsRemovedFromFamily {
                // 1.17 §3.5（PR7）：被建立者移出。兩個出口（保留離線副本／清除）都要家長 PIN。
                RemovedFromFamilyView { removedNoticeDismissed = true }
            } else if let family = memberActivationScreenshotFamily {
                // 1.17 §6 的檢視畫面在截圖驗證時的入口（DEBUG、只認啟動參數）。
                // 正式的顯示條件是 `CloudKitSyncService.memberNeedsActivationReview`：由 `ParentTabView`
                // 的 fullScreenCover 自動跳出（不掛在這棵分支樹，§6 是家長的事、不能擋小孩端）。
                MemberActivationView(family: family, profiles: allProfiles,
                                     coordinator: CloudKitSyncService.shared
                                        .makeActivationCoordinator(code: familyCode))
            } else if families.isEmpty {
                if importWait == .waiting {
                    // 體驗審查：等待頁要有出口（網路慢時不必每次都對著轉圈等 45 秒）。
                    ICloudImportWaitingView { importWait = .gaveUp }
                } else {
                    OnboardingView(importNote: importWait == .gaveUp ? ICloudImportGate.gaveUpNote : nil,
                                   onCheckArrived: { refreshIfRemoteDataArrived() })
                }
            } else if appState.currentProfile == nil {
                ProfilePickerView(family: families.primary ?? families[0])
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
        .alert(repairNotice?.title ?? "", isPresented: repairNoticeBinding, presenting: repairNotice) { _ in
            Button("好", role: .cancel) { repairNotice = nil }
        } message: { notice in
            Text(notice.message)
        }
        // WP1 item 5：store 空的期間，鏡射匯入的資料到了就重建 view（@Query 重新抓）；
        // 第一次匯入做完（或失敗）就結束「正在從 iCloud 載入」。
        .onReceive(NotificationCenter.default.publisher(for: NSPersistentCloudKitContainer.eventChangedNotification)
            .receive(on: DispatchQueue.main)) { note in
            handleMirrorEvent(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)
            .receive(on: DispatchQueue.main)) { _ in
            refreshIfRemoteDataArrived()
        }
        // 1.17.4 第 2 項：同一個 Apple ID 用代碼查到自己建立的家庭、正在等 iCloud 帶過來——家庭（與小孩）到了就接上代碼
        // （`PendingSameAppleIDJoinResolver`；這條修飾鏈已經在型別檢查的時限邊緣，所以包成一個 modifier）。
        .modifier(PendingSameAppleIDJoinResolver(families: families, profileCount: allProfiles.count,
                                                 halted: isHaltedForRelaunch))
        .onChange(of: scenePhase) { _, phase in
            // On every return to the foreground: check the remote-deletion
            // tombstone (wipe if found), then run a throttled read-merge-write
            // pass so cross-device edits land without any user action.
            // Throttle: skipped when a sync started less than 60s ago.
            // 1.16（R3）：等重新開啟完成清除的期間什麼都不做（不寫 store）。
            // WP1：停在「這個家庭已被刪除」頁時仍會重新查一次（家庭回來了就拿掉那一頁）；
            // 家庭同步與旅行引擎在服務層自己停手（FamilySyncGate）。
            if phase == .active, !isHaltedForRelaunch {
                regenerateTodaysTasks()
                checkForRemoteDeletion()
                if !ProcessInfo.processInfo.arguments.contains("-screenshotMode"),
                   !isRunningUnitTests {
                    // B4: re-arm the repeating daily reminder on EVERY
                    // foregrounding, not just cold start. After a one-day
                    // suppression the schedule is a one-shot for tomorrow;
                    // if the app then lives in the background for days
                    // (never relaunched), onAppear never fires again and
                    // reminders would silently stop — this is the restore
                    // point the NotificationService doc comment promises.
                    // 1.17：提醒裡的名字照家人順序（`sortedInFamilyOrder`）。
                    let childNames = allProfiles.liveChildren   // 1.17.6（D-S-3）
                        .excludingPendingDeletion(pendingChildDeletionsRaw).sortedInFamilyOrder().map(\.name)
                    NotificationService.restoreDailyReminderIfNeeded(childNames: childNames)
                    // 1.17 遠端開關（§7.3 讀取時機第 1 列、設計 §7.1 A）：回前景時快取超過 1 小時
                    // 就重讀 AppConfig。和同步路徑分開：這一輪 performSync 讀的是當下的快取，
                    // 讀回來的新值從下一輪起生效（最長 60 秒節流或下次回前景）。
                    Task { @MainActor in await CloudKitSyncService.shared.refreshAppConfigIfStale() }
                    // 1.17 §3.5（PR7 驗收必修 2）：成員記錄清理佇列回前景再試一次——放在
                    // `families.first` 之外：離開家庭之後這台可能已經沒有家庭了。
                    Task { @MainActor in await CloudKitSyncService.shared.retryPendingMemberRecordCleanup() }
                    if let family = families.primary {
                        CloudKitSyncService.shared.syncIfStale(
                            family: family, profiles: allProfiles, context: modelContext
                        )
                    }
                    // 1.17.4 D2-6：重複資料合併的第二階段（回前景再看一次時機）。
                    runDuplicateMergePhaseTwo()
                    // 1.16：旅行回憶家庭共享——回前景排一輪（引擎自己 60 秒節流；
                    // 開關關／未登入 iCloud 在 poke 裡擋掉）。
                    TravelShareEngine.poke(.appForeground)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .receive(on: DispatchQueue.main)) { _ in
            guard !isHaltedForRelaunch else { return }
            regenerateTodaysTasks()
        }
        // 雙向開啟 G5：AppConfig 讀回來的開關和上一輪同步用的不同 → 補一輪同步（見 `AppConfigFollowUpSync`）。
        .modifier(AppConfigFollowUpSync(halted: isHaltedForRelaunch, family: families.primary, profiles: allProfiles))
        // 1.17.4（P2-6）：目前身分那一列被刪掉就登出回選人頁。
        .modifier(CurrentProfileDeletionGuard(allProfiles: allProfiles))
        .onChange(of: pendingChildDeletionsRaw) { _, raw in
            if let current = appState.currentProfile, current.role == .child,
               PendingChildDeletions.parse(raw).contains(current.id) {
                appState.logout()
            }
        }
        .onAppear {
            // 1.16（R3）：容器工廠刪檔失敗、旗標還在時，這次啟動停在重新開啟畫面，
            // 不產生任務、不同步、不啟動旅行引擎。
            guard !isHaltedForRelaunch else { return }
            #if DEBUG
            let isScreenshotMode = ProcessInfo.processInfo.arguments.contains("-screenshotMode")
            if isScreenshotMode {
                applyWP1ScreenshotHooks()
            }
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
            if isScreenshotMode && families.isEmpty && importWait == .idle {
                DataSeeder.seedScreenshotDemoData(in: modelContext)
            }
            #else
            let isScreenshotMode = false
            #endif
            // WP1 item 5：store 空、鏡射中、已登入、同步開著 → 先等 iCloud 匯入再給 Onboarding。
            startImportWaitIfNeeded(isScreenshotMode: isScreenshotMode)
            if let family = families.primary {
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
                // WP2（稽核 mirror A7）：鏡射匯入途中種出的重複預設等級收斂成一列。
                DataSeeder.dedupeBuiltinLevels(for: family, in: modelContext)
                // 1.10: claim stable builtinKeys on pre-1.10 rows (idempotent;
                // matches by exact original zh-Hant title, leaves renamed /
                // parent-created rows nil, never bumps updatedAt).
                DataSeeder.backfillBuiltinKeys(for: family, in: modelContext)
            }
            // 1.17.4 D2-6：重複資料合併的第二階段（時機到了才刪空列；沒有日誌＝什麼都不做）。
            runDuplicateMergePhaseTwo()
            // S2.1.5: the cold-start notification permission prompt is gone.
            // The system dialog is now requested once, in context, when the
            // parent first lands on ParentTabView (plus the existing
            // Settings-toggle request). Here we only re-arm the repeating
            // daily reminder if a one-day suppression consumed it.
            if !isScreenshotMode && !isRunningUnitTests {
                // 1.17：提醒裡的名字照家人順序（`sortedInFamilyOrder`）。
                let childNames = allProfiles.liveChildren   // 1.17.6（D-S-3）
                    .excludingPendingDeletion(pendingChildDeletionsRaw).sortedInFamilyOrder().map(\.name)
                NotificationService.restoreDailyReminderIfNeeded(childNames: childNames)
            }
            #if DEBUG
            if isScreenshotMode, let family = families.primary {
                let args = ProcessInfo.processInfo.arguments
                // WP2 截圖鉤子：-screenshotPendingChildDeletion 把 demo 的哥哥（有日記）放進
                // 「另一台裝置刪除、等這台決定」清單，總覽頂端出現決定卡。
                if args.contains("-screenshotPendingChildDeletion"),
                   let elder = (family.profiles ?? []).first(where: { $0.role == .child && $0.name == DataSeeder.demoElderChildName }) {
                    PendingChildDeletions.replace(with: [elder.id])
                } else {
                    PendingChildDeletions.replace(with: [])
                }
                // 1.17.4 D3 截圖鉤子：-screenshotDuplicateMerge 模擬「同一個 Apple ID 的 iPad 用代碼加入」：
                // 另建一個 Family（家長＋哥哥同 id、沒有照片、星星不同），總覽頂端出現重複資料橫幅。
                if args.contains("-screenshotDuplicateMerge"),
                   let elder = (family.profiles ?? []).first(where: { $0.role == .child && $0.name == DataSeeder.demoElderChildName }),
                   families.count == 1 {
                    let joined = Family(name: family.name, parentPIN: "0000")
                    joined.createdAt = family.createdAt.addingTimeInterval(86_400)
                    modelContext.insert(joined)
                    modelContext.insert(UserProfile(family: joined, name: "iPad", role: .parent, avatarName: "person.fill"))
                    let copy = UserProfile(family: joined, name: elder.name, role: .child, avatarName: elder.avatarName)
                    copy.id = elder.id
                    copy.createdAt = elder.createdAt.addingTimeInterval(86_400)
                    copy.currentStars = max(0, elder.currentStars - 3)
                    copy.totalStarsEarned = max(0, elder.totalStarsEarned - 3)
                    copy.starsUpdatedAt = Date().addingTimeInterval(-86_400 * 2)
                    modelContext.insert(copy)
                    try? modelContext.save()
                }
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
                    let children = (family.profiles ?? []).filter { $0.role == .child }.sortedInFamilyOrder()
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
                    let children = (family.profiles ?? []).filter { $0.role == .child }.sortedInFamilyOrder()
                    if let child = children.first(where: { $0.name == DataSeeder.demoElderChildName }) ?? children.first {
                        appState.switchToChild(child)
                        appState.selectedChildTab = 2   // 日記 tab
                    }
                }
                // 日記備份頁截圖（1.11 匯出批）：-screenshotPush=diaryExport
                // 需要家長身分＋設定 tab（SettingsView 端讀同引數自行 push）。
                // 搭配 -screenshotRole=parent 時上面已切好身分，這裡只補 tab。
                if args.contains("-screenshotPush=diaryExport") || args.contains("-screenshotPush=recentDeletions"),
                   appState.isParentMode {
                    appState.selectedParentTab = 4
                }
                // 約定機制驗證鉤子（1.9，比照 -screenshotCelebration）：
                //   sheet   → 家長身分進總覽，DashboardView 端自動開約定 sheet
                //   records → 阿倢身分進「我的」頁（約定記錄區入鏡）
                //   notice  → 阿倢身分進今天頁（TodayView 端彈全螢幕扣星提示）
                if let arg = args.first(where: { $0.hasPrefix("-screenshotAgreement=") }),
                   appState.currentProfile == nil {
                    let mode = String(arg.dropFirst("-screenshotAgreement=".count))
                    let children = (family.profiles ?? []).filter { $0.role == .child }.sortedInFamilyOrder()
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
            // (WP1: shows the "family deleted" page — nothing is wiped
            // automatically), then run a silent read-merge-write sync pass —
            // the 1.7 "apply remote snapshot?" alert + forced logout flow is
            // gone; merging happens in place and losing nothing means asking nothing.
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
                    // WP1：家庭在雲端已不在 → 「這個家庭已被刪除」頁（不自動清）；這台是建立者的
                    // Apple ID、刪除卻不是建立者發出的 → 刪標記／用本機資料重建。
                    let check = await CloudKitSyncService.shared.remoteDeletionCheck(code: code)
                    if await MainActor.run(body: { handleRemoteDeletion(check, code: code) }) {
                        return
                    }
                    if let family = families.primary {
                        CloudKitSyncService.shared.sync(
                            family: family, profiles: allProfiles, context: modelContext
                        )
                    }
                    TravelShareEngine.poke(.appForeground)
                }
            }
        }
    }

    /// Fires on every scene → active transition (see checkForRemoteDeletion:
    /// WP1 shows the "family deleted" page, never wipes).
    /// 1.12.2：跨日後在前景（NSCalendarDayChanged）或回前景時重新生成今日
    /// 任務。原本只在冷啟動做一次，本機模式的家庭隔天會看到「今天沒有任務」
    /// 直到殺掉重開。三個呼叫都是冪等的。
    private func regenerateTodaysTasks() {
        guard let family = families.primary else { return }
        TaskSchedulerService.reconcileAssignments(in: modelContext, for: family)
        TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
        TaskSchedulerService.expireOldPendingTasks(in: modelContext, for: family)
        DataSeeder.dedupeBuiltinLevels(for: family, in: modelContext)
        // WP2：另一台刪除、等這台決定的小孩已經不在 store（別台刪了、經鏡射過來）就收掉。
        if !allProfiles.isEmpty {
            PendingChildDeletions.prune(keeping: Set(allProfiles.map(\.id)))
        }
    }

    private func checkForRemoteDeletion() {
        let code = familyCode
        guard !code.isEmpty, !families.isEmpty else { return }
        // Simulators lack an iCloud account; CKContainer init trap-asserts.
        // Screenshot mode / unit-test hosting are the only paths that reach
        // here in a sim.
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") || isRunningUnitTests { return }
        Task {
            let check = await CloudKitSyncService.shared.remoteDeletionCheck(code: code)
            _ = await MainActor.run(body: { handleRemoteDeletion(check, code: code) })
        }
    }

    /// 回傳 true＝這輪不要再同步（家庭在雲端已不在，或建立者修復會自己上傳）。
    /// WP1：**沒有任何分支會清本機資料**。
    @MainActor
    private func handleRemoteDeletion(_ check: RemoteDeletionCheck, code: String) -> Bool {
        // 等待期間代碼換了（加入別的家庭、刪除進行中）就不處理；本機沒有家庭資料也不處理。
        guard familyCode == code, !isHaltedForRelaunch, !families.isEmpty else { return false }
        // 頁面狀態（純函式 FamilyDeletedPageUpdate.after）：查不到維持原狀；家庭回來了或這台是建立者
        // 要自己修復 → 拿掉頁面（第四輪審查：頁面還在時 FamilySyncGate 會擋掉修復）；已被刪除 → 存下頁面
        // （同一個 Apple ID 發出的刪除用 sameAppleID 文案）。
        switch FamilyDeletedPageUpdate.after(check) {
        case .keep:
            break
        case .clear:
            if FamilyDeletedNotice.isBlocking(code: code) {
                FamilyDeletedNotice.clear()
            }
        case .show(let source):
            FamilyDeletedNotice(code: code, source: source).save()
        }
        switch RemoteDeletionReaction.decide(
            status: check.status,
            currentUserIsPinnedCreator: check.currentUserIsPinnedCreator
        ) {
        case .none:
            return false
        case .showDeletedPage:
            return true
        case .repairAsCreator:
            repairForeignDeletion(code: code)
            return check.status.isDeleted
        }
    }

    /// WP1 item 3：這台的 Apple ID＝釘住的建立者，刪除標記卻不是建立者寫的——刪掉標記
    /// （_icloud＝Write）、資料記錄不在就用這台的資料重建；刪不掉（Create）只在這台忽略並提示。
    /// 任何失敗都不清資料，下次回前景再試。
    @MainActor
    private func repairForeignDeletion(code: String) {
        guard let family = families.primary else { return }
        let profiles = allProfiles
        Task { @MainActor in
            let result = await CloudKitSyncService.shared.repairForeignDeletion(
                code: code, family: family, profiles: profiles, context: modelContext
            )
            guard familyCode == code, !isHaltedForRelaunch else { return }
            if result == .deletedByCreator {
                // 重新確認時發現標記其實是建立者寫的：照一般流程再判一次（會顯示「已被刪除」頁）。
                let check = await CloudKitSyncService.shared.remoteDeletionCheck(code: code)
                _ = handleRemoteDeletion(check, code: code)
                return
            }
            let told = ForeignDeletionRepair.hasToldAboutIgnoring(code: code)
            if let notice = result.notice(alreadyToldAboutIgnoring: told) {
                if case .keptAndIgnored = result { ForeignDeletionRepair.markToldAboutIgnoring(code: code) }
                repairNotice = RepairNotice(title: notice.title, message: notice.message)
            }
            if case .removed = result, let family = families.primary {
                CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
            }
        }
    }

    private var repairNoticeBinding: Binding<Bool> {
        Binding(
            get: { repairNotice != nil },
            set: { if !$0 { repairNotice = nil } }
        )
    }

    // MARK: - WP1 item 5：首次啟動等 iCloud 匯入

    private func startImportWaitIfNeeded(isScreenshotMode: Bool) {
        guard importWait == .idle, families.isEmpty else { return }
        let shouldWait = ICloudImportGate.shouldWait(
            storeIsEmpty: true,
            mirroringActive: UserDefaults.standard.bool(forKey: ICloudImportGate.mirroringActiveKey),
            isICloudSignedIn: CloudKitSyncService.isICloudSignedIn,
            iCloudSyncEnabled: TravelShareSettings.isICloudSyncEnabled,
            isScreenshotOrTest: isScreenshotMode || isRunningUnitTests
        )
        guard shouldWait else { return }
        importWait = .waiting
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(ICloudImportGate.timeout))
            if importWait == .waiting { importWait = .gaveUp }
        }
    }

    private func handleMirrorEvent(_ note: Notification) {
        guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                as? NSPersistentCloudKitContainer.Event else { return }
        let kind = ICloudImportGate.EventKind(event.type)
        let finished = event.endDate != nil
        if finished, kind == .importing {
            refreshIfRemoteDataArrived()
        }
        // 1.17.4 D2-6：重複資料合併的第一階段之後，等到一次「開始時間晚於第一階段」的成功匯出，再過 10 分鐘才刪空列。
        if finished, kind == .export {
            // 審查補修 P3-8：只在剛記下「第一階段之後的第一次成功匯出」時排一個延遲任務。
            if DuplicateMergePhaseTwo.noteMirrorExport(startedAt: event.startDate, endedAt: event.endDate ?? Date(),
                                                       succeeded: event.succeeded) {
                scheduleDuplicateMergePhaseTwo()
            }
        }
        if importWait == .waiting,
           let next = ICloudImportGate.phaseAfter(event: kind, finished: finished, succeeded: event.succeeded) {
            importWait = next
        }
    }

    /// 1.17.4 D2-6：重複資料合併的第二階段（刪掉第一階段清空的列）。刪除寫在服務檔
    /// （`DuplicateMergePhaseTwo`），App 只呼叫——這個檔不得直接刪 store 的列（`FamilyLifecycleTests` 掃原始碼）。
    private func runDuplicateMergePhaseTwo() {
        guard !isHaltedForRelaunch else { return }
        DuplicateMergePhaseTwo.runIfDue(
            context: modelContext,
            mirroringActive: UserDefaults.standard.bool(forKey: ICloudImportGate.mirroringActiveKey)
        )
    }

    /// 匯出事件之後 10 分鐘再試一次第二階段（App 一直在前景時不必等到下次回前景）。
    private func scheduleDuplicateMergePhaseTwo() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(DuplicateMergePhaseTwo.delay + 5))
            runDuplicateMergePhaseTwo()
        }
    }

    /// store 空的期間（Onboarding／等待畫面）直接問 store 有沒有 Family；有而 @Query 還是空的，
    /// 請 App 重建這個 view。有資料之後不再做任何事（不會打斷一般使用）。
    private func refreshIfRemoteDataArrived() {
        guard families.isEmpty, !isHaltedForRelaunch else { return }
        let count = (try? modelContext.fetchCount(FetchDescriptor<Family>())) ?? 0
        if count > 0 {
            onRemoteDataArrived()
        }
    }

    #if DEBUG
    /// WP1 驗證鉤子（simctl 可截圖但不能點）：
    ///   -screenshotFamilyDeleted=creator|sameAppleID|unverified → 「這個家庭已被刪除」頁
    ///   -screenshotImportWait    → 「正在從 iCloud 載入」（不種示範資料）
    ///   -screenshotImportGaveUp  → Onboarding＋等不到匯入的說明（不種示範資料）
    ///   -screenshotNoFamilyCode  → 不給示範家庭代碼（設定頁顯示「家庭代碼遺失」卡）
    private func applyWP1ScreenshotHooks() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-screenshotImportWait") {
            importWait = .waiting
            return
        }
        if args.contains("-screenshotImportGaveUp") {
            importWait = .gaveUp
            return
        }
        if familyCode.isEmpty, !args.contains("-screenshotNoFamilyCode") {
            familyCode = "K7Q2M9XH4P"
        }
        if let arg = args.first(where: { $0.hasPrefix("-screenshotFamilyDeleted=") }),
           let source = FamilyDeletedNotice.Source(rawValue: String(arg.dropFirst("-screenshotFamilyDeleted=".count))) {
            FamilyDeletedNotice(code: familyCode, source: source).save()
        } else {
            FamilyDeletedNotice.clear()
        }
        // 1.17 §3.5（PR7）：-screenshotRemovedFromFamily → 「你已被移出這個家庭」全螢幕頁
        // （撥服務旗標的假狀態；清掉「保留離線副本」的記號讓頁面一定出現）。
        if args.contains("-screenshotRemovedFromFamily") {
            RemovedNoticeAcknowledged.clear(code: familyCode)
            CloudKitSyncService.shared.memberRemovedFromFamily = true
        }
    }
    #endif
}

/// 雙向開啟 G5：AppConfig 讀回來的開關和上一輪同步用的不同（冷啟動、回前景、同步實驗室的重讀）→ 補一輪同步，
/// 新值馬上生效。服務自己拿不到 family／context，由根畫面排；有同步在跑時服務直接掛 followUp，不會走到這裡。
/// 開關從沒開過、AppConfig 也不是開的家庭，`appConfigSyncRequests` 永遠不會變。
/// 獨立成 ViewModifier：`ContentView.body` 的修飾子鏈已經接近型別檢查的時間上限，不再往鏈上直接加 closure。
private struct AppConfigFollowUpSync: ViewModifier {
    /// `ContentView.isHaltedForRelaunch`：等重新開啟完成清除的期間什麼都不做（不寫 store）。
    let halted: Bool
    let family: Family?
    let profiles: [UserProfile]
    @Environment(\.modelContext) private var modelContext

    func body(content: Content) -> some View {
        content.onChange(of: CloudKitSyncService.shared.appConfigSyncRequests) { _, _ in
            guard !halted, let family else { return }
            CloudKitSyncService.shared.sync(family: family, profiles: profiles, context: modelContext)
        }
    }
}
