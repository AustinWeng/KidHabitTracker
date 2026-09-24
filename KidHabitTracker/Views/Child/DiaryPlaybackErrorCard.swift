import SwiftUI

// MARK: - 1.11 修復批：播放失敗的溫和錯誤卡

/// 原聲打不開（1.10 finalize bug 留下的壞資料、或解碼失敗）時顯示的
/// 星寶錯誤卡——**播放失敗不再靜默**。列表／詳情／編輯三處播放入口
/// 透過 `.diaryPlaybackErrorPresenter(_:)` 共用同一呈現。
struct DiaryPlaybackErrorCard: View {
    let onClose: () -> Void
    @Environment(\.doodleTheme) private var theme
    /// 1.17 第 5 批：DoodleCard 在 B／C 已不旋轉、沒有硬陰影；這裡把手寫字換成 §2.5。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        let styled = !visualStyle.isLegacyLook
        let candy = visualStyle == .candy
        DoodleCard(tilt: -1.2) {
            VStack(spacing: 14) {
                MascotView(mood: .thinking, size: 64)
                Text("咦，這段聲音好像受傷了")
                    .font(styled ? .styleTitle(candy ? 20 : 19) : .doodleDisplay(20))
                    .foregroundStyle(styled ? tokens.ink : theme.ink)
                Text("星寶打不開這段錄音，聽不了了。\n日記的字和照片都還在喔。")
                    .font(styled ? .styleBody(candy ? 16 : 15) : .doodleHandwrite(16))
                    .foregroundStyle(styled ? tokens.inkSoft : theme.inkSoft)
                    .multilineTextAlignment(.center)

                Button("好") { onClose() }
                    .buttonStyle(.doodle(.primary, fullWidth: true))
            }
            .padding(22)
        }
        .padding(36)
    }
}

/// 播放錯誤卡 presenter：`player.loadFailed` 時全螢幕壓暗＋置中卡。
/// 用 fullScreenCover（透明背景）而非 overlay——`DiaryPlaybackPill`
/// 這種小元件也能全螢幕呈現、不被父 frame 裁切，三處入口觀感一致。
private struct DiaryPlaybackErrorPresenter: ViewModifier {
    var player: DiaryAudioPlayer

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: Binding(
            get: { player.loadFailed },
            set: { if !$0 { player.dismissLoadFailure() } }
        )) {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { player.dismissLoadFailure() }
                DiaryPlaybackErrorCard { player.dismissLoadFailure() }
            }
            .presentationBackground(.clear)
        }
    }
}

extension View {
    /// 掛在持有 `DiaryAudioPlayer` 的 view 上：播放失敗即彈溫和錯誤卡。
    func diaryPlaybackErrorPresenter(_ player: DiaryAudioPlayer) -> some View {
        modifier(DiaryPlaybackErrorPresenter(player: player))
    }
}

// MARK: - Preview

#Preview("聲音受傷了") {
    ZStack {
        Color.black.opacity(0.45).ignoresSafeArea()
        DiaryPlaybackErrorCard(onClose: {})
    }
}
