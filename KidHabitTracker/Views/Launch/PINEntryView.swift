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
    @AppStorage("pinPermanentLock") private var isPermanentlyLocked = false

    @State private var cooldownSecondsLeft = 0
    private let cooldownTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var lockedUntil: Date? {
        lockedUntilEpoch > 0 ? Date(timeIntervalSince1970: lockedUntilEpoch) : nil
    }

    private var isInputDisabled: Bool {
        isPermanentlyLocked || lockedUntil != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Spacer()

                Image(systemName: isPermanentlyLocked ? "lock.slash.fill" : "lock.circle.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(isPermanentlyLocked ? Color.appDanger : Color.appPrimary)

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
                if isPermanentlyLocked {
                    VStack(spacing: 4) {
                        Text("PIN 已鎖定")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.appDanger)
                        Text("請關閉後重新開啟以解鎖")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let unlockAt = lockedUntil {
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
            isPermanentlyLocked = false
            appState.switchToParent(parent)
            dismiss()
        } else {
            showError = true
            pin = ""
            attempts += 1

            if attempts >= 5 {
                // Permanent lockout. Persisted across sheet re-opens and
                // app restarts. Cleared by "Reset PIN Lockout" in Settings
                // or by a successful PIN entry after cooldown.
                isPermanentlyLocked = true
            } else if attempts >= 3 {
                // 30-second cooldown — persisted so closing the sheet
                // doesn't reset the timer.
                lockedUntilEpoch = Date().addingTimeInterval(30).timeIntervalSince1970
                cooldownSecondsLeft = 30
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
