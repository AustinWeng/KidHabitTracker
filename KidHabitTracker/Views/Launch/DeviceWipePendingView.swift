import SwiftUI

/// 1.16 家庭刪除修正（R3）：同一個 Apple ID 的「離開家庭／只清除這台裝置」已確認，
/// 真正的刪檔要等下次啟動、在建立 ModelContainer 之前做（DeviceLocalWipe）。這段期間
/// ContentView 整棵樹換成這個畫面——沒有任何可以寫資料的入口，停在安全狀態，
/// 引導使用者關閉並重新開啟 App。
struct DeviceWipePendingView: View {
    @AppStorage(DeviceLocalWipe.lastErrorKey) private var lastError: String = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 48)

                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(Color.appPrimary)
                    .accessibilityHidden(true)

                Text("還差一步就完成")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                Text("請把點點任務完全關閉，再重新開啟，就會清除這台裝置上的家庭資料。")
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 12) {
                    Label {
                        Text("關閉方式：從螢幕底部往上滑並稍微停住，打開 App 切換畫面，再把點點任務往上滑掉。有主畫面按鈕的機型：連按兩下主畫面按鈕，再把點點任務往上滑掉。")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "hand.draw")
                    }
                    Label {
                        Text("這台裝置的 iCloud 同步已經關閉：它可能和其他家人的裝置使用同一個 Apple ID，先關閉同步，清除時才不會影響到別的裝置。其他家長與孩子的裝置、以及家庭的雲端資料都不受影響。")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "icloud.slash")
                    }
                }
                .font(.subheadline)
                // 淺粉底上用主要文字色：次要灰字對比不足（UX 審查）。
                .foregroundStyle(.primary)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))

                if !lastError.isEmpty {
                    Label {
                        Text("上次沒有清除完成（\(lastError)）。請再關閉並重新開啟一次。")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.appDangerFill.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                }

                Spacer(minLength: 24)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color.appBackground.ignoresSafeArea())
    }
}

/// 第四輪審查（資料安全 should）：「這個家庭已被刪除」頁、刪除由**同一個 Apple ID** 的裝置發出時，
/// 使用者選了「關閉 iCloud 同步並保留這台的資料」（FamilyDetach.keepDataAndStopSyncing）。開關要下次
/// 啟動才生效（容器工廠依它決定主 store 用不用鏡射），這段期間整棵樹換成這個畫面，不寫 store，
/// 引導使用者關閉並重新開啟 App。不刪任何資料。
struct KeepDataRelaunchView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 48)

                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(Color.appPrimary)
                    .accessibilityHidden(true)

                Text("還差一步就完成")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                Text("請把點點任務完全關閉，再重新開啟，這台就會停止 iCloud 同步，資料會留在這台裝置。")
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 12) {
                    Label {
                        Text("關閉方式：從螢幕底部往上滑並稍微停住，打開 App 切換畫面，再把點點任務往上滑掉。有主畫面按鈕的機型：連按兩下主畫面按鈕，再把點點任務往上滑掉。")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "hand.draw")
                    }
                    Label {
                        Text("重新開啟之前，iCloud 仍可能把刪除同步到這台，請盡快重新開啟。")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "icloud.slash")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.primary)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))

                Spacer(minLength: 24)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color.appBackground.ignoresSafeArea())
    }
}
