import SwiftUI
import Combine

/// S2.1.4 — reusable parent-PIN gate presented as a sheet.
///
/// Child-side actions that change identity data (editing the birth date,
/// picking a real photo as the avatar) must be confirmed by a parent first.
/// This mirrors `PINEntryView`'s pad + lockout UX but is scoped to a single
/// action: verify → `onVerified()` → dismiss. Doodle-avatar changes stay
/// ungated by design.
///
/// 1.13 (#4)：鎖定狀態改為持久化，而且與 PINEntryView 共用同一組
/// `PINLockoutPolicy` key。以前這裡是記憶體狀態（關掉 sheet 就歸零、每次
/// 可連猜 3 組）——驗的卻是同一組家長 PIN，等於替主閘門的持久化冷卻開了
/// 一道側門：在這裡猜中，同一組 PIN 就能過 PINEntryView 進家長模式。
struct ParentPINGateSheet: View {
    let family: Family
    var subtitle: String = String(localized: "這個動作需要家長同意，請輸入家長 PIN。")
    let onVerified: () -> Void
    /// 1.17「最近刪除」：復原／撤銷要帶著憑證呼叫模型（`ParentPINProof` 只在這裡鑄造）。
    var onVerifiedProof: ((ParentPINProof) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var pin = ""
    @State private var showError = false
    @AppStorage(PINLockoutPolicy.attemptsKey) private var attempts = 0
    @AppStorage(PINLockoutPolicy.lockedUntilKey) private var lockedUntilEpoch: Double = 0
    @AppStorage(PINLockoutPolicy.lastAttemptKey) private var lastAttemptEpoch: Double = 0
    /// 1.12.1 以前的永久鎖旗標——與 PINEntryView 一樣在出現時遷移成一次冷卻。
    @AppStorage(PINLockoutPolicy.legacyPermanentLockKey) private var isLegacyPermanentlyLocked = false
    @State private var cooldownSecondsLeft = 0
    private let cooldownTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var lockoutState: PINLockoutPolicy.State {
        PINLockoutPolicy.State(
            attempts: attempts, lockedUntilEpoch: lockedUntilEpoch, lastAttemptEpoch: lastAttemptEpoch
        )
    }

    private var lockedUntil: Date? {
        lockoutState.lockedUntil()
    }

    private var isInputDisabled: Bool {
        lockedUntil != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                Image(systemName: isInputDisabled ? "lock.slash.fill" : "lock.shield.fill")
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
            .onAppear {
                if isLegacyPermanentlyLocked {
                    isLegacyPermanentlyLocked = false
                    applyLockout(PINLockoutPolicy.migratingLegacyPermanentLock(lockoutState, legacyLocked: true))
                }
            }
            .onReceive(cooldownTimer) { _ in
                guard lockedUntilEpoch > 0 else { return }
                let remaining = Int(lockedUntilEpoch - Date().timeIntervalSince1970)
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

    @ViewBuilder
    private var statusMessage: some View {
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
            Text("PIN 碼錯誤，請重試（剩餘嘗試：\(PINLockoutPolicy.remainingAttemptsBeforeCooldown(lockoutState))）")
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

    private func applyLockout(_ state: PINLockoutPolicy.State) {
        attempts = state.attempts
        lastAttemptEpoch = state.lastAttemptEpoch
        lockedUntilEpoch = state.lockedUntilEpoch
        cooldownSecondsLeft = max(0, Int(state.lockedUntilEpoch - Date().timeIntervalSince1970))
    }

    private func verifyPIN() {
        // 同一次驗證（`ParentPINProof.verify` 內部就是 `family.verifyAndMigratePIN`）：通過才有憑證。
        if let proof = ParentPINProof.verify(pin: pin, family: family) {
            // 同一組 PIN 驗證成功——與 PINEntryView 一樣把共用的嘗試紀錄歸零。
            attempts = 0
            lockedUntilEpoch = 0
            lastAttemptEpoch = 0
            onVerified()
            onVerifiedProof?(proof)
            dismiss()
        } else {
            showError = true
            pin = ""
            applyLockout(PINLockoutPolicy.registerFailure(lockoutState))
        }
    }
}
