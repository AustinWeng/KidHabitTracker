import SwiftUI

struct ChildTabView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        TabView(selection: $appState.selectedChildTab) {
            TodayView()
                .tabItem {
                    Label("今天", systemImage: "sun.max.fill")
                }
                .tag(0)
                .onAppear {
                    #if DEBUG
                    let args = ProcessInfo.processInfo.arguments
                    if let tab = args.first(where: { $0.hasPrefix("-screenshotTab=") }) {
                        let value = String(tab.dropFirst("-screenshotTab=".count))
                        if let intValue = Int(value) {
                            appState.selectedChildTab = intValue
                        }
                    }
                    #endif
                }

            RewardShopView()
                .tabItem {
                    Label("獎勵", systemImage: "gift.fill")
                }
                .tag(1)

            MyProfileView()
                .tabItem {
                    Label("我的", systemImage: "person.fill")
                }
                .tag(2)
        }
        .tint(Color.appPrimary)
    }
}
