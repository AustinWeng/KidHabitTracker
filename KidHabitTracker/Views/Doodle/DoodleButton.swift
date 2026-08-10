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

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if parentStyle == .classic {
            classicBody(configuration: configuration)
        } else {
            doodleBody(configuration: configuration)
        }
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
