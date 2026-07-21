import SwiftUI

// In 1.7 the public Color aliases are a compatibility layer over DoodleTheme.
// They snapshot ActiveDoodleTheme.current at read time. ThemeManager.choose()
// updates that snapshot and DoodleThemeHost re-emits the env value.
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
    static var appPrimary: Color    { ActiveDoodleTheme.current.primary }  // signature accent
    static var appSecondary: Color  { ActiveDoodleTheme.current.orange }   // accent 2 (kept orange: per-palette `secondary` collides with appDanger red in the pink palette)
    static var appSuccess: Color    { ActiveDoodleTheme.current.green }
    static var appDanger: Color     { ActiveDoodleTheme.current.red }
    static var appBackground: Color { ActiveDoodleTheme.current.bgBase }

    // Category colors — re-mapped onto doodle hues
    static var categoryAcademics: Color { ActiveDoodleTheme.current.blue }
    static var categoryChores: Color    { ActiveDoodleTheme.current.orange }
    static var categoryHygiene: Color   { ActiveDoodleTheme.current.green }
    static var categoryExercise: Color  { ActiveDoodleTheme.current.pink }
    static var categoryCharacter: Color { ActiveDoodleTheme.current.purple }

    // Stars
    static var starGold: Color { ActiveDoodleTheme.current.gold }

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
