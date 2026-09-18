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

    init(name: String, dateText: String?, size: CGFloat = 88, gold: Bool = false) {
        self.name = name
        self.dateText = dateText
        self.size = size
        self.gold = gold
    }

    private var isLarge: Bool { size >= 80 }

    var body: some View {
        ZStack {
            Circle()
                .fill(gold ? theme.yellow : theme.paper)
            Circle()
                .strokeBorder(theme.ink, lineWidth: parentStyle == .classic ? 2 : 3)
            Circle()
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                .foregroundStyle(theme.ink.opacity(0.55))
                .padding(6)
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
            .padding(.horizontal, isLarge ? 10 : 6)
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(parentStyle == .classic ? 0 : -6))
        // 圖像型元件：圓框是固定 56／88pt，Dynamic Type 封頂在 xxxLarge，
        // AX 字級不再把地名／日期撐出圓框（文字內容由旁邊列表照常放大朗讀）。
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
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
