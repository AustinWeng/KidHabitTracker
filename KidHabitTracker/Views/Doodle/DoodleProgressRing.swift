import SwiftUI

/// Hand-drawn-feeling progress ring: thick ink backdrop + accent arc with
/// rounded caps, plus a soft halo that pulses as you approach 100%.
struct DoodleProgressRing: View {
    var progress: Double     // 0…1
    var size: CGFloat = 140
    var lineWidth: CGFloat = 14
    var accent: Color? = nil

    @Environment(\.doodleTheme) private var theme
    /// 1.17 最小改動（完整的白圓盤／分段條屬第 3 批）：B／C 的環改用主題色
    /// （B `ringTrack`＋`ringStrong`、C `track`＋`vivid`），拿掉墨色細線，
    /// 讓小孩換主題色時今天頁看得出差別。classic 維持 1.16。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { visualStyle != .classic }

    var body: some View {
        let clamped = max(0, min(1, progress))
        let fill = accent ?? (isStyled ? tokens.ringStrong : theme.yellow)

        ZStack {
            Circle()
                .stroke(isStyled ? tokens.ringTrack : theme.ink.opacity(0.15),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))

            Circle()
                .trim(from: 0, to: clamped)
                .stroke(fill, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: fill.opacity(clamped >= 1.0 ? 0.7 : 0), radius: 12)

            Circle()
                .trim(from: 0, to: clamped)
                .stroke(theme.ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(isStyled ? 0 : 0.7)

            VStack(spacing: 2) {
                Text("\(Int(clamped * 100))%")
                    .font(.doodleDisplay(min(size * 0.28, 38)))
                Text("今日")
                    .font(.doodleBody(min(size * 0.13, 16)))
                    .foregroundStyle(theme.inkSoft)
            }
            .foregroundStyle(theme.ink)
        }
        .frame(width: size, height: size)
    }
}
