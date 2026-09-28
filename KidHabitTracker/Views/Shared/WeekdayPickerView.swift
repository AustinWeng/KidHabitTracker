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

    /// Doodle-styled since the parent-side restyle; subscribing to the theme
    /// also keeps the palette-specific hues fresh on palette switches.
    @Environment(\.doodleTheme) private var theme
    /// 1.8 家長介面風格: parent-only view (task creation/edit sheets), so it
    /// follows the parent UI style — classic drops the ink rings and the
    /// handwritten face.
    @Environment(\.parentUIStyle) private var parentStyle
    /// 1.17 第 5 批：B／C 的星期圓與快捷膠囊是「可選取格」（選中 B 糖果色＋墨框、
    /// C 淡底＋按鈕色框；未選白底），沒有墨框；經典簡約兩條路不動。
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var isStyled: Bool { parentStyle != .classic && !visualStyle.isLegacyLook }

    /// Locale-aware chip faces (was a hardcoded zh array). Index 0 = Sunday,
    /// matching the RecurrenceRule 1=Sun…7=Sat convention — callers index
    /// with `day - 1`. Computed so a language change is picked up on the
    /// next render.
    private static var dayNames: [String] { Calendar.current.veryShortWeekdaySymbols }

    /// Canonical day sets — forwarded from `RecurrenceRule`, the single
    /// source of truth (S2.2.8), so the picker's shortcut chips and the
    /// rule's displayName/includesDay can never drift apart.
    nonisolated static let everydayDays = RecurrenceRule.everydayDaySet
    nonisolated static let weekdayDays  = RecurrenceRule.weekdayDaySet
    nonisolated static let weekendDays  = RecurrenceRule.weekendDaySet

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(1...7, id: \.self) { day in
                    dayChip(day)
                }
            }

            HStack(spacing: 8) {
                shortcutChip(String(localized: "每天"), days: Self.everydayDays)
                shortcutChip(String(localized: "平日"), days: Self.weekdayDays)
                shortcutChip(String(localized: "週末"), days: Self.weekendDays)
            }

            if selectedDays.isEmpty {
                Text("請至少選擇一天")
                    .parentFont(.doodleBody(13))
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
            if isStyled {
                Text(Self.dayNames[day - 1])
                    .font(.styleTitle(visualStyle == .candy ? 15 : 14))
                    .foregroundStyle(isSelected && visualStyle == .storybook ? tokens.text : tokens.ink)
                    .frame(width: 34, height: 34)
                    .styleSelectable(Circle(), isSelected: isSelected)
                    // 視覺 34pt，命中區撐到 44（§5.2）。
                    .styleHitArea(5)
            } else {
                legacyDayFace(day: day, isSelected: isSelected)
            }
        }
        // Borderless so each chip is its own tap target inside a Form row
        // (a plain Button there would hijack the whole row's tap).
        .buttonStyle(.borderless)
    }

    /// 1.8 經典簡約與 1.16 手繪 A，原樣。
    private func legacyDayFace(day: Int, isSelected: Bool) -> some View {
        Text(Self.dayNames[day - 1])
            .parentFont(.doodleHandwrite(15))
            .foregroundStyle(isSelected ? .white : (parentStyle == .classic ? .primary : theme.ink))
            .frame(width: 34, height: 34)
            .background(
                Circle().fill(isSelected
                              ? theme.primary
                              : (parentStyle == .classic ? ParentClassicColors.fieldFill : theme.cream))
            )
            .overlay(
                Circle().stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 2)
            )
    }

    private func shortcutChip(_ title: String, days: Set<Int>) -> some View {
        let isSelected = selectedDays == days
        return Button {
            selectedDays = days
        } label: {
            if isStyled {
                Text(title)
                    .font(.styleCaption(visualStyle == .candy ? 14 : 13))
                    .foregroundStyle(isSelected && visualStyle == .storybook ? tokens.text : tokens.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .styleSelectable(Capsule(), isSelected: isSelected)
                    .styleHitArea()
            } else {
                Text(title)
                    .parentFont(.doodleHandwrite(13))
                    .parentInk()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(isSelected
                                       ? theme.primary.opacity(parentStyle == .classic ? 0.25 : 0.4)
                                       : (parentStyle == .classic ? ParentClassicColors.fieldFill : theme.paper))
                    )
                    .overlay(
                        Capsule().stroke(
                            parentStyle == .classic ? theme.primary : theme.ink,
                            lineWidth: parentStyle == .classic ? (isSelected ? 1.5 : 0) : (isSelected ? 2 : 1.2)
                        )
                    )
            }
        }
        .buttonStyle(.borderless)
    }
}
