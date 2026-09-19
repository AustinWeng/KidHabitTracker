import SwiftUI

/// Yellow star chip used across tabs and cards.
struct StarBadge: View {
    var count: Int
    var size: CGFloat = 18

    @Environment(\.doodleTheme) private var theme

    var body: some View {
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
