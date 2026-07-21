import SwiftUI

/// Rounded card with 3pt ink border + hard offset shadow and optional
/// micro-rotation — the signature "doodle" container from the design handoff.
struct DoodleCard<Content: View>: View {
    var background: Color? = nil
    var tilt: Double = 0          // degrees, typically -2.5…2.5
    var cornerRadius: CGFloat = DoodleTokens.cardRadius
    var shadowLarge: Bool = false
    @ViewBuilder var content: () -> Content

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        let fill = background ?? theme.paper
        let offset = shadowLarge ? DoodleTokens.shadowOffsetLg : DoodleTokens.shadowOffset

        content()
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(theme.ink, lineWidth: DoodleTokens.borderWidth)
            )
            .background(
                // Hard ink shadow — a solid offset duplicate of the shape.
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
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
    func doodleCardStyle(
        background: Color? = nil,
        tilt: Double = 0,
        cornerRadius: CGFloat = DoodleTokens.cardRadius,
        shadowLarge: Bool = false,
        classicBackground: Color? = nil
    ) -> some View {
        modifier(DoodleCardModifier(
            background: background,
            tilt: tilt,
            cornerRadius: cornerRadius,
            shadowLarge: shadowLarge,
            classicBackground: classicBackground
        ))
    }
}

private struct DoodleCardModifier: ViewModifier {
    var background: Color?
    var tilt: Double
    var cornerRadius: CGFloat
    var shadowLarge: Bool
    var classicBackground: Color?

    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: in classic parent mode the doodle card flattens to
    /// a native grouped surface — no ink border, no hard shadow, no tilt.
    /// Defaults to .doodle everywhere outside the parent area.
    @Environment(\.parentUIStyle) private var parentStyle

    func body(content: Content) -> some View {
        if parentStyle == .classic {
            content
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(classicBackground ?? ParentClassicColors.surface)
                )
        } else {
            let fill = background ?? theme.paper
            let offset = shadowLarge ? DoodleTokens.shadowOffsetLg : DoodleTokens.shadowOffset

            content
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(fill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(theme.ink, lineWidth: DoodleTokens.borderWidth)
                )
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(theme.ink)
                        .offset(x: offset.width, y: offset.height)
                )
                .rotationEffect(.degrees(tilt))
        }
    }
}
