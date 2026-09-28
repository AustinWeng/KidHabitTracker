import SwiftUI
import UIKit

// Parent-area UI style (1.8: 家長介面風格).
//
// Some parents don't want the hand-drawn look ("有些家長不愛套用可愛風"), so
// the parent area — and ONLY the parent area — can switch between:
//   • .doodle  — the hand-drawn 方案 A look (ruled paper, ink cards, Gaegu)
//   • .classic — native iOS: grouped backgrounds, system rows, system fonts
//
// Architecture: the environment key defaults to `.doodle`, and only
// ParentTabView injects a different value. The child screens, the profile
// picker and the celebration effects never see `.classic`, so shared doodle
// components can safely branch on this key without any child-side risk.
// The branching itself lives in the shared component layer
// (ParentDoodleComponents / DoodleCard / DoodleButton …) plus the small
// style-aware helpers below, so the eight parent screens mostly keep their
// existing call sites.
//
// `.classic` keeps the palette's signature hue: components should tint with
// `theme.primary` (already environment-subscribed, so palette switches
// re-render) — semantic colors (appSuccess/appDanger/appSecondary) are
// untouched.

// MARK: - Style model

enum ParentUIStyle: String, CaseIterable, Identifiable {
    case doodle
    case classic

    var id: String { rawValue }

    /// UserDefaults key（1.8–1.16，全域一個值）。1.17 起改為唯讀的遷移來源：
    /// 家長第一次讀 `visualStyle.<ownerID>` 時用它決定經典簡約或清爽繪本
    /// （ThemeManager / VisualStyle.resolveStored）。保留不刪，方便回滾 1.16。
    static let storageKey = "parentUIStyle"

    var displayName: String {
        switch self {
        case .doodle:  return String(localized: "手繪塗鴉")
        case .classic: return String(localized: "經典簡約")
        }
    }

    var emoji: String {
        switch self {
        case .doodle:  return "🎨"
        case .classic: return "⚙️"
        }
    }

    var caption: String {
        switch self {
        case .doodle:  return String(localized: "格線紙與手寫感")
        case .classic: return String(localized: "原生 iOS 樣式")
        }
    }
}

// MARK: - Environment key

private struct ParentUIStyleKey: EnvironmentKey {
    // Default stays .doodle: every view outside ParentTabView's tree
    // (child mode, ProfilePicker, PIN gate, celebrations) reads this
    // default and keeps the hand-drawn look unconditionally.
    static let defaultValue: ParentUIStyle = .doodle
}

extension EnvironmentValues {
    var parentUIStyle: ParentUIStyle {
        get { self[ParentUIStyleKey.self] }
        set { self[ParentUIStyleKey.self] = newValue }
    }
}

// MARK: - Classic system colors (grouped-list conventions)

enum ParentClassicColors {
    /// Page background behind grouped content.
    static var background: Color { Color(.systemGroupedBackground) }
    /// Card / row surface.
    static var surface: Color { Color(.secondarySystemGroupedBackground) }
    /// Input-field fill inside a surface.
    static var fieldFill: Color { Color(.tertiarySystemFill) }
}

// MARK: - Style-aware font spec

/// A doodle font request that can also express its classic (system text
/// style) equivalent. Page call sites migrate mechanically:
/// `.font(.doodleHandwrite(16))` → `.parentFont(.doodleHandwrite(16))`.
struct ParentFontSpec {
    enum Role {
        case display, title, headline, handwrite, body, scribble
    }

    let role: Role
    let size: CGFloat

    // Factory names deliberately mirror the `Font.doodleXxx` helpers so the
    // migration is a one-token change at every call site.
    static func doodleDisplay(_ size: CGFloat = 32) -> ParentFontSpec {
        ParentFontSpec(role: .display, size: size)
    }
    static func doodleTitle(_ size: CGFloat = 22) -> ParentFontSpec {
        ParentFontSpec(role: .title, size: size)
    }
    static func doodleHeadline(_ size: CGFloat = 18) -> ParentFontSpec {
        ParentFontSpec(role: .headline, size: size)
    }
    static func doodleHandwrite(_ size: CGFloat = 18) -> ParentFontSpec {
        ParentFontSpec(role: .handwrite, size: size)
    }
    static func doodleBody(_ size: CGFloat = 16) -> ParentFontSpec {
        ParentFontSpec(role: .body, size: size)
    }
    static func doodleScribble(_ size: CGFloat = 22) -> ParentFontSpec {
        ParentFontSpec(role: .scribble, size: size)
    }

    /// The hand-drawn face — identical to the `Font.doodleXxx` the call site
    /// used before the migration.
    var doodleFont: Font {
        switch role {
        case .display:   return .doodleDisplay(size)
        case .title:     return .doodleTitle(size)
        case .headline:  return .doodleHeadline(size)
        case .handwrite: return .doodleHandwrite(size)
        case .body:      return .doodleBody(size)
        case .scribble:  return .doodleScribble(size)
        }
    }

    /// 1.17 糖果貼紙／清爽繪本的字型（DESIGN_1.17_STYLES.md §2.5）：不再用
    /// Gaegu／Caveat 手寫字，中文一律 SF Rounded heavy／bold，字級照呼叫端給的
    /// 點數、不乘縮放係數（規格沒有定係數；SF Rounded 比手寫字寬，會擠的那幾行
    /// 在呼叫端各自加 lineLimit／minimumScaleFactor）。`style` 目前 B／C 同一組
    /// 字型，保留參數給之後依風格分字級。
    func styleFont(_ style: VisualStyle) -> Font {
        switch role {
        case .display:   return .styleDisplay(size)
        case .title:     return .styleTitle(size)
        case .headline:  return .styleHeadline(size)
        case .handwrite: return .styleBody(size)
        case .body:      return .styleCaption(size)
        case .scribble:  return .styleBody(size)
        }
    }

    /// Native equivalent. Buckets map the doodle point sizes onto system
    /// text styles (Dynamic Type aware) so classic reads like a stock app:
    /// handwritten row titles become `.body`, soft captions `.footnote`, …
    var classicFont: Font {
        switch role {
        case .display:
            if size >= 26 { return .title.bold() }
            if size >= 22 { return .title2.bold() }
            if size >= 18 { return .title3.bold() }
            if size >= 14 { return .headline }
            return .caption.weight(.bold)
        case .title:
            return .headline
        case .headline:
            return .headline
        case .handwrite:
            if size >= 16 { return .body }
            if size >= 13 { return .subheadline }
            return .footnote
        case .body:
            if size >= 14 { return .subheadline }
            if size >= 13 { return .footnote }
            if size >= 12 { return .caption }
            return .caption2
        case .scribble:
            return .subheadline.italic()
        }
    }
}

// MARK: - Style-aware view helpers

extension View {
    /// Style-aware font: hand-drawn face in doodle mode, the mapped system
    /// text style in classic mode.
    func parentFont(_ spec: ParentFontSpec) -> some View {
        modifier(ParentFontModifier(spec: spec))
    }

    /// Primary text color: `theme.ink` in doodle mode, `.primary` in classic.
    func parentInk(_ opacity: Double = 1) -> some View {
        modifier(ParentInkModifier(soft: false, opacity: opacity))
    }

    /// Secondary text color: `theme.inkSoft` in doodle mode, `.secondary`
    /// in classic.
    func parentInkSoft(_ opacity: Double = 1) -> some View {
        modifier(ParentInkModifier(soft: true, opacity: opacity))
    }

    /// Page-level control tint: ink in doodle mode (the hand-drawn accent),
    /// the palette's signature hue in classic mode.
    func parentTint() -> some View {
        modifier(ParentTintModifier())
    }

    /// Navigation-bar background: paper in doodle mode; automatic (system
    /// material) in classic mode.
    func parentToolbarBackground() -> some View {
        modifier(ParentToolbarBackgroundModifier())
    }
}

private struct ParentFontModifier: ViewModifier {
    let spec: ParentFontSpec
    @Environment(\.parentUIStyle) private var style
    /// 1.17：非 classic 家長介面時，依畫面風格選 B／C 字型；visualStyle 走 1.16 手繪 A
    /// （手繪塗鴉，或經典簡約的家長但這個畫面不在 ParentTabView 內）時維持 1.16 手寫字。
    @Environment(\.visualStyle) private var visualStyle

    func body(content: Content) -> some View {
        content.font(font)
    }

    private var font: Font {
        if style == .classic { return spec.classicFont }
        switch visualStyle {
        case .candy, .storybook: return spec.styleFont(visualStyle)
        case .classic, .doodle:  return spec.doodleFont
        }
    }
}

private struct ParentInkModifier: ViewModifier {
    let soft: Bool
    let opacity: Double
    @Environment(\.parentUIStyle) private var style
    @Environment(\.doodleTheme) private var theme

    func body(content: Content) -> some View {
        let color: Color
        if style == .classic {
            color = (soft ? Color.secondary : Color.primary).opacity(opacity)
        } else {
            color = (soft ? theme.inkSoft : theme.ink).opacity(opacity)
        }
        return content.foregroundStyle(color)
    }
}

private struct ParentTintModifier: ViewModifier {
    @Environment(\.parentUIStyle) private var style
    @Environment(\.doodleTheme) private var theme

    func body(content: Content) -> some View {
        content.tint(style == .classic ? theme.primary : theme.ink)
    }
}

private struct ParentToolbarBackgroundModifier: ViewModifier {
    @Environment(\.parentUIStyle) private var style
    @Environment(\.doodleTheme) private var theme

    func body(content: Content) -> some View {
        if style == .classic {
            content.toolbarBackground(.automatic, for: .navigationBar)
        } else {
            content.toolbarBackground(theme.paper, for: .navigationBar)
        }
    }
}

// MARK: - Tab bar styling

/// Parent-side tab bar dispatcher: doodle keeps the ink/paper UIKit polish
/// (shared with the child side), classic restores the stock translucent
/// system bar. Mirrors DoodleTabBarStyler's live-restyle trick so switching
/// styles inside Settings updates the on-screen bar immediately.
///
/// 1.17：`.doodle` 涵蓋糖果貼紙、清爽繪本與 1.16 手繪 A（實際畫法看目前這個人的
/// 風格，`ActiveDoodleTheme.style`）；家長端清爽繪本的選中項是暖灰＋墨色（C-parent），
/// 所以帶 `.parent`。`.classic`（經典簡約）維持系統分頁列，一行不改。
enum ParentTabBarStyler {
    @MainActor
    static func apply(_ style: ParentUIStyle) {
        switch style {
        case .doodle:
            DoodleTabBarStyler.apply(area: .parent)
        case .classic:
            let appearance = UITabBarAppearance()
            appearance.configureWithDefaultBackground()
            UITabBar.appearance().standardAppearance = appearance
            UITabBar.appearance().scrollEdgeAppearance = appearance
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                for window in scene.windows {
                    restyleExistingTabBars(in: window, appearance: appearance)
                }
            }
        }
    }

    @MainActor
    private static func restyleExistingTabBars(in view: UIView, appearance: UITabBarAppearance) {
        if let tabBar = view as? UITabBar {
            tabBar.standardAppearance = appearance
            tabBar.scrollEdgeAppearance = appearance
        }
        for subview in view.subviews {
            restyleExistingTabBars(in: subview, appearance: appearance)
        }
    }
}
