import SwiftUI

/// Each glyph is printed with a small deterministic rotation — evokes a
/// hand-scrawled caption without needing custom letterform assets.
struct WigglyText: View {
    let text: String
    var font: Font = .doodleScribble(28)
    var color: Color? = nil
    var amplitude: Double = 4.0   // degrees per glyph

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(text.enumerated()), id: \.offset) { pair in
                let jitter = deterministicJitter(for: pair.offset)
                Text(String(pair.element))
                    .font(font)
                    .foregroundStyle(color ?? theme.ink)
                    .rotationEffect(.degrees(jitter))
                    .offset(y: jitter > 0 ? -1 : 1)
            }
        }
    }

    private func deterministicJitter(for index: Int) -> Double {
        // Mulberry-ish pseudo-randoms seeded on index, so identical strings
        // render identically across frames (no reflow on redraw).
        let seed = Double((index &+ 0x9E3779B9) % 17) / 17.0
        return (seed - 0.5) * 2.0 * amplitude
    }
}
