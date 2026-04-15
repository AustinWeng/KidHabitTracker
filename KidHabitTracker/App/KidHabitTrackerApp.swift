import SwiftUI
import SwiftData
import CloudKit

@main
struct KidHabitTrackerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var appState = AppState()

    static let iCloudContainerID = "iCloud.com.austinweng.KidHabitTracker"

    /// UserDefaults key the diagnostics UI reads to show the last init result.
    /// Written in a single place (the ModelContainer factory below) so it
    /// reflects the mode the app is actually running in — not what we tried.
    static let cloudKitStatusKey = "ModelContainerCloudKitStatus"
    /// Human-readable error from the CloudKit-enabled init attempt, if any.
    static let cloudKitInitErrorKey = "ModelContainerCloudKitInitError"

    let container: ModelContainer = {
        let schema = Schema([
            Family.self,
            UserProfile.self,
            TaskTemplate.self,
            TaskAssignment.self,
            TaskInstance.self,
            Reward.self,
            RewardRedemption.self,
            StreakRecord.self,
            Achievement.self,
            LevelDefinition.self,
        ])

        // Read persisted iCloud sync preference. Defaults to true when the key is absent.
        let iCloudEnabled = UserDefaults.standard.object(forKey: "iCloudSyncEnabled") as? Bool ?? true

        // Simulators usually lack a proper iCloud container provisioning. Default to
        // local-only there so the app can boot for previews / screenshots.
        #if targetEnvironment(simulator)
        let cloudKitMode: ModelConfiguration.CloudKitDatabase = .none
        let cloudKitSkippedReason = "Running on simulator (CloudKit disabled for stability)."
        #else
        let cloudKitMode: ModelConfiguration.CloudKitDatabase = iCloudEnabled ? .automatic : .none
        let cloudKitSkippedReason: String? = iCloudEnabled ? nil : "iCloud 同步在設定中已被關閉。"
        #endif

        let primary = ModelConfiguration(
            "KidHabitTracker",
            schema: schema,
            cloudKitDatabase: cloudKitMode
        )
        // Try with CloudKit first. Surface the error via UserDefaults so the
        // settings-page diagnostics can tell the user if initialization
        // silently fell back to a local-only store (common cause: @Model
        // property missing a default value, which prevents CloudKit schema
        // setup).
        do {
            let container = try ModelContainer(for: schema, configurations: [primary])
            // CloudKitDatabase isn't Equatable, so compare description strings.
            let modeDescription = String(describing: cloudKitMode)
            let status: String
            if modeDescription.contains("automatic") {
                status = "CloudKit 已啟用 (.automatic)"
            } else if modeDescription.contains("none") {
                status = "CloudKit 未啟用: \(cloudKitSkippedReason ?? "未知原因")"
            } else {
                status = "CloudKit 模式: \(modeDescription)"
            }
            UserDefaults.standard.set(status, forKey: Self.cloudKitStatusKey)
            UserDefaults.standard.removeObject(forKey: Self.cloudKitInitErrorKey)
            return container
        } catch {
            // `SwiftDataError.loadIssueModelContainer(_explanation: nil)` by
            // itself hides the underlying CoreData error. Use String(reflecting:)
            // + NSError bridging so the real message reaches the diagnostic UI.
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
            let fullError = details.joined(separator: "\n")
            UserDefaults.standard.set(
                "CloudKit 初始化失敗，已切回本機模式",
                forKey: Self.cloudKitStatusKey
            )
            UserDefaults.standard.set(fullError, forKey: Self.cloudKitInitErrorKey)
            print("⚠️ ModelContainer CloudKit init failed:\n\(fullError)")
        }

        // Final fallback: same named config without CloudKit.
        let local = ModelConfiguration(
            "KidHabitTracker",
            schema: schema,
            cloudKitDatabase: .none
        )
        return try! ModelContainer(for: schema, configurations: [local])
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appState)
        }
        .modelContainer(container)
    }
}

// MARK: - AppDelegate for CloudKit Share Acceptance

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata
    ) {
        Task { @MainActor in
            try? await CloudKitSharingService.shared.acceptShare(metadata: cloudKitShareMetadata)
        }
    }
}

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Query private var families: [Family]

    var body: some View {
        Group {
            if families.isEmpty {
                OnboardingView()
            } else if appState.currentProfile == nil {
                ProfilePickerView(family: families[0])
            } else if appState.isParentMode {
                ParentTabView()
            } else {
                ChildTabView()
            }
        }
        .animation(.easeInOut, value: appState.currentProfile?.id)
        .onAppear {
            #if DEBUG
            let isScreenshotMode = ProcessInfo.processInfo.arguments.contains("-screenshotMode")
            if isScreenshotMode && families.isEmpty {
                DataSeeder.seedScreenshotDemoData(in: modelContext)
            }
            #else
            let isScreenshotMode = false
            #endif
            if let family = families.first {
                TaskSchedulerService.generateTodaysTasks(in: modelContext, for: family)
                TaskSchedulerService.expireOldPendingTasks(in: modelContext, for: family)
                // Backfill level definitions for installs that predate the
                // feature so UserProfile.levelName has something to return
                // from the database instead of the hardcoded fallback.
                DataSeeder.ensureLevelDefinitions(for: family, in: modelContext)
            }
            if !isScreenshotMode {
                NotificationService.requestPermission()
            }
            #if DEBUG
            if isScreenshotMode, let family = families.first {
                let args = ProcessInfo.processInfo.arguments
                if let mode = args.first(where: { $0.hasPrefix("-screenshotRole=") }) {
                    let value = String(mode.dropFirst("-screenshotRole=".count))
                    if value == "parent", let parent = (family.profiles ?? []).first(where: { $0.role == .parent }) {
                        appState.switchToParent(parent)
                    } else if value == "child", let child = (family.profiles ?? []).first(where: { $0.role == .child && $0.name == "阿倢" }) {
                        appState.switchToChild(child)
                    } else if value == "child_young", let child = (family.profiles ?? []).first(where: { $0.role == .child && $0.name == "沛沛" }) {
                        appState.switchToChild(child)
                    }
                }
            }
            #endif
        }
    }
}
