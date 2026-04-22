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
    func doodleCardStyle(
        background: Color? = nil,
        tilt: Double = 0,
        cornerRadius: CGFloat = DoodleTokens.cardRadius,
        shadowLarge: Bool = false
    ) -> some View {
        modifier(DoodleCardModifier(
            background: background,
            tilt: tilt,
            cornerRadius: cornerRadius,
            shadowLarge: shadowLarge
        ))
    }
}

private struct DoodleCardModifier: ViewModifier {
    var background: Color?
    var tilt: Double
    var cornerRadius: CGFloat
    var shadowLarge: Bool

    @Environment(\.doodleTheme) private var theme

    func body(content: Content) -> some View {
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
