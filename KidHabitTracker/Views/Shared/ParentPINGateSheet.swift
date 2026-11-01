import SwiftUI
import SwiftData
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
/// 1.17.4 審查補修（P2-4／P3-10）：驗家長 PIN 時接受哪些 Family、失敗怎麼計次。
///
/// 更新到 1.17.4 後主家庭（`primary`）固定成鏡射來、最早建立的那一份；iPad 加入時自己設的 PIN 屬於另一份。
/// 合併之前，家長入口也接受**同一個家庭在這台的其他份**（重複資料群組：小孩 id 有交集的 Family）的 PIN，
/// 但排除還是預設 PIN（0000）的那幾份——否則加入時沒改過 PIN 的那份會讓 0000 永遠通過。
/// 一次錯誤比對了 N 組 PIN，就算 N 次失敗（不然猜中機率放大 N 倍，等於替冷卻開側門）。
enum ParentPINCandidates {
    static func families(for family: Family, among all: [Family], alsoAccept: [Family] = []) -> [Family] {
        let live = all.filter { !$0.isDeleted }
        var group: [Family] = []
        if live.contains(where: { $0 === family }) {
            group = DuplicateFamilyDetector.relatedGroup(containing: family, in: live)
        }
        var result: [Family] = [family]
        for other in group + alsoAccept where !result.contains(where: { $0 === other }) && !other.isUsingDefaultPIN {
            result.append(other)
        }
        return result
    }

    static func registerFailure(_ state: PINLockoutPolicy.State, compared: Int,
                                now: Date = Date()) -> PINLockoutPolicy.State {
        var next = state
        for _ in 0..<max(1, compared) { next = PINLockoutPolicy.registerFailure(next, now: now) }
        return next
    }
}

struct ParentPINGateSheet: View {
    let family: Family
    var subtitle: String = String(localized: "這個動作需要家長同意，請輸入家長 PIN。")
    let onVerified: () -> Void
    /// 1.17「最近刪除」：復原／撤銷要帶著憑證呼叫模型（`ParentPINProof` 只在這裡鑄造）。
    var onVerifiedProof: ((ParentPINProof) -> Void)? = nil
    /// 1.17.4 合併卡：除了 `family` 之外也接受這些 Family 的 PIN（同一個家庭在這台有多份、各自設過 PIN）。
    /// 鎖定與冷卻照舊共用同一組 key。
    var alsoAccept: [Family] = []
    /// 1.17.4（P2-4）：同一個家庭在這台的其他份（重複資料群組）的 PIN 也接受。
    @Query private var allFamilies: [Family]
    @Environment(\.dismiss) private var dismiss
    /// 1.17 第 5 批：小孩端（我的頁的生日／相片）與家長端 B／C 用兩種風格的 PIN 閘門
    /// （§3 DoodlePINPadKey）；經典簡約的家長與 1.16 手繪 A 維持系統樣式原樣。
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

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

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            tabletBody
        } else if isStyled {
            styledBody
        } else {
            legacyBody
        }
    }

    private var tabletBody: some View {
        NavigationStack {
            TabletPINEntryContent(
                title: "請家長幫忙",
                subtitle: subtitle,
                symbol: isInputDisabled ? "lock.slash.fill" : "lock.shield.fill",
                filledCount: pin.count,
                isDisabled: isInputDisabled,
                onDigit: appendDigit,
                onDelete: deleteDigit
            ) {
                tabletStatusMessage
            } footer: {
                EmptyView()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear(perform: migrateLegacyLock)
            .onReceive(cooldownTimer) { _ in tickCooldown() }
        }
    }

    /// iPad 狀態文字隨 Dynamic Type 縮放；iPhone 保留原本的字型與版面。
    @ViewBuilder
    private var tabletStatusMessage: some View {
        if let unlockAt = lockedUntil {
            VStack(spacing: 4) {
                Text("輸入錯誤次數過多")
                    .font(.callout.weight(.semibold))
                Text("請等待 \(cooldownSecondsLeft) 秒後重試")
                    .font(.callout)
                    .monospacedDigit()
            }
            .foregroundStyle(tokens.dangerText)
            .onAppear { cooldownSecondsLeft = max(0, Int(unlockAt.timeIntervalSinceNow)) }
        } else if showError {
            Text("PIN 碼錯誤，請重試（剩餘嘗試：\(PINLockoutPolicy.remainingAttemptsBeforeCooldown(lockoutState))）")
                .font(.callout)
                .foregroundStyle(tokens.dangerText)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: 1.17 B／C

    private var styledBody: some View {
        let candy = visualStyle == .candy
        return NavigationStack {
            VStack(spacing: 22) {
                Spacer()

                DoodleIconBadge(
                    systemName: isInputDisabled ? "lock.slash.fill" : "lock.shield.fill",
                    tint: isInputDisabled ? tokens.dangerText : nil,
                    fill: isInputDisabled ? tokens.dangerFill : (candy ? tokens.candy : tokens.tint),
                    size: 84
                )

                VStack(spacing: 8) {
                    Text("請家長幫忙")
                        .font(.styleDisplay(candy ? 24 : 26))
                        .foregroundStyle(tokens.ink)
                    Text(subtitle)
                        .font(.styleBody(candy ? 15 : 14))
                        .foregroundStyle(tokens.inkSoft)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                StylePINDots(filledCount: pin.count)
                    .padding(.vertical, 8)

                styledStatusMessage

                StylePINPad(isDisabled: isInputDisabled, onDigit: appendDigit, onDelete: deleteDigit)

                Spacer()
            }
            .padding()
            .background { StyleBackdrop(band: .warmGray) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
            }
            .onAppear(perform: migrateLegacyLock)
            .onReceive(cooldownTimer) { _ in tickCooldown() }
        }
    }

    @ViewBuilder
    private var styledStatusMessage: some View {
        if let unlockAt = lockedUntil {
            VStack(spacing: 4) {
                Text("輸入錯誤次數過多")
                    .font(.styleTitle(15))
                Text("請等待 \(cooldownSecondsLeft) 秒後重試")
                    .font(.styleBody(14))
                    .monospacedDigit()
            }
            .foregroundStyle(tokens.dangerText)
            .onAppear { cooldownSecondsLeft = max(0, Int(unlockAt.timeIntervalSinceNow)) }
        } else if showError {
            Text("PIN 碼錯誤，請重試（剩餘嘗試：\(PINLockoutPolicy.remainingAttemptsBeforeCooldown(lockoutState))）")
                .font(.styleBody(14))
                .foregroundStyle(tokens.dangerText)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: 1.16 原樣

    private var legacyBody: some View {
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
            .onAppear(perform: migrateLegacyLock)
            .onReceive(cooldownTimer) { _ in tickCooldown() }
        }
    }

    /// 1.12.1 以前的永久鎖旗標：出現時遷移成一次冷卻（與 PINEntryView 相同）。
    private func migrateLegacyLock() {
        if isLegacyPermanentlyLocked {
            isLegacyPermanentlyLocked = false
            applyLockout(PINLockoutPolicy.migratingLegacyPermanentLock(lockoutState, legacyLocked: true))
        }
    }

    /// 每秒更新冷卻倒數；到點就解除。
    private func tickCooldown() {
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
        let candidates = ParentPINCandidates.families(for: family, among: allFamilies, alsoAccept: alsoAccept)
        if let proof = candidates.lazy.compactMap({ ParentPINProof.verify(pin: pin, family: $0) }).first {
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
            applyLockout(ParentPINCandidates.registerFailure(lockoutState, compared: candidates.count))
        }
    }
}
