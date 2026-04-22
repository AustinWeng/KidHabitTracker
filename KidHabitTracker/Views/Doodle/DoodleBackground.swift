import SwiftUI

/// The three-blob radial background from the web prototype. Paint it behind
/// any scrollable body to set the doodle "paper-on-the-desk" vibe.
struct DoodleBackground: View {
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        ZStack {
            theme.bgBase
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                blob(theme.bgA).offset(x: w * -0.35, y: h * -0.30)
                blob(theme.bgB).offset(x:  w *  0.35, y: h * -0.35)
                blob(theme.bgC).offset(x:  0,          y:  h *  0.35)
            }
        }
        .ignoresSafeArea()
    }

    private func blob(_ color: Color) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [color.opacity(0.9), .clear],
                    center: .center,
                    startRadius: 0,
                    endRadius: 260
                )
            )
            .frame(width: 480, height: 480)
    }
}

extension View {
    /// Convenience — use `.doodleBackground()` on any root view to paint the
    /// textured paper + blob background under it.
    func doodleBackground() -> some View {
        ZStack {
            DoodleBackground()
            self
        }
    }
}

/// DoodleBackground + floating doodle decorations (big faded star, rotating
/// small stars, scribble line). Use at the root of "wow" screens — hero
/// pages like ProfilePicker, Today, Rewards, MyTab.
struct DoodleAtmosphere: View {
    var body: some View {
        ZStack {
            DoodleBackground()
            FloatingDoodles()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
        }
    }
}
