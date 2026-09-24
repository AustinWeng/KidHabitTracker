import SwiftUI

/// Yellow star chip used across tabs and cards.
///
/// 1.17（DESIGN_1.17_STYLES.md §3「StarBadge」）：改寫成設計稿頂列的
/// 「星星數膠囊」——B 糖果貼紙＝`#FFE066` 底＋3pt 白邊＋暖黃柔影、Fredoka 20；
/// C 清爽繪本＝白底＋1.5pt `#FBE2A6`＋`#8A5A00` 數字。classic 維持 1.16。
struct StarBadge: View {
    var count: Int
    var size: CGFloat = 18

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        switch visualStyle {
        case .candy:     styledBody(candy: true)
        case .storybook: styledBody(candy: false)
        case .classic, .doodle: legacyBody
        }
    }

    private func styledBody(candy: Bool) -> some View {
        HStack(spacing: 6) {
            StyleStar(size: 22)
            Text("\(count)")
                .font(.styleNumber(20))
                .foregroundStyle(tokens.starPillText)
        }
        .padding(.leading, 10)
        .padding(.trailing, candy ? 16 : 14)
        .frame(height: candy ? 44 : 40)
        .background(
            Capsule()
                .fill(candy ? tokens.yellow : tokens.surface)
                .shadow(
                    color: candy
                        ? Color(red: 230 / 255, green: 170 / 255, blue: 0).opacity(0.30)
                        : tokens.cardShadowColor,
                    radius: candy ? 7 : 5,
                    x: 0,
                    y: candy ? 6 : 4
                )
        )
        .overlay(
            Capsule().strokeBorder(
                candy ? Color.white : Color(hex: "FBE2A6"),
                lineWidth: candy ? 3 : 1.5
            )
        )
        .accessibilityElement()
        .accessibilityLabel(Text("我的星星 \(count) 顆"))
    }

    /// 1.16 原樣。
    private var legacyBody: some View {
        HStack(spacing: 6) {
            Image(systemName: "star.fill")
                .font(.system(size: size, weight: .heavy))
                .foregroundStyle(theme.starIcon)
                .overlay(
                    Image(systemName: "star")
                        .font(.system(size: size, weight: .heavy))
                        .foregroundStyle(theme.ink)
                )
            Text("\(count)")
                .font(.doodleHandwrite(size + 2))
                .foregroundStyle(theme.ink)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule().fill(theme.yellow)
        )
        .overlay(
            Capsule().stroke(theme.ink, lineWidth: DoodleTokens.borderWidth)
        )
        .background(
            Capsule()
                .fill(theme.ink)
                .offset(x: 2, y: 3)
        )
    }
}

/// 1.17 的星星圖示（§1.5「星星」）：B＝`#FFB800` 填＋墨色 1.6pt 外框（黃膠囊上
/// 也分得出來）；C＝`#FFB930` 同色圓角填描；classic＝SF Symbol 的 `star.fill`。
/// 裝飾用，旁邊一定要有數字或文字（C 的星星對白只有 1.72）。
struct StyleStar: View {
    var size: CGFloat = 16

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if visualStyle.isLegacyLook {
            Image(systemName: "star.fill")
                .font(.system(size: size * 0.86))
                .foregroundStyle(theme.starIcon)
                .frame(width: size, height: size)
        } else {
            StarShape()
                .fill(tokens.starFill)
                .overlay(
                    StarShape().stroke(
                        tokens.starStroke,
                        style: StrokeStyle(
                            lineWidth: visualStyle == .candy ? size * 0.10 : size * 0.13,
                            lineJoin: .round
                        )
                    )
                )
                .frame(width: size, height: size)
        }
    }
}
