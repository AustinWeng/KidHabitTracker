import SwiftUI
import SwiftData

/// Lists approved tasks and redeemed rewards within a specific calendar
/// month, with prev/next arrows and a tap-to-pick month sheet.
///
/// Pass `childFilter = nil` from parent-side to see everyone; pass a specific
/// child from child-side to scope to that child only.
struct MonthlySummaryView: View {
    let childFilter: UserProfile?

    @Query(sort: \TaskInstance.reviewedAt, order: .reverse)
    private var allTaskInstances: [TaskInstance]

    @Query(sort: \RewardRedemption.requestedAt, order: .reverse)
    private var allRedemptions: [RewardRedemption]

    /// First day of the currently-displayed month, at 00:00 local time.
    @State private var anchor: Date = Calendar.current.startOfMonth(for: Date())
    @State private var showPicker = false

    /// 1.17 第 5 批：B／C 把系統清單＋系統白卡換成兩種風格（同週總覽）；
    /// 經典簡約的家長（1.8 原生）與 1.16 手繪 A 維持系統清單原樣。
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    private var monthRange: (start: Date, end: Date) {
        ActivitySummary.monthRange(containing: anchor)
    }

    // 1.13 (#3)：與週摘要／總覽同一口徑——補救任務以 owningChild 歸屬，
    // 小孩端不再漏掉。
    private var approvedTasks: [TaskInstance] {
        let (start, end) = monthRange
        return ActivitySummary.approvedTasks(in: allTaskInstances, from: start, before: end, child: childFilter)
    }

    private var redemptions: [RewardRedemption] {
        let (start, end) = monthRange
        return ActivitySummary.approvedRedemptions(in: allRedemptions, from: start, before: end, child: childFilter)
    }

    var body: some View {
        if isStyled {
            styledBody
        } else {
            legacyBody
        }
    }

    // MARK: 1.17 B／C

    private var styledBody: some View {
        List {
            Section {
                styledMonthNavigator
                    .doodleListRow(vertical: 4)

                HStack(spacing: 12) {
                    SummaryStatTile(
                        label: String(localized: "完成任務"),
                        value: approvedTasks.count,
                        icon: "checkmark.circle.fill",
                        kind: .tasks
                    )
                    SummaryStatTile(
                        label: String(localized: "兌換獎勵"),
                        value: redemptions.count,
                        icon: "gift.fill",
                        kind: .rewards
                    )
                }
                .doodleListRow()
            }

            if !approvedTasks.isEmpty {
                Section {
                    ForEach(approvedTasks, id: \.id) { task in
                        CompletedTaskRow(task: task, showChildName: childFilter == nil)
                            .summaryCardRow()
                    }
                } header: {
                    DoodleSectionHeader(text: String(localized: "完成的任務"))
                }
            }

            if !redemptions.isEmpty {
                Section {
                    ForEach(redemptions, id: \.id) { redemption in
                        RedemptionHistoryRow(
                            redemption: redemption,
                            showChildName: childFilter == nil
                        )
                        .summaryCardRow()
                    }
                } header: {
                    DoodleSectionHeader(text: String(localized: "兌換過的獎勵"))
                }
            }

            if approvedTasks.isEmpty && redemptions.isEmpty {
                Section {
                    SummaryEmptyNote(text: String(localized: "這個月還沒有活動紀錄"))
                        .doodleListRow()
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { StyleBackdrop(band: childFilter == nil ? .parent : .hero) }
        .navigationTitle("月曆紀錄")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                SummaryNavTitle(text: String(localized: "月曆紀錄"))
            }
        }
        .sheet(isPresented: $showPicker) {
            MonthYearPickerSheet(anchor: $anchor)
                .presentationDetents([.medium])
        }
    }

    /// 左右是頂列圓鈕（B 白圓＋藍柔影、C 白圓＋細邊；到本月時換實色停用樣式，
    /// 不再 30% 半透明），中間的月份膠囊是一般卡片（§3）。
    private var styledMonthNavigator: some View {
        HStack(spacing: 12) {
            Button {
                shiftMonth(-1)
            } label: {
                StyleCircleFace(systemName: "chevron.left", diameter: 44, iconSize: 16)
            }
            .buttonStyle(StylePressScaleButtonStyle())
            .accessibilityLabel(Text("上個月"))

            Button {
                showPicker = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.system(size: 16, weight: .bold))
                    Text(monthTitle)
                        .font(.styleTitle(visualStyle == .candy ? 17 : 16))
                }
                .foregroundStyle(tokens.ink)
                .frame(maxWidth: .infinity, minHeight: 44)
                .doodleCardStyle(cornerRadius: 22)
            }
            .buttonStyle(.plain)

            Button {
                shiftMonth(1)
            } label: {
                StyleCircleFace(systemName: "chevron.right", diameter: 44, iconSize: 16)
            }
            .buttonStyle(StylePressScaleButtonStyle())
            .disabled(isAtOrBeyondCurrentMonth)
            .accessibilityLabel(Text("下個月"))
        }
    }

    // MARK: 1.16 原樣

    private var legacyBody: some View {
        List {
            Section {
                monthNavigator
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 12, trailing: 0))

                HStack(spacing: 16) {
                    statBlock(
                        label: String(localized: "完成任務"),
                        value: "\(approvedTasks.count)",
                        icon: "checkmark.circle.fill",
                        color: .appSuccess
                    )
                    statBlock(
                        label: String(localized: "兌換獎勵"),
                        value: "\(redemptions.count)",
                        icon: "gift.fill",
                        color: .appPrimary
                    )
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .padding(.vertical, 4)
            }

            if !approvedTasks.isEmpty {
                Section("完成的任務") {
                    ForEach(approvedTasks, id: \.id) { task in
                        CompletedTaskRow(task: task, showChildName: childFilter == nil)
                    }
                }
            }

            if !redemptions.isEmpty {
                Section("兌換過的獎勵") {
                    ForEach(redemptions, id: \.id) { redemption in
                        RedemptionHistoryRow(
                            redemption: redemption,
                            showChildName: childFilter == nil
                        )
                    }
                }
            }

            if approvedTasks.isEmpty && redemptions.isEmpty {
                Section {
                    Text("這個月還沒有活動紀錄")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .background(Color.appBackground)
        .navigationTitle("月曆紀錄")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPicker) {
            MonthYearPickerSheet(anchor: $anchor)
                .presentationDetents([.medium])
        }
    }

    private var monthNavigator: some View {
        HStack(spacing: 12) {
            Button {
                shiftMonth(-1)
            } label: {
                Image(systemName: "chevron.left.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.appPrimary)
            }
            .buttonStyle(.plain)

            Button {
                showPicker = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                    Text(monthTitle)
                        .font(.title3)
                        .fontWeight(.semibold)
                }
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    Capsule().fill(Color(.systemBackground))
                )
                .overlay(
                    Capsule().stroke(Color.gray.opacity(0.2), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            Button {
                shiftMonth(1)
            } label: {
                Image(systemName: "chevron.right.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.appPrimary)
            }
            .buttonStyle(.plain)
            .disabled(isAtOrBeyondCurrentMonth)
            .opacity(isAtOrBeyondCurrentMonth ? 0.3 : 1)
        }
    }

    private var isAtOrBeyondCurrentMonth: Bool {
        let cal = Calendar.current
        let thisMonth = cal.startOfMonth(for: Date())
        return anchor >= thisMonth
    }

    private func shiftMonth(_ delta: Int) {
        if let next = Calendar.current.date(byAdding: .month, value: delta, to: anchor) {
            anchor = Calendar.current.startOfMonth(for: next)
        }
    }

    private var monthTitle: String {
        // Locale-aware year+month (was hardcoded zh "yyyy 年 M 月"):
        // zh-Hant "2026年7月", en "July 2026", ja "2026年7月".
        anchor.formatted(.dateTime.year().month(.wide))
    }

    private func statBlock(label: String, value: String, icon: String, color: Color) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
            Text(value)
                .font(.title)
                .fontWeight(.bold)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
        )
    }
}

/// Modal sheet with two wheel pickers (year + month) for jumping to an
/// arbitrary calendar month. Writing through the binding on dismiss so the
/// parent view's Query re-filters.
struct MonthYearPickerSheet: View {
    @Binding var anchor: Date
    @Environment(\.dismiss) private var dismiss
    /// 1.17 第 5 批：B／C 換背景與工具列按鈕（滾輪本身維持系統控制項）。
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.doodleTheme) private var theme

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    @State private var selectedYear: Int = Calendar.current.component(.year, from: Date())
    @State private var selectedMonth: Int = Calendar.current.component(.month, from: Date())

    /// Year range: from the earliest plausible family history (2024) up to
    /// the current year. Kept modest so the wheel isn't unwieldy.
    private var availableYears: [Int] {
        let currentYear = Calendar.current.component(.year, from: Date())
        return Array(2024...currentYear)
    }

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                Picker("年", selection: $selectedYear) {
                    ForEach(availableYears, id: \.self) { year in
                        Text("\(String(year)) 年").tag(year)
                    }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)

                Picker("月", selection: $selectedMonth) {
                    ForEach(1...12, id: \.self) { month in
                        Text("\(month) 月").tag(month)
                    }
                }
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("選擇月份")
            .navigationBarTitleDisplayMode(.inline)
            .background {
                if isStyled {
                    StyleBackdrop(band: .parent)
                }
            }
            .toolbar {
                if isStyled {
                    ToolbarItem(placement: .cancellationAction) {
                        DoodleToolbarTextButton(text: String(localized: "取消")) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        DoodleToolbarTextButton(text: String(localized: "確定"), fill: theme.primary) {
                            commit()
                            dismiss()
                        }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("確定") {
                            commit()
                            dismiss()
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
            .onAppear {
                selectedYear = Calendar.current.component(.year, from: anchor)
                selectedMonth = Calendar.current.component(.month, from: anchor)
            }
        }
    }

    private func commit() {
        var components = DateComponents()
        components.year = selectedYear
        components.month = selectedMonth
        components.day = 1
        if let date = Calendar.current.date(from: components) {
            anchor = date
        }
    }
}

extension Calendar {
    /// First instant of the month containing `date` in the calendar's
    /// time zone. Handy for month-range filtering.
    func startOfMonth(for date: Date) -> Date {
        let components = dateComponents([.year, .month], from: date)
        return self.date(from: components) ?? startOfDay(for: date)
    }
}
