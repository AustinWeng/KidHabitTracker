import SwiftUI

struct ParentTabView: View {
    @Environment(AppState.self) private var appState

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
        .tint(Color.doodleInk)
        .onAppear { DoodleTabBarStyler.apply() }
    }
}
