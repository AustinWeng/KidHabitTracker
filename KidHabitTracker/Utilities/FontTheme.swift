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

// MARK: - 1.17 糖果貼紙／清爽繪本字型（DESIGN_1.17_STYLES.md §2.5）
//
// 兩種新風格不再用 Gaegu／Caveat 手寫字。中文一律 SF Rounded（繁中落到
// PingFang TC，粗細接近設計稿的 900／700）——Zen Maru Gothic 缺 35 個繁中專用字，
// 不能當繁中主字型；日文介面維持 japaneseCounterpart 規則改用 Zen Maru Bold。
// 數字（`2 / 6`、`+23`、`42`）用 Fredoka Bold。

private func styleFont(weight: Font.Weight, size: CGFloat) -> Font {
    if isJapaneseUI, DoodleFontFamily.isRegistered(DoodleFontFamily.zenMaruBold.rawValue) {
        return .custom(DoodleFontFamily.zenMaruBold.rawValue, size: size)
    }
    return .system(size: size, weight: weight, design: .rounded)
}

extension Font {
    /// 頁面大標 h1（B 24–28／C 26，900）。
    static func styleDisplay(_ size: CGFloat = 26) -> Font {
        styleFont(weight: .heavy, size: size)
    }

    /// 區塊標題 h2（B 21／C 20，900）。
    static func styleHeadline(_ size: CGFloat = 20) -> Font {
        styleFont(weight: .heavy, size: size)
    }

    /// 卡片標題、獎勵名、橫幅標題（B 17–18／C 15–17，900）。
    static func styleTitle(_ size: CGFloat = 17) -> Font {
        styleFont(weight: .heavy, size: size)
    }

    /// 內文、副標（B 15／C 14，700）。
    static func styleBody(_ size: CGFloat = 15) -> Font {
        styleFont(weight: .bold, size: size)
    }

    /// 次要說明（B 13–14／C 12.5–13，700）。
    static func styleCaption(_ size: CGFloat = 13) -> Font {
        styleFont(weight: .bold, size: size)
    }

    /// 數字：Fredoka Bold（fallback SF Rounded bold）。只放數字與符號，
    /// Fredoka 沒有中日文字形。
    static func styleNumber(_ size: CGFloat = 20) -> Font {
        if DoodleFontFamily.isRegistered(DoodleFontFamily.fredoka.rawValue) {
            return .custom(DoodleFontFamily.fredoka.rawValue, size: size)
        }
        return .system(size: size, weight: .bold, design: .rounded)
    }
}
