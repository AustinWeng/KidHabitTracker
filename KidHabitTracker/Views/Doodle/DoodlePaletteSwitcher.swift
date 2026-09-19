import SwiftUI

/// Grid of the four palettes (Pink / Blue / Green / Purple).
/// Tapping a tile writes ThemeManager, which persists **per-child** —
/// 阿倢 can stay on 粉紅 while 沛沛 picks 粉藍.
struct DoodlePaletteSwitcher: View {
    @Bindable private var manager = ThemeManager.shared
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("主題配色")
                .parentFont(.doodleHeadline())
                .parentInk()
                .scribbleUnderline()

            HStack(spacing: 12) {
                ForEach(DoodlePalette.allCases) { palette in
                    tile(palette)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle()
    }

    @ViewBuilder
    private func tile(_ palette: DoodlePalette) -> some View {
        let t = DoodleTheme.forPalette(palette)
        let selected = manager.palette == palette

        Button {
            manager.choose(palette)
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.impactOccurred()
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    // Background preview (bg gradient of this palette)
                    LinearGradient(
                        colors: [t.bgA, t.bgB, t.bgC],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    HStack(spacing: 3) {
                        Circle().fill(t.primary).frame(width: 12, height: 12)
                        Circle().fill(t.secondary).frame(width: 12, height: 12)
                    }
                }
                .frame(width: 62, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            parentStyle == .classic ? (selected ? t.primary : Color(.separator)) : t.ink,
                            lineWidth: selected ? 3.5 : 2
                        )
                )
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(
                                parentStyle == .classic ? Color.white : t.ink,
                                parentStyle == .classic ? t.primary : theme.yellow
                            )
                            .offset(x: 6, y: -6)
                    }
                }
                .rotationEffect(.degrees(selected && parentStyle == .doodle ? -3 : 0))

                Text("\(palette.emoji) \(palette.displayName)")
                    .parentFont(.doodleBody(13))
                    .parentInk()
            }
            .padding(6)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Parent UI style switcher (1.8 家長介面風格)

/// Two tappable preview cards — 手繪塗鴉 (doodle) vs 經典簡約 (classic
/// native iOS). Lives in Settings → 外觀 next to the palette switcher.
/// The choice is app-wide for the parent area only; the child side never
/// changes. Persisted via @AppStorage and injected by ParentTabView, so
/// switching re-renders the whole parent tree immediately.
///
/// 1.17 過渡：風格改存在每個家長自己的 `visualStyle.<ownerID>`。第 4 批的
/// `VisualStyleSwitcher`（三張卡）上線前，這兩張卡直接寫 ThemeManager：
/// 「手繪塗鴉」→ 清爽繪本、「經典簡約」→ 經典簡約；不再寫 1.16 的全域
/// `parentUIStyle`（那個 key 只剩遷移來源）。
struct ParentStyleSwitcher: View {
    @Bindable private var manager = ThemeManager.shared
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle

    private var selection: ParentUIStyle {
        manager.style.parentUIStyle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("家長介面風格")
                .parentFont(.doodleHeadline())
                .parentInk()
                .scribbleUnderline()

            HStack(spacing: 12) {
                tile(.doodle)
                tile(.classic)
            }

            Text("只改變家長端頁面的樣子；小孩的畫面維持手繪可愛風。")
                .parentFont(.doodleBody(12))
                .parentInkSoft()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .doodleCardStyle()
    }

    @ViewBuilder
    private func tile(_ style: ParentUIStyle) -> some View {
        let selected = selection == style

        Button {
            // 比對實際的 VisualStyle（不是推出來的 parentUIStyle）：candy 也會被
            // 當成「手繪塗鴉」選中，但點下去仍要能切到清爽繪本。
            let target: VisualStyle = style == .classic ? .classic : .storybook
            guard manager.style != target else { return }
            manager.chooseStyle(target)
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.impactOccurred()
        } label: {
            VStack(spacing: 6) {
                preview(for: style)
                    .frame(width: 84, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(
                                strokeColor(selected: selected),
                                lineWidth: selected ? 3.5 : 2
                            )
                    )
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(
                                    parentStyle == .classic ? Color.white : theme.ink,
                                    parentStyle == .classic ? theme.primary : theme.yellow
                                )
                                .offset(x: 6, y: -6)
                        }
                    }

                Text("\(style.emoji) \(style.displayName)")
                    .parentFont(.doodleBody(13))
                    .parentInk()
                Text(style.caption)
                    .parentFont(.doodleBody(11))
                    .parentInkSoft()
            }
            .padding(6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(style.displayName)：\(style.caption)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func strokeColor(selected: Bool) -> Color {
        if parentStyle == .classic {
            return selected ? theme.primary : Color(.separator)
        }
        return theme.ink
    }

    /// Miniature of what each style looks like: the doodle tile shows ruled
    /// paper + an ink-bordered card; the classic tile a grouped background
    /// + a plain white row.
    @ViewBuilder
    private func preview(for style: ParentUIStyle) -> some View {
        switch style {
        case .doodle:
            ZStack {
                theme.paper
                VStack(spacing: 7) {
                    ForEach(0..<4, id: \.self) { _ in
                        Rectangle()
                            .fill(theme.blue.opacity(0.3))
                            .frame(height: 1)
                    }
                }
                .padding(.top, 10)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(theme.cream)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(theme.ink, lineWidth: 1.6)
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.ink)
                            .offset(x: 1.5, y: 2)
                    )
                    .frame(width: 56, height: 22)
                    .rotationEffect(.degrees(-2))
            }
        case .classic:
            ZStack {
                Color(.systemGroupedBackground)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
                    .frame(width: 56, height: 22)
                    .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
            }
        }
    }
}
