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
// Additive only: nothing in DoodleDecor / DoodleCard / DoodleButton changes.

// MARK: - Paper background

/// `theme.paper` + ruled notebook lines, edge to edge — the standard
/// parent-screen backdrop (mirrors GrowthTrackingView's paperBackground).
struct DoodlePaperBackground: View {
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        ZStack {
            theme.paper
            RuledPaperBackground()
        }
        .ignoresSafeArea()
    }
}

// MARK: - List scaffolding

extension View {
    /// Standard doodle List-row treatment: keeps the hard offset shadow
    /// inside the row bounds, clears the system row chrome, and floats the
    /// card on the ruled paper. Apply AFTER `doodleCardStyle`.
    func doodleListRow(vertical: CGFloat = 4, horizontal: CGFloat = 20) -> some View {
        self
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

/// Hand-written section header for doodle Lists — replaces the system
/// uppercase gray caption.
struct DoodleSectionHeader: View {
    let text: String
    var font: Font = .doodleHandwrite(17)

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(theme.ink)
            .textCase(nil)
    }
}

// MARK: - Toolbar text button

/// Capsule toolbar button in the doodle language — the text counterpart of
/// DoodleNavCircleButton, for 取消/建立/儲存-style actions on sheets.
struct DoodleToolbarTextButton: View {
    let text: String
    /// nil = paper (neutral). Pass a hue (theme.gold / theme.red …) for the
    /// prominent / destructive variant.
    var fill: Color? = nil
    var action: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.doodleHandwrite(16))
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

// MARK: - Action label (for .borderless buttons inside List rows)

/// Mini doodle button face — pastel fill, ink text, ink border, hard 2×2
/// shadow. Used as the *label* of `.borderless` buttons inside List rows
/// (approve / reject / partial …), where a custom ButtonStyle would break
/// the per-button hit-target separation the rows rely on.
struct DoodleActionLabel: View {
    let text: String
    /// Semantic pastel: theme.green (通過) / theme.red (退回) / theme.orange…
    let fill: Color

    @Environment(\.doodleTheme) private var theme

    var body: some View {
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

// MARK: - Icon badge

/// Small round icon "stamp" with an ink border — row leading icons, banner
/// icons, stat icons.
struct DoodleIconBadge: View {
    let systemName: String
    /// Icon color; nil = theme.primary.
    var tint: Color? = nil
    /// Circle fill; nil = white.
    var fill: Color? = nil
    var size: CGFloat = 34

    @Environment(\.doodleTheme) private var theme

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
        Image(systemName: resolvedName)
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(tint ?? theme.primary)
            .frame(width: size, height: size)
            .background(Circle().fill(fill ?? Color.white))
            .overlay(Circle().stroke(theme.ink, lineWidth: 2))
    }
}

// MARK: - Dashed divider

/// Hand-drawn dashed ink divider (same recipe as the growth page's private
/// DoodleDashedDivider — republished here for the other parent screens).
struct DoodleDashedLine: View {
    @Environment(\.doodleTheme) private var theme

    var body: some View {
        LinePath()
            .stroke(
                theme.ink.opacity(0.25),
                style: StrokeStyle(lineWidth: 1.5, dash: [5, 5])
            )
            .frame(height: 1.5)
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
/// cards.
struct DoodleFormCard<Content: View>: View {
    var title: String? = nil
    /// nil = theme.cream.
    var background: Color? = nil
    @ViewBuilder var content: () -> Content

    @Environment(\.doodleTheme) private var theme

    var body: some View {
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

// MARK: - Field box

extension View {
    /// Ink-bordered input box — the shared TextField look inside doodle form
    /// cards (mirrors GrowthRecordFormSheet's measurement fields).
    func doodleFieldBox(fill: Color? = nil, cornerRadius: CGFloat = 12) -> some View {
        modifier(DoodleFieldBoxModifier(fill: fill, cornerRadius: cornerRadius))
    }
}

private struct DoodleFieldBoxModifier: ViewModifier {
    var fill: Color?
    var cornerRadius: CGFloat

    @Environment(\.doodleTheme) private var theme

    func body(content: Content) -> some View {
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

// MARK: - Menu picker row

/// "label ­— value▾" row for menu pickers inside DoodleFormCard, replacing
/// the system Form picker row. The picker itself keeps native behaviour.
struct DoodleMenuPickerRow<PickerContent: View>: View {
    let label: String
    @ViewBuilder var picker: () -> PickerContent

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack {
            Text(label)
                .font(.doodleHandwrite(16))
                .foregroundStyle(theme.ink)
            Spacer()
            picker()
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(theme.inkSoft)
        }
    }
}

// MARK: - Section footer

/// Soft-ink footer text for doodle Lists — replaces the system gray caption
/// footer (the counterpart of DoodleSectionHeader).
struct DoodleSectionFooter: View {
    let text: String

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        Text(text)
            .font(.doodleBody(13))
            .foregroundStyle(theme.inkSoft)
            .textCase(nil)
    }
}

// MARK: - Settings row skeleton

/// icon stamp + handwritten title (+ optional soft subtitle) + trailing
/// content — the standard row skeleton for the Settings / archive lists.
struct DoodleSettingsRow<Trailing: View>: View {
    let icon: String
    /// Circle fill behind the icon; nil = white.
    var iconFill: Color? = nil
    /// Icon color; nil = theme.ink.
    var iconTint: Color? = nil
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.doodleTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            DoodleIconBadge(
                systemName: icon,
                tint: iconTint ?? theme.ink,
                fill: iconFill,
                size: 34
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.doodleHandwrite(16))
                    .foregroundStyle(theme.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(.doodleBody(12))
                        .foregroundStyle(theme.inkSoft)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

// MARK: - PIN pad key

/// Round doodle number key for the parent PIN pads (paper fill, ink border,
/// hard offset shadow) — the doodle counterpart of the launch screen's
/// system-styled PINButton.
struct DoodlePINPadKey: View {
    let label: String
    var action: () -> Void

    @Environment(\.doodleTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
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
