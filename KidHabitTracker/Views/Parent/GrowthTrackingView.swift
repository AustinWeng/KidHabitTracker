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

    init(initialChild: UserProfile? = nil) {
        _selectedChildId = State(initialValue: initialChild?.id)
    }

    private var children: [UserProfile] {
        allProfiles.filter { $0.role == .child }
    }

    private var selectedChild: UserProfile? {
        children.first { $0.id == selectedChildId } ?? children.first
    }

    private var records: [GrowthRecord] {
        selectedChild?.sortedGrowthRecords ?? []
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
                    }
                    recordListSection
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { paperBackground }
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
                .opacity(selectedChild == nil ? 0.4 : 1)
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
                    .foregroundStyle(theme.secondary)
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
        guard let child = selectedChild, let family = families.first else { return }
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
        guard let family = families.first else { return }
        CloudKitSyncService.shared.sync(family: family, profiles: allProfiles, context: modelContext)
    }
}

// MARK: - Doodle nav button (gold circle, ink border, hard shadow)

/// Round gold toolbar button in the doodle language — used for the back and
/// add buttons on the growth page and the close button on its sheets.
struct DoodleNavCircleButton: View {
    let systemName: String
    var accessibility: String = ""
    var action: () -> Void

    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: classic parent mode renders a plain system toolbar
    /// icon button instead of the gold doodle circle.
    @Environment(\.parentUIStyle) private var parentStyle

    var body: some View {
        if parentStyle == .classic {
            Button(action: action) {
                Image(systemName: systemName)
                    .fontWeight(.semibold)
            }
            .tint(theme.primary)
            .accessibilityLabel(accessibility.isEmpty ? systemName : accessibility)
        } else {
            Button(action: action) {
                Image(systemName: systemName)
                    .font(.system(size: 14, weight: .heavy))
                    .parentInk()
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(theme.gold))
                    .overlay(Circle().stroke(theme.ink, lineWidth: 2.5))
                    .background(
                        Circle().fill(theme.ink).offset(x: 2, y: 3)
                    )
            }
            .buttonStyle(.plain)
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

    var body: some View {
        if parentStyle == .classic {
            classicBody
        } else {
            doodleBody
        }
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

    var body: some View {
        if parentStyle == .classic {
            Divider()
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
    let records: [GrowthRecord]   // ascending by date
    let gender: Gender?
    let birthDate: Date?

    @Environment(\.doodleTheme) private var theme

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

    private var latestHeight: (value: Double, date: Date)? {
        records.last(where: { $0.heightCm != nil }).map { ($0.heightCm!, $0.date) }
    }

    private var latestWeight: (value: Double, date: Date)? {
        records.last(where: { $0.weightKg != nil }).map { ($0.weightKg!, $0.date) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("最新狀態")
                        .parentFont(.doodleTitle(18))
                        .parentInk()
                    if let latest = records.last {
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
                if let h = latestHeight {
                    measurementBadge(icon: "ruler", text: String(format: "%.1f cm", h.value))
                }
                if let w = latestWeight {
                    measurementBadge(icon: "scalemass", text: String(format: "%.1f kg", w.value))
                }
            }
        }
    }

    private func measurementBadge(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.subheadline)
                .fontWeight(.bold)
                .foregroundStyle(theme.primary)
            Text(text)
                .parentFont(.doodleDisplay(22))
                .parentInk()
        }
    }

    // MARK: Deltas

    private var deltaRows: some View {
        Group {
            if records.count < 2 {
                Text("再多記錄幾次就能比較成長變化")
                    .parentFont(.doodleBody(13))
                    .parentInkSoft()
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    if let d = GrowthMath.delta(records: records, monthsBack: 1) {
                        deltaLine(title: String(localized: "與上月相比"), delta: d)
                    }
                    if let d = GrowthMath.delta(records: records, monthsBack: 6) {
                        deltaLine(title: String(localized: "近半年成長"), delta: d)
                    }
                }
            }
        }
    }

    private func deltaLine(title: String, delta: GrowthMath.Delta) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .parentFont(.doodleBody(13))
                .parentInkSoft()
            Text(deltaText(delta))
                .parentFont(.doodleHandwrite(14))
                .parentInk()
        }
    }

    private func deltaText(_ delta: GrowthMath.Delta) -> String {
        var parts: [String] = []
        if let dh = delta.height {
            parts.append(String(format: String(localized: "身高 %+.1f cm"), dh))
        }
        if let dw = delta.weight {
            parts.append(String(format: String(localized: "體重 %+.1f kg"), dw))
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

    private var percentiles: Percentiles {
        var result = Percentiles()
        guard let gender, let birthDate else { return result }
        if let h = records.last(where: { $0.heightCm != nil }),
           let ageDays = h.ageDays(birthDate: birthDate) {
            result.height = GrowthStandardsService.percentile(
                kind: .height, value: h.heightCm!, ageDays: ageDays, gender: gender
            )
        }
        if let w = records.last(where: { $0.weightKg != nil }),
           let ageDays = w.ageDays(birthDate: birthDate) {
            result.weight = GrowthStandardsService.percentile(
                kind: .weight, value: w.weightKg!, ageDays: ageDays, gender: gender
            )
            if result.weight == nil,
               let maxAge = GrowthStandardsService.maxAgeDays(for: .weight, gender: gender),
               Double(ageDays) > maxAge {
                result.weightBeyondWHOAge = true
            }
        }
        if let b = records.last(where: { $0.bmi != nil }),
           let ageDays = b.ageDays(birthDate: birthDate),
           let bmi = b.bmi {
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

    private var axisLabelFont: Font {
        parentStyle == .classic ? .caption2 : .doodleHandwrite(11)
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
    /// `ageYears` is only meaningful when `birthDate` is set.
    private var measurements: [Measurement] {
        records.compactMap { record in
            let value: Double? = metric == .height ? record.heightCm : record.weightKg
            guard let value else { return nil }
            let age: Double
            if let birthDate, let days = record.ageDays(birthDate: birthDate) {
                age = Double(days) / Self.daysPerYear
            } else {
                age = 0
            }
            return Measurement(id: record.id, ageYears: age, date: record.date, value: value)
        }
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
                    .padding(.trailing, 6)
            } else {
                dateChart
                    .frame(height: 260)
            }

            captionText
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
            AxisMarks { value in
                AxisGridLine()
                    .foregroundStyle(axisGridColor)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(Self.ageLabel(v, span: xDomain.upperBound - xDomain.lowerBound))
                            .font(axisLabelFont)
                            .foregroundStyle(axisLabelColor)
                    }
                }
            }
        }
        .chartYAxis { doodleYAxis }
    }

    private var dateChart: some View {
        Chart {
            ForEach(measurements) { m in
                LineMark(
                    x: .value("日期", m.date),
                    y: .value(metric.displayName, m.value)
                )
                .foregroundStyle(theme.primary)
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
                        .font(parentStyle == .classic ? .system(size: 9) : .doodleHandwrite(10))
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
            .foregroundStyle(theme.primary)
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
    @ViewBuilder
    private func measurementSymbol(isLatest: Bool) -> some View {
        if isLatest {
            StarShape()
                .fill(theme.gold)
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

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.doodleTheme) private var theme

    @State private var date = Date()
    @State private var heightText = ""
    @State private var weightText = ""
    @State private var note = ""
    @State private var showRangeConfirm = false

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
                            if valuesLookUnusual {
                                showRangeConfirm = true
                            } else {
                                save()
                            }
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
                    Text(record == nil ? String(localized: "新增紀錄") : String(localized: "編輯紀錄"))
                        .parentFont(.doodleTitle(20))
                        .parentInk()
                }
            }
            .alert("數值看起來不太尋常", isPresented: $showRangeConfirm) {
                Button("仍要儲存") { save() }
                Button("再檢查一下", role: .cancel) {}
            } message: {
                Text("身高通常在 30–220 cm、體重在 1–150 kg 之間，請確認輸入是否正確。")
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
                in: ...Date(),
                displayedComponents: .date
            )
            .parentFont(.doodleHandwrite(16))
            .parentInk()
            .tint(theme.primary)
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

    private func save() {
        let day = Calendar.current.startOfDay(for: date)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let record {
            record.date = day
            record.heightCm = parsedHeight
            record.weightKg = parsedWeight
            record.note = trimmedNote.isEmpty ? nil : trimmedNote
            record.updatedAt = Date()
        } else {
            let newRecord = GrowthRecord(
                child: child,
                date: day,
                heightCm: parsedHeight,
                weightKg: parsedWeight,
                note: trimmedNote.isEmpty ? nil : trimmedNote
            )
            modelContext.insert(newRecord)
        }
        try? modelContext.save()
        onSaved()
        dismiss()
    }
}

// MARK: - Shared growth math helpers

enum GrowthMath {
    struct Delta {
        let height: Double?
        let weight: Double?
        let baselineDate: Date
    }

    /// Latest record vs. the older record closest to (latest.date − N months)
    /// — spec S3.4.2 摘要卡. nil when fewer than two records exist.
    static func delta(records: [GrowthRecord], monthsBack: Int) -> Delta? {
        guard records.count >= 2, let latest = records.last else { return nil }
        guard let target = Calendar.current.date(
            byAdding: .month, value: -monthsBack, to: latest.date
        ) else { return nil }
        let earlier = records.dropLast()
        guard let baseline = earlier.min(by: {
            abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target))
        }) else { return nil }
        let dh: Double? = {
            guard let a = latest.heightCm, let b = baseline.heightCm else { return nil }
            return a - b
        }()
        let dw: Double? = {
            guard let a = latest.weightKg, let b = baseline.weightKg else { return nil }
            return a - b
        }()
        return Delta(height: dh, weight: dw, baselineDate: baseline.date)
    }

    static func percentileInt(_ p: Double) -> Int {
        min(max(Int(p.rounded()), 1), 99)
    }

    /// "P62"; extremes clamp to P<1 / P>99 so we never print P0/P100.
    static func percentileLabel(_ p: Double) -> String {
        if p < 1 { return "P<1" }
        if p > 99 { return "P>99" }
        return "P\(Int(p.rounded()))"
    }
}
