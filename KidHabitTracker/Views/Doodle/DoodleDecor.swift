import SwiftUI

// MARK: - Ruled-paper background

/// Horizontal "notebook lines" printed faintly over the paper color —
/// evokes the ruled-paper feel of the web prototype.
struct RuledPaperBackground: View {
    var lineColor: Color? = nil
    var spacing: CGFloat = 28
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let color = lineColor ?? theme.blue.opacity(0.25)
                var y: CGFloat = spacing
                while y < size.height {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    ctx.stroke(path, with: .color(color), lineWidth: 1)
                    y += spacing
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Scattered stars

/// Small multi-colored stars scattered across the page. Deterministic so
/// they don't jump around on redraw.
struct ScatteredStars: View {
    var count: Int = 9
    @Environment(\.doodleTheme) private var theme
    @State private var slowSpin: Double = 0

    private struct Sprinkle: Identifiable {
        let id: Int
        let x: CGFloat
        let y: CGFloat
        let size: CGFloat
        let hue: Int
        let tilt: Double
        let spin: Bool
    }

    private var sprinkles: [Sprinkle] {
        (0..<count).map { i in
            let r1 = Double((i &* 9301 &+ 49297) % 233_280) / 233_280.0
            let r2 = Double((i &* 7919 &+ 1729) % 104_729) / 104_729.0
            let r3 = Double((i &* 104_729 &+ 2003) % 1299_709) / 1299_709.0
            return Sprinkle(
                id: i,
                x: CGFloat(r1),
                y: CGFloat(r2),
                size: CGFloat(12 + r3 * 18),
                hue: i % 5,
                tilt: (r1 - 0.5) * 40,
                spin: (i % 3 == 0)
            )
        }
    }

    private func color(for hue: Int) -> Color {
        switch hue {
        case 0: return theme.primary
        case 1: return theme.secondary
        case 2: return theme.purple
        case 3: return theme.pink
        default: return theme.yellow
        }
    }

    var body: some View {
        GeometryReader { geo in
            ForEach(sprinkles) { s in
                StarShape()
                    .fill(color(for: s.hue).opacity(0.65))
                    .overlay(
                        StarShape().stroke(theme.ink.opacity(0.6), lineWidth: 1.5)
                    )
                    .frame(width: s.size, height: s.size)
                    .rotationEffect(.degrees(s.tilt + (s.spin ? slowSpin : 0)))
                    .position(x: s.x * geo.size.width, y: s.y * geo.size.height)
            }
        }
        .allowsHitTesting(false)
        // 值綁定動畫（見 MascotView 同處註解）：避免 withAnimation
        // transaction 污染同幀的頁面進場佈局、避免重複 appear 疊動畫。
        .animation(.linear(duration: 18).repeatForever(autoreverses: false), value: slowSpin)
        .onAppear {
            slowSpin = 360
        }
    }
}

// MARK: - Cloud

private struct CloudShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        // Start bottom-left
        p.move(to: CGPoint(x: w * 0.06, y: h * 0.88))
        // Left bump
        p.addQuadCurve(
            to: CGPoint(x: w * 0.26, y: h * 0.30),
            control: CGPoint(x: w * -0.05, y: h * 0.55)
        )
        // Up to small top-left bump
        p.addQuadCurve(
            to: CGPoint(x: w * 0.45, y: h * 0.18),
            control: CGPoint(x: w * 0.30, y: h * -0.05)
        )
        // Big middle bump
        p.addQuadCurve(
            to: CGPoint(x: w * 0.72, y: h * 0.22),
            control: CGPoint(x: w * 0.60, y: h * -0.06)
        )
        // Right bump
        p.addQuadCurve(
            to: CGPoint(x: w * 0.94, y: h * 0.48),
            control: CGPoint(x: w * 0.98, y: h * 0.10)
        )
        // Down right side
        p.addQuadCurve(
            to: CGPoint(x: w * 0.82, y: h * 0.92),
            control: CGPoint(x: w * 1.00, y: h * 0.90)
        )
        // Close along the bottom (slight wave)
        p.addQuadCurve(
            to: CGPoint(x: w * 0.06, y: h * 0.88),
            control: CGPoint(x: w * 0.45, y: h * 1.05)
        )
        p.closeSubpath()
        return p
    }
}

struct DoodleCloud: View {
    var size: CGFloat = 100
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        CloudShape()
            .fill(Color.white)
            .overlay(
                CloudShape().stroke(theme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            )
            .frame(width: size, height: size * 0.65)
    }
}

// MARK: - Rainbow (pastel, hand-drawn)

struct DoodleRainbow: View {
    var size: CGFloat = 180

    // Softer pastel bands to match the design handoff
    private let bands: [Color] = [
        Color(hex: "F8A5A5"),
        Color(hex: "F5C89C"),
        Color(hex: "F7E6A0"),
        Color(hex: "C8E6B0"),
        Color(hex: "B8D4F0"),
        Color(hex: "D4BFED")
    ]

    var body: some View {
        ZStack {
            ForEach(Array(bands.enumerated()), id: \.offset) { pair in
                Circle()
                    .trim(from: 0.5, to: 1.0)
                    .stroke(pair.element, style: StrokeStyle(lineWidth: size * 0.042, lineCap: .round))
                    .rotationEffect(.degrees(180))
                    .frame(
                        width: size - CGFloat(pair.offset) * size * 0.08,
                        height: size - CGFloat(pair.offset) * size * 0.08
                    )
            }
        }
        .frame(width: size, height: size / 2)
    }
}

// MARK: - Sun

private struct SunRaysShape: Shape {
    var count: Int = 8
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let innerR = min(rect.width, rect.height) * 0.32
        let outerR = min(rect.width, rect.height) * 0.48
        for i in 0..<count {
            let ang = (Double(i) / Double(count)) * 2 * .pi
            let ix = center.x + CGFloat(cos(ang)) * innerR
            let iy = center.y + CGFloat(sin(ang)) * innerR
            let ox = center.x + CGFloat(cos(ang)) * outerR
            let oy = center.y + CGFloat(sin(ang)) * outerR
            p.move(to: CGPoint(x: ix, y: iy))
            p.addLine(to: CGPoint(x: ox, y: oy))
        }
        return p
    }
}

struct DoodleSun: View {
    var size: CGFloat = 80
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        ZStack {
            // Rays behind body
            SunRaysShape(count: 8)
                .stroke(theme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))

            // Body
            Circle()
                .fill(Color(hex: "FFD93D"))
                .frame(width: size * 0.55, height: size * 0.55)
                .overlay(
                    Circle().stroke(theme.ink, lineWidth: 3)
                        .frame(width: size * 0.55, height: size * 0.55)
                )

            // Face — two dot eyes + smile
            VStack(spacing: size * 0.04) {
                HStack(spacing: size * 0.10) {
                    Circle().fill(theme.ink).frame(width: size * 0.045, height: size * 0.045)
                    Circle().fill(theme.ink).frame(width: size * 0.045, height: size * 0.045)
                }
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 0))
                    p.addQuadCurve(
                        to: CGPoint(x: size * 0.15, y: 0),
                        control: CGPoint(x: size * 0.075, y: size * 0.07)
                    )
                }
                .stroke(theme.ink, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .frame(width: size * 0.15, height: size * 0.08)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Speech bubble

struct DoodleSpeechBubble<Content: View>: View {
    /// Point arrow location: .bottom (default) / .top / .leading / .trailing
    var tailPosition: Alignment = .bottom
    @ViewBuilder var content: () -> Content
    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: the comic bubble is doodle decoration — classic
    /// parent mode renders the content bare.
    @Environment(\.parentUIStyle) private var parentStyle

    var body: some View {
        if parentStyle == .classic {
            content()
                .padding(.vertical, 4)
        } else {
            content()
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(
                    BubbleShape(tail: tailPosition)
                        .fill(Color.white)
                        .overlay(
                            BubbleShape(tail: tailPosition)
                                .stroke(theme.ink, lineWidth: 3)
                        )
                        .background(
                            BubbleShape(tail: tailPosition)
                                .fill(theme.ink)
                                .offset(x: 2, y: 3)
                        )
                )
        }
    }
}

private struct BubbleShape: Shape {
    var tail: Alignment = .bottom
    private let radius: CGFloat = 18
    private let tailSize: CGFloat = 12

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = radius
        p.addRoundedRect(in: rect, cornerSize: CGSize(width: r, height: r))

        // Tail
        if tail == .bottom {
            let mid = rect.midX
            var t = Path()
            t.move(to: CGPoint(x: mid - tailSize, y: rect.maxY))
            t.addLine(to: CGPoint(x: mid, y: rect.maxY + tailSize))
            t.addLine(to: CGPoint(x: mid + tailSize, y: rect.maxY))
            t.closeSubpath()
            p.addPath(t)
        }
        return p
    }
}

// MARK: - Pill badge

struct DoodlePill: View {
    let label: String
    var icon: String? = nil
    var fill: Color? = nil
    var font: Font = .doodleHandwrite(14)

    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: classic parent mode drops the ink outline and the
    /// handwritten face — a flat tinted capsule, like a native tag.
    @Environment(\.parentUIStyle) private var parentStyle

    var body: some View {
        if parentStyle == .classic {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.system(size: 12, weight: .semibold)) }
                Text(label)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(fill ?? ParentClassicColors.fieldFill))
        } else {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.system(size: 12, weight: .bold)) }
                Text(label)
            }
            .font(font)
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(fill ?? theme.paper))
            .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
        }
    }
}

// MARK: - Sticker chip

/// Slightly tilted "sticker" badge — saturated fill, white text, thick ink
/// border, small corner radius and a hard 2×2 mini-shadow. Used for the
/// growth percentile chips (dashboard entry card + growth page).
struct DoodleStickerChip: View {
    let text: String
    /// nil = theme.primary
    var fill: Color? = nil
    var textColor: Color = .white
    /// degrees, keep within ±1.5 for the subtle hand-placed look
    var tilt: Double = 0
    var font: Font = .doodleHandwrite(14)

    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: classic parent mode flattens the sticker into a
    /// straight tinted capsule — no ink border, no hard shadow, no tilt.
    @Environment(\.parentUIStyle) private var parentStyle

    var body: some View {
        if parentStyle == .classic {
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(textColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(fill ?? theme.primary))
        } else {
            Text(text)
                .font(font)
                .foregroundStyle(textColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(fill ?? theme.primary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(theme.ink, lineWidth: 2.5)
                )
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(theme.ink)
                        .offset(x: 2, y: 2)
                )
                .rotationEffect(.degrees(tilt))
        }
    }
}

// MARK: - Dashed star ring (for avatars)

struct DashedStarRing: View {
    var size: CGFloat = 160
    var rotationPeriod: Double = 24   // seconds per full turn
    @Environment(\.doodleTheme) private var theme
    @State private var spin: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(theme.ink.opacity(0.55),
                        style: StrokeStyle(lineWidth: 2, dash: [4, 5]))
                .frame(width: size, height: size)

            ForEach(0..<4) { i in
                let rad = (Double(i) * 90 - 45) * .pi / 180
                let hue = [theme.primary, theme.secondary, theme.purple, theme.pink][i % 4]
                StarShape()
                    .fill(hue)
                    .overlay(StarShape().stroke(theme.ink, lineWidth: 1.3))
                    .frame(width: 16, height: 16)
                    .offset(x: CGFloat(cos(rad)) * size / 2,
                            y: CGFloat(sin(rad)) * size / 2)
            }
        }
        // 動畫只套在旋轉上（iOS 17 animation(_:body:)）。以前用 .animation(_:value:) 會把同一次更新裡的
        // 位移也變成無限重複動畫：1.17「誰在使用？」量到寬度後重排卡片，星環就一直在舊位置和新位置
        // 之間飄（iPad 與小螢幕單張一排時明顯）。
        .animation(.linear(duration: rotationPeriod).repeatForever(autoreverses: false)) { content in
            content.rotationEffect(.degrees(spin))
        }
        .onAppear {
            spin = 360
        }
    }
}
