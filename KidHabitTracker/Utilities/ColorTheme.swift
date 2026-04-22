import SwiftUI

// In 1.7 the public Color aliases are a compatibility layer over DoodleTheme.
// Existing view files that reference `Color.appPrimary` etc. automatically
// pick up the active palette (Pastel / Rainbow / Neon / Night) without code
// changes. The palette is read from ActiveDoodleTheme, which DoodleThemeHost
// keeps in sync with @AppStorage("doodlePalette").

extension Color {
    // Primary palette
    static var appPrimary: Color    { ActiveDoodleTheme.current.purple }   // accent 1
    static var appSecondary: Color  { ActiveDoodleTheme.current.orange }   // accent 2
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
