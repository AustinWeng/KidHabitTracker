import SwiftUI

/// Doodle mascot — a hand-drawn yellow star with a little face. This matches
/// the "星寶" character in the web prototype (mascot.jsx).
///
/// 1.11 語音日記新增 6 款臉譜（diary-page.html 的 SVG 表情翻成既有繪法）：
/// `.listening`（錄音頁陪聽：o 嘴，歪頭由呼叫端旋轉）＋心情 5 款
/// `.moodHappy`（笑彎眼）/`.moodOkay`（平嘴）/`.moodSad`（下彎+淚）/
/// `.moodAngry`（斜眉）/`.moodSleepy`（閉眼+z）——心情選擇器與清單角標共用
/// （DiaryMood.mascotMood 映射）。
enum MascotMood {
    case happy, cheer, excited, sleep, wink, thinking
    case listening
    case moodHappy, moodOkay, moodSad, moodAngry, moodSleepy
}

///
/// 1.17（DESIGN_1.17_STYLES.md §3「MascotView」，設計稿 B-today／B-picker、C-today／C-picker）：
/// - candy（B）：`#FFE066` 本體＋白色粗外描邊（size×0.07）＋暖黃柔影、墨色眼、粉臉頰 `#FF9EC4`
/// - storybook（C）：`#FFC83D` 本體＋同色圓角粗描邊（size×0.12）、沒有墨線、臉頰 `#FF8FA8` 70%
/// - classic：1.16 的黃星＋墨色描線＋高光，一行不改
/// B 的 −6°～−8° 旋轉由呼叫端決定（今天頁、選人頁已依風格加），元件本身不轉。
/// B／C 的星寶固定用設計稿的黃，`accent` 只在 classic 生效。
struct MascotView: View {
    var mood: MascotMood = .happy
    var size: CGFloat = 80
    var accent: Color? = nil
    var breathing: Bool = true

    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: the mascot is pure doodle decoration — classic
    /// parent mode hides it entirely (the growth page's summary/empty cards).
    /// Defaults to .doodle outside the parent area, so the child side keeps
    /// 星寶 everywhere.
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @State private var breath: CGFloat = 1.0

    var body: some View {
        if parentStyle == .classic {
            EmptyView()
        } else if !visualStyle.isLegacyLook {
            styledBody
        } else {
            mascotBody
        }
    }

    /// 臉的位置與大小（以 size 為單位）。classic 是 1.16 的原值；B／C 由設計稿的
    /// SVG 換算（B viewBox 100、C viewBox 120，中心為星星中心）。
    private var face: MascotFace {
        switch visualStyle {
        case .candy:     return .candy
        case .storybook: return .storybook
        case .classic, .doodle: return .legacy
        }
    }

    // MARK: 1.17 B／C

    private var styledBody: some View {
        let candy = visualStyle == .candy
        let f = face
        let star = StarShape(points: 5, innerRatio: f.innerRatio, outerRatio: f.outerRatio)
        let bodyColor = candy ? Color(hex: "FFE066") : Color(hex: "FFC83D")

        return ZStack {
            // 本體：B 白色外描邊＋暖黃柔影；C 同色圓角粗描邊（把星角磨圓）。
            star
                .fill(bodyColor)
                .overlay(
                    star.stroke(
                        candy ? Color.white : bodyColor,
                        style: StrokeStyle(lineWidth: size * f.outlineWidth, lineJoin: .round)
                    )
                )
                .compositingGroup()
                .shadow(
                    color: candy ? Color(red: 230 / 255, green: 170 / 255, blue: 0).opacity(0.35) : .clear,
                    radius: size * 0.06, x: 0, y: size * 0.075
                )

            if !candy {
                // C-picker 的左上高光（白 70%）。
                Path { p in
                    p.move(to: CGPoint(x: size * 0.30, y: size * 0.283))
                    p.addQuadCurve(
                        to: CGPoint(x: size * 0.417, y: size * 0.25),
                        control: CGPoint(x: size * 0.35, y: size * 0.233)
                    )
                }
                .stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: size * 0.033, lineCap: .round))
            }

            faceLayers(f)
        }
        .frame(width: size, height: size)
        .scaleEffect(breath)
        // 見 mascotBody 的註解：值綁定動畫只作用在這顆星上。
        .animation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true), value: breath)
        .onAppear {
            guard breathing else { return }
            breath = 1.04
        }
    }

    /// 臉頰、眼睛、嘴巴與心情加筆（B／C 共用，位置由 `face` 決定）。
    @ViewBuilder
    private func faceLayers(_ f: MascotFace) -> some View {
        let cheek = visualStyle == .candy ? Color(hex: "FF9EC4") : Color(hex: "FF8FA8").opacity(0.7)

        HStack(spacing: size * f.cheekSpacing) {
            Ellipse().fill(cheek)
                .frame(width: size * f.cheekWidth, height: size * f.cheekHeight)
            Ellipse().fill(cheek)
                .frame(width: size * f.cheekWidth, height: size * f.cheekHeight)
        }
        .offset(y: size * f.cheekY)

        HStack(spacing: size * f.eyeSpacing) {
            eye(left: true)
            eye(left: false)
        }
        .offset(y: size * f.eyeY)

        mouthPath
            .frame(width: size * 0.22 * f.mouthScale, height: size * 0.12 * f.mouthScale)
            .offset(y: size * f.mouthY)

        extraFaceDecor
    }

    // MARK: 1.16 手繪 A

    @ViewBuilder
    private var mascotBody: some View {
        let fillColor = accent ?? theme.yellow

        ZStack {
            // Star body
            StarShape(points: 5, innerRatio: 0.48)
                .fill(fillColor)
                .overlay(
                    StarShape(points: 5, innerRatio: 0.48)
                        .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.045, lineJoin: .round))
                )
                .overlay(alignment: .topLeading) {
                    // Highlight shine at upper-left
                    Path { p in
                        p.move(to: CGPoint(x: size * 0.32, y: size * 0.26))
                        p.addQuadCurve(
                            to: CGPoint(x: size * 0.46, y: size * 0.22),
                            control: CGPoint(x: size * 0.38, y: size * 0.18)
                        )
                    }
                    .stroke(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: size * 0.035, lineCap: .round))
                }

            // Cheeks
            HStack(spacing: size * 0.30) {
                Ellipse().fill(theme.pink.opacity(0.7))
                    .frame(width: size * 0.12, height: size * 0.07)
                Ellipse().fill(theme.pink.opacity(0.7))
                    .frame(width: size * 0.12, height: size * 0.07)
            }
            .offset(y: size * 0.10)

            // Eyes
            HStack(spacing: size * 0.18) {
                eye(left: true)
                eye(left: false)
            }
            .offset(y: -size * 0.02)

            // Mouth
            mouthPath
                .frame(width: size * 0.22, height: size * 0.12)
                .offset(y: size * 0.12)

            // 1.11 心情臉譜的加筆：想哭的淚滴／想睡的 z
            extraFaceDecor
        }
        .frame(width: size, height: size)
        .scaleEffect(breath)
        // 呼吸動畫用「值綁定」而非 onAppear + withAnimation：
        // withAnimation 是全域 transaction，會把同一幀的頁面首次佈局
        // （navbar/tab bar 定位）一起捲進 2.8s 曲線 —— 進場內容慢慢飄移；
        // 且每次重新 appear 都疊一層常駐動畫，切換越多越卡。
        // 值綁定的動畫只作用在這顆星的 scaleEffect 上。
        .animation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true), value: breath)
        .onAppear {
            guard breathing else { return }
            breath = 1.04
        }
    }

    /// 想哭的淚滴（右眼外側，theme.blue）／想睡的「z」——設計卡的加筆。
    @ViewBuilder
    private var extraFaceDecor: some View {
        switch mood {
        case .moodSad:
            // 右眼外側滑下的一滴淚（stroke 弧、藍色）
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addQuadCurve(
                    to: CGPoint(x: size * 0.01, y: size * 0.07),
                    control: CGPoint(x: size * 0.035, y: size * 0.04)
                )
            }
            // C 的 `theme.blue` 是極淡的描邊色，淚滴改用 C 的鮮明藍。
            .stroke(visualStyle == .storybook ? Color(hex: "3D8BFF") : theme.blue,
                    style: StrokeStyle(lineWidth: size * 0.032, lineCap: .round))
            .frame(width: size * 0.05, height: size * 0.08)
            .offset(x: size * face.tearX, y: size * 0.04)
        case .moodSleepy:
            Text(verbatim: "z")
                .font(.system(size: size * 0.16, weight: .bold, design: .rounded))
                .foregroundStyle(theme.ink)
                .rotationEffect(.degrees(12))
                .offset(x: size * 0.22, y: -size * 0.14)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func eye(left: Bool) -> some View {
        switch mood {
        case .sleep, .moodSleepy:
            // Downward arc (closed eye)
            Path { p in
                p.move(to: CGPoint(x: 0, y: size * 0.025))
                p.addQuadCurve(to: CGPoint(x: size * 0.08, y: size * 0.025),
                               control: CGPoint(x: size * 0.04, y: size * 0.055))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.035, lineCap: .round))
            .frame(width: size * 0.08, height: size * 0.05)
        case .wink where left:
            Path { p in
                p.move(to: CGPoint(x: 0, y: size * 0.025))
                p.addQuadCurve(to: CGPoint(x: size * 0.08, y: size * 0.025),
                               control: CGPoint(x: size * 0.04, y: size * 0.055))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.035, lineCap: .round))
            .frame(width: size * 0.08, height: size * 0.05)
        case .excited:
            // Crossed sparkle eyes
            ZStack {
                Rectangle().fill(theme.ink).frame(width: size * 0.06, height: size * 0.018)
                Rectangle().fill(theme.ink).frame(width: size * 0.018, height: size * 0.06)
            }
        case .cheer, .moodHappy:
            // Upward arc (smiling eyes) — 心情「開心」的笑彎眼
            Path { p in
                p.move(to: CGPoint(x: 0, y: size * 0.04))
                p.addQuadCurve(to: CGPoint(x: size * 0.08, y: size * 0.04),
                               control: CGPoint(x: size * 0.04, y: 0))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.035, lineCap: .round))
            .frame(width: size * 0.08, height: size * 0.05)
        case .moodAngry:
            // 斜眉眼（往鼻樑斜下的短線）：left = ＼、right = ／
            Path { p in
                if left {
                    p.move(to: CGPoint(x: 0, y: 0))
                    p.addLine(to: CGPoint(x: size * 0.08, y: size * 0.035))
                } else {
                    p.move(to: CGPoint(x: size * 0.08, y: 0))
                    p.addLine(to: CGPoint(x: 0, y: size * 0.035))
                }
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.035, lineCap: .round))
            .frame(width: size * 0.08, height: size * 0.05)
        default:
            if visualStyle.isLegacyLook {
                ZStack {
                    Circle().fill(theme.ink)
                        .frame(width: size * 0.07, height: size * 0.07)
                    Circle().fill(Color.white)
                        .frame(width: size * 0.02, height: size * 0.02)
                        .offset(x: size * 0.015, y: -size * 0.015)
                }
            } else {
                // B／C：設計稿的橢圓眼（B rx4 ry5／100、C r4.5／120）＋小高光。
                let f = face
                ZStack {
                    Ellipse().fill(theme.ink)
                        .frame(width: size * f.eyeWidth, height: size * f.eyeHeight)
                    Circle().fill(Color.white)
                        .frame(width: size * 0.024, height: size * 0.024)
                        .offset(x: size * 0.012, y: -size * 0.016)
                }
            }
        }
    }

    @ViewBuilder
    private var mouthPath: some View {
        // classic 的 mouthScale／strokeScale 都是 1，數值和 1.16 一模一樣；
        // B／C 的嘴比 1.16 小（設計稿 B 寬 14／100、C 寬 14／120）。
        let s = size * face.mouthScale
        let k = face.strokeScale
        switch mood {
        case .cheer, .excited:
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addQuadCurve(to: CGPoint(x: s * 0.22, y: 0),
                               control: CGPoint(x: s * 0.11, y: s * 0.12))
                p.closeSubpath()
            }
            .fill(theme.red.opacity(0.55))
            .overlay(
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 0))
                    p.addQuadCurve(to: CGPoint(x: s * 0.22, y: 0),
                                   control: CGPoint(x: s * 0.11, y: s * 0.12))
                }
                .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.030 * k, lineCap: .round, lineJoin: .round))
            )
        case .sleep, .thinking, .moodOkay:
            Path { p in
                p.move(to: CGPoint(x: 0, y: s * 0.04))
                p.addLine(to: CGPoint(x: s * 0.22, y: s * 0.04))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.028 * k, lineCap: .round))
        case .listening:
            // 專心聽的 o 嘴（填色小橢圓，置中）
            Ellipse()
                .fill(theme.ink)
                .frame(width: s * 0.075, height: s * 0.095)
                .frame(maxWidth: .infinity)
        case .moodSleepy:
            // 打呵欠的小 o 嘴（比 listening 小一號）
            Ellipse()
                .fill(theme.ink)
                .frame(width: s * 0.065, height: s * 0.08)
                .frame(maxWidth: .infinity)
        case .moodHappy:
            // 心情「開心」：開口向上的深彎微笑（stroke，不填色）
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addQuadCurve(to: CGPoint(x: s * 0.22, y: 0),
                               control: CGPoint(x: s * 0.11, y: s * 0.11))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.032 * k, lineCap: .round))
        case .moodSad, .moodAngry:
            // 下彎嘴（倒 U）：想哭／生氣共用，生氣略淺
            let dip = mood == .moodSad ? s * 0.09 : s * 0.07
            Path { p in
                p.move(to: CGPoint(x: 0, y: s * 0.07))
                p.addQuadCurve(to: CGPoint(x: s * 0.22, y: s * 0.07),
                               control: CGPoint(x: s * 0.11, y: s * 0.07 - dip))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.032 * k, lineCap: .round))
        default:
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addQuadCurve(to: CGPoint(x: s * 0.22, y: 0),
                               control: CGPoint(x: s * 0.11, y: size * face.smileDepth))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.030 * k, lineCap: .round))
        }
    }
}

// MARK: - 星寶的臉（1.17）

/// 臉部各部位的位置與大小，單位是星寶的 size。classic 是 1.16 的原值（逐像素不變）；
/// B／C 由設計稿的 SVG 換算：B（viewBox 100、中心 50,50）眼 (±9, −2) rx4 ry5、臉頰
/// (±17, +8) r5、嘴寬 14、外描邊 7；C（viewBox 120、中心 0,0）眼 (±9, 0) r4.5、臉頰
/// (±18, +9) r5、嘴寬 14、同色描邊 14。
private struct MascotFace {
    /// 本體星形：外頂點半徑（相對半邊長）與內凹點比例。
    let outerRatio: CGFloat
    let innerRatio: CGFloat
    /// B 白色外描邊／C 同色描邊的線寬（× size）。classic 不用（墨線另畫）。
    let outlineWidth: CGFloat
    /// 兩眼之間的間距（HStack spacing）、睜眼的寬高、眼睛的垂直位移。
    let eyeSpacing: CGFloat
    let eyeWidth: CGFloat
    let eyeHeight: CGFloat
    let eyeY: CGFloat
    let cheekSpacing: CGFloat
    let cheekWidth: CGFloat
    let cheekHeight: CGFloat
    let cheekY: CGFloat
    /// 嘴型相對 1.16（寬 0.22）的縮放；線寬另乘 strokeScale。
    let mouthScale: CGFloat
    let mouthY: CGFloat
    let strokeScale: CGFloat
    /// 預設微笑的弧深（二次曲線控制點，× size）。
    let smileDepth: CGFloat
    /// 想哭的淚滴水平位置（右眼外側）。
    let tearX: CGFloat

    static let legacy = MascotFace(
        outerRatio: 0.95, innerRatio: 0.48, outlineWidth: 0,
        eyeSpacing: 0.18, eyeWidth: 0.07, eyeHeight: 0.07, eyeY: -0.02,
        cheekSpacing: 0.30, cheekWidth: 0.12, cheekHeight: 0.07, cheekY: 0.10,
        mouthScale: 1, mouthY: 0.12, strokeScale: 1, smileDepth: 0.08, tearX: 0.15
    )

    static let candy = MascotFace(
        outerRatio: 0.88, innerRatio: 0.59, outlineWidth: 0.07,
        eyeSpacing: 0.10, eyeWidth: 0.08, eyeHeight: 0.10, eyeY: -0.02,
        cheekSpacing: 0.24, cheekWidth: 0.10, cheekHeight: 0.10, cheekY: 0.08,
        mouthScale: 0.14 / 0.22, mouthY: 0.108, strokeScale: 0.035 / 0.030, smileDepth: 0.08, tearX: 0.115
    )

    static let storybook = MascotFace(
        outerRatio: 0.833, innerRatio: 0.40, outlineWidth: 0.117,
        eyeSpacing: 0.075, eyeWidth: 0.075, eyeHeight: 0.075, eyeY: 0,
        cheekSpacing: 0.217, cheekWidth: 0.083, cheekHeight: 0.083, cheekY: 0.075,
        mouthScale: 0.117 / 0.22, mouthY: 0.107, strokeScale: 1, smileDepth: 0.058, tearX: 0.10
    )
}

// MARK: - Star Shape

struct StarShape: Shape {
    var points: Int = 5
    var innerRatio: CGFloat = 0.5
    /// 外頂點半徑相對半邊長的比例（1.17 星寶 B／C 用設計稿的比例；其他呼叫端維持 0.95）。
    var outerRatio: CGFloat = 0.95

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2 * outerRatio
        let inner = outer * innerRatio
        let totalPoints = points * 2

        for i in 0..<totalPoints {
            let angle = (.pi / Double(points)) * Double(i) - .pi / 2
            let r = i.isMultiple(of: 2) ? outer : inner
            let x = center.x + CGFloat(cos(angle)) * r
            let y = center.y + CGFloat(sin(angle)) * r
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        path.closeSubpath()
        return path
    }
}
