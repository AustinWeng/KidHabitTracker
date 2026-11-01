import SwiftUI

/// 1.17.4 第 2 項：同一個 Apple ID 用代碼查到自己建立的家庭、這台又開著 iCloud 同步——不加入（加入會在這台多建一份），
/// 等 iCloud 把家庭帶過來（`SameAppleIDJoin`）。樣式沿用 `ICloudImportWaitingView`；**不設逾時**（鏡射什麼時候到要看
/// 建立家庭的那台），出口兩個：［再等等］（再問一次 store 有沒有資料）、［不等了，在這台建立一份］（確認後照舊加入）。
struct SameAppleIDJoinWaitingView: View {
    let familyName: String
    /// 1.17.4 審查 P3-10：鏡射帶來的是另一個家庭時的原因（`SameAppleIDJoin.pendingNotice`）。
    var notice: String? = nil
    /// ［再等等］：請 ContentView 直接問 store 有沒有 Family（鏡射到了而畫面還沒換時重建）。
    var onKeepWaiting: () -> Void = {}
    /// 確認框的［建立一份］：回到加入表單，照舊加入。
    var onCreateHere: () -> Void = {}

    @State private var confirmCreate = false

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

                Text(SameAppleIDJoin.waitingTitle(familyName: familyName))
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(SameAppleIDJoin.waitingMessage)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(SameAppleIDJoin.waitingFootnote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(Color.appDanger)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)

            VStack(spacing: 12) {
                Button {
                    onKeepWaiting()
                } label: {
                    Text("再等等")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.primary, fullWidth: true))

                Button {
                    confirmCreate = true
                } label: {
                    Text("不等了，在這台建立一份")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.doodle(.ghost, fullWidth: true))
            }
            .padding(.top, 8)

            Spacer()
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.appBackground.ignoresSafeArea())
        .alert(SameAppleIDJoin.createHereConfirmTitle, isPresented: $confirmCreate) {
            Button("建立一份") { onCreateHere() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(SameAppleIDJoin.createHereConfirmMessage)
        }
    }
}

/// 1.17.4 第 2 項：`ContentView` 在 `families`（或家人）變動時呼叫 `SameAppleIDJoin.resolveIfArrived`——寫代碼、角色清成
/// unknown 都在服務檔（ContentView 不寫 store）。接上之後同設定頁「重新連結」：旅行引擎的 state 作廢、說明卡再看一次。
/// 沒有在等時只是一次 UserDefaults 讀取。
struct PendingSameAppleIDJoinResolver: ViewModifier {
    let families: [Family]
    let profileCount: Int
    /// 等重新開啟（清除這台／關閉同步保留資料）期間不做事。
    let halted: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: families.count, initial: true) { _, _ in resolve() }
            .onChange(of: profileCount) { _, _ in resolve() }
    }

    private func resolve() {
        guard !families.isEmpty, !halted, PendingSameAppleIDJoin.load() != nil else { return }
        if case .attached = SameAppleIDJoin.resolveIfArrived(families: families) {
            TravelShareIntro.hasShown = false
            Task { await TravelShareEngine.shared.resetState() }
        }
    }
}
