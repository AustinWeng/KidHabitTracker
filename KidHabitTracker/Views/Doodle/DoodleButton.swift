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
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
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
