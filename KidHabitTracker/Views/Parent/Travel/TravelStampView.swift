// STUB — 合併時以對方版本為準
import SwiftUI

/// 回憶章（U1 實作正式版）：這裡只放最小可編譯版本，讓 TravelTripFormSheet
/// 的地點列縮圖 fallback 能呼叫契約簽名 `init(name:dateText:size:gold:)`。
struct TravelStampView: View {
    let name: String
    let dateText: String?
    var size: CGFloat = 88
    var gold: Bool = false

    init(name: String, dateText: String?, size: CGFloat = 88, gold: Bool = false) {
        self.name = name
        self.dateText = dateText
        self.size = size
        self.gold = gold
    }

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(spacing: 1) {
            Text(name)
                .font(.doodleHandwrite(max(9, size * 0.16)))
                .foregroundStyle(theme.ink)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, size * 0.12)
            if let dateText, !dateText.isEmpty {
                Text(dateText)
                    .font(.doodleDisplay(max(8, size * 0.11)))
                    .foregroundStyle(theme.inkSoft)
            }
        }
        .frame(width: size, height: size)
        .background(Circle().fill(gold ? theme.yellow : theme.paper))
        .overlay(Circle().stroke(theme.ink, lineWidth: 3))
        .overlay(
            Circle()
                .inset(by: size * 0.07)
                .stroke(theme.ink.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
        )
        .rotationEffect(.degrees(-6))
    }
}
