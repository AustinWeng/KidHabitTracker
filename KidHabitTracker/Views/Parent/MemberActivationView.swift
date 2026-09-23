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
        _coordinator = State(wrappedValue: coordinator())
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme

    @State private var showPINGate = false
    @State private var showDiaryExport = false
    @State private var showExporter = false
    @State private var showPrivacyInfo = false
    @State private var exportData: Data?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                switch coordinator.phase {
                case .idle, .scanning:
                    scanningCard
                case .locked:
                    lockedCard
                case .review:
                    reviewBody
                case .activating:
                    activatingCard
                case .activated:
                    activatedCard
                case .declined:
                    declinedCard
                case .failed(let message):
                    failedCard(message)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color.appBackground.ignoresSafeArea())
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
    }

    // MARK: - 標題

    private var header: some View {
        VStack(spacing: 12) {
            DoodleIconBadge(
                systemName: "arrow.triangle.2.circlepath.icloud.fill",
                tint: theme.ink,
                fill: theme.blue.opacity(0.45),
                size: 70
            )
            Text(title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    private var title: String {
        switch coordinator.mode {
        case .firstTime, .secondDevice: return String(localized: "開始雙向同步之前")
        case .generationChanged: return String(localized: "重新開始雙向同步之前")
        }
    }

    // MARK: - 四區 ＋ 小孩區

    @ViewBuilder
    private var reviewBody: some View {
        // 要點 1：開頭就寫「不會補送」與「會從這台移除」。
        Text(introText)
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)

        if coordinator.mode == .generationChanged && coordinator.pendingStarEventCount > 0 {
            Label {
                Text("這台有 \(coordinator.pendingStarEventCount) 筆星星變動還沒傳回去，這些也不會補送。")
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "star.slash.fill")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appDangerFill.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        }

        section(title: String(localized: "只有這台有"), items: coordinator.report.localOnly)
        section(title: String(localized: "這台改過"), items: coordinator.report.locallyEdited)
        section(title: String(localized: "這台刪掉的"), items: coordinator.report.locallyDeleted)
        starSection

        if !coordinator.report.localOnlyChildren.isEmpty { localOnlyChildrenCard }

        VStack(alignment: .leading, spacing: 8) {
            Text("移除前會自動存一份備份檔，可以在「設定 → 匯出家庭資料」找到。")
            // 要點 4：不寫這一句，家長會以為之後改這些項目也送不出去。
            Text("開始之後，你在這台做的新修改都會正常傳回。")
            // PR7 §5：F14／F23 隱私照實說明頁（§6 啟用畫面 footer 入口）。
            Button {
                showPrivacyInfo = true
            } label: {
                Text("關於家庭同步資料").underline()
            }
            .buttonStyle(.plain)
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)

        actionButtons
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

    /// 要點 2：筆數 ＋ 前幾個名稱，可以展開成完整清單。
    @ViewBuilder
    private func section(title: String, items: [LegacyChangeItem]) -> some View {
        if !items.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.subheadline)
                            if let detail = item.detail, !detail.isEmpty {
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 6)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(title)（\(items.count)）").font(.headline)
                    Text(preview(of: items)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    /// 要點 3：星星一定要寫出兩個數字。
    @ViewBuilder
    private var starSection: some View {
        if !coordinator.report.starDiffs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("星星（\(coordinator.report.starDiffs.count)）").font(.headline)
                ForEach(coordinator.report.starDiffs) { diff in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(diff.childName)：這台 \(diff.localStars) 顆，家庭資料 \(diff.canonicalStars) 顆")
                            .font(.subheadline)
                        if diff.totalDiffers {
                            Text("累積星星：這台 \(diff.localTotal) 顆，家庭資料 \(diff.canonicalTotal) 顆")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    /// §6.3：句子照抄規格。這一區的小孩**不會被移除**，所以不能混進上面四區的數字。
    private var localOnlyChildrenCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("只在這台的小孩").font(.headline)
            ForEach(coordinator.report.localOnlyChildren) { child in
                Text("「\(child.title)」只在這台。1.17 不會把他送到其他裝置；他會留在這台，但不會同步。你也可以先匯出他的日記，再刪除。")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                showDiaryExport = true
            } label: {
                Label("匯出日記", systemImage: "book.closed.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.yellow.opacity(0.28), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 按鈕

    private var actionButtons: some View {
        VStack(spacing: 10) {
            // 要點 5：「先匯出備份」是獨立按鈕；就算不按，開始時也會自動存一份。
            Button {
                exportData = coordinator.exportableBackupData(family: family, profiles: profiles)
                showExporter = exportData != nil
            } label: {
                Label("先匯出備份", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))

            Button {
                Task { await coordinator.activate(family: family, profiles: profiles, context: modelContext) }
            } label: {
                Text("我知道了，開始雙向同步")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))

            Button {
                coordinator.decline()
                onFinished()
            } label: {
                Text("暫時不要，維持單向")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))

            Text("選「暫時不要」時，這台會維持現在的單向行為（看得到其他家人的修改，自己的修改不會傳出去）。之後可以在設定頁重新進來。")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 其他狀態

    private var scanningCard: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("正在比對這台和家庭的資料…").font(.subheadline)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private var lockedCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("這台裝置有一些修改沒有傳給建立家庭的那支手機。請家長輸入 PIN，看看有哪些。")
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                showPINGate = true
            } label: {
                Label("輸入家長 PIN", systemImage: "lock.shield.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private var activatingCard: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("正在存備份、把這台對齊家庭資料…").font(.subheadline)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private var activatedCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("這台已經開始雙向同步了。").font(.headline)
            Text("之後你在這台做的修改都會傳回家庭；其他家人的修改也會在建立家庭的那支手機合併後傳過來。")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            if let url = coordinator.backupURL {
                Text("備份檔：\(url.lastPathComponent)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button {
                onFinished()
            } label: {
                Text("好").frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private var declinedCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("這台維持單向同步。").font(.headline)
            Text("看得到其他家人的修改，自己的修改不會傳出去。之後可以在設定頁重新檢視。")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                onFinished()
            } label: {
                Text("好").frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private func failedCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(message).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.body)
            Button {
                Task { await coordinator.prepare(family: family, profiles: profiles, context: modelContext) }
            } label: {
                Text("再試一次").frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.primary, fullWidth: true))
            Button {
                onFinished()
            } label: {
                Text("稍後再說").frame(maxWidth: .infinity)
            }
            .buttonStyle(.doodle(.ghost, fullWidth: true))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appDangerFill.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - 小工具

    private func preview(of items: [LegacyChangeItem]) -> String {
        let names = items.prefix(3).map(\.title)
        return items.count > names.count
            ? names.joined(separator: "、") + "…"
            : names.joined(separator: "、")
    }

    private func prepareIfNeeded() async {
        #if DEBUG
        // 截圖驗證鉤子（simctl 截得到、點不到）：-screenshotMemberActivation 直接餵一份
        // 假報告進去，不碰 CloudKit。正式流程不會走到這裡。
        if ProcessInfo.processInfo.arguments.contains("-screenshotMemberActivation") {
            coordinator.previewReview(MemberActivationCoordinator.sampleReport)
            return
        }
        #endif
        guard coordinator.phase == .idle else { return }
        await coordinator.prepare(family: family, profiles: profiles, context: modelContext)
    }
}
