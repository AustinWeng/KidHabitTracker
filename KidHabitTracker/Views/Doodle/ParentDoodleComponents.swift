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
    /// false＝清爽繪本不畫固定高度的頂部色帶，由頁面用 `StyleHeaderBand` 畫跟著內容的色帶
    /// （旅行地點卡）。糖果貼紙與經典簡約不受影響。
    var showsBand = true

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        if style == .classic {
            ParentClassicColors.background
                .ignoresSafeArea()
        } else if !visualStyle.isLegacyLook {
            StyleBackdrop(band: showsBand ? .parent : nil)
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
    /// 1.17：B／C 的卡片改柔影（畫在底圖上、不佔版面），硬陰影的右／下補位
    /// padding 只會變成多出來的空白，所以只在 1.16 手繪 A 保留（§3 doodleListRow）。
    @Environment(\.visualStyle) private var visualStyle

    func body(content: Content) -> some View {
        if style == .classic {
            content
        } else if visualStyle.isLegacyLook {
            content
                .padding(.trailing, DoodleTokens.shadowOffset.width)
                .padding(.bottom, DoodleTokens.shadowOffset.height)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(
                    top: vertical, leading: horizontal,
                    bottom: vertical, trailing: horizontal
                ))
        } else {
            // B／C：拿掉硬陰影的不對稱補位（右 3、下 5）。List 的每一列會把超出列高的
            // 柔影切成一條直線（實測），所以下方間距改放在列「裡面」讓影子有地方畫
            // （列距 2v＋2，預設 10pt＝設計稿任務列的間距），並請卡片改用貼身的小柔影。
            content
                .padding(.bottom, vertical + 2)
                .environment(\.doodleCardCompactShadow, true)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(
                    top: vertical, leading: horizontal,
                    bottom: 0, trailing: horizontal
                ))
        }
    }
}

/// Hand-written section header for doodle Lists — replaces the system
/// uppercase gray caption. Classic: a bare Text so the List renders its
/// stock section-header treatment.
///
/// 1.17（§3「DoodleSectionHeader」）：B 17／900 墨色、C 16／900 墨色；
/// 呼叫端傳的手寫字級只影響 1.16 手繪 A。
struct DoodleSectionHeader: View {
    let text: String
    /// nil＝1.16 的 `.doodleHandwrite(17)`。只有手繪 A 會用到，B／C 固定 §3 字級。
    var font: ParentFontSpec? = nil

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if style == .classic {
            Text(text)
        } else if visualStyle.isLegacyLook {
            Text(text)
                .font(font?.doodleFont ?? .doodleHandwrite(17))
                .foregroundStyle(theme.ink)
                .textCase(nil)
        } else {
            Text(text)
                .font(.styleTitle(visualStyle == .candy ? 17 : 16))
                .foregroundStyle(tokens.ink)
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
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if style == .classic {
            Button(action: action) {
                Text(text)
                    .fontWeight(fill == nil ? .regular : .semibold)
            }
            .tint(theme.primary)
        } else if !visualStyle.isLegacyLook {
            styledButton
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

    // MARK: 1.17 B／C

    private enum Variant { case plain, emphasis, danger }

    /// nil＝一般（取消）；`theme.red`＝破壞性（確定退回）；其他顏色＝強調（儲存／建立）。
    private var variant: Variant {
        guard let fill else { return .plain }
        return fill == theme.red ? .danger : .emphasis
    }

    /// §3「DoodleToolbarTextButton」：
    /// - B：一般＝白膠囊＋柔影、墨字；強調＝`#1F2A44` 膠囊＋白字
    /// - C：一般＝無底文字鈕（主題 `text` 色）；強調＝`#2B2438` 膠囊＋白字
    /// - 破壞性兩種風格都用 §1 的 danger 色組（B 無邊、C 1.5pt 淡邊）
    /// 停用時換成實色的淡底＋次要字，不用半透明（§5.2）。
    private var styledButton: some View {
        let candy = visualStyle == .candy
        let face: (fill: Color, text: Color, border: Color, shadow: Color) = {
            switch (variant, isEnabled) {
            case (.plain, true):
                return (candy ? tokens.surface : .clear, candy ? tokens.ink : tokens.text, .clear,
                        candy ? tokens.cardShadowColor : .clear)
            case (.plain, false):
                return (candy ? tokens.surface : .clear, tokens.inkSoft, .clear, .clear)
            case (.emphasis, true):
                return (tokens.inkButtonFill, tokens.inkButtonText, .clear,
                        tokens.inkButtonFill.opacity(0.22))
            case (.danger, true):
                return (tokens.dangerFill, tokens.dangerText, candy ? .clear : tokens.dangerBorder, .clear)
            case (.emphasis, false), (.danger, false):
                return (candy ? tokens.divider : tokens.warmGray, tokens.inkSoft,
                        candy ? .clear : tokens.cardBorder, .clear)
            }
        }()
        let hasCapsule = candy || variant != .plain

        return Button(action: action) {
            Text(text)
                .font(.styleTitle(15))
                // 1.12.2：iOS 26 工具列的緊湊槽位會把「取消」壓成「取」——
                // 單行＋不可壓縮寬度。
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(face.text)
                .padding(.horizontal, hasCapsule ? 14 : 6)
                .padding(.vertical, 7)
                .background(
                    Capsule()
                        .fill(face.fill)
                        .shadow(color: face.shadow, radius: 5, x: 0, y: 3)
                )
                .overlay(Capsule().strokeBorder(face.border, lineWidth: 1.5))
                .contentShape(Capsule())
        }
        // 縮放、不改透明度：`.plain` 在停用時會被系統整顆淡化約 50%（iOS 26.5 實測），
        // 上面的實色停用樣式就變回半透明了（§5.2）。
        .buttonStyle(StylePressScaleButtonStyle())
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
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    /// 1.17 B／C：停用時自己畫實色停用樣式（經典簡約由呼叫端 `classicDisabledOpacity` 淡化）。
    @Environment(\.isEnabled) private var isEnabled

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
        } else if !visualStyle.isLegacyLook {
            styledBody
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

    // MARK: 1.17 B／C

    /// 呼叫端傳的是舊色票的語意色（`theme.green`＝通過、`theme.red`＝退回、
    /// `theme.orange`＝部分），這裡換成 §3 的按鈕色組；呼叫端一行不用改。
    /// 比對的是同一個環境 `doodleTheme`，所以約定 sheet 換成小孩色票時也對得上。
    private var face: (fill: Color, text: Color, border: Color) {
        // 停用（「拒絕」等總覽卡決定、日記匯出還沒選小孩）：實色淡底＋次要字，和
        // DoodleButtonStyle、導覽列圓鈕同一套——B 分隔線藍＋白邊、C 暖灰＋1.5pt 邊（§5.2 不用半透明）。
        if !isEnabled {
            return visualStyle == .candy
                ? (tokens.divider, tokens.inkSoft, .white)
                : (tokens.warmGray, tokens.inkSoft, tokens.cardBorder)
        }
        if fill == theme.green || fill == theme.lime { return tokens.positiveFace }
        if fill == theme.red { return tokens.negativeFace }
        if fill == theme.orange { return tokens.cautionFace }
        return (fill, tokens.ink, visualStyle == .candy ? .white : tokens.cardBorder)
    }

    /// §3「DoodleActionLabel」：B＝色塊＋3pt 白邊＋同色系柔影（設計稿 B-parent
    /// 的保留／刪除鈕）；C＝淡色底＋同色淡邊、無影（C-parent）。高度至少 44
    /// （§5.2 可點範圍），不再有墨框與硬陰影。
    private var styledBody: some View {
        let candy = visualStyle == .candy
        let face = face
        let shape = RoundedRectangle(cornerRadius: tokens.tileRadius, style: .continuous)
        let shadow: Color = candy && isEnabled
            ? (face.fill.candyShadowTint() ?? tokens.shadowTint).opacity(0.24)
            : .clear

        return Text(text)
            .font(.styleTitle(candy ? 16 : 15))
            .foregroundStyle(face.text)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                shape
                    .fill(face.fill)
                    .shadow(color: shadow, radius: 6, x: 0, y: 5)
            )
            .overlay(shape.strokeBorder(face.border, lineWidth: candy ? 3 : 1.5))
    }
}

// MARK: - Icon badge

/// Small round icon "stamp" with an ink border — row leading icons, banner
/// icons, stat icons. Classic: same circle + tint, minus the hand-drawn ink
/// stroke.
struct DoodleIconBadge: View {
    let systemName: String
    /// Icon color; nil = theme.primary（1.17 B／C：nil＝B 墨色、C 主題 `text` 色）。
    var tint: Color? = nil
    /// Circle fill; nil = white（1.17 B／C：nil＝B 白、C 主題 `tint` 淡底）。
    var fill: Color? = nil
    var size: CGFloat = 34

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    /// A stored icon name can outrun the OS symbol catalog (e.g. the seeded
    /// "ferriswheel" reward is missing from the iOS 26+ catalogs) — an
    /// unresolvable name would render an empty stamp. 1.17：和小孩端共用
    /// `StoredSymbol`——已知失效的名稱換成替代符號，其他找不到的仍退回 sparkles。
    private var resolvedName: String {
        StoredSymbol.displayName(systemName)
    }

    var body: some View {
        if style == .classic {
            Image(systemName: resolvedName)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(tint ?? theme.primary)
                .frame(width: size, height: size)
                .background(Circle().fill(fill ?? ParentClassicColors.fieldFill))
        } else if visualStyle.isLegacyLook {
            // 1.16 手繪 A 原樣（2pt 墨框）。
            Image(systemName: resolvedName)
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(tint ?? theme.primary)
                .frame(width: size, height: size)
                .background(Circle().fill(fill ?? Color.white))
                .overlay(Circle().stroke(theme.ink, lineWidth: 2))
        } else {
            styledBody
        }
    }

    /// 1.17 §3「DoodleIconBadge」：B＝白圓（或類別淡色）、無框、墨色圖示；
    /// C＝主題／類別 `tint` 圓、無框、`text` 色圖示。圖示色在底色上不到 3:1 時
    /// 退回墨色／`text`（`StyleTokens.legibleIcon`）——舊呼叫端有把 `theme.primary`
    /// 當圖示色的（例如獎勵管理的列），1.17 起那是淡色填色。
    private var styledBody: some View {
        let candy = visualStyle == .candy
        let background = fill ?? (candy ? tokens.surface : tokens.tint)
        let icon = tokens.legibleIcon(tint ?? (candy ? tokens.ink : tokens.text), on: background)

        return Image(systemName: resolvedName)
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(icon)
            .frame(width: size, height: size)
            .background(Circle().fill(background))
    }
}

// MARK: - Dashed divider

/// Hand-drawn dashed ink divider (same recipe as the growth page's private
/// DoodleDashedDivider — republished here for the other parent screens).
/// Classic: a stock Divider.
struct DoodleDashedLine: View {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if style == .classic {
            Divider()
        } else if !visualStyle.isLegacyLook {
            // 1.17 §3「DoodleDashedLine」：1pt 實線（B #D6E6F5、C #ECE6DC）。
            Rectangle()
                .fill(tokens.divider)
                .frame(height: 1)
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
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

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
        } else if !visualStyle.isLegacyLook {
            // 1.17 §3「DoodleFormCard」：B 白卡＋4pt 白邊＋藍柔影、C 白卡＋1.5pt 邊
            // （卡片本身交給 doodleCardStyle 的 B／C 分支）；小標改 §2.5 次要說明字。
            VStack(alignment: .leading, spacing: 12) {
                if let title {
                    Text(title)
                        .font(.styleCaption(visualStyle == .candy ? 14 : 13))
                        .foregroundStyle(tokens.inkSoft)
                }
                content()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .doodleCardStyle(background: background ?? theme.cream)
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
    ///
    /// 1.17：`fill` 只影響 1.16 手繪 A（呼叫端傳的 `theme.paper`／`theme.cream`
    /// 是配手繪 A 的奶油卡；B／C 兩者都是白色）。B／C 的輸入框固定 §3 的底色。
    ///
    /// `onPage`（1.17 第 5 批）：輸入框直接放在頁面背景上、沒有外層白卡時傳 true——
    /// B 的天空藍輸入框放在天空藍頁面上會整個看不見，改成白底＋小柔影；C 不受影響
    /// （暖灰＋細邊放在白頁面上本來就清楚）。經典簡約兩條路忽略。
    func doodleFieldBox(fill: Color? = nil, cornerRadius: CGFloat = 12, onPage: Bool = false) -> some View {
        modifier(DoodleFieldBoxModifier(fill: fill, cornerRadius: cornerRadius, onPage: onPage))
    }
}

private struct DoodleFieldBoxModifier: ViewModifier {
    var fill: Color?
    var cornerRadius: CGFloat
    var onPage: Bool = false

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    func body(content: Content) -> some View {
        if style == .classic {
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ParentClassicColors.fieldFill)
                )
        } else if !visualStyle.isLegacyLook {
            // §3「doodleFieldBox」：B＝天空藍 #EAF6FF 底、無框；
            // C＝暖灰 #F6F3EE 底＋1.5pt #ECE6DC。
            let candy = visualStyle == .candy
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let candyOnPage = candy && onPage
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    shape
                        .fill(candyOnPage ? tokens.surface : (candy ? tokens.bg : tokens.warmGray))
                        .shadow(color: candyOnPage ? tokens.cardShadowColor : .clear, radius: 5, x: 0, y: 3)
                )
                .overlay(shape.strokeBorder(candy ? Color.clear : tokens.cardBorder, lineWidth: 1.5))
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
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        HStack {
            if style == .classic {
                Text(label)
            } else if !visualStyle.isLegacyLook {
                // 1.17：§2.5 內文字（B 15、C 14／700），不再用 Gaegu。
                Text(label)
                    .font(.styleBody(visualStyle == .candy ? 15 : 14))
                    .foregroundStyle(tokens.ink)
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
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        if style == .classic {
            Text(text)
        } else if !visualStyle.isLegacyLook {
            // 1.17 §3「DoodleSectionFooter」：B 13／700、C 12.5／700，`inkSoft`。
            Text(text)
                .font(.styleCaption(visualStyle == .candy ? 13 : 12.5))
                .foregroundStyle(tokens.inkSoft)
                .textCase(nil)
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
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    /// 1.17 B／C：列所在的開關／按鈕停用時（例如 iCloud 關閉時的旅行共享開關），
    /// 圖示章換實色淡底（B 分隔線藍、C 暖灰）＋次要色圖示、標題換次要色——取代
    /// 1.16 呼叫端整張卡 55% 半透明的做法（§5.2）。經典簡約兩條路不讀這個值。
    @Environment(\.isEnabled) private var isEnabled

    /// 只有 B／C 才畫停用樣式；經典簡約兩條路的參數逐值不變。
    private var styledDisabled: Bool {
        !isEnabled && style != .classic && !visualStyle.isLegacyLook
    }

    var body: some View {
        HStack(spacing: 12) {
            DoodleIconBadge(
                systemName: icon,
                tint: styledDisabled
                    ? tokens.inkSoft
                    : (style == .classic && isDestructive ? Color.appDanger : (iconTint ?? theme.ink)),
                fill: styledDisabled ? (visualStyle == .candy ? tokens.divider : tokens.warmGray) : iconFill,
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
                } else if !visualStyle.isLegacyLook {
                    // 1.17 §3：B／C 列標題 SF Rounded heavy、副標次要說明字；
                    // 破壞性列的底色仍由呼叫端的卡片決定（和手繪 A 相同）。那張卡是
                    // `appDangerFill`（B #FFB3C7、C #FFC2CE），inkSoft 放上去只有
                    // 4.38／3.82:1，所以破壞性列的副標改墨色（§1 一般文字 4.5）。
                    let candy = visualStyle == .candy
                    Text(title)
                        .font(.styleTitle(candy ? 16 : 15))
                        .foregroundStyle(isEnabled ? tokens.ink : tokens.inkSoft)
                    if let subtitle {
                        Text(subtitle)
                            .font(.styleCaption(candy ? 13 : 12.5))
                            .foregroundStyle(isDestructive ? tokens.ink : tokens.inkSoft)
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
///
/// 1.17：編輯表單會把獎勵／範本現在存的名稱補進格子裡（可能是舊版的失效名稱），
/// 所以圖示一律經過 `StoredSymbol` 解析，不會畫出空格。
struct DoodleIconPickerCell: View {
    let systemName: String
    let isSelected: Bool
    var size: CGFloat = 36

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var style
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    private var iconFont: Font {
        size >= 44 ? .title3.weight(.bold) : .body.weight(.bold)
    }

    var body: some View {
        if style == .classic {
            Image(storedSymbol: systemName)
                .font(iconFont)
                .foregroundStyle(isSelected ? theme.primary : Color.secondary)
                .frame(width: size, height: size)
                .background(
                    Circle().fill(isSelected ? theme.primary.opacity(0.18) : ParentClassicColors.fieldFill)
                )
                .overlay(
                    Circle().stroke(theme.primary, lineWidth: isSelected ? 2 : 0)
                )
        } else if !visualStyle.isLegacyLook {
            styledBody
        } else {
            Image(storedSymbol: systemName)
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

    /// 1.17 §3：B＝白圓＋柔影，選中＝`candy` 底＋4pt 墨色框（36pt 小格 3pt）；C＝白圓＋1.5pt 邊，
    /// 選中＝`tint` 底＋2.5pt `button` 框。未選中的圖示是實色 `inkSoft`
    /// （手繪 A 是 60% 半透明，§5.2 不再用半透明灰化）。
    private var styledBody: some View {
        let candy = visualStyle == .candy
        let fill: Color = isSelected ? (candy ? tokens.candy : tokens.tint) : tokens.surface
        let border: Color = isSelected ? (candy ? tokens.ink : tokens.button) : (candy ? .clear : tokens.cardBorder)
        // B 的 4pt 墨框是給 44pt 以上的格子；36pt 的小格用 3pt（和主題顏色圓點的
        // 3pt 外環同粗），不然圖示會被框擠得太小。
        let borderWidth: CGFloat = isSelected ? (candy ? (size >= 44 ? 4 : 3) : 2.5) : 1.5
        let icon: Color = isSelected ? (candy ? tokens.ink : tokens.text) : tokens.inkSoft

        return Image(storedSymbol: systemName)
            .font(iconFont)
            .foregroundStyle(icon)
            .frame(width: size, height: size)
            .background(
                Circle()
                    .fill(fill)
                    .shadow(color: candy && !isSelected ? tokens.cardShadowColor : .clear, radius: 4, x: 0, y: 3)
            )
            .overlay(Circle().strokeBorder(border, lineWidth: borderWidth))
            // §5.2 可點元件 ≥ 44×44：36pt 小格視覺不變，命中區往外撐到 44（每邊 4pt）。
            // 格子要夠寬才不會和隔壁重疊——見 `DoodleIconPickerGrid` 的 B／C 6 欄。
            .styleHitArea(max(0, (44 - size) / 2))
    }
}

/// 任務範本／獎勵表單的「圖示」格（`DoodleIconPickerCell` 36pt 小格）。
/// - 經典簡約兩條路：照 1.16 的 7 欄。
/// - B／C：6 欄。小格的命中區撐到 44pt 以後，欄距（格寬＋間距）也要 ≥ 44 才不會和
///   隔壁重疊；7 欄在 375–402pt 寬的 iPhone 只有約 40–43.7pt（iPhone 17 Pro 實測 43.7），
///   6 欄是 46.5–51pt。列距 12 → 每列 48pt，上下也不重疊（§5.2）。
/// - 選中比對也看 `StoredSymbol.canonical`：舊資料存的 `ferriswheel` 會標在它的替代符號
///   `ticket.fill` 那一格；沒按其他格就儲存時，存的仍是原字串（不改使用者資料）。
struct DoodleIconPickerGrid: View {
    let icons: [String]
    @Binding var selection: String

    @Environment(\.parentUIStyle) private var style
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        let styled = style != .classic && !visualStyle.isLegacyLook
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: styled ? 6 : 7), spacing: 12) {
            ForEach(icons, id: \.self) { icon in
                Button {
                    selection = icon
                } label: {
                    DoodleIconPickerCell(
                        systemName: icon,
                        isSelected: selection == icon || StoredSymbol.canonical(selection) == icon
                    )
                }
                .buttonStyle(.plain)
            }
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
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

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
        } else if !visualStyle.isLegacyLook {
            styledButton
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

    /// 1.17 §3：B＝72pt 白圓＋藍柔影（頂列圓鈕同一組影子）；C＝白圓＋1.5pt 邊＋
    /// 中性柔影。數字用 Fredoka。停用時換成實色淡底＋次要字、拿掉影子，不用半透明。
    private var styledButton: some View {
        let candy = visualStyle == .candy
        // 停用的淡底：B 用分隔線藍（頁面底色是天空藍，用 bg 會整顆消失）、C 用暖灰。
        let fill: Color = isEnabled ? tokens.surface : (candy ? tokens.divider : tokens.warmGray)
        let shadow: Color = !isEnabled ? .clear : (candy
            ? Color(red: 40 / 255, green: 120 / 255, blue: 200 / 255).opacity(0.16)
            : tokens.cardShadowColor)

        return Button(action: action) {
            Text(label)
                .font(.styleNumber(28))
                .foregroundStyle(isEnabled ? tokens.ink : tokens.inkSoft)
                .frame(width: 72, height: 72)
                .background(
                    Circle()
                        .fill(fill)
                        .shadow(color: shadow, radius: candy ? 7 : 5, x: 0, y: candy ? 6 : 4)
                )
                .overlay(Circle().strokeBorder(candy ? Color.clear : tokens.cardBorder, lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(StylePressScaleButtonStyle())
    }
}

/// B／C 的按壓回饋：縮放（和 DoodleButtonStyle 的 B／C 分支一致），不改透明度。
struct StylePressScaleButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}
