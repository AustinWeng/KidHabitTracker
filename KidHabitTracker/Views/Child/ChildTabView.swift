import SwiftUI

struct ChildTabView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        TabView {
            TodayView()
                .tabItem {
                    Label("今天", systemImage: "sun.max.fill")
                }

            RewardShopView()
                .tabItem {
                    Label("獎勵", systemImage: "gift.fill")
                }

            MyProfileView()
                .tabItem {
                    Label("我的", systemImage: "person.fill")
                }
        }
        .tint(Color.appPrimary)
    }
}
