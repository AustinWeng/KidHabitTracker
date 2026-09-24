import SwiftUI
import SwiftData
import UIKit

// MARK: - 1.11 語音日記：錄音流程容器＋錄音頁
//
// 設計正本：diary-page.html「錄音中・星寶在聽」stage。
// fullScreenCover 呈現整個「說日記」流程：
//   權限（首次點錄音鈕才請求）→ 錄音（ink 深底星寶陪聽）→ 完成編輯
//   （DiaryComposeView：貼照片、選心情、收進日記本）。
// 麥克風被拒 → 溫和提示卡（星寶）＋指去設定；語音辨識被拒或裝置不支援
// on-device → 純錄音照常，字幕卡顯示「錄好也聽得到喔」。

struct DiaryCaptureFlowView: View {
    let child: UserProfile?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.doodleTheme) private var theme

    private enum Phase {
        case requestingPermission
        case micDenied
        case recording
        case compose(DiaryRecordingResult)
        /// 1.11 修復批：停止後音檔驗證不過（沒入庫、原檔留 tmp）——
        /// 星寶溫和提示重錄。
        case finalizeFailed
    }

    @State private var phase: Phase = .requestingPermission
    @State private var recorder = DiaryRecorderService()
    @State private var startFailed = false
    /// -screenshotDiary=record/compose：不碰真麥克風的展示模式。
    @State private var screenshotDemo = false

    var body: some View {
        Group {
            switch phase {
            case .requestingPermission:
                // 權限系統彈窗期間的底色（避免白閃）
                theme.ink.ignoresSafeArea()
            case .micDenied:
                DiaryMicDeniedView(onClose: { dismiss() })
            case .recording:
                DiaryRecordView(
                    recorder: recorder,
                    screenshotDemo: screenshotDemo,
                    onStop: {
                        #if DEBUG
                        if screenshotDemo {
                            phase = .compose(DiaryScreenshotDemo.result)
                            return
                        }
                        #endif
                        recorder.stopRecording()
                    },
                    onCancel: {
                        recorder.cancelRecording()
                        dismiss()
                    }
                )
            case .compose(let result):
                DiaryComposeView(
                    child: child,
                    result: result,
                    screenshotDemo: screenshotDemo,
                    onRetake: { retake() },
                    onDone: { dismiss() }
                )
            case .finalizeFailed:
                DiaryFinalizeFailedView(
                    onRetry: { retake() },
                    onClose: {
                        recorder.reset()
                        dismiss()
                    }
                )
            }
        }
        .onChange(of: recorder.state) { _, newState in
            if case .finished(let result) = newState {
                withAnimation(.easeInOut(duration: 0.25)) {
                    phase = .compose(result)
                }
            } else if case .finalizeFailed = newState {
                // 1.11 修復批：驗證不過→不入庫、原檔留 tmp，給重錄提示。
                withAnimation(.easeInOut(duration: 0.25)) {
                    phase = .finalizeFailed
                }
            }
        }
        .alert("錄音器啟動失敗，請再試一次。", isPresented: $startFailed) {
            Button("好") { dismiss() }
        }
        .task {
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if let arg = args.first(where: { $0.hasPrefix("-screenshotDiary=") }) {
                let mode = String(arg.dropFirst("-screenshotDiary=".count))
                if mode == "record" {
                    screenshotDemo = true
                    phase = .recording
                    return
                }
                if mode == "compose" {
                    screenshotDemo = true
                    phase = .compose(DiaryScreenshotDemo.result)
                    return
                }
            }
            #endif
            // 首次點錄音鈕才請求權限（冷啟動不彈）：麥克風擋錄音、
            // 語音辨識不擋 —— 拒絕辨識照樣錄。
            let permissions = await DiaryRecorderService.requestPermissions()
            guard permissions.mic else {
                phase = .micDenied
                return
            }
            do {
                try recorder.startRecording(speechAuthorized: permissions.speech)
                phase = .recording
            } catch {
                startFailed = true
            }
        }
    }

    /// 「再說一次」：丟棄上一段，直接重新開錄。
    private func retake() {
        if screenshotDemo {
            phase = .recording
            return
        }
        recorder.reset()
        do {
            // 1.13：沿用實際的語音辨識授權狀態。原本寫死 true——語音辨識
            // 被拒的小孩重錄後字幕卡誤顯「星寶在聽…」、辨識任務每 2 秒
            // 失敗重開一次（背景 XPC 空轉）。
            try recorder.startRecording(
                speechAuthorized: DiaryRecorderService.isSpeechRecognitionAuthorized
            )
            phase = .recording
        } catch {
            startFailed = true
        }
    }
}

#if DEBUG
/// -screenshotDiary=record/compose 的展示資料（不碰麥克風）。
enum DiaryScreenshotDemo {
    static var result: DiaryRecordingResult {
        DiaryRecordingResult(
            audioData: Data(),
            duration: 41,
            text: String(localized: "今天在學校跟小美一起玩溜滑梯，後來下雨了我們就去教室畫畫，我畫了一隻大恐龍。")
        )
    }

    static var partialText: String {
        String(localized: "今天在學校跟小美一起玩溜滑梯，後來下雨了我們就去教室畫畫，我畫了一隻大恐龍")
    }
}
#endif

// MARK: - 錄音頁（ink 深底、星寶在聽）

struct DiaryRecordView: View {
    var recorder: DiaryRecorderService
    var screenshotDemo: Bool = false
    let onStop: () -> Void
    let onCancel: () -> Void

    @Environment(\.doodleTheme) private var theme
    /// 1.17 第 5 批：深色錄音頁保留（星寶陪聽的語境，同慶祝頁的夜空遮罩），
    /// 但 B／C 拿掉格線紙、墨框、硬陰影與旋轉，字型換成 §2.5（`.classic` 是 1.16 原樣）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @State private var confirmDiscard = false
    @State private var cursorBlink = false
    @State private var pulse = false

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    private var isStyled: Bool { !visualStyle.isLegacyLook }
    private var candy: Bool { visualStyle == .candy }

    private var elapsedText: String {
        screenshotDemo ? "0:23" : recorder.elapsed.diaryClockString
    }

    private var captionText: String {
        #if DEBUG
        if screenshotDemo { return DiaryScreenshotDemo.partialText }
        #endif
        return recorder.partialText
    }

    private var speechActive: Bool {
        screenshotDemo ? true : recorder.speechActive
    }

    var body: some View {
        ZStack {
            // 深底＝palette ink（扣星提示同語彙，星寶陪伴撐住溫度）
            theme.ink.ignoresSafeArea()

            VStack(spacing: 0) {
                // 頂部計時
                Text(elapsedText)
                    .font(isStyled ? .styleNumber(16) : .doodleDisplay(15))
                    .foregroundStyle(theme.cream.opacity(0.85))
                    .padding(.top, 18)
                    .accessibilityLabel("已經錄了 \(elapsedText)")

                // 即時字幕：格線紙卡（扣星提示的紙卡語彙）、微歪
                captionCard
                    .padding(.horizontal, 22)
                    .padding(.top, 14)

                Spacer()

                // 星寶歪頭聽＋不等高波形
                HStack(alignment: .bottom, spacing: 16) {
                    // §2.3：B 星寶 −8°、C 不轉（1.16 是歪頭 +8°）。
                    MascotView(mood: .listening, size: 64)
                        .rotationEffect(.degrees(isStyled ? (candy ? -8 : 0) : 8))
                    DiaryWaveformView(level: screenshotDemo ? 0.65 : recorder.level)
                        .frame(width: 104, height: 36)
                        .padding(.bottom, 8)
                }

                // 大圓停止鈕（palette 主色、內方塊微歪、脈動外圈）
                stopButton
                    .padding(.top, 26)

                Text("說完了就按一下")
                    .font(isStyled ? .styleBody(candy ? 16 : 15) : .doodleHandwrite(16))
                    .foregroundStyle(theme.cream)
                    .padding(.top, 14)

                Button {
                    confirmDiscard = true
                } label: {
                    if isStyled {
                        Text("先不要記")
                            .font(.styleCaption(14))
                            .foregroundStyle(theme.cream.opacity(0.7))
                            .underline()
                            // 命中區撐到 44（§5.2），視覺不變。
                            .styleHitArea(12)
                    } else {
                        Text("先不要記")
                            .font(.doodleBody(14))
                            .foregroundStyle(theme.cream.opacity(0.55))
                            .underline()
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 22)

                // 底部限高的彈性留白：大螢幕時整組控件上移貼近設計卡
                // 比例，小螢幕時自動縮到最小 16。
                Spacer(minLength: 16)
                    .frame(maxHeight: 90)
            }
        }
        .confirmationDialog("先不要記嗎？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("這次先不要記", role: .destructive) { onCancel() }
            Button("繼續說", role: .cancel) {}
        } message: {
            Text("剛剛說的話不會留下來喔。")
        }
        .onAppear {
            if !reduceMotion {
                cursorBlink = true
                pulse = true
            }
        }
    }

    // MARK: 字幕卡

    @ViewBuilder
    private var captionCard: some View {
        if isStyled {
            styledCaptionCard
        } else {
            legacyCaptionCard
        }
    }

    /// 1.17 B／C：白色一般卡片（深色底上柔影本來就看不太到，靠白卡本身界定），
    /// 拿掉格線紙、墨框、黑色硬陰影與 −0.7° 旋轉。
    private var styledCaptionCard: some View {
        Group {
            if !speechActive && captionText.isEmpty {
                VStack(spacing: 8) {
                    Text("錄好也聽得到喔")
                        .font(.styleTitle(candy ? 17 : 16))
                        .foregroundStyle(tokens.ink)
                    Text("星寶正在用心聽")
                        .font(.styleCaption(13))
                        .foregroundStyle(tokens.inkSoft)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else if captionText.isEmpty {
                (Text("星寶在聽…")
                    .foregroundStyle(tokens.inkSoft)
                 + Text(verbatim: " ▍")
                    .foregroundStyle(tokens.ink.opacity(cursorBlink ? 0.1 : 0.35)))
                    .font(.styleBody(candy ? 16 : 15))
            } else {
                (Text(captionText)
                    .foregroundStyle(tokens.ink)
                 + Text(verbatim: " ▍")
                    .foregroundStyle(tokens.ink.opacity(cursorBlink ? 0.1 : 0.35)))
                    .font(.styleBody(candy ? 16 : 15))
            }
        }
        .lineSpacing(6)
        .padding(16)
        .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: cursorBlink)
        .frame(maxWidth: .infinity, minHeight: 150, maxHeight: 240, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .doodleCardStyle(cornerRadius: tokens.cardRadius)
    }

    /// 1.16 原樣。
    private var legacyCaptionCard: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(theme.paper)
            RuledPaperBackground(spacing: 24)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            Group {
                // 已經聽到的字永遠優先顯示 —— 辨識中途出狀況時
                // 絕不能把累積的字幕換成提示語（那在使用者眼中
                // 等同「剛剛講的話被刪掉了」）。
                if !speechActive && captionText.isEmpty {
                    // on-device 辨識不可用：純錄音照樣成立
                    VStack(spacing: 8) {
                        Text("錄好也聽得到喔")
                            .font(.doodleHandwrite(17))
                            .foregroundStyle(theme.ink)
                        Text("星寶正在用心聽")
                            .font(.doodleBody(13))
                            .foregroundStyle(theme.inkSoft)
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                } else if captionText.isEmpty {
                    (Text("星寶在聽…")
                        .foregroundStyle(theme.inkSoft)
                     + Text(verbatim: " ▍")
                        .foregroundStyle(theme.ink.opacity(cursorBlink ? 0.1 : 0.35)))
                        .font(.doodleBody(16))
                } else {
                    (Text(captionText)
                        .foregroundStyle(theme.ink)
                     + Text(verbatim: " ▍")
                        .foregroundStyle(theme.ink.opacity(cursorBlink ? 0.1 : 0.35)))
                        .font(.doodleBody(16))
                }
            }
            .lineSpacing(6)
            .padding(16)
            .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: cursorBlink)
        }
        .frame(minHeight: 150, maxHeight: 240, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(theme.ink, lineWidth: 2.5)
        )
        .background(
            // 深色遮罩上的硬陰影用黑（同 AgreementNoticeView 慣例）
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.black.opacity(0.35))
                .offset(x: 3, y: 4)
        )
        .rotationEffect(.degrees(-0.7))
    }

    // MARK: 停止鈕

    @ViewBuilder
    private var stopButton: some View {
        if isStyled {
            styledStopButton
        } else {
            legacyStopButton
        }
    }

    /// 1.17 B／C：B＝主題糖果色圓＋5pt 白邊、墨色方塊；C＝白圓、主題按鈕色方塊。
    /// 脈動外圈改主題色（B `candy`、C `vivid`）；方塊不再微歪。
    private var styledStopButton: some View {
        Button(action: onStop) {
            ZStack {
                // 脈動外圈（動畫，不是半透明灰化）
                Circle()
                    .fill(candy ? tokens.candy : tokens.vivid)
                    .frame(width: 112, height: 112)
                    .scaleEffect(pulse ? 1.22 : 1.0)
                    .opacity(pulse ? 0.12 : 0.5)
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 1.6).repeatForever(autoreverses: true),
                        value: pulse
                    )
                Circle()
                    .fill(candy ? tokens.candy : tokens.surface)
                    .frame(width: 94, height: 94)
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: candy ? 5 : 0))
                if recorder.isFinishing {
                    // audio 收尾在背景跑（模擬器可能拖秒）：轉圈代替方塊
                    ProgressView()
                        .controlSize(.large)
                        .tint(candy ? tokens.ink : tokens.button)
                } else {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(candy ? tokens.ink : tokens.button)
                        .frame(width: 28, height: 28)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(recorder.isFinishing)
        .accessibilityLabel("說完了，停止錄音")
    }

    /// 1.16 原樣。
    private var legacyStopButton: some View {
        Button(action: onStop) {
            ZStack {
                // 脈動外圈
                Circle()
                    .fill(theme.primary)
                    .frame(width: 112, height: 112)
                    .scaleEffect(pulse ? 1.22 : 1.0)
                    .opacity(pulse ? 0.12 : 0.5)
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 1.6).repeatForever(autoreverses: true),
                        value: pulse
                    )
                Circle()
                    .fill(theme.primary)
                    .frame(width: 94, height: 94)
                    .overlay(Circle().stroke(theme.paper, lineWidth: 5))
                if recorder.isFinishing {
                    // audio 收尾在背景跑（模擬器可能拖秒）：轉圈代替方塊
                    ProgressView()
                        .controlSize(.large)
                        .tint(theme.ink)
                } else {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(theme.ink)
                        .frame(width: 28, height: 28)
                        .rotationEffect(.degrees(-2))
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(recorder.isFinishing)
        .accessibilityLabel("說完了，停止錄音")
    }
}

// MARK: - 手繪不等高波形

/// 8 條不等高、微歪的圓角短棒（theme.gold），高度跟著音量起伏 ——
/// diary-page.html 的手繪波形。TimelineView 驅動的輕量動畫；
/// Reduce Motion 時只隨 level 縮放、不做流動相位。
struct DiaryWaveformView: View {
    /// 0…1 音量
    var level: Float

    @Environment(\.doodleTheme) private var theme
    /// 1.17 B／C：棒子不再微歪（§2.3 C 完全不旋轉、B 只留星寶等三種小角度），
    /// 顏色用深色主按鈕上的黃（B `#FFE066`、C `#FFC83D`）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    /// 每條棒的基準高度比例與微歪角度（固定 pattern，手繪感）
    private static let pattern: [(base: CGFloat, tilt: Double)] = [
        (0.42, -2), (0.85, 0), (0.36, 3), (1.0, -1.5),
        (0.6, 0), (0.9, 2), (0.4, 0), (0.7, -2.5),
    ]

    var body: some View {
        if UIAccessibility.isReduceMotionEnabled {
            bars(time: 0)
        } else {
            TimelineView(.animation) { timeline in
                bars(time: timeline.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func bars(time: TimeInterval) -> some View {
        HStack(alignment: .center, spacing: 5) {
            ForEach(0..<Self.pattern.count, id: \.self) { i in
                let entry = Self.pattern[i]
                // 音量下限 0.25 讓靜音時仍有小小的呼吸感
                let energy = 0.25 + 0.75 * CGFloat(level)
                let wobble = time == 0 ? 1.0 : 0.82 + 0.18 * sin(time * 5.2 + Double(i) * 1.1)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(visualStyle.isLegacyLook ? theme.gold : tokens.inkButtonIcon)
                    .frame(width: 6, height: max(6, 34 * entry.base * energy * wobble))
                    .rotationEffect(.degrees(visualStyle.isLegacyLook ? entry.tilt : 0))
            }
        }
        .frame(height: 36, alignment: .center)
    }
}

// MARK: - 麥克風被拒的溫和提示卡

/// 「星寶聽不到」：不責備、指路去設定（同扣星提示的紙卡語彙、淺底）。
struct DiaryMicDeniedView: View {
    let onClose: () -> Void
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        ZStack {
            DiaryNoticeBackdrop()
            DoodleCard(tilt: -1.2) {
                VStack(spacing: 14) {
                    MascotView(mood: .thinking, size: 72)
                    Text("星寶聽不到你的聲音")
                        .diaryNoticeTitle()
                    Text("請大人到「設定」裡打開麥克風，\n星寶才能幫你記日記喔。")
                        .diaryNoticeBody()
                        .multilineTextAlignment(.center)

                    Button("去設定") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .buttonStyle(.doodle(.primary, fullWidth: true))

                    DiaryNoticeSecondaryButton(title: "先回去") { onClose() }
                }
                .padding(24)
            }
            .padding(28)
        }
    }
}

// MARK: - 錄音沒收好的溫和提示卡（1.11 修復批）

/// 停止後音檔驗證不過（DiaryAudioValidator 超時仍失敗）：沒有入庫、
/// 原檔留在 tmp。星寶溫和請小孩再說一次——不責備、無技術字眼
/// （同 DiaryMicDeniedView 的紙卡語彙）。
struct DiaryFinalizeFailedView: View {
    let onRetry: () -> Void
    let onClose: () -> Void
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        ZStack {
            DiaryNoticeBackdrop()
            DoodleCard(tilt: -1.2) {
                VStack(spacing: 14) {
                    MascotView(mood: .thinking, size: 72)
                    Text("咦，剛剛的聲音沒有收好")
                        .diaryNoticeTitle()
                    Text("星寶不小心沒把錄音收進口袋，\n再說一次給星寶聽好嗎？")
                        .diaryNoticeBody()
                        .multilineTextAlignment(.center)

                    Button("再說一次") { onRetry() }
                        .buttonStyle(.doodle(.primary, fullWidth: true))

                    DiaryNoticeSecondaryButton(title: "先回去") { onClose() }
                }
                .padding(24)
            }
            .padding(28)
        }
    }
}

// MARK: - 溫和提示卡的共用樣式（1.17 第 5 批）

/// 麥克風被拒／錄音沒收好兩張提示卡的背景：B／C 用日記 tab 同一個背景（天空藍星點／
/// 白底主題色帶）；1.16 手繪 A 維持淺底色。
private struct DiaryNoticeBackdrop: View {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        if visualStyle.isLegacyLook {
            theme.bgBase.ignoresSafeArea()
        } else {
            StyleBackdrop(band: .hero)
        }
    }
}

extension View {
    /// 日記溫和提示卡的標題：B 21／C 20（§2.5 卡片標題 900）；1.16 `doodleDisplay(21)`。
    func diaryNoticeTitle() -> some View {
        modifier(DiaryNoticeTextModifier(role: .title))
    }

    /// 內文：B 16／C 15（§2.5 內文 700，次要字）；1.16 `doodleHandwrite(16)`。
    func diaryNoticeBody() -> some View {
        modifier(DiaryNoticeTextModifier(role: .body))
    }

}

/// 「先回去」這類次要文字鈕：B／C 字型換 §2.5、命中區撐到 44（§5.2）；1.16 原樣。
private struct DiaryNoticeSecondaryButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if visualStyle.isLegacyLook {
            Button(title, action: action)
                .font(.doodleHandwrite(15))
                .foregroundStyle(theme.inkSoft)
                .buttonStyle(.plain)
        } else {
            Button(action: action) {
                Text(title)
                    .font(.styleBody(visualStyle == .candy ? 15 : 14))
                    .foregroundStyle(tokens.inkSoft)
                    .styleHitArea(12)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct DiaryNoticeTextModifier: ViewModifier {
    enum Role { case title, body }
    let role: Role

    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    func body(content: Content) -> some View {
        let candy = visualStyle == .candy
        switch (role, visualStyle.isLegacyLook) {
        case (.title, true):
            content.font(.doodleDisplay(21)).foregroundStyle(theme.ink)
        case (.title, false):
            content.font(.styleTitle(candy ? 21 : 20)).foregroundStyle(tokens.ink)
        case (.body, true):
            content.font(.doodleHandwrite(16)).foregroundStyle(theme.inkSoft)
        case (.body, false):
            content.font(.styleBody(candy ? 16 : 15)).foregroundStyle(tokens.inkSoft)
        }
    }
}

// MARK: - Previews

#Preview("錄音中") {
    DiaryRecordView(
        recorder: DiaryRecorderService(),
        screenshotDemo: true,
        onStop: {},
        onCancel: {}
    )
}

#Preview("麥克風被拒") {
    DiaryMicDeniedView(onClose: {})
}

#Preview("錄音沒收好") {
    DiaryFinalizeFailedView(onRetry: {}, onClose: {})
}
