import SwiftUI
import SwiftData

struct ParentTabView: View {
    @Environment(AppState.self) private var appState
    /// Palette switches re-emit this env key (DoodleThemeHost), which both
    /// re-evaluates body — so `.tint(Color.doodleInk)` re-resolves — and
    /// feeds `.onChange` below to restyle the UIKit tab bar.
    @Environment(\.doodlePalette) private var doodlePalette
    /// 1.17 畫面風格（每個家長各自存在 `visualStyle.<ownerID>`，DoodleThemeHost
    /// 注入）。經典簡約時在這裡把 1.8 的 `\.parentUIStyle` 注入成 `.classic`，
    /// 所以只有家長分頁與它們的 sheet 會看到 `.classic`；糖果貼紙／清爽繪本注入
    /// `.doodle`，實際畫法由 `\.visualStyle` 決定。Child mode / ProfilePicker /
    /// celebrations keep the environment default (.doodle) untouched.
    @Environment(\.visualStyle) private var visualStyle
    @Query private var families: [Family]
    /// B5: backstop for the post-join forced PIN setup (see
    /// `checkForcedPINSetupAfterJoin`).
    @State private var showForcedPINSetup = false

    private var parentUIStyle: ParentUIStyle {
        visualStyle.parentUIStyle
    }

    var body: some View {
        @Bindable var appState = appState
        TabView(selection: $appState.selectedParentTab) {
            DashboardView()
                .onAppear {
                    #if DEBUG
                    let args = ProcessInfo.processInfo.arguments
                    if let tab = args.first(where: { $0.hasPrefix("-screenshotTab=") }) {
                        let value = String(tab.dropFirst("-screenshotTab=".count))
                        if let intValue = Int(value) {
                            appState.selectedParentTab = intValue
                        }
                    }
                    #endif
                }
                .tabItem {
                    Label("總覽", systemImage: "chart.bar.fill")
                }
                .tag(0)

            ApprovalQueueView()
                .tabItem {
                    Label("審核", systemImage: "checkmark.circle.fill")
                }
                .tag(1)

            TaskManagementView()
                .tabItem {
                    Label("任務", systemImage: "list.bullet.clipboard.fill")
                }
                .tag(2)

            RewardManagementView()
                .tabItem {
                    Label("獎勵", systemImage: "gift.fill")
                }
                .tag(3)

            SettingsView()
                .tabItem {
                    Label("設定", systemImage: "gearshape.fill")
                }
                .tag(4)
        }
        .tint(parentUIStyle == .classic ? Color.appPrimary : Color.doodleInk)
        .environment(\.parentUIStyle, parentUIStyle)
        .onAppear {
            // 截圖掛鉤 -screenshotParentStyle=／-screenshotVisualStyle= 在
            // ThemeManager.load 處理（1.17 起風格是每人設定，不再寫全域 AppStorage）。
            ParentTabBarStyler.apply(parentUIStyle)
            requestNotificationPermissionOnce()
            checkForcedPINSetupAfterJoin()
        }
        .onChange(of: doodlePalette) { ParentTabBarStyler.apply(parentUIStyle) }
        // Style switches restyle the live UIKit tab bar in place (same
        // pattern as palette switches above).
        .onChange(of: visualStyle) { ParentTabBarStyler.apply(parentUIStyle) }
        .sheet(isPresented: $showForcedPINSetup) {
            if let family = families.first {
                ChangePINView(family: family, isForcedSetup: true) {
                    UserDefaults.standard.removeObject(forKey: "needsPINSetupAfterJoin")
                }
            }
        }
    }

    /// B5: both join paths (onboarding AND Settings) persist
    /// `needsPINSetupAfterJoin` while the family still runs the default
    /// "0000" PIN. ProfilePickerView re-presents the forced sheet on cold
    /// start; this is the parent-area backstop for the Settings join path —
    /// kill the app around the join sheet and the next arrival here
    /// re-presents it. Semantics match ProfilePickerView exactly:
    /// default PIN → present; PIN already changed elsewhere → stale flag,
    /// clear it.
    private func checkForcedPINSetupAfterJoin() {
        guard UserDefaults.standard.bool(forKey: "needsPINSetupAfterJoin"),
              let family = families.first else { return }
        if family.isUsingDefaultPIN {
            showForcedPINSetup = true
        } else {
            UserDefaults.standard.removeObject(forKey: "needsPINSetupAfterJoin")
        }
    }

    /// S2.1.5: ask for notification permission the first time a parent
    /// reaches the parent area — in context, instead of ambushing every
    /// user (including kids) at cold start. One-shot via UserDefaults;
    /// the Settings toggle keeps its own contextual request. Skipped in
    /// screenshot mode so the system dialog never blocks marketing shots.
    private func requestNotificationPermissionOnce() {
        let flagKey = "didRequestNotificationPermission"
        guard !UserDefaults.standard.bool(forKey: flagKey),
              !ProcessInfo.processInfo.arguments.contains("-screenshotMode") else { return }
        UserDefaults.standard.set(true, forKey: flagKey)
        NotificationService.requestPermission()
    }
}
