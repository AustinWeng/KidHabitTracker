import SwiftUI

struct ChildTabView: View {
    @Environment(AppState.self) private var appState
    /// Palette switches re-emit this env key (DoodleThemeHost), which both
    /// re-evaluates body — so `.tint(Color.doodleInk)` re-resolves — and
    /// feeds `.onChange` below to restyle the UIKit tab bar.
    @Environment(\.doodlePalette) private var doodlePalette
    @Environment(\.visualStyle) private var visualStyle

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

            // 1.11 語音日記：第 4 個 tab（今天/獎勵/日記/我的）。
            // 「我的」順移到 tag 3 —— 跳「我的」的呼叫端
            // （TodayAgreementCard、-screenshotAgreement=records）已同步改 3。
            DiaryListView()
                .tabItem {
                    Label("日記", systemImage: "book.fill")
                }
                .tag(2)

            MyProfileView()
                .tabItem {
                    Label("我的", systemImage: "person.fill")
                }
                .tag(3)
        }
        .tint(Color.doodleInk)
        .onAppear { DoodleTabBarStyler.apply() }
        .onChange(of: doodlePalette) { DoodleTabBarStyler.apply() }
        // 1.17：切換畫面風格時也即時重畫分頁列（墨色與紙色隨風格變）。
        .onChange(of: visualStyle) { DoodleTabBarStyler.apply() }
    }
}

/// Global UITabBar polish — ink border + paper background to match the
/// doodle aesthetic. SwiftUI's TabView still uses UITabBar under the hood,
/// so we drive the look via UIKit appearance proxies.
enum DoodleTabBarStyler {
    @MainActor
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
        // 1.17：未讀數字徽章用風格自己的危險色（B #C4245B、C #C92F55，白字）。
        // 手繪 A 的 `dangerBadge` 是粉彩，白字對比不夠——維持系統紅。
        if ActiveDoodleTheme.style != .classic {
            let badge = UIColor(ActiveDoodleTheme.tokens.dangerBadge)
            item.normal.badgeBackgroundColor = badge
            item.selected.badgeBackgroundColor = badge
        }
        appearance.stackedLayoutAppearance = item
        appearance.inlineLayoutAppearance = item
        appearance.compactInlineLayoutAppearance = item
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
        // The appearance() proxy only affects bars created afterwards, so a
        // palette switch would leave the on-screen bar stale. Restyle live
        // bars in place — assigning to a UITabBar's appearance properties
        // takes effect immediately, and unlike forcing a TabView rebuild
        // (e.g. `.id(palette)`) it keeps tab selection, scroll positions and
        // any presented sheet intact.
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                restyleExistingTabBars(in: window, appearance: appearance)
            }
        }
    }

    @MainActor
    private static func restyleExistingTabBars(in view: UIView, appearance: UITabBarAppearance) {
        if let tabBar = view as? UITabBar {
            // UIKit copies the appearance object on assignment, so sharing
            // one instance across bars is safe.
            tabBar.standardAppearance = appearance
            tabBar.scrollEdgeAppearance = appearance
        }
        for subview in view.subviews {
            restyleExistingTabBars(in: subview, appearance: appearance)
        }
    }
}
