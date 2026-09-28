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

/// 1.17（DESIGN_1.17_STYLES.md §3「DoodleSpeechBubble」）：
/// - candy（B）：白底圓角 20＋藍柔影，尖角是一個旋轉 45° 的小方塊
/// - storybook（C）：白底圓角 18＋1.5pt `#ECE6DC`＋同色邊的尖角
/// - classic：1.16 的墨框＋硬陰影，一行不改
struct DoodleSpeechBubble<Content: View>: View {
    /// Point arrow location: .bottom (default) / .top / .leading / .trailing
    var tailPosition: Alignment = .bottom
    @ViewBuilder var content: () -> Content
    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: the comic bubble is doodle decoration — classic
    /// parent mode renders the content bare.
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if parentStyle == .classic {
            content()
                .padding(.vertical, 4)
        } else if !visualStyle.isLegacyLook {
            styledBody
        } else {
            legacyBody
        }
    }

    // MARK: 1.17 B／C

    private var styledBody: some View {
        let candy = visualStyle == .candy
        let radius: CGFloat = candy ? 20 : 18
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        return content()
            .padding(.horizontal, candy ? 18 : 16)
            .padding(.vertical, candy ? 12 : 10)
            .background(alignment: tailAlignment) {
                // 尖角先畫（在底圖下層），才不會蓋掉圓角卡的描邊。描邊只畫外側
                //兩條邊（開放路徑），不然旋轉方塊的內側兩條線會穿進泡泡裡。
                StyleBubbleTail(tail: tailAlignment)
                    .fill(tokens.surface)
                    .overlay(
                        StyleBubbleTail(tail: tailAlignment).stroke(
                            candy ? Color.clear : tokens.cardBorder,
                            style: StrokeStyle(lineWidth: tokens.cardBorderWidth, lineJoin: .round)
                        )
                    )
                    .frame(width: tailSize.width, height: tailSize.height)
                    .offset(x: tailOffset.width, y: tailOffset.height)
            }
            .background(
                shape
                    .fill(tokens.surface)
                    .shadow(
                        color: tokens.cardShadowColor,
                        radius: candy ? 9 : 6,
                        x: 0,
                        y: candy ? 8 : 4
                    )
            )
            .overlay(
                shape.strokeBorder(
                    candy ? Color.clear : tokens.cardBorder,
                    lineWidth: tokens.cardBorderWidth
                )
            )
    }

    /// 尖角貼在哪一邊（B-picker／C-picker 的星寶對話框是 leading）。
    private var tailAlignment: Alignment {
        switch tailPosition {
        case .top:      return .top
        case .leading:  return .leading
        case .trailing: return .trailing
        default:        return .bottom
        }
    }

    /// 尖角伸出 9pt、貼邊 16pt。
    private var tailSize: CGSize {
        switch tailAlignment {
        case .leading, .trailing: return CGSize(width: 9, height: 16)
        default:                  return CGSize(width: 16, height: 9)
        }
    }

    /// 推到泡泡外面，只留 1pt 重疊把接縫蓋掉。
    private var tailOffset: CGSize {
        switch tailAlignment {
        case .top:      return CGSize(width: 0, height: -8)
        case .leading:  return CGSize(width: -8, height: 0)
        case .trailing: return CGSize(width: 8, height: 0)
        default:        return CGSize(width: 0, height: 8)
        }
    }

    /// 1.16 原樣。
    private var legacyBody: some View {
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

/// 1.17 對話框的尖角：開放路徑的三角形。`fill` 會自動閉合，`stroke` 只畫
/// 外側兩條邊——內側那條留給泡泡本體，接縫才不會出現一條線。
private struct StyleBubbleTail: Shape {
    var tail: Alignment = .bottom

    func path(in rect: CGRect) -> Path {
        var p = Path()
        switch tail {
        case .leading:
            p.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        case .trailing:
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        case .top:
            p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        default:
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
        return p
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

/// 1.17（DESIGN_1.17_STYLES.md §3「DoodlePill」）：
/// - candy（B）：白膠囊（或呼叫端的填色）、無框、墨字 14／700
/// - storybook（C）：暖灰膠囊（或呼叫端的淡色）、無框、次要字 13／700
///   （淡色底上 inkSoft 不到 4.5:1 時改墨色，見 `StyleTokens.softInk(on:)`）
/// - classic：1.8 經典簡約與 1.16 手繪 A 兩條路一行不改
struct DoodlePill: View {
    let label: String
    var icon: String? = nil
    var fill: Color? = nil
    /// nil＝依風格：手繪 A 是 1.16 的 `.doodleHandwrite(14)`，B／C 是 §2.5 的
    /// SF Rounded bold（B 14、C 13）。型別是 `ParentFontSpec`（工廠名和
    /// `Font.doodleXxx` 一樣），呼叫端照舊寫 `.doodleHandwrite(13)`：手繪 A
    /// 拿到同一個 Gaegu，B／C 換成新字型（§2.5：兩種新風格不再用 Gaegu）。
    var font: ParentFontSpec? = nil

    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: classic parent mode drops the ink outline and the
    /// handwritten face — a flat tinted capsule, like a native tag.
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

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
        } else if visualStyle.isLegacyLook {
            // 1.16 手繪 A 原樣。
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.system(size: 12, weight: .bold)) }
                Text(label)
            }
            .font(font?.doodleFont ?? .doodleHandwrite(14))
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(fill ?? theme.paper))
            .overlay(Capsule().stroke(theme.ink, lineWidth: 2))
        } else {
            styledBody
        }
    }

    private var styledBody: some View {
        let candy = visualStyle == .candy
        // C 的「白」膠囊放在白卡／白底上會整個看不見：呼叫端傳白色（舊色票的
        // `theme.paper`／`cream` 在 C 都是白）時改用 C 的中性膠囊色暖灰（§1.5 膠囊）。
        let requested = (!candy && fill.map(isWhite) == true) ? nil : fill
        let background = requested ?? (candy ? tokens.surface : tokens.warmGray)
        // B 一律墨字（§1.1：糖果色上不放 inkSoft）；C 預設暖灰底用次要字（5.23:1）。
        let foreground = candy ? tokens.ink : tokens.softInk(on: background)

        return HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: candy ? 12 : 11, weight: .bold)) }
            Text(label)
        }
        .font(font?.styleFont(visualStyle) ?? .styleCaption(candy ? 14 : 13))
        .foregroundStyle(foreground)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(background))
    }
}

// MARK: - Sticker chip

/// Slightly tilted "sticker" badge — saturated fill, white text, thick ink
/// border, small corner radius and a hard 2×2 mini-shadow. Used for the
/// growth percentile chips (dashboard entry card + growth page).
struct DoodleStickerChip: View {
    let text: String
    /// nil = 依風格自動：經典簡約／手繪 A `theme.primary`、B `candy`、C `tint`。
    var fill: Color? = nil
    /// nil = 依風格自動：經典簡約／手繪 A 白字（1.16 原值）、B 墨色、
    /// C `text`（預設填色）或墨色（呼叫端自己指定填色時）。
    ///
    /// 1.17 改成 optional 的原因：1.16 的預設白字是配「飽和色填色」的，而 1.17
    /// 把 `theme.primary` 重新對應成淡色（`DoodleTheme.swift:171、:201`），白字
    /// 在上面只剩 1.31–1.94:1（storybook 綠 `#BDEBDD` 是最糟的 1.31）。
    var textColor: Color? = nil
    /// degrees, keep within ±1.5 for the subtle hand-placed look
    var tilt: Double = 0
    /// nil＝依風格：手繪 A 是 1.16 的 `.doodleHandwrite(14)`，B／C 是 SF Rounded
    /// bold（B 14、C 13）。和 DoodlePill 一樣用 `ParentFontSpec`，呼叫端的
    /// `.doodleHandwrite(12)` 在手繪 A 維持 Gaegu、在 B／C 換成新字型（§2.5）。
    var font: ParentFontSpec? = nil

    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: classic parent mode flattens the sticker into a
    /// straight tinted capsule — no ink border, no hard shadow, no tilt.
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if parentStyle == .classic {
            classicBody
        } else if visualStyle.isLegacyLook {
            // 經典簡約底下、`parentUIStyle` 沒注入到的路徑（例如獨立 sheet）：
            // 維持 1.16 手繪 A 的畫法，逐像素不變。
            legacyBody
        } else {
            styledBody
        }
    }

    /// 1.8 經典簡約，逐像素不變。
    private var classicBody: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(textColor ?? .white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(fill ?? theme.primary))
    }

    /// 1.16 手繪 A，逐像素不變。
    private var legacyBody: some View {
        Text(text)
            .font(font?.doodleFont ?? .doodleHandwrite(14))
            .foregroundStyle(textColor ?? .white)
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

    /// 1.17 §3：B＝飽和色膠囊＋2pt 白邊＋小柔影、墨字；C＝`tint` 膠囊、無框、
    /// `text` 字。兩者都**沒有**墨框、硬陰影與旋轉（`tilt` 在這裡被忽略）。
    private var styledBody: some View {
        let candy = visualStyle == .candy
        // C 的白色貼紙（呼叫端傳 `theme.paper`，例如約定原因的未選中、成長頁的「—」）
        // 在白卡上看不見，改用 C 的中性膠囊色暖灰；B 的白貼紙有白邊＋柔影，維持白色。
        let whiteOnStorybook = !candy && fill.map(isWhite) == true
        let background = whiteOnStorybook ? tokens.warmGray : (fill ?? (candy ? tokens.candy : tokens.tint))
        // 呼叫端自己指定填色時（theme.lime／gold／tintBorder…）一律回墨色：
        // C 的 `text` 放在那些淡色上只有 3.80–4.38:1，墨色則是 10.0–13.3:1；
        // 預設填色（`tint`）才用 `text`（4.59–5.43:1，符合 §1.3 的 4.5 門檻）。
        let foreground = textColor
            ?? ((candy || fill != nil) ? tokens.ink : tokens.text)

        return Text(text)
            // 1.17 第 2 批：B／C 不再用 Gaegu（第 4 批留下的缺口——數字與英文
            // 還是手寫字，例如成長卡的「身高 P53」）。
            .font(font?.styleFont(visualStyle) ?? .styleCaption(candy ? 14 : 13))
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(background))
            .overlay {
                if candy {
                    Capsule().strokeBorder(Color.white, lineWidth: 2)
                }
            }
            .compositingGroup()
            .shadow(
                color: candy ? tokens.shadowTint.opacity(0.22) : .clear,
                radius: candy ? 4 : 0, x: 0, y: candy ? 3 : 0
            )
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

// MARK: - 1.17 共用小工具

/// 是不是（不透明的）白色。B／C 的 `theme.paper`、`theme.cream` 都是白。
private func isWhite(_ color: Color) -> Bool {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return false }
    return r > 0.995 && g > 0.995 && b > 0.995 && a > 0.995
}
