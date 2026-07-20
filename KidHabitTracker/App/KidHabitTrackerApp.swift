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
            DoodleThemeHost {
                ContentView()
            }
            .environment(appState)
        }
        .modelContainer(container)
    }
}

class AppDelegate: NSObject, UIApplicationDelegate {}

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    @State private var pendingRemoteSnapshot: FamilySnapshotData?
    @State private var showRemoteSyncAlert = false
    @State private var showRemoteDeletedAlert = false
    @AppStorage("familyCode") private var familyCode: String = ""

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
        .alert("收到同步資料", isPresented: $showRemoteSyncAlert) {
            Button("套用") {
                if let snapshot = pendingRemoteSnapshot, let fam = families.first {
                    try? applyFamilySnapshot(snapshot, family: fam, profiles: allProfiles, into: modelContext)
                    appState.logout()
                }
                pendingRemoteSnapshot = nil
            }
            Button("略過", role: .cancel) { pendingRemoteSnapshot = nil }
        } message: {
            if let snap = pendingRemoteSnapshot {
                Text("「\(snap.familyName)」的家庭資料已由另一台裝置更新，要同步最新版本嗎？")
            }
        }
        .alert("家庭已被刪除", isPresented: $showRemoteDeletedAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("另一位家長已在他的裝置上刪除此家庭的所有資料，本機資料也一併清除。")
        }
        .onChange(of: scenePhase) { _, phase in
            // Re-check for remote deletion every time the app comes back to
            // the foreground. Without this the second device keeps showing
            // stale data until the user opens the Settings tab.
            if phase == .active {
                checkForRemoteDeletionAndWipe()
            }
        }
        .onAppear {
            #if DEBUG
            let isScreenshotMode = ProcessInfo.processInfo.arguments.contains("-screenshotMode")
            // Write a throwaway FamilySync record so CloudKit registers the
            // record type in the Development schema. Harmless in Production
            // (the record is deleted immediately after save succeeds). Skip
            // in screenshot mode — the simulator has no iCloud account and
            // CKContainer init crashes before the app renders.
            if !isScreenshotMode {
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
            // Background fetch: first check for a remote-delete tombstone
            // (auto-wipe local if another parent deleted the family), then
            // fall through to normal "sync newer snapshot" detection.
            if !isScreenshotMode {
                Task {
                    let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
                    guard !code.isEmpty else { return }
                    if await CloudKitSyncService.shared.isRemotelyDeleted(code: code) {
                        await MainActor.run { wipeAllLocalDataDueToRemoteDelete() }
                        return
                    }
                    if let snapshot = await CloudKitSyncService.shared.fetchIfUpdatedByOtherDevice(code: code) {
                        pendingRemoteSnapshot = snapshot
                        showRemoteSyncAlert   = true
                    }
                }
            }
        }
    }

    /// Fires on every scene → active transition. Polls CloudKit for the
    /// deletion tombstone and wipes local data if found. Skipped when the
    /// user has no family yet (fresh install / post-wipe onboarding state).
    private func checkForRemoteDeletionAndWipe() {
        let code = familyCode
        guard !code.isEmpty, !families.isEmpty else { return }
        // Simulators lack an iCloud account; CKContainer init trap-asserts.
        // Screenshot mode is the only path that reaches here in a sim.
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") { return }
        Task {
            if await CloudKitSyncService.shared.isRemotelyDeleted(code: code) {
                await MainActor.run { wipeAllLocalDataDueToRemoteDelete() }
            }
        }
    }

    /// Mirrors SettingsView.deleteAllData minus the tombstone upsert —
    /// the other device has already written the tombstone; this device
    /// just needs to bring its local state in line.
    @MainActor
    private func wipeAllLocalDataDueToRemoteDelete() {
        for family in families { modelContext.delete(family) }
        for profile in allProfiles { modelContext.delete(profile) }
        do {
            try modelContext.save()
        } catch {
            // If save fails the user will see stale data until next launch;
            // there isn't a useful recovery here.
            print("[RemoteDelete] modelContext.save failed: \(error)")
            return
        }
        familyCode = ""
        UserDefaults.standard.removeObject(forKey: "familyCode")
        NotificationService.cancelAllNotifications()
        appState.logout()
        showRemoteDeletedAlert = true
    }
}
