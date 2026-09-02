import SwiftUI

struct PINEntryView: View {
    let family: Family
    let parent: UserProfile
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var pin = ""
    @State private var showError = false

    // Lockout state — persisted across view re-opens so an attacker can't
    // reset the attempt counter by tapping Cancel and re-entering the sheet.
    @AppStorage("pinAttempts") private var attempts = 0
    @AppStorage("pinLockedUntilEpoch") private var lockedUntilEpoch: Double = 0
    /// 1.12.1 以前的永久鎖旗標——1.12.2 起不再產生，只在 onAppear 遷移成
    /// 一次 10 分鐘冷卻，讓已被鎖死的家庭解套（舊版沒有任何解鎖路徑）。
    @AppStorage("pinPermanentLock") private var isPermanentlyLocked = false
    /// 最後一次輸錯的時間：超過 1 小時沒再嘗試就把錯誤次數歸零，
    /// 避免日常誤觸跨天累積到鎖定門檻（1.12.2）。
    @AppStorage("pinLastAttemptEpoch") private var lastAttemptEpoch: Double = 0

    @State private var cooldownSecondsLeft = 0
    private let cooldownTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var lockedUntil: Date? {
        lockedUntilEpoch > 0 ? Date(timeIntervalSince1970: lockedUntilEpoch) : nil
    }

    private var isInputDisabled: Bool {
        lockedUntil != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Spacer()

                Image(systemName: lockedUntil != nil ? "lock.slash.fill" : "lock.circle.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(lockedUntil != nil ? Color.appDanger : Color.appPrimary)

                Text("輸入家長 PIN")
                    .font(.title2)
                    .fontWeight(.semibold)

                // PIN dots
                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < pin.count ? Color.appPrimary : Color.gray.opacity(0.3))
                            .frame(width: 16, height: 16)
                    }
                }
                .padding(.vertical, 8)

                // Status messages
                if let unlockAt = lockedUntil {
                    VStack(spacing: 4) {
                        Text("輸入錯誤次數過多")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.appDanger)
                        Text("請等待 \(cooldownSecondsLeft) 秒後重試")
                            .font(.subheadline)
                            .foregroundStyle(Color.appDanger)
                            .monospacedDigit()
                    }
                    .onAppear { cooldownSecondsLeft = max(0, Int(unlockAt.timeIntervalSinceNow)) }
                } else if showError {
                    Text("PIN 碼錯誤，請重試（剩餘嘗試：\(5 - attempts)）")
                        .font(.subheadline)
                        .foregroundStyle(Color.appDanger)
                }

                // Number pad
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
                    ForEach(1...9, id: \.self) { number in
                        PINButton(label: "\(number)") {
                            appendDigit("\(number)")
                        }
                        .disabled(isInputDisabled)
                    }
                    PINButton(label: "") { }
                        .hidden()
                    PINButton(label: "0") {
                        appendDigit("0")
                    }
                    .disabled(isInputDisabled)
                    PINButton(label: "⌫") {
                        deleteDigit()
                    }
                    .disabled(isInputDisabled)
                }
                .padding(.horizontal, 40)
                .opacity(isInputDisabled ? 0.4 : 1.0)

                Spacer()

                Text("預設 PIN：0000")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding()
            .background(Color.appBackground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                // 遷移 1.12.1 以前的永久鎖：轉成一次 10 分鐘冷卻後自動解除。
                if isPermanentlyLocked {
                    isPermanentlyLocked = false
                    lockedUntilEpoch = Date().addingTimeInterval(600).timeIntervalSince1970
                    cooldownSecondsLeft = 600
                }
            }
            .onReceive(cooldownTimer) { _ in
                guard let unlockAt = lockedUntil else { return }
                let remaining = Int(unlockAt.timeIntervalSinceNow)
                if remaining <= 0 {
                    lockedUntilEpoch = 0
                    cooldownSecondsLeft = 0
                    showError = false
                } else {
                    cooldownSecondsLeft = remaining
                }
            }
        }
    }

    private func appendDigit(_ digit: String) {
        guard !isInputDisabled else { return }
        guard pin.count < 4 else { return }
        pin += digit
        showError = false

        if pin.count == 4 {
            verifyPIN()
        }
    }

    private func deleteDigit() {
        guard !isInputDisabled, !pin.isEmpty else { return }
        pin.removeLast()
        showError = false
    }

    private func verifyPIN() {
        if family.verifyAndMigratePIN(pin) {
            // Success — reset persisted lockout state.
            attempts = 0
            lockedUntilEpoch = 0
            lastAttemptEpoch = 0
            isPermanentlyLocked = false
            appState.switchToParent(parent)
            dismiss()
        } else {
            showError = true
            pin = ""
            // 錯誤次數超過 1 小時沒再嘗試就歸零重計（1.12.2）。
            let now = Date()
            if lastAttemptEpoch > 0, now.timeIntervalSince1970 - lastAttemptEpoch > 3600 {
                attempts = 0
            }
            lastAttemptEpoch = now.timeIntervalSince1970
            attempts += 1

            // 第 3 次起冷卻，之後每錯一次加倍（30s→60s→…上限 10 分鐘），
            // 永遠不會永久鎖死。冷卻時間持久化，關掉 sheet 不會重置。
            if attempts >= 3 {
                let seconds = min(600, 30 * Int(pow(2.0, Double(attempts - 3))))
                lockedUntilEpoch = now.addingTimeInterval(TimeInterval(seconds)).timeIntervalSince1970
                cooldownSecondsLeft = seconds
            }
        }
    }
}

struct PINButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.title)
                .fontWeight(.medium)
                .frame(width: 72, height: 72)
                .background(
                    Circle()
                        .fill(Color(.systemBackground))
                        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
                )
        }
        .buttonStyle(.plain)
    }
}
