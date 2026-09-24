import SwiftUI

enum DoodleButtonVariant {
    case primary    // theme.primary fill + ink text
    case secondary  // theme.secondary fill + ink text
    case accent     // theme.pink fill
    case danger     // theme.red fill
    case ghost      // paper fill
    case darkInk    // ink fill + yellow text — the cartoon parent-gate button
}

struct DoodleButtonStyle: ButtonStyle {
    var variant: DoodleButtonVariant = .primary
    var fullWidth: Bool = false
    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: classic parent mode renders a native-looking
    /// filled/tinted button instead of the cartoon face. Defaults to .doodle
    /// outside the parent area, so the child side never changes.
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.isEnabled) private var isEnabled
    /// 1.17 畫面風格：B／C 用新畫法；`.classic`（經典簡約的家長在 ParentTabView
    /// 之外）維持 1.16 手繪 A。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if parentStyle == .classic {
            classicBody(configuration: configuration)
        } else {
            switch visualStyle {
            case .candy:     candyBody(configuration: configuration)
            case .storybook: storybookBody(configuration: configuration)
            case .classic, .doodle: doodleBody(configuration: configuration)
            }
        }
    }

    // MARK: 1.17 B 糖果貼紙

    /// 糖果膠囊＋3pt 白邊＋帶色柔影、墨色字；深色主按鈕＝墨色底＋白字；
    /// 按下改縮放 0.96（不再位移硬陰影）。
    /// 停用（1.17 第 5 批）：實色淡底（分隔線藍）＋次要字、拿掉影子，不再整顆 45% 半透明（§5.2）。
    @ViewBuilder
    private func candyBody(configuration: Configuration) -> some View {
        let (fill, fg, border): (Color, Color, Color) = {
            if !isEnabled { return (tokens.divider, tokens.inkSoft, .white) }
            switch variant {
            case .primary:   return (tokens.candy, tokens.ink, .white)
            case .secondary: return (tokens.yellow, tokens.ink, .white)
            case .accent:    return (theme.pink, tokens.ink, .white)
            case .danger:    return (tokens.dangerFill, tokens.dangerText, .white)
            case .ghost:     return (tokens.surface, tokens.ink, .white)
            case .darkInk:   return (tokens.inkButtonFill, tokens.inkButtonText, .white)
            }
        }()
        let shadow: Color = {
            if !isEnabled { return .clear }
            switch variant {
            case .darkInk: return Color(red: 31 / 255, green: 42 / 255, blue: 68 / 255).opacity(0.22)
            case .ghost:   return tokens.cardShadowColor
            default:       return (fill.candyShadowTint() ?? tokens.shadowTint).opacity(0.30)
            }
        }()
        let shape = RoundedRectangle(cornerRadius: tokens.buttonRadius, style: .continuous)

        configuration.label
            .font(.styleTitle(18))
            .foregroundStyle(fg)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(minHeight: 44)
            .background(
                shape
                    .fill(fill)
                    .shadow(color: shadow, radius: variant == .darkInk ? 10 : 7, x: 0, y: variant == .darkInk ? 10 : 6)
            )
            .overlay(shape.strokeBorder(border, lineWidth: 3))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }

    // MARK: 1.17 C 清爽繪本

    /// 主要＝白底＋2.5pt 按鈕色框＋文字色字；深色主按鈕＝墨色底＋白字；
    /// ghost＝暖灰＋1.5pt 邊；danger＝淡粉＋淡粉邊＋深粉字。按下縮放 0.97。
    /// 停用（1.17 第 5 批）：暖灰實色底＋1.5pt 邊＋次要字、拿掉影子，不再整顆 45% 半透明（§5.2）。
    @ViewBuilder
    private func storybookBody(configuration: Configuration) -> some View {
        let (fill, fg, border, borderWidth): (Color, Color, Color, CGFloat) = {
            if !isEnabled { return (tokens.warmGray, tokens.inkSoft, tokens.cardBorder, 1.5) }
            switch variant {
            case .primary:   return (tokens.surface, tokens.text, tokens.button, 2.5)
            case .secondary: return (tokens.tint, tokens.text, tokens.tintBorder, 1.5)
            // accent 跟主題色走（原本寫死粉色，藍／綠／紫主題會冒出一顆粉按鈕）。
            case .accent:    return (tokens.tint, tokens.text, tokens.tintBorder, 1.5)
            case .danger:    return (tokens.dangerFill, tokens.dangerText, tokens.dangerBorder, 1.5)
            case .ghost:     return (tokens.warmGray, tokens.ink, tokens.cardBorder, 1.5)
            case .darkInk:   return (tokens.inkButtonFill, tokens.inkButtonText, .clear, 0)
            }
        }()
        let shadow: (Color, CGFloat, CGFloat) = {
            if !isEnabled { return (.clear, 0, 0) }
            switch variant {
            case .darkInk: return (Color(red: 43 / 255, green: 36 / 255, blue: 56 / 255).opacity(0.22), 9, 8)
            case .primary: return (tokens.shadowTint.opacity(0.18), 5, 4)
            default:       return (tokens.cardShadowColor, 5, 4)
            }
        }()
        let shape = RoundedRectangle(cornerRadius: tokens.buttonRadius, style: .continuous)

        configuration.label
            .font(.styleTitle(17))
            .foregroundStyle(fg)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(minHeight: 44)
            .background(
                shape
                    .fill(fill)
                    .shadow(color: shadow.0, radius: shadow.1, x: 0, y: shadow.2)
            )
            .overlay(shape.strokeBorder(border, lineWidth: borderWidth))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }

    /// Native equivalent: primary/danger fill with white text
    /// (borderedProminent feel), the rest a tinted surface.
    @ViewBuilder
    private func classicBody(configuration: Configuration) -> some View {
        let (fill, fg): (Color, Color) = {
            switch variant {
            case .primary:   return (theme.primary, .white)
            case .secondary: return (theme.primary.opacity(0.15), theme.primary)
            case .accent:    return (theme.pink, .white)
            case .danger:    return (Color.appDanger, .white)
            case .ghost:     return (ParentClassicColors.fieldFill, .primary)
            case .darkInk:   return (theme.primary, .white)
            }
        }()

        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(fg.opacity(isEnabled ? 1 : 0.4))
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(fill.opacity(isEnabled ? 1 : 0.4))
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }

    /// 1.16 手繪 A 原樣。
    @ViewBuilder
    private func doodleBody(configuration: Configuration) -> some View {
        let (fill, fg, borderColor): (Color, Color, Color) = {
            switch variant {
            case .primary:   return (theme.primary, theme.ink, theme.ink)
            case .secondary: return (theme.secondary, theme.ink, theme.ink)
            case .accent:    return (theme.pink, theme.ink, theme.ink)
            case .danger:    return (theme.red, theme.ink, theme.ink)
            case .ghost:     return (theme.paper, theme.ink, theme.ink)
            case .darkInk:   return (theme.ink, theme.yellow, theme.ink)
            }
        }()

        let pressed = configuration.isPressed
        let dimmed = !isEnabled

        configuration.label
            .font(.doodleDisplay(20))
            .foregroundStyle(fg.opacity(dimmed ? 0.4 : 1.0))
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: DoodleTokens.buttonRadius, style: .continuous)
                    .fill(fill.opacity(dimmed ? 0.4 : 1.0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DoodleTokens.buttonRadius, style: .continuous)
                    .stroke(borderColor, lineWidth: DoodleTokens.borderWidth)
            )
            .background(
                RoundedRectangle(cornerRadius: DoodleTokens.buttonRadius, style: .continuous)
                    .fill(borderColor)
                    .offset(
                        x: pressed ? 0 : DoodleTokens.shadowOffset.width,
                        y: pressed ? 0 : DoodleTokens.shadowOffset.height
                    )
            )
            .offset(
                x: pressed ? DoodleTokens.shadowOffset.width : 0,
                y: pressed ? DoodleTokens.shadowOffset.height : 0
            )
            .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

extension ButtonStyle where Self == DoodleButtonStyle {
    static func doodle(
        _ variant: DoodleButtonVariant = .primary,
        fullWidth: Bool = false
    ) -> DoodleButtonStyle {
        DoodleButtonStyle(variant: variant, fullWidth: fullWidth)
    }
}
