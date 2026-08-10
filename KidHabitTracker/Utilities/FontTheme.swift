import SwiftUI

// Doodle typography.
//
// Ideal stack (per design handoff):
//   • Display / titles  → Fredoka (rounded sans)
//   • Handwrite         → Gaegu
//   • Scribble accent   → Caveat
//   • Chinese titles    → Zen Maru Gothic
//   • Chinese body      → Noto Sans TC
//
// If the corresponding .ttf files are present in the bundle (registered via
// Info.plist UIAppFonts), we use them. Otherwise we fall back to SF Pro
// Rounded, which still evokes the playful rounded look on-device.

enum DoodleFontFamily: String {
    case fredoka       = "Fredoka-Bold"
    case fredokaMedium = "Fredoka-Medium"
    case gaegu         = "Gaegu-Regular"
    case gaeguBold     = "Gaegu-Bold"
    case caveat        = "Caveat-Bold"
    case zenMaru       = "ZenMaruGothic-Medium"
    case zenMaruBold   = "ZenMaruGothic-Bold"
    case notoTC        = "NotoSansTC-Regular"

    static func isRegistered(_ name: String) -> Bool {
        #if canImport(UIKit)
        return UIFont(name: name, size: 12) != nil
        #else
        return false
        #endif
    }

    // ja UI: the Latin handwriting fonts have zero kana/kanji coverage, so
    // Japanese text would silently fall back to Hiragino. Swap to the bundled
    // Zen Maru Gothic to keep the rounded doodle feel. zh-Hant/en unchanged
    // (their CJK fallback behavior predates 1.10 and Zen Maru lacks 35
    // Traditional-Chinese-only glyphs, so it must not become the zh font).
    var japaneseCounterpart: DoodleFontFamily {
        switch self {
        case .fredoka, .gaeguBold, .caveat: return .zenMaruBold
        case .fredokaMedium, .gaegu: return .zenMaru
        case .zenMaru, .zenMaruBold, .notoTC: return self
        }
    }
}

// App UI language, resolved once per launch (matches iOS convention that a
// language change relaunches the app).
private let isJapaneseUI: Bool =
    Bundle.main.preferredLocalizations.first?.hasPrefix("ja") ?? false

private func doodleFont(
    primary: DoodleFontFamily,
    fallbackWeight: Font.Weight,
    size: CGFloat
) -> Font {
    let resolved = isJapaneseUI ? primary.japaneseCounterpart : primary
    if DoodleFontFamily.isRegistered(resolved.rawValue) {
        return .custom(resolved.rawValue, size: size)
    }
    return .system(size: size, weight: fallbackWeight, design: .rounded)
}

extension Font {
    // Display (big title): Fredoka Bold + Zen Maru Bold fallback
    static func doodleDisplay(_ size: CGFloat = 32) -> Font {
        doodleFont(primary: .fredoka, fallbackWeight: .heavy, size: size)
    }

    static func doodleTitle(_ size: CGFloat = 22) -> Font {
        doodleFont(primary: .fredoka, fallbackWeight: .bold, size: size)
    }

    static func doodleHeadline(_ size: CGFloat = 18) -> Font {
        doodleFont(primary: .fredokaMedium, fallbackWeight: .semibold, size: size)
    }

    // Handwrite — for playful but readable text
    static func doodleHandwrite(_ size: CGFloat = 18) -> Font {
        doodleFont(primary: .gaeguBold, fallbackWeight: .bold, size: size)
    }

    static func doodleBody(_ size: CGFloat = 16) -> Font {
        doodleFont(primary: .gaegu, fallbackWeight: .medium, size: size)
    }

    // Scribble — accent-only, deliberately loose
    static func doodleScribble(_ size: CGFloat = 22) -> Font {
        doodleFont(primary: .caveat, fallbackWeight: .heavy, size: size)
    }
}
