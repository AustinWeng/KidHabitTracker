import SwiftUI

/// Rounded card with 3pt ink border + hard offset shadow and optional
/// micro-rotation — the signature "doodle" container from the design handoff.
///
/// 1.17 依 `\.visualStyle` 分支（DESIGN_1.17_STYLES.md §3）：
/// - candy（B 糖果貼紙）：填色（預設白）＋4pt 白邊＋帶色柔影，忽略 `tilt`
/// - storybook（C 清爽繪本）：白底（或傳入的淡色）＋1.5pt #ECE6DC＋中性柔影，忽略 `tilt`
/// - classic：1.16 的手繪 A 畫法，一行不改
struct DoodleCard<Content: View>: View {
    var background: Color? = nil
    var tilt: Double = 0          // degrees, typically -2.5…2.5（B／C 忽略）
    /// nil＝依風格的預設圓角（classic 22、B 24、C 22；shadowLarge 時 B 28、C 24）。
    var cornerRadius: CGFloat? = nil
    var shadowLarge: Bool = false
    /// B／C 專用：覆寫描邊色（例如 C 已完成卡用主題 `tintBorder`）。classic 忽略。
    var border: Color? = nil
    /// B／C 專用：不加柔影（C 的已完成／審核中列）。classic 忽略。
    var flat: Bool = false
    /// B／C 專用：描邊改虛線（C 的審核中卡、B 獎勵卡的等待膠囊）。classic 忽略。
    var borderDash: Bool = false
    @ViewBuilder var content: () -> Content

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        switch visualStyle {
        case .candy, .storybook:
            content()
                .modifier(StyledCardModifier(
                    style: visualStyle,
                    tokens: tokens,
                    background: background,
                    cornerRadius: cornerRadius,
                    shadowLarge: shadowLarge,
                    border: border,
                    flat: flat,
                    borderDash: borderDash
                ))
        case .classic, .doodle:
            legacyBody
        }
    }

    /// 1.16 原樣。
    private var legacyBody: some View {
        let fill = background ?? theme.paper
        let offset = shadowLarge ? DoodleTokens.shadowOffsetLg : DoodleTokens.shadowOffset
        let radius = cornerRadius ?? DoodleTokens.cardRadius

        return content()
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(theme.ink, lineWidth: DoodleTokens.borderWidth)
            )
            .background(
                // Hard ink shadow — a solid offset duplicate of the shape.
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(theme.ink)
                    .offset(x: offset.width, y: offset.height)
            )
            .rotationEffect(.degrees(tilt))
    }
}

/// Modifier variant — wrap any view with doodle-card styling without an extra
/// container. Handy when the original view already defines its own padding.
extension View {
    /// `classicBackground`: what the card should look like in classic parent
    /// mode (1.8 家長介面風格). nil = the neutral grouped surface — pass a
    /// hue only when the doodle background carries semantics (warning
    /// banners, danger cards) that classic must keep.
    ///
    /// `cornerRadius` nil＝依風格的預設圓角；`border`／`flat` 只影響 1.17 的
    /// 糖果貼紙／清爽繪本（見 DoodleCard）。
    func doodleCardStyle(
        background: Color? = nil,
        tilt: Double = 0,
        cornerRadius: CGFloat? = nil,
        shadowLarge: Bool = false,
        classicBackground: Color? = nil,
        border: Color? = nil,
        flat: Bool = false,
        borderDash: Bool = false
    ) -> some View {
        modifier(DoodleCardModifier(
            background: background,
            tilt: tilt,
            cornerRadius: cornerRadius,
            shadowLarge: shadowLarge,
            classicBackground: classicBackground,
            border: border,
            flat: flat,
            borderDash: borderDash
        ))
    }
}

private struct DoodleCardCompactShadowKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// true＝B／C 卡片用貼身小柔影（`doodleListRow` 在 List 列裡注入）。classic 不讀。
    var doodleCardCompactShadow: Bool {
        get { self[DoodleCardCompactShadowKey.self] }
        set { self[DoodleCardCompactShadowKey.self] = newValue }
    }
}

extension View {
    /// 1.16 的墨色硬陰影是「實心偏移複製」，畫在卡片外面，所以每個呼叫端都要
    /// 在右／下補 `DoodleTokens.shadowOffset` 的 padding 讓影子不被裁掉。
    /// 1.17 的糖果貼紙／清爽繪本改用柔影（畫在卡片底圖上、不佔版面），補位
    /// padding 會變成右下多出 3／5pt 的空白，所以只在 classic 保留。
    ///
    /// 經典簡約的家長（`parentUIStyle == .classic`）照舊補位——那條路要和 1.16
    /// 逐像素一致（§5.2）。
    func doodleShadowOffsetPadding(large: Bool = false) -> some View {
        modifier(DoodleShadowOffsetPadding(large: large))
    }
}

private struct DoodleShadowOffsetPadding: ViewModifier {
    let large: Bool

    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    func body(content: Content) -> some View {
        if parentStyle == .classic || visualStyle.isLegacyLook {
            let offset = large ? DoodleTokens.shadowOffsetLg : DoodleTokens.shadowOffset
            content
                .padding(.trailing, offset.width)
                .padding(.bottom, offset.height)
        } else {
            content
        }
    }
}

private struct DoodleCardModifier: ViewModifier {
    var background: Color?
    var tilt: Double
    var cornerRadius: CGFloat?
    var shadowLarge: Bool
    var classicBackground: Color?
    var border: Color?
    var flat: Bool
    var borderDash: Bool

    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: in classic parent mode the doodle card flattens to
    /// a native grouped surface — no ink border, no hard shadow, no tilt.
    /// Defaults to .doodle everywhere outside the parent area.
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    func body(content: Content) -> some View {
        if parentStyle == .classic {
            content
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(classicBackground ?? ParentClassicColors.surface)
                )
        } else if !visualStyle.isLegacyLook {
            content
                .modifier(StyledCardModifier(
                    style: visualStyle,
                    tokens: tokens,
                    background: background,
                    cornerRadius: cornerRadius,
                    shadowLarge: shadowLarge,
                    border: border,
                    flat: flat,
                    borderDash: borderDash
                ))
        } else {
            // 1.16 手繪 A（經典簡約的家長在 ParentTabView 之外的畫面）。
            let fill = background ?? theme.paper
            let offset = shadowLarge ? DoodleTokens.shadowOffsetLg : DoodleTokens.shadowOffset
            let radius = cornerRadius ?? DoodleTokens.cardRadius

            content
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(fill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(theme.ink, lineWidth: DoodleTokens.borderWidth)
                )
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(theme.ink)
                        .offset(x: offset.width, y: offset.height)
                )
                .rotationEffect(.degrees(tilt))
        }
    }
}

// MARK: - 1.17 B／C 卡片

/// 糖果貼紙與清爽繪本共用的卡片畫法（§1.5、§2.2、§2.3）。不旋轉、沒有硬陰影；
/// 柔影只掛在底圖上，半透明填色時文字不會帶影子。
struct StyledCardModifier: ViewModifier {
    let style: VisualStyle
    let tokens: StyleTokens
    var background: Color?
    var cornerRadius: CGFloat?
    var shadowLarge: Bool
    var border: Color?
    var flat: Bool
    var borderDash: Bool = false

    /// 1.17 第 2 批：卡片放在 List 列裡（`doodleListRow` 注入）時改用貼身的小柔影。
    @Environment(\.doodleCardCompactShadow) private var compactShadow

    func body(content: Content) -> some View {
        let radius = cornerRadius ?? (shadowLarge ? tokens.cardRadiusLg : tokens.cardRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = background ?? tokens.surface
        let shadow = shadowSpec(fill: fill)

        content
            .background(
                shape
                    .fill(fill)
                    .shadow(color: shadow.color, radius: shadow.radius, x: 0, y: shadow.y)
            )
            .overlay(
                shape.strokeBorder(
                    border ?? tokens.cardBorder,
                    style: StrokeStyle(
                        lineWidth: tokens.cardBorderWidth,
                        dash: borderDash ? [tokens.cardBorderWidth * 3, tokens.cardBorderWidth * 2.2] : []
                    )
                )
            )
    }

    private func shadowSpec(fill: Color) -> (color: Color, radius: CGFloat, y: CGFloat) {
        if flat { return (.clear, 0, 0) }
        if compactShadow {
            // List 列會把超出列高的影子切成直線；列裡只留約 6pt，影子收成
            // radius 4、y 3（顏色與透明度不變）。
            let full = fullShadowSpec(fill: fill)
            return (full.color, min(full.radius, 4), min(full.y, 3))
        }
        return fullShadowSpec(fill: fill)
    }

    private func fullShadowSpec(fill: Color) -> (color: Color, radius: CGFloat, y: CGFloat) {
        switch style {
        case .candy:
            // 糖果色卡：色取自填色；白卡：rgba(40,120,200,0.14)。
            if background != nil, let tint = fill.candyShadowTint() {
                return shadowLarge
                    ? (tint.opacity(0.30), 10, 10)
                    : (tint.opacity(0.27), 9, 8)
            }
            return shadowLarge
                ? (tokens.cardShadowColor, 10, 10)
                : (tokens.cardShadowColor, tokens.cardShadowRadius, tokens.cardShadowY)
        case .storybook, .classic, .doodle:
            return shadowLarge
                ? (tokens.cardShadowColor, 10, 8)
                : (tokens.cardShadowColor, tokens.cardShadowRadius, tokens.cardShadowY)
        }
    }
}
