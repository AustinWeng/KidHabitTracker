import SwiftUI

// 1.17 第 5 批（長尾畫面）共用的糖果貼紙／清爽繪本小元件（DESIGN_1.17_STYLES.md §3、§5.1）。
//
// 第 1、2 批的共用元件（DoodleCard、DoodlePill、DoodleIconBadge、DoodleNavCircleButton…）
// 已經自己依風格分支。這裡補的是長尾畫面（日記、旅行、約定、成長、PIN、週／月總覽）
// 反覆手寫的幾種樣式，讓各頁不必每頁手寫一份：
//
//   StyleCircleFace   圓形圖示鈕（播放、麥克風、錄音停止、照片的「×」、步進鈕、國旗）
//   styleSelectable   可選取的格子／膠囊（心情、星期、同行的孩子）
//   StyleChipFace     小膠囊文字鈕（「打開設定」「移除」「改判通過」「再說一次」）
//   stylePhotoFrame   照片框
//   StyleAddTile      虛線「＋」新增格／處理中格
//   StylePINDot       PIN 圓點
//   styleHitArea      視覺不變、命中區撐到 44pt 以上
//   styleHitFrame     排版框撐到 44pt、整塊可點（換行排列的貼紙）
//   classicDisabledOpacity  只在經典簡約兩條路套「整塊停用半透明」
//
// 這些元件**只畫 B／C**：呼叫端先判斷自己是不是走新風格
// （`parentUIStyle != .classic` 且 `!visualStyle.isLegacyLook`），經典簡約兩條路
// （1.8 原生、1.16 手繪 A）照舊走原本的程式，維持逐像素一致（§5.2）。
// 全部沒有墨框、墨色硬陰影、旋轉與半透明灰化；停用狀態一律換成實色淡底＋次要色。

// MARK: - 圓形圖示鈕

/// B／C 的圓形圖示鈕外觀（Button 的 label；點擊行為由呼叫端決定）。
/// - `.prominent`（主要動作）：B＝主題 `candy` 填色＋白邊＋帶色柔影、墨色圖示；
///   C＝白底＋2.5pt `button` 框、`button` 色圖示、帶色淡柔影（同今天頁的完成鈕 §1.5）。
/// - `.plain`（次要）：B＝白圓＋藍柔影；C＝白圓＋1.5pt `#ECE6DC`＋中性柔影（同頂列圓鈕）。
/// 停用（`isEnabled == false`）：B 分隔線藍／C 暖灰的實色底＋次要色圖示、拿掉影子。
struct StyleCircleFace<Icon: View>: View {
    enum Kind {
        case prominent
        case plain
    }

    var kind: Kind = .plain
    var diameter: CGFloat = 44
    @ViewBuilder var icon: () -> Icon

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let face = self.face
        icon()
            .foregroundStyle(face.icon)
            .frame(width: diameter, height: diameter)
            .background(
                Circle()
                    .fill(face.fill)
                    .shadow(color: face.shadow, radius: face.shadowRadius, x: 0, y: face.shadowY)
            )
            .overlay(Circle().strokeBorder(face.border, lineWidth: face.borderWidth))
            .contentShape(Circle())
    }

    private struct Face {
        var fill: Color
        var icon: Color
        var border: Color
        var borderWidth: CGFloat
        var shadow: Color
        var shadowRadius: CGFloat
        var shadowY: CGFloat
    }

    private var face: Face {
        let candy = visualStyle == .candy
        // 小圓（照片角落的「×」24pt）影子跟著縮，不然會糊成一團。
        let radiusCap = max(2, diameter / 6)
        let yCap = max(1.5, diameter / 7)
        guard isEnabled else {
            return Face(
                fill: candy ? tokens.divider : tokens.warmGray,
                icon: tokens.inkSoft,
                border: candy ? .clear : tokens.cardBorder,
                borderWidth: 1.5,
                shadow: .clear, shadowRadius: 0, shadowY: 0
            )
        }
        switch (kind, candy) {
        case (.prominent, true):
            // §2.3 完成按鈕：0 6 12 rgba(shadowRGB,0.40)；§2.2 大元件 4pt、小元件 3pt 白邊。
            return Face(
                fill: tokens.candy, icon: tokens.ink,
                border: .white, borderWidth: diameter >= 44 ? 4 : 3,
                shadow: tokens.shadowTint.opacity(0.40),
                shadowRadius: min(6, radiusCap), shadowY: min(6, yCap)
            )
        case (.prominent, false):
            return Face(
                fill: tokens.surface, icon: tokens.button,
                border: tokens.button, borderWidth: 2.5,
                shadow: tokens.shadowTint.opacity(0.18),
                shadowRadius: min(5, radiusCap), shadowY: min(4, yCap)
            )
        case (.plain, true):
            // §2.3 圓鈕：0 6 14 rgba(40,120,200,0.16)。
            return Face(
                fill: tokens.surface, icon: tokens.ink,
                border: .clear, borderWidth: 0,
                shadow: Color(red: 40 / 255, green: 120 / 255, blue: 200 / 255).opacity(0.16),
                shadowRadius: min(7, radiusCap), shadowY: min(6, yCap)
            )
        case (.plain, false):
            return Face(
                fill: tokens.surface, icon: tokens.ink,
                border: tokens.cardBorder, borderWidth: 1.5,
                shadow: tokens.cardShadowColor,
                shadowRadius: min(5, radiusCap), shadowY: min(4, yCap)
            )
        }
    }
}

extension StyleCircleFace where Icon == StyleCircleSymbol {
    /// SF Symbol 版：圖示字級預設為直徑的 0.4。
    init(systemName: String, kind: Kind = .plain, diameter: CGFloat = 44, iconSize: CGFloat? = nil) {
        self.init(kind: kind, diameter: diameter) {
            StyleCircleSymbol(systemName: systemName, size: iconSize ?? diameter * 0.4)
        }
    }
}

/// `StyleCircleFace(systemName:)` 的圖示（具名型別，讓 init 可以寫在 extension 裡）。
struct StyleCircleSymbol: View {
    let systemName: String
    let size: CGFloat

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: .heavy))
    }
}

// MARK: - 可選取的格子／膠囊

extension View {
    /// B／C 可選取的格子或膠囊（心情、星期、同行的孩子…），和 `DoodleIconPickerCell` 同一套：
    /// - 未選：B 白底＋小柔影、C 白底＋1.5pt `#ECE6DC`
    /// - 選中：B 主題 `candy` 底＋墨框（一般 3pt，`heavyBorder` 4pt）、C 主題 `tint` 底＋2.5pt `button` 框
    /// 字色由呼叫端決定（選中時 B 墨色、C 主題 `text` 色）。不旋轉、不用透明度區分未選（§5.2）。
    func styleSelectable<S: InsettableShape>(
        _ shape: S,
        isSelected: Bool,
        heavyBorder: Bool = false
    ) -> some View {
        modifier(StyleSelectableModifier(shape: shape, isSelected: isSelected, heavyBorder: heavyBorder))
    }
}

private struct StyleSelectableModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let isSelected: Bool
    let heavyBorder: Bool

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    func body(content: Content) -> some View {
        let candy = visualStyle == .candy
        let fill: Color = isSelected ? (candy ? tokens.candy : tokens.tint) : tokens.surface
        let border: Color = isSelected ? (candy ? tokens.ink : tokens.button) : (candy ? .clear : tokens.cardBorder)
        let width: CGFloat = isSelected ? (candy ? (heavyBorder ? 4 : 3) : 2.5) : 1.5
        let shadow: Color = candy && !isSelected ? tokens.cardShadowColor : .clear

        content
            .background(
                shape
                    .fill(fill)
                    .shadow(color: shadow, radius: 4, x: 0, y: 3)
            )
            .overlay(shape.strokeBorder(border, lineWidth: width))
    }
}

// MARK: - 小膠囊文字鈕

/// B／C 的小膠囊文字鈕外觀（約 30pt 高；命中區請呼叫端用 `.styleHitArea()` 撐到 44）。
/// - `.neutral`：B 白膠囊＋小柔影、墨字；C 暖灰膠囊＋1.5pt 邊、墨字（§3 DoodleButtonStyle `.ghost`）
/// - `.positive`：§3 DoodleActionLabel 的通過色組（B `#9BE38F`／C `#E2F7F1`＋`#0E7C66`）
/// - `.negative`：§1 danger 按鈕色組（B `#FFE0EC`＋`#A3173F`／C `#FFEDF1`＋`#B0254A`）
struct StyleChipFace: View {
    enum Kind {
        case neutral
        case positive
        case negative
    }

    let label: Text
    var icon: String? = nil
    var kind: Kind = .neutral

    init(_ key: LocalizedStringKey, icon: String? = nil, kind: Kind = .neutral) {
        self.label = Text(key)
        self.icon = icon
        self.kind = kind
    }

    init(verbatim text: String, icon: String? = nil, kind: Kind = .neutral) {
        self.label = Text(verbatim: text)
        self.icon = icon
        self.kind = kind
    }

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        let candy = visualStyle == .candy
        let face: (fill: Color, text: Color, border: Color) = {
            switch kind {
            case .neutral:  return (candy ? tokens.surface : tokens.warmGray, tokens.ink, candy ? .clear : tokens.cardBorder)
            case .positive: return tokens.positiveFace
            case .negative: return tokens.negativeFace
            }
        }()
        let shadow: Color = {
            guard candy else { return .clear }
            if kind == .neutral { return tokens.cardShadowColor }
            return (face.fill.candyShadowTint() ?? tokens.shadowTint).opacity(0.22)
        }()

        return HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: candy ? 12 : 11, weight: .heavy))
            }
            label
                .font(.styleTitle(candy ? 14 : 13))
                .lineLimit(1)
        }
        .foregroundStyle(face.text)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(face.fill)
                .shadow(color: shadow, radius: 4, x: 0, y: 3)
        )
        .overlay(Capsule().strokeBorder(face.border, lineWidth: candy ? 2 : 1.5))
    }
}

// MARK: - 命中區

extension View {
    /// 視覺與排版都不變，只把可點範圍往外多撐 `inset`（預設 8pt：約 30pt 高的膠囊 → 46pt，
    /// §5.2 可點元件 ≥ 44×44）。正負 padding 抵銷，所以不會推擠旁邊的元件
    /// （第 3 批年齡膠囊的做法）。
    func styleHitArea(_ inset: CGFloat = 8) -> some View {
        padding(inset)
            .contentShape(Rectangle())
            .padding(-inset)
    }

    /// 排版框撐到至少 `minSize`（預設 44）見方、整塊都可點；視覺置中、尺寸不變。
    /// 和 `styleHitArea` 的差別：這個會把排版撐大，命中區不會伸進鄰居的間距。
    /// 用在換行排列、列距可以跟著調的地方（約定原因貼紙：列距改 0，上下兩列的
    /// 44pt 命中區剛好相接、不重疊）。
    func styleHitFrame(_ minSize: CGFloat = 44) -> some View {
        frame(minWidth: minSize, minHeight: minSize)
            .contentShape(Rectangle())
    }
}

// MARK: - 停用：經典簡約才半透明

extension View {
    /// 1.16 以前「整塊停用就半透明」的寫法（導覽列「+」0.4、iCloud 關閉的旅行共享卡 0.55、
    /// 已指派的任務範本 0.45…）只留給經典簡約兩條路（1.8 原生、1.16 手繪 A），逐像素不變；
    /// B／C 不套透明度，改由裡面的元件自己畫實色停用樣式（淡底＋次要色，§5.2）。
    func classicDisabledOpacity(_ disabled: Bool, _ opacity: Double) -> some View {
        modifier(ClassicDisabledOpacityModifier(disabled: disabled, opacity: opacity))
    }
}

private struct ClassicDisabledOpacityModifier: ViewModifier {
    let disabled: Bool
    let opacity: Double

    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    func body(content: Content) -> some View {
        let styled = parentStyle != .classic && !visualStyle.isLegacyLook
        content.opacity(disabled && !styled ? opacity : 1)
    }
}

// MARK: - 照片框

extension View {
    /// B／C 的照片框（取代手繪 A 的 2–2.5pt 墨框）：B 不描邊（照片靠圓角界定，
    /// 白卡與天空藍底上都清楚），C 1.5pt `#ECE6DC`（和 C 的卡片同一條細線）。
    func stylePhotoFrame<S: InsettableShape>(_ shape: S) -> some View {
        modifier(StylePhotoFrameModifier(shape: shape))
    }
}

private struct StylePhotoFrameModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    func body(content: Content) -> some View {
        content
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(visualStyle == .candy ? Color.clear : tokens.cardBorder, lineWidth: 1.5)
            )
    }
}

// MARK: - 新增格（虛線＋）

/// 「＋」新增格或「整理中」格：B 白底＋2pt 次要色虛線、C 暖灰底＋1.5pt 次要色虛線，
/// 中間是圖示（`systemName`）或轉圈（`systemName == nil`）。手繪 A 是 60% 透明的虛線；
/// B／C 改實色（§5.2 不用半透明）。
///
/// 存的都是 Sendable 值（沒有 closure），所以可以直接放進 PhotosPicker 那種
/// Sendable 的 label closure（iOS 27 SDK），不會碰到 MainActor 隔離警告。
struct StyleAddTile: View {
    var cornerRadius: CGFloat = 16
    /// nil＝「整理中」轉圈。
    var systemName: String? = "plus"
    var iconSize: CGFloat = 22

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        let candy = visualStyle == .candy
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(candy ? tokens.surface : tokens.warmGray)
            .overlay(
                shape.strokeBorder(
                    tokens.inkSoft,
                    style: StrokeStyle(lineWidth: candy ? 2 : 1.5, dash: candy ? [6, 5] : [5, 4])
                )
            )
            .overlay {
                if let systemName {
                    Image(systemName: systemName)
                        .font(.system(size: iconSize, weight: .bold))
                        .foregroundStyle(tokens.inkSoft)
                } else {
                    ProgressView()
                        .tint(tokens.ink)
                }
            }
    }
}

// MARK: - PIN 圓點

/// PIN 輸入的圓點（16pt）：已輸入＝實心、未輸入＝同色 2pt 圓圈（系統鎖定畫面的語彙）。
/// 顏色 B 主題 `ringStrong`、C 主題 `button`，危險確認用 §1 的危險徽章色；對白底與
/// B 天空藍底都 ≥ 3:1（§1 非文字圖形）。淡色實心的未輸入點在天空藍底上只有 1.1:1，看不見。
struct StylePINDot: View {
    let filled: Bool
    var danger: Bool = false
    var size: CGFloat = 16

    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    var body: some View {
        let color: Color = danger ? tokens.dangerBadge : (visualStyle == .candy ? tokens.ringStrong : tokens.button)
        Circle()
            .fill(filled ? color : .clear)
            .overlay(Circle().strokeBorder(color, lineWidth: 2))
            .frame(width: size, height: size)
    }
}

/// 一排 4 個 PIN 圓點（B／C）。
struct StylePINDots: View {
    let filledCount: Int
    var total: Int = 4
    var danger: Bool = false

    var body: some View {
        HStack(spacing: 16) {
            ForEach(0..<total, id: \.self) { index in
                StylePINDot(filled: index < filledCount, danger: danger)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("已輸入 \(filledCount) 位"))
    }
}

// MARK: - PIN 數字鍵盤

/// B／C 的 PIN 數字鍵盤（3×4，DoodlePINPadKey 的 B／C 外觀：72pt 白圓）。
/// 冷卻中（`isDisabled`）每顆鍵換成實色停用樣式，不再整片 40% 半透明（§5.2）。
struct StylePINPad: View {
    var isDisabled: Bool = false
    let onDigit: (String) -> Void
    let onDelete: () -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 16) {
            ForEach(1...9, id: \.self) { number in
                DoodlePINPadKey(label: "\(number)") { onDigit("\(number)") }
            }
            DoodlePINPadKey(label: "") { }
                .hidden()
            DoodlePINPadKey(label: "0") { onDigit("0") }
            DoodlePINPadKey(label: "⌫") { onDelete() }
        }
        .disabled(isDisabled)
        .padding(.horizontal, 40)
    }
}

// MARK: - 三條路都包好的小元件（設定頁用）
//
// 下面幾個元件把「經典簡約（1.8 原生）／1.16 手繪 A／B・C」三條路包在一起，
// 讓設定頁這種大檔只換一行呼叫、不必多宣告環境值。前兩條路的程式碼是從原呼叫處
// 原封不動搬過來的（逐像素一致）。

/// PIN 設定／刪除確認 sheet 的 4 個圓點。
/// - 經典簡約：系統填色（未輸入 `fieldFill`）
/// - 1.16 手繪 A：紙色＋2pt 墨框
/// - B／C：`StylePINDots`（`danger` 用危險色）
struct DoodlePINDotsRow: View {
    let filledCount: Int
    /// 1.8／1.16 已輸入的填色（呼叫端原本的 `theme.primary`／`Color.appDanger`）。
    let legacyFill: Color
    var danger: Bool = false

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        if parentStyle != .classic && !visualStyle.isLegacyLook {
            StylePINDots(filledCount: filledCount, danger: danger)
        } else {
            HStack(spacing: 16) {
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(index < filledCount
                              ? legacyFill
                              : (parentStyle == .classic ? ParentClassicColors.fieldFill : theme.paper))
                        .frame(width: 16, height: 16)
                        .overlay(Circle().stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 2))
                }
            }
        }
    }
}

extension View {
    /// 設定頁小孩列的 34pt 頭像底圈。
    /// - 經典簡約：`fieldFill` 圓；1.16 手繪 A：白圓＋2pt 墨框
    /// - B／C：主題 `tint` 淡底圓、沒有墨框（同選人卡 C 的頭像框語彙）
    func doodleAvatarRing() -> some View {
        modifier(DoodleAvatarRingModifier())
    }
}

private struct DoodleAvatarRingModifier: ViewModifier {
    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle
    @Environment(\.styleTokens) private var tokens

    func body(content: Content) -> some View {
        if parentStyle != .classic && !visualStyle.isLegacyLook {
            content
                .background(Circle().fill(tokens.tint))
        } else {
            content
                .background(Circle().fill(parentStyle == .classic ? ParentClassicColors.fieldFill : .white))
                .overlay(Circle().stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 2))
        }
    }
}

/// 狀態小圓點（例：iCloud 已登入／未登入）。
/// - 經典簡約：綠／橘圓；1.16 手繪 A：同色＋1.5pt 墨框
/// - B／C：字色版的綠／橘（`greenText`／`orangeText`，淡色填色在白卡上只有 1.3:1），沒有墨框
struct DoodleStatusDot: View {
    let isOK: Bool
    var size: CGFloat = 10

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    var body: some View {
        if parentStyle != .classic && !visualStyle.isLegacyLook {
            Circle()
                .fill(isOK ? theme.greenText : theme.orangeText)
                .frame(width: size, height: size)
        } else {
            Circle()
                .fill(isOK ? theme.green : theme.orange)
                .frame(width: size, height: size)
                .overlay(Circle().stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : 1.5))
        }
    }
}

/// 照片／迷你地圖的框（旅行頁的縮圖、封面、地點卡照片格…）。
/// - B／C：`stylePhotoFrame`（B 不描邊、C 1.5pt `#ECE6DC`）
/// - 經典簡約兩條路：照原呼叫處的寫法裁切＋墨框（1.16 手繪 A 寬 `legacyLineWidth`；
///   1.8 原生看不見——原本有兩種寫法：寬度 0 或透明色，`classicStroke` 照原寫法選）
struct DoodlePhotoFrame<S: InsettableShape>: ViewModifier {
    enum ClassicStroke {
        /// 原寫法 `stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : w)`
        case zeroWidth
        /// 原寫法 `stroke(parentStyle == .classic ? Color.clear : theme.ink, lineWidth: w)`
        case clearColor
    }

    let shape: S
    let legacyLineWidth: CGFloat
    var classicStroke: ClassicStroke = .zeroWidth

    @Environment(\.doodleTheme) private var theme
    @Environment(\.parentUIStyle) private var parentStyle
    @Environment(\.visualStyle) private var visualStyle

    func body(content: Content) -> some View {
        if parentStyle != .classic && !visualStyle.isLegacyLook {
            content.stylePhotoFrame(shape)
        } else {
            switch classicStroke {
            case .zeroWidth:
                content
                    .clipShape(shape)
                    .overlay(shape.stroke(theme.ink, lineWidth: parentStyle == .classic ? 0 : legacyLineWidth))
            case .clearColor:
                content
                    .clipShape(shape)
                    .overlay(shape.stroke(parentStyle == .classic ? Color.clear : theme.ink, lineWidth: legacyLineWidth))
            }
        }
    }
}
