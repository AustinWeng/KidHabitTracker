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
                .modifier(TabletSystemTabBarVisibility())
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
                .modifier(TabletSystemTabBarVisibility())
                .tabItem {
                    Label("獎勵", systemImage: "gift.fill")
                }
                .tag(1)

            // 1.11 語音日記：第 4 個 tab（今天/獎勵/日記/我的）。
            // 「我的」順移到 tag 3 —— 跳「我的」的呼叫端
            // （TodayAgreementCard、-screenshotAgreement=records）已同步改 3。
            DiaryListView()
                .modifier(TabletSystemTabBarVisibility())
                .tabItem {
                    Label("日記", systemImage: "book.fill")
                }
                .tag(2)

            MyProfileView()
                .modifier(TabletSystemTabBarVisibility())
                .tabItem {
                    Label("我的", systemImage: "person.fill")
                }
                .tag(3)
        }
        .modifier(TabletBottomNavigation(selection: $appState.selectedChildTab, area: .child))
        .tint(Color.doodleInk)
        .onAppear { DoodleTabBarStyler.apply() }
        .onChange(of: doodlePalette) { DoodleTabBarStyler.apply() }
        // 1.17：切換畫面風格時也即時重畫分頁列（墨色與紙色隨風格變）。
        .onChange(of: visualStyle) { DoodleTabBarStyler.apply() }
    }
}

/// Apply to each tab's content: toolbar preferences travel up to its TabView.
/// Hiding only a UITabBar does not remove iPadOS 26's top tab presentation.
/// The device check is stable across Split View resizing, preserving navigation state.
struct TabletSystemTabBarVisibility: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content.toolbar(.hidden, for: .tabBar)
        } else {
            content
        }
    }
}

/// Reserve actual layout height: a TabView can ignore safe-area insets applied
/// outside its navigation stacks, leaving fixed bottom content behind the bar.
struct TabletBottomNavigation: ViewModifier {
    @Binding var selection: Int
    let area: TabletTabBar.Area
    var approvalBadge: Int = 0

    @ViewBuilder
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            VStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                TabletTabBar(selection: $selection, area: area, approvalBadge: approvalBadge)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            content
        }
    }
}

/// Shared by both roles. Kept in this existing compilation unit so the iPad
/// polish does not require changing project.pbxproj while other work is underway.
struct TabletTabBar: View {
    enum Area { case child, parent }

    private struct Item: Identifiable {
        let id: Int
        let title: LocalizedStringKey
        let symbol: String
    }

    @Binding var selection: Int
    let area: Area
    var approvalBadge: Int = 0
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Environment(\.doodleTheme) private var theme
    @ScaledMetric(relativeTo: .body) private var roomyWidth: CGFloat = 88
    @ScaledMetric(relativeTo: .body) private var compactWidth: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var minimumHeight: CGFloat = 68

    private var items: [Item] {
        if area == .child {
            return [
                Item(id: 0, title: "今天", symbol: "sun.max.fill"),
                Item(id: 1, title: "獎勵", symbol: "gift.fill"),
                Item(id: 2, title: "日記", symbol: "book.fill"),
                Item(id: 3, title: "我的", symbol: "person.fill")
            ]
        }
        return [
            Item(id: 0, title: "總覽", symbol: "chart.bar.fill"),
            Item(id: 1, title: "審核", symbol: "checkmark.circle.fill"),
            Item(id: 2, title: "任務", symbol: "list.bullet.clipboard.fill"),
            Item(id: 3, title: "獎勵", symbol: "gift.fill"),
            Item(id: 4, title: "設定", symbol: "gearshape.fill")
        ]
    }

    private var isClassicParent: Bool { area == .parent && parentStyle == .classic }
    private var surface: Color {
        isClassicParent ? Color(uiColor: .secondarySystemBackground)
            : (visualStyle.isLegacyLook ? theme.paper : tokens.surface)
    }
    private var selectedFill: Color {
        if isClassicParent { return theme.primary.opacity(0.16) }
        if visualStyle.isLegacyLook { return theme.primary.opacity(0.25) }
        return visualStyle == .candy ? tokens.candy
            : (area == .parent ? tokens.warmGray : tokens.tint)
    }
    private var selectedInk: Color {
        if isClassicParent { return theme.primaryText }
        return visualStyle == .storybook && area == .child ? tokens.button : tokens.ink
    }
    private var selectedText: Color {
        visualStyle == .storybook && area == .child ? tokens.text : selectedInk
    }
    private var inactiveInk: Color {
        isClassicParent ? Color(uiColor: .secondaryLabel) : tokens.inkSoft
    }
    private var borderInk: Color {
        if isClassicParent { return Color(uiColor: .separator) }
        return visualStyle == .doodle ? theme.ink : tokens.cardBorder
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(minimumWidth: roomyWidth)
            // A narrow Split View keeps all destinations visible whenever they fit.
            row(minimumWidth: max(44, compactWidth))
            // Large accessibility text can outgrow even the compact row.
            // Scrolling preserves labels and touch targets instead of clipping them.
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    row(minimumWidth: roomyWidth)
                }
                .fixedSize(horizontal: false, vertical: true)
                .onAppear { proxy.scrollTo(selection, anchor: .center) }
                .onChange(of: selection) { _, value in
                    proxy.scrollTo(value, anchor: .center)
                }
            }
        }
        .padding(6)
        .background(surface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(
                    borderInk,
                    lineWidth: visualStyle == .doodle ? 2 : 1
                )
                .allowsHitTesting(false)
        }
        .shadow(color: tokens.ink.opacity(0.10), radius: 12, y: 4)
        .frame(maxWidth: area == .child ? 560 : 640)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("分類導覽")
    }

    private func row(minimumWidth: CGFloat) -> some View {
        HStack(spacing: 4) {
            ForEach(items) { item in
                tabButton(item, minimumWidth: minimumWidth)
            }
        }
    }

    private func tabButton(_ item: Item, minimumWidth: CGFloat) -> some View {
        let selected = selection == item.id
        let badge = area == .parent && item.id == 1 ? approvalBadge : 0
        return Button {
            selection = item.id
        } label: {
            VStack(spacing: 5) {
                Image(systemName: item.symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(selected ? selectedInk : inactiveInk)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Text(badge > 99 ? "99+" : String(badge))
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(tokens.dangerBadge, in: Capsule())
                                .fixedSize()
                                .offset(x: 15, y: -8)
                                .accessibilityHidden(true)
                        }
                    }
                Text(item.title)
                    .font(.subheadline.weight(selected ? .heavy : .semibold))
                    .foregroundStyle(selected ? selectedText : inactiveInk)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 10)
            .frame(minWidth: minimumWidth, maxWidth: .infinity, minHeight: minimumHeight)
            .background(
                selected ? selectedFill : Color.clear,
                in: RoundedRectangle(cornerRadius: tokens.tabItemRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: tokens.tabItemRadius, style: .continuous)
                    .strokeBorder(selected ? selectedInk : Color.clear, lineWidth: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(item.title))
        .accessibilityValue(badge > 0 ? Text("\(badge) 項待審核") : Text(""))
        .accessibilityRemoveTraits(selected ? [] : .isSelected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("tablet.\(area == .child ? "child" : "parent").tab.\(item.id)")
        .id(item.id)
    }
}

/// Global UITabBar polish — ink border + paper background to match the
/// doodle aesthetic. SwiftUI's TabView still uses UITabBar under the hood,
/// so we drive the look via UIKit appearance proxies.
///
/// 1.17（DESIGN_1.17_STYLES.md §3「兩個 TabBarStyler」、§1.5 分頁列）：
/// - candy（B）：白底、無頂線、選中項 `candy` 圓角底（圓角 20）＋墨色圖示與字（900）
/// - storybook（C）：白底、1.5pt `#ECE6DC` 頂線、選中項 `tint` 底（圓角 18）＋`button`
///   圖示＋`text` 字；家長端選中改 `warmGray` 底＋墨色（C-parent）
/// - classic（1.16 手繪 A）：紙色底＋墨色頂線，一行不改
/// 設計稿的「浮動圓角條」與「貼底白條」是分頁列本身的形狀，UIKit 外觀代理改不了
/// （iOS 26 起系統分頁列一律是浮動的 Liquid Glass），留給 §5.1 第 6 批的自訂分頁列。
enum DoodleTabBarStyler {
    /// 小孩端（今天／獎勵／日記／我的）或家長端（總覽…設定）。只有清爽繪本的
    /// 選中色不同：小孩 `tint`＋主題色，家長 `warmGray`＋墨色。
    enum Area { case child, parent }

    @MainActor
    static func apply(area: Area = .child) {
        let appearance: UITabBarAppearance
        if ActiveDoodleTheme.style.isLegacyLook {
            appearance = legacyAppearance()
        } else {
            appearance = styledAppearance(tokens: ActiveDoodleTheme.tokens, area: area)
        }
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

    /// 1.16 手繪 A（手繪塗鴉與經典簡約的色票），逐值不變。
    @MainActor
    private static func legacyAppearance() -> UITabBarAppearance {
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
        return appearance
    }

    /// 1.17 B／C。
    @MainActor
    static func styledAppearance(tokens t: StyleTokens, area: Area) -> UITabBarAppearance {
        let candy = t.style == .candy
        let parent = area == .parent
        let selectedFill: Color = candy ? t.candy : (parent ? t.warmGray : t.tint)
        let selectedIcon: Color = candy || parent ? t.ink : t.button
        let selectedText: Color = candy || parent ? t.ink : t.text

        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor(t.surface)
        if candy {
            appearance.shadowColor = .clear
            appearance.shadowImage = nil
        } else {
            // 1.5pt 頂線（shadowColor 只能畫 1px 髮絲線）。
            appearance.shadowColor = UIColor(t.cardBorder)
            appearance.shadowImage = solidImage(UIColor(t.cardBorder), height: 1.5)
        }
        appearance.selectionIndicatorTintColor = UIColor(selectedFill)
        appearance.selectionIndicatorImage = selectionImage(
            fill: UIColor(selectedFill),
            radius: t.tabItemRadius
        )

        let titleSize: CGFloat = candy ? 13 : 12
        let item = UITabBarItemAppearance()
        item.normal.iconColor = UIColor(t.inkSoft)
        item.selected.iconColor = UIColor(selectedIcon)
        item.normal.titleTextAttributes = [
            .foregroundColor: UIColor(t.inkSoft),
            .font: roundedFont(size: titleSize, weight: .bold)
        ]
        item.selected.titleTextAttributes = [
            .foregroundColor: UIColor(selectedText),
            .font: roundedFont(size: titleSize, weight: .heavy)
        ]
        // 未讀數字徽章用風格自己的危險色（B #C4245B、C #C92F55，白字）。
        let badge = UIColor(t.dangerBadge)
        item.normal.badgeBackgroundColor = badge
        item.selected.badgeBackgroundColor = badge
        appearance.stackedLayoutAppearance = item
        appearance.inlineLayoutAppearance = item
        appearance.compactInlineLayoutAppearance = item
        return appearance
    }

    /// 選中項的圓角底：可伸縮的圓角矩形，四周留 4pt 透明邊（UIKit 把它拉滿整個
    /// 分頁項，留邊才會像設計稿那樣是一塊內縮的圓角色塊）。
    @MainActor
    private static func selectionImage(fill: UIColor, radius: CGFloat) -> UIImage {
        let inset: CGFloat = 4
        let side = (radius + inset) * 2 + 1
        let size = CGSize(width: side, height: side)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            fill.setFill()
            UIBezierPath(
                roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset),
                cornerRadius: radius
            ).fill()
        }
        let cap = radius + inset
        return image
            .resizableImage(withCapInsets: UIEdgeInsets(top: cap, left: cap, bottom: cap, right: cap), resizingMode: .stretch)
            .withRenderingMode(.alwaysOriginal)
    }

    @MainActor
    private static func solidImage(_ color: UIColor, height: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: height)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1, height: height))
        }
    }

    private static func roundedFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
}
