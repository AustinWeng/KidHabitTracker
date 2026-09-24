import SwiftUI

// MARK: - 旅行回憶頁頂部的共享狀態列（1.16 PR2-U）
//
// DoodlePill 樣式，只在 phase 不是 idle／disabled 時出現：
//   waitingForOwner → 「等待另一位家長開啟 App 完成共享」（沙漏）
//   syncing         → 「同步中…」／「第 k／n 張」（雲端箭頭，右側轉圈）
//   error           → 錯誤標題（警告三角，紅底）＋「打開設定」
//   idle＋等待 Wi-Fi → 「等待 Wi-Fi 再繼續傳照片」（Wi-Fi 圖示；行動網路政策擋下）
// 只讀 TravelShareStatus.shared；點「打開設定」由呼叫端 push 共享詳情頁。

struct TravelShareStatusBar: View {
    /// error 狀態下「打開設定」的動作（呼叫端 push TravelShareDetailView）。
    var onOpenSettings: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的「打開設定」是小膠囊文字鈕（沒有墨框）。
    @Environment(\.visualStyle) private var visualStyle
    @State private var counter = TravelShareProgressCounter()

    /// Observation 只追蹤 body 裡讀到的欄位；把要看的三個值收成 Equatable
    /// 快照給 onChange 用（「第 k／n 張」計數要靠變化事件更新）。
    private struct Snapshot: Equatable {
        let phase: TravelSharePhase
        let pendingUpload: Int
        let pendingDownload: Int
        let waitingForWiFi: Bool
    }

    private var snapshot: Snapshot {
        let status = TravelShareStatus.shared
        return Snapshot(
            phase: status.phase,
            pendingUpload: status.pendingUploadCount,
            pendingDownload: status.pendingDownloadCount,
            waitingForWiFi: status.isWaitingForWiFi
        )
    }

    var body: some View {
        let current = snapshot
        Group {
            switch current.phase {
            case .disabled:
                EmptyView()
            case .idle:
                if current.waitingForWiFi {
                    pillRow(icon: "wifi.slash", fill: theme.cream, text: TravelShareUIText.waitingForWiFiText)
                        .accessibilityElement(children: .combine)
                } else {
                    EmptyView()
                }
            case .waitingForOwner:
                pillRow(icon: "hourglass", fill: theme.cream, text: TravelShareUIText.phaseText(current.phase))
                    .accessibilityElement(children: .combine)
            case .syncing:
                HStack(spacing: 8) {
                    DoodlePill(
                        label: TravelShareUIText.phaseText(current.phase, counter: counter),
                        icon: "arrow.triangle.2.circlepath.icloud",
                        fill: theme.blue.opacity(0.55)
                    )
                    .fixedSize()
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.inkSoft)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            case .error(let error):
                // 錯誤列不 combine：「打開設定」要是 VoiceOver 可直接雙擊的獨立按鈕，
                // 不是 rotor 裡的自訂動作。
                HStack(spacing: 8) {
                    DoodlePill(
                        label: error.localizedTitle,
                        icon: "exclamationmark.triangle.fill",
                        fill: theme.red
                    )
                    .lineLimit(2)
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    Button(action: onOpenSettings) {
                        if parentStyle != .classic && !visualStyle.isLegacyLook {
                            StyleChipFace("打開設定")
                                // 視覺膠囊不變；命中區撐到 HIG 44pt。
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        } else {
                            Text("打開設定")
                                .parentFont(.doodleHandwrite(14))
                                .parentInk()
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(parentStyle == .classic ? ParentClassicColors.fieldFill : theme.paper))
                                .overlay(Capsule().stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 2))
                                // 視覺膠囊留在 Text；命中區撐到 HIG 44pt。
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("打開旅行共享設定"))
                }
                .accessibilityElement(children: .contain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { updateCounter(current) }
        .onChange(of: current) { _, new in updateCounter(new) }
    }

    private func pillRow(icon: String, fill: Color, text: String) -> some View {
        HStack(spacing: 8) {
            DoodlePill(label: text, icon: icon, fill: fill)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }

    private func updateCounter(_ snapshot: Snapshot) {
        counter.update(
            phase: snapshot.phase,
            pendingUpload: snapshot.pendingUpload,
            pendingDownload: snapshot.pendingDownload
        )
    }
}
