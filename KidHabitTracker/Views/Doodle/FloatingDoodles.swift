import SwiftUI

/// Scattered "paper doodles" drifted across the background — a faded giant
/// star, rotating small stars, and a hand-drawn dot. Non-interactive; purely
/// atmospheric, matching the 點點任務 handwritten feel.
struct FloatingDoodles: View {
    var accent: Color? = nil
    @Environment(\.doodleTheme) private var theme
    @State private var slowSpin: Double = 0

    var body: some View {
        let a = accent ?? theme.yellow

        ZStack {
            // Big faded star, top-right
            StarShape()
                .fill(a.opacity(0.20))
                .frame(width: 180, height: 180)
                .rotationEffect(.degrees(20 + slowSpin * 0.1))
                .offset(x: 120, y: -260)

            // Small pink scribble circle top-left
            Circle()
                .stroke(theme.pink.opacity(0.5), style: StrokeStyle(lineWidth: 3, dash: [4, 4]))
                .frame(width: 70, height: 70)
                .offset(x: -140, y: -220)

            // Rotating tiny star top-middle
            StarShape()
                .fill(theme.blue.opacity(0.35))
                .frame(width: 22, height: 22)
                .offset(x: 40, y: -320)
                .rotationEffect(.degrees(slowSpin), anchor: .center)

            // Mid-right floating heart/dot
            Circle()
                .fill(theme.pink.opacity(0.3))
                .frame(width: 14, height: 14)
                .offset(x: 160, y: 20)

            // Bottom-left scribble line
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addQuadCurve(to: CGPoint(x: 40, y: 10), control: CGPoint(x: 20, y: -10))
                p.addQuadCurve(to: CGPoint(x: 80, y: 0), control: CGPoint(x: 60, y: 20))
            }
            .stroke(theme.green.opacity(0.4), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .frame(width: 80, height: 20)
            .offset(x: -130, y: 240)
        }
        .allowsHitTesting(false)
        // 值綁定動畫（見 MascotView 同處註解）：linear 20s 的 withAnimation
        // transaction 外溢時，會讓同幀進場的頁面內容以 20 秒龜速飄到定位
        // —— 今天頁「進度卡從下方拉上去」的元兇之一。
        .animation(.linear(duration: 20).repeatForever(autoreverses: false), value: slowSpin)
        .onAppear {
            slowSpin = 360
        }
    }
}
