import SwiftUI

/// The three-blob radial background from the web prototype. Paint it behind
/// any scrollable body to set the doodle "paper-on-the-desk" vibe.
///
/// 1.17：糖果貼紙＝天空藍 #EAF6FF＋固定位置的 6 個小星點；清爽繪本＝白底＋
/// 頂部色帶（`band` 決定用小孩的主題 `hero` 色或家長／選人的暖灰）；
/// `.classic` 維持 1.16 的三團放射漸層。
struct DoodleBackground: View {
    /// 清爽繪本頂部色帶用哪一種顏色、多高（糖果貼紙與 classic 忽略）。
    var band: StyleBackdrop.Band = .warmGray
    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        switch visualStyle {
        case .candy, .storybook:
            StyleBackdrop(band: band)
        case .classic, .doodle:
            legacyBody
        }
    }

    private var legacyBody: some View {
        ZStack {
            theme.bgBase
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                blob(theme.bgA).offset(x: w * -0.35, y: h * -0.30)
                blob(theme.bgB).offset(x:  w *  0.35, y: h * -0.35)
                blob(theme.bgC).offset(x:  0,          y:  h *  0.35)
            }
        }
        .ignoresSafeArea()
    }

    private func blob(_ color: Color) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [color.opacity(0.9), .clear],
                    center: .center,
                    startRadius: 0,
                    endRadius: 260
                )
            )
            .frame(width: 480, height: 480)
    }
}

extension View {
    /// Convenience — use `.doodleBackground()` on any root view to paint the
    /// textured paper + blob background under it.
    func doodleBackground() -> some View {
        ZStack {
            DoodleBackground()
            self
        }
    }
}

/// DoodleBackground + floating doodle decorations (big faded star, rotating
/// small stars, scribble line). Use at the root of "wow" screens — hero
/// pages like ProfilePicker, Today, Rewards, MyTab.
///
/// 1.17：B／C 不要漂浮大星星（§3「DoodleBackground／DoodleAtmosphere」），
/// 只畫靜態背景；這些都是小孩頁，清爽繪本的色帶用主題 `hero` 色。
struct DoodleAtmosphere: View {
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        switch visualStyle {
        case .candy, .storybook:
            StyleBackdrop(band: .hero)
        case .classic, .doodle:
            ZStack {
                DoodleBackground()
                FloatingDoodles()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
            }
        }
    }
}

// MARK: - 1.17 B／C 背景

/// 糖果貼紙與清爽繪本共用的整頁背景。全部靜態、不吃點擊、不做旋轉動畫。
struct StyleBackdrop: View {
    enum Band {
        /// 小孩頁：主題 `hero` 色，高 236（C-today）。
        case hero
        /// 選人畫面：暖灰，高 250。
        case warmGray
        /// 家長頁：暖灰，只包住狀態列＋導覽標題區（高 136）。C-parent 設計稿是 250，
        /// 但 App 的家長頁第一張卡（待處理橫幅）從約 142pt 開始，再高就會切在卡片上。
        /// 沒有導覽列、標題列比 136 高的 sheet（旅行地點卡）改由頁面自己畫跟著內容高度的
        /// 色帶（`band: nil`＋`StyleHeaderBand`），不然固定的下緣會切過區塊標題。
        case parent

        var height: CGFloat {
            switch self {
            case .hero: return 236
            case .warmGray: return 250
            case .parent: return 136
            }
        }
    }

    /// nil＝不畫頂部色帶（清爽繪本只畫白底＋小點；頁面自己畫色帶）。
    var band: Band? = .hero
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        ZStack(alignment: .top) {
            tokens.bg
            if visualStyle == .candy {
                CandySparkles()
            } else {
                if let band {
                    UnevenRoundedRectangle(
                        bottomLeadingRadius: 36,
                        bottomTrailingRadius: 36,
                        style: .continuous
                    )
                    .fill(band == .hero ? tokens.hero : tokens.warmGray)
                    .frame(height: band.height)
                    .frame(maxWidth: .infinity)
                }
                StorybookDots()
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 清爽繪本：畫在內容裡、跟著內容高度的頂部暖灰色帶（給沒有導覽列的 sheet 用）。
///
/// `StyleBackdrop` 的 `.parent` 色帶固定 136pt，高度是照「狀態列＋導覽標題」量的。旅行地點卡
/// 這種沒有導覽列的 sheet，標題列（回憶章 88pt＋地名最多兩行）本身就接近 136，固定的下緣會切過
/// 標題列下面的區塊標題（1.17 商店截圖 03：「當時／Back Then／当時」上半在色帶、下半在白底）。
/// 改把色帶畫在標題列後面：下緣＝標題列底再往下 `bottomInset`，所以地名換行或字級放大時色帶
/// 跟著變高，下一個區塊永遠在色帶外；往上延伸 `topOverscroll` 蓋住 sheet 頂端與往下拉的回彈；
/// 左右各延伸 `horizontalBleed`（＝內容區的左右內距）到 sheet 邊緣。
///
/// 只有清爽繪本（家長端、非經典簡約）才畫：糖果貼紙沒有色帶，經典簡約兩條路維持原樣。
/// 用了這個的頁面，背景要用 `DoodlePaperBackground(showsBand: false)`，不然會有兩條色帶。
struct StyleHeaderBand: ViewModifier {
    var horizontalBleed: CGFloat
    var bottomInset: CGFloat = 16
    var topOverscroll: CGFloat = 600

    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    /// 這個風格組合要不要由內容畫色帶（背景那條同時要關掉）。
    static func isActive(parentStyle: ParentUIStyle, visualStyle: VisualStyle) -> Bool {
        parentStyle != .classic && visualStyle == .storybook
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if Self.isActive(parentStyle: parentStyle, visualStyle: visualStyle) {
            content
                .padding(.bottom, bottomInset)
                .background(alignment: .bottom) {
                    UnevenRoundedRectangle(
                        bottomLeadingRadius: 36,
                        bottomTrailingRadius: 36,
                        style: .continuous
                    )
                    .fill(tokens.warmGray)
                    .padding(.horizontal, -horizontalBleed)
                    .padding(.top, -topOverscroll)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
        } else {
            content
        }
    }
}

/// 裝飾點的共同規則：只放在左右 24pt 內的邊緣，而且 y ≥ 180（從螢幕最上緣算，
/// 背景是 ignoresSafeArea 畫的）——避開狀態列（最高 62pt）與導覽大標題區，
/// 不會壓到「家長管理台」這類標題或貼著狀態列。

/// B 糖果貼紙的散落裝飾：2 顆白描邊五角星＋4 個小圓點（B-today 的配色）。
struct CandySparkles: View {
    private struct Dot {
        /// `fromTrailing` 為 true 時 x 從右緣算。
        let x: CGFloat, y: CGFloat, r: CGFloat, hex: String, fromTrailing: Bool
    }
    private static let dots: [Dot] = [
        Dot(x: 12, y: 250, r: 5, hex: "7FD8FF", fromTrailing: false),
        Dot(x: 14, y: 520, r: 3.5, hex: "9BE38F", fromTrailing: true),
        Dot(x: 10, y: 470, r: 4, hex: "FFE066", fromTrailing: true),
        Dot(x: 10, y: 600, r: 4, hex: "C9B6FF", fromTrailing: false),
    ]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .topLeading) {
                sparkleStar(hex: "FFE066", size: 16, lineWidth: 2)
                    .position(x: w - 18, y: 196)
                sparkleStar(hex: "FF9EC4", size: 12, lineWidth: 1.5)
                    .position(x: 16, y: 380)
                ForEach(Self.dots.indices, id: \.self) { i in
                    let d = Self.dots[i]
                    Circle()
                        .fill(Color(hex: d.hex))
                        .frame(width: d.r * 2, height: d.r * 2)
                        .position(x: d.fromTrailing ? w - d.x : d.x, y: d.y)
                }
            }
        }
    }

    private func sparkleStar(hex: String, size: CGFloat, lineWidth: CGFloat) -> some View {
        StarShape()
            .fill(Color(hex: hex))
            .overlay(StarShape().stroke(Color.white, style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round)))
            .frame(width: size, height: size)
    }
}

/// C 清爽繪本的點綴：最多 4 個主題色小點（淡），不要漂浮大星星。
struct StorybookDots: View {
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                Circle().fill(tokens.vivid.opacity(0.35))
                    .frame(width: 8, height: 8)
                    .position(x: w - 16, y: 200)
                Circle().fill(tokens.tintBorder)
                    .frame(width: 10, height: 10)
                    .position(x: 14, y: 250)
                Circle().fill(Color(hex: "FFE08A"))
                    .frame(width: 7, height: 7)
                    .position(x: 16, y: 470)
                Circle().fill(tokens.tintBorder.opacity(0.8))
                    .frame(width: 6, height: 6)
                    .position(x: w - 18, y: 420)
            }
        }
    }
}
