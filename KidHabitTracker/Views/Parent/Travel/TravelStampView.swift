import SwiftUI

/// 1.15 旅行回憶：「回憶章」—— 圓形手繪印章。ink 3pt 外圈＋內圈虛線、
/// 地名手寫體、日期 display 小字、整顆旋 -6°；`gold` 給地點卡的大章（黃底）。
///
/// 契約簽名（U1 實作、U2 只呼叫）：`init(name:dateText:size:gold:)`。
/// 小章（56）只放地名（dateText 傳 nil），日期由旁邊列表顯示。
/// Classic 家長風格：同一顆章但不旋、系統字。
struct TravelStampView: View {
    let name: String
    let dateText: String?
    var size: CGFloat = 88
    var gold: Bool = false

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批（§2.3、§5.2）：B／C 不旋轉、沒有墨框——B＝白色 3pt 貼紙邊＋柔影、
    /// 內圈主題色虛線；C＝1.5pt 細邊、內圈主題淡描邊虛線。金章 B 黃底、C 淡黃底。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    init(name: String, dateText: String?, size: CGFloat = 88, gold: Bool = false) {
        self.name = name
        self.dateText = dateText
        self.size = size
        self.gold = gold
    }

    private var isLarge: Bool { size >= 80 }

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    /// 地名／日期欄的左右留白。經典簡約兩條路照 1.16（大章 10、小章 6）。
    /// 1.17 B／C：SF Rounded 比手寫字寬，照舊留白時小章的「台南安平」排成一行、字壓到
    /// 內圈虛線，大章的日期也碰線。改成讓文字欄收進內圈虛線裡：小章約取內圈的內接方形寬
    /// （56pt 章 → 欄寬 32，四個字自然斷成兩行；44pt 章 → 欄寬 24），大章留 16（欄寬 56，
    /// 日期必要時照 minimumScaleFactor 縮小）。
    private var textInset: CGFloat {
        guard isStyled else { return isLarge ? 10 : 6 }
        return isLarge ? 16 : (size * 0.22).rounded()
    }

    var body: some View {
        ZStack {
            if isStyled {
                styledRings
            } else {
                Circle()
                    .fill(gold ? theme.yellow : theme.paper)
                Circle()
                    .strokeBorder(theme.ink, lineWidth: parentStyle == .classic ? 2 : 3)
                Circle()
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    .foregroundStyle(theme.ink.opacity(0.55))
                    .padding(6)
            }
            VStack(spacing: 3) {
                Text(name)
                    .parentFont(.doodleHandwrite(isLarge ? 13 : 11))
                    .parentInk()
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .lineSpacing(-2)
                if let dateText, !dateText.isEmpty {
                    dateLabel(dateText)
                }
            }
            .padding(.horizontal, textInset)
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(parentStyle == .classic || isStyled ? 0 : -6))
        // 圖像型元件：圓框是固定 56／88pt，Dynamic Type 封頂在 xxxLarge，
        // AX 字級不再把地名／日期撐出圓框（文字內容由旁邊列表照常放大朗讀）。
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    /// 1.17 B／C 的章面：外圈白貼紙邊（B）／細邊（C），內圈一圈實色虛線（不用半透明）。
    @ViewBuilder
    private var styledRings: some View {
        let candy = visualStyle == .candy
        let fill: Color = gold ? (candy ? tokens.yellow : Color(hex: "FFF4D6")) : tokens.surface
        let outer: Color = candy ? .white : (gold ? Color(hex: "FBE2A6") : tokens.cardBorder)
        let inner: Color = gold ? (candy ? tokens.ink : Color(hex: "F2C766")) : (candy ? tokens.ringStrong : tokens.tintBorder)
        Circle()
            .fill(fill)
            .shadow(color: candy ? tokens.cardShadowColor : .clear, radius: 4, x: 0, y: 3)
        Circle()
            .strokeBorder(outer, lineWidth: candy ? 3 : 1.5)
        Circle()
            .strokeBorder(inner, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            .padding(size >= 80 ? 7 : 5)
    }

    @ViewBuilder
    private func dateLabel(_ text: String) -> some View {
        if gold {
            Text(text)
                .parentFont(.doodleDisplay(10))
                .parentInk()
                .kerning(0.5)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        } else {
            Text(text)
                .parentFont(.doodleDisplay(10))
                .parentInkSoft()
                .kerning(0.5)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    private var accessibilityText: String {
        if let dateText, !dateText.isEmpty {
            return String(localized: "回憶章：\(name) \(dateText)")
        }
        return String(localized: "回憶章：\(name)")
    }
}
