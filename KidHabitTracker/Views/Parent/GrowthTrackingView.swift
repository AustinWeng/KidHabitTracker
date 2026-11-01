import SwiftUI
import SwiftData
import Charts

// MARK: - Metric picker model

enum GrowthMetric: String, CaseIterable, Identifiable {
    case height
    case weight

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .height: return String(localized: "身高")
        case .weight: return String(localized: "體重")
        }
    }

    var unit: String {
        switch self {
        case .height: return "cm"
        case .weight: return "kg"
        }
    }

    var kind: GrowthStandardsService.Kind {
        switch self {
        case .height: return .height
        case .weight: return .weight
        }
    }
}

// MARK: - GrowthTrackingView (S3.4.2)

/// Parent-side growth tracking: per-child measurements, WHO percentile
/// summary, Swift Charts curve over the WHO P3–P97 reference band, and the
/// record list with add/edit/delete (tombstoned + synced).
///
/// Visual language (方案 A): the child-side doodle vocabulary — ruled paper
/// background, ink-bordered cream cards with hard offset shadows, sticker
/// percentile chips, doodle fonts and a gold star on the latest chart point.
struct GrowthTrackingView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的卡片列拿掉硬陰影補位（見 doodleSection）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.dismiss) private var dismiss
    @Query private var allProfiles: [UserProfile]
    @Query private var families: [Family]

    @State private var selectedChildId: UUID?
    @State private var metric: GrowthMetric = .height
    @State private var showAddSheet = false
    @State private var editingRecord: GrowthRecord?
    @State private var showChildEditor = false
    @State private var pendingDeleteIds: [UUID] = []
    @State private var showDeleteConfirm = false
    /// WP2：另一台裝置刪除、等家長在總覽決定的小孩先隱藏（PendingChildDeletions）。
    @AppStorage(PendingChildDeletions.key) private var pendingChildDeletionsRaw = ""

    init(initialChild: UserProfile? = nil) {
        _selectedChildId = State(initialValue: initialChild?.id)
    }

    /// 1.17：和其他列出小孩的畫面同一個順序（`sortedInFamilyOrder`）；沒指定小孩時預設看第一個。
    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }.excludingPendingDeletion(pendingChildDeletionsRaw)
            .sortedInFamilyOrder()
    }

    private var selectedChild: UserProfile? {
        children.first { $0.id == selectedChildId } ?? children.first
    }

    /// 1.13: deterministic order (date → updatedAt → id) so a same-day record
    /// merged in from another device can't pose as "latest" only because it
    /// was inserted last.
    private var records: [GrowthRecord] {
        GrowthMath.chronological(selectedChild?.growthRecords ?? [])
    }

    /// Newest first, for the list section.
    private var recordsNewestFirst: [GrowthRecord] {
        Array(records.reversed())
    }

    private var needsProfileSetup: Bool {
        guard let child = selectedChild else { return false }
        return child.genderEnum == nil || child.birthDate == nil
    }

    var body: some View {
        ScrollViewReader { proxy in
            list
                #if DEBUG
                .task { await applyScreenshotScroll(proxy) }
                #endif
        }
        .navigationTitle("成長紀錄")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .parentToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                DoodleNavCircleButton(systemName: "chevron.left", accessibility: String(localized: "返回")) {
                    dismiss()
                }
            }
            ToolbarItem(placement: .principal) {
                Text("成長紀錄")
                    .parentFont(.doodleTitle(20))
                    .parentInk()
            }
            ToolbarItem(placement: .primaryAction) {
                DoodleNavCircleButton(systemName: "plus", accessibility: String(localized: "新增成長紀錄")) {
                    showAddSheet = true
                }
                .disabled(selectedChild == nil)
                // 1.17：B／C 由圓鈕自己畫實色停用樣式，40% 半透明只留給經典簡約。
                .classicDisabledOpacity(selectedChild == nil, 0.4)
            }
        }
        .sheet(isPresented: $showAddSheet) {
            if let child = selectedChild {
                GrowthRecordFormSheet(child: child, record: nil, onSaved: syncNow)
            }
        }
        .sheet(item: $editingRecord) { record in
            if let child = selectedChild {
                GrowthRecordFormSheet(child: child, record: record, onSaved: syncNow)
            }
        }
        .sheet(isPresented: $showChildEditor) {
            if let child = selectedChild {
                EditChildView(child: child)
            }
        }
        .confirmationDialog(
            "刪除這筆成長紀錄？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("刪除", role: .destructive) {
                deleteRecords(ids: pendingDeleteIds)
            }
            Button("取消", role: .cancel) {
                pendingDeleteIds = []
            }
        } message: {
            Text("刪除後，其他裝置同步時也會一併移除。")
        }
    }

    private var list: some View {
        List {
            if children.count > 1 {
                doodleSection {
                    childPicker
                }
            }
            if needsProfileSetup {
                doodleSection {
                    setupPromptCard
                }
            }
            if let child = selectedChild {
                if records.isEmpty {
                    doodleSection {
                        emptyStateCard
                    }
                } else {
                    doodleSection {
                        GrowthSummaryCard(
                            records: records,
                            gender: child.genderEnum,
                            birthDate: child.birthDate
                        )
                    }
                    doodleSection {
                        GrowthChartCard(
                            records: records,
                            gender: child.genderEnum,
                            birthDate: child.birthDate,
                            metric: $metric
                        )
                        .id(Self.chartAnchorID)
                    }
                    recordListSection
                    #if DEBUG
                    // iPad 畫面高、紀錄不夠長時捲不到曲線卡置頂：截圖模式補一段空白。
                    if Self.screenshotScrollToChart {
                        Color.clear
                            .frame(height: 1400)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    #endif
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { paperBackground }
    }

    private static let chartAnchorID = "growthChartCard"

    #if DEBUG
    /// 行銷截圖：`-screenshotGrowth=chart`（配 -screenshotMode）開頁後捲到曲線卡置頂。
    private static var screenshotScrollToChart: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-screenshotMode") && args.contains("-screenshotGrowth=chart")
    }

    private func applyScreenshotScroll(_ proxy: ScrollViewProxy) async {
        guard Self.screenshotScrollToChart else { return }
        try? await Task.sleep(for: .milliseconds(900))
        withAnimation(nil) { proxy.scrollTo(Self.chartAnchorID, anchor: .top) }
    }
    #endif

    // MARK: Doodle scaffolding

    /// Ruled notebook paper — the same vocabulary as the child-side screens.
    /// (Style-aware: classic renders the grouped-list background.)
    private var paperBackground: some View {
        DoodlePaperBackground()
    }

    /// A transparent, separator-less section wrapper so each card floats on
    /// the ruled paper with its hard doodle shadow un-clipped.
    /// Classic: a stock Section (the row keeps its system chrome).
    @ViewBuilder
    private func doodleSection<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if parentStyle == .classic {
            Section {
                content()
            }
        } else if !visualStyle.isLegacyLook {
            // 1.17 B／C：卡片是柔影、沒有硬陰影，不再補右 3／下 5；List 會把超出列高的
            // 柔影切成直線，所以交給 doodleListRow（下方間距放在列裡、卡片改貼身柔影）。
            Section {
                content()
                    .doodleListRow(vertical: 4, horizontal: 20)
            }
        } else {
            Section {
                content()
                    // Keep the hard offset shadow inside the row's bounds.
                    .padding(.trailing, DoodleTokens.shadowOffset.width)
                    .padding(.bottom, DoodleTokens.shadowOffset.height)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
        }
    }

    // MARK: Sub-views

    private var childPicker: some View {
        DoodleSegmentedPicker(
            options: children.map { ($0.id, $0.name) },
            selection: childSelectionBinding
        )
    }

    private var childSelectionBinding: Binding<UUID> {
        Binding(
            get: { selectedChild?.id ?? UUID() },
            set: { selectedChildId = $0 }
        )
    }

    private var setupPromptCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(theme.secondaryText)
                Text("設定性別與生日後可顯示 WHO 百分位")
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
            }
            Text("紀錄照常保存；補上資料後就能看到 \(selectedChild?.name ?? "")的生長曲線落在同齡孩子的哪個位置。")
                .parentFont(.doodleBody(14))
                .parentInkSoft()
            Button {
                showChildEditor = true
            } label: {
                Text("前往設定")
                    .parentFont(.doodleHandwrite(16))
            }
            .buttonStyle(.doodle(.secondary))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
    }

    private var emptyStateCard: some View {
        VStack(spacing: 14) {
            MascotView(mood: .thinking, size: 72)
            DoodleSpeechBubble {
                Text("還沒有成長紀錄！")
                    .parentFont(.doodleHandwrite(17))
                    .parentInk()
            }
            Text("記下第一筆身高體重，開始追蹤\(selectedChild?.name ?? String(localized: "孩子"))的成長吧！")
                .parentFont(.doodleBody(14))
                .parentInkSoft()
                .multilineTextAlignment(.center)
            Button {
                showAddSheet = true
            } label: {
                Label("新增紀錄", systemImage: "plus")
                    .parentFont(.doodleHandwrite(17))
            }
            .buttonStyle(.doodle(.primary))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 16)
        .doodleCardStyle(background: theme.cream)
    }

    private var recordListSection: some View {
        Section {
            ForEach(Array(recordsNewestFirst.enumerated()), id: \.element.id) { index, record in
                Button {
                    editingRecord = record
                } label: {
                    GrowthRecordRow(record: record)
                        .padding(.horizontal, parentStyle == .classic ? 0 : 14)
                        .padding(.vertical, parentStyle == .classic ? 0 : 10)
                        .doodleCardStyle(
                            background: index.isMultiple(of: 2) ? theme.paper : theme.cream,
                            cornerRadius: 16
                        )
                }
                .buttonStyle(.plain)
                .doodleListRow(vertical: 3)
            }
            .onDelete { offsets in
                // Stash ids, not offsets (S2.2.9 pattern) — a background
                // sync can reorder the array between swipe and confirm.
                pendingDeleteIds = offsets.map { recordsNewestFirst[$0].id }
                showDeleteConfirm = true
            }
        } header: {
            DoodleSectionHeader(text: String(localized: "所有紀錄"), font: .doodleTitle(17))
        }
    }

    // MARK: Actions

    private func deleteRecords(ids: [UUID]) {
        guard let child = selectedChild, let family = families.primary else { return }
        for id in ids {
            guard let victim = (child.growthRecords ?? []).first(where: { $0.id == id }) else { continue }
            // Tombstone BEFORE deleting so other devices delete instead of
            // resurrecting the record from their own snapshot.
            family.appendTombstone(id: victim.id, kind: .growth)
            modelContext.delete(victim)
        }
        pendingDeleteIds = []
        try? modelContext.save()
        syncNow()
    }

    private func syncNow() {
        guard let family = families.primary else { return }
        CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
    }
}

// MARK: - Doodle nav button

/// Shared toolbar button. Return/home actions use a light paper circle;
/// add and close actions retain their existing doodle treatment.
struct DoodleNavCircleButton: View {
    let systemName: String
    var accessibility: String = ""
    /// 1.15：放在內容區（非 toolbar）時系統不會補命中區——傳 44 讓可點範圍
    /// 擴到 44×44，視覺仍是 34pt 圓鈕。nil = toolbar；返回類命中區一律至少 44pt。
    var hitSize: CGFloat? = nil
    var action: () -> Void

    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: classic parent mode renders a plain system toolbar
    /// icon button instead of the gold doodle circle.
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17：B／C 改白圓＋柔影、不加墨框與硬陰影（§3 DoodleNavCircleButton）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    /// 1.17：B／C 的停用樣式由圓鈕自己畫（見 `styledButton`）。
    @Environment(\.isEnabled) private var isEnabled

    /// 返回、回總覽與離開家長模式共用外觀，不影響新增、關閉或破壞性動作。
    private var isReturnNavigation: Bool {
        switch systemName {
        case "chevron.left", "arrow.left", "house.fill": return true
        default: return false
        }
    }

    private var navigationHitSize: CGFloat? {
        isReturnNavigation ? max(hitSize ?? 44, 44) : hitSize
    }

    var body: some View {
        if parentStyle == .classic {
            Button(action: action) {
                Image(systemName: systemName)
                    .fontWeight(.semibold)
                    .frame(width: navigationHitSize, height: navigationHitSize)
                    .contentShape(Rectangle())
            }
            .tint(theme.primary)
            .accessibilityLabel(accessibility.isEmpty ? systemName : accessibility)
        } else if !visualStyle.isLegacyLook {
            styledButton
        } else {
            Button(action: action) {
                Image(systemName: systemName)
                    .font(.system(size: 14, weight: isReturnNavigation ? .semibold : .heavy))
                    .parentInk()
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(isReturnNavigation ? theme.paper : theme.gold))
                    .overlay(
                        Circle().stroke(
                            theme.ink.opacity(isReturnNavigation ? 0.18 : 1),
                            lineWidth: isReturnNavigation ? 1 : 2.5
                        )
                    )
                    .background(
                        Circle().fill(isReturnNavigation ? Color.clear : theme.ink).offset(x: 2, y: 3)
                    )
                    .frame(width: navigationHitSize, height: navigationHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibility.isEmpty ? systemName : accessibility)
        }
    }

    /// 1.17 §3／§2.4「頂列圓鈕」：B＝白圓＋藍柔影、墨色圖示；C＝白圓＋1.5pt 邊＋
    /// 中性柔影。視覺直徑：
    /// - 內容區（呼叫端傳 `hitSize`，例如旅行地點卡的關閉鈕）照規格 B 48、C 44。
    /// - 導覽列（`hitSize == nil`）：iOS 26 起系統替每個導覽列按鈕墊一顆 44pt 的
    ///   玻璃圓，這裡只畫墨色圖示，讓那顆玻璃圓當圓鈕本體——自己再畫白圓會變成
    ///   「玻璃圓裡再一顆白圓」（第 2 批前的 36pt 版），畫到 44pt 以上玻璃又會被撐成
    ///   橫向膠囊（實測）。iOS 17–25 沒有玻璃，才自己畫 44pt 白圓。導覽列的按鈕容器
    ///   會把影子切成方角，所以導覽列一律不加柔影。48 → 44 的原因見 DESIGN_1.17_STYLES.md §2.4 註。
    ///   返回類圖示的 label 明確保留 44pt 命中區，不依賴系統補足；仍不額外畫圓底。
    ///
    /// 停用（成長紀錄沒有小孩、旅行資料打不開時的「+」）：圖示換次要色 `inkSoft`；自己畫圓的
    /// 版本再換實色淡底（B 分隔線藍、C 暖灰）、拿掉影子——和 PIN 鍵、步進鈕同一套。
    /// 按壓回饋用 `StylePressScaleButtonStyle`（縮放、不改透明度）：`.plain` 在停用時會被
    /// 系統整顆淡化約 50%，實色停用樣式就白做了（§5.2 不用半透明）。
    @ViewBuilder
    private var styledButton: some View {
        let candy = visualStyle == .candy
        let iconColor: Color = isEnabled ? tokens.ink : tokens.inkSoft
        if hitSize == nil, #available(iOS 26, *) {
            Button(action: action) {
                Image(systemName: systemName)
                    .font(.system(size: candy ? 18 : 17, weight: isReturnNavigation ? .semibold : .heavy))
                    .foregroundStyle(iconColor)
                    .frame(width: isReturnNavigation ? 44 : 36, height: isReturnNavigation ? 44 : 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(StylePressScaleButtonStyle())
            .accessibilityLabel(accessibility.isEmpty ? systemName : accessibility)
        } else {
            let inToolbar = hitSize == nil
            let diameter: CGFloat = inToolbar ? 44 : (candy ? 48 : 44)
            let shadow: Color = inToolbar || !isEnabled ? .clear : (candy
                ? Color(red: 40 / 255, green: 120 / 255, blue: 200 / 255).opacity(0.16)
                : tokens.cardShadowColor)
            let fill: Color = isEnabled ? tokens.surface : (candy ? tokens.divider : tokens.warmGray)
            let hit = hitSize.map { max($0, diameter) }

            Button(action: action) {
                Image(systemName: systemName)
                    .font(.system(size: candy ? 18 : 17, weight: isReturnNavigation ? .semibold : .heavy))
                    .foregroundStyle(iconColor)
                    .frame(width: diameter, height: diameter)
                    .background(
                        Circle()
                            .fill(fill)
                            .shadow(color: shadow, radius: candy ? 7 : 5, x: 0, y: candy ? 6 : 4)
                    )
                    .overlay(
                        Circle().strokeBorder(candy ? Color.clear : tokens.cardBorder, lineWidth: 1.5)
                    )
                    .frame(width: hit, height: hit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(StylePressScaleButtonStyle())
            .accessibilityLabel(accessibility.isEmpty ? systemName : accessibility)
        }
    }
}

// MARK: - Doodle segmented picker

/// Hand-drawn segmented control: cream track with an ink border; the picked
/// segment gets the palette's primary fill with white text.
struct DoodleSegmentedPicker<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value

    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: classic parent mode renders the stock
    /// UISegmentedControl look (gray track, white floating segment).
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if parentStyle == .classic {
            classicBody
        } else if !visualStyle.isLegacyLook {
            styledBody
        } else {
            doodleBody
        }
    }

    /// 1.17（§5.1 第 2 批；§3 沒有單列，照分頁列與膠囊的語彙）：
    /// - B：白色圓角軌道＋藍柔影；選中＝`candy` 底、墨字 900（同分頁列選中項）
    /// - C：暖灰軌道、無影；選中＝白底＋1.5pt 邊＋中性柔影、主題 `text` 色字 900
    /// 未選中一律 `inkSoft` 700（B 白底 7.34、C 暖灰 5.23:1）。沒有墨框與硬陰影；
    /// 每一段含上下 4pt 軌道留白，命中區 48pt 高（§5.2 ≥ 44）。
    private var styledBody: some View {
        let candy = visualStyle == .candy
        let trackRadius = tokens.tileRadius
        let segmentRadius = trackRadius - 4

        return HStack(spacing: 4) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let picked = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.label)
                        .font(picked ? .styleTitle(15) : .styleBody(15))
                        .foregroundStyle(picked ? (candy ? tokens.ink : tokens.text) : tokens.inkSoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(
                            RoundedRectangle(cornerRadius: segmentRadius, style: .continuous)
                                .fill(picked ? (candy ? tokens.candy : tokens.surface) : .clear)
                                .shadow(color: picked && !candy ? tokens.cardShadowColor : .clear,
                                        radius: 4, x: 0, y: 2)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: segmentRadius, style: .continuous)
                                .strokeBorder(picked && !candy ? tokens.cardBorder : .clear, lineWidth: 1.5)
                        )
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: trackRadius, style: .continuous)
                .fill(candy ? tokens.surface : tokens.warmGray)
                .shadow(color: candy ? tokens.cardShadowColor : .clear, radius: 7, x: 0, y: 5)
        )
    }

    private var classicBody: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let picked = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.label)
                        .font(.subheadline.weight(picked ? .semibold : .regular))
                        .foregroundStyle(Color.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(picked ? Color(.systemBackground) : .clear)
                                .shadow(color: .black.opacity(picked ? 0.08 : 0), radius: 2, y: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(ParentClassicColors.fieldFill)
        )
    }

    private var doodleBody: some View {
        HStack(spacing: 4) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let picked = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.label)
                        .parentFont(.doodleHandwrite(16))
                        .foregroundStyle(picked ? .white : theme.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(picked ? theme.primary : .clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(theme.ink, lineWidth: picked ? 2 : 0)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: DoodleTokens.chipRadius, style: .continuous)
                .fill(theme.cream)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DoodleTokens.chipRadius, style: .continuous)
                .stroke(theme.ink, lineWidth: 2.5)
        )
        .background(
            RoundedRectangle(cornerRadius: DoodleTokens.chipRadius, style: .continuous)
                .fill(theme.ink)
                .offset(x: 2, y: 3)
        )
    }
}

// MARK: - Dashed ink divider

private struct DoodleDashedDivider: View {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 改 1pt 實線（§3「DoodleDashedLine」，B `#D6E6F5`、C `#ECE6DC`）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if parentStyle == .classic {
            Divider()
        } else if !visualStyle.isLegacyLook {
            Rectangle()
                .fill(tokens.divider)
                .frame(height: 1)
        } else {
            Line()
                .stroke(theme.ink.opacity(0.25), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
                .frame(height: 1.5)
        }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.width, y: rect.midY))
            return p
        }
    }
}

// MARK: - Summary card (最新狀態 + Δ + WHO 百分位)

private struct GrowthSummaryCard: View {
    let records: [GrowthRecord]   // chronological (GrowthMath.chronological)
    let gender: Gender?
    let birthDate: Date?

    @Environment(\.doodleTheme) private var theme
    /// 1.17 第 5 批：B／C 的量測數字用 Fredoka（§2.5 數字）。
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    /// 1.13: the card describes ONE record — the latest — so the header
    /// date, the two badges and the percentile chips never pair a new date
    /// with an older record's numbers. A value the latest record lacks
    /// shows "—" instead of borrowing it from an earlier one.
    private var latest: GrowthRecord? { records.last }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            deltaRows
            if gender != nil && birthDate != nil {
                DoodleDashedDivider()
                percentileBlock
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
    }

    // MARK: Latest values

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("最新狀態")
                        .parentFont(.doodleTitle(18))
                        .parentInk()
                    if let latest {
                        Text(latest.date.formatted(date: .abbreviated, time: .omitted))
                            .parentFont(.doodleBody(13))
                            .parentInkSoft()
                    }
                }
                Spacer()
                // 吉祥物點綴 — 星寶在摘要卡角落幫忙加油
                MascotView(mood: .cheer, size: 44)
            }
            HStack(spacing: 16) {
                measurementBadge(icon: "ruler", value: latest?.heightCm, unit: "cm")
                measurementBadge(icon: "scalemass", value: latest?.weightKg, unit: "kg")
            }
        }
    }

    /// Value from the latest record; "—" (soft) when that record lacks it.
    private func measurementBadge(icon: String, value: Double?, unit: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.subheadline)
                .fontWeight(.bold)
                // 1.17：B／C 的 `primary` 是淡色填色，圖示改讀字色版（經典簡約逐值不變）。
                .foregroundStyle(value == nil ? theme.inkSoft : theme.primaryText)
            if parentStyle != .classic && !visualStyle.isLegacyLook {
                Text(value.map { String(format: "%.1f", $0) + " " + unit } ?? "—")
                    .font(.styleNumber(22))
                    .foregroundStyle(value == nil ? tokens.inkSoft : tokens.ink)
            } else if let value {
                Text(String(format: "%.1f", value) + " " + unit)
                    .parentFont(.doodleDisplay(22))
                    .parentInk()
            } else {
                Text("—")
                    .parentFont(.doodleDisplay(22))
                    .parentInkSoft()
            }
        }
    }

    // MARK: Deltas

    /// Both lines always render once there are two records; a line whose
    /// window (30±10 / 180±30 days before the latest record) holds no
    /// record shows "—" rather than comparing against whatever is nearest.
    private var deltaRows: some View {
        Group {
            if records.count < 2 {
                Text("再多記錄幾次就能比較成長變化")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
            } else {
                let comparisons = GrowthMath.comparisons(records: records)
                let month = String(localized: "與上月相比")
                let halfYear = String(localized: "近半年成長")
                // One layout decision for both rows: if either is too long
                // for a single line, both stack (mixed rows look broken).
                ViewThatFits(in: .horizontal) {
                    VStack(alignment: .leading, spacing: 6) {
                        deltaLine(title: month, delta: comparisons.month, stacked: false)
                        deltaLine(title: halfYear, delta: comparisons.halfYear, stacked: false)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        deltaLine(title: month, delta: comparisons.month, stacked: true)
                        deltaLine(title: halfYear, delta: comparisons.halfYear, stacked: true)
                    }
                }
            }
        }
    }

    /// Title + baseline date ("vs 7/21"), then the values — side by side,
    /// or stacked on two lines when `stacked`. No baseline → "—".
    @ViewBuilder
    private func deltaLine(title: String, delta: GrowthMath.Delta?, stacked: Bool) -> some View {
        if let delta {
            let label = HStack(spacing: 6) {
                Text(title)
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                Text(baselineLabel(delta))
                    .parentFont(.doodleBody(12))
                    .parentInkSoft(0.8)
            }
            let values = Text(deltaText(delta))
                .parentFont(.doodleHandwrite(14))
                .parentInk()
            if stacked {
                VStack(alignment: .leading, spacing: 1) {
                    label
                    values
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    label
                    values
                }
            }
        } else {
            HStack(spacing: 6) {
                Text(title)
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
                Text("—")
                    .parentFont(.doodleHandwrite(14))
                    .parentInkSoft()
            }
        }
    }

    /// "vs 7/21" — the year is added only when it differs from the latest
    /// record's, e.g. a half-year baseline across New Year.
    private func baselineLabel(_ delta: GrowthMath.Delta) -> String {
        let sameYear = latest.map {
            Calendar.current.isDate($0.date, equalTo: delta.baselineDate, toGranularity: .year)
        } ?? true
        let day = sameYear
            ? delta.baselineDate.formatted(.dateTime.month(.defaultDigits).day())
            : delta.baselineDate.formatted(.dateTime.year().month(.defaultDigits).day())
        return String(localized: "vs \(day)")
    }

    /// "身高 +1.3 cm・體重 +0.5 kg". A metric only one side carries prints
    /// "身高 —" so the line doesn't silently drop it; a metric neither side
    /// has (weight-only families) is omitted. Values are rounded to 0.1
    /// first so a −0.04 change reads "+0.0", never "-0.0".
    private func deltaText(_ delta: GrowthMath.Delta) -> String {
        var parts: [String] = []
        if let dh = delta.height {
            parts.append(String(format: String(localized: "身高 %+.1f cm"), GrowthMath.roundedTenth(dh)))
        } else if delta.latestHeight != nil || delta.baselineHeight != nil {
            parts.append(String(localized: "身高 —"))
        }
        if let dw = delta.weight {
            parts.append(String(format: String(localized: "體重 %+.1f kg"), GrowthMath.roundedTenth(dw)))
        } else if delta.latestWeight != nil || delta.baselineWeight != nil {
            parts.append(String(localized: "體重 —"))
        }
        return parts.isEmpty ? "—" : parts.joined(separator: "・")
    }

    // MARK: WHO percentiles

    private struct Percentiles {
        var height: Double?
        var weight: Double?
        var weightBeyondWHOAge = false
        var bmi: Double?
    }

    /// Percentiles of the latest record only (same-record rule as the
    /// header) — nil chips for whatever it doesn't carry.
    private var percentiles: Percentiles {
        var result = Percentiles()
        guard let gender, let birthDate, let latest,
              let ageDays = latest.ageDays(birthDate: birthDate)
        else { return result }
        if let h = latest.heightCm {
            result.height = GrowthStandardsService.percentile(
                kind: .height, value: h, ageDays: ageDays, gender: gender
            )
        }
        if let w = latest.weightKg {
            result.weight = GrowthStandardsService.percentile(
                kind: .weight, value: w, ageDays: ageDays, gender: gender
            )
            if result.weight == nil,
               let maxAge = GrowthStandardsService.maxAgeDays(for: .weight, gender: gender),
               Double(ageDays) > maxAge {
                result.weightBeyondWHOAge = true
            }
        }
        if let bmi = latest.bmi {
            result.bmi = GrowthStandardsService.percentile(
                kind: .bmi, value: bmi, ageDays: ageDays, gender: gender
            )
        }
        return result
    }

    private var percentileBlock: some View {
        let p = percentiles
        return VStack(alignment: .leading, spacing: 10) {
            Text("WHO 生長百分位")
                .parentFont(.doodleHandwrite(14))
                .parentInkSoft()
            HStack(spacing: 10) {
                percentileChip(title: String(localized: "身高"), p: p.height, tilt: -1.2)
                percentileChip(title: String(localized: "體重"), p: p.weight, tilt: 1.0)
                percentileChip(title: "BMI", p: p.bmi, tilt: -0.8)
            }
            if let hp = p.height {
                Text("身高贏過約 \(GrowthMath.percentileInt(hp))% 的同齡孩子")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
            }
            if p.weightBeyondWHOAge {
                Text("10 歲後 WHO 改以 BMI 評估體位")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }
        }
    }

    @ViewBuilder
    private func percentileChip(title: String, p: Double?, tilt: Double) -> some View {
        if let p {
            DoodleStickerChip(
                text: "\(title) \(GrowthMath.percentileLabel(p))",
                tilt: tilt
            )
        } else {
            DoodleStickerChip(
                text: "\(title) —",
                fill: theme.paper,
                textColor: theme.inkSoft,
                tilt: tilt
            )
        }
    }
}

// MARK: - Chart card (Swift Charts + WHO reference band)

private struct GrowthChartCard: View {
    let records: [GrowthRecord]   // ascending
    let gender: Gender?
    let birthDate: Date?
    @Binding var metric: GrowthMetric

    @Environment(\.doodleTheme) private var theme
    /// Chart *content* (curves, band, gold star) is style-agnostic; only the
    /// axis chrome follows the parent UI style. AxisMarks aren't Views, so
    /// the style-aware helpers can't apply — branch on plain values here.
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的軸標籤不再用 Gaegu，資料點拿掉墨框（§2.5、§3）。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    /// 1.17 B／C：X 軸標籤與格線量到的數字（見 `GrowthAxisLabelPlan`）。經典簡約不寫入。
    @State private var axisLabelMetrics = GrowthAxisLabelMetrics()

    private var axisLabelFont: Font {
        parentStyle == .classic ? .caption2 : (isStyled ? .styleCaption(11) : .doodleHandwrite(11))
    }

    private var axisLabelColor: Color {
        parentStyle == .classic ? .secondary : theme.inkSoft
    }

    private var axisGridColor: Color {
        parentStyle == .classic
            ? Color.secondary.opacity(0.25)
            : theme.inkSoft.opacity(0.22)
    }

    private struct Measurement: Identifiable {
        let id: UUID
        let ageYears: Double
        let date: Date
        let value: Double
    }

    private static let daysPerYear = 365.2425

    /// Points of the child's own measurements for the current metric.
    /// `ageYears` is only meaningful when `birthDate` is set. With a birth
    /// date, a record dated before it has no age and is skipped (1.13 —
    /// it used to be drawn at age 0, dragging the X axis back to birth).
    private var measurements: [Measurement] {
        records.compactMap { record in
            guard let value = metricValue(of: record) else { return nil }
            var age = 0.0
            if let birthDate {
                guard let days = record.ageDays(birthDate: birthDate) else { return nil }
                age = Double(days) / Self.daysPerYear
            }
            return Measurement(id: record.id, ageYears: age, date: record.date, value: value)
        }
    }

    private func metricValue(of record: GrowthRecord) -> Double? {
        metric == .height ? record.heightCm : record.weightKg
    }

    /// Records of this metric dated before the birthday — listed below but
    /// not plottable on the age axis; the caption says so.
    private var skippedBeforeBirthCount: Int {
        guard let birthDate else { return 0 }
        return records.filter {
            metricValue(of: $0) != nil && $0.ageDays(birthDate: birthDate) == nil
        }.count
    }

    /// The newest measurement gets the gold star symbol.
    private var latestMeasurementID: UUID? { measurements.last?.id }

    /// Age mode (X = 年齡) needs a birth date; otherwise fall back to dates.
    private var usesAgeAxis: Bool { birthDate != nil }

    private var xDomain: ClosedRange<Double> {
        let xs = measurements.map(\.ageYears)
        guard let lo = xs.min(), let hi = xs.max() else { return 0...1 }
        let pad = max(0.25, (hi - lo) * 0.15)
        return max(0, lo - pad)...(hi + pad)
    }

    private struct ReferenceSeries: Identifiable {
        let percentile: Double
        let points: [GrowthStandardsService.CurvePoint]
        var id: Double { percentile }
    }

    private var referenceSeries: [ReferenceSeries] {
        guard usesAgeAxis, let gender else { return [] }
        let range = (xDomain.lowerBound * Self.daysPerYear)...(xDomain.upperBound * Self.daysPerYear)
        let points = GrowthStandardsService.referenceCurve(
            kind: metric.kind, gender: gender, ageDaysRange: range
        )
        return Dictionary(grouping: points, by: \.percentile)
            .map { ReferenceSeries(percentile: $0.key, points: $0.value.sorted { $0.ageDays < $1.ageDays }) }
            .sorted { $0.percentile < $1.percentile }
    }

    private var yDomain: ClosedRange<Double> {
        var values = measurements.map(\.value)
        values.append(contentsOf: referenceSeries.flatMap { $0.points.map(\.value) })
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        let pad = max(1, (hi - lo) * 0.08)
        return max(0, lo - pad)...(hi + pad)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DoodleSegmentedPicker(
                options: GrowthMetric.allCases.map { ($0, $0.displayName) },
                selection: $metric
            )

            Text("\(metric.displayName)（\(metric.unit)）")
                .parentFont(.doodleHandwrite(14))
                .parentInkSoft()

            if measurements.isEmpty {
                Text("這個項目還沒有紀錄")
                    .parentFont(.doodleBody(14))
                    .parentInkSoft()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 40)
            } else if usesAgeAxis {
                ageChart
                    .frame(height: 260)
                    // Breathing room so the trailing P-value labels never clip.
                    // 1.17 B／C：標籤改 SF Rounded bold 10（比 Gaegu 寬，「P97」約 19pt），
                    // 6pt 會讓標籤伸進卡片內距、被 B 的 4pt 白邊蓋成「P9」；新風格留
                    // 標籤寬＋2pt 間距，標籤收在卡片內容區裡。經典簡約兩條路照舊 6pt。
                    .padding(.trailing, isStyled ? 22 : 6)
                    // 1.17 B／C：X 軸最後一個標籤最右可以伸到這一層的右緣（見 GrowthAxisLabelPlan）。
                    // 這一層和圖表同原點（留白只加在右側），寬度就是圖表座標裡的右緣。
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        guard isStyled else { return }
                        recordAxisRightEdge(width)
                    }
            } else {
                dateChart
                    .frame(height: 260)
            }

            captionText
            if skippedBeforeBirthCount > 0 {
                Text("早於生日的紀錄（\(skippedBeforeBirthCount) 筆）未畫出")
                    .parentFont(.doodleBody(12))
                    .parentInkSoft()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
    }

    // MARK: Charts

    private var ageChart: some View {
        Chart {
            referenceContent
            measurementContentByAge
        }
        .chartXScale(domain: xDomain)
        .chartYScale(domain: yDomain)
        .chartXAxis {
            if isStyled {
                // 1.17 B／C：每個刻度都畫格線、都放標籤（量寬度要用），要不要標由
                // GrowthAxisLabelPlan 依實際量到的寬度決定——放不下就隔一個標一個、最後一個
                // 一定標；不標的只是看不見。Charts 內建的 greedy 會把中文最後一個標籤整個拿掉，
                // 不用。
                AxisMarks { value in
                    AxisGridLine()
                        .foregroundStyle(axisGridColor)
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            styledAgeAxisLabel(v, index: value.index, count: value.count)
                        }
                    }
                }
            } else {
                // 經典簡約兩條路：標籤的 view 型別維持原樣（在標籤裡面包 if／else，
                // Charts 的標籤位置就會差 1/3pt）。
                AxisMarks { value in
                    AxisGridLine()
                        .foregroundStyle(axisGridColor)
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            ageAxisText(v)
                        }
                    }
                }
            }
        }
        .chartYAxis { doodleYAxis }
        .chartOverlay { proxy in
            // 1.17 B／C：量 X 軸格線位置（見 GrowthAxisLabelPlan）。經典簡約不量、不畫東西。
            if isStyled {
                GeometryReader { geometry in
                    let tickXs = axisTickXs(proxy: proxy, geometry: geometry)
                    Color.clear
                        .onAppear { recordAxisTicks(tickXs) }
                        .onChange(of: tickXs) { _, new in recordAxisTicks(new) }
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func ageAxisText(_ ageYears: Double) -> some View {
        Text(Self.ageLabel(ageYears, span: xDomain.upperBound - xDomain.lowerBound))
            .font(axisLabelFont)
            .foregroundStyle(axisLabelColor)
    }

    /// 1.17 B／C 的 X 軸標籤。
    /// - 回報給 Charts 的是 1pt 寬、看不見的佔位：Charts 給標籤的寬度只到下一條格線，標籤比那寬時
    ///   會被挪去置中；佔位永遠比那窄，左緣就固定在「格線右邊一點」。看得見的字疊在佔位上，照
    ///   `GrowthAxisLabelPlan` 給的寬度往右畫（最後一個可以伸進右側留白）。
    /// - 不標的標籤只是不畫字（VoiceOver 也不念），佔位與量測照舊——每個刻度的寬度都量得到。
    /// - 還沒量齊之前（第一次排版）照 Charts 預設畫，量到後馬上換成計畫。
    @ViewBuilder
    private func styledAgeAxisLabel(_ ageYears: Double, index: Int, count: Int) -> some View {
        let label = ageAxisText(ageYears)
            .lineLimit(1)
            // 最後一道防線：給到的寬度還是放不下才縮，最多縮到 70%。
            .minimumScaleFactor(0.7)
        Group {
            if let plan = GrowthAxisLabelPlan.make(count: count, metrics: axisLabelMetrics) {
                ageAxisText(ageYears)
                    .lineLimit(1)
                    .hidden()
                    .frame(width: 1, alignment: .leading)
                    .overlay(alignment: .leading) {
                        if let width = plan.widths[index] {
                            label.frame(width: width, alignment: .leading)
                        }
                    }
                    .accessibilityHidden(plan.widths[index] == nil)
            } else {
                label
            }
        }
        .background {
            // 自然寬度：同字型、不受 Charts 給的寬度限制。值一起回報（刻度換了寬度可能沒變）。
            ageAxisText(ageYears)
                .fixedSize()
                .hidden()
                .onGeometryChange(for: GrowthAxisMeasuredLabel.self) {
                    GrowthAxisMeasuredLabel(value: ageYears, width: $0.size.width)
                } action: { measured in
                    recordAxisLabel(index, measured)
                }
        }
    }

    // 量測只在數字真的變了才寫回（每寫一次整張圖重畫一次）。
    private func recordAxisLabel(_ index: Int, _ measured: GrowthAxisMeasuredLabel) {
        if axisLabelMetrics.values[index] != measured.value {
            axisLabelMetrics.values[index] = measured.value
        }
        if abs((axisLabelMetrics.naturalWidths[index] ?? -.infinity) - measured.width) > 0.25 {
            axisLabelMetrics.naturalWidths[index] = measured.width
        }
    }

    /// 1.17 B／C：格線位置用 Charts 的公開 API 換算（標籤 view 回報不出自己在圖表裡的位置）。
    private func recordAxisTicks(_ tickXs: [Int: CGFloat]) {
        let changed = tickXs.count != axisLabelMetrics.tickXs.count
            || tickXs.contains { abs((axisLabelMetrics.tickXs[$0.key] ?? -.infinity) - $0.value) > 0.25 }
        if changed { axisLabelMetrics.tickXs = tickXs }
    }

    private func axisTickXs(proxy: ChartProxy, geometry: GeometryProxy) -> [Int: CGFloat] {
        guard let plotFrame = proxy.plotFrame else { return [:] }
        let plotMinX = geometry[plotFrame].minX
        var xs: [Int: CGFloat] = [:]
        for (index, value) in axisLabelMetrics.values {
            if let x = proxy.position(forX: value) { xs[index] = plotMinX + x }
        }
        return xs
    }

    private func recordAxisRightEdge(_ edge: CGFloat) {
        guard abs((axisLabelMetrics.rightEdge ?? -.infinity) - edge) > 0.25 else { return }
        axisLabelMetrics.rightEdge = edge
    }

    private var dateChart: some View {
        Chart {
            ForEach(measurements) { m in
                LineMark(
                    x: .value("日期", m.date),
                    y: .value(metric.displayName, m.value)
                )
                .foregroundStyle(theme.primaryText)
                .lineStyle(StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
            }
            ForEach(measurements) { m in
                PointMark(
                    x: .value("日期", m.date),
                    y: .value(metric.displayName, m.value)
                )
                .symbol { measurementSymbol(isLatest: m.id == latestMeasurementID) }
            }
        }
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks { _ in
                AxisGridLine()
                    .foregroundStyle(axisGridColor)
                AxisValueLabel()
                    .font(axisLabelFont)
                    .foregroundStyle(axisLabelColor)
            }
        }
        .chartYAxis { doodleYAxis }
    }

    /// Y axis on the leading edge — the trailing edge belongs to the WHO
    /// percentile labels, which would otherwise overlap the value labels.
    private var doodleYAxis: some AxisContent {
        AxisMarks(position: .leading) { _ in
            AxisGridLine()
                .foregroundStyle(axisGridColor)
            AxisValueLabel()
                .font(axisLabelFont)
                .foregroundStyle(axisLabelColor)
        }
    }

    @ChartContentBuilder
    private var referenceContent: some ChartContent {
        ForEach(referenceSeries) { series in
            ForEach(series.points) { pt in
                LineMark(
                    x: .value("年齡", pt.ageDays / Self.daysPerYear),
                    y: .value(metric.displayName, pt.value),
                    series: .value("線", "P\(Int(series.percentile))")
                )
                .foregroundStyle(Self.referenceColor(series.percentile, theme: theme))
                .lineStyle(Self.referenceStroke(series.percentile))
            }
            // 右緣 P 值小標籤（P3/P15/P50/P85/P97）
            if let last = series.points.last {
                PointMark(
                    x: .value("年齡", last.ageDays / Self.daysPerYear),
                    y: .value(metric.displayName, last.value)
                )
                .symbolSize(0)
                .annotation(position: .trailing, spacing: 2) {
                    // Chart chrome: match the axis-label sizing (the classic
                    // parentFont bucket is too large for this cramped gutter
                    // and truncates to "…").
                    Text("P\(Int(series.percentile))")
                        .font(parentStyle == .classic ? .system(size: 9) : (isStyled ? .styleCaption(10) : .doodleHandwrite(10)))
                        .foregroundStyle(axisLabelColor)
                }
            }
        }
    }

    @ChartContentBuilder
    private var measurementContentByAge: some ChartContent {
        ForEach(measurements) { m in
            LineMark(
                x: .value("年齡", m.ageYears),
                y: .value(metric.displayName, m.value),
                series: .value("線", "實測")
            )
            .foregroundStyle(theme.primaryText)
            .lineStyle(StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
            .interpolationMethod(.monotone)
        }
        ForEach(measurements) { m in
            PointMark(
                x: .value("年齡", m.ageYears),
                y: .value(metric.displayName, m.value)
            )
            .symbol { measurementSymbol(isLatest: m.id == latestMeasurementID) }
        }
    }

    /// Ink-outlined data points; the most recent measurement is a gold star.
    /// 1.17 B／C：最新一筆是 §1.5 的星星（B 黃＋墨色細框、C 同色圓角星），其他點
    /// 沒有墨框——B 白邊的主題深色點、C 白底＋主題按鈕色圈（同外框按鈕的語彙）。
    @ViewBuilder
    private func measurementSymbol(isLatest: Bool) -> some View {
        if isStyled {
            if isLatest {
                StyleStar(size: 22)
            } else if visualStyle == .candy {
                Circle()
                    .fill(tokens.ringStrong)
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                    .frame(width: 12, height: 12)
            } else {
                Circle()
                    .fill(tokens.surface)
                    .overlay(Circle().strokeBorder(tokens.button, lineWidth: 2.5))
                    .frame(width: 12, height: 12)
            }
        } else if isLatest {
            StarShape()
                .fill(theme.starIcon)
                .overlay(
                    StarShape().stroke(theme.ink, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
                )
                .frame(width: 22, height: 22)
        } else {
            Circle()
                .fill(theme.primary)
                .overlay(Circle().stroke(theme.ink, lineWidth: 1.8))
                .frame(width: 11, height: 11)
        }
    }

    // MARK: Captions & helpers

    @ViewBuilder
    private var captionText: some View {
        if !referenceSeries.isEmpty, let gender {
            Text("虛線為 WHO \(gender.displayName)參考帶（P3／P15／P50／P85／P97）")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
        } else if usesAgeAxis, gender != nil, metric == .weight {
            Text("10 歲後 WHO 不再提供體重參考曲線，改以 BMI 評估")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
        } else if gender == nil || birthDate == nil {
            Text("設定性別與生日後會顯示 WHO 參考帶")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
        }
    }

    private static func referenceColor(_ percentile: Double, theme: DoodleTheme) -> Color {
        percentile == 50
            ? theme.inkSoft.opacity(0.65)
            : theme.inkSoft.opacity(0.38)
    }

    /// P50 stays a solid (slightly darker) line; the other percentiles turn
    /// into hand-drawn dashes.
    private static func referenceStroke(_ percentile: Double) -> StrokeStyle {
        percentile == 50
            ? StrokeStyle(lineWidth: 1.4)
            : StrokeStyle(lineWidth: 1.1, dash: [4, 4])
    }

    private static func ageLabel(_ value: Double, span: Double) -> String {
        span > 3
            ? String(format: String(localized: "%.0f 歲"), value)
            : String(format: String(localized: "%.1f 歲"), value)
    }
}

// MARK: - X axis label plan (1.17 B／C)

/// 成長曲線 X 軸標籤量到的數字（pt）。`GrowthChartCard` 在 B／C 用它算 `GrowthAxisLabelPlan`；
/// 經典簡約兩條路不量也不用。座標系：圖表本身（原點在圖表左上角，右側留白那一層和它同原點）。
struct GrowthAxisLabelMetrics: Equatable {
    /// 各刻度（index）的值——標籤自己回報，供 `ChartProxy` 換算格線位置。
    var values: [Int: Double] = [:]
    /// 各刻度標籤照自然寬度排的寬度（實際排版量到）。
    var naturalWidths: [Int: CGFloat] = [:]
    /// 各刻度格線的 x（`ChartProxy.position(forX:)`＋繪圖區左緣）。
    var tickXs: [Int: CGFloat] = [:]
    /// 標籤最右能到哪：圖表加上右側 P 值留白那一層的右緣。
    var rightEdge: CGFloat?
}

/// 標籤回報的一筆量測：刻度值＋自然寬度（`onGeometryChange` 用它判斷有沒有變）。
struct GrowthAxisMeasuredLabel: Equatable, Sendable {
    let value: Double
    let width: CGFloat
}

/// 1.17 B／C 成長曲線 X 軸：標哪幾個刻度、每個標籤給多寬（純值計算，測試見 GrowthAxisLabelPlanTests）。
///
/// B／C 的 SF Rounded bold 11 比 Gaegu 寬：英文「7.2 yrs」一個接一個黏在一起，最後一個標籤只分到
/// 「格線到繪圖區右緣」那一段、被截成「8.2…」。這裡用**實際量到**的標籤寬度決定（不看語言）：
/// - 全部放得下（每個標籤加最小間距不超過刻度間距）→ 全部標。
/// - 放不下 → 隔一個刻度標一個（0、2、4…）。最後一個刻度（最接近目前年齡）一定標；倒數第二個標籤
///   和它相撞就讓位。格線照畫。
/// - 每個要標的標籤給到下一個要標的標籤前（留最小間距），最後一個給到右緣，可以伸進右側留白；
///   還是放不下才由 `minimumScaleFactor(0.7)` 縮字（最後一道防線）。
struct GrowthAxisLabelPlan: Equatable {
    /// 要標的刻度 index。
    let visible: Set<Int>
    /// 要標的標籤各給多寬（pt）。
    let widths: [Int: CGFloat]

    /// 兩個標籤的文字框之間至少留的空白（pt）。文字框已含字的左右邊距，2pt 時字面之間約 3–5pt；
    /// 中文 B 的「8.0 歲」框寬 32.7、刻度間距 36.3（iPhone 17 Pro）還放得下，英文「7.2 yrs」36.6 放不下。
    static let minimumGap: CGFloat = 2
    /// 最後一個標籤和右緣之間留的邊距（pt）。
    static let edgeMargin: CGFloat = 2
    /// Charts 把 X 軸標籤的左緣放在格線右邊約 4–4.3pt（iOS 26.5 實測），這裡抓 4.5。只影響最後一個
    /// 標籤離右緣還剩多少：估少了頂多多伸進 2pt 邊距，右側還有 P 值留白與卡片內距。
    static let labelInset: CGFloat = 4.5
    /// 自然寬度量到的是小數，給寬度時多留一點，免得捨入誤差讓字被縮小。
    static let slack: CGFloat = 0.5

    /// 量測還不齊（第一次排版前、刻度數或刻度值變了還沒量到）時回 nil：呼叫端照 Charts 預設畫。
    static func make(count: Int, metrics: GrowthAxisLabelMetrics) -> GrowthAxisLabelPlan? {
        guard count > 0, let rightEdge = metrics.rightEdge else { return nil }
        var natural: [CGFloat] = []
        var tickX: [CGFloat] = []
        for index in 0..<count {
            guard let width = metrics.naturalWidths[index], let x = metrics.tickXs[index] else { return nil }
            natural.append(width)
            tickX.append(x)
        }
        let last = count - 1
        let lastRoom = rightEdge - edgeMargin - (tickX[last] + labelInset)
        func gapRoom(_ index: Int, _ next: Int) -> CGFloat { tickX[next] - tickX[index] - minimumGap }

        // 只看相鄰標籤會不會撞。最後一個離右緣太近時隔開也沒用（它能用的寬度只看右緣），
        // 交給縮字。
        let allFit = (0..<last).allSatisfy { natural[$0] <= gapRoom($0, $0 + 1) }
        var shown: [Int]
        if allFit {
            shown = Array(0...last)
        } else {
            shown = Array(stride(from: 0, to: last, by: 2)) + [last]
            // 倒數第二個標籤和最後一個相撞就讓位（可能連讓幾個，直到不撞）。
            while shown.count >= 2 {
                let previous = shown[shown.count - 2]
                guard natural[previous] > gapRoom(previous, last) else { break }
                shown.remove(at: shown.count - 2)
            }
        }

        var widths: [Int: CGFloat] = [:]
        for (position, index) in shown.enumerated() {
            let room = index == last ? lastRoom : gapRoom(index, shown[position + 1])
            widths[index] = max(0, min(natural[index] + slack, room))
        }
        return GrowthAxisLabelPlan(visible: Set(shown), widths: widths)
    }
}

// MARK: - Record row

private struct GrowthRecordRow: View {
    let record: GrowthRecord

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(record.date.formatted(date: .abbreviated, time: .omitted))
                    .parentFont(.doodleHandwrite(16))
                    .parentInk()
                if let note = record.note, !note.isEmpty {
                    Text(note)
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                        .lineLimit(1)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let h = record.heightCm {
                    Text(String(format: "%.1f cm", h))
                        .parentFont(.doodleHandwrite(16))
                        .parentInk()
                }
                if let w = record.weightKg {
                    Text(String(format: "%.1f kg", w))
                        .parentFont(.doodleBody(13))
                        .parentInkSoft()
                }
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .parentInkSoft(0.7)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Add/Edit sheet

struct GrowthRecordFormSheet: View {
    let child: UserProfile
    /// nil = 新增
    let record: GrowthRecord?
    var onSaved: () -> Void

    init(child: UserProfile, record: GrowthRecord?, onSaved: @escaping () -> Void) {
        self.child = child
        self.record = record
        self.onSaved = onSaved
        _editTarget = State(initialValue: record)
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.doodleTheme) private var theme

    @State private var date = Date()
    @State private var heightText = ""
    @State private var weightText = ""
    @State private var note = ""
    @State private var showRangeConfirm = false
    /// The record a save writes to. Starts as `record`; the same-day prompt
    /// can retarget it at the existing record (「改成編輯」) — 1.13.
    @State private var editTarget: GrowthRecord?
    /// Existing record on the chosen day, driving the same-day alert.
    @State private var sameDayRecord: GrowthRecord?
    @State private var showSameDayAlert = false
    @State private var showBirthDateAlert = false

    private var isEditing: Bool { editTarget != nil }

    /// Birthday (when known) through today — a measurement can't predate
    /// the child (1.13; the chart used to draw such a record at age 0).
    private var dateRange: ClosedRange<Date> {
        GrowthMath.measurementDateRange(birthDate: child.birthDate)
    }

    private var parsedHeight: Double? {
        Double(heightText.replacingOccurrences(of: ",", with: "."))
    }

    private var parsedWeight: Double? {
        Double(weightText.replacingOccurrences(of: ",", with: "."))
    }

    /// 至少填一項有效數值才可儲存。
    private var canSave: Bool {
        if !heightText.isEmpty && parsedHeight == nil { return false }
        if !weightText.isEmpty && parsedWeight == nil { return false }
        // 1.12.2：inf/nan 會讓家庭快照 JSON 編碼失敗、整個家庭停止上傳；
        // 0 與負數則毀掉圖表與百分位——一律擋在儲存前（貼上「inf」「nan」
        // 也會被 Double() 接受，所以不能只靠 decimalPad）。
        if let h = parsedHeight, !h.isFinite || h <= 0 { return false }
        if let w = parsedWeight, !w.isFinite || w <= 0 { return false }
        return parsedHeight != nil || parsedWeight != nil
    }

    /// 身高 30–220 cm、體重 1–150 kg 之外視為不尋常，先確認再存。
    private var valuesLookUnusual: Bool {
        if let h = parsedHeight, !(30...220).contains(h) { return true }
        if let w = parsedWeight, !(1...150).contains(w) { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DoodlePaperBackground()
                ScrollView {
                    VStack(spacing: 18) {
                        dateCard
                        valuesCard
                        noteCard
                        Button {
                            attemptSave()
                        } label: {
                            Text("儲存")
                        }
                        .buttonStyle(.doodle(.primary, fullWidth: true))
                        .disabled(!canSave)
                        .padding(.top, 4)
                    }
                    .padding(20)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .parentToolbarBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DoodleNavCircleButton(systemName: "xmark", accessibility: String(localized: "取消")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .principal) {
                    Text(isEditing ? String(localized: "編輯紀錄") : String(localized: "新增紀錄"))
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
            }
            .alert("數值看起來不太尋常", isPresented: $showRangeConfirm) {
                Button("仍要儲存") { checkSameDayThenSave() }
                Button("再檢查一下", role: .cancel) {}
            } message: {
                Text("身高通常在 30–220 cm、體重在 1–150 kg 之間，請確認輸入是否正確。")
            }
            .alert("這一天已有紀錄", isPresented: $showSameDayAlert, presenting: sameDayRecord) { existing in
                if isEditing {
                    Button("仍要儲存") { save() }
                } else {
                    Button("改成編輯") { switchToEditing(existing) }
                    Button("仍要新增") { save() }
                }
                Button("取消", role: .cancel) {}
            } message: { existing in
                let day = existing.date.formatted(date: .abbreviated, time: .omitted)
                if isEditing {
                    Text("\(day) 已有另一筆紀錄：\(Self.summary(of: existing))。仍要儲存嗎？")
                } else {
                    Text("\(day) 已有一筆紀錄：\(Self.summary(of: existing))。要改成編輯那一筆嗎？剛輸入的數值會帶入。")
                }
            }
            .alert("量測日期不能早於生日", isPresented: $showBirthDateAlert) {
                Button("好", role: .cancel) {}
            } message: {
                Text("請把日期改到 \(birthDateText) 之後，或到孩子的設定頁確認生日。")
            }
            .onAppear {
                if let record {
                    date = record.date
                    if let h = record.heightCm { heightText = Self.trimmed(h) }
                    if let w = record.weightKg { weightText = Self.trimmed(w) }
                    note = record.note ?? ""
                }
            }
        }
    }

    // MARK: Doodle form cards

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .parentFont(.doodleHandwrite(15))
            .parentInkSoft()
    }

    private var dateCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(String(localized: "量測日期"))
            DatePicker(
                "日期",
                selection: $date,
                in: dateRange,
                displayedComponents: .date
            )
            .parentFont(.doodleHandwrite(16))
            .parentInk()
            // 1.17：B／C 的 `primary` 是淡色，日曆選中日看不清楚；改字色版（經典簡約逐值不變）。
            .tint(theme.primaryText)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
    }

    private var valuesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "數值（至少填一項）"))
            measurementField(label: String(localized: "身高"), unit: "cm", text: $heightText)
            measurementField(label: String(localized: "體重"), unit: "kg", text: $weightText)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.paper)
    }

    private func measurementField(label: String, unit: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .parentFont(.doodleHandwrite(17))
                .parentInk()
            TextField(unit, text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .parentFont(.doodleDisplay(18))
                .parentInk()
                .doodleFieldBox(fill: theme.cream)
            Text(unit)
                .parentFont(.doodleBody(14))
                .parentInkSoft()
        }
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(String(localized: "備註"))
            TextField("例如：學校健康檢查", text: $note)
                .parentFont(.doodleHandwrite(16))
                .parentInk()
                .doodleFieldBox(fill: theme.paper)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle(background: theme.cream)
    }

    private static func trimmed(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    /// "127.9 cm・26.5 kg" for the same-day alert.
    private static func summary(of record: GrowthRecord) -> String {
        var parts: [String] = []
        if let h = record.heightCm { parts.append(String(format: "%.1f cm", h)) }
        if let w = record.weightKg { parts.append(String(format: "%.1f kg", w)) }
        return parts.isEmpty ? "—" : parts.joined(separator: "・")
    }

    private var birthDateText: String {
        child.birthDate?.formatted(date: .abbreviated, time: .omitted) ?? ""
    }

    // MARK: Save pipeline (1.13)
    //
    //   儲存 → 早於生日？ → 數值不尋常？ → 同一天已有紀錄？ → save()
    //            alert          alert            alert（改成編輯／仍要新增）

    private func attemptSave() {
        // The picker's lower bound already blocks this for new records; an
        // old record dated before the birthday keeps its date until the
        // user moves it, so the guard lives here too.
        if let birthDate = child.birthDate,
           Calendar.current.startOfDay(for: date) < Calendar.current.startOfDay(for: birthDate) {
            showBirthDateAlert = true
            return
        }
        if valuesLookUnusual {
            showRangeConfirm = true
            return
        }
        checkSameDayThenSave()
    }

    private func checkSameDayThenSave() {
        if let existing = GrowthMath.sameDayRecord(
            in: child.growthRecords ?? [], on: date, excluding: editTarget?.id
        ) {
            sameDayRecord = existing
            showSameDayAlert = true
        } else {
            save()
        }
    }

    /// 改成編輯: retarget the save at the existing same-day record, keeping
    /// what was just typed and filling the blanks from that record. The
    /// user then confirms with 儲存 (title flips to 編輯紀錄).
    private func switchToEditing(_ existing: GrowthRecord) {
        editTarget = existing
        if heightText.isEmpty, let h = existing.heightCm { heightText = Self.trimmed(h) }
        if weightText.isEmpty, let w = existing.weightKg { weightText = Self.trimmed(w) }
        if GrowthMath.normalizedNote(note) == nil { note = existing.note ?? "" }
    }

    private func save() {
        let day = Calendar.current.startOfDay(for: date)
        let cleanNote = GrowthMath.normalizedNote(note)
        if let target = editTarget {
            // An untouched edit is a no-op: no write-back of the 0.1-rounded
            // display value, no updatedAt bump (which would win the sync
            // merge over another device's real edit).
            guard !GrowthMath.isUnchanged(
                record: target, date: day, heightCm: parsedHeight, weightKg: parsedWeight, note: note
            ) else {
                dismiss()
                return
            }
            // Only touch fields that actually changed, so an unchanged
            // 128.456 keeps its precision when just the note is edited.
            if !Calendar.current.isDate(target.date, inSameDayAs: day) { target.date = day }
            if !GrowthMath.sameAtTenth(target.heightCm, parsedHeight) { target.heightCm = parsedHeight }
            if !GrowthMath.sameAtTenth(target.weightKg, parsedWeight) { target.weightKg = parsedWeight }
            if target.note != cleanNote { target.note = cleanNote }
            target.updatedAt = Date()
        } else {
            let newRecord = GrowthRecord(
                child: child,
                date: day,
                heightCm: parsedHeight,
                weightKg: parsedWeight,
                note: cleanNote
            )
            modelContext.insert(newRecord)
        }
        try? modelContext.save()
        onSaved()
        dismiss()
    }
}

// MARK: - Shared growth math helpers

/// Pure, testable growth logic shared by the growth page and the dashboard
/// row: ordering, the summary-card comparison windows, unchanged-edit
/// detection, the measurement date range and percentile labels (1.13).
/// No UI and no SwiftData queries — every function takes the records.
enum GrowthMath {

    // MARK: Ordering

    /// Chronological order with a deterministic tie-breaker for same-day
    /// records: `date`, then `updatedAt`, then `id`. All three are synced
    /// (unlike `createdAt`, which every device regenerates on merge), so
    /// two devices agree on which same-day record is "latest" — before this
    /// a merged-in record posed as latest only because it was appended.
    static func chronological(_ records: [GrowthRecord]) -> [GrowthRecord] {
        records.sorted { a, b in
            if a.date != b.date { return a.date < b.date }
            if a.updatedAt != b.updatedAt { return a.updatedAt < b.updatedAt }
            return a.id.uuidString < b.id.uuidString
        }
    }

    /// The record already on the same calendar day as `date` (the latest
    /// one per `chronological` when several exist), ignoring `excluding` —
    /// the record being edited. nil when the day is free.
    static func sameDayRecord(
        in records: [GrowthRecord],
        on date: Date,
        excluding: UUID? = nil,
        calendar: Calendar = .current
    ) -> GrowthRecord? {
        chronological(records).last {
            $0.id != excluding && calendar.isDate($0.date, inSameDayAs: date)
        }
    }

    // MARK: Comparison windows (摘要卡 delta 行)

    /// "targetDays before the latest record, ± toleranceDays". The baseline
    /// must fall inside the window; otherwise the line shows "—" instead of
    /// quietly comparing against a record 3 days — or 3 years — back.
    struct ComparisonWindow: Equatable {
        let targetDays: Int
        let toleranceDays: Int

        var range: ClosedRange<Int> {
            (targetDays - toleranceDays)...(targetDays + toleranceDays)
        }

        /// 與上月相比: 30 ± 10 days.
        static let oneMonth = ComparisonWindow(targetDays: 30, toleranceDays: 10)
        /// 近半年成長: 180 ± 30 days.
        static let sixMonths = ComparisonWindow(targetDays: 180, toleranceDays: 30)
    }

    struct Delta: Equatable {
        let baselineID: UUID
        let baselineDate: Date
        let latestHeight: Double?
        let baselineHeight: Double?
        let latestWeight: Double?
        let baselineWeight: Double?

        /// Height change; nil unless both records carry a height.
        var height: Double? {
            guard let a = latestHeight, let b = baselineHeight else { return nil }
            return a - b
        }

        /// Weight change; nil unless both records carry a weight.
        var weight: Double? {
            guard let a = latestWeight, let b = baselineWeight else { return nil }
            return a - b
        }
    }

    struct Comparisons: Equatable {
        let month: Delta?
        let halfYear: Delta?
    }

    /// Whole calendar days from `earlier` to `later`.
    static func dayDistance(from earlier: Date, to later: Date, calendar: Calendar = .current) -> Int? {
        calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: earlier),
            to: calendar.startOfDay(for: later)
        ).day
    }

    /// Baseline for `latest` inside `window`: the earlier record whose day
    /// distance is closest to `window.targetDays`; ties go to the more
    /// recent record. nil when no record falls inside the window.
    static func baseline(
        records: [GrowthRecord],
        latest: GrowthRecord,
        window: ComparisonWindow,
        excluding: Set<UUID> = [],
        calendar: Calendar = .current
    ) -> GrowthRecord? {
        var best: (record: GrowthRecord, distance: Int)?
        for candidate in chronological(records)
        where candidate.id != latest.id && !excluding.contains(candidate.id) {
            guard let days = dayDistance(from: candidate.date, to: latest.date, calendar: calendar),
                  window.range.contains(days)
            else { continue }
            let distance = abs(days - window.targetDays)
            // `>` keeps the later (more recent) candidate on an exact tie.
            if let current = best, distance > current.distance { continue }
            best = (candidate, distance)
        }
        return best?.record
    }

    /// Latest record vs. its baseline in `window`; nil when there is no
    /// baseline in the window (or fewer than two records).
    static func delta(
        records: [GrowthRecord],
        window: ComparisonWindow,
        excluding: Set<UUID> = [],
        calendar: Calendar = .current
    ) -> Delta? {
        let ordered = chronological(records)
        guard ordered.count >= 2, let latest = ordered.last,
              let base = baseline(
                records: ordered, latest: latest, window: window,
                excluding: excluding, calendar: calendar
              )
        else { return nil }
        return Delta(
            baselineID: base.id,
            baselineDate: base.date,
            latestHeight: latest.heightCm,
            baselineHeight: base.heightCm,
            latestWeight: latest.weightKg,
            baselineWeight: base.weightKg
        )
    }

    /// Both summary lines at once; the half-year line never reuses the
    /// month line's baseline, so the two rows can't show the same figures.
    static func comparisons(records: [GrowthRecord], calendar: Calendar = .current) -> Comparisons {
        let month = delta(records: records, window: .oneMonth, calendar: calendar)
        let taken: Set<UUID> = month.map { [$0.baselineID] } ?? []
        let halfYear = delta(records: records, window: .sixMonths, excluding: taken, calendar: calendar)
        return Comparisons(month: month, halfYear: halfYear)
    }

    // MARK: Editing

    /// Equal at the one-decimal precision the form shows, so a stored
    /// 128.456 displayed as "128.5" and re-submitted untouched counts as
    /// the same value. nil equals only nil.
    static func sameAtTenth(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil):
            return true
        case let (a?, b?):
            return String(format: "%.1f", a) == String(format: "%.1f", b)
        default:
            return false
        }
    }

    /// The note as the form stores it: trimmed, empty → nil.
    static func normalizedNote(_ note: String?) -> String? {
        let trimmed = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// True when saving the form would store exactly what `record` already
    /// holds — the caller then skips the write and the updatedAt bump.
    static func isUnchanged(
        record: GrowthRecord,
        date: Date,
        heightCm: Double?,
        weightKg: Double?,
        note: String?,
        calendar: Calendar = .current
    ) -> Bool {
        calendar.isDate(record.date, inSameDayAs: date)
            && sameAtTenth(record.heightCm, heightCm)
            && sameAtTenth(record.weightKg, weightKg)
            && normalizedNote(record.note) == normalizedNote(note)
    }

    // MARK: Dates

    /// Selectable measurement days: the birthday (when known) through
    /// `now`. A birthday after `now` (bad data) collapses to `now...now`
    /// instead of forming an invalid range.
    static func measurementDateRange(
        birthDate: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ClosedRange<Date> {
        guard let birthDate else { return Date.distantPast...now }
        return min(calendar.startOfDay(for: birthDate), now)...now
    }

    // MARK: Formatting

    /// Rounded to one decimal with negative zero normalised, so "%+.1f"
    /// prints "+0.0" — never "-0.0" — for a −0.04 change.
    static func roundedTenth(_ value: Double) -> Double {
        let rounded = (value * 10).rounded() / 10
        return rounded == 0 ? 0 : rounded
    }

    static func percentileInt(_ p: Double) -> Int {
        min(max(Int(p.rounded()), 1), 99)
    }

    /// "<P3" / "P3"…"P97" / ">P97" — the WHO band edges the chart draws.
    /// Decided on the same rounded integer as `percentileInt`, so the chip
    /// and the "贏過約 N%" sentence never disagree (P>99 next to 99% did).
    static func percentileLabel(_ p: Double) -> String {
        let rounded = percentileInt(p)
        if rounded < 3 { return "<P3" }
        if rounded > 97 { return ">P97" }
        return "P\(rounded)"
    }
}
