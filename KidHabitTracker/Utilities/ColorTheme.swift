import SwiftUI

// In 1.7 the public Color aliases are a compatibility layer over DoodleTheme.
// They snapshot ActiveDoodleTheme.current at read time. ThemeManager.choose()
// / chooseStyle() update that snapshot and DoodleThemeHost re-emits the env
// value. 1.17: the snapshot is `DoodleTheme.resolve(style:palette:)`, so these
// aliases already return the 糖果貼紙／清爽繪本 ink & surfaces (經典簡約 keeps
// the 1.16 values byte-for-byte). A style switch also re-emits `\.visualStyle`
// and `\.doodleTheme`, so the same invalidation caveat below applies.
//
// Reactivity caveat: ActiveDoodleTheme is a non-Observable enum, so reading
// these aliases from a view body does NOT register a SwiftUI dependency.
// Palette switches only re-render views that also read
// `@Environment(\.doodleTheme)` — every Doodle component does, and parent
// hosts emit `.environment(\.doodleTheme, ...)` via DoodleThemeHost, so the
// invalidation cascades down to legacy views through their containers.
//
// Most aliases (appSecondary/appSuccess/appDanger/starGold/category colors)
// map to byte-identical shared constants across all four palettes, so even
// stale reads return the right pixels. The aliases that DO differ per
// palette are `appPrimary` (tracks the palette's signature `primary` hue —
// the most visible one), `appBackground`, and the doodleInk/InkSoft/Cream/
// CreamDeep/Paper family — if you add a view that uses any of those without
// also declaring `@Environment(\.doodleTheme)`, it will not refresh on
// palette switch.

extension Color {
    // Primary palette
    // appPrimary must track the palette's saturated signature hue (`primary`),
    // NOT the shared pastel `purple` — that one is identical across all four
    // palettes, so mapping it here made appPrimary look washed out and ignore
    // the palette picker entirely.
    // 1.17：這些別名多半當字色／圖示色用（原生樣式的舊畫面），所以讀
    // `primaryText`／`greenText`… —— B／C 回深色版（對白 ≥ 4.5:1），
    // 經典簡約回 1.16 的色相本身（逐值不變）。
    static var appPrimary: Color    { ActiveDoodleTheme.current.primaryText }  // signature accent
    static var appSecondary: Color  { ActiveDoodleTheme.current.orangeText }   // accent 2 (kept orange: per-palette `secondary` collides with appDanger red in the pink palette)
    static var appSuccess: Color    { ActiveDoodleTheme.current.greenText }
    static var appDanger: Color     { ActiveDoodleTheme.current.redText }
    static var appBackground: Color { ActiveDoodleTheme.current.bgBase }

    /// 1.17：appDanger 當「卡片／色塊底、上面放墨色字」時用這個（B／C 是淡粉、
    /// 經典簡約＝1.16 的 appDanger，逐值不變）。
    static var appDangerFill: Color { ActiveDoodleTheme.current.red }

    // Category colors — re-mapped onto doodle hues. 多半當圖示圓的填色（上面放
    // 墨色圖示），所以維持淡色；當前景圖示色時用 `forCategoryText`。
    static var categoryAcademics: Color { ActiveDoodleTheme.current.blue }
    static var categoryChores: Color    { ActiveDoodleTheme.current.orange }
    static var categoryHygiene: Color   { ActiveDoodleTheme.current.green }
    static var categoryExercise: Color  { ActiveDoodleTheme.current.pink }
    static var categoryCharacter: Color { ActiveDoodleTheme.current.purple }

    // Stars（1.17：B／C 讀星星 token，經典簡約仍是 1.16 的 gold）
    static var starGold: Color { ActiveDoodleTheme.current.starIcon }

    // Doodle-specific aliases so views can reach ink/cream without grabbing
    // the environment. These are read-only snapshots of the active theme.
    static var doodleInk: Color       { ActiveDoodleTheme.current.ink }
    static var doodleInkSoft: Color   { ActiveDoodleTheme.current.inkSoft }
    static var doodleCream: Color     { ActiveDoodleTheme.current.cream }
    static var doodleCreamDeep: Color { ActiveDoodleTheme.current.creamDeep }
    static var doodlePaper: Color     { ActiveDoodleTheme.current.paper }

    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}

extension Color {
    /// 類別色當前景（圖示、字）用：B／C 回深色版，經典簡約＝`forCategory`。
    static func forCategoryText(_ category: TaskCategory) -> Color {
        let t = ActiveDoodleTheme.current
        switch category {
        case .academics: return t.blueText
        case .chores: return t.orangeText
        case .hygiene: return t.greenText
        case .exercise: return t.pinkText
        case .character: return t.purpleText
        }
    }

    static func forCategory(_ category: TaskCategory) -> Color {
        switch category {
        case .academics: return .categoryAcademics
        case .chores: return .categoryChores
        case .hygiene: return .categoryHygiene
        case .exercise: return .categoryExercise
        case .character: return .categoryCharacter
        }
    }
}
