import XCTest
import SwiftUI
import UIKit
@testable import KidHabitTracker

/// 1.17 畫面風格（DESIGN_1.17_STYLES.md §4、§5.1 第 0 批）：
///
/// 1. 預設值：小孩＝糖果貼紙、家長＝清爽繪本、選人畫面（"default"）＝糖果貼紙。
/// 2. 1.16 升級遷移：家長看全域 `parentUIStyle`（classic → 經典簡約；doodle／不存在
///    → 清爽繪本），第一次讀到就寫回 `visualStyle.<id>`，舊 key 保留；小孩一律糖果貼紙。
/// 3. 每人獨立：小孩 A、小孩 B、家長各選各的，互不影響，重開（新 manager）後保持。
/// 4. 經典簡約只給家長（小孩選到會被夾回糖果貼紙）。
/// 5. DEBUG 截圖掛鉤 -screenshotVisualStyle= 與舊的 -screenshotParentStyle=。
/// 6. 色票：每種風格 × 主題色的 token 都解析得出顏色，關鍵文字對比 ≥ 4.5:1；
///    經典簡約的 DoodleTheme 與 1.16 色票逐值相同。
///
/// UserDefaults 用獨立 suite；manager 不發布全域快照（publishesSnapshot: false）。
@MainActor
final class VisualStyleTests: XCTestCase {

    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName: String!

    private let childA = UUID().uuidString
    private let childB = UUID().uuidString
    private let parent = UUID().uuidString

    override func setUpWithError() throws {
        suiteName = "VisualStyleTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeManager(arguments: [String] = []) -> ThemeManager {
        ThemeManager(defaults: defaults, launchArguments: arguments, publishesSnapshot: false)
    }

    private func styleKey(_ id: String) -> String { VisualStyle.storageKey(forOwnerID: id) }

    // MARK: - 1. 預設值

    func testDefaultOwnerIsCandy() {
        let m = makeManager()
        XCTAssertEqual(m.currentOwnerID, "default")
        XCTAssertEqual(m.style, .candy, "選人畫面／新手引導預設糖果貼紙")
    }

    func testChildDefaultsToCandyWithoutWriting() {
        let m = makeManager()
        m.bind(ownerID: childA, role: .child)
        XCTAssertEqual(m.style, .candy)
        XCTAssertNil(defaults.string(forKey: styleKey(childA)), "小孩的預設不必寫入")
    }

    func testParentDefaultsToStorybookOnFreshInstall() {
        let m = makeManager()
        m.bind(ownerID: parent, role: .parent)
        XCTAssertEqual(m.style, .storybook)
        XCTAssertEqual(defaults.string(forKey: styleKey(parent)), VisualStyle.storybook.rawValue)
    }

    func testLogoutFallsBackToDefaultOwner() {
        let m = makeManager()
        m.bind(ownerID: parent, role: .parent)
        m.bind(ownerID: nil, role: .parent)
        XCTAssertEqual(m.currentOwnerID, "default")
        XCTAssertNil(m.currentRole, "沒有登入者時不帶角色")
        XCTAssertEqual(m.style, .candy)
    }

    // MARK: - 2. 1.16 升級遷移

    func testLegacyClassicParentMigratesToClassic() {
        defaults.set(ParentUIStyle.classic.rawValue, forKey: ParentUIStyle.storageKey)
        let m = makeManager()
        m.bind(ownerID: parent, role: .parent)
        XCTAssertEqual(m.style, .classic)
        XCTAssertEqual(defaults.string(forKey: styleKey(parent)), VisualStyle.classic.rawValue, "遷移結果寫回")
        XCTAssertEqual(defaults.string(forKey: ParentUIStyle.storageKey), ParentUIStyle.classic.rawValue,
                       "舊 key 保留不刪（方便回滾 1.16）")
    }

    func testLegacyDoodleParentMigratesToStorybook() {
        defaults.set(ParentUIStyle.doodle.rawValue, forKey: ParentUIStyle.storageKey)
        let m = makeManager()
        m.bind(ownerID: parent, role: .parent)
        XCTAssertEqual(m.style, .storybook)
    }

    func testMigrationRunsOnceThenIgnoresLegacyKey() {
        defaults.set(ParentUIStyle.classic.rawValue, forKey: ParentUIStyle.storageKey)
        makeManager().bind(ownerID: parent, role: .parent)
        // 遷移後舊 key 再變也不影響（例如回滾 1.16 又升回來）。
        defaults.set(ParentUIStyle.doodle.rawValue, forKey: ParentUIStyle.storageKey)
        let relaunched = makeManager()
        relaunched.bind(ownerID: parent, role: .parent)
        XCTAssertEqual(relaunched.style, .classic)
    }

    func testChildrenIgnoreLegacyParentStyleAndKeepPalette() {
        defaults.set(ParentUIStyle.classic.rawValue, forKey: ParentUIStyle.storageKey)
        defaults.set(DoodlePalette.green.rawValue, forKey: "doodlePalette.\(childA)")
        let m = makeManager()
        m.bind(ownerID: childA, role: .child)
        XCTAssertEqual(m.style, .candy, "小孩全部從糖果貼紙開始")
        XCTAssertEqual(m.palette, .green, "主題色不變")
    }

    func testResolveStoredTable() {
        typealias R = VisualStyle
        XCTAssertEqual(R.resolveStored(storedRaw: nil, role: .parent, legacyParentStyleRaw: nil), .storybook)
        XCTAssertEqual(R.resolveStored(storedRaw: nil, role: .parent, legacyParentStyleRaw: "doodle"), .storybook)
        XCTAssertEqual(R.resolveStored(storedRaw: nil, role: .parent, legacyParentStyleRaw: "classic"), .classic)
        XCTAssertEqual(R.resolveStored(storedRaw: nil, role: .parent, legacyParentStyleRaw: "garbage"), .storybook)
        XCTAssertEqual(R.resolveStored(storedRaw: nil, role: .child, legacyParentStyleRaw: "classic"), .candy)
        XCTAssertEqual(R.resolveStored(storedRaw: nil, role: nil, legacyParentStyleRaw: "classic"), .candy)
        XCTAssertEqual(R.resolveStored(storedRaw: "candy", role: .parent, legacyParentStyleRaw: "classic"), .candy,
                       "存過的值優先於遷移")
        XCTAssertEqual(R.resolveStored(storedRaw: "classic", role: .child, legacyParentStyleRaw: nil), .candy,
                       "小孩不能是經典簡約")
        XCTAssertEqual(R.resolveStored(storedRaw: "bogus", role: .child, legacyParentStyleRaw: nil), .candy)
        XCTAssertEqual(R.resolveStored(storedRaw: "bogus", role: .parent, legacyParentStyleRaw: "classic"), .classic)
    }

    func testStoredStyleIsReadOnly() {
        defaults.set(ParentUIStyle.classic.rawValue, forKey: ParentUIStyle.storageKey)
        XCTAssertEqual(ThemeManager.storedStyle(forOwnerID: parent, role: .parent, defaults: defaults), .classic)
        XCTAssertNil(defaults.string(forKey: styleKey(parent)), "storedStyle 不寫入")
        XCTAssertEqual(ThemeManager.storedStyle(forOwnerID: childA, role: .child, defaults: defaults), .candy)
    }

    // MARK: - 3. 每人獨立

    func testEachPersonKeepsTheirOwnStyle() {
        let m = makeManager()
        m.bind(ownerID: childA, role: .child)
        m.chooseStyle(.storybook)
        m.choose(.blue)

        m.bind(ownerID: childB, role: .child)
        XCTAssertEqual(m.style, .candy, "小孩 A 切成清爽繪本不影響小孩 B")
        XCTAssertEqual(m.palette, .pink)

        m.bind(ownerID: parent, role: .parent)
        m.chooseStyle(.classic)

        m.bind(ownerID: childA, role: .child)
        XCTAssertEqual(m.style, .storybook)
        XCTAssertEqual(m.palette, .blue)

        // 模擬關掉 App 重開：新 manager 從同一份 UserDefaults 讀。
        let relaunched = makeManager()
        relaunched.bind(ownerID: childA, role: .child)
        XCTAssertEqual(relaunched.style, .storybook)
        relaunched.bind(ownerID: childB, role: .child)
        XCTAssertEqual(relaunched.style, .candy)
        relaunched.bind(ownerID: parent, role: .parent)
        XCTAssertEqual(relaunched.style, .classic)
        XCTAssertEqual(ThemeManager.storedStyle(forOwnerID: childA, role: .child, defaults: defaults), .storybook)
    }

    func testChildCannotChooseClassic() {
        let m = makeManager()
        m.bind(ownerID: childA, role: .child)
        m.chooseStyle(.classic)
        XCTAssertEqual(m.style, .candy)
        XCTAssertEqual(defaults.string(forKey: styleKey(childA)), VisualStyle.candy.rawValue)
    }

    func testChoiceListsAndParentUIStyleMapping() {
        XCTAssertEqual(VisualStyle.childChoices, [.candy, .storybook])
        XCTAssertEqual(VisualStyle.parentChoices, [.candy, .storybook, .classic])
        XCTAssertEqual(VisualStyle.classic.parentUIStyle, .classic)
        XCTAssertEqual(VisualStyle.candy.parentUIStyle, .doodle)
        XCTAssertEqual(VisualStyle.storybook.parentUIStyle, .doodle)
    }

    // MARK: - 5. DEBUG 截圖掛鉤

    #if DEBUG
    func testScreenshotVisualStyleHookForcesStyle() {
        let m = makeManager(arguments: ["-screenshotVisualStyle=storybook"])
        XCTAssertEqual(m.style, .storybook, "選人畫面也吃掛鉤")
        m.bind(ownerID: childA, role: .child)
        XCTAssertEqual(m.style, .storybook)
        XCTAssertNil(defaults.string(forKey: styleKey(childA)), "掛鉤不寫入使用者設定")
    }

    func testScreenshotClassicHookOnlyAppliesToParents() {
        let m = makeManager(arguments: ["-screenshotVisualStyle=classic"])
        XCTAssertEqual(m.style, .candy)
        m.bind(ownerID: childA, role: .child)
        XCTAssertEqual(m.style, .candy)
        m.bind(ownerID: parent, role: .parent)
        XCTAssertEqual(m.style, .classic)
    }

    func testLegacyScreenshotParentStyleHook() {
        let m = makeManager(arguments: ["-screenshotParentStyle=classic"])
        m.bind(ownerID: parent, role: .parent)
        XCTAssertEqual(m.style, .classic)
        m.bind(ownerID: childA, role: .child)
        XCTAssertEqual(m.style, .candy, "舊掛鉤只影響家長")

        let doodle = makeManager(arguments: ["-screenshotParentStyle=doodle"])
        doodle.bind(ownerID: parent, role: .parent)
        XCTAssertEqual(doodle.style, .storybook)
    }
    #endif

    // MARK: - 6. 色票

    func testEveryTokenResolvesForEveryStyleAndPalette() {
        for style in VisualStyle.allCases {
            for palette in DoodlePalette.allCases {
                let tokens = StyleTokens.resolve(style: style, palette: palette)
                XCTAssertEqual(tokens.style, style)
                XCTAssertEqual(tokens.palette, palette)
                var colorCount = 0
                for child in Mirror(reflecting: tokens).children {
                    if let color = child.value as? Color {
                        colorCount += 1
                        XCTAssertNotNil(rgba(color), "\(style)/\(palette).\(child.label ?? "?") 解析不出顏色")
                    } else if let number = child.value as? CGFloat, child.label?.hasSuffix("Radius") == true,
                              child.label != "cardShadowRadius" {
                        XCTAssertGreaterThan(number, 0, "\(style)/\(palette).\(child.label ?? "?")")
                    }
                }
                // 39 個 Color 欄位（新增欄位時一起更新，確保每個都被驗到）。
                XCTAssertEqual(colorCount, 39, "\(style)/\(palette) 的顏色欄位數不對")

                let theme = DoodleTheme.resolve(style: style, palette: palette)
                for child in Mirror(reflecting: theme).children {
                    if let color = child.value as? Color {
                        XCTAssertNotNil(rgba(color), "DoodleTheme \(style)/\(palette).\(child.label ?? "?")")
                    }
                }
            }
        }
    }

    func testKeyTextContrastMeetsAA() {
        for palette in DoodlePalette.allCases {
            // B 糖果貼紙
            let b = StyleTokens.resolve(style: .candy, palette: palette)
            assertAA(b.ink, on: b.bg, "B ink/bg", palette)
            assertAA(b.ink, on: b.surface, "B ink/surface", palette)
            assertAA(b.inkSoft, on: b.surface, "B inkSoft/surface", palette)
            assertAA(b.inkSoft, on: b.bg, "B inkSoft/bg", palette)
            assertAA(b.ink, on: b.candy, "B ink/candy", palette)
            assertAA(b.ink, on: b.ringTrack, "B ink/ringTrack", palette)
            assertAA(b.ink, on: b.yellow, "B ink/yellow", palette)
            assertAA(b.ink, on: b.orange, "B ink/orange", palette)
            assertAA(b.doneText, on: b.doneFill, "B 完成了！/已完成卡", palette)
            assertAA(b.doneCheck, on: b.doneBadgeFill, "B 勾/白徽章", palette)
            assertAA(b.reviewText, on: b.reviewFill, "B 審核中字/審核中卡", palette)
            assertAA(b.inkButtonText, on: b.inkButtonFill, "B 深色按鈕", palette)
            assertAA(b.dangerText, on: b.dangerFill, "B 刪除按鈕", palette)
            assertAA(.white, on: b.dangerBadge, "B 未讀徽章", palette)

            // C 清爽繪本
            let c = StyleTokens.resolve(style: .storybook, palette: palette)
            assertAA(c.ink, on: c.bg, "C ink/bg", palette)
            assertAA(c.inkSoft, on: c.bg, "C inkSoft/bg", palette)
            assertAA(c.inkSoft, on: c.warmGray, "C inkSoft/warmGray", palette)
            assertAA(c.inkSoft, on: c.tint, "C inkSoft/tint", palette)
            assertAA(c.inkSoft, on: c.hero, "C inkSoft/hero", palette)
            assertAA(c.text, on: c.surface, "C text/白", palette)
            assertAA(c.text, on: c.tint, "C text/tint", palette)
            assertAA(c.doneText, on: c.doneFill, "C 完成了！/已完成卡", palette)
            assertAA(c.reviewText, on: c.surface, "C 審核中字/白", palette)
            assertAA(c.starPillText, on: c.surface, "C 星星數/白", palette)
            assertAA(c.inkButtonText, on: c.inkButtonFill, "C 深色按鈕", palette)
            assertAA(c.dangerText, on: c.dangerFill, "C 刪除按鈕", palette)
            assertAA(.white, on: c.dangerBadge, "C 未讀徽章", palette)

            // 經典簡約＝1.16 色票，只驗主要文字（inkSoft 在藍／綠 1.16 就低於 4.5，
            // 經典簡約必須和 1.16 一模一樣，所以不改也不驗）。
            let k = DoodleTheme.resolve(style: .classic, palette: palette)
            assertAA(k.ink, on: k.paper, "classic ink/paper", palette)
            assertAA(k.ink, on: k.cream, "classic ink/cream", palette)
        }
    }

    /// C 的白勾在按鈕色實心圓上是圖示（非文字），規格只要求 ≥ 3.0；
    /// B 的進度環前景對軌道也是非文字圖形 ≥ 3.0（§1.2）。
    func testNonTextGraphicsMeetThree() {
        for palette in DoodlePalette.allCases {
            let b = StyleTokens.resolve(style: .candy, palette: palette)
            XCTAssertGreaterThanOrEqual(contrast(b.ringStrong, b.ringTrack), 3.0, "B 進度環 \(palette)")
            let c = StyleTokens.resolve(style: .storybook, palette: palette)
            XCTAssertGreaterThanOrEqual(contrast(c.doneCheck, c.doneBadgeFill), 3.0, "C 白勾/實心圓 \(palette)")
        }
    }

    /// 1.16 色票逐值寫死（抄自 `git show 3d55e5b:KidHabitTracker/Utilities/DoodleTheme.swift`）。
    /// 不拿 `forPalette` 當對照組——那會變成自己比自己，守不住有人改到
    /// pinkPalette 等靜態色票、或把 forPalette 改接到新色。
    private static let v116: [DoodlePalette: [String: String]] = {
        let shared = [
            "red": "F8A5A5", "orange": "F5C89C", "yellow": "F7E6A0", "lime": "C8E6B0",
            "green": "A8D8D0", "blue": "B8D4F0", "purple": "D4BFED", "pink": "F5C4DC",
            "gold": "E8D090",
        ]
        func table(_ own: [String: String]) -> [String: String] {
            own.merging(shared) { a, _ in a }
        }
        return [
            .pink: table([
                "cream": "FFF0F5", "creamDeep": "FFD9E4", "ink": "4A2F5C", "inkSoft": "7B5F8C",
                "paper": "FFFBF8", "bgBase": "FFF0F5", "bgA": "FFD1DC", "bgB": "FFE8D6", "bgC": "F5D6F0",
                "primary": "FF8FD2", "secondary": "F8A5A5", "shadow": "4A2F5C",
            ]),
            .blue: table([
                "cream": "F0F8FF", "creamDeep": "D6ECFF", "ink": "2A3F5C", "inkSoft": "5F7B9C",
                "paper": "F8FBFF", "bgBase": "F0F8FF", "bgA": "C5EDFF", "bgB": "D6E4FF", "bgC": "C8F0E0",
                "primary": "5AA3FF", "secondary": "00D4C4", "shadow": "2A3F5C",
            ]),
            .green: table([
                "cream": "F0FAF0", "creamDeep": "D6F0D6", "ink": "2A4A3C", "inkSoft": "5F7B6C",
                "paper": "F8FDF8", "bgBase": "F0FAF0", "bgA": "C8EFCE", "bgB": "E8F5D4", "bgC": "D4F0E8",
                "primary": "66D4A8", "secondary": "A8E66C", "shadow": "2A4A3C",
            ]),
            .purple: table([
                "cream": "F8F0FF", "creamDeep": "E8D6F5", "ink": "2A2040", "inkSoft": "5F4F7B",
                "paper": "FBF8FF", "bgBase": "F8F0FF", "bgA": "E5D1F5", "bgB": "F5D6F0", "bgC": "D6DCFF",
                "primary": "B794F4", "secondary": "D4BFED", "shadow": "2A2040",
            ]),
        ]
    }()

    func testClassicThemeMatchesHardCoded116Values() {
        for palette in DoodlePalette.allCases {
            let expected = Self.v116[palette]!
            XCTAssertEqual(expected.count, 21, "1.16 DoodleTheme 有 21 個顏色欄位")
            for theme in [DoodleTheme.resolve(style: .classic, palette: palette), DoodleTheme.forPalette(palette)] {
                var seen = 0
                for child in Mirror(reflecting: theme).children {
                    guard let label = child.label, let color = child.value as? Color else { continue }
                    seen += 1
                    XCTAssertEqual(hex(color), expected[label], "經典簡約 \(palette).\(label) 必須等於 1.16")
                }
                XCTAssertEqual(seen, 21, "\(palette) 的顏色欄位數和 1.16 不同")
                XCTAssertNil(theme.textAccents, "經典簡約不帶 B／C 的深色字色")
                // 字色存取子在經典簡約退回色相本身（1.16 的 foregroundStyle(theme.primary) 不變）。
                XCTAssertEqual(hex(theme.primaryText), expected["primary"])
                XCTAssertEqual(hex(theme.greenText), expected["green"])
                XCTAssertEqual(hex(theme.redText), expected["red"])
                XCTAssertEqual(hex(theme.starIcon), expected["gold"])
            }
        }
    }

    /// 舊畫面把 DoodleTheme 的色相欄位當填色、上面放墨色字（橫幅、圓底、返回鈕）：
    /// B／C 這些欄位對墨色必須 ≥ 4.5。
    func testLegacyHueFieldsAreInkSafeFillsInNewStyles() {
        for style in [VisualStyle.candy, .storybook] {
            for palette in DoodlePalette.allCases {
                let t = DoodleTheme.resolve(style: style, palette: palette)
                let fills: [(String, Color)] = [
                    ("primary", t.primary), ("secondary", t.secondary), ("gold", t.gold),
                    ("red", t.red), ("orange", t.orange), ("yellow", t.yellow), ("lime", t.lime),
                    ("green", t.green), ("blue", t.blue), ("purple", t.purple), ("pink", t.pink),
                    ("cream", t.cream), ("creamDeep", t.creamDeep), ("paper", t.paper), ("bgBase", t.bgBase),
                ]
                for (name, fill) in fills {
                    assertAA(t.ink, on: fill, "\(style) 墨色字/\(name)", palette)
                }
            }
        }
    }

    /// 舊畫面把色相當字色（「+4」「−15」、等級名、DashboardView 的圖示）：
    /// B／C 的深色版對白與對 bgBase 都要 ≥ 4.5；`Color.appPrimary` 等別名也讀這組。
    func testTextAccentsAreReadableInNewStyles() {
        for style in [VisualStyle.candy, .storybook] {
            for palette in DoodlePalette.allCases {
                let t = DoodleTheme.resolve(style: style, palette: palette)
                XCTAssertNotNil(t.textAccents)
                let texts: [(String, Color)] = [
                    ("primaryText", t.primaryText), ("secondaryText", t.secondaryText),
                    ("redText", t.redText), ("orangeText", t.orangeText), ("greenText", t.greenText),
                    ("blueText", t.blueText), ("purpleText", t.purpleText), ("pinkText", t.pinkText),
                ]
                for (name, color) in texts {
                    assertAA(color, on: .white, "\(style) \(name)/白", palette)
                    assertAA(color, on: t.bgBase, "\(style) \(name)/bgBase", palette)
                }
                let tokens = StyleTokens.resolve(style: style, palette: palette)
                XCTAssertEqual(hex(t.starIcon), hex(tokens.starFill), "星星圖示讀星星 token")
            }
        }
    }

    func testResolveReturnsCachedValues() {
        // 同一組「風格 × 主題色」回同一份 Color（環境值比得出相等）。
        for style in VisualStyle.allCases {
            for palette in DoodlePalette.allCases {
                XCTAssertEqual(StyleTokens.resolve(style: style, palette: palette).ink,
                               StyleTokens.resolve(style: style, palette: palette).ink)
                XCTAssertEqual(DoodleTheme.resolve(style: style, palette: palette).primary,
                               DoodleTheme.resolve(style: style, palette: palette).primary)
            }
        }
    }

    func testManagerExposesResolvedThemeAndTokens() {
        let m = makeManager()
        m.bind(ownerID: childA, role: .child)
        m.chooseStyle(.storybook)
        m.choose(.purple)
        XCTAssertEqual(hex(m.theme.ink), "2B2438")
        XCTAssertEqual(hex(m.tokens.button), "7A4FE0")
        m.bind(ownerID: parent, role: .parent)
        m.chooseStyle(.classic)
        XCTAssertEqual(hex(m.theme.ink), Self.v116[.pink]!["ink"])
    }

    func testRebindSameOwnerWithDifferentRoleReloads() {
        // 同一個 ownerID 換角色（例如資料被改成家長）要重新載入，預設風格跟著變。
        let m = makeManager()
        m.bind(ownerID: childA, role: .child)
        XCTAssertEqual(m.style, .candy)
        m.bind(ownerID: childA, role: .parent)
        XCTAssertEqual(m.currentRole, .parent)
        XCTAssertEqual(m.style, .storybook)
    }

    func testNewStylesUseDesignInk() {
        for palette in DoodlePalette.allCases {
            XCTAssertEqual(rgba(DoodleTheme.resolve(style: .candy, palette: palette).ink), rgba(Color(hex: "1F2A44")))
            XCTAssertEqual(rgba(DoodleTheme.resolve(style: .storybook, palette: palette).ink), rgba(Color(hex: "2B2438")))
            XCTAssertEqual(rgba(DoodleTheme.resolve(style: .candy, palette: palette).bgBase), rgba(Color(hex: "EAF6FF")))
            XCTAssertEqual(rgba(DoodleTheme.resolve(style: .storybook, palette: palette).paper), rgba(.white))
        }
        XCTAssertEqual(rgba(StyleTokens.resolve(style: .candy, palette: .green).candy), rgba(Color(hex: "9BE38F")))
        XCTAssertEqual(rgba(StyleTokens.resolve(style: .storybook, palette: .purple).button), rgba(Color(hex: "7A4FE0")))
    }

    // MARK: - 7. 第 2 批共用元件的對比保底

    /// App 端的 `Color.contrastRatio` 與測試端的 WCAG 公式一致（規格表的幾個已知值）。
    func testAppContrastRatioMatchesWCAG() {
        XCTAssertEqual(Color.black.contrastRatio(with: .white), 21, accuracy: 0.01)
        XCTAssertEqual(Color(hex: "6B6275").contrastRatio(with: .white), 5.79, accuracy: 0.02)
        XCTAssertEqual(Color(hex: "4A5578").contrastRatio(with: Color(hex: "FF9EC4")), 3.82, accuracy: 0.02)
        let pastel = Color(hex: "FFC2CE")
        XCTAssertEqual(pastel.contrastRatio(with: Color(hex: "6B6275")), contrast(pastel, Color(hex: "6B6275")), accuracy: 0.001)
        // 半透明色先疊在白底上：50% 黑 ≈ #808080。
        XCTAssertEqual(Color.black.opacity(0.5).contrastRatio(with: .white), contrast(Color(hex: "808080"), .white), accuracy: 0.1)
    }

    /// 膠囊的次要字：淡色底上 inkSoft 不到 4.5 就改墨色；預設底（B 白、C 暖灰）維持 inkSoft。
    func testSoftInkKeepsAAOnEveryLegacyHueFill() {
        for style in [VisualStyle.candy, .storybook] {
            for palette in DoodlePalette.allCases {
                let t = StyleTokens.resolve(style: style, palette: palette)
                let theme = DoodleTheme.resolve(style: style, palette: palette)
                let fills = [theme.red, theme.orange, theme.yellow, theme.lime, theme.green, theme.blue,
                             theme.purple, theme.pink, theme.gold, theme.creamDeep, theme.paper,
                             theme.primary, theme.secondary]
                for fill in fills {
                    assertAA(t.softInk(on: fill), on: fill, "\(style) softInk", palette)
                }
                XCTAssertEqual(rgba(t.softInk(on: style == .candy ? t.surface : t.warmGray)), rgba(t.inkSoft),
                               "\(style) 預設膠囊底應維持次要字（\(palette)）")
            }
        }
    }

    /// 圖示章的圖示色：呼叫端把 1.17 起變成淡色的 `theme.primary` 當圖示色時退回墨色／text，
    /// 放在白底與類別淡底上都 ≥ 3:1（§1 非文字圖形）。
    func testLegibleIconFallsBackFromPastelTint() {
        for style in [VisualStyle.candy, .storybook] {
            for palette in DoodlePalette.allCases {
                let t = StyleTokens.resolve(style: style, palette: palette)
                let theme = DoodleTheme.resolve(style: style, palette: palette)
                for fill in [Color.white, t.tint, theme.creamDeep, theme.blue] {
                    let icon = t.legibleIcon(theme.primary, on: fill)
                    XCTAssertGreaterThanOrEqual(contrast(icon, fill), 3, "\(style) 圖示（\(palette)）")
                }
                // 本來就夠深的圖示色原樣保留。
                XCTAssertEqual(rgba(t.legibleIcon(t.ink, on: theme.red)), rgba(t.ink))
            }
        }
    }

    /// DoodleActionLabel 的三種按鈕色組（通過／退回／部分）字色 ≥ 4.5:1。
    func testActionLabelFacesMeetAA() {
        for style in [VisualStyle.candy, .storybook] {
            for palette in DoodlePalette.allCases {
                let t = StyleTokens.resolve(style: style, palette: palette)
                for (name, face) in [("positive", t.positiveFace), ("negative", t.negativeFace), ("caution", t.cautionFace)] {
                    assertAA(face.text, on: face.fill, "\(style) \(name)", palette)
                }
            }
        }
        // C 的通過鈕是規格值 #E2F7F1／#0E7C66（不隨主題色變）。
        let c = StyleTokens.resolve(style: .storybook, palette: .purple)
        XCTAssertEqual(hex(c.positiveFace.fill), "E2F7F1")
        XCTAssertEqual(hex(c.positiveFace.text), "0E7C66")
        XCTAssertEqual(hex(StyleTokens.resolve(style: .candy, palette: .blue).negativeFace.text), "A3173F")
    }

    // MARK: - Helpers

    private func hex(_ color: Color) -> String? {
        guard let c = rgba(color) else { return nil }
        return String(format: "%02X%02X%02X", c.r, c.g, c.b)
    }

    private struct RGBA: Equatable {
        let r: Int, g: Int, b: Int, a: Int
    }

    private func rgba(_ color: Color) -> RGBA? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return RGBA(r: Int((r * 255).rounded()), g: Int((g * 255).rounded()),
                    b: Int((b * 255).rounded()), a: Int((a * 255).rounded()))
    }

    /// WCAG 2.x 相對亮度對比（與規格的 cr2.py 同公式）。
    private func contrast(_ fg: Color, _ bg: Color) -> Double {
        func luminance(_ c: Color) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
            func lin(_ v: CGFloat) -> Double {
                let x = Double(min(max(v, 0), 1))
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        }
        let l1 = luminance(fg), l2 = luminance(bg)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func assertAA(_ fg: Color, on bg: Color, _ label: String, _ palette: DoodlePalette,
                          file: StaticString = #filePath, line: UInt = #line) {
        let ratio = contrast(fg, bg)
        XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(label)（\(palette)）對比 \(String(format: "%.2f", ratio)) < 4.5",
                                    file: file, line: line)
    }
}
