import SwiftUI

/// WP1 item 5：登入 iCloud、同步開著、本機 store 還是空的時候，先等私有庫鏡射把資料匯入
/// （ICloudImportGate），不直接給 Onboarding——不然使用者照畫面建立或加入家庭後，鏡射
/// 稍後帶回原本的家庭，就變成兩個家庭。
///
/// 第四輪審查（體驗 should）：等一陣子（`skipDelay`）後給出口「先不等了，直接開始」——網路慢、
/// 或這個 Apple ID 在 iCloud 上根本沒有資料時，不必每次冷啟動都對著轉圈等到逾時；按下後進
/// Onboarding，並帶出「現在建立可能變成兩個家庭」的說明（ICloudImportGate.gaveUpNote）。
struct ICloudImportWaitingView: View {
    /// 「先不等了，直接開始」。
    var onSkip: () -> Void = {}

    static let skipDelay: Duration = .seconds(12)

    /// 截圖鉤子 `-screenshotImportWaitSkip`：直接顯示出口按鈕。
    #if DEBUG
    @State private var showSkip = ProcessInfo.processInfo.arguments.contains("-screenshotImportWaitSkip")
    #else
    @State private var showSkip = false
    #endif

    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            VStack(spacing: 20) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 56))
                    .foregroundStyle(Color.appPrimary)
                    .accessibilityHidden(true)

                ProgressView()
                    .controlSize(.large)

                Text("正在從 iCloud 載入你的資料…")
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)

                Text("如果你在其他裝置用過點點任務，資料會自動出現，通常不用一分鐘。")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)

            if showSkip {
                Button {
                    onSkip()
                } label: {
                    Text("先不等了，直接開始")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.ghost, fullWidth: true))
                .padding(.top, 8)
            }

            Spacer()
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.appBackground.ignoresSafeArea())
        .task {
            guard !showSkip else { return }
            do {
                try await Task.sleep(for: Self.skipDelay)
            } catch {
                return   // 畫面已經換掉（匯入完成、逾時）
            }
            withAnimation { showSkip = true }
        }
    }
}
