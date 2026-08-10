import SwiftUI

// MARK: - Doodle Theme Palette

enum DoodlePalette: String, CaseIterable, Identifiable {
    case pink, blue, green, purple
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pink:   return String(localized: "粉紅")
        case .blue:   return String(localized: "粉藍")
        case .green:  return String(localized: "粉綠")
        case .purple: return String(localized: "粉紫")
        }
    }

    var emoji: String {
        switch self {
        case .pink:   return "🌸"
        case .blue:   return "💙"
        case .green:  return "🌿"
        case .purple: return "💜"
        }
    }
}

// MARK: - Tokens

enum DoodleTokens {
    static let cardRadius: CGFloat = 22
    static let buttonRadius: CGFloat = 18
    static let chipRadius: CGFloat = 14
    static let borderWidth: CGFloat = 3
    static let shadowOffset = CGSize(width: 3, height: 5)
    static let shadowOffsetLg = CGSize(width: 5, height: 7)
    static let tiltAngle: Double = 2.5
    static let strongTilt: Double = 4.0
}

// MARK: - Doodle Theme (values for the active palette)

struct DoodleTheme {
    // Neutrals
    let cream: Color
    let creamDeep: Color
    let ink: Color
    let inkSoft: Color
    let paper: Color
    let bgBase: Color
    let bgA: Color
    let bgB: Color
    let bgC: Color
    // Dominant theme accent (signature hue, drives buttons/progress/headers)
    let primary: Color
    let secondary: Color
    // Full hue set (category colors, always available)
    let red: Color
    let orange: Color
    let yellow: Color
    let lime: Color
    let green: Color
    let blue: Color
    let purple: Color
    let pink: Color
    let gold: Color
    // Derived
    let shadow: Color

    static func forPalette(_ palette: DoodlePalette) -> DoodleTheme {
        switch palette {
        case .pink:   return .pinkPalette
        case .blue:   return .bluePalette
        case .green:  return .greenPalette
        case .purple: return .purplePalette
        }
    }

    // Shared accent pool (same hues available in every theme so category
    // colors stay consistent across themes)
    private static let sharedRed    = Color(hex: "F8A5A5")
    private static let sharedOrange = Color(hex: "F5C89C")
    private static let sharedYellow = Color(hex: "F7E6A0")
    private static let sharedLime   = Color(hex: "C8E6B0")
    private static let sharedGreen  = Color(hex: "A8D8D0")
    private static let sharedBlue   = Color(hex: "B8D4F0")
    private static let sharedPurple = Color(hex: "D4BFED")
    private static let sharedPink   = Color(hex: "F5C4DC")
    private static let sharedGold   = Color(hex: "E8D090")

    static let pinkPalette = DoodleTheme(
        cream: Color(hex: "FFF0F5"), creamDeep: Color(hex: "FFD9E4"),
        ink: Color(hex: "4A2F5C"), inkSoft: Color(hex: "7B5F8C"),
        paper: Color(hex: "FFFBF8"),
        bgBase: Color(hex: "FFF0F5"),
        bgA: Color(hex: "FFD1DC"), bgB: Color(hex: "FFE8D6"), bgC: Color(hex: "F5D6F0"),
        primary: Color(hex: "FF8FD2"), secondary: Color(hex: "F8A5A5"),
        red: sharedRed, orange: sharedOrange, yellow: sharedYellow,
        lime: sharedLime, green: sharedGreen, blue: sharedBlue,
        purple: sharedPurple, pink: sharedPink, gold: sharedGold,
        shadow: Color(hex: "4A2F5C")
    )

    static let bluePalette = DoodleTheme(
        cream: Color(hex: "F0F8FF"), creamDeep: Color(hex: "D6ECFF"),
        ink: Color(hex: "2A3F5C"), inkSoft: Color(hex: "5F7B9C"),
        paper: Color(hex: "F8FBFF"),
        bgBase: Color(hex: "F0F8FF"),
        bgA: Color(hex: "C5EDFF"), bgB: Color(hex: "D6E4FF"), bgC: Color(hex: "C8F0E0"),
        primary: Color(hex: "5AA3FF"), secondary: Color(hex: "00D4C4"),
        red: sharedRed, orange: sharedOrange, yellow: sharedYellow,
        lime: sharedLime, green: sharedGreen, blue: sharedBlue,
        purple: sharedPurple, pink: sharedPink, gold: sharedGold,
        shadow: Color(hex: "2A3F5C")
    )

    static let greenPalette = DoodleTheme(
        cream: Color(hex: "F0FAF0"), creamDeep: Color(hex: "D6F0D6"),
        ink: Color(hex: "2A4A3C"), inkSoft: Color(hex: "5F7B6C"),
        paper: Color(hex: "F8FDF8"),
        bgBase: Color(hex: "F0FAF0"),
        bgA: Color(hex: "C8EFCE"), bgB: Color(hex: "E8F5D4"), bgC: Color(hex: "D4F0E8"),
        primary: Color(hex: "66D4A8"), secondary: Color(hex: "A8E66C"),
        red: sharedRed, orange: sharedOrange, yellow: sharedYellow,
        lime: sharedLime, green: sharedGreen, blue: sharedBlue,
        purple: sharedPurple, pink: sharedPink, gold: sharedGold,
        shadow: Color(hex: "2A4A3C")
    )

    static let purplePalette = DoodleTheme(
        cream: Color(hex: "F8F0FF"), creamDeep: Color(hex: "E8D6F5"),
        ink: Color(hex: "2A2040"), inkSoft: Color(hex: "5F4F7B"),
        paper: Color(hex: "FBF8FF"),
        bgBase: Color(hex: "F8F0FF"),
        bgA: Color(hex: "E5D1F5"), bgB: Color(hex: "F5D6F0"), bgC: Color(hex: "D6DCFF"),
        primary: Color(hex: "B794F4"), secondary: Color(hex: "D4BFED"),
        red: sharedRed, orange: sharedOrange, yellow: sharedYellow,
        lime: sharedLime, green: sharedGreen, blue: sharedBlue,
        purple: sharedPurple, pink: sharedPink, gold: sharedGold,
        shadow: Color(hex: "2A2040")
    )
}

// MARK: - Environment Key

private struct DoodleThemeKey: EnvironmentKey {
    static let defaultValue: DoodleTheme = .pinkPalette
}

private struct DoodlePaletteKey: EnvironmentKey {
    static let defaultValue: DoodlePalette = .pink
}

extension EnvironmentValues {
    var doodleTheme: DoodleTheme {
        get { self[DoodleThemeKey.self] }
        set { self[DoodleThemeKey.self] = newValue }
    }
    var doodlePalette: DoodlePalette {
        get { self[DoodlePaletteKey.self] }
        set { self[DoodlePaletteKey.self] = newValue }
    }
}

// MARK: - Per-child palette manager

/// Central palette state. Persists **per-child** so each kid sees their own
/// scheme, and falls back to a global "default" key when no child is active
/// (onboarding, parent mode, profile picker).
@MainActor
@Observable
final class ThemeManager {
    static let shared = ThemeManager()

    private(set) var palette: DoodlePalette = .pink
    private(set) var currentOwnerID: String = "default"

    private init() {
        load(ownerID: "default")
    }

    /// Call when the active profile changes (child switch, logout).
    func bind(ownerID: String?) {
        let id = ownerID ?? "default"
        guard id != currentOwnerID else { return }
        currentOwnerID = id
        load(ownerID: id)
    }

    /// Persist a palette for the current owner.
    func choose(_ new: DoodlePalette) {
        palette = new
        UserDefaults.standard.set(new.rawValue, forKey: Self.storageKey(for: currentOwnerID))
        ActiveDoodleTheme.set(new)
    }

    private func load(ownerID: String) {
        #if DEBUG
        // Screenshot smoke-test hook: "-screenshotPalette=blue" pins the
        // palette regardless of owner, so simulator captures can verify
        // palette-linked colors without tapping through Settings.
        if let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-screenshotPalette=") }),
           let forced = DoodlePalette(rawValue: String(arg.dropFirst("-screenshotPalette=".count))) {
            palette = forced
            ActiveDoodleTheme.set(forced)
            return
        }
        #endif
        let key = Self.storageKey(for: ownerID)
        let raw = UserDefaults.standard.string(forKey: key) ?? DoodlePalette.pink.rawValue
        palette = DoodlePalette(rawValue: raw) ?? .pink
        ActiveDoodleTheme.set(palette)
    }

    private static func storageKey(for ownerID: String) -> String {
        "doodlePalette.\(ownerID)"
    }

    /// The palette a given profile has picked (without re-binding the
    /// manager). Used by parent-side sheets that must render in the
    /// RECORDED child's colors (1.9 agreement sheet) while the parent's
    /// own palette stays active elsewhere.
    static func storedPalette(forOwnerID ownerID: String) -> DoodlePalette {
        let raw = UserDefaults.standard.string(forKey: storageKey(for: ownerID))
            ?? DoodlePalette.pink.rawValue
        return DoodlePalette(rawValue: raw) ?? .pink
    }
}

// MARK: - Active-theme snapshot (for Color alias lookup outside Views)

/// Read by `Color.appPrimary` etc. — updated whenever ThemeManager changes.
enum ActiveDoodleTheme {
    nonisolated(unsafe) static private(set) var current: DoodleTheme = .pinkPalette
    nonisolated(unsafe) static private(set) var palette: DoodlePalette = .pink
    static func set(_ p: DoodlePalette) {
        palette = p
        current = .forPalette(p)
    }
}

// MARK: - Root host view

/// Wraps an app's content with the per-child palette. Watches
/// `AppState.currentProfile` and re-binds `ThemeManager` on profile changes
/// so the picked palette follows the kid.
struct DoodleThemeHost<Content: View>: View {
    @Environment(AppState.self) private var appState
    @Bindable private var manager = ThemeManager.shared
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .environment(\.doodleTheme, DoodleTheme.forPalette(manager.palette))
            .environment(\.doodlePalette, manager.palette)
            .task(id: appState.currentProfile?.id) {
                manager.bind(ownerID: appState.currentProfile?.id.uuidString)
            }
    }
}
