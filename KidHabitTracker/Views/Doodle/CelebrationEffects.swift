import SwiftUI

// MARK: - 慶典特效色（固定不隨調色盤）

/// 慶祝動畫專用色票 — 比 UI token 飽和，深色夜空上才有發光感，
/// 因此「固定不隨調色盤」。色值以設計卡 proposals/celebration-a-fireworks.html
/// 的 PALETTES 常數為準。
enum CelebrationFX {
    /// 手繪描邊墨色（同設計卡 ink；慶典場景固定用色，不吃 theme.ink）
    static let ink = Color(hex: "2A2040")

    /// 金橘系
    static let goldfire = ["FFD93D", "FFB13D", "FF9F5A", "FFE873", "FFC94A"].map { Color(hex: $0) }
    /// 粉紫系
    static let pinkpop = ["FF6B9D", "FF8FD2", "C77DFF", "FFA8CC", "FF5AB8"].map { Color(hex: $0) }
    /// 藍青系
    static let blueneon = ["5AA3FF", "4DD8E6", "66E0A3", "8AB8FF", "3DCFFF"].map { Color(hex: $0) }
    /// 彩虹混色
    static let rainbow = ["FFD93D", "FF6B9D", "5AA3FF", "66E0A3", "C77DFF", "FF9F5A"].map { Color(hex: $0) }

    /// 全完成大秀的夜空遮罩漸層（設計卡 stage 背景）
    static let nightSky = LinearGradient(
        colors: [Color(hex: "3A2E55"), Color(hex: "4A3A66"), Color(hex: "5F4F7B")],
        startPoint: .top, endPoint: .bottom
    )

    /// 折線內插：把 keyframe 對照表 (進度, 值) 轉成任意進度的取值。
    static func piecewise(_ p: Double, _ points: [(Double, Double)]) -> Double {
        guard let first = points.first else { return 0 }
        if p <= first.0 { return first.1 }
        for i in 1..<points.count {
            let (x1, y1) = points[i - 1]
            let (x2, y2) = points[i]
            if p <= x2 {
                let t = (p - x1) / max(x2 - x1, .ulpOfOne)
                return y1 + (y2 - y1) * t
            }
        }
        return points[points.count - 1].1
    }

    /// index 種子的決定性偽隨機（0..<1）— 同 ScatteredStars 的做法，
    /// 讓每一幀重繪都拿到相同的粒子參數。
    static func hash(_ i: Int, _ salt: Int) -> Double {
        let n = (i &* 9301 &+ salt &* 7919 &+ 49297) % 233_280
        return Double(n < 0 ? n + 233_280 : n) / 233_280.0
    }
}

// MARK: - 煙火大秀（今日全部完成）

/// 全完成慶祝的煙火大秀 — TimelineView(.animation) + Canvas 粒子系統。
/// 四發交錯連放循環（彩虹／粉紫／藍青／金橘各一發主色系），每發＝
/// 內圈 12 顆大星＋外圈 14 顆小點（半徑更大、角度錯開），爆開瞬間
/// 中心白色閃光暈，消散前閃爍兩下＋重力下墜漸縮，另有金色發射軌跡。
/// 粒子帶 ink 描邊維持手繪感；持續循環直到使用者關閉 CelebrationView。
struct DoodleFireworksView: View {
    private struct Burst {
        let center: CGPoint   // 相對位置（0–1）
        let radius: CGFloat   // 內圈基準半徑（設計稿 px，依畫面寬縮放）
        let delay: Double     // 循環內起放時刻
        let hues: [Color]
    }

    /// 設計卡 b1–b4 的半徑／延遲／色系；爆點避開中央慶祝卡片
    /// （實機卡片約佔 y 0.34–0.70），主秀在上方、兩發在側、一發在下。
    private static let bursts: [Burst] = [
        Burst(center: CGPoint(x: 0.50, y: 0.16), radius: 58, delay: 0.0, hues: CelebrationFX.rainbow),
        Burst(center: CGPoint(x: 0.17, y: 0.36), radius: 38, delay: 0.5, hues: CelebrationFX.pinkpop),
        Burst(center: CGPoint(x: 0.84, y: 0.28), radius: 42, delay: 1.0, hues: CelebrationFX.blueneon),
        Burst(center: CGPoint(x: 0.60, y: 0.78), radius: 34, delay: 1.5, hues: CelebrationFX.goldfire),
    ]

    private static let cycle: Double = 4.0       // 一輪四發，間隔 0.5s 交錯
    private static let rocketTime: Double = 0.42 // 發射軌跡上升時間
    private static let life: Double = 2.4        // 爆開後粒子生命

    /// 爆開後透明度 keyframes：進場 → 全亮 → 閃爍兩下 → 熄滅（對齊設計卡 boom）
    private static let opacityCurve: [(Double, Double)] = [
        (0.00, 0.0), (0.04, 1.0), (0.42, 1.0), (0.49, 0.45),
        (0.59, 0.95), (0.69, 0.35), (0.80, 0.80), (1.00, 0.0),
    ]
    /// 爆開縮放：竄出放大 → 回穩 → 下墜漸縮
    private static let scaleCurve: [(Double, Double)] = [
        (0.00, 0.25), (0.10, 1.15), (0.32, 1.0), (1.00, 0.45),
    ]

    @State private var startDate = Date()

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSince(startDate)
                let scale = size.width / 260   // 設計稿 → 實機比例
                for burst in Self.bursts {
                    guard t >= burst.delay else { continue }   // 首輪依序點放
                    let phase = (t - burst.delay).truncatingRemainder(dividingBy: Self.cycle)
                    let center = CGPoint(x: burst.center.x * size.width,
                                         y: burst.center.y * size.height)
                    if phase < Self.rocketTime {
                        drawRocket(ctx, size: size, center: center,
                                   progress: phase / Self.rocketTime, scale: scale)
                    } else {
                        let p = (phase - Self.rocketTime) / Self.life
                        guard p < 1 else { continue }
                        drawFlash(ctx, center: center, p: p, scale: scale)
                        drawBurst(ctx, burst: burst, center: center, p: p, scale: scale)
                    }
                }
            }
        }
    }

    /// 發射軌跡：金色小條由畫面底部上升到爆點（ease-out 減速）。
    private func drawRocket(_ ctx: GraphicsContext, size: CGSize, center: CGPoint,
                            progress: Double, scale: CGFloat) {
        let eased = 1 - pow(1 - progress, 2)
        let startY = size.height * 0.99
        let y = startY + (center.y - startY) * CGFloat(eased)
        let opacity = progress < 0.12
            ? progress / 0.12
            : (progress > 0.85 ? (1 - progress) / 0.15 : 1)
        let w = 4.5 * scale
        let h = 13 * scale
        let rect = CGRect(x: center.x - w / 2, y: y - h / 2, width: w, height: h)
        var rctx = ctx
        rctx.opacity = opacity
        let path = Capsule().path(in: rect)
        rctx.fill(path, with: .color(Color(hex: "FFD93D")))
        rctx.stroke(path, with: .color(CelebrationFX.ink), lineWidth: 1.2)
    }

    /// 爆開瞬間的中心白色閃光暈：快速擴散淡出。
    private func drawFlash(_ ctx: GraphicsContext, center: CGPoint, p: Double, scale: CGFloat) {
        let flashSpan = 0.14   // 佔粒子生命的比例（約 0.34s）
        guard p < flashSpan else { return }
        let fp = p / flashSpan
        let radius = (8 + 40 * (1 - pow(1 - fp, 2))) * scale
        var fctx = ctx
        fctx.opacity = (1 - fp) * 0.95
        let rect = CGRect(x: center.x - radius, y: center.y - radius,
                          width: radius * 2, height: radius * 2)
        fctx.fill(
            Circle().path(in: rect),
            with: .radialGradient(
                Gradient(colors: [Color(hex: "FFFDF0"), Color(hex: "FFE9A8").opacity(0.75), .clear]),
                center: center, startRadius: 0, endRadius: radius
            )
        )
    }

    /// 一發煙火的雙圈粒子。
    private func drawBurst(_ ctx: GraphicsContext, burst: Burst, center: CGPoint,
                           p: Double, scale: CGFloat) {
        let opacity = CelebrationFX.piecewise(p, Self.opacityCurve)
        guard opacity > 0.01 else { return }
        let radial = 1 - pow(1 - p, 2.8)                       // 衝出後減速
        let fall = 34 * scale * CGFloat(p * p)                 // 重力下墜
        let sizeMul = CelebrationFX.piecewise(p, Self.scaleCurve)

        // 內圈：12 顆大星
        drawRing(ctx, hues: burst.hues, center: center, count: 12,
                 baseRadius: burst.radius, particleSize: 15, angleOffset: 0,
                 isStar: true, radial: radial, fall: fall,
                 opacity: opacity, sizeMul: sizeMul, p: p, scale: scale, salt: 1)
        // 外圈：14 顆小點（半徑更大、角度錯開）
        drawRing(ctx, hues: burst.hues, center: center, count: 14,
                 baseRadius: burst.radius + 30, particleSize: 9, angleOffset: 13,
                 isStar: false, radial: radial, fall: fall,
                 opacity: opacity, sizeMul: sizeMul, p: p, scale: scale, salt: 2)
    }

    private func drawRing(_ ctx: GraphicsContext, hues: [Color], center: CGPoint,
                          count: Int, baseRadius: CGFloat, particleSize: CGFloat,
                          angleOffset: Double, isStar: Bool, radial: Double,
                          fall: CGFloat, opacity: Double, sizeMul: Double,
                          p: Double, scale: CGFloat, salt: Int) {
        for i in 0..<count {
            let angle = (Double(i) / Double(count)) * 360 + angleOffset
            let rad = angle * .pi / 180
            let jitter = CGFloat(i % 3) * 7                    // 半徑抖動（設計卡 (i%3)*7）
            let dist = (baseRadius + jitter) * scale * CGFloat(radial)
            let x = center.x + CGFloat(cos(rad)) * dist
            let y = center.y + CGFloat(sin(rad)) * dist + fall
            let s = particleSize * scale * CGFloat(sizeMul)
            guard s > 0.5 else { continue }
            var pctx = ctx
            pctx.translateBy(x: x, y: y)
            pctx.opacity = opacity
            let rect = CGRect(x: -s / 2, y: -s / 2, width: s, height: s)
            if isStar {
                let spinDir: Double = i.isMultiple(of: 2) ? 1 : -1
                let spin = spinDir * (120 + CelebrationFX.hash(i, salt) * 240) * p
                pctx.rotate(by: .degrees(angle + spin))        // 灑落旋轉
                let path = StarShape(points: 5, innerRatio: 0.45).path(in: rect)
                pctx.fill(path, with: .color(hues[i % hues.count]))
                pctx.stroke(path, with: .color(CelebrationFX.ink),
                            style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            } else {
                let path = Circle().path(in: rect)
                pctx.fill(path, with: .color(hues[i % hues.count]))
                pctx.stroke(path, with: .color(CelebrationFX.ink), lineWidth: 1.2)
            }
        }
    }
}

// MARK: - 星星噴泉入帳（單一任務完成）

/// 一次星星噴泉的參數。座標由呼叫端（TodayView 的 overlay）解析成
/// overlay 本地座標後傳給 StarFountain。
struct FountainEvent: Identifiable, Equatable {
    let id: UUID
    /// 噴出點錨定的任務卡 id（overlay 端用 anchor preference 解析位置）
    let taskID: UUID
    let points: Int
    let startDate: Date
}

/// 單一任務完成的「星星噴泉入帳」：
/// - 從被打勾的任務卡位置噴出 9 顆多彩小星星（pastel hues＋ink 描邊、
///   拋物線灑落旋轉、漸消）。
/// - 任務點數顆「半透明金星」（opacity 0.55）沿弧線飛向星星數顯示處 —
///   半透明＝誠實表達「提交待審、家長核可才入帳」。
/// 總長約 1.4 秒、不擋任何操作、絕不彈窗。
/// Reduce Motion：退化為星星淡入淡出（不做拋物線與飛行）。
struct StarFountain: View {
    let event: FountainEvent
    /// 噴出點（overlay 本地座標，任務卡勾勾附近）
    let origin: CGPoint
    /// 飛入點（overlay 本地座標，小孩端頂部星星數顯示處）
    let target: CGPoint
    /// 金星到達 → 計數器彈跳＋浮出「+N ⭐️ 待確認」
    var onGoldStarArrived: (() -> Void)?
    /// 動畫結束 → 呼叫端移除 event
    var onFinished: (() -> Void)?

    @Environment(\.doodleTheme) private var theme

    private static let burstLife: Double = 1.15   // 噴泉小星生命
    private static let goldDelay: Double = 0.16   // 第一顆金星起飛延遲
    private static let goldStagger: Double = 0.12 // 多顆金星的間隔
    private static let goldFlight: Double = 0.85  // 金星飛行時間
    /// 第一顆金星到達的時刻（計數器彈跳／浮字時點）
    static let arrivalTime: Double = goldDelay + goldFlight

    private var goldCount: Int { min(max(event.points, 1), 5) }
    private var totalDuration: Double {
        max(Self.burstLife,
            Self.goldDelay + Double(goldCount - 1) * Self.goldStagger + Self.goldFlight) + 0.15
    }
    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    /// 噴泉小星的 pastel hues（app 共用 pastel，各調色盤同值）
    private var pastelHues: [Color] {
        [theme.red, theme.orange, theme.yellow, theme.lime,
         theme.blue, theme.purple, theme.pink]
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { ctx, _ in
                let t = timeline.date.timeIntervalSince(event.startDate)
                if reduceMotion {
                    drawReducedMotion(ctx, t: t)
                } else {
                    drawBurstStars(ctx, t: t)
                    drawGoldStars(ctx, t: t)
                }
            }
        }
        .allowsHitTesting(false)
        .task {
            try? await Task.sleep(for: .seconds(Self.arrivalTime))
            onGoldStarArrived?()
            let remaining = totalDuration - Self.arrivalTime + 0.1
            try? await Task.sleep(for: .seconds(remaining))
            onFinished?()
        }
    }

    /// 多彩小星星拋物線噴灑。
    private func drawBurstStars(_ ctx: GraphicsContext, t: Double) {
        guard t >= 0, t < Self.burstLife else { return }
        let hues = pastelHues
        let q = t / Self.burstLife
        let opacity = q < 0.07 ? q / 0.07 : (q > 0.68 ? max(0, (1 - q) / 0.32) : 1)
        for i in 0..<9 {
            let h1 = CelebrationFX.hash(i, 11)
            let h2 = CelebrationFX.hash(i, 23)
            let h3 = CelebrationFX.hash(i, 37)
            let angle = (-90.0 + (h1 - 0.5) * 116) * .pi / 180  // 向上 ±58°
            let speed = 225 + h2 * 130
            let x = origin.x + CGFloat(cos(angle) * speed * t)
            let y = origin.y + CGFloat(sin(angle) * speed * t + 0.5 * 640 * t * t)
            let s = CGFloat(11 + h3 * 6) * CGFloat(1 - 0.4 * q)
            let spin = (i.isMultiple(of: 2) ? 1.0 : -1.0) * (200 + h1 * 260) * t
            var pctx = ctx
            pctx.translateBy(x: x, y: y)
            pctx.rotate(by: .degrees(spin))
            pctx.opacity = opacity
            let rect = CGRect(x: -s / 2, y: -s / 2, width: s, height: s)
            let path = StarShape(points: 5, innerRatio: 0.45).path(in: rect)
            pctx.fill(path, with: .color(hues[i % hues.count]))
            pctx.stroke(path, with: .color(theme.ink),
                        style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
    }

    /// 半透明金星沿弧線飛向星星數顯示處（點數顆，依序起飛）。
    private func drawGoldStars(_ ctx: GraphicsContext, t: Double) {
        for i in 0..<goldCount {
            let start = Self.goldDelay + Double(i) * Self.goldStagger
            let p = (t - start) / Self.goldFlight
            guard p >= 0, p < 1 else { continue }
            // ease-in-out
            let e = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
            let controlX = (origin.x + target.x) / 2 + CGFloat(i - 1) * 14
            let control = CGPoint(x: controlX, y: min(origin.y, target.y) - 110)

            func point(at u: Double) -> CGPoint {
                let mu = 1 - u
                let x = mu * mu * Double(origin.x) + 2 * mu * u * Double(control.x)
                    + u * u * Double(target.x)
                let y = mu * mu * Double(origin.y) + 2 * mu * u * Double(control.y)
                    + u * u * Double(target.y)
                return CGPoint(x: x, y: y)
            }

            // 小拖尾：兩枚遞減殘影
            for (ghostLag, ghostAlpha) in [(0.10, 0.10), (0.05, 0.20)] {
                let gu = e - ghostLag
                guard gu > 0 else { continue }
                drawGoldStar(ctx, at: point(at: gu), size: 20,
                             opacity: 0.55 * ghostAlpha, rotation: p * 300)
            }
            // 本體：opacity 0.55 的半透明金星
            drawGoldStar(ctx, at: point(at: e), size: 26,
                         opacity: 0.55, rotation: p * 300)
        }
    }

    private func drawGoldStar(_ ctx: GraphicsContext, at pos: CGPoint, size: CGFloat,
                              opacity: Double, rotation: Double) {
        var gctx = ctx
        gctx.translateBy(x: pos.x, y: pos.y)
        gctx.rotate(by: .degrees(rotation))
        gctx.opacity = opacity
        let rect = CGRect(x: -size / 2, y: -size / 2, width: size, height: size)
        let path = StarShape(points: 5, innerRatio: 0.45).path(in: rect)
        gctx.fill(path, with: .color(Color(hex: "FFD93D")))
        gctx.stroke(path, with: .color(theme.ink),
                    style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
    }

    /// Reduce Motion 退化：origin 周圍星星淡入淡出，不做拋物線與飛行。
    private func drawReducedMotion(_ ctx: GraphicsContext, t: Double) {
        let duration = 1.3
        guard t >= 0, t < duration else { return }
        let q = t / duration
        let opacity = q < 0.18 ? q / 0.18 : (q > 0.7 ? max(0, (1 - q) / 0.3) : 1)
        let hues = pastelHues
        for i in 0..<5 {
            let angle = (Double(i) / 5 * 360 - 90) * .pi / 180
            let pos = CGPoint(x: origin.x + CGFloat(cos(angle)) * 34,
                              y: origin.y + CGFloat(sin(angle)) * 34)
            var pctx = ctx
            pctx.translateBy(x: pos.x, y: pos.y)
            pctx.opacity = opacity
            let s: CGFloat = 13
            let rect = CGRect(x: -s / 2, y: -s / 2, width: s, height: s)
            let path = StarShape(points: 5, innerRatio: 0.45).path(in: rect)
            pctx.fill(path, with: .color(hues[i % hues.count]))
            pctx.stroke(path, with: .color(theme.ink),
                        style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        // 中央半透明金星（不飛行，原地示意入帳）
        drawGoldStar(ctx, at: origin, size: 24, opacity: opacity * 0.55, rotation: 0)
    }
}

// MARK: - 「+N ⭐️ 待確認」浮字

/// 金星到達星星數顯示處時浮出的小字 — 「待確認」＝提交待審、
/// 家長核可才入帳。向上浮動漸出；Reduce Motion 時只做淡入淡出。
///
/// 1.17 雙風格（DESIGN_1.17_STYLES.md §5.2「全畫面找不到墨色硬陰影」）：
/// candy／storybook 走平面畫法——去掉墨色 1.5pt 框與 radius 0 的硬陰影，
/// 改風格字型＋柔影。語意是「等爸媽確認」，所以色票沿用今天頁
/// 「審核中…」徽章（`TodayView.swift:938-948`）：B 白膠囊＋墨字、
/// C `#FFF4D6` 淡黃膠囊＋`reviewText`。classic 維持 1.16 手繪畫法。
struct PendingStarsFloatLabel: View {
    let text: String
    var onExpired: (() -> Void)?

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @State private var visible = false
    @State private var yOffset: CGFloat = 0

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    private var isStyled: Bool { !visualStyle.isLegacyLook }

    var body: some View {
        label
            .opacity(visible ? 1 : 0)
            .offset(y: yOffset)
            .onAppear {
                if reduceMotion {
                    visible = true
                } else {
                    withAnimation(.easeOut(duration: 0.2)) { visible = true }
                    withAnimation(.easeOut(duration: 1.5)) { yOffset = -24 }
                }
            }
            .task {
                try? await Task.sleep(for: .seconds(1.15))
                withAnimation(.easeIn(duration: 0.4)) { visible = false }
                try? await Task.sleep(for: .seconds(0.5))
                onExpired?()
            }
    }

    @ViewBuilder
    private var label: some View {
        if isStyled {
            let candy = visualStyle == .candy
            Text(text)
                .font(.styleTitle(candy ? 14 : 13))
                .foregroundStyle(candy ? tokens.ink : tokens.reviewText)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(candy ? tokens.surface : Color(hex: "FFF4D6"))
                        .shadow(color: tokens.cardShadowColor,
                                radius: candy ? 8 : 6,
                                y: candy ? 4 : 3)
                )
        } else {
            // 1.16 原樣（經典簡約）。
            Text(text)
                .font(.doodleHandwrite(14))
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(theme.paper)
                        .overlay(Capsule().stroke(theme.ink, lineWidth: 1.5))
                        .shadow(color: theme.ink.opacity(0.3), radius: 0, x: 1.5, y: 2)
                )
        }
    }
}

// MARK: - Previews

#Preview("煙火大秀") {
    ZStack {
        CelebrationFX.nightSky.ignoresSafeArea()
        DoodleFireworksView().ignoresSafeArea()
    }
}

#Preview("星星噴泉") {
    ZStack {
        Color(hex: "FFF0F5").ignoresSafeArea()
        StarFountain(
            event: FountainEvent(id: UUID(), taskID: UUID(), points: 2, startDate: Date()),
            origin: CGPoint(x: 320, y: 500),
            target: CGPoint(x: 330, y: 70)
        )
    }
}
