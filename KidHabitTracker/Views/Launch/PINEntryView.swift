import SwiftUI
import SwiftData
import Combine

// MARK: - PIN lockout policy (1.13 共用)

/// 家長 PIN 的嘗試次數／冷卻策略。1.12.2 定案為「第 3 次起冷卻、之後每錯一次
/// 加倍、上限 10 分鐘、超過 1 小時沒再試就歸零、永不永久鎖死」；1.13 (#4) 把它
/// 從 PINEntryView 抽出來，讓 ParentPINGateSheet（小孩端生日／相片閘門）共用
/// 同一組持久化 key——驗的是同一組家長 PIN，不該留一道「關掉重開就歸零」
/// 的側門。全部是純函式，狀態由呼叫端（@AppStorage）持有，方便單元測試。
enum PINLockoutPolicy {
    /// UserDefaults key——兩個閘門與設定頁「刪除所有家庭資料」共用。
    static let attemptsKey = "pinAttempts"
    static let lockedUntilKey = "pinLockedUntilEpoch"
    static let lastAttemptKey = "pinLastAttemptEpoch"
    /// 1.12.1 以前的永久鎖旗標：不再寫入 true，只在閘門出現時遷移成一次冷卻。
    static let legacyPermanentLockKey = "pinPermanentLock"

    static let attemptsBeforeCooldown = 3
    static let baseCooldownSeconds = 30
    static let maxCooldownSeconds = 600
    /// 距上次輸錯超過這麼久，錯誤次數歸零重計（避免日常誤觸跨天累積）。
    static let attemptResetInterval: TimeInterval = 3600
    /// 舊永久鎖遷移成的一次性冷卻長度。
    static let legacyLockCooldownSeconds = 600

    struct State: Equatable {
        var attempts: Int = 0
        /// 冷卻結束時刻（epoch 秒）；0 = 沒有冷卻。
        var lockedUntilEpoch: Double = 0
        /// 最後一次輸錯時刻（epoch 秒）；0 = 從未輸錯。
        var lastAttemptEpoch: Double = 0

        /// 尚在冷卻中時回傳解鎖時刻，否則 nil。
        func lockedUntil(now: Date = Date()) -> Date? {
            lockedUntilEpoch > now.timeIntervalSince1970
                ? Date(timeIntervalSince1970: lockedUntilEpoch) : nil
        }
    }

    /// 第 `attempts` 次（1-based）輸錯後要冷卻幾秒；未達門檻回 nil。
    /// 30s → 60s → 120s → … 上限 600s。
    static func cooldownSeconds(afterAttempt attempts: Int) -> Int? {
        guard attempts >= attemptsBeforeCooldown else { return nil }
        let doublings = attempts - attemptsBeforeCooldown
        // 30 × 2^5 已超過上限，之後不必再算（也避免溢位）。
        guard doublings < 8 else { return maxCooldownSeconds }
        return min(maxCooldownSeconds, baseCooldownSeconds << doublings)
    }

    /// 記一次輸錯：過期的冷卻先清掉；超過 `attemptResetInterval` 沒再嘗試就
    /// 歸零；再累加並套用新的冷卻。
    static func registerFailure(_ state: State, now: Date = Date()) -> State {
        var next = state
        let nowEpoch = now.timeIntervalSince1970
        if next.lockedUntilEpoch > 0, next.lockedUntilEpoch <= nowEpoch {
            next.lockedUntilEpoch = 0
        }
        if next.lastAttemptEpoch > 0, nowEpoch - next.lastAttemptEpoch > attemptResetInterval {
            next.attempts = 0
        }
        next.lastAttemptEpoch = nowEpoch
        next.attempts += 1
        if let seconds = cooldownSeconds(afterAttempt: next.attempts) {
            next.lockedUntilEpoch = now.addingTimeInterval(TimeInterval(seconds)).timeIntervalSince1970
        }
        return next
    }

    /// 冷卻前還剩幾次可以試（給「剩餘嘗試」文案）。
    static func remainingAttemptsBeforeCooldown(_ state: State) -> Int {
        max(0, attemptsBeforeCooldown - state.attempts)
    }

    /// 1.12.1 以前被永久鎖住的裝置：轉成一次 10 分鐘冷卻後自動解除。
    /// 沒有舊旗標時原樣回傳。
    static func migratingLegacyPermanentLock(_ state: State, legacyLocked: Bool, now: Date = Date()) -> State {
        guard legacyLocked else { return state }
        var next = state
        next.lockedUntilEpoch = now.addingTimeInterval(TimeInterval(legacyLockCooldownSeconds)).timeIntervalSince1970
        return next
    }

    /// 清掉所有持久化狀態（刪除所有家庭資料時用，讓同一台裝置重新開始
    /// 不會卡在上一個家庭的嘗試紀錄後面）。
    static func clearPersistedState(in defaults: UserDefaults = .standard) {
        for key in [attemptsKey, lockedUntilKey, lastAttemptKey, legacyPermanentLockKey] {
            defaults.removeObject(forKey: key)
        }
    }
}

// MARK: - PIN entry (launch gate into parent mode)

struct PINEntryView: View {
    let family: Family
    let parent: UserProfile
    /// 1.17.4（P2-4）：同一個家庭在這台的其他份（重複資料群組、不是預設 PIN）的 PIN 也接受。
    @Query private var allFamilies: [Family]
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    /// 1.17 第 5 批：選人畫面進家長模式的 PIN 閘門（`"default"` 的風格，B／C）。
    /// B／C 把系統白圓鍵盤、灰點與系統字換成兩種風格（§3 DoodlePINPadKey）；
    /// `.classic`（1.16）維持系統樣式原樣。
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    @State private var pin = ""
    @State private var showError = false

    // Lockout state — persisted across view re-opens so an attacker can't
    // reset the attempt counter by tapping Cancel and re-entering the sheet.
    // 1.13：策略與 key 統一在 PINLockoutPolicy，ParentPINGateSheet 共用同一組。
    @AppStorage(PINLockoutPolicy.attemptsKey) private var attempts = 0
    @AppStorage(PINLockoutPolicy.lockedUntilKey) private var lockedUntilEpoch: Double = 0
    /// 1.12.1 以前的永久鎖旗標——1.12.2 起不再產生，只在 onAppear 遷移成
    /// 一次 10 分鐘冷卻，讓已被鎖死的家庭解套（舊版沒有任何解鎖路徑）。
    @AppStorage(PINLockoutPolicy.legacyPermanentLockKey) private var isPermanentlyLocked = false
    /// 最後一次輸錯的時間：超過 1 小時沒再嘗試就把錯誤次數歸零，
    /// 避免日常誤觸跨天累積到鎖定門檻（1.12.2）。
    @AppStorage(PINLockoutPolicy.lastAttemptKey) private var lastAttemptEpoch: Double = 0
    /// 1.13 (#8)：「預設 PIN：0000」只在 PIN 還是預設值時顯示。isUsingDefaultPIN
    /// 要跑一次 PBKDF2（10 萬輪），所以在 onAppear 算一次快取，不放進 body
    /// 讓每按一個數字都重算。
    @State private var showsDefaultPINHint = false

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
                title: "輸入家長 PIN",
                symbol: lockedUntil != nil ? "lock.slash.fill" : "lock.fill",
                filledCount: pin.count,
                isDisabled: isInputDisabled,
                onDigit: appendDigit,
                onDelete: deleteDigit
            ) {
                if let unlockAt = lockedUntil {
                    VStack(spacing: 6) {
                        Text("輸入錯誤次數過多")
                        Text("請等待 \(cooldownSecondsLeft) 秒後重試")
                            .monospacedDigit()
                    }
                    .foregroundStyle(Color.appDanger)
                    .onAppear { cooldownSecondsLeft = max(0, Int(unlockAt.timeIntervalSinceNow)) }
                } else if showError {
                    Text("PIN 碼錯誤，請重試（剩餘嘗試：\(PINLockoutPolicy.remainingAttemptsBeforeCooldown(lockoutState))）")
                        .foregroundStyle(Color.appDanger)
                }
            } footer: {
                if showsDefaultPINHint {
                    Text("預設 PIN：0000")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear(perform: onAppearMigration)
            .onReceive(cooldownTimer) { _ in tickCooldown() }
        }
    }

    // MARK: 1.17 B／C

    private var styledBody: some View {
        let candy = visualStyle == .candy
        let locked = lockedUntil != nil
        return NavigationStack {
            VStack(spacing: 28) {
                Spacer()

                // B 主題糖果色圓／C 主題淡底圓；冷卻中換 §1 危險色組。
                DoodleIconBadge(
                    systemName: locked ? "lock.slash.fill" : "lock.fill",
                    tint: locked ? tokens.dangerText : nil,
                    fill: locked ? tokens.dangerFill : (candy ? tokens.candy : tokens.tint),
                    size: 84
                )

                Text("輸入家長 PIN")
                    .font(.styleDisplay(candy ? 24 : 26))
                    .foregroundStyle(tokens.ink)

                StylePINDots(filledCount: pin.count)
                    .padding(.vertical, 8)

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

                StylePINPad(isDisabled: isInputDisabled, onDigit: appendDigit, onDelete: deleteDigit)

                Spacer()

                if showsDefaultPINHint {
                    Text("預設 PIN：0000")
                        .font(.styleCaption(12.5))
                        .foregroundStyle(tokens.inkSoft)
                }
            }
            .padding()
            .background { StyleBackdrop(band: .warmGray) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                }
            }
            .onAppear(perform: onAppearMigration)
            .onReceive(cooldownTimer) { _ in tickCooldown() }
        }
    }

    // MARK: 1.16 原樣

    private var legacyBody: some View {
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
                    Text("PIN 碼錯誤，請重試（剩餘嘗試：\(PINLockoutPolicy.remainingAttemptsBeforeCooldown(lockoutState))）")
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

                if showsDefaultPINHint {
                    Text("預設 PIN：0000")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding()
            .background(Color.appBackground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear(perform: onAppearMigration)
            .onReceive(cooldownTimer) { _ in tickCooldown() }
        }
    }

    /// 出現時：算一次預設 PIN 提示；遷移 1.12.1 以前的永久鎖（轉成一次 10 分鐘冷卻後自動解除）。
    private func onAppearMigration() {
        showsDefaultPINHint = family.isUsingDefaultPIN
        if isPermanentlyLocked {
            isPermanentlyLocked = false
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

    /// 把策略算出來的新狀態寫回持久化欄位＋倒數顯示。
    private func applyLockout(_ state: PINLockoutPolicy.State) {
        attempts = state.attempts
        lastAttemptEpoch = state.lastAttemptEpoch
        lockedUntilEpoch = state.lockedUntilEpoch
        cooldownSecondsLeft = max(0, Int(state.lockedUntilEpoch - Date().timeIntervalSince1970))
    }

    private func verifyPIN() {
        let candidates = ParentPINCandidates.families(for: family, among: allFamilies)
        if candidates.contains(where: { $0.verifyAndMigratePIN(pin) }) {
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
            // 第 3 次起冷卻，之後每錯一次加倍（30s→60s→…上限 10 分鐘），
            // 永遠不會永久鎖死；冷卻時間持久化，關掉 sheet 不會重置。
            applyLockout(ParentPINCandidates.registerFailure(lockoutState, compared: candidates.count))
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
