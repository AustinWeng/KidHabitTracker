import SwiftUI

/// WP1 item 5：登入 iCloud、同步開著、本機 store 還是空的時候，先等私有庫鏡射把資料匯入
/// （ICloudImportGate），不直接給 Onboarding——不然使用者照畫面建立或加入家庭後，鏡射
/// 稍後帶回原本的家庭，就變成兩個家庭。
struct ICloudImportWaitingView: View {
    var body: some View {
        VStack(spacing: 20) {
            Spacer()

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

            Spacer()
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.appBackground.ignoresSafeArea())
        .accessibilityElement(children: .combine)
    }
}
