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

    private var monthRange: (start: Date, end: Date) {
        let cal = Calendar.current
        let start = cal.startOfMonth(for: anchor)
        let end = cal.date(byAdding: .month, value: 1, to: start) ?? start
        return (start, end)
    }

    private var approvedTasks: [TaskInstance] {
        let (start, end) = monthRange
        return allTaskInstances.filter { instance in
            guard instance.status == .approved,
                  let reviewedAt = instance.reviewedAt,
                  reviewedAt >= start && reviewedAt < end
            else { return false }
            return matchesChildFilter(instance.assignment?.assignedTo)
        }
    }

    private var redemptions: [RewardRedemption] {
        let (start, end) = monthRange
        return allRedemptions.filter { redemption in
            guard redemption.status == .approved,
                  redemption.requestedAt >= start && redemption.requestedAt < end
            else { return false }
            return matchesChildFilter(redemption.redeemedBy)
        }
    }

    private func matchesChildFilter(_ profile: UserProfile?) -> Bool {
        guard let childFilter else { return true }
        return profile?.id == childFilter.id
    }

    var body: some View {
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
            .toolbar {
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
