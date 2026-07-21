import SwiftUI

/// Yellow scribble underline — a short hand-drawn squiggle painted under a
/// label to highlight it. Matches `.underline-scribble` in styles.css.
struct ScribbleUnderline: ViewModifier {
    var color: Color? = nil
    var thickness: CGFloat = 5
    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: the squiggle is pure doodle decoration — classic
    /// parent mode drops it. Defaults to .doodle outside the parent area.
    @Environment(\.parentUIStyle) private var parentStyle

    func body(content: Content) -> some View {
        if parentStyle == .classic {
            content
        } else {
            decorated(content)
        }
    }

    private func decorated(_ content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            GeometryReader { geo in
                Path { p in
                    let w = geo.size.width
                    let h: CGFloat = 10
                    p.move(to: CGPoint(x: 2, y: h - 2))
                    p.addQuadCurve(
                        to: CGPoint(x: w / 2, y: h - 6),
                        control: CGPoint(x: w * 0.25, y: h - 10)
                    )
                    p.addQuadCurve(
                        to: CGPoint(x: w - 2, y: h - 2),
                        control: CGPoint(x: w * 0.75, y: h - 0)
                    )
                }
                .stroke((color ?? theme.yellow), style: StrokeStyle(lineWidth: thickness, lineCap: .round))
            }
            .frame(height: 10)
            .offset(y: 6)
        }
    }
}

extension View {
    func scribbleUnderline(_ color: Color? = nil, thickness: CGFloat = 5) -> some View {
        modifier(ScribbleUnderline(color: color, thickness: thickness))
    }
}
