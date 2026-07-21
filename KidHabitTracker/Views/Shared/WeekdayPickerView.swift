import SwiftUI

/// Shared multi-select weekday picker: seven circular chips (日一二三四五六)
/// plus quick-select shortcuts (每天／平日／週末).
///
/// Day numbering follows the RecurrenceRule convention: 1 = Sunday … 7 =
/// Saturday. The picker shows an inline hint when the selection is empty;
/// callers are responsible for disabling their save/create button in that
/// state so an empty rule can never be persisted.
struct WeekdayPickerView: View {
    @Binding var selectedDays: Set<Int>

    private static let dayNames = ["日", "一", "二", "三", "四", "五", "六"]

    /// Canonical day sets — forwarded from `RecurrenceRule`, the single
    /// source of truth (S2.2.8), so the picker's shortcut chips and the
    /// rule's displayName/includesDay can never drift apart.
    static let everydayDays = RecurrenceRule.everydayDaySet
    static let weekdayDays  = RecurrenceRule.weekdayDaySet
    static let weekendDays  = RecurrenceRule.weekendDaySet

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(1...7, id: \.self) { day in
                    dayChip(day)
                }
            }

            HStack(spacing: 8) {
                shortcutChip("每天", days: Self.everydayDays)
                shortcutChip("平日", days: Self.weekdayDays)
                shortcutChip("週末", days: Self.weekendDays)
            }

            if selectedDays.isEmpty {
                Text("請至少選擇一天")
                    .font(.caption)
                    .foregroundStyle(Color.appDanger)
            }
        }
        .padding(.vertical, 4)
    }

    private func dayChip(_ day: Int) -> some View {
        let isSelected = selectedDays.contains(day)
        return Button {
            if isSelected {
                selectedDays.remove(day)
            } else {
                selectedDays.insert(day)
            }
        } label: {
            Text(Self.dayNames[day - 1])
                .font(.subheadline)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? .white : .primary)
                .frame(width: 36, height: 36)
                .background(
                    Circle().fill(isSelected ? Color.appPrimary : Color(.systemGray5))
                )
        }
        // Borderless so each chip is its own tap target inside a Form row
        // (a plain Button there would hijack the whole row's tap).
        .buttonStyle(.borderless)
    }

    private func shortcutChip(_ title: String, days: Set<Int>) -> some View {
        Button {
            selectedDays = days
        } label: {
            Text(title)
                .font(.caption)
                .fontWeight(selectedDays == days ? .semibold : .regular)
                .foregroundStyle(selectedDays == days ? Color.appPrimary : .secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(
                        selectedDays == days
                            ? Color.appPrimary.opacity(0.15)
                            : Color(.systemGray6)
                    )
                )
        }
        .buttonStyle(.borderless)
    }
}
