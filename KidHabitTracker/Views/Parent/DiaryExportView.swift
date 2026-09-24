import SwiftUI
import SwiftData

/// 1.11 匯出批 — 家長端「日記備份」頁（設定 → 資料管理 → 日記備份）。
///
/// 列出「有日記」的小孩（篇數／總時長／佔用大小）→ 選一個 → 匯出成
/// zip（離線 HTML 相簿＋日記.json＋media 原檔）→ ShareLink 分享。
/// doodle / classic 雙風格：卡片走 doodleCardStyle（自帶 classic 分支），
/// 文字一律 parentFont / parentInk。
struct DiaryExportView: View {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.modelContext) private var modelContext
    @Query private var allProfiles: [UserProfile]

    /// 匯出進度快照（Sendable，才能從背景 task 的 callback 回寫 Binding）。
    private struct ExportProgress: Sendable {
        let done: Int
        let total: Int
    }

    /// 目前選中的小孩。
    @State private var selectedChildID: UUID?
    @State private var isExporting = false
    /// 匯出進度；nil = 尚未開始寫檔（抽 payload 階段）。
    @State private var exportProgress: ExportProgress?
    /// 匯出完成的 zip；非 nil 時顯示完成卡＋分享按鈕。
    @State private var exportedZipURL: URL?
    /// 完成卡顯示用：這份 zip 是誰的、幾篇、多大。
    @State private var exportedSummary: String?
    @State private var exportError: String?

    /// 每個小孩的日記統計。1.13：篇數／總長只讀 metadata（onAppear 當場
    /// 算）；佔用大小要開 blob，改在背景逐篇用臨時 context 算好再填
    /// （nil = 還在算）——主執行緒與主 context 完全不碰 externalStorage。
    private struct DiaryStats: Sendable {
        let count: Int
        let totalDuration: TimeInterval
        let totalBytes: Int64?
    }
    @State private var statsByChild: [UUID: DiaryStats] = [:]

    /// WP2：從總覽「另一台裝置刪除了『X』」卡進來時先選好那個小孩。
    init(preselectedChildID: UUID? = nil) {
        _selectedChildID = State(initialValue: preselectedChildID)
    }

    /// 1.17：和其他列出小孩的畫面同一個順序（`sortedInFamilyOrder`）。
    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }.sortedInFamilyOrder()
    }

    /// 只列有日記的小孩（規格：空狀態另外呈現）。
    private var childrenWithDiaries: [UserProfile] {
        children.filter { !($0.diaryEntries ?? []).isEmpty }
    }

    private var selectedChild: UserProfile? {
        childrenWithDiaries.first { $0.id == selectedChildID }
    }

    var body: some View {
        List {
            introSection
            if childrenWithDiaries.isEmpty {
                emptyStateSection
            } else {
                childPickerSection
                exportSection
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { DoodlePaperBackground() }
        .navigationTitle("日記備份")
        .navigationBarTitleDisplayMode(.inline)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("日記備份")
                    .parentFont(.doodleTitle(20))
                    .parentInk()
            }
        }
        .parentTint()
        .alert("匯出失敗", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("好", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
        .onAppear {
            recomputeStats()
            // 只有一個小孩有日記時直接預選，少點一下。
            if selectedChildID == nil, childrenWithDiaries.count == 1 {
                selectedChildID = childrenWithDiaries.first?.id
            }
            // 1.13：掃掉上次沒分享完就關 app／失敗半成品留下的匯出暫存。
            let current = exportedZipURL
            Task.detached(priority: .utility) {
                DiaryExportService.removeStaleExports(keeping: current)
            }
        }
        .onDisappear {
            // 1.13：離開備份頁＝分享結束，這份 zip 不再需要（sheet／popover
            // 蓋在上面時本頁不會 disappear，分享途中不會被刪）。
            discardExportedZip()
        }
    }

    // MARK: - Sections

    private var introSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                DoodleIconBadge(
                    systemName: "book.closed.fill",
                    tint: theme.ink,
                    fill: theme.blue.opacity(0.6),
                    size: 40
                )
                Text("把小孩的日記（原聲、照片、文字）打包成一個備份檔：解壓縮後打開 index.html，就是一本可以離線翻閱的日記相簿。備份檔可存到「檔案」、AirDrop 或雲端硬碟。")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .diaryExportCardRow(background: theme.cream)
        }
    }

    private var emptyStateSection: some View {
        Section {
            VStack(spacing: 12) {
                DoodleIconBadge(
                    systemName: "book.closed",
                    tint: theme.inkSoft,
                    fill: theme.cream,
                    size: 64
                )
                Text("還沒有日記")
                    .parentFont(.doodleHandwrite(18))
                    .parentInk()
                Text("等小孩在日記本錄下第一篇日記，就可以在這裡備份。")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                    .multilineTextAlignment(.center)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
            .doodleCardStyle(background: theme.paper)
            .doodleListRow(vertical: 12)
        }
    }

    private var childPickerSection: some View {
        Section {
            ForEach(childrenWithDiaries, id: \.id) { child in
                Button {
                    guard !isExporting else { return }
                    selectedChildID = child.id
                    // 換人後上一份結果不再對應，連檔案一起清掉。
                    discardExportedZip()
                } label: {
                    childRow(child)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .diaryExportCardRow(
                    background: selectedChildID == child.id ? theme.creamDeep : theme.paper
                )
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "選一個小孩"))
        }
    }

    private func childRow(_ child: UserProfile) -> some View {
        let stats = statsByChild[child.id]
        let isSelected = selectedChildID == child.id
        return HStack(spacing: 12) {
            AvatarView(
                name: child.name, iconName: child.avatarName,
                size: 36, showLabel: false, imageData: child.avatarImageData
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(child.name)
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                if let stats {
                    // 「日記 N 篇 · 總長 M:SS · 佔用 X MB」（佔用在背景算好才出現）
                    Text(String(localized: "日記 \(stats.count) 篇")
                         + " · "
                         + (stats.totalBytes.map {
                             String(localized: "總長 \(stats.totalDuration.diaryClockString) · 佔用 \(byteLabel($0))")
                         } ?? String(localized: "總長 \(stats.totalDuration.diaryClockString)")))
                        .parentFont(.doodleBody(12))
                        .parentInkSoft()
                }
            }
            Spacer(minLength: 8)
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3.weight(.semibold))
                .foregroundStyle(
                    isSelected
                        ? (parentStyle == .classic ? theme.primary : theme.ink)
                        : (parentStyle == .classic ? Color.secondary.opacity(0.4) : theme.inkSoft.opacity(0.4))
                )
        }
    }

    private var exportSection: some View {
        Section {
            if isExporting {
                HStack(spacing: 12) {
                    ProgressView()
                        .tint(parentStyle == .classic ? theme.primary : theme.ink)
                    if let progress = exportProgress {
                        Text("正在打包 \(progress.done) / \(progress.total)…")
                            .parentFont(.doodleBody(14))
                            .parentInk()
                    } else {
                        Text("正在準備日記…")
                            .parentFont(.doodleBody(14))
                            .parentInk()
                    }
                }
                .frame(maxWidth: .infinity)
                .diaryExportCardRow(background: theme.paper)
            } else if let zipURL = exportedZipURL {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        DoodleIconBadge(
                            systemName: "checkmark.circle.fill",
                            tint: theme.ink,
                            fill: theme.green.opacity(0.7),
                            size: 36
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("匯出完成！")
                                .parentFont(.doodleHandwrite(16))
                                .parentInk()
                            if let exportedSummary {
                                Text(exportedSummary)
                                    .parentFont(.doodleBody(12))
                                    .parentInkSoft()
                            }
                        }
                        Spacer()
                    }
                    ShareLink(item: zipURL) {
                        DoodleActionLabel(
                            text: String(localized: "分享備份檔"),
                            fill: theme.green
                        )
                    }
                    .buttonStyle(.plain)
                }
                .diaryExportCardRow(background: theme.cream)
            }

            if !isExporting {
                DiaryExportActionButton(
                    title: selectedChild.map {
                        String(localized: "匯出 \($0.name) 的日記")
                    } ?? String(localized: "匯出日記"),
                    disabled: selectedChild == nil
                ) {
                    startExport()
                }
                .diaryExportCardRow(background: theme.paper)
            }
        } footer: {
            DoodleSectionFooter(text: String(localized: "備份檔是通用的 zip：內含每篇日記的原聲錄音（m4a）、照片（jpg）、可離線瀏覽的相簿網頁（index.html）與結構化備份（日記.json）。"))
        }
    }

    // MARK: - Actions

    private func startExport() {
        guard let child = selectedChild, !isExporting else { return }
        isExporting = true
        exportProgress = nil
        // 1.13：上一份 zip 連目錄一起刪（舊版只把 URL 設 nil，tmp 會疊一份完整備份）。
        discardExportedZip()

        // 1.13：不再在 MainActor 一次抽出全部媒體——背景用 ModelContainer
        // 建串流來源，逐篇開臨時 context 讀、落檔、釋放。只帶 Sendable 的
        // id／name／container 過去。
        let childID = child.id
        let childName = child.name
        let container = modelContext.container

        // View struct 本身非 Sendable（@Query），detached task 只 capture
        // Sendable 的 Binding，結果 hop 回 MainActor 經 binding 回寫。
        let progressBinding = $exportProgress
        let zipBinding = $exportedZipURL
        let summaryBinding = $exportedSummary
        let errorBinding = $exportError
        let exportingBinding = $isExporting

        Task.detached(priority: .userInitiated) {
            do {
                let source = try DiaryExportService.makeSource(childID: childID, container: container)
                let zipURL = try DiaryExportService.export(
                    childName: childName,
                    source: source
                ) { done, total in
                    Task { @MainActor in
                        progressBinding.wrappedValue = ExportProgress(done: done, total: total)
                    }
                }
                let bytes = ((try? FileManager.default
                    .attributesOfItem(atPath: zipURL.path)[.size]) as? Int64) ?? 0
                let summary = zipURL.lastPathComponent + " · "
                    + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                await MainActor.run {
                    zipBinding.wrappedValue = zipURL
                    summaryBinding.wrappedValue = summary
                    exportingBinding.wrappedValue = false
                }
            } catch {
                let message = error.localizedDescription
                await MainActor.run {
                    errorBinding.wrappedValue = message
                    exportingBinding.wrappedValue = false
                }
            }
        }
    }

    /// 1.13：主執行緒只算 metadata（篇數、總長）；佔用大小丟背景逐篇算，
    /// 算好一個小孩就回填一個。
    private func recomputeStats() {
        var result: [UUID: DiaryStats] = [:]
        var pending: [UUID] = []
        for child in children {
            let entries = child.diaryEntries ?? []
            guard !entries.isEmpty else { continue }
            result[child.id] = DiaryStats(
                count: entries.count,
                totalDuration: entries.reduce(0) { $0 + $1.audioDuration },
                totalBytes: nil
            )
            pending.append(child.id)
        }
        statsByChild = result

        let container = modelContext.container
        let statsBinding = $statsByChild
        Task.detached(priority: .utility) {
            for childID in pending {
                guard let bytes = try? DiaryExportService.mediaByteCount(childID: childID, container: container) else {
                    continue
                }
                await MainActor.run {
                    guard let current = statsBinding.wrappedValue[childID] else { return }
                    statsBinding.wrappedValue[childID] = DiaryStats(
                        count: current.count,
                        totalDuration: current.totalDuration,
                        totalBytes: bytes
                    )
                }
            }
        }
    }

    /// 丟掉目前這份匯出結果（UI 狀態＋tmp 裡的整個工作目錄）。
    private func discardExportedZip() {
        if let zipURL = exportedZipURL {
            DiaryExportService.removeExport(at: zipURL)
        }
        exportedZipURL = nil
        exportedSummary = nil
    }

    private func byteLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Row card treatment（同 SettingsView.settingsCardRow 的配方）

private extension View {
    /// 標準列卡：doodle = 內距＋粗框卡＋list-row 調整；classic = 原生列。
    func diaryExportCardRow(background: Color) -> some View {
        modifier(DiaryExportCardRowModifier(background: background))
    }
}

private struct DiaryExportCardRowModifier: ViewModifier {
    var background: Color

    @Environment(\.parentUIStyle) private var parentStyle

    func body(content: Content) -> some View {
        if parentStyle == .classic {
            content
        } else {
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .doodleCardStyle(background: background, cornerRadius: 16)
                .doodleListRow(vertical: 3)
        }
    }
}

/// 日記備份頁的「匯出日記」鈕（元件型錄也用它示範停用樣式）。
/// - 經典簡約兩條路：1.16 原樣——`.plain`，沒選小孩時 45% 半透明。
/// - 1.17 B／C：`DoodleActionLabel` 自己畫實色停用樣式；按壓回饋改縮放，因為 `.plain` 在停用時
///   會被系統整顆淡化約 50%（iOS 26.5 實測），實色停用樣式就又變回半透明（§5.2）。
struct DiaryExportActionButton: View {
    let title: String
    let disabled: Bool
    let action: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        if parentStyle != .classic && !visualStyle.isLegacyLook {
            Button(action: action) {
                DoodleActionLabel(text: title, fill: theme.gold)
            }
            .buttonStyle(StylePressScaleButtonStyle())
            .disabled(disabled)
        } else {
            Button(action: action) {
                DoodleActionLabel(text: title, fill: theme.gold)
                    .opacity(disabled ? 0.45 : 1)
            }
            .buttonStyle(.plain)
            .disabled(disabled)
        }
    }
}
