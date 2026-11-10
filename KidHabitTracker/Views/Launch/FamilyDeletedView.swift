import SwiftUI
import SwiftData

/// WP1 item 1：偵測到這個家庭在雲端已被刪除時擋住畫面的那一頁。**App 不會自動清除任何
/// 資料**（以前會無聲清空本機，再經鏡射傳到同 Apple ID 的其他裝置）；這一頁讓使用者選：
///
///   ① 先匯出備份：家庭資料 JSON（和設定頁「匯出家庭資料」同一份）＋「日記備份」入口
///      （孩子的日記錄音與照片不在家庭資料裡）。
///   ② 保留這台的資料並離開這個家庭：只清家庭代碼與角色、停止家庭快照同步，本機資料留著；
///      之後設定頁出現「家庭代碼遺失」卡（輸入原本的代碼或建立新的）。
///      刪除是同一個 Apple ID 發出的（`notice.mayBeClearedByICloud`）：改成「關閉 iCloud 同步並保留
///      這台的資料」——另外關掉開關並請使用者重新開啟，不然刪除會經鏡射傳進來（第四輪審查）。
///   ③ 清除這台裝置的資料：和設定頁「離開家庭並清除這台裝置」同一條路——關同步、重新開啟後
///      在開資料庫前刪檔，不經鏡射傳到別的裝置（DeviceLocalWipe）。
///   ④ 稍後再說：這次開啟先不擋（家庭同步照樣停手），下次冷啟動再顯示。
///
/// 第四輪審查（兩路 must）：這一頁在 ContentView 排在選身分之前，孩子的裝置上任何人都看得到——
/// ①②③ 都要先過家長 PIN（和設定頁同一個 ParentPINGateSheet，1.17.6 起取代 VerifyDeletePINView）；清除每次都要，其他動作在這一頁
/// 通過一次即可。④ 不動任何資料，不需要 PIN（忘記 PIN 時也有出口）。
///
/// 這段期間家庭快照同步與旅行引擎一律停手（FamilySyncGate）；回前景重新查到家庭又回來了
/// （建立者恢復、標記撤回），ContentView 會自動拿掉這一頁。
struct FamilyDeletedView: View {
    let notice: FamilyDeletedNotice
    /// ④「稍後再說」：ContentView 記在 @State（不寫 UserDefaults），下次冷啟動再顯示。
    var onLater: () -> Void = {}

    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]

    /// 要先過家長 PIN 的動作。
    enum Action: String, Identifiable, CaseIterable {
        case exportFamily
        case diaryBackup
        case keep
        case clear

        var id: String { rawValue }

        /// 清除每次都要重新輸入 PIN（和設定頁一樣）；其他動作在這一頁通過一次即可。
        var requiresFreshPIN: Bool { self == .clear }

        /// 清除和設定頁的「清除這台裝置」同一句（SettingsView.pinPrompt）。
        var pinPrompt: String {
            self == .clear
                ? String(localized: "清除這台裝置的資料前，請再次輸入家長 PIN。")
                : String(localized: "這個動作需要家長同意，請輸入家長 PIN。")
        }
    }

    private enum PageSheet: Identifiable {
        case pin(Action)
        case diaryBackup

        var id: String {
            switch self {
            case .pin(let action): return "pin-\(action.rawValue)"
            case .diaryBackup: return "diaryBackup"
            }
        }
    }

    @State private var sheet: PageSheet?
    /// 這一頁已經通過一次家長 PIN（清除除外，每次都要）。
    @State private var parentVerified = false
    @State private var exportData: Data?
    @State private var showExporter = false
    @State private var exportError: String?
    @State private var confirmLeave = false
    @State private var confirmClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Spacer()
                    DoodleIconBadge(
                        systemName: "exclamationmark.icloud.fill",
                        tint: theme.ink,
                        fill: theme.red.opacity(0.45),
                        size: 70
                    )
                    Spacer()
                }
                .padding(.top, 24)

                Text(notice.title)
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)

                ForEach(Array(notice.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                    if notice.mayBeClearedByICloud && index > 0 {
                        // 同一個 Apple ID 發出的刪除：這台的資料隨時可能被清除，放大提示先匯出。
                        Label {
                            Text(paragraph)
                                .font(.body.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.appDangerFill.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                    } else {
                        Text(paragraph)
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if !notice.code.isEmpty {
                    HStack(spacing: 8) {
                        Text("原本的家庭代碼：")
                            .font(.subheadline)
                        // 等寬字：之後要在設定頁輸入原本的代碼時看得清楚（L／I、D／O）。
                        Text(notice.code)
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                            .accessibilityLabel(Text(notice.code.map(String.init).joined(separator: " ")))
                    }
                }

                backupCard
                keepCard
                clearCard
                laterCard
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color.appBackground.ignoresSafeArea())
        #if DEBUG
        // 驗證鉤子（simctl 可截圖但不能點）：-screenshotDeletedPageBottom 捲到底（「稍後再說」）；
        // -screenshotDeletedPageAction=clear|keep|exportFamily 直接走 request（先出 PIN）。
        .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-screenshotDeletedPageBottom") ? .bottom : .top)
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            guard args.contains("-screenshotMode"),
                  let arg = args.first(where: { $0.hasPrefix("-screenshotDeletedPageAction=") }),
                  let action = Action(rawValue: String(arg.dropFirst("-screenshotDeletedPageAction=".count))) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { request(action) }
        }
        #endif
        .fileExporter(
            isPresented: $showExporter,
            document: exportData.map { FamilyExportDocument(data: $0) },
            contentType: .json,
            defaultFilename: String(localized: "點點任務匯出")
        ) { _ in
            exportData = nil
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .pin(let action):
                if let family = families.primary {
                    // 1.17.6 D-P1-1：共用的 ParentPINGateSheet（鎖定持久化、和其他 PIN 閘同一組鎖定）。
                    ParentPINGateSheet(family: family, subtitle: action.pinPrompt, onVerified: {
                        parentVerified = true
                        // 等 PIN sheet 收起來再開下一個 sheet／alert（同設定頁的做法）。
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            perform(action)
                        }
                    })
                }
            case .diaryBackup:
                NavigationStack {
                    DiaryExportView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("完成") { sheet = nil }
                            }
                        }
                }
            }
        }
        .alert("無法匯出", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("好", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
        .alert(notice.keepConfirmTitle, isPresented: $confirmLeave) {
            Button("取消", role: .cancel) {}
            Button(notice.mayBeClearedByICloud ? String(localized: "關閉同步並保留") : String(localized: "離開家庭")) {
                keepDataAndLeave()
            }
        } message: {
            Text(notice.keepConfirmMessage)
        }
        .alert("清除這台裝置的資料？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("關閉同步並清除", role: .destructive) { clearThisDevice() }
        } message: {
            Text("這台會先關閉 iCloud 同步，再清除這台裝置上的資料（包含孩子的日記錄音、照片與旅行照片），完成後需要重新開啟 App。其他裝置不受影響。清除後無法復原，建議先匯出備份。")
        }
    }

    // MARK: - Cards

    private var backupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("先匯出備份（建議）")
                .font(.headline)
            Button {
                request(.exportFamily)
            } label: {
                Label("匯出家庭資料", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
            .disabled(families.isEmpty)

            Button {
                request(.diaryBackup)
            } label: {
                Label("日記備份", systemImage: "book.closed.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))

            Text("孩子的日記錄音與照片不在家庭資料裡，請用「日記備份」另外匯出。")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)

            // 1.17.1 第二輪 L5：還沒合併進家庭資料的星星變動筆數（家庭已被刪，不會再合併）。
            if let unmerged = Self.unmergedStarEventsText(Self.unmergedStarEvents(code: notice.code)) {
                Text(unmerged)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    /// L5 的筆數，以及它是不是上限（1.17.2 P3-11）。
    struct UnmergedStarEvents: Equatable, Sendable {
        var count: Int
        /// true＝拿不到 extras（A／已決定），筆數可能含已經合併、只是這台還沒收到確認的事件——文案說「最多 N 筆」。
        var isUpperBound: Bool

        static let zero = UnmergedStarEvents(count: 0, isUpperBound: false)
    }

    /// 1.17.1 第二輪 L5：這台 outbox 裡還沒合併進家庭資料的星星變動（committed 事件）。家庭被刪的清理只刪成員記錄、
    /// 不清 outbox（使用者選了保留或清除才清），所以這一頁讀得到。
    ///
    /// 1.17.2（P3-11）：committed 裡可能還有**已經套用、只是還沒被 prune** 的事件（成員要等下一輪讀到 A 才移除；
    /// 建立者寫入成功、本機還沒清 outbox 就被殺掉也會留下），直接數會偏多。家庭記錄已經不在、讀不到 A；
    /// 這台走過建立者路線的話，`AppliedMirror`（最近一次成功寫出去的 A／已決定）就是 extras，扣掉之後是確切筆數；
    /// 拿不到（成員裝置沒有鏡像）就只能說「最多 N 筆」。
    static func unmergedStarEvents(code: String, outbox: StarEventOutbox = .default(),
                                   creatorStore: CreatorSyncStore? = nil) -> UnmergedStarEvents {
        guard !code.isEmpty else { return .zero }
        let committed = outbox.committedEvents(code: code)
        guard !committed.isEmpty else { return .zero }
        guard let mirror = (creatorStore ?? CreatorSyncStore(directory: outbox.directory)).loadMirror(code: code) else {
            return UnmergedStarEvents(count: committed.count, isUpperBound: true)
        }
        let unresolved = MemberOutboxResolution.unresolved(committed, applied: mirror.applied, decided: mirror.decided)
        return UnmergedStarEvents(count: unresolved.count, isUpperBound: false)
    }

    /// 0 筆不顯示（開關從沒開過的家庭一定是 0）。拿不到 extras 時說「最多 N 筆」（P3-11）。
    static func unmergedStarEventsText(_ unmerged: UnmergedStarEvents) -> String? {
        let count = unmerged.count
        guard count > 0 else { return nil }
        if unmerged.isUpperBound {
            return String(localized: "這台最多還有 \(count) 筆星星變動沒能合併進家庭資料（有些可能已經合併、只是這台還沒收到確認），家庭已被刪除，不會再合併；匯出的家庭資料是這台目前的星星（已含這些變動）。")
        }
        return String(localized: "這台還有 \(count) 筆星星變動沒能合併進家庭資料，家庭已被刪除，不會再合併；匯出的家庭資料是這台目前的星星（已含這些變動）。")
    }

    private var keepCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                request(.keep)
            } label: {
                Label(notice.keepButtonTitle, systemImage: notice.mayBeClearedByICloud ? "icloud.slash" : "tray.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            // 不破壞資料的選項用紙色，和下方紅色的「清除」拉開（截圖驗證時兩顆太像）。
            .buttonStyle(.doodle(.ghost, fullWidth: true))

            Text(notice.keepFootnote)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var clearCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(role: .destructive) {
                request(.clear)
            } label: {
                Label("清除這台裝置的資料", systemImage: "iphone.slash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.danger, fullWidth: true))

            Text("只清除這台裝置，完成後需要重新開啟 App；其他裝置不受影響。")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// ④ 不動任何資料、不需要 PIN：孩子不必為了進 App 被迫做不可逆的選擇。
    private var laterCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                onLater()
            } label: {
                Text("稍後再說")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))

            Text("先不決定：這台可以照常使用，但不會和其他家人同步；下次開啟 App 時會再顯示這一頁。")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions

    /// 先過家長 PIN（清除每次都要；其他動作這一頁通過一次即可），再做動作。
    private func request(_ action: Action) {
        if parentVerified && !action.requiresFreshPIN {
            perform(action)
        } else if families.primary != nil {
            sheet = .pin(action)
        }
    }

    private func perform(_ action: Action) {
        switch action {
        case .exportFamily: exportFamilyData()
        case .diaryBackup: sheet = .diaryBackup
        case .keep: confirmLeave = true
        case .clear: confirmClear = true
        }
    }

    private func exportFamilyData() {
        guard let family = families.primary,
              let data = SettingsView.familyExportData(family: family, profiles: allProfiles) else {
            exportError = String(localized: "這台裝置上沒有可以匯出的家庭資料。")
            return
        }
        exportData = data
        showExporter = true
    }

    /// ②：只改 UserDefaults（FamilyDetach），不刪任何一列、不碰雲端。旅行引擎只作廢本機
    /// state，**不刪**任何共享 zone（由遠端觸發的流程一律不刪 zone）。同一個 Apple ID 發出的刪除
    /// 另外關掉 iCloud 同步並請使用者重新開啟（ContentView 顯示 KeepDataRelaunchView）。
    private func keepDataAndLeave() {
        if notice.mayBeClearedByICloud {
            FamilyDetach.keepDataAndStopSyncing()
        } else {
            FamilyDetach.keepDataAndLeave()
        }
        TravelShareIntro.hasShown = false
        Task { await TravelShareEngine.shared.resetState() }
        appState.logout()
    }

    /// ③：和設定頁的「離開家庭並清除這台裝置」同一條路（重新開啟後刪檔、不經鏡射）。
    private func clearThisDevice() {
        DeviceLocalWipe.armClearingLocalState()
        appState.logout()
    }
}
