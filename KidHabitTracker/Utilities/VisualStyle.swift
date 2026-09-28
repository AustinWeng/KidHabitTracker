import SwiftUI
import UIKit

// 1.17 畫面風格（DESIGN_1.17_STYLES.md §4）。
//
// 每個人各自選「風格 × 主題色」：
//   • doodle    — 1.16 手繪塗鴉 A（原樣；所有人沒選過時的預設）
//   • candy     — B 糖果貼紙
//   • storybook — C 清爽繪本
//   • classic   — 1.8 經典簡約（只有家長能選；畫面與 1.16 一模一樣）
//
// 風格存在 `visualStyle.<ownerID>`（和 `doodlePalette.<ownerID>` 同一套 ownerID），
// 只存本機、不進 CloudKit。讀寫與遷移集中在 ThemeManager（DoodleTheme.swift）。
//
// 元件的分支規則（第 1 批起一律照這個順序判斷）：
//   1. `\.parentUIStyle == .classic` → 原生 iOS 分支（1.8 起就有，原封不動）
//   2. `\.visualStyle` 是 .candy / .storybook → 新畫法
//   3. `\.visualStyle.isLegacyLook`（手繪塗鴉；或家長選經典簡約、但畫面在
//      ParentTabView 之外，例如 PIN 閘門）→ 1.16 的手繪 A 畫法，維持和 1.16 逐像素一致
//      （元件不要直接比 `== .classic`，一律用 `isLegacyLook`）

// MARK: - Style model

enum VisualStyle: String, CaseIterable, Identifiable, Sendable {
    case doodle      // 1.16 手繪塗鴉 A（原樣）
    case candy       // B 糖果貼紙
    case storybook   // C 清爽繪本
    case classic     // 原生 iOS（僅家長端可選）

    var id: String { rawValue }

    /// 小孩「我的」頁可選的風格（順序＝切換器卡片順序）。
    static let childChoices: [VisualStyle] = [.doodle, .candy, .storybook]
    /// 家長設定 → 外觀可選的風格（多一個經典簡約）。
    static let parentChoices: [VisualStyle] = [.doodle, .candy, .storybook, .classic]

    /// UserDefaults key：`visualStyle.<ownerID>`。
    static func storageKey(forOwnerID ownerID: String) -> String {
        "visualStyle.\(ownerID)"
    }

    /// 沒存過值時的預設：所有角色（家長、小孩、`"default"`＝選人畫面、新手引導、
    /// PIN 閘門）都是手繪塗鴉；升級與全新安裝一樣，不做升級偵測。
    /// `role` 保留給呼叫端與測試表，目前不影響結果。
    static func defaultStyle(for role: UserRole?) -> VisualStyle {
        .doodle
    }

    /// 經典簡約只給家長：小孩與 `"default"` 拿到 `.classic`（例如截圖掛鉤
    /// 強制指定、或資料被改壞）一律退回手繪塗鴉（新預設）；手繪塗鴉每個角色都能選。
    func clamped(for role: UserRole?) -> VisualStyle {
        if self == .classic && role != .parent { return .doodle }
        return self
    }

    /// 純函數版的「讀出這個人的風格」，含 1.16 升級遷移規則：
    /// - 存過合法值 → 用它（經典簡約依角色夾住）
    /// - 家長沒存過 → 看 1.16 的全域 key `parentUIStyle`：`classic` → 經典簡約；
    ///   `doodle` 或不存在 → 手繪塗鴉
    /// - 小孩／`"default"` 沒存過 → 手繪塗鴉（不看舊 key）
    static func resolveStored(
        storedRaw: String?,
        role: UserRole?,
        legacyParentStyleRaw: String?
    ) -> VisualStyle {
        if let raw = storedRaw, let stored = VisualStyle(rawValue: raw) {
            return stored.clamped(for: role)
        }
        if role == .parent {
            return legacyParentStyleRaw == ParentUIStyle.classic.rawValue ? .classic : .doodle
        }
        return defaultStyle(for: role)
    }

    /// 家長端的 1.8 環境值：只有經典簡約注入 `.classic`，其他（塗鴉／B／C）維持 `.doodle`，
    /// 實際畫法由 `\.visualStyle` 決定。
    var parentUIStyle: ParentUIStyle {
        self == .classic ? .classic : .doodle
    }

    /// ParentTabView 之外走 1.16 手繪 A 畫法的兩種風格：手繪塗鴉本身，以及家長選了
    /// 經典簡約但畫面不在 ParentTabView 內（PIN 閘門、選人頁、各 sheet）。
    /// 元件判斷「要不要走新畫法」一律用這個，不要直接比 `== .classic`。
    var isLegacyLook: Bool {
        self == .classic || self == .doodle
    }

    var displayName: String {
        switch self {
        case .doodle:    return String(localized: "手繪塗鴉")
        case .candy:     return String(localized: "糖果貼紙")
        case .storybook: return String(localized: "清爽繪本")
        case .classic:   return String(localized: "經典簡約")
        }
    }

    /// 手繪塗鴉路的風格切換卡（1.16 ParentStyleSwitcher 的卡片格式：emoji＋名稱＋一行說明）。
    /// 塗鴉與經典簡約沿用 1.16 `ParentUIStyle` 的 emoji 與說明；B／C 是 1.17 補的。
    var emoji: String {
        switch self {
        case .doodle:    return "🎨"
        case .candy:     return "🍬"
        case .storybook: return "📖"
        case .classic:   return "⚙️"
        }
    }

    /// 卡片名稱下方的一行說明（同上，只用在塗鴉路的切換卡）。
    var caption: String {
        switch self {
        case .doodle:    return String(localized: "格線紙與手寫感")
        case .candy:     return String(localized: "糖果色的圓貼紙")
        case .storybook: return String(localized: "白底淡彩繪本感")
        case .classic:   return String(localized: "原生 iOS 樣式")
        }
    }
}

// MARK: - Style tokens

/// 第 1 節色票＋第 2 節形狀／陰影規格，依「風格 × 主題色」解析成一組值。
/// 新元件讀 `\.styleTokens`；舊元件照舊讀 `\.doodleTheme`（其欄位也已依風格換色）。
///
/// B 與 C 的語意不完全對稱，欄位命名以規格表為準，對方沒有的欄位填最接近的值：
/// 例如 B 沒有 `vivid`／`button`，填 `ringStrong`；C 沒有 `candy`，填 `tint`。
/// `classic` 與 `doodle` 的值由 1.16 色票推出（同一組，只有 `style` 標籤不同），只供
/// 新元件在這兩種風格下不至於拿到空值；1.16 手繪 A 的畫面本身不讀 StyleTokens。
struct StyleTokens: Sendable {
    let style: VisualStyle
    let palette: DoodlePalette

    // 中性色
    let bg: Color            // 全頁底色
    let surface: Color       // 白卡、圓鈕、膠囊
    let warmGray: Color      // C 的暖灰（色帶、膠囊、ghost 按鈕）；B 填 surface
    let ink: Color           // 主要文字
    let inkSoft: Color       // 次要文字
    let inkButtonFill: Color // 深色主按鈕底
    let inkButtonText: Color // 深色主按鈕字
    let inkButtonIcon: Color // 深色主按鈕圖示
    let divider: Color       // 分隔線（B #D6E6F5、C #ECE6DC）

    // 主題色（依 palette 變）
    let candy: Color         // B 糖果色；C 填 tint
    let ringStrong: Color    // B 進度環前景；C 填 vivid
    let ringTrack: Color     // B 進度環軌道；C 填 track
    let vivid: Color         // C 鮮明；B 填 ringStrong
    let button: Color        // C 按鈕色；B 填 ringStrong
    let text: Color          // C 文字色；B 填 ink
    let tint: Color          // C 淡底；B 填 ringTrack
    let tintBorder: Color    // C 淡描邊；B 填白
    let track: Color         // C 軌道；B 填 ringTrack
    let hero: Color          // C 小孩頁頂部色帶；B 填 bg
    let shadowTint: Color    // 帶色柔影的 RGB（透明度由呼叫端決定）

    // 卡片
    let cardBorder: Color
    let cardBorderWidth: CGFloat
    let cardShadowColor: Color     // 白卡的柔影色（已含透明度）
    let cardShadowRadius: CGFloat
    let cardShadowY: CGFloat
    let cardRadiusLg: CGFloat
    let cardRadius: CGFloat
    let bannerRadius: CGFloat
    let tileRadius: CGFloat
    let tabItemRadius: CGFloat
    let buttonRadius: CGFloat

    // 狀態色
    let doneFill: Color        // 已完成卡底
    let doneBorder: Color      // 已完成卡邊
    let doneBadgeFill: Color   // 已完成徽章底
    let doneCheck: Color       // 已完成徽章的勾
    let doneText: Color        // 「完成了！」字
    let reviewFill: Color      // 審核中卡底
    let reviewBorder: Color    // 審核中卡邊（C 為虛線色）
    let reviewText: Color      // 「審核中…」字
    let starFill: Color
    let starStroke: Color
    let starPillText: Color    // 星星數膠囊的數字
    let yellow: Color          // B 黃色（塗痕、橫幅）；C 螢光筆黃
    let orange: Color          // B 橘色格；C 用掉格底
    let dangerBadge: Color     // 未讀徽章底（白字）
    let dangerFill: Color      // 刪除按鈕底
    let dangerText: Color      // 刪除按鈕字
    let dangerBorder: Color    // 刪除按鈕邊（B 無邊，填 dangerFill）

    /// 依風格與主題色解析。純函數、不讀任何全域狀態。12 組在第一次存取時
    /// 算好快取，每次回傳同一組 Color（環境值比得出相等，不會整棵樹失效）。
    static func resolve(style: VisualStyle, palette: DoodlePalette) -> StyleTokens {
        cache[style]?[palette] ?? make(style: style, palette: palette)
    }

    private static let cache: [VisualStyle: [DoodlePalette: StyleTokens]] = {
        var cache: [VisualStyle: [DoodlePalette: StyleTokens]] = [:]
        for style in VisualStyle.allCases {
            var row: [DoodlePalette: StyleTokens] = [:]
            for palette in DoodlePalette.allCases {
                row[palette] = make(style: style, palette: palette)
            }
            cache[style] = row
        }
        return cache
    }()

    private static func make(style: VisualStyle, palette: DoodlePalette) -> StyleTokens {
        switch style {
        case .candy:     return candyTokens(palette)
        case .storybook: return storybookTokens(palette)
        case .classic, .doodle: return classicTokens(style, palette)
        }
    }

    // MARK: B 糖果貼紙

    private static func candyTokens(_ palette: DoodlePalette) -> StyleTokens {
        let (candy, strong, track, shadow): (String, String, String, String) = {
            switch palette {
            case .pink:   return ("FF9EC4", "E0337A", "FFE0EC", "FF64A0")
            case .blue:   return ("7FD8FF", "1E88D0", "D6F1FF", "1E96DC")
            case .green:  return ("9BE38F", "2E8B3E", "D6F5CF", "46AA3C")
            case .purple: return ("C9B6FF", "7A4FE0", "EDE6FF", "785ADC")
            }
        }()
        let ink = Color(hex: "1F2A44")
        return StyleTokens(
            style: .candy, palette: palette,
            bg: Color(hex: "EAF6FF"),
            surface: .white,
            warmGray: .white,
            ink: ink,
            inkSoft: Color(hex: "4A5578"),
            inkButtonFill: ink,
            inkButtonText: .white,
            inkButtonIcon: Color(hex: "FFE066"),
            divider: Color(hex: "D6E6F5"),
            candy: Color(hex: candy),
            ringStrong: Color(hex: strong),
            ringTrack: Color(hex: track),
            vivid: Color(hex: strong),
            button: Color(hex: strong),
            text: ink,
            tint: Color(hex: track),
            tintBorder: .white,
            track: Color(hex: track),
            hero: Color(hex: "EAF6FF"),
            shadowTint: Color(hex: shadow),
            cardBorder: .white,
            cardBorderWidth: 4,
            cardShadowColor: Color(red: 40 / 255, green: 120 / 255, blue: 200 / 255).opacity(0.14),
            cardShadowRadius: 9,
            cardShadowY: 8,
            cardRadiusLg: 28,
            cardRadius: 24,
            bannerRadius: 22,
            tileRadius: 18,
            tabItemRadius: 20,
            buttonRadius: 22,
            doneFill: Color(hex: "9BE38F"),
            doneBorder: .white,
            doneBadgeFill: .white,
            doneCheck: Color(hex: "1F7A3A"),
            doneText: ink,
            reviewFill: Color(hex: "7FD8FF"),
            reviewBorder: .white,
            reviewText: ink,
            starFill: Color(hex: "FFB800"),
            starStroke: ink,
            starPillText: ink,
            yellow: Color(hex: "FFE066"),
            orange: Color(hex: "FFC98A"),
            dangerBadge: Color(hex: "C4245B"),
            dangerFill: Color(hex: "FFE0EC"),
            dangerText: Color(hex: "A3173F"),
            dangerBorder: Color(hex: "FFE0EC")
        )
    }

    // MARK: C 清爽繪本

    private static func storybookTokens(_ palette: DoodlePalette) -> StyleTokens {
        let (vivid, button, text, tint, tintBorder, track, hero, shadow):
            (String, String, String, String, String, String, String, String) = {
            switch palette {
            case .pink:   return ("FF6B8B", "E8486F", "C92F55", "FFEDF1", "FFD0DA", "FFE1E8", "FFF3F5", "E8486F")
            case .blue:   return ("3D8BFF", "2F6FD6", "1F63CC", "E7F0FF", "CFE0FF", "DCE8FF", "F2F7FF", "2F6FD6")
            case .green:  return ("2EC4A0", "12917A", "0E7C66", "E2F7F1", "BDEBDD", "D3F2E8", "EFFAF6", "12917A")
            case .purple: return ("9B6BFF", "7A4FE0", "6B3FD6", "F1EAFF", "DCCCFF", "EDE6FF", "F7F3FF", "7A4FE0")
            }
        }()
        let ink = Color(hex: "2B2438")
        return StyleTokens(
            style: .storybook, palette: palette,
            bg: .white,
            surface: .white,
            warmGray: Color(hex: "F6F3EE"),
            ink: ink,
            inkSoft: Color(hex: "6B6275"),
            inkButtonFill: ink,
            inkButtonText: .white,
            inkButtonIcon: Color(hex: "FFC83D"),
            divider: Color(hex: "ECE6DC"),
            candy: Color(hex: tint),
            ringStrong: Color(hex: vivid),
            ringTrack: Color(hex: track),
            vivid: Color(hex: vivid),
            button: Color(hex: button),
            text: Color(hex: text),
            tint: Color(hex: tint),
            tintBorder: Color(hex: tintBorder),
            track: Color(hex: track),
            hero: Color(hex: hero),
            shadowTint: Color(hex: shadow),
            cardBorder: Color(hex: "ECE6DC"),
            cardBorderWidth: 1.5,
            cardShadowColor: Color(red: 43 / 255, green: 36 / 255, blue: 56 / 255).opacity(0.06),
            cardShadowRadius: 8,
            cardShadowY: 6,
            cardRadiusLg: 24,
            cardRadius: 22,
            bannerRadius: 20,
            tileRadius: 16,
            tabItemRadius: 18,
            buttonRadius: 18,
            doneFill: Color(hex: tint),
            doneBorder: Color(hex: tintBorder),
            doneBadgeFill: Color(hex: button),
            doneCheck: .white,
            doneText: Color(hex: text),
            reviewFill: .white,
            reviewBorder: Color(hex: "F2C766"),
            reviewText: Color(hex: "8A5A00"),
            starFill: Color(hex: "FFB930"),
            starStroke: Color(hex: "FFB930"),
            starPillText: Color(hex: "8A5A00"),
            yellow: Color(hex: "FFE08A"),
            orange: Color(hex: "FFF1E3"),
            dangerBadge: Color(hex: "C92F55"),
            dangerFill: Color(hex: "FFEDF1"),
            dangerText: Color(hex: "B0254A"),
            dangerBorder: Color(hex: "FFD0DA")
        )
    }

    // MARK: 經典簡約與手繪塗鴉（由 1.16 色票推出）

    private static func classicTokens(_ style: VisualStyle, _ palette: DoodlePalette) -> StyleTokens {
        let t = DoodleTheme.legacy(palette)
        return StyleTokens(
            style: style, palette: palette,
            bg: t.bgBase,
            surface: t.paper,
            warmGray: t.cream,
            ink: t.ink,
            inkSoft: t.inkSoft,
            inkButtonFill: t.ink,
            inkButtonText: t.yellow,
            inkButtonIcon: t.yellow,
            divider: t.ink.opacity(0.25),
            candy: t.primary,
            ringStrong: t.primary,
            ringTrack: t.creamDeep,
            vivid: t.primary,
            button: t.primary,
            text: t.ink,
            tint: t.cream,
            tintBorder: t.creamDeep,
            track: t.creamDeep,
            hero: t.bgBase,
            shadowTint: t.shadow,
            cardBorder: t.ink,
            cardBorderWidth: DoodleTokens.borderWidth,
            cardShadowColor: t.ink,
            cardShadowRadius: 0,
            cardShadowY: DoodleTokens.shadowOffset.height,
            cardRadiusLg: DoodleTokens.cardRadius,
            cardRadius: DoodleTokens.cardRadius,
            bannerRadius: DoodleTokens.cardRadius,
            tileRadius: DoodleTokens.chipRadius,
            tabItemRadius: DoodleTokens.chipRadius,
            buttonRadius: DoodleTokens.buttonRadius,
            doneFill: t.lime.opacity(0.35),
            doneBorder: t.ink,
            doneBadgeFill: t.green,
            doneCheck: t.ink,
            doneText: t.ink,
            reviewFill: t.paper,
            reviewBorder: t.ink,
            reviewText: t.ink,
            starFill: t.gold,
            starStroke: t.ink,
            starPillText: t.ink,
            yellow: t.yellow,
            orange: t.orange,
            dangerBadge: t.red,
            dangerFill: t.red,
            dangerText: t.ink,
            dangerBorder: t.ink
        )
    }
}

// MARK: - 不隨主題色變的固定色組（§1.1 categoryTint、§1.4 categoryIcon）

extension StyleTokens {
    /// 待完成任務卡的 46pt 類別圖示圓：底色與圖示色。
    /// B 只有底色（圖示一律 `ink`，對比 ≥ 11.6）；C 底色與線色成對。
    func categoryIcon(_ category: TaskCategory) -> (fill: Color, icon: Color) {
        switch style {
        case .candy:
            let hex: String = {
                switch category {
                case .academics: return "D6F1FF"
                case .chores:    return "FFF1B8"
                case .hygiene:   return "D6F5CF"
                case .exercise:  return "FFE0EC"
                case .character: return "EDE6FF"
                }
            }()
            return (Color(hex: hex), ink)
        case .storybook:
            let pair: (String, String) = {
                switch category {
                case .academics: return ("E7F0FF", "1F63CC")
                case .chores:    return ("FFF1E3", "B4471A")
                case .hygiene:   return ("E2F7F1", "0E7C66")
                case .exercise:  return ("FFEDF1", "C92F55")
                case .character: return ("F1EAFF", "6B3FD6")
                }
            }()
            return (Color(hex: pair.0), Color(hex: pair.1))
        case .classic, .doodle:
            return (Color.forCategory(category).opacity(0.5), ink)
        }
    }

    /// 獎勵卡依清單順序輪替的四個固定色（B 的卡片填色 `#FFE066/#FF9EC4/#7FD8FF/#C9B6FF`，
    /// C 的圖示框淡底 `#E7F0FF/#FFEDF1/#E2F7F1/#F1EAFF`）。不吃主題色，
    /// 讓兩欄格狀看起來像一盒糖果／一排繪本插圖（設計稿 B-rewards、C-rewards）。
    func rewardAccent(_ index: Int) -> Color {
        let hexes: [String]
        switch style {
        case .candy:     hexes = ["FFE066", "FF9EC4", "7FD8FF", "C9B6FF"]
        case .storybook: hexes = ["E7F0FF", "FFEDF1", "E2F7F1", "F1EAFF"]
        case .classic, .doodle: return candy
        }
        return Color(hex: hexes[Self.wrap(index, hexes.count)])
    }

    /// `rewardAccent` 上的圖示色。B 的糖果色一律配墨色（對比 ≥ 7.43）；
    /// C 的淡底配同色系的 `text` 階（對比 4.59–4.93）。
    func rewardAccentInk(_ index: Int) -> Color {
        switch style {
        case .candy, .classic, .doodle:
            return ink
        case .storybook:
            let hexes = ["1F63CC", "C92F55", "0E7C66", "6B3FD6"]
            return Color(hex: hexes[Self.wrap(index, hexes.count)])
        }
    }

    private static func wrap(_ index: Int, _ count: Int) -> Int {
        ((index % count) + count) % count
    }
}

// MARK: - 對比保底（第 2 批共用元件）

extension StyleTokens {
    /// 次要字色：`inkSoft` 放在這個底色上 ≥ 4.5:1 才用，不然改 `ink`。
    /// 呼叫端常把舊色票的彩色淡底（`theme.red`、`theme.blue`…）傳給膠囊，
    /// C 的 inkSoft 放在那些淡色上只剩 3.8–4.4:1（§1 一般文字門檻 4.5）。
    func softInk(on fill: Color) -> Color {
        inkSoft.contrastRatio(with: fill) >= 4.5 ? inkSoft : ink
    }

    /// 圖示色保底：呼叫端指定的圖示色放在底色上 < 3:1（§1 非文字圖形門檻）時，
    /// 退回 B 墨色／C 主題 `text` 色。1.17 把 `theme.primary` 改成淡色填色
    /// （`DoodleTheme.swift` candyTheme／storybookTheme），舊呼叫端拿它當圖示色
    /// 在白底上只剩 1.3–2.0:1。
    func legibleIcon(_ preferred: Color, on fill: Color) -> Color {
        if preferred.contrastRatio(with: fill) >= 3 { return preferred }
        return style == .storybook ? text : ink
    }

    /// 「通過／同意／保留」這類正向小按鈕（§3 DoodleActionLabel）：
    /// B `#9BE38F`＋墨字＋白邊；C `#E2F7F1`＋`#0E7C66`＋`#BDEBDD` 淡邊。不隨主題色變。
    var positiveFace: (fill: Color, text: Color, border: Color) {
        switch style {
        case .candy:     return (doneFill, ink, .white)
        case .storybook: return (Color(hex: "E2F7F1"), Color(hex: "0E7C66"), Color(hex: "BDEBDD"))
        case .classic, .doodle: return (doneFill, ink, ink)
        }
    }

    /// 「退回／拒絕／刪除」：B `#FFE0EC`＋`#A3173F`＋白邊；C `#FFEDF1`＋`#B0254A`＋`#FFD0DA`。
    var negativeFace: (fill: Color, text: Color, border: Color) {
        (dangerFill, dangerText, style == .candy ? .white : dangerBorder)
    }

    /// 「部分」等提醒色：B 橘 `#FFC98A`＋墨字＋白邊（§1.1 orange）；
    /// C 用掉格的 `#FFF1E3`＋`#A0421A`＋連續天數的 `#FFD9C4` 淡邊（§1.3 spend／streak）。
    var cautionFace: (fill: Color, text: Color, border: Color) {
        switch style {
        case .candy:     return (orange, ink, .white)
        case .storybook: return (Color(hex: "FFF1E3"), Color(hex: "A0421A"), Color(hex: "FFD9C4"))
        case .classic, .doodle: return (orange, ink, ink)
        }
    }
}

extension Color {
    /// WCAG 2.x 相對亮度（與規格 `scratchpad/cr2.py`、VisualStyleTests 同公式）。
    /// 半透明色先疊在白底上再算——B／C 的卡片與頁面底色都是白或近白。
    func relativeLuminance() -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a) else { return 1 }
        func channel(_ v: CGFloat) -> Double {
            let over = Double(min(max(v, 0), 1)) * Double(a) + (1 - Double(a))
            return over <= 0.04045 ? over / 12.92 : pow((over + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    func contrastRatio(with other: Color) -> Double {
        let l1 = relativeLuminance(), l2 = other.relativeLuminance()
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}

// MARK: - Environment keys

private struct VisualStyleKey: EnvironmentKey {
    // 沒經過 DoodleThemeHost 的 preview／測試畫面拿糖果貼紙（B 的元件預覽最常用）；
    // 正式畫面一律由 DoodleThemeHost 注入，沒選過時的實際預設是手繪塗鴉。
    static let defaultValue: VisualStyle = .candy
}

private struct StyleTokensKey: EnvironmentKey {
    static let defaultValue: StyleTokens = .resolve(style: .candy, palette: .pink)
}

extension EnvironmentValues {
    var visualStyle: VisualStyle {
        get { self[VisualStyleKey.self] }
        set { self[VisualStyleKey.self] = newValue }
    }
    var styleTokens: StyleTokens {
        get { self[StyleTokensKey.self] }
        set { self[StyleTokensKey.self] = newValue }
    }
}

// MARK: - 帶色柔影

extension Color {
    /// B 糖果貼紙「色取自填色」的柔影：把填色的飽和度拉高、亮度壓低，
    /// 近白（飽和度很低）或幾乎透明的填色回 nil，呼叫端改用白卡的藍色柔影。
    /// 例：粉 #FF9EC4 → 約 rgb(217,43,120)，與設計稿的 rgba(255,100,160) 同色系。
    ///
    /// 卡片與按鈕每次 render 都會問，結果依填色快取（填色只有十幾種）。
    /// 快取只在主執行緒讀寫，所以保留 @MainActor（呼叫端都是 view body）。
    @MainActor
    func candyShadowTint() -> Color? {
        if let hit = CandyShadowCache.values[self] { return hit.tint }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        let tint: Color?
        if UIColor(self).getHue(&h, saturation: &s, brightness: &b, alpha: &a), s > 0.12, a > 0.3 {
            tint = Color(hue: Double(h), saturation: Double(min(1, s * 1.6 + 0.2)), brightness: Double(b * 0.85))
        } else {
            tint = nil
        }
        if CandyShadowCache.values.count > 64 { CandyShadowCache.values.removeAll() }
        CandyShadowCache.values[self] = CandyShadowCache.Entry(tint: tint)
        return tint
    }
}

@MainActor
private enum CandyShadowCache {
    struct Entry { let tint: Color? }
    static var values: [Color: Entry] = [:]
}
