import SwiftUI

// MARK: - Doodle Theme Palette

enum DoodlePalette: String, CaseIterable, Identifiable {
    case pink, blue, green, purple
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pink:   return String(localized: "粉紅")
        case .blue:   return String(localized: "藍色")
        case .green:  return String(localized: "綠色")
        case .purple: return String(localized: "紫色")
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

struct DoodleTheme: Sendable {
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
    /// 1.17 B／C：上面的色相欄位在 B／C 一律是「填色用」的淡色（墨色字放上去
    /// ≥ 4.5:1）；拿來當字色或圖示色時改讀下面的 `primaryText`／`greenText`…
    /// （對白與對 `bgBase` ≥ 4.5:1）。經典簡約為 nil，存取子退回色相本身，
    /// 所以經典簡約和 1.16 逐值相同。
    var textAccents: TextAccents? = nil

    /// B／C「當字色／圖示色」的深色版（見 `textAccents`）。
    struct TextAccents: Sendable {
        let primary: Color
        let secondary: Color
        let red: Color
        let orange: Color
        let green: Color
        let blue: Color
        let purple: Color
        let pink: Color
        /// 星星圖示色（非文字，旁邊一定有數字）：B #FFB800、C #FFB930。
        let star: Color
    }

    // 字色／圖示色存取子：B／C 回深色版，經典簡約回 1.16 的色相本身。
    var primaryText: Color   { textAccents?.primary ?? primary }
    var secondaryText: Color { textAccents?.secondary ?? secondary }
    var redText: Color       { textAccents?.red ?? red }
    var orangeText: Color    { textAccents?.orange ?? orange }
    var greenText: Color     { textAccents?.green ?? green }
    var blueText: Color      { textAccents?.blue ?? blue }
    var purpleText: Color    { textAccents?.purple ?? purple }
    var pinkText: Color      { textAccents?.pink ?? pink }
    /// 星星圖示（前景）。`gold` 在 B／C 是淡黃填色，星星改讀這個。
    var starIcon: Color      { textAccents?.star ?? gold }

    /// 1.16 的手繪 A 色票。1.17 起它就是「經典簡約」的色票（經典簡約必須和
    /// 1.16 一模一樣），新程式請改用 `resolve(style:palette:)`。
    static func forPalette(_ palette: DoodlePalette) -> DoodleTheme {
        legacy(palette)
    }

    /// 1.16 手繪 A 色票（＝經典簡約）。
    static func legacy(_ palette: DoodlePalette) -> DoodleTheme {
        switch palette {
        case .pink:   return .pinkPalette
        case .blue:   return .bluePalette
        case .green:  return .greenPalette
        case .purple: return .purplePalette
        }
    }

    /// 1.17：依「風格 × 主題色」解析（DESIGN_1.17_STYLES.md §4.3）。讓 310 處
    /// `theme.ink`、24 處 `Color.doodleInk`、`appPrimary` 等舊呼叫端不改一行就換色。
    /// - candy：墨色 #1F2A44、紙＝白、底＝天空藍 #EAF6FF、primary＝糖果色
    /// - storybook：墨色 #2B2438、紙＝白、底＝白、primary＝淡描邊色（不是按鈕色：
    ///   舊畫面拿 primary 當填色、上面放墨色字，按鈕色只有 2.9–4.0:1）
    /// - classic／doodle：1.16 色票原封不動
    ///
    /// B／C 共 8 組在第一次存取時算好快取（static let 是 lazy 且執行緒安全），
    /// 每次回傳同一組 Color，環境值不會因為重算而讓整棵樹失效。
    static func resolve(style: VisualStyle, palette: DoodlePalette) -> DoodleTheme {
        switch style {
        case .classic, .doodle:
            return legacy(palette)
        case .candy, .storybook:
            return styledCache[style]?[palette] ?? makeStyled(style: style, palette: palette)
        }
    }

    private static let styledCache: [VisualStyle: [DoodlePalette: DoodleTheme]] = {
        var cache: [VisualStyle: [DoodlePalette: DoodleTheme]] = [:]
        for style in [VisualStyle.candy, .storybook] {
            var row: [DoodlePalette: DoodleTheme] = [:]
            for palette in DoodlePalette.allCases {
                row[palette] = makeStyled(style: style, palette: palette)
            }
            cache[style] = row
        }
        return cache
    }()

    private static func makeStyled(style: VisualStyle, palette: DoodlePalette) -> DoodleTheme {
        let t = StyleTokens.resolve(style: style, palette: palette)
        return style == .candy ? candyTheme(t) : storybookTheme(t)
    }

    /// B 糖果貼紙的舊欄位對應。色相組（red…gold）全部是填色用的糖果淡色，
    /// 墨色字放在上面全部 ≥ 7:1；當字色時讀 `textAccents` 的深色版。
    /// gold＝黃 #FFE066（1.16 的 gold 是淡金，舊家長畫面拿它當大面積淺填色，
    /// 例如返回圓鈕）；星星圖示改讀 `starIcon`（#FFB800）。
    private static func candyTheme(_ t: StyleTokens) -> DoodleTheme {
        let primaryText: String = {
            switch t.palette {
            case .pink:   return "C2185B"
            case .blue:   return "1565A8"
            case .green:  return "1F7A3A"
            case .purple: return "6B3FD6"
            }
        }()
        return DoodleTheme(
            cream: .white, creamDeep: t.ringTrack,
            ink: t.ink, inkSoft: t.inkSoft,
            paper: .white,
            bgBase: t.bg,
            bgA: t.candy, bgB: t.ringTrack, bgC: t.bg,
            primary: t.candy, secondary: t.yellow,
            red: Color(hex: "FFB3C7"), orange: t.orange, yellow: t.yellow,
            lime: t.doneFill, green: t.doneFill, blue: Color(hex: "7FD8FF"),
            purple: Color(hex: "C9B6FF"), pink: Color(hex: "FF9EC4"), gold: t.yellow,
            shadow: t.ink,
            textAccents: TextAccents(
                primary: Color(hex: primaryText),
                secondary: Color(hex: "8A5A00"),
                red: t.dangerText,
                orange: Color(hex: "A0421A"),
                green: Color(hex: "1F7A3A"),
                blue: Color(hex: "1565A8"),
                purple: Color(hex: "6B3FD6"),
                pink: Color(hex: "C2185B"),
                star: t.starFill
            )
        )
    }

    /// C 清爽繪本的舊欄位對應。色相組取各主題的淡描邊色（比 tint 深一階，
    /// 舊呼叫端常再乘 0.5 透明度當圖示圓底）；primary＝`tintBorder`、
    /// secondary＝`track`、gold＝螢光筆黃 #FFE08A，全部是墨色字 ≥ 10:1 的淡色。
    /// 當字色時讀 `textAccents`（主題 `text` 色與規格 §1.3 的語意字色）。
    private static func storybookTheme(_ t: StyleTokens) -> DoodleTheme {
        DoodleTheme(
            cream: .white, creamDeep: t.warmGray,
            ink: t.ink, inkSoft: t.inkSoft,
            paper: .white,
            bgBase: t.bg,
            bgA: t.hero, bgB: t.tint, bgC: t.warmGray,
            primary: t.tintBorder, secondary: t.track,
            red: Color(hex: "FFC2CE"), orange: Color(hex: "FFD9B8"), yellow: Color(hex: "FFE08A"),
            lime: Color(hex: "BDEBDD"), green: Color(hex: "BDEBDD"), blue: Color(hex: "CFE0FF"),
            purple: Color(hex: "DCCCFF"), pink: Color(hex: "FFD0DA"), gold: t.yellow,
            shadow: t.ink,
            textAccents: TextAccents(
                primary: t.text,
                secondary: t.text,
                red: t.dangerText,
                orange: Color(hex: "A0421A"),
                green: Color(hex: "0E7C66"),
                blue: Color(hex: "1F63CC"),
                purple: Color(hex: "6B3FD6"),
                pink: Color(hex: "C92F55"),
                star: t.starFill
            )
        )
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
    // 沒經過 DoodleThemeHost 的畫面（preview）拿糖果貼紙，和 \.visualStyle 預設一致。
    static let defaultValue: DoodleTheme = .resolve(style: .candy, palette: .pink)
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

// MARK: - Per-person palette & style manager

/// Central palette + visual-style state (1.17). Both persist **per person**
/// (`doodlePalette.<ownerID>` / `visualStyle.<ownerID>`) so each kid and each
/// parent sees their own look, and fall back to the global "default" owner
/// when nobody is signed in (onboarding, profile picker, PIN gate).
@MainActor
@Observable
final class ThemeManager {
    static let shared = ThemeManager()

    private(set) var palette: DoodlePalette = .pink
    /// 初始值只是佔位（init 立刻 load "default" 蓋掉），和沒選過時的預設一致。
    private(set) var style: VisualStyle = .doodle
    /// 目前「風格 × 主題色」解析好的舊色票與新 token，在 load／choose／chooseStyle
    /// 時算一次，DoodleThemeHost 直接注入（不在每次 body 重算）。
    private(set) var theme: DoodleTheme = .resolve(style: .doodle, palette: .pink)
    private(set) var tokens: StyleTokens = .resolve(style: .doodle, palette: .pink)
    private(set) var currentOwnerID: String = "default"
    private(set) var currentRole: UserRole?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let launchArguments: [String]
    /// false＝不寫 `ActiveDoodleTheme` 全域快照（單元測試用，避免測試實例
    /// 改到 `Color.doodleInk` 等別名）。
    @ObservationIgnored private let publishesSnapshot: Bool

    /// App 用 `shared`；單元測試注入獨立的 UserDefaults suite 與空的啟動參數。
    init(
        defaults: UserDefaults = .standard,
        launchArguments: [String] = ProcessInfo.processInfo.arguments,
        publishesSnapshot: Bool = true
    ) {
        self.defaults = defaults
        self.launchArguments = launchArguments
        self.publishesSnapshot = publishesSnapshot
        load(ownerID: "default", role: nil)
    }

    /// Call when the active profile changes (child switch, parent mode,
    /// logout). `role` decides how a never-picked style resolves (everyone →
    /// 手繪塗鴉; parents additionally honour the 1.16 `parentUIStyle` key).
    func bind(ownerID: String?, role: UserRole?) {
        let id = ownerID ?? "default"
        let effectiveRole = ownerID == nil ? nil : role
        guard id != currentOwnerID || effectiveRole != currentRole else { return }
        currentOwnerID = id
        currentRole = effectiveRole
        load(ownerID: id, role: effectiveRole)
    }

    /// Persist a palette for the current owner.
    func choose(_ new: DoodlePalette) {
        palette = new
        defaults.set(new.rawValue, forKey: Self.storageKey(for: currentOwnerID))
        publish()
    }

    /// 1.17：寫入目前這個人的畫面風格（小孩選經典簡約會被夾回手繪塗鴉）。
    func chooseStyle(_ new: VisualStyle) {
        let clamped = new.clamped(for: currentRole)
        style = clamped
        defaults.set(clamped.rawValue, forKey: VisualStyle.storageKey(forOwnerID: currentOwnerID))
        publish()
    }

    private func load(ownerID: String, role: UserRole?) {
        palette = Self.storedPalette(forOwnerID: ownerID, defaults: defaults)
        style = migrateAndLoadStyle(ownerID: ownerID, role: role)
        #if DEBUG
        // Screenshot smoke-test hooks (pin regardless of owner, so simulator
        // captures can verify every style × palette without tapping through
        // Settings):
        //   -screenshotPalette=pink|blue|green|purple
        //   -screenshotVisualStyle=doodle|candy|storybook|classic（classic 只套用在家長，
        //     小孩與選人畫面會夾回 doodle）
        //   -screenshotParentStyle=classic|doodle（1.8 舊掛鉤，只影響家長：
        //     classic → 經典簡約、doodle → 手繪塗鴉；有 -screenshotVisualStyle 時以它為準）
        if let forced = Self.launchValue("-screenshotPalette=", in: launchArguments)
            .flatMap(DoodlePalette.init(rawValue:)) {
            palette = forced
        }
        if let forced = Self.launchValue("-screenshotVisualStyle=", in: launchArguments)
            .flatMap(VisualStyle.init(rawValue:)) {
            style = forced.clamped(for: role)
        } else if role == .parent,
                  let legacy = Self.launchValue("-screenshotParentStyle=", in: launchArguments)
                    .flatMap(ParentUIStyle.init(rawValue:)) {
            style = legacy == .classic ? .classic : .doodle
        }
        #endif
        publish()
    }

    /// 讀出這個人的風格；家長第一次讀到（沒有 `visualStyle.<id>`）時依 1.16 的
    /// 全域 `parentUIStyle` 遷移並寫回，之後改舊 key 不再影響。舊 key 保留不刪，
    /// 方便回滾 1.16。小孩與 "default" 不寫入（預設值隨時可推回）。
    private func migrateAndLoadStyle(ownerID: String, role: UserRole?) -> VisualStyle {
        let key = VisualStyle.storageKey(forOwnerID: ownerID)
        let storedRaw = defaults.string(forKey: key)
        let resolved = VisualStyle.resolveStored(
            storedRaw: storedRaw,
            role: role,
            legacyParentStyleRaw: defaults.string(forKey: ParentUIStyle.storageKey)
        )
        if storedRaw == nil && role == .parent {
            defaults.set(resolved.rawValue, forKey: key)
        }
        return resolved
    }

    private func publish() {
        theme = DoodleTheme.resolve(style: style, palette: palette)
        tokens = StyleTokens.resolve(style: style, palette: palette)
        guard publishesSnapshot else { return }
        ActiveDoodleTheme.set(style: style, palette: palette)
    }

    private static func launchValue(_ prefix: String, in arguments: [String]) -> String? {
        arguments.first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) }
    }

    private static func storageKey(for ownerID: String) -> String {
        "doodlePalette.\(ownerID)"
    }

    /// The palette a given profile has picked (without re-binding the
    /// manager). Used by parent-side sheets that must render in the
    /// RECORDED child's colors (1.9 agreement sheet) while the parent's
    /// own palette stays active elsewhere.
    static func storedPalette(
        forOwnerID ownerID: String,
        defaults: UserDefaults = .standard
    ) -> DoodlePalette {
        let raw = defaults.string(forKey: storageKey(for: ownerID))
            ?? DoodlePalette.pink.rawValue
        return DoodlePalette(rawValue: raw) ?? .pink
    }

    /// 1.17：某個人選的畫面風格（不重新 bind）。給選人畫面畫各小孩卡、家長總覽
    /// 畫小孩進度卡時用。唯讀：家長還沒遷移時回傳遷移「會得到」的值，不寫入。
    static func storedStyle(
        forOwnerID ownerID: String,
        role: UserRole?,
        defaults: UserDefaults = .standard
    ) -> VisualStyle {
        VisualStyle.resolveStored(
            storedRaw: defaults.string(forKey: VisualStyle.storageKey(forOwnerID: ownerID)),
            role: role,
            legacyParentStyleRaw: defaults.string(forKey: ParentUIStyle.storageKey)
        )
    }
}

// MARK: - Active-theme snapshot (for Color alias lookup outside Views)

/// Read by `Color.appPrimary` etc. — updated whenever ThemeManager changes.
///
/// 四個值包成一個快照、用單一變數存，讀的一方不會拿到「風格已換、色票還沒換」
/// 的中間狀態；寫入限定主執行緒（只有 ThemeManager.publish 會寫）。
enum ActiveDoodleTheme {
    struct Snapshot: Sendable {
        let style: VisualStyle
        let palette: DoodlePalette
        let theme: DoodleTheme
        let tokens: StyleTokens

        init(style: VisualStyle, palette: DoodlePalette) {
            self.style = style
            self.palette = palette
            self.theme = .resolve(style: style, palette: palette)
            self.tokens = .resolve(style: style, palette: palette)
        }
    }

    nonisolated(unsafe) private static var snapshot = Snapshot(style: .candy, palette: .pink)

    static var current: DoodleTheme { snapshot.theme }
    static var palette: DoodlePalette { snapshot.palette }
    static var style: VisualStyle { snapshot.style }
    static var tokens: StyleTokens { snapshot.tokens }

    @MainActor
    static func set(style s: VisualStyle, palette p: DoodlePalette) {
        snapshot = Snapshot(style: s, palette: p)
    }
}

// MARK: - Root host view

/// Wraps an app's content with the per-person palette and visual style.
/// Watches `AppState.currentProfile` and re-binds `ThemeManager` on profile
/// changes so the picked look follows the person.
struct DoodleThemeHost<Content: View>: View {
    @Environment(AppState.self) private var appState
    @Bindable private var manager = ThemeManager.shared
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if DEBUG
        // 1.17 第 2 批驗收：-screenshotGallery=1|2|3 整個 App 換成元件型錄
        // （DoodleComponentGallery.swift，只在 DEBUG 存在）。
        if let gallery = DoodleComponentGallery.requested {
            gallery
        } else {
            hosted
        }
        #else
        hosted
        #endif
    }

    private var hosted: some View {
        content()
            .environment(\.visualStyle, manager.style)
            .environment(\.doodleTheme, manager.theme)
            .environment(\.styleTokens, manager.tokens)
            .environment(\.doodlePalette, manager.palette)
            // 換人時 AppState.switchToChild／switchToParent／logout 已經同步
            // bind（同一個 transaction，第一幀就是對的風格）；這裡留著當備援，
            // 給冷啟動與遠端重建 currentProfile 的路徑用。bind 對同一人是 no-op。
            .task(id: appState.currentProfile?.id) {
                manager.bind(
                    ownerID: appState.currentProfile?.id.uuidString,
                    role: appState.currentProfile?.role
                )
            }
    }
}

