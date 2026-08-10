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
    @State private var breath: CGFloat = 1.0

    var body: some View {
        if parentStyle == .classic {
            EmptyView()
        } else {
            mascotBody
        }
    }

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
            .stroke(theme.blue, style: StrokeStyle(lineWidth: size * 0.032, lineCap: .round))
            .frame(width: size * 0.05, height: size * 0.08)
            .offset(x: size * 0.15, y: size * 0.04)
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
            ZStack {
                Circle().fill(theme.ink)
                    .frame(width: size * 0.07, height: size * 0.07)
                Circle().fill(Color.white)
                    .frame(width: size * 0.02, height: size * 0.02)
                    .offset(x: size * 0.015, y: -size * 0.015)
            }
        }
    }

    @ViewBuilder
    private var mouthPath: some View {
        switch mood {
        case .cheer, .excited:
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addQuadCurve(to: CGPoint(x: size * 0.22, y: 0),
                               control: CGPoint(x: size * 0.11, y: size * 0.12))
                p.closeSubpath()
            }
            .fill(theme.red.opacity(0.55))
            .overlay(
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 0))
                    p.addQuadCurve(to: CGPoint(x: size * 0.22, y: 0),
                                   control: CGPoint(x: size * 0.11, y: size * 0.12))
                }
                .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.030, lineCap: .round, lineJoin: .round))
            )
        case .sleep, .thinking, .moodOkay:
            Path { p in
                p.move(to: CGPoint(x: 0, y: size * 0.04))
                p.addLine(to: CGPoint(x: size * 0.22, y: size * 0.04))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.028, lineCap: .round))
        case .listening:
            // 專心聽的 o 嘴（填色小橢圓，置中）
            Ellipse()
                .fill(theme.ink)
                .frame(width: size * 0.075, height: size * 0.095)
                .frame(maxWidth: .infinity)
        case .moodSleepy:
            // 打呵欠的小 o 嘴（比 listening 小一號）
            Ellipse()
                .fill(theme.ink)
                .frame(width: size * 0.065, height: size * 0.08)
                .frame(maxWidth: .infinity)
        case .moodHappy:
            // 心情「開心」：開口向上的深彎微笑（stroke，不填色）
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addQuadCurve(to: CGPoint(x: size * 0.22, y: 0),
                               control: CGPoint(x: size * 0.11, y: size * 0.11))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.032, lineCap: .round))
        case .moodSad, .moodAngry:
            // 下彎嘴（倒 U）：想哭／生氣共用，生氣略淺
            let dip = mood == .moodSad ? size * 0.09 : size * 0.07
            Path { p in
                p.move(to: CGPoint(x: 0, y: size * 0.07))
                p.addQuadCurve(to: CGPoint(x: size * 0.22, y: size * 0.07),
                               control: CGPoint(x: size * 0.11, y: size * 0.07 - dip))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.032, lineCap: .round))
        default:
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addQuadCurve(to: CGPoint(x: size * 0.22, y: 0),
                               control: CGPoint(x: size * 0.11, y: size * 0.08))
            }
            .stroke(theme.ink, style: StrokeStyle(lineWidth: size * 0.030, lineCap: .round))
        }
    }
}

// MARK: - Star Shape

struct StarShape: Shape {
    var points: Int = 5
    var innerRatio: CGFloat = 0.5

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2 * 0.95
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
