import SwiftUI

/// S2.1.4 — reusable parent-PIN gate presented as a sheet.
///
/// Child-side actions that change identity data (editing the birth date,
/// picking a real photo as the avatar) must be confirmed by a parent first.
/// This mirrors `PINEntryView`'s pad + lockout UX but is scoped to a single
/// action: verify → `onVerified()` → dismiss. Doodle-avatar changes stay
/// ungated by design.
///
/// Lockout state is deliberately NOT persisted (unlike the launch gate):
/// closing the sheet ends the attempt burst, and the gate protects a
/// low-stakes edit rather than full parent mode.
struct ParentPINGateSheet: View {
    let family: Family
    var subtitle: String = String(localized: "這個動作需要家長同意，請輸入家長 PIN。")
    let onVerified: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var pin = ""
    @State private var showError = false
    @State private var attempts = 0
    @State private var lockedUntil: Date?
    @State private var isPermanentlyLocked = false
    @State private var cooldownSecondsLeft = 0
    private let cooldownTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var isInputDisabled: Bool {
        isPermanentlyLocked || lockedUntil != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                Image(systemName: isPermanentlyLocked ? "lock.slash.fill" : "lock.shield.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(Color.appPrimary)

                VStack(spacing: 8) {
                    Text("請家長幫忙")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < pin.count ? Color.appPrimary : Color.gray.opacity(0.3))
                            .frame(width: 16, height: 16)
                    }
                }
                .padding(.vertical, 8)

                statusMessage

                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
                    ForEach(1...9, id: \.self) { number in
                        PINButton(label: "\(number)") { appendDigit("\(number)") }
                            .disabled(isInputDisabled)
                    }
                    PINButton(label: "") { }.hidden()
                    PINButton(label: "0") { appendDigit("0") }
                        .disabled(isInputDisabled)
                    PINButton(label: "⌫") { deleteDigit() }
                        .disabled(isInputDisabled)
                }
                .padding(.horizontal, 40)
                .opacity(isInputDisabled ? 0.4 : 1.0)

                Spacer()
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
                    lockedUntil = nil
                    cooldownSecondsLeft = 0
                    showError = false
                } else {
                    cooldownSecondsLeft = remaining
                }
            }
        }
    }

    @ViewBuilder
    private var statusMessage: some View {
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
    }

    private func appendDigit(_ digit: String) {
        guard !isInputDisabled, pin.count < 4 else { return }
        pin += digit
        showError = false
        if pin.count == 4 { verifyPIN() }
    }

    private func deleteDigit() {
        guard !isInputDisabled, !pin.isEmpty else { return }
        pin.removeLast()
        showError = false
    }

    private func verifyPIN() {
        if family.verifyAndMigratePIN(pin) {
            onVerified()
            dismiss()
        } else {
            showError = true
            pin = ""
            attempts += 1
            if attempts >= 5 {
                isPermanentlyLocked = true
            } else if attempts >= 3 {
                lockedUntil = Date().addingTimeInterval(30)
                cooldownSecondsLeft = 30
            }
        }
    }
}
