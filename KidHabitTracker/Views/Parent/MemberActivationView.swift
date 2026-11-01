import SwiftData
import SwiftUI

/// §6.2 的全螢幕啟用畫面（規格 SYNC_1.17_SPEC.md §6.2／§6.3／§6.4／§6.5，
/// 設計 SYNC_PR5_DESIGN.md §6 的狀態機）。
///
/// 文案的五條硬要求（規格 §6.2「文案要點」逐條）：
///   1. 開頭就寫「**不會補送**」和「**會從這台移除**」，不能只寫「不會同步」；
///   2. 每一類列出筆數與前幾個名稱，可以展開成完整清單；
///   3. 星星要寫出**兩個數字**（這台 42 顆、家庭資料 37 顆）；
///   4. 明寫「開始之後，你在這台做的新修改都會正常傳回」；
///   5. 「暫時不要，維持單向」是獨立出口，維持 1.16 行為。
///
/// §6.3 的小孩獨立成一區，句子照抄規格，並附「匯出日記」入口——他的日記不在快照裡，
/// 刪掉就救不回來（F16），所以這一區**不會被自動移除**。
///
/// 進入這一頁一定要家長 PIN（§6.2、F16）；報告是空的時候根本不會走到這裡
/// （`MemberActivationCoordinator.prepare` 直接啟用，不打擾）。
///
/// PR7 驗收（必修 3／4／5、建議 3）：
///   * **呈現**：`ParentTabView` 的 fullScreenCover——成員這台需要檢視時自動跳出，之後可從設定頁
///     重新進入（兩者共用 `AppState.showMemberActivationReview`）。
///   * **暱稱**（§2.4）：開始之前、以及啟用完成卡上都能取；開始時先存，④ 寫記錄時就帶上。
///   * **備份的位置**：`backupHint` 寫的路徑＝設定頁實際的那一列（`PreActivationBackupsView.title`）。
///   * **風格**：照 DESIGN_1.17_STYLES.md 的分支順序——這一頁不一定在 ParentTabView 的環境裡
///     （截圖入口在 App 分支樹），所以自己依 `\.visualStyle` 注入 `\.parentUIStyle`：
///     經典簡約走原生、糖果貼紙／清爽繪本走 `\.styleTokens`（`parentFont`／`doodleCardStyle`…）。
struct MemberActivationView: View {

    let family: Family
    let profiles: [UserProfile]
    /// 啟用完成、或家長選「暫時不要」之後回到原本的畫面。
    var onFinished: () -> Void = {}

    /// `@State` 而不是傳進來就直接用：協調器帶著掃描結果與 `.review`／`.activating`
    /// 這些階段，跟著 `body` 每次重算而重建的話，家長的畫面會在任何一次
    /// re-render 時倒退回 `.scanning`。這裡只取第一次建立的那一個。
    @State private var coordinator: MemberActivationCoordinator

    init(family: Family, profiles: [UserProfile],
         coordinator: @autoclosure () -> MemberActivationCoordinator,
         onFinished: @escaping () -> Void = {}) {
        self.family = family
        self.profiles = profiles
        self.onFinished = onFinished
        let made = coordinator()
        _coordinator = State(wrappedValue: made)
        _nickname = State(wrappedValue: MemberRecordLabel.stored(code: made.code) ?? "")
    }

    @Environment(\.modelContext) private var modelContext
    // 雙向開啟 WP-Q：卡片拆成檔案下方的 struct 子 View 後，父層 body 不再直接讀 `theme`。照舊宣告：
    // 主題色切換時，這一頁本身和拆之前同一個時機重畫。
    @Environment(\.doodleTheme) private var theme
    @Environment(\.visualStyle) private var visualStyle

    @State private var showPINGate = false
    @State private var showDiaryExport = false
    @State private var showExporter = false
    @State private var showPrivacyInfo = false
    @State private var exportData: Data?
    /// §2.4 成員暱稱的草稿（預設是已存的暱稱，沒有就空白——不自動帶入裝置名稱或 Apple ID 名稱）。
    @State private var nickname: String

    /// §6.2「移除前會自動存一份備份檔，設定頁可以分享」：路徑寫的就是設定頁實際的位置
    /// （設定 → 資料管理 → `PreActivationBackupsView.title`；三語的字串一起改，測試釘住）。
    static var backupHint: String {
        String(localized: "移除前會自動存一份備份檔，可以在「設定 → 資料管理 → 雙向同步前的備份」找到。")
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
        ScrollView {
            // 雙向開啟 WP-Q（512 KB 主執行緒堆疊閘門：這一頁在 Debug 與 iOS 26.5／27.0 都溢位）：內容拆成檔案下方的
            // struct，這個 closure 只持有它們的輸入值（幾個 Binding／closure），卡片內容等 SwiftUI 各自呼叫 body
            // 才在另一個 frame 產生（1.17.0 (1) 真機當機的同一種修法）。畫面、修飾子順序、動作都和拆之前相同。
            MemberActivationContent(
                coordinator: coordinator,
                nickname: $nickname,
                showPINGate: $showPINGate,
                showDiaryExport: $showDiaryExport,
                showPrivacyInfo: $showPrivacyInfo,
                onExportBackup: exportBackup,
                onStart: startTwoWaySync,
                onDecline: declineTwoWaySync,
                onRetry: retryPrepare,
                onActivatedDone: finishAfterActivation,
                onFinished: onFinished
            )
            .parentInk()
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background { DoodlePaperBackground() }
        #if DEBUG
        // 截圖驗證（simctl 截得到、捲不動）：-screenshotScroll=nickname 捲到暱稱欄。
        .onAppear {
            guard ProcessInfo.processInfo.arguments.contains("-screenshotScroll=nickname") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                scrollProxy.scrollTo("activationNickname", anchor: .center)
            }
        }
        #endif
        }
        .parentTint()
        .task { await prepareIfNeeded() }
        .onChange(of: coordinator.phase) { _, phase in
            if phase == .locked { showPINGate = true }
        }
        .sheet(isPresented: $showPINGate) {
            ParentPINGateSheet(
                family: family,
                subtitle: String(localized: "開始雙向同步會改動這台的資料，請輸入家長 PIN。")
            ) {
                coordinator.unlock()
            }
        }
        .sheet(isPresented: $showDiaryExport) {
            NavigationStack {
                DiaryExportView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { showDiaryExport = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showPrivacyInfo) {
            // PR7 §5：啟用畫面不在 NavigationStack 裡，隱私頁用 sheet 呈現。
            NavigationStack {
                FamilySyncPrivacyView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { showPrivacyInfo = false }
                        }
                    }
            }
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportData.map { FamilyExportDocument(data: $0) },
            contentType: .json,
            defaultFilename: String(localized: "點點任務匯出")
        ) { _ in
            exportData = nil
        }
        // 經典簡約走原生、B／C 走 styleTokens：這一頁自己注入（見型別註解）。放在最外層，
        // 上面每一個 modifier 與它們呈現的 sheet 都讀得到。
        .environment(\.parentUIStyle, visualStyle.parentUIStyle)
    }

    // MARK: - 動作（按鈕在下方的 struct 裡，動作留在這裡：狀態與協調器都在這一層）

    /// 要點 5：「先匯出備份」是獨立按鈕；就算不按，開始時也會自動存一份。
    private func exportBackup() {
        exportData = coordinator.exportableBackupData(family: family, profiles: profiles)
        showExporter = exportData != nil
    }

    /// 「我知道了，開始雙向同步」。暱稱先存：④ 寫成員記錄時就帶上（`MemberRecordLabel.stored`），
    /// 建立家庭的那支手機第一次看到這台就認得出是誰。
    private func startTwoWaySync() {
        saveNicknameIfChanged()
        Task { await coordinator.activate(family: family, profiles: profiles, context: modelContext) }
    }

    /// 「暫時不要，維持單向」。
    private func declineTwoWaySync() {
        coordinator.decline()
        onFinished()
    }

    /// 失敗卡的「再試一次」。
    private func retryPrepare() {
        Task { await coordinator.prepare(family: family, profiles: profiles, context: modelContext) }
    }

    /// 啟用完成卡的「好」：暱稱先存再收起（報告是空的時候暱稱只剩那張卡能取，PR7 驗收必修 3）。
    private func finishAfterActivation() {
        saveNicknameIfChanged()
        onFinished()
    }

    // MARK: - 小工具

    /// 暱稱真的改了才寫（`MemberRecordLabel.set` 會修剪空白、空字串＝清掉）。
    private func saveNicknameIfChanged() {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (MemberRecordLabel.stored(code: coordinator.code) ?? "") else { return }
        MemberRecordLabel.set(trimmed, code: coordinator.code)
    }

    private func prepareIfNeeded() async {
        #if DEBUG
        // 截圖驗證鉤子（simctl 截得到、點不到）：-screenshotMemberActivation（App 分支樹的直接入口）
        // 與 -screenshotMemberActivationCover（ParentTabView 自動跳出的正式路徑）直接餵一份假報告，
        // 不碰 CloudKit。正式流程不會走到這裡。
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-screenshotMemberActivation") || args.contains("-screenshotMemberActivationCover") {
            coordinator.previewReview(MemberActivationCoordinator.sampleReport)
            return
        }
        #endif
        guard coordinator.phase == .idle else { return }
        await coordinator.prepare(family: family, profiles: profiles, context: modelContext)
    }
}

// MARK: - 內容（雙向開啟 WP-Q：從 MemberActivationView 的計算屬性拆成 struct 子 View）
//
// 真機主執行緒只有 1 MB。以前每一張卡是 `some View` 計算屬性，ScrollView 的 closure 要把整頁（四區、星星、
// 暱稱、按鈕）的 view 值攤在自己的 frame 上，型別也深到 runtime 第一次實例化時遞迴很多層——512 KB 閘門在
// `closure #1 in closure #1 in closure #1 in MemberActivationView.body.getter` 撞到 guard page。
// 拆成 nominal struct 後外層只存輸入值，卡片內容等 SwiftUI 各自呼叫 body 才在另一個 frame 產生。
// view 程式碼原樣搬過來，只把讀父層狀態的地方改成輸入值。

/// 標題＋依 `phase` 切換的那一張卡。
private struct MemberActivationContent: View {
    let coordinator: MemberActivationCoordinator
    @Binding var nickname: String
    @Binding var showPINGate: Bool
    @Binding var showDiaryExport: Bool
    @Binding var showPrivacyInfo: Bool
    let onExportBackup: () -> Void
    let onStart: () -> Void
    let onDecline: () -> Void
    let onRetry: () -> Void
    let onActivatedDone: () -> Void
    let onFinished: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            MemberActivationHeader(mode: coordinator.mode)
            switch coordinator.phase {
            case .idle, .scanning:
                MemberActivationProgressCard(text: "正在比對這台和家庭的資料…")
            case .locked:
                MemberActivationLockedCard(onUnlock: { showPINGate = true })
            case .review:
                MemberActivationReviewBody(
                    coordinator: coordinator,
                    nickname: $nickname,
                    showDiaryExport: $showDiaryExport,
                    showPrivacyInfo: $showPrivacyInfo,
                    onExportBackup: onExportBackup,
                    onStart: onStart,
                    onDecline: onDecline
                )
            case .activating:
                MemberActivationProgressCard(text: "正在存備份、把這台對齊家庭資料…")
            case .activated:
                MemberActivationActivatedCard(backupURL: coordinator.backupURL, nickname: $nickname,
                                              onDone: onActivatedDone)
            case .declined:
                MemberActivationDeclinedCard(onDone: onFinished)
            case .failed(let message):
                MemberActivationFailedCard(message: message, onRetry: onRetry, onLater: onFinished)
            }
        }
    }
}

// MARK: 標題

private struct MemberActivationHeader: View {
    let mode: MemberActivationMode

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(spacing: 12) {
            DoodleIconBadge(
                systemName: "arrow.triangle.2.circlepath.icloud.fill",
                tint: theme.ink,
                fill: theme.blue.opacity(0.45),
                size: 70
            )
            .accessibilityHidden(true)
            Text(title)
                .parentFont(.doodleDisplay(24))
                .parentInk()
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    private var title: String {
        switch mode {
        case .firstTime, .secondDevice: return String(localized: "開始雙向同步之前")
        case .generationChanged: return String(localized: "重新開始雙向同步之前")
        }
    }
}

// MARK: 四區 ＋ 小孩區

/// review 階段的整段內容（接在標題下面，和標題同一個 VStack 的間距）。
private struct MemberActivationReviewBody: View {
    let coordinator: MemberActivationCoordinator
    @Binding var nickname: String
    @Binding var showDiaryExport: Bool
    @Binding var showPrivacyInfo: Bool
    let onExportBackup: () -> Void
    let onStart: () -> Void
    let onDecline: () -> Void

    var body: some View {
        // 要點 1：開頭就寫「不會補送」與「會從這台移除」。
        Text(introText)
            .parentFont(.doodleHandwrite(16))
            .parentInk()
            .fixedSize(horizontal: false, vertical: true)

        if coordinator.mode == .generationChanged && coordinator.pendingStarEventCount > 0 {
            // 1.17.1 第二輪（B）：§6.5 也給保留；開著時這些事件的星星（本機值裡多出來的）會合併成一筆保留事件傳回去。
            MemberActivationPendingStarsNotice(count: coordinator.pendingStarEventCount,
                                               folded: coordinator.offersKeepLocalStars && coordinator.keepLocalStars)
        }

        MemberActivationChangeSection(title: String(localized: "只有這台有"), items: coordinator.report.localOnly)
        MemberActivationChangeSection(title: String(localized: "這台改過"), items: coordinator.report.locallyEdited)
        MemberActivationChangeSection(title: String(localized: "這台刪掉的"), items: coordinator.report.locallyDeleted)
        // 1.17.1：第一次啟用、有小孩這台的星星比家庭資料多時，才給「保留這台多出的星星」（預設開）。
        MemberActivationStarSection(
            diffs: coordinator.report.starDiffs,
            keepLocalStars: coordinator.offersKeepLocalStars
                ? Binding(get: { coordinator.keepLocalStars }, set: { coordinator.keepLocalStars = $0 })
                : nil
        )

        if !coordinator.report.localOnlyChildren.isEmpty {
            MemberActivationLocalOnlyChildrenCard(children: coordinator.report.localOnlyChildren,
                                                  onExportDiary: { showDiaryExport = true })
        }

        // PR7 驗收必修 3（§2.4）：第一次啟用時就能取暱稱——建立家庭那支手機的核准卡靠它認人。
        MemberActivationNicknameCard(nickname: $nickname)
            .id("activationNickname")

        MemberActivationReviewFooter(onPrivacyInfo: { showPrivacyInfo = true })

        MemberActivationActionButtons(onExportBackup: onExportBackup, onStart: onStart, onDecline: onDecline)
    }

    private var introText: String {
        let count = coordinator.report.changeCount
        switch coordinator.mode {
        case .firstTime:
            return String(localized: "這台裝置在之前只能單向同步的期間，有 \(count) 項修改沒有傳給建立家庭的那支手機。1.17 不會補送這些修改：開始雙向同步後，這台會改成和家庭的共同資料一致，下面這些修改會從這台移除。")
        case .secondDevice:
            return String(localized: "這台裝置上還有 \(count) 項修改沒有傳給建立家庭的那支手機（同一個 Apple ID 的其他裝置已經檢視過另一批）。1.17 不會補送這些修改：開始之後，這台會改成和家庭的共同資料一致，下面這些修改會從這台移除。")
        case .generationChanged:
            return String(localized: "雙向同步重新打開了。停用期間這台有 \(count) 項修改沒有傳給建立家庭的那支手機。1.17 不會補送這些修改：繼續之後，這台會改成和家庭的共同資料一致，下面這些修改會從這台移除。")
        }
    }
}

/// §6.5 換世代：這台還有沒傳回去的星星變動（也不會補送）。
private struct MemberActivationPendingStarsNotice: View {
    let count: Int
    /// 1.17.1 第二輪（B）：「保留這台多出的星星」開著——這些變動的星星會合併成一筆調整傳回去，不是「不會補送」。
    var folded: Bool = false

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Label {
            message
                .parentFont(.doodleHeadline(16))
                .parentInk()
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "star.slash.fill")
                .accessibilityHidden(true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.red.opacity(0.3),
                         classicBackground: Color.appDangerFill.opacity(0.35))
        .doodleShadowOffsetPadding()
    }

    private var message: Text {
        folded
            ? Text("這台有 \(count) 筆星星變動還沒傳回去。開著「保留這台多出的星星」時，它們的星星會合併成一筆調整傳回去。")
            : Text("這台有 \(count) 筆星星變動還沒傳回去，這些也不會補送。")
    }
}

/// 要點 2：筆數 ＋ 前幾個名稱，可以展開成完整清單。
private struct MemberActivationChangeSection: View {
    let title: String
    let items: [LegacyChangeItem]

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        if !items.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .parentFont(.doodleBody(14))
                                .parentInk()
                            if let detail = item.detail, !detail.isEmpty {
                                Text(detail)
                                    .parentFont(.doodleBody(12))
                                    .parentInkSoft()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 6)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(title)（\(items.count)）")
                        .parentFont(.doodleTitle(17))
                        .parentInk()
                    Text(preview)
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(background: theme.paper)
            .doodleShadowOffsetPadding()
        }
    }

    private var preview: String {
        let names = items.prefix(3).map(\.title)
        return items.count > names.count
            ? names.joined(separator: "、") + "…"
            : names.joined(separator: "、")
    }
}

/// 要點 3：星星一定要寫出兩個數字。
///
/// 1.17.1：整區一律展開（不收合），`keepLocalStars` 不是 nil 時（第一次啟用、有小孩這台比較多）多一個
/// 「保留這台多出的星星（建議）」，每個小孩多寫一行開始之後會變成幾顆。
private struct MemberActivationStarSection: View {
    let diffs: [StarDiffItem]
    var keepLocalStars: Binding<Bool>? = nil

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        if !diffs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("星星（\(diffs.count)）")
                    .parentFont(.doodleTitle(17))
                    .parentInk()
                if let keepLocalStars {
                    Toggle(isOn: keepLocalStars) {
                        Text("保留這台多出的星星（建議）")
                            .parentFont(.doodleHandwrite(16))
                            .parentInk()
                    }
                    .tint(theme.primary)
                    .accessibilityIdentifier("keepLocalStarsToggle")
                    Text("開著時，這台多出的星星會記成一筆調整，傳給建立家庭的裝置；關掉就以家庭資料為準。")
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(diffs) { diff in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(diff.childName)：這台 \(diff.localStars) 顆，家庭資料 \(diff.canonicalStars) 顆")
                            .parentFont(.doodleBody(14))
                            .parentInk()
                        if diff.totalDiffers {
                            Text("累積星星：這台 \(diff.localTotal) 顆，家庭資料 \(diff.canonicalTotal) 顆")
                                .parentFont(.doodleBody(12))
                                .parentInkSoft()
                        }
                        // 1.17.1 第二輪（A）：開始之後的值不等於家庭資料（這台還有會留在記錄上的事件）時，
                        // 沒給保留也要寫出開始後是幾顆，不然兩個數字一樣看不懂。
                        if keepLocalStars != nil || diff.afterStars != diff.canonicalStars {
                            outcome(for: diff, keeping: keepLocalStars?.wrappedValue ?? false)
                                .parentFont(.doodleBody(13))
                                .parentInk()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(background: theme.paper)
            .doodleShadowOffsetPadding()
        }
    }
}

private extension MemberActivationStarSection {
    /// 開始之後這個小孩會是幾顆（1.17.1）。只有「這台比較多」的小孩能保留；其他一律以家庭資料為準。
    /// 第二輪（A）：「會變成」寫的是開始之後真的會顯示的值（canonical ＋ 啟用後仍留著的這台自己的事件）。
    func outcome(for diff: StarDiffItem, keeping: Bool) -> Text {
        if diff.canKeepLocalStars && keeping {
            return Text("→ 開始後維持 \(diff.localStars) 顆，多出的 \(diff.keepCurrentDelta) 顆會傳給建立家庭的裝置")
        } else if diff.canKeepLocalStars || diff.afterStars != diff.canonicalStars {
            return Text("→ 開始後會變成 \(diff.afterStars) 顆")
        } else {
            return Text("→ 以家庭資料為準，\(diff.canonicalStars) 顆")
        }
    }
}

/// §6.3：句子照抄規格。這一區的小孩**不會被移除**，所以不能混進上面四區的數字。
private struct MemberActivationLocalOnlyChildrenCard: View {
    let children: [LegacyChangeItem]
    let onExportDiary: () -> Void

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("只在這台的小孩")
                .parentFont(.doodleTitle(17))
                .parentInk()
            ForEach(children) { child in
                Text("「\(child.title)」只在這台。1.17 不會把他送到其他裝置；他會留在這台，但不會同步。你也可以先匯出他的日記，再刪除。")
                    .parentFont(.doodleBody(14))
                    .parentInk()
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                onExportDiary()
            } label: {
                Label("匯出日記", systemImage: "book.closed.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.yellow.opacity(0.28),
                         classicBackground: theme.yellow.opacity(0.2))
        .doodleShadowOffsetPadding()
    }
}

/// §2.4 成員暱稱：開始前（review）與啟用完成卡共用。
private struct MemberActivationNicknameCard: View {
    @Binding var nickname: String

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(MemberNicknameText.sectionTitle)
                .parentFont(.doodleTitle(17))
                .parentInk()
            Text(MemberNicknameText.explanation)
                .parentFont(.doodleBody(13))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
            TextField(MemberNicknameText.placeholder, text: $nickname)
                .parentFont(.doodleHandwrite(16))
                .submitLabel(.done)
                .doodleFieldBox(fill: theme.paper)
                .accessibilityLabel(MemberNicknameText.title)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
        .doodleShadowOffsetPadding()
    }
}

/// 備份的位置、「新修改會正常傳回」、隱私說明頁入口。
private struct MemberActivationReviewFooter: View {
    let onPrivacyInfo: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(MemberActivationView.backupHint)
            // 要點 4：不寫這一句，家長會以為之後改這些項目也送不出去。
            Text("開始之後，你在這台做的新修改都會正常傳回。")
            // PR7 §5：F14／F23 隱私照實說明頁（§6 啟用畫面 footer 入口）。
            Button {
                onPrivacyInfo()
            } label: {
                Text("關於家庭同步資料").underline()
            }
            .buttonStyle(.plain)
        }
        .parentFont(.doodleBody(13))
        .parentInkSoft()
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: 按鈕

private struct MemberActivationActionButtons: View {
    let onExportBackup: () -> Void
    let onStart: () -> Void
    let onDecline: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            // 要點 5：「先匯出備份」是獨立按鈕；就算不按，開始時也會自動存一份。
            Button {
                onExportBackup()
            } label: {
                Label("先匯出備份", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))

            Button {
                onStart()
            } label: {
                Text("我知道了，開始雙向同步")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))

            Button {
                onDecline()
            } label: {
                Text("暫時不要，維持單向")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))

            Text("選「暫時不要」時，這台會維持現在的單向行為（看得到其他家人的修改，自己的修改不會傳出去）。之後可以在設定頁重新進來。")
                .parentFont(.doodleBody(13))
                .parentInkSoft()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: 其他狀態

/// 比對中／啟用中（轉圈＋一句說明）。
private struct MemberActivationProgressCard: View {
    let text: LocalizedStringKey

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text)
                .parentFont(.doodleBody(14))
                .parentInk()
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }
}

private struct MemberActivationLockedCard: View {
    let onUnlock: () -> Void

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("這台裝置有一些修改沒有傳給建立家庭的那支手機。請家長輸入 PIN，看看有哪些。")
                .parentFont(.doodleHandwrite(16))
                .parentInk()
                .fixedSize(horizontal: false, vertical: true)
            Button {
                onUnlock()
            } label: {
                Label("輸入家長 PIN", systemImage: "lock.shield.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
    }
}

private struct MemberActivationActivatedCard: View {
    let backupURL: URL?
    @Binding var nickname: String
    let onDone: () -> Void

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("這台已經開始雙向同步了。")
                .parentFont(.doodleTitle(17))
                .parentInk()
            Text("之後你在這台做的修改都會傳回家庭；其他家人的修改也會在建立家庭的那支手機合併後傳過來。")
                .parentFont(.doodleBody(14))
                .parentInk()
                .fixedSize(horizontal: false, vertical: true)
            if let url = backupURL {
                Text("備份檔：\(url.lastPathComponent)")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                Text(MemberActivationView.backupHint)
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 報告是空的時候不會經過 review（直接啟用），暱稱只剩這裡能取（PR7 驗收必修 3）。
            MemberActivationNicknameCard(nickname: $nickname)
            Button {
                onDone()
            } label: {
                Text("好").frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
    }
}

private struct MemberActivationDeclinedCard: View {
    let onDone: () -> Void

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("這台維持單向同步。")
                .parentFont(.doodleTitle(17))
                .parentInk()
            Text("看得到其他家人的修改，自己的修改不會傳出去。之後可以在設定頁重新檢視。")
                .parentFont(.doodleBody(14))
                .parentInk()
                .fixedSize(horizontal: false, vertical: true)
            Button {
                onDone()
            } label: {
                Text("好").frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
        .doodleShadowOffsetPadding()
    }
}

private struct MemberActivationFailedCard: View {
    let message: String
    let onRetry: () -> Void
    let onLater: () -> Void

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(message)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
            }
            Button {
                onRetry()
            } label: {
                Text("再試一次").frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
            Button {
                onLater()
            } label: {
                Text("稍後再說").frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.red.opacity(0.3),
                         classicBackground: Color.appDangerFill.opacity(0.35))
        .doodleShadowOffsetPadding()
    }
}

// MARK: - 1.17.1 第二輪（M1）：小孩端的入口

/// 小孩端總覽要不要顯示「需要家長在這台完成一次設定」（純邏輯，測試直接呼叫）。
///
/// T2（小孩自己用的 iPad）：§6 檢視只掛在家長區（`ParentTabView` 的自動跳出、設定頁入口），家長從不在
/// iPad 進家長區 → 這台永遠停在 1.16 單向，小孩在 iPad 送出的任務永遠不寫成員記錄。旗標
/// （`memberNeedsActivationReview`）只有成員路線會設，開關關閉時恆為 false，這條橫幅一次都不會出現。
/// 和家長區自動跳出的差別：不看「這次開 App 家長關過」——小孩端是常駐提示，家長關掉自動跳出不代表這台完成了。
enum ChildActivationBannerModel {
    static func shouldShow(needsReview: Bool, removedFromFamily: Bool,
                           hasFamily: Bool, familyCode: String) -> Bool {
        needsReview && !removedFromFamily && hasFamily && !familyCode.isEmpty
    }
}

/// 掛在小孩端總覽頂部（`TodayView` 的招呼列）：旗標為真時在上面多一張橫幅，點了 → 家長 PIN →
/// §6 檢視（和家長區同一個 `MemberActivationView`，全螢幕）。sheet／cover 掛在外層的 VStack 上，
/// 檢視完成、旗標收掉、橫幅消失時呈現中的畫面不會被一起拆掉。橫幅配色跟著 `doodleTheme`（四種風格、各調色盤）。
struct ChildActivationEntry: ViewModifier {

    @Environment(AppState.self) private var appState
    @Environment(\.doodleTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query private var families: [Family]
    @Query private var allProfiles: [UserProfile]
    @AppStorage("familyCode") private var familyCode = ""

    @State private var showPIN = false
    @State private var showReview = false

    private var syncService: CloudKitSyncService { .shared }

    private var showsBanner: Bool {
        ChildActivationBannerModel.shouldShow(needsReview: syncService.memberNeedsActivationReview,
                                              removedFromFamily: syncService.memberRemovedFromFamily,
                                              hasFamily: families.primary != nil,
                                              familyCode: familyCode)
    }

    func body(content: Content) -> some View {
        VStack(spacing: 20) {
            if showsBanner {
                banner
            }
            content
        }
        .sheet(isPresented: $showPIN) {
            if let family = families.primary {
                ParentPINGateSheet(
                    family: family,
                    subtitle: String(localized: "這台要由家長完成一次設定，請輸入家長 PIN。")
                ) {
                    // PIN sheet 收起之後再開檢視（同設定頁的 0.35 秒延遲，SwiftUI 才不會吞掉轉場中的呈現）。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showReview = true }
                }
            }
        }
        .fullScreenCover(isPresented: $showReview, onDismiss: finishReview) {
            if let family = families.primary {
                MemberActivationView(family: family, profiles: allProfiles,
                                     coordinator: syncService.makeActivationCoordinator(code: familyCode),
                                     onFinished: { showReview = false })
            }
        }
    }

    private var banner: some View {
        Button {
            showPIN = true
        } label: {
            HStack(spacing: 12) {
                DoodleIconBadge(systemName: "person.badge.key.fill", tint: theme.ink,
                                fill: theme.paper, size: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("需要家長在這台完成一次設定")
                        .font(.doodleHandwrite(16))
                        .foregroundStyle(theme.ink)
                        .multilineTextAlignment(.leading)
                    Text("請家長點這裡、輸入家長 PIN。完成之前，這台的任務和星星不會傳給全家。")
                        .font(.doodleBody(12.5))
                        .foregroundStyle(theme.inkSoft)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.inkSoft)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(background: theme.orange.opacity(0.35), border: theme.orangeText.opacity(0.5))
            .doodleShadowOffsetPadding()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("childActivationBanner")
    }

    /// 檢視收起（完成、暫時不要、稍後再說）：家長區這次開 App 不再自動跳，並立刻同步一輪
    /// （同 `ParentTabView.finishMemberActivationReview`：完成啟用的話下一輪才收掉旗標）。
    private func finishReview() {
        appState.memberActivationReviewDismissedThisSession = true
        guard let family = families.primary else { return }
        syncService.sync(family: family, profiles: allProfiles, context: modelContext)
    }
}
