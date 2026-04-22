import SwiftUI

/// Grid of the four palettes (Pink / Blue / Green / Purple).
/// Tapping a tile writes ThemeManager, which persists **per-child** —
/// 阿倢 can stay on 粉紅 while 沛沛 picks 粉藍.
struct DoodlePaletteSwitcher: View {
    @Bindable private var manager = ThemeManager.shared
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("主題配色")
                .font(.doodleHeadline())
                .foregroundStyle(theme.ink)
                .scribbleUnderline()

            HStack(spacing: 12) {
                ForEach(DoodlePalette.allCases) { palette in
                    tile(palette)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle()
    }

    @ViewBuilder
    private func tile(_ palette: DoodlePalette) -> some View {
        let t = DoodleTheme.forPalette(palette)
        let selected = manager.palette == palette

        Button {
            manager.choose(palette)
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.impactOccurred()
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    // Background preview (bg gradient of this palette)
                    LinearGradient(
                        colors: [t.bgA, t.bgB, t.bgC],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    HStack(spacing: 3) {
                        Circle().fill(t.primary).frame(width: 12, height: 12)
                        Circle().fill(t.secondary).frame(width: 12, height: 12)
                    }
                }
                .frame(width: 62, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(t.ink, lineWidth: selected ? 3.5 : 2)
                )
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(t.ink, theme.yellow)
                            .offset(x: 6, y: -6)
                    }
                }
                .rotationEffect(.degrees(selected ? -3 : 0))

                Text("\(palette.emoji) \(palette.displayName)")
                    .font(.doodleBody(13))
                    .foregroundStyle(theme.ink)
            }
            .padding(6)
        }
        .buttonStyle(.plain)
    }
}
