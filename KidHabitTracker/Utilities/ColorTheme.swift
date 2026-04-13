import SwiftUI

extension Color {
    // Primary palette
    static let appPrimary = Color(hex: "A78BFA")       // Soft purple
    static let appSecondary = Color(hex: "FB923C")     // Warm orange
    static let appSuccess = Color(hex: "34D399")       // Green
    static let appBackground = Color(hex: "FFF7ED")    // Soft cream
    static let appDanger = Color(hex: "F87171")        // Soft red

    // Category colors
    static let categoryAcademics = Color(hex: "60A5FA")  // Blue
    static let categoryChores = Color(hex: "FB923C")     // Orange
    static let categoryHygiene = Color(hex: "34D399")    // Green
    static let categoryExercise = Color(hex: "F472B6")   // Pink
    static let categoryCharacter = Color(hex: "A78BFA")  // Purple

    // Stars
    static let starGold = Color(hex: "FBBF24")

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
