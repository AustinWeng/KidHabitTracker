import SwiftUI

/// Yellow scribble underline — a short hand-drawn squiggle painted under a
/// label to highlight it. Matches `.underline-scribble` in styles.css.
///
/// 1.17（DESIGN_1.17_STYLES.md §3「ScribbleUnderline」）：
/// - candy（B 糖果貼紙）：黃色 7pt 粗塗痕，**畫在字後面**（左 −4、底 −4）
/// - storybook（C 清爽繪本）：主題 `vivid` 3.5pt 波浪，畫在字下方
/// - classic：1.16 的黃色二次曲線，一行不改
struct ScribbleUnderline: ViewModifier {
    var color: Color? = nil
    var thickness: CGFloat = 5
    @Environment(\.doodleTheme) private var theme
    @Environment(\.styleTokens) private var tokens
    /// 1.8 家長介面風格: the squiggle is pure doodle decoration — classic
    /// parent mode drops it. Defaults to .doodle outside the parent area.
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    func body(content: Content) -> some View {
        if parentStyle == .classic {
            content
        } else {
            switch visualStyle {
            case .candy:     candy(content)
            case .storybook: storybook(content)
            case .classic, .doodle: legacy(content)
            }
        }
    }

    /// B：黃塗痕在字後面（z 序在下），所以用 `.background` 而不是 `.overlay`。
    private func candy(_ content: Content) -> some View {
        content.background(alignment: .bottomLeading) {
            WavyLine(humps: 2)
                .stroke(
                    color ?? tokens.yellow,
                    style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round)
                )
                .frame(height: 14)
                .padding(.leading, -4)
                .padding(.trailing, -6)
                .offset(y: 4)
        }
    }

    /// C：`vivid` 細波浪畫在字下方。
    private func storybook(_ content: Content) -> some View {
        content.overlay(alignment: .bottomLeading) {
            WavyLine(humps: 2)
                .stroke(
                    color ?? tokens.vivid,
                    style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)
                )
                .frame(height: 12)
                .padding(.leading, -2)
                .padding(.trailing, -3)
                .offset(y: 8)
        }
    }

    /// 1.16 原樣。
    private func legacy(_ content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            GeometryReader { geo in
                Path { p in
                    let w = geo.size.width
                    let h: CGFloat = 10
                    p.move(to: CGPoint(x: 2, y: h - 2))
                    p.addQuadCurve(
                        to: CGPoint(x: w / 2, y: h - 6),
                        control: CGPoint(x: w * 0.25, y: h - 10)
                    )
                    p.addQuadCurve(
                        to: CGPoint(x: w - 2, y: h - 2),
                        control: CGPoint(x: w * 0.75, y: h - 0)
                    )
                }
                .stroke((color ?? theme.yellow), style: StrokeStyle(lineWidth: thickness, lineCap: .round))
            }
            .frame(height: 10)
            .offset(y: 6)
        }
    }
}

/// 設計稿兩種風格共用的波浪線（B 的粗塗痕與 C 的細底線都是同一條路徑，
/// 只差線寬與顏色）。`humps` 是上下起伏的次數。
struct WavyLine: Shape {
    var humps: Int = 2

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let midY = rect.midY
        let amplitude = min(rect.height * 0.32, 4)
        let segments = max(1, humps * 2)
        let step = w / CGFloat(segments)

        path.move(to: CGPoint(x: 0, y: midY + amplitude * 0.4))
        for i in 0..<segments {
            let x0 = step * CGFloat(i)
            let x1 = x0 + step
            let up = i.isMultiple(of: 2)
            let endY = midY + (up ? -amplitude : amplitude) * 0.4
            path.addCurve(
                to: CGPoint(x: x1, y: endY),
                control1: CGPoint(x: x0 + step * 0.35, y: midY + (up ? -amplitude : amplitude)),
                control2: CGPoint(x: x0 + step * 0.65, y: midY + (up ? -amplitude : amplitude))
            )
        }
        return path
    }
}

extension View {
    func scribbleUnderline(_ color: Color? = nil, thickness: CGFloat = 5) -> some View {
        modifier(ScribbleUnderline(color: color, thickness: thickness))
    }

    /// 頁面大標 h1 的標記（§2.5、§3「ScribbleUnderline」）：清爽繪本用
    /// `#FFE08A` 螢光筆塊畫在字後面；糖果貼紙與 classic 沿用原本的塗痕／曲線。
    func highlighterMark() -> some View {
        modifier(HighlighterMark())
    }
}

/// C 清爽繪本的螢光筆塊（B-me／C-me 的 h1）。
struct HighlighterMark: ViewModifier {
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.parentUIStyle) private var parentStyle

    func body(content: Content) -> some View {
        if parentStyle == .classic {
            content
        } else if visualStyle == .storybook {
            content.background(alignment: .bottomLeading) {
                HighlighterShape()
                    .fill(Color(hex: "FFE08A"))
                    .frame(height: 20)
                    .padding(.leading, -6)
                    .padding(.trailing, -5)
                    .offset(y: 4)
            }
        } else {
            content.modifier(ScribbleUnderline())
        }
    }
}

/// 螢光筆塗塊：上下緣各一條不平行的曲線，兩端收尖 —— 不是矩形才像手畫的。
struct HighlighterShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: 0.03 * w, y: 0.50 * h))
        p.addCurve(
            to: CGPoint(x: 0.97 * w, y: 0.46 * h),
            control1: CGPoint(x: 0.30 * w, y: 0.18 * h),
            control2: CGPoint(x: 0.72 * w, y: 0.30 * h)
        )
        p.addLine(to: CGPoint(x: 0.94 * w, y: 0.88 * h))
        p.addCurve(
            to: CGPoint(x: 0.06 * w, y: 0.94 * h),
            control1: CGPoint(x: 0.66 * w, y: 0.74 * h),
            control2: CGPoint(x: 0.34 * w, y: 1.02 * h)
        )
        p.closeSubpath()
        return p
    }
}

// MARK: - 1.17 區塊標題（§2.5 h2）

/// 小孩三頁共用的區塊標題：B 21/900＋黃塗痕，C 20/900＋`vivid` 波浪，
/// 右側可帶一句次要說明（C-today「完成就有星星」、C-rewards「爸媽確認後就能兌換」）。
/// classic 走 1.16 的 `doodleDisplay(22)` ＋黃色曲線。
struct StyleSectionHeader: View {
    let title: LocalizedStringKey
    /// 只在清爽繪本顯示的右側次要字（設計稿 B 沒有這一句）。
    var trailing: LocalizedStringKey? = nil

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Text(title)
                .font(font)
                .foregroundStyle(tokens.ink)
                .scribbleUnderline()
            Spacer(minLength: 8)
            if let trailing, visualStyle == .storybook {
                Text(trailing)
                    .font(.styleCaption(13))
                    .foregroundStyle(tokens.inkSoft)
            }
        }
        .padding(.top, 4)
    }

    private var font: Font {
        switch visualStyle {
        case .candy:     return .styleHeadline(21)
        case .storybook: return .styleHeadline(20)
        case .classic, .doodle: return .doodleDisplay(22)
        }
    }
}
