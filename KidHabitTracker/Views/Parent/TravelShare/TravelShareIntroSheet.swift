import SwiftUI

// MARK: - 首次啟用說明卡（1.16 PR2-U，一次性）
//
// 「旅行回憶會存在建立共享那位家長的 iCloud，只與輸入相同家庭代碼的家長共享；
// 我們不會存取你的照片。」＋「首次啟用會上傳 N 張照片（約 X MB）」（本機
// 0 張時不顯示第二句）→「開始共享」／「先不要」。呼叫端負責：算 N／X
// （TravelShareIntro.localPhotoStats）、記錄已顯示、依選擇切設定與呼叫引擎。
// 不可下滑關閉——這是同意閘門，一定要選一個。

struct TravelShareIntroSheet: View {
    let photoCount: Int
    let megabytes: Int
    var onStart: () -> Void
    var onLater: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B 星寶 −6°、C 不轉（§2.3）；卡片不再補硬陰影空白。
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                MascotView(mood: .happy, size: 72)
                    .rotationEffect(.degrees(introMascotTilt))
                    .padding(.top, 8)

                Text("旅行回憶全家共享")
                    .parentFont(.doodleTitle(22))
                    .parentInk()

                VStack(alignment: .leading, spacing: 12) {
                    introRow(
                        icon: "icloud.fill",
                        fill: theme.blue.opacity(0.55),
                        text: String(localized: "旅行回憶會存在建立共享那位家長的 iCloud，只與輸入相同家庭代碼的家長共享；我們不會存取你的照片。")
                    )
                    if photoCount > 0 {
                        DoodleDashedLine()
                        introRow(
                            icon: "photo.on.rectangle.angled",
                            fill: theme.green.opacity(0.6),
                            text: String(localized: "首次啟用會上傳 \(photoCount) 張照片（約 \(megabytes) MB）。")
                        )
                    }
                    DoodleDashedLine()
                    introRow(
                        icon: "gearshape.fill",
                        fill: theme.creamDeep,
                        text: String(localized: "之後可以在「設定 → iCloud 同步」隨時開關。")
                    )
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .doodleCardStyle(background: theme.paper)
                .doodleShadowOffsetPadding()

                VStack(spacing: 10) {
                    Button(action: onStart) {
                        Label("開始共享", systemImage: "person.2.fill")
                            .parentFont(.doodleHandwrite(17))
                    }
                    .buttonStyle(.doodle(.primary, fullWidth: true))
                    .accessibilityIdentifier("travelShareIntroStart")

                    Button(action: onLater) {
                        Text("先不要")
                            .parentFont(.doodleHandwrite(16))
                    }
                    .buttonStyle(.doodle(.ghost, fullWidth: true))
                    .accessibilityIdentifier("travelShareIntroLater")
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .background { DoodlePaperBackground() }
        .presentationDetents([.fraction(0.78), .large])
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
    }

    private var introMascotTilt: Double {
        guard parentStyle != .classic else { return 6 }
        switch visualStyle {
        case .candy:     return -6
        case .storybook: return 0
        case .classic, .doodle: return 6
        }
    }

    private func introRow(icon: String, fill: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            DoodleIconBadge(systemName: icon, tint: theme.ink, fill: fill)
            Text(text)
                .parentFont(.doodleBody(14))
                .parentInk()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
