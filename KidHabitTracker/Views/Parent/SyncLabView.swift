import SwiftData
import SwiftUI

/// §7.3 本機除錯覆寫的隱藏選單「同步實驗室」（SYNC_PR7_DESIGN.md §4）。
///
/// 入口：設定頁「版本」列連點 7 次 → `CloudKitSyncService.syncLabAvailable()`
/// （`DebugSwitchOverride` 的環境＋允許名單雙閘，App Store 環境 fail-closed）→
/// 家長 PIN → 這張 sheet。只有允許名單上的帳號在 sandbox／Xcode 環境看得到；
/// 不是產品畫面，用原生 Form（不走 candy／storybook 分支）。
///
/// 覆寫值進 `AppConfigSwitch.effectiveOn` 第 1 條與 `AppConfigSwitch.creatorStateWrite`（實測前必修 A）：
/// 影響**這台**的判定；這台是釘住的建立者時，也決定寫給全家的 extSyncState（開關與 generation）。
/// 不影響其他家庭。讀取端（`DebugOverrideContext.reading` → `DebugSwitchOverride.stored`）自帶同一道
/// 雙閘——就算這張 sheet 之外有人設了 UserDefaults，App Store 版也讀不到（雙保險）。
struct SyncLabView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    @AppStorage("familyCode") private var familyCode: String = ""

    private var syncService: CloudKitSyncService { .shared }

    /// `DebugSwitchOverride` 的 Bool? 攤平成 Picker 三態。
    enum OverrideChoice: String, CaseIterable, Identifiable {
        case follow, forceOn, forceOff
        var id: String { rawValue }

        var storedValue: Bool? {
            switch self {
            case .follow: return nil
            case .forceOn: return true
            case .forceOff: return false
            }
        }

        static func from(stored: Bool?) -> OverrideChoice {
            switch stored {
            case nil: return .follow
            case true?: return .forceOn
            case false?: return .forceOff
            }
        }
    }

    @State private var choice: OverrideChoice = .follow
    /// 1.17.4 審查補修：重複資料合併第二階段的本機開關（預設關閉，實機驗證後再開）。
    @AppStorage(DuplicateMergePhaseTwo.enabledKey) private var mergePhaseTwoEnabled = false
    @State private var isRefreshing = false

    var body: some View {
        NavigationStack {
            Form {
                overrideSection
                remoteSection
                duplicateMergeSection
                diagnosticsSection
            }
            .navigationTitle("同步實驗室")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                // 直接讀 UserDefaults 原值（不經 `stored` 的雙閘）：這裡只是把 Picker
                // 對到目前存的值；能打開這張 sheet 本身已通過雙閘。
                choice = OverrideChoice.from(
                    stored: UserDefaults.standard.object(forKey: DebugSwitchOverride.defaultsKey) as? Bool)
            }
        }
    }

    // MARK: - 覆寫三態

    private var overrideSection: some View {
        Section {
            Picker(String(localized: "本機開關覆寫"), selection: $choice) {
                Text("跟隨遠端開關").tag(OverrideChoice.follow)
                Text("強制開啟").tag(OverrideChoice.forceOn)
                Text("強制關閉").tag(OverrideChoice.forceOff)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .onChange(of: choice) { _, newValue in
                // ［清除覆寫］＝選回「跟隨遠端開關」（setStored(nil) 移除 key）。
                DebugSwitchOverride.setStored(newValue.storedValue)
            }
        } header: {
            Text("本機開關覆寫")
        } footer: {
            // 照實寫（實測前必修 A）：這台是建立家庭的裝置時，覆寫也決定寫給全家的開關與世代。
            Text("影響這台裝置的判定；這台是建立家庭的裝置時，也決定寫給全家的開關與世代。只用於 TestFlight 試跑，不影響其他家庭。")
        }
    }

    // MARK: - 遠端開關狀態

    private var remoteSection: some View {
        Section {
            if let cache = AppConfigCache.load() {
                Text(Self.verdictText(cache.verdict))
                Text("讀取時間：\(cache.fetchedAt.formatted(date: .abbreviated, time: .standard))")
                // 技術摘要（診斷 token，不是文案）：generation／minBuild／延遲時數。
                diagnosticRow(Self.configSummary(cache))
            } else {
                Text("從未成功讀取")
            }
            Button {
                refreshNow()
            } label: {
                if isRefreshing {
                    ProgressView()
                } else {
                    Text("立刻重讀開關")
                }
            }
            .disabled(isRefreshing)
        } header: {
            Text("遠端開關狀態")
        }
    }

    private func refreshNow() {
        isRefreshing = true
        Task {
            await syncService.refreshAppConfigNow()
            // §4-3：重讀後跑一輪 sync，讓 route／extSyncState 立刻反映新開關。
            if let family = families.primary {
                syncService.sync(family: family, profiles: allProfiles, context: modelContext)
            }
            isRefreshing = false
        }
    }

    // MARK: - 重複資料合併（1.17.4 審查補修）

    private var duplicateMergeSection: some View {
        Section {
            Toggle(String(localized: "允許自動移除合併後的空列（實機驗證後再開）"), isOn: $mergePhaseTwoEnabled)
            if let error = DuplicateMergeJournal.lastWriteError() {
                diagnosticRow("mergeJournal: \(error)")
            }
        } footer: {
            Text("重複資料合併的第二階段：這台匯出到 iCloud、再過 10 分鐘之後，刪掉合併時清空的列。預設關閉。")
        }
    }

    // MARK: - 診斷（全部既有屬性；redacted、不含家庭代碼與 Apple ID）

    private var diagnosticsSection: some View {
        Section {
            // 實測前必修第二輪（建議三）：「ext 那一行」＝這次開 App 最後讀到的 family-<code>，格式和實測腳本一致
            // （`ext on=… gen=… epoch=…`，epoch 只留前 8 碼；關閉中多帶 `offEpoch=…`）。分清「這次開 App 還沒讀到」、
            // 「雲端沒有記錄」與「記錄上沒有擴充欄位」，下一行是讀到的時間（覆寫還沒就緒、整輪不做的那一輪也會更新）。
            diagnosticRow(Self.extLine(syncService.lastFamilySwitchReading))
            if let reading = syncService.lastFamilySwitchReading {
                diagnosticRow(String(localized: "讀取時間：\(reading.readAt.formatted(date: .omitted, time: .standard))"))
            }
            // 實測前必修第二輪（建議一）：由關轉開被擋下（關閉之後家庭記錄還沒換過世代）。
            // 實測前必修第三輪（必修一）：只在建立者裝置出現（`switchReopenBlocked` 只替建立者裝置設）。
            if syncService.switchReopenBlocked {
                Text("家庭記錄在開關關閉之後還沒換過世代，開關不會重新打開。要重新打開，先在 CloudKit Console 把 appconfig-v1 的 generation 加 1，再按「立刻重讀開關」。")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            // 同步閘門這一輪讀到的覆寫（none／on／off／not-ready：not-ready＝環境或身分還沒讀到，那一輪整輪不做）。
            diagnosticRow("override: \(syncService.debugOverrideReading().diagnosticName)")
            diagnosticRow("state: \(Self.memberStateSummary(code: familyCode))")
            diagnosticRow("upload: \(String(describing: syncService.memberUploadState))")
            diagnosticRow("creatorRound: \(syncService.creatorRoundDiagnostic ?? "-")")
            diagnosticRow("memberRecord: \(syncService.memberRecordDiagnostic ?? "-")")
            // 1.17.4 L1：重複家庭資料（只讀）。第一行給人看（三語），之後是 token（id 前 8 碼、列數、分屬幾個 Family、照片數）。
            Text(DuplicateDiagnostics.displayLine(DuplicateDiagnostics.summary(families: families)))
                .font(.footnote)
            // token 可能重複（例如兩組同名各 2 個 id），用位置當 id。
            ForEach(Array(DuplicateDiagnostics.labTokens(familyCount: families.count,
                                                         rows: DuplicateDiagnostics.rows(families: families))
                        .enumerated()), id: \.offset) { _, token in
                diagnosticRow(token)
            }
        } header: {
            Text("診斷")
        }
    }

    private func diagnosticRow(_ text: String) -> some View {
        Text(text)
            .font(.system(.footnote, design: .monospaced))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
    }

    // MARK: - 文字

    static func verdictText(_ verdict: String) -> String {
        switch verdict {
        case AppConfigSwitch.Verdict.trusted.storageValue:
            return String(localized: "可信")
        case "impostor":
            return String(localized: "不可信")
        default:
            return String(localized: "無法驗證")
        }
    }

    static func configSummary(_ cache: AppConfigCache) -> String {
        var parts: [String] = []
        if let config = cache.config {
            parts.append("on=\(config.memberSyncEnabled)")
        }
        parts.append("gen=\(cache.lastKnownGeneration.map(String.init) ?? "-")")
        parts.append("minBuild=\(cache.lastKnownMinBuild.map(String.init) ?? "-")")
        parts.append("heldHours=\(cache.lastKnownHeldHours.map(String.init) ?? "-")")
        return parts.joined(separator: " ")
    }

    /// 「ext 那一行」（實測前必修第二輪建議三）。讀到開關或 epoch 時是診斷 token（`ext on=… gen=… epoch=…`，
    /// 不翻譯，實測腳本逐字比對）；另外三種情況是給人看的一句話（三語）。
    static func extLine(_ reading: FamilySwitchReading?) -> String {
        switch reading {
        case nil:
            return String(localized: "ext：這次開 App 還沒讀到家庭記錄")
        case .recordMissing?:
            return String(localized: "ext：雲端沒有這個家庭的記錄")
        case .noExtFields?:
            return String(localized: "ext：記錄上沒有擴充欄位（開關從沒開過）")
        case .ext(let snapshot, _)?:
            return "ext \(snapshot.summary)"
        }
    }

    /// `MemberSyncState.<code>`（UserDefaults，App 重啟也在）：上一輪的 route 與啟用狀態。
    static func memberStateSummary(code: String) -> String {
        guard let state = MemberSyncState.load(code: code) else { return "-" }
        return "role=\(state.role) activated=\(state.activated) gen=\(state.generation)"
    }
}
