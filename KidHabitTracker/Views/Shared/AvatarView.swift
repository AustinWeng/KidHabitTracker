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

struct StreakBadgeView: View {
    let streak: Int

    var body: some View {
        if streak > 0 {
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
