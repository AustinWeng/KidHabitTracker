import SwiftUI

struct AvatarView: View {
    let name: String
    let iconName: String
    let size: CGFloat
    var showLabel: Bool = true
    /// When non-nil, renders the image clipped to the avatar circle instead
    /// of the SF Symbol. Uses UIImage decoding so CloudKit-synced Data works.
    var imageData: Data? = nil

    /// 名字是空的就不留標籤位置：空 Text 仍有 .headline 的行高，加上 VStack
    /// 的 8pt 間距會讓「頭像」在外層 ZStack 裡比幾何中心高一截（星環／外框
    /// 對不準）。呼叫端本來就該傳 showLabel: false，這裡是防呆。
    private var drawsLabel: Bool { showLabel && !name.isEmpty }

    var body: some View {
        VStack(spacing: drawsLabel ? 8 : 0) {
            avatarCircle

            if drawsLabel {
                Text(name)
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }
    }

    @ViewBuilder
    private var avatarCircle: some View {
        if let imageData, let uiImage = UIImage(data: imageData) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .stroke(Color.appPrimary.opacity(0.25), lineWidth: 2)
                )
        } else {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.appPrimary.opacity(0.3), Color.appSecondary.opacity(0.3)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: size, height: size)

                Image(systemName: iconName)
                    .font(.system(size: size * 0.4))
                    .foregroundStyle(Color.appPrimary)
            }
        }
    }
}

struct StarCountView: View {
    let count: Int
    var fontSize: Font = .title2

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "star.fill")
                .foregroundStyle(Color.starGold)
            Text("\(count)")
                .font(fontSize)
                .fontWeight(.bold)
                .foregroundStyle(.primary)
        }
    }
}

/// 今天頁右上的「連續天數」。
///
/// 1.17（DESIGN_1.17_STYLES.md §3.1 TodayView:344）：改成設計稿的方塊——
/// B 糖果貼紙＝58pt 白底圓角 20＋橘柔影；C 清爽繪本＝56×60 白底＋1.5pt
/// `#FFD9C4` 邊＋`#B4471A` 字。classic 維持 1.16 的膠囊。
struct StreakBadgeView: View {
    let streak: Int

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    /// 火焰固定暖橘（§1.3 `streak`），不跟主題色走。
    private static let flame = Color(hex: "FF7A3D")
    private static let storybookInk = Color(hex: "B4471A")
    private static let storybookBorder = Color(hex: "FFD9C4")

    var body: some View {
        if streak > 0 {
            switch visualStyle {
            case .candy:     candyBody
            case .storybook: storybookBody
            case .classic:   legacyBody
            }
        }
    }

    private var candyBody: some View {
        VStack(spacing: 1) {
            HStack(spacing: 2) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Self.flame)
                Text("\(streak)")
                    .font(.styleNumber(22))
                    .foregroundStyle(tokens.ink)
            }
            Text("連續天數")
                .font(.styleCaption(12))
                .foregroundStyle(tokens.inkSoft)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 3)
        }
        .frame(width: 58, height: 58)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(tokens.surface)
                .shadow(
                    color: Color(red: 255 / 255, green: 120 / 255, blue: 60 / 255).opacity(0.22),
                    radius: 7, x: 0, y: 6
                )
        )
        .accessibilityElement()
        .accessibilityLabel(Text("連續 \(streak) 天"))
    }

    private var storybookBody: some View {
        VStack(spacing: 0) {
            Image(systemName: "flame.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Self.flame)
            Text("\(streak)")
                .font(.styleNumber(18))
                .foregroundStyle(Self.storybookInk)
            Text("連續天數")
                .font(.styleCaption(11))
                .foregroundStyle(Self.storybookInk)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 3)
        }
        .frame(width: 56, height: 60)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(tokens.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Self.storybookBorder, lineWidth: 1.5)
        )
        .accessibilityElement()
        .accessibilityLabel(Text("連續 \(streak) 天"))
    }

    /// 1.16 原樣。
    private var legacyBody: some View {
        HStack(spacing: 2) {
            Image(systemName: "flame.fill")
                .foregroundStyle(streak >= 7 ? Color.appDanger : Color.appSecondary)
            Text("\(streak)")
                .font(.subheadline)
                .fontWeight(.semibold)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(Color.appSecondary.opacity(0.15))
        )
    }
}

struct ProgressRingView: View {
    let progress: Double
    let lineWidth: CGFloat
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.appPrimary.opacity(0.2), lineWidth: lineWidth)

            Circle()
                .trim(from: 0, to: progress)
                .stroke(
                    Color.appSuccess,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.5), value: progress)
        }
        .frame(width: size, height: size)
    }
}

#Preview {
    VStack(spacing: 20) {
        AvatarView(name: "阿倢", iconName: "figure.child", size: 80)
        StarCountView(count: 42)
        StreakBadgeView(streak: 5)
        ProgressRingView(progress: 0.6, lineWidth: 8, size: 60)
    }
}
