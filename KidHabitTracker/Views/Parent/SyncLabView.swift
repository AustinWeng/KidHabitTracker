import SwiftData
import SwiftUI

/// §7.3 本機除錯覆寫的隱藏選單「同步實驗室」（SYNC_PR7_DESIGN.md §4）。
///
/// 入口：設定頁「版本」列連點 7 次 → `CloudKitSyncService.syncLabAvailable()`
/// （`DebugSwitchOverride` 的環境＋允許名單雙閘，App Store 環境 fail-closed）→
/// 家長 PIN → 這張 sheet。只有允許名單上的帳號在 sandbox／Xcode 環境看得到；
/// 不是產品畫面，用原生 Form（不走 candy／storybook 分支）。
///
/// 覆寫值只進 `AppConfigSwitch.effectiveOn` 第 1 條：影響**這台**的判定與
/// 「建立者寫 extSyncState 時採用的值」，不影響其他使用者。讀取端
/// （`DebugSwitchOverride.stored`）自帶同一道雙閘——就算這張 sheet 之外有人設了
/// UserDefaults，App Store 版也讀不到（雙保險）。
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
    @State private var isRefreshing = false

    var body: some View {
        NavigationStack {
            Form {
                overrideSection
                remoteSection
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
            // 照實寫：限允許名單的家庭在 TestFlight 試跑，效果只在這台。
            Text("只影響這台裝置的判定，用於 TestFlight 試跑；不影響其他使用者。")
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
            if let family = families.first {
                syncService.sync(family: family, profiles: allProfiles, context: modelContext)
            }
            isRefreshing = false
        }
    }

    // MARK: - 診斷（全部既有屬性；redacted、不含家庭代碼與 Apple ID）

    private var diagnosticsSection: some View {
        Section {
            diagnosticRow("state: \(Self.memberStateSummary(code: familyCode))")
            diagnosticRow("upload: \(String(describing: syncService.memberUploadState))")
            diagnosticRow("creatorRound: \(syncService.creatorRoundDiagnostic ?? "-")")
            diagnosticRow("memberRecord: \(syncService.memberRecordDiagnostic ?? "-")")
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

    /// `MemberSyncState.<code>`（UserDefaults，App 重啟也在）：上一輪的 route 與啟用狀態。
    static func memberStateSummary(code: String) -> String {
        guard let state = MemberSyncState.load(code: code) else { return "-" }
        return "role=\(state.role) activated=\(state.activated) gen=\(state.generation)"
    }
}
