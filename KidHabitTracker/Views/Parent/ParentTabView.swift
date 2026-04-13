import SwiftUI

struct ParentTabView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        TabView {
            DashboardView()
                .tabItem {
                    Label("總覽", systemImage: "chart.bar.fill")
                }

            ApprovalQueueView()
                .tabItem {
                    Label("審核", systemImage: "checkmark.circle.fill")
                }

            TaskManagementView()
                .tabItem {
                    Label("任務", systemImage: "list.bullet.clipboard.fill")
                }

            RewardManagementView()
                .tabItem {
                    Label("獎勵", systemImage: "gift.fill")
                }
        }
        .tint(Color.appPrimary)
    }
}
