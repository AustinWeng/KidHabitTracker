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
        .tint(Color.doodleInk)
        .onAppear { DoodleTabBarStyler.apply() }
    }
}

/// Global UITabBar polish — ink border + paper background to match the
/// doodle aesthetic. SwiftUI's TabView still uses UITabBar under the hood,
/// so we drive the look via UIKit appearance proxies.
enum DoodleTabBarStyler {
    static func apply() {
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor(ActiveDoodleTheme.current.paper)
        appearance.shadowColor = UIColor(ActiveDoodleTheme.current.ink)
        let item = UITabBarItemAppearance()
        item.normal.iconColor = UIColor(ActiveDoodleTheme.current.inkSoft)
        item.selected.iconColor = UIColor(ActiveDoodleTheme.current.ink)
        item.normal.titleTextAttributes = [.foregroundColor: UIColor(ActiveDoodleTheme.current.inkSoft)]
        item.selected.titleTextAttributes = [.foregroundColor: UIColor(ActiveDoodleTheme.current.ink)]
        appearance.stackedLayoutAppearance = item
        appearance.inlineLayoutAppearance = item
        appearance.compactInlineLayoutAppearance = item
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }
}
