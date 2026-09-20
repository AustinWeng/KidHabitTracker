import SwiftUI

/// Hand-drawn-feeling progress ring: thick ink backdrop + accent arc with
/// rounded caps, plus a soft halo that pulses as you approach 100%.
///
/// 1.17（DESIGN_1.17_STYLES.md §3「DoodleProgressRing」）：
/// - candy（B）：白色圓盤上畫 `ringTrack`＋`ringStrong` 環，中央 Fredoka 百分比＋「今日」
/// - storybook（C）：無圓盤、無墨線，`track`＋`vivid` 環
/// - classic：1.16 的墨色軌道＋黃環＋墨色細線，一行不改
struct DoodleProgressRing: View {
    var progress: Double     // 0…1
    var size: CGFloat = 140
    var lineWidth: CGFloat = 14
    var accent: Color? = nil
    /// B 的白色圓盤（進度卡放在糖果色卡上時要，白卡上就不用）。
    var disc: Bool = false

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { visualStyle != .classic }

    var body: some View {
        let clamped = max(0, min(1, progress))
        let fill = accent ?? (isStyled ? tokens.ringStrong : theme.yellow)

        ZStack {
            if isStyled && disc {
                Circle()
                    .fill(tokens.surface)
                    .frame(width: size, height: size)
            }

            Circle()
                .stroke(isStyled ? tokens.ringTrack : theme.ink.opacity(0.15),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .padding(isStyled ? lineWidth / 2 : 0)

            Circle()
                .trim(from: 0, to: clamped)
                .stroke(fill, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .padding(isStyled ? lineWidth / 2 : 0)
                .rotationEffect(.degrees(-90))
                .shadow(color: fill.opacity(clamped >= 1.0 ? 0.7 : 0), radius: 12)

            Circle()
                .trim(from: 0, to: clamped)
                .stroke(theme.ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .padding(isStyled ? lineWidth / 2 : 0)
                .rotationEffect(.degrees(-90))
                .opacity(isStyled ? 0 : 0.7)

            VStack(spacing: isStyled ? 0 : 2) {
                Text("\(Int(clamped * 100))%")
                    .font(isStyled
                          ? .styleNumber(min(size * 0.25, 26))
                          : .doodleDisplay(min(size * 0.28, 38)))
                Text("今日")
                    .font(isStyled
                          ? .styleCaption(min(size * 0.155, 14))
                          : .doodleBody(min(size * 0.13, 16)))
                    .foregroundStyle(isStyled ? tokens.inkSoft : theme.inkSoft)
            }
            .foregroundStyle(theme.ink)
        }
        .frame(width: size, height: size)
    }
}
