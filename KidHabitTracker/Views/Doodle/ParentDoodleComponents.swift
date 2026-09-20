import SwiftUI

// Parent-side shared doodle components (方案 A「沉穩版」).
//
// The parent screens reuse the child-side doodle vocabulary — ruled paper,
// ink-bordered cards with hard offset shadows, sticker chips — but stay
// restrained: no mascots, calmer density, information first. These helpers
// capture the recurring scaffolding so DashboardView / TaskManagementView /
// ApprovalQueueView / RewardManagementView stay consistent with
// GrowthTrackingView (the design baseline) without copy-pasting it.
//
// 1.8 家長介面風格: every component below reads `\.parentUIStyle` and, in
// `.classic` mode, renders a native-iOS equivalent instead (grouped
// backgrounds, system rows, system fonts, no ink borders). The environment
// key defaults to `.doodle`, so the child side — which shares none of these
// call sites anyway — can never pick up the classic branch.
//
// Additive only: nothing in DoodleDecor / DoodleCard / DoodleButton changes.

// MARK: - Paper background

/// The standard parent-screen backdrop. Doodle: `theme.paper` + ruled
/// notebook lines edge to edge (mirrors GrowthTrackingView's
/// paperBackground). Classic: the plain grouped-list background.
///
/// 1.17：糖果貼紙＝天空藍＋星點、清爽繪本＝白底＋頂部暖灰色帶（高 250、
/// 下緣圓角 36），兩者都拿掉格線；visualStyle `.classic`（經典簡約的家長在
/// ParentTabView 之外）維持 1.16 的格線紙。
struct DoodlePaperBackground: View {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        if style == .classic {
            ParentClassicColors.background
                .ignoresSafeArea()
        } else if visualStyle != .classic {
            StyleBackdrop(band: .parent)
        } else {
            ZStack {
                theme.paper
                RuledPaperBackground()
            }
            .ignoresSafeArea()
        }
    }
}

// MARK: - List scaffolding

extension View {
    /// Standard doodle List-row treatment: keeps the hard offset shadow
    /// inside the row bounds, clears the system row chrome, and floats the
    /// card on the ruled paper. Apply AFTER `doodleCardStyle`.
    /// Classic: leaves the stock insetGrouped row chrome untouched.
    func doodleListRow(vertical: CGFloat = 4, horizontal: CGFloat = 20) -> some View {
        modifier(DoodleListRowModifier(vertical: vertical, horizontal: horizontal))
    }
}

private struct DoodleListRowModifier: ViewModifier {
    var vertical: CGFloat
    var horizontal: CGFloat

    @Environment(\.parentUIStyle) private var style

    func body(content: Content) -> some View {
        if style == .classic {
            content
        } else {
            content
                .padding(.trailing, DoodleTokens.shadowOffset.width)
                .padding(.bottom, DoodleTokens.shadowOffset.height)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(
                    top: vertical, leading: horizontal,
                    bottom: vertical, trailing: horizontal
                ))
        }
    }
}

/// Hand-written section header for doodle Lists — replaces the system
/// uppercase gray caption. Classic: a bare Text so the List renders its
/// stock section-header treatment.
struct DoodleSectionHeader: View {
    let text: String
    var font: Font = .doodleHandwrite(17)

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style

    var body: some View {
        if style == .classic {
            Text(text)
        } else {
            Text(text)
                .font(font)
                .foregroundStyle(theme.ink)
                .textCase(nil)
        }
    }
}

// MARK: - Toolbar text button

/// Capsule toolbar button in the doodle language — the text counterpart of
/// DoodleNavCircleButton, for 取消/建立/儲存-style actions on sheets.
/// Classic: a plain system toolbar text button (semibold when the doodle
/// variant was the filled/prominent one).
struct DoodleToolbarTextButton: View {
    let text: String
    /// nil = paper (neutral). Pass a hue (theme.gold / theme.red …) for the
    /// prominent / destructive variant.
    var fill: Color? = nil
    var action: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        if style == .classic {
            Button(action: action) {
                Text(text)
                    .fontWeight(fill == nil ? .regular : .semibold)
            }
            .tint(theme.primary)
        } else {
            Button(action: action) {
                Text(text)
                    .font(.doodleHandwrite(16))
                    // 1.12.2：iOS 26 工具列的緊湊槽位會把「取消」壓成「取」——
                    // 單行＋不可壓縮寬度。
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(theme.ink.opacity(isEnabled ? 1 : 0.4))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill((fill ?? theme.paper).opacity(isEnabled ? 1 : 0.45))
                    )
                    .overlay(
                        Capsule().stroke(theme.ink.opacity(isEnabled ? 1 : 0.45), lineWidth: 2)
                    )
                    .background(
                        Capsule()
                            .fill(theme.ink.opacity(isEnabled ? 1 : 0.25))
                            .offset(x: 2, y: 2)
                    )
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Action label (for .borderless buttons inside List rows)

/// Mini doodle button face — pastel fill, ink text, ink border, hard 2×2
/// shadow. Used as the *label* of `.borderless` buttons inside List rows
/// (approve / reject / partial …), where a custom ButtonStyle would break
/// the per-button hit-target separation the rows rely on.
/// Classic: the same pastel fill as a flat tinted rounded rect — no ink
/// border, no hard shadow, system font.
struct DoodleActionLabel: View {
    let text: String
    /// Semantic pastel: theme.green (通過) / theme.red (退回) / theme.orange…
    let fill: Color

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style

    var body: some View {
        if style == .classic {
            // Concrete Color.primary, NOT the hierarchical .primary — these
            // labels sit inside .borderless buttons, where the hierarchical
            // style resolves to the accent tint instead of the label color.
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(fill)
                )
        } else {
            Text(text)
                .font(.doodleHandwrite(16))
                .foregroundStyle(theme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(fill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(theme.ink, lineWidth: 2)
                )
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(theme.ink)
                        .offset(x: 2, y: 2)
                )
        }
    }
}

// MARK: - Icon badge

/// Small round icon "stamp" with an ink border — row leading icons, banner
/// icons, stat icons. Classic: same circle + tint, minus the hand-drawn ink
/// stroke.
struct DoodleIconBadge: View {
    let systemName: String
    /// Icon color; nil = theme.primary.
    var tint: Color? = nil
    /// Circle fill; nil = white.
    var fill: Color? = nil
    var size: CGFloat = 34

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style
    @Environment(\.visualStyle) private var visualStyle

    /// A stored icon name can outrun the OS symbol catalog (e.g. the seeded
    /// "ferriswheel" reward is missing from some simulator runtimes) — an
    /// unresolvable name would render an empty stamp, so fall back to a
    /// neutral doodle-friendly glyph.
    private var resolvedName: String {
        #if canImport(UIKit)
        if UIImage(systemName: systemName) == nil { return "sparkles" }
        #endif
        return systemName
    }

    var body: some View {
        if style == .classic {
            Image(systemName: resolvedName)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(tint ?? theme.primary)
                .frame(width: size, height: size)
                .background(Circle().fill(fill ?? ParentClassicColors.fieldFill))
        } else {
            Image(systemName: resolvedName)
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(tint ?? theme.primary)
                .frame(width: size, height: size)
                .background(Circle().fill(fill ?? Color.white))
                // 1.17 §3：B／C 的圖示圓**無框**（白圓／類別淡色圓）；只有
                // 1.16 手繪 A 才畫 2pt 墨框。
                .overlay {
                    if visualStyle == .classic {
                        Circle().stroke(theme.ink, lineWidth: 2)
                    }
                }
        }
    }
}

// MARK: - Dashed divider

/// Hand-drawn dashed ink divider (same recipe as the growth page's private
/// DoodleDashedDivider — republished here for the other parent screens).
/// Classic: a stock Divider.
struct DoodleDashedLine: View {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style

    var body: some View {
        if style == .classic {
            Divider()
        } else {
            LinePath()
                .stroke(
                    theme.ink.opacity(0.25),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 5])
                )
                .frame(height: 1.5)
        }
    }

    private struct LinePath: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.width, y: rect.midY))
            return p
        }
    }
}

// MARK: - Form card (sheet sections)

/// One "section" of a doodle form sheet — soft handwritten caption + content
/// on an ink-bordered card, mirroring GrowthRecordFormSheet's 日期/數值/備註
/// cards. Classic: footnote caption + content on a plain grouped surface.
struct DoodleFormCard<Content: View>: View {
    var title: String? = nil
    /// nil = theme.cream.
    var background: Color? = nil
    @ViewBuilder var content: () -> Content

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style

    var body: some View {
        if style == .classic {
            VStack(alignment: .leading, spacing: 12) {
                if let title {
                    Text(title)
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                }
                content()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(ParentClassicColors.surface)
            )
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if let title {
                    Text(title)
                        .font(.doodleHandwrite(15))
                        .foregroundStyle(theme.inkSoft)
                }
                content()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(background: background ?? theme.cream)
        }
    }
}

// MARK: - Field box

extension View {
    /// Ink-bordered input box — the shared TextField look inside doodle form
    /// cards (mirrors GrowthRecordFormSheet's measurement fields).
    /// Classic: a borderless system field fill.
    func doodleFieldBox(fill: Color? = nil, cornerRadius: CGFloat = 12) -> some View {
        modifier(DoodleFieldBoxModifier(fill: fill, cornerRadius: cornerRadius))
    }
}

private struct DoodleFieldBoxModifier: ViewModifier {
    var fill: Color?
    var cornerRadius: CGFloat

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style

    func body(content: Content) -> some View {
        if style == .classic {
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ParentClassicColors.fieldFill)
                )
        } else {
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(fill ?? theme.cream)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(theme.ink, lineWidth: 2)
                )
        }
    }
}

// MARK: - Menu picker row

/// "label ­— value▾" row for menu pickers inside DoodleFormCard, replacing
/// the system Form picker row. The picker itself keeps native behaviour.
struct DoodleMenuPickerRow<PickerContent: View>: View {
    let label: String
    @ViewBuilder var picker: () -> PickerContent

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style

    var body: some View {
        HStack {
            if style == .classic {
                Text(label)
            } else {
                Text(label)
                    .font(.doodleHandwrite(16))
                    .foregroundStyle(theme.ink)
            }
            Spacer()
            picker()
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(style == .classic ? Color.secondary : theme.inkSoft)
        }
    }
}

// MARK: - Section footer

/// Soft-ink footer text for doodle Lists — replaces the system gray caption
/// footer (the counterpart of DoodleSectionHeader). Classic: a bare Text so
/// the List renders its stock footer treatment.
struct DoodleSectionFooter: View {
    let text: String

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style

    var body: some View {
        if style == .classic {
            Text(text)
        } else {
            Text(text)
                .font(.doodleBody(13))
                .foregroundStyle(theme.inkSoft)
                .textCase(nil)
        }
    }
}

// MARK: - Settings row skeleton

/// icon stamp + handwritten title (+ optional soft subtitle) + trailing
/// content — the standard row skeleton for the Settings / archive lists.
/// Classic: system fonts and label colors; the icon badge itself already
/// drops its ink ring in classic mode.
struct DoodleSettingsRow<Trailing: View>: View {
    let icon: String
    /// Circle fill behind the icon; nil = white.
    var iconFill: Color? = nil
    /// Icon color; nil = theme.ink.
    var iconTint: Color? = nil
    let title: String
    var subtitle: String? = nil
    /// Destructive rows keep their semantics across styles: doodle shows
    /// them on an appDanger card (set by the call site), classic renders
    /// the native red-text convention instead.
    var isDestructive: Bool = false
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style

    var body: some View {
        HStack(spacing: 12) {
            DoodleIconBadge(
                systemName: icon,
                tint: style == .classic && isDestructive ? Color.appDanger : (iconTint ?? theme.ink),
                fill: iconFill,
                size: 34
            )
            VStack(alignment: .leading, spacing: 2) {
                if style == .classic {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(isDestructive ? Color.appDanger : Color.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(Color.secondary)
                    }
                } else {
                    Text(title)
                        .font(.doodleHandwrite(16))
                        .foregroundStyle(theme.ink)
                    if let subtitle {
                        Text(subtitle)
                            .font(.doodleBody(12))
                            .foregroundStyle(theme.inkSoft)
                    }
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

// MARK: - Icon picker cell

/// One selectable icon inside the 圖示 grids (task / reward / level form
/// sheets). Doodle: ink icon on a cream circle, primary fill + ink ring when
/// selected. Classic: secondary icon on a field fill, primary tint + ring
/// when selected.
struct DoodleIconPickerCell: View {
    let systemName: String
    let isSelected: Bool
    var size: CGFloat = 36

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style

    private var iconFont: Font {
        size >= 44 ? .title3.weight(.bold) : .body.weight(.bold)
    }

    var body: some View {
        if style == .classic {
            Image(systemName: systemName)
                .font(iconFont)
                .foregroundStyle(isSelected ? theme.primary : Color.secondary)
                .frame(width: size, height: size)
                .background(
                    Circle().fill(isSelected ? theme.primary.opacity(0.18) : ParentClassicColors.fieldFill)
                )
                .overlay(
                    Circle().stroke(theme.primary, lineWidth: isSelected ? 2 : 0)
                )
        } else {
            Image(systemName: systemName)
                .font(iconFont)
                .foregroundStyle(isSelected ? theme.ink : theme.inkSoft.opacity(0.6))
                .frame(width: size, height: size)
                .background(
                    Circle().fill(isSelected ? theme.primary.opacity(0.5) : theme.cream)
                )
                .overlay(
                    Circle().stroke(theme.ink, lineWidth: isSelected ? 2 : 0)
                )
        }
    }
}

// MARK: - PIN pad key

/// Round doodle number key for the parent PIN pads (paper fill, ink border,
/// hard offset shadow) — the doodle counterpart of the launch screen's
/// system-styled PINButton. Classic: mirrors that PINButton (plain system
/// circle with a soft shadow).
struct DoodlePINPadKey: View {
    let label: String
    var action: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        if style == .classic {
            Button(action: action) {
                Text(label)
                    .font(.title)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.primary.opacity(isEnabled ? 1 : 0.35))
                    .frame(width: 72, height: 72)
                    .background(
                        Circle()
                            .fill(ParentClassicColors.surface.opacity(isEnabled ? 1 : 0.5))
                            .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
                    )
            }
            .buttonStyle(.plain)
        } else {
            Button(action: action) {
                Text(label)
                    .font(.doodleDisplay(26))
                    .foregroundStyle(theme.ink.opacity(isEnabled ? 1 : 0.35))
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(theme.paper.opacity(isEnabled ? 1 : 0.5)))
                    .overlay(Circle().stroke(theme.ink.opacity(isEnabled ? 1 : 0.4), lineWidth: 2.5))
                    .background(
                        Circle()
                            .fill(theme.ink.opacity(isEnabled ? 1 : 0.25))
                            .offset(x: 2, y: 3)
                    )
            }
            .buttonStyle(.plain)
        }
    }
}
