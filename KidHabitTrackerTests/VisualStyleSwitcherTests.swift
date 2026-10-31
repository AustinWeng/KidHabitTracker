import XCTest
import SwiftUI
import UIKit
@testable import KidHabitTracker

/// 1.17 塗鴉加回 WP-D：畫面風格切換器（`VisualStyleSwitcher`）與縮圖（`VisualStylePreview`）。
///
/// 1. 分支：手繪塗鴉（`isLegacyLook`）與經典簡約的家長端走 1.16 ParentStyleSwitcher 的卡，
///    糖果貼紙／清爽繪本走 1.17 的卡；`body` 真的用 `bodyVariant` 分支（原始碼守則）。
/// 2. 縮圖：每種風格一張自己的縮圖；塗鴉縮圖是 1.16（970e021 :181-205）原樣、顏色讀
///    `DoodleTheme.legacy(palette)`、不讀環境值——渲染出來跟主題色走、換環境 theme 不變。
///    B／C 卡上的塗鴉縮圖和糖果／繪本縮圖同一個框，137×88 自然框等比縮到框寬，卡窄也不出界。
/// 3. 塗鴉路的卡片樣式：墨框 2／3.5、右上勾勾（墨色＋黃）、emoji＋名稱＋說明、卡片下方一行說明
///    （小孩的「只會改變你的畫面」也放這裡）；經典簡約的家長端換原生描邊（primary／separator、
///    白＋primary）、卡上只放名稱。
/// 4. 版面：家長四張 2×2、小孩三張一列；字級只在一列三張時降一階。
/// 5. 主題色卡（`DoodlePaletteSwitcher` 的 1.16 格子）：假名名稱一行、放不下縮字（最多 0.8），不在字中間折行；
///    中文、英文名稱照 1.16。
@MainActor
final class VisualStyleSwitcherTests: XCTestCase {

    // MARK: - 1. 分支對應

    func testBodyVariantTable() {
        typealias S = VisualStyleSwitcher
        XCTAssertEqual(S.bodyVariant(visualStyle: .doodle, parentStyle: .doodle), .legacy, "手繪塗鴉走 1.16 的卡")
        XCTAssertEqual(S.bodyVariant(visualStyle: .classic, parentStyle: .classic), .legacy, "經典簡約家長走 1.16 的卡（原生描邊）")
        XCTAssertEqual(S.bodyVariant(visualStyle: .candy, parentStyle: .doodle), .styled)
        XCTAssertEqual(S.bodyVariant(visualStyle: .storybook, parentStyle: .doodle), .styled)
        for style in VisualStyle.allCases {
            XCTAssertEqual(S.bodyVariant(visualStyle: style, parentStyle: .classic), .legacy,
                           "家長端已是原生畫法時（\(style)），這張卡不能中間卡一塊糖果色")
            XCTAssertEqual(S.bodyVariant(visualStyle: style, parentStyle: .doodle) == .legacy, style.isLegacyLook,
                           "\(style) 的分支必須跟 isLegacyLook 一致")
        }
    }

    func testBodyBranchesOnBodyVariant() throws {
        let switcher = try switcherSection()
        let body = try slice(switcher, from: "    var body: some View {", to: "    enum BodyVariant")
        XCTAssertTrue(body.contains("switch Self.bodyVariant(visualStyle: visualStyle, parentStyle: parentStyle)"),
                      "body 用 bodyVariant 分支")
        XCTAssertNotNil(body.range(of: #"case \.legacy:\s*legacyBody"#, options: .regularExpression))
        XCTAssertNotNil(body.range(of: #"case \.styled:\s*styledBody"#, options: .regularExpression))
        XCTAssertTrue(switcher.contains("(parentStyle == .classic || visualStyle.isLegacyLook) ? .legacy : .styled"),
                      "對應規則：經典簡約家長或 isLegacyLook")
        XCTAssertFalse(codeOnly(switcher).contains("if parentStyle == .classic {\n            legacyBody"),
                       "舊寫法只看家長端，塗鴉會走 1.17 的卡")
    }

    // MARK: - 2. 縮圖：每種風格一張、塗鴉用 1.16 原樣＋legacy 色票

    func testPreviewMapsEachStyleToItsOwnCard() throws {
        let preview = try previewSection()
        let sw = try slice(preview, from: "private var preview: some View {", to: "private var doodlePreview")
        XCTAssertTrue(sw.contains("case .doodle:    doodlePreview"), "塗鴉有自己的縮圖")
        XCTAssertTrue(sw.contains("case .candy:     candyPreview"))
        XCTAssertTrue(sw.contains("case .storybook: storybookPreview"))
        XCTAssertTrue(sw.contains("case .classic:   classicPreview"))
        XCTAssertFalse(sw.contains(".doodle: classicPreview"), "塗鴉不再借用經典簡約的縮圖")
        XCTAssertFalse(sw.contains("case .classic, .doodle"), "塗鴉不再借用經典簡約的縮圖")

        let doodle = try slice(preview, from: "private var doodlePreview: some View {", to: "private var candyPreview")
        XCTAssertTrue(doodle.contains("let t = DoodleTheme.legacy(palette)"), "顏色讀 legacy(palette)")
        for needle in ["t.paper", ".fill(t.blue.opacity(0.3))", "ForEach(0..<4, id: \\.self)", "VStack(spacing: 7 * k)",
                       ".padding(.top, 10 * k)", ".frame(height: 1 * k)", "cornerRadius: 6 * k", ".fill(t.cream)",
                       ".stroke(t.ink, lineWidth: 1.6 * k)", ".fill(t.ink)", ".offset(x: 1.5 * k, y: 2 * k)",
                       ".frame(width: 56 * k, height: 22 * k)", ".rotationEffect(.degrees(-2))"] {
            XCTAssertTrue(doodle.contains(needle), "塗鴉縮圖少了 1.16 的 \(needle)")
        }
        XCTAssertTrue(preview.contains("private static let legacyScale: CGFloat = naturalHeight / 50"),
                      "1.16 畫在 84×50 的框，放進自然框要乘 88/50")
        XCTAssertTrue(preview.contains("var palette: DoodlePalette = .pink"))
        XCTAssertFalse(codeOnly(preview).contains("@Environment"), "縮圖不讀環境值")
        XCTAssertFalse(codeOnly(doodle).contains("theme."), "塗鴉縮圖不讀環境 theme")

        // 呼叫端把主題色傳進來（兩種卡都是）。
        let switcher = try switcherSection()
        XCTAssertTrue(switcher.contains("VisualStylePreview(style: style, palette: manager.palette)"), "B／C 卡的縮圖帶主題色")
        XCTAssertTrue(switcher.contains("VisualStylePreview(style: style, palette: manager.palette, fixedHeight: 50)"),
                      "1.16 卡的縮圖帶主題色、50pt 高")
    }

    func testDoodlePreviewFollowsPaletteAndIgnoresEnvironment() throws {
        func render(_ style: VisualStyle, _ palette: DoodlePalette, env: DoodlePalette? = nil) throws -> RenderedPixels {
            var view = AnyView(VisualStylePreview(style: style, palette: palette, fixedHeight: 50))
            if let env {
                view = AnyView(view.environment(\.doodleTheme, DoodleTheme.legacy(env)))
            }
            return try XCTUnwrap(RenderedPixels(view, scale: 2), "\(style)／\(palette) 渲染失敗")
        }
        let blue = try render(.doodle, .blue)
        let purple = try render(.doodle, .purple)
        XCTAssertEqual(blue.height, 100, "fixedHeight 50 @2x")
        XCTAssertTrue((150...160).contains(blue.width), "137×88 縮到 50pt 高 ≈ 78pt 寬，實際 \(blue.width)px")

        // 左上角是格線紙、正中央是奶油色卡——都跟主題色走。
        let bluePaper = try XCTUnwrap(rgb(DoodleTheme.legacy(.blue).paper))
        let blueCream = try XCTUnwrap(rgb(DoodleTheme.legacy(.blue).cream))
        let purplePaper = try XCTUnwrap(rgb(DoodleTheme.legacy(.purple).paper))
        let purpleCream = try XCTUnwrap(rgb(DoodleTheme.legacy(.purple).cream))
        XCTAssertTrue(blue.matches(4, 4, tuple(bluePaper), tolerance: 2), "藍色主題的格線紙 \(blue.rgba(4, 4)) vs \(bluePaper)")
        XCTAssertTrue(blue.matches(blue.width / 2, blue.height / 2, tuple(blueCream), tolerance: 2),
                      "藍色主題的奶油卡 \(blue.rgba(blue.width / 2, blue.height / 2)) vs \(blueCream)")
        XCTAssertTrue(purple.matches(4, 4, tuple(purplePaper), tolerance: 2))
        XCTAssertTrue(purple.matches(purple.width / 2, purple.height / 2, tuple(purpleCream), tolerance: 2))
        XCTAssertFalse(blue.samePixels(as: purple), "塗鴉縮圖跟主題色")

        // 環境 theme 換成紫色，傳進來的 palette 仍是藍色 → 一個像素都不變（不讀環境值）。
        let blueUnderPurpleEnv = try render(.doodle, .blue, env: .purple)
        XCTAssertTrue(blue.samePixels(as: blueUnderPurpleEnv), "塗鴉縮圖不讀環境 theme")

        // 對照：塗鴉縮圖不是經典簡約的縮圖（拿掉 doodlePreview 就會借用它）。
        let classic = try render(.classic, .blue)
        XCTAssertFalse(blue.samePixels(as: classic), "塗鴉縮圖不能是經典簡約的縮圖")
        XCTAssertFalse(classic.matches(classic.width / 2, classic.height / 2, tuple(blueCream), tolerance: 2),
                       "對照：經典簡約縮圖中央不是奶油色卡")
        // 另外兩種縮圖不吃 palette：藍紫兩版逐像素相同。
        for style in [VisualStyle.candy, .storybook, .classic] {
            XCTAssertTrue(try render(style, .blue).samePixels(as: try render(style, .purple)), "\(style) 縮圖是固定色")
        }
    }

    /// B／C 的切換卡上（沒有 fixedHeight）：塗鴉縮圖和糖果／繪本縮圖同一個框（寬跟卡走、至少 88 高），
    /// 1.16 的畫面在 137×88 自然框畫好再等比縮到框寬——375pt 寬的三張一列（每張約 94pt）墨框卡也不會
    /// 被擠出縮圖、縮圖也不會比旁邊兩張矮。
    func testStyledDoodlePreviewFitsTheSameBoxAsCandyAndStorybook() throws {
        XCTAssertEqual(VisualStylePreview.fitScale(for: CGSize(width: 137, height: 88)), 1, accuracy: 0.0001)
        XCTAssertEqual(VisualStylePreview.fitScale(for: CGSize(width: 94, height: 88)), 94.0 / 137.0, accuracy: 0.0001)
        XCTAssertEqual(VisualStylePreview.fitScale(for: CGSize(width: 274, height: 88)), 1, accuracy: 0.0001,
                       "框比自然框扁時照高度縮")

        func render(_ style: VisualStyle, width: CGFloat) throws -> RenderedPixels {
            let view = VisualStylePreview(style: style, palette: .blue).frame(width: width)
            return try XCTUnwrap(RenderedPixels(view, scale: 2), "\(style)@\(width) 渲染失敗")
        }
        let t = DoodleTheme.legacy(.blue)
        let cream = tuple(try XCTUnwrap(rgb(t.cream)))
        let ink = tuple(try XCTUnwrap(rgb(t.ink)))
        // 375pt 寬的三張一列（約 94pt）、6.9 吋的三張一列（約 116pt）、家長 2×2（約 180pt）
        for width in [CGFloat(94), 116, 180] {
            let doodle = try render(.doodle, width: width)
            let candy = try render(.candy, width: width)
            let storybook = try render(.storybook, width: width)
            XCTAssertEqual(doodle.width, Int(width * 2), "\(width)pt：塗鴉縮圖不比卡寬")
            XCTAssertEqual(doodle.height, candy.height, "\(width)pt：塗鴉縮圖和糖果縮圖一樣高")
            XCTAssertEqual(doodle.height, storybook.height, "\(width)pt：塗鴉縮圖和繪本縮圖一樣高")

            // 中線：兩端是格線紙（不是奶油色卡、也不是墨框），往內碰到左右兩條墨框，正中央是奶油色。
            let y = doodle.height / 2
            XCTAssertTrue(doodle.matches(doodle.width / 2, y, cream, tolerance: 2), "\(width)pt：中央是奶油色卡")
            for x in [0, 1, 2, 3, doodle.width - 4, doodle.width - 3, doodle.width - 2, doodle.width - 1] {
                XCTAssertFalse(doodle.matches(x, y, cream, tolerance: 2), "\(width)pt：卡被擠出縮圖（x=\(x) 是奶油色）")
                XCTAssertFalse(doodle.matches(x, y, ink, tolerance: 40), "\(width)pt：卡被擠出縮圖（x=\(x) 是墨色）")
            }
            let inkXs = (0..<doodle.width).filter { doodle.matches($0, y, ink, tolerance: 40) }
            let left = try XCTUnwrap(inkXs.first, "\(width)pt：左側墨框不在縮圖裡")
            let right = try XCTUnwrap(inkXs.last, "\(width)pt：右側墨框不在縮圖裡")
            XCTAssertLessThan(left, doodle.width / 2)
            XCTAssertGreaterThan(right, doodle.width / 2)
            // 等比：卡（含硬陰影）佔框寬的比例和自然框一樣（(56＋1.5)×88/50 ÷ 137 ≈ 0.74），不隨卡寬變。
            let share = Double(right - left + 1) / Double(doodle.width)
            XCTAssertTrue((0.68...0.80).contains(share), "\(width)pt：卡佔縮圖寬 \(share)，沒有等比縮放")
        }
    }

    // MARK: - 3. 塗鴉路的卡片樣式（1.16 ParentStyleSwitcher）

    func testLegacyTileColorsFollow116() throws {
        typealias S = VisualStyleSwitcher
        for palette in DoodlePalette.allCases {
            let t = DoodleTheme.legacy(palette)
            // 塗鴉：墨色描邊，選不選都一樣（線寬另外分 2／3.5）
            XCTAssertEqual(rgb(S.legacyStrokeColor(selected: true, native: false, theme: t)), rgb(t.ink))
            XCTAssertEqual(rgb(S.legacyStrokeColor(selected: false, native: false, theme: t)), rgb(t.ink))
            // 原生：選中 primary、未選 separator
            XCTAssertEqual(rgb(S.legacyStrokeColor(selected: true, native: true, theme: t)), rgb(t.primary))
            XCTAssertEqual(rgb(S.legacyStrokeColor(selected: false, native: true, theme: t)), rgb(Color(.separator)))
            XCTAssertNotEqual(rgb(S.legacyStrokeColor(selected: false, native: true, theme: t)), rgb(t.ink))
            // 勾勾：塗鴉墨色＋黃；原生白＋primary
            let doodle = S.legacyCheckColors(native: false, theme: t)
            XCTAssertEqual(rgb(doodle.symbol), rgb(t.ink))
            XCTAssertEqual(rgb(doodle.circle), rgb(t.yellow))
            let native = S.legacyCheckColors(native: true, theme: t)
            XCTAssertEqual(rgb(native.symbol), rgb(Color.white))
            XCTAssertEqual(rgb(native.circle), rgb(t.primary))
        }
    }

    func testLegacyTileUses116CardStyle() throws {
        let switcher = try switcherSection()
        let body = try slice(switcher, from: "private var legacyBody: some View {", to: "private var nativeChrome")
        for needle in [".parentFont(.doodleHeadline())", ".parentInk()", ".scribbleUnderline()",
                       "cardGrid(spacing: 12, alignment: .top)", ".parentFont(.doodleBody(12))", ".parentInkSoft()",
                       ".padding(18)", ".frame(maxWidth: .infinity, alignment: .leading)", ".doodleCardStyle()"] {
            XCTAssertTrue(body.contains(needle), "legacyBody 少了 1.16 的 \(needle)")
        }
        XCTAssertFalse(codeOnly(body).contains("tokens"), "1.16 的卡不讀 StyleTokens")
        XCTAssertTrue(codeOnly(body).contains("if let note = footnote ?? caption {"),
                      "塗鴉路沒有標題右側：小孩的 caption 照 1.16 放到卡片下方")

        let tile = try slice(switcher, from: "private func legacyTile(_ style: VisualStyle) -> some View {",
                             to: "static func legacyStrokeColor")
        let code = codeOnly(tile)
        for needle in ["VisualStylePreview(style: style, palette: manager.palette, fixedHeight: 50)",
                       ".clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))",
                       "Self.legacyStrokeColor(selected: selected, native: nativeChrome, theme: theme)",
                       "lineWidth: selected ? 3.5 : 2",
                       "Image(systemName: \"checkmark.circle.fill\")", ".font(.system(size: 18, weight: .bold))",
                       ".foregroundStyle(check.symbol, check.circle)", ".offset(x: 6, y: -6)",
                       "Text(verbatim: \"\\(style.emoji) \\(style.displayName)\")", ".parentFont(.doodleBody(13))",
                       "Text(style.caption)", ".parentFont(.doodleBody(11))", ".parentInkSoft()",
                       "VStack(spacing: 6) {", ".padding(6)",
                       "Text(\"\\(style.displayName)：\\(style.caption)\")"] {
            XCTAssertTrue(code.contains(needle), "塗鴉路的卡少了 1.16 的 \(needle)")
        }
        XCTAssertTrue(code.contains("let check = Self.legacyCheckColors(native: nativeChrome, theme: theme)"))
        // 名稱只准為了寬度縮字、高度固定（設定頁 List 列高少算一行時不能被擠成 0.6）。
        let name = try slice(code, from: "Text(verbatim: \"\\(style.emoji) \\(style.displayName)\")", to: "Text(style.caption)")
        XCTAssertNotNil(name.range(of: #"\.minimumScaleFactor\(0\.6\)\s*\.fixedSize\(horizontal: false, vertical: true\)"#,
                                   options: .regularExpression),
                        "塗鴉卡名稱要 fixedSize(vertical)，不然英日文說明折兩行時名稱會被 List 擠小")
        XCTAssertFalse(code.contains("tokens"), "1.16 的卡不讀 StyleTokens")
        XCTAssertFalse(code.contains("inUseBadge"), "1.16 的卡沒有「使用中」膠囊")

        // 經典簡約的家長端：卡上只放名稱，沒有 emoji／說明（維持第 4 批的樣子）。
        let native = try slice(code, from: "if nativeChrome {", to: "} else {")
        XCTAssertTrue(native.contains("Text(style.displayName)"))
        XCTAssertFalse(native.contains("caption"))
        XCTAssertFalse(native.contains("emoji"))
        XCTAssertTrue(switcher.contains("private var nativeChrome: Bool { parentStyle == .classic }"),
                      "原生描邊的條件和 1.16 一樣是 parentStyle == .classic")

        // emoji／說明的內容：塗鴉與經典簡約沿用 1.16 ParentUIStyle
        XCTAssertEqual(VisualStyle.doodle.emoji, ParentUIStyle.doodle.emoji)
        XCTAssertEqual(VisualStyle.classic.emoji, ParentUIStyle.classic.emoji)
        XCTAssertEqual(VisualStyle.doodle.caption, ParentUIStyle.doodle.caption)
        XCTAssertEqual(VisualStyle.classic.caption, ParentUIStyle.classic.caption)
        XCTAssertEqual(Set(VisualStyle.allCases.map(\.emoji)).count, 4, "四種風格 emoji 不重複")
        XCTAssertEqual(Set(VisualStyle.allCases.map(\.caption)).count, 4, "四種風格說明不重複")
        for style in VisualStyle.allCases {
            XCTAssertFalse(style.caption.isEmpty)
            XCTAssertNotEqual(style.caption, style.displayName)
        }
    }

    /// 小孩的「只會改變你的畫面」：1.17 的卡放標題右側；塗鴉路（1.16 的卡）放卡片下方，不能不見。
    func testChildCaptionStaysVisibleOnTheDoodleCard() throws {
        func height(_ style: VisualStyle, caption: LocalizedStringKey?) throws -> Int {
            let view = VisualStyleSwitcher(caption: caption)
                .environment(\.visualStyle, style)
                .environment(\.doodleTheme, DoodleTheme.resolve(style: style, palette: .blue))
                .environment(\.styleTokens, StyleTokens.resolve(style: style, palette: .blue))
                .frame(width: 340)
            return try XCTUnwrap(RenderedPixels(view, scale: 1), "切換器渲染失敗（\(style)）").height
        }
        let withCaption = try height(.doodle, caption: "只會改變你的畫面")
        let withoutCaption = try height(.doodle, caption: nil)
        XCTAssertGreaterThan(withCaption, withoutCaption + 10,
                             "塗鴉路：caption 要多一行字在卡片下方（有 \(withCaption)、沒有 \(withoutCaption)）")
        // 對照：1.17 的卡把 caption 放標題右側，同一列、不增加高度。
        let styledWith = try height(.candy, caption: "只會改變你的畫面")
        let styledWithout = try height(.candy, caption: nil)
        XCTAssertLessThan(abs(styledWith - styledWithout), 6, "糖果：caption 在標題右側（有 \(styledWith)、沒有 \(styledWithout)）")
    }

    // MARK: - 4. 版面：四張 2×2、三張一列

    func testRowsLayout() throws {
        typealias S = VisualStyleSwitcher
        XCTAssertEqual(S.rows(for: VisualStyle.parentChoices), [[.doodle, .candy], [.storybook, .classic]], "家長四張 2×2")
        XCTAssertEqual(S.rows(for: VisualStyle.childChoices), [[.doodle, .candy, .storybook]], "小孩三張一列")
        XCTAssertEqual(S.rows(for: [.candy, .storybook]), [[.candy, .storybook]])
        XCTAssertEqual(S.rows(for: [.doodle, .candy, .storybook, .classic, .candy]),
                       [[.doodle, .candy], [.storybook, .classic], [.candy]], "奇數張時最後一列補空位")
        XCTAssertTrue(S.isCompact(choices: VisualStyle.childChoices), "一列三張才縮字級")
        XCTAssertFalse(S.isCompact(choices: VisualStyle.parentChoices), "2×2 的卡和兩張並排一樣寬，不縮")
        XCTAssertFalse(S.isCompact(choices: [.candy, .storybook]))

        // 兩條 body 的卡片容器都走 cardGrid，沒有直接的 HStack(ForEach(choices))。
        let switcher = codeOnly(try switcherSection())
        XCTAssertTrue(switcher.contains("cardGrid(spacing: compact ? 8 : 12, alignment: .center)"), "styled 用 cardGrid")
        XCTAssertTrue(switcher.contains("cardGrid(spacing: 12, alignment: .top)"), "legacy 用 cardGrid")
        XCTAssertFalse(switcher.contains("ForEach(choices)"), "不再直接把 choices 排成一列")
        XCTAssertTrue(switcher.contains("private var compact: Bool { Self.isCompact(choices: choices) }"))
        let grid = try slice(switcher, from: "private func cardGrid<Tile: View>(", to: "private var styledBody: some View {")
        XCTAssertTrue(grid.contains("let rows = Self.rows(for: choices)"))
        XCTAssertTrue(grid.contains("Color.clear.frame(maxWidth: .infinity)"), "奇數張補空位")
    }

    func testFourCardsRenderInTwoRows() throws {
        func height(_ choices: [VisualStyle], style: VisualStyle) throws -> Int {
            let view = VisualStyleSwitcher(choices: choices, title: "家長畫面風格", caption: nil, footnote: nil)
                .environment(\.visualStyle, style)
                .environment(\.doodleTheme, DoodleTheme.resolve(style: style, palette: .blue))
                .environment(\.styleTokens, StyleTokens.resolve(style: style, palette: .blue))
                .frame(width: 340)
            return try XCTUnwrap(RenderedPixels(view, scale: 1), "切換器渲染失敗（\(style)、\(choices.count) 張）").height
        }
        for style in [VisualStyle.doodle, .candy, .storybook] {
            let two = try height([.doodle, .candy], style: style)
            let three = try height(VisualStyle.childChoices, style: style)
            let four = try height(VisualStyle.parentChoices, style: style)
            XCTAssertLessThan(abs(three - two), 30, "\(style)：三張仍一列（兩張 \(two)、三張 \(three)）")
            XCTAssertGreaterThan(four, three + 70, "\(style)：四張 2×2 多一列卡（三張 \(three)、四張 \(four)）")
        }
    }

    // MARK: - 4b. iPad：切換風格時切換卡不能忽大忽小（1.17.1）

    /// 1.17.1 回報：iPad 切「家長畫面風格」畫面突然放大縮小。糖果貼紙／清爽繪本卡上的縮圖照卡寬
    /// 等比放大（`aspectRatio` 填滿卡寬；塗鴉縮圖用 `scaleEffect(fitScale)` 放大），iPad 的卡寬是手機的
    /// 兩三倍，縮圖長到約 200–390pt 高；手繪塗鴉／經典簡約的卡縮圖固定 50pt 高。來回切換時整塊卡片忽大忽小、
    /// 下面的設定列被推走。修法：B／C 縮圖寬度封頂在手機最寬的值之上（`styledPreviewMaxWidth`）。
    func testStyledSwitcherDoesNotGrowWithIPadWidth() throws {
        typealias S = VisualStyleSwitcher
        func height(_ style: VisualStyle, _ choices: [VisualStyle], width: CGFloat) throws -> Int {
            let view = VisualStyleSwitcher(choices: choices, title: "家長畫面風格", caption: nil, footnote: "只改變你自己的畫面")
                .environment(\.visualStyle, style)
                .environment(\.parentUIStyle, style.parentUIStyle)
                .environment(\.doodleTheme, DoodleTheme.resolve(style: style, palette: .pink))
                .environment(\.styleTokens, StyleTokens.resolve(style: style, palette: .pink))
                .frame(width: width)
            return try XCTUnwrap(RenderedPixels(view, scale: 1), "切換器渲染失敗（\(style)、\(width)pt）").height
        }
        // 設定頁「外觀」列的內容寬：6.3 吋 328、6.9 吋 366（手機只有直向）；iPad mini 直向約 600、
        // 11 吋直向約 700、橫向約 1100。
        let phoneWidths: [CGFloat] = [328, 366]
        let padWidths: [CGFloat] = [600, 700, 1100]

        // 手機完全不受封頂影響：6.9 吋 2×2 的縮圖寬 (366 − 12) / 2 − 16 = 161pt，碰不到上限，
        // 卡片仍照寬度等比長（6.9 吋比 6.3 吋高）。
        XCTAssertGreaterThanOrEqual(S.styledPreviewMaxWidth, (366 - 12) / 2 - 16, "手機最寬的縮圖不能被封頂")
        for style in [VisualStyle.candy, .storybook] {
            let phone = try phoneWidths.map { try height(style, VisualStyle.parentChoices, width: $0) }
            XCTAssertGreaterThan(phone[1], phone[0] + 10, "\(style)：手機寬度內縮圖照舊跟卡寬走（\(phone)）")

            // iPad：再寬，切換卡的高度都一樣（家長 2×2、小孩三張一列）。
            for choices in [VisualStyle.parentChoices, VisualStyle.childChoices] {
                let pad = try padWidths.map { try height(style, choices, width: $0) }
                XCTAssertLessThanOrEqual(pad.max()! - pad.min()!, 2,
                                         "\(style)／\(choices.count) 張：iPad 寬度下切換卡不能隨寬度長高（\(pad)）")
            }
        }

        // 切風格的高度落差：iPad 和 6.9 吋手機一樣（B／C 卡本來就比 1.16 的卡高，但不能在 iPad 被放大）。
        // 修正前（實測）塗鴉→糖果：11 吋直向 700pt 高出 395pt、橫向 1100pt 高出 687pt，6.9 吋手機只高 152pt。
        for width in padWidths {
            for style in [VisualStyle.candy, .storybook] {
                for legacy in [VisualStyle.doodle, .classic] {
                    let padJump = try height(style, VisualStyle.parentChoices, width: width)
                        - height(legacy, VisualStyle.parentChoices, width: width)
                    let phoneJump = try height(style, VisualStyle.parentChoices, width: 366)
                        - height(legacy, VisualStyle.parentChoices, width: 366)
                    XCTAssertLessThan(padJump, phoneJump + 60,
                                      "\(width)pt：\(legacy)→\(style) 的高度落差 \(padJump)pt，手機只有 \(phoneJump)pt")
                }
            }
        }

        // 原始碼守則：封頂掛在 B／C 卡的縮圖上（塗鴉路的 50pt 縮圖不動）。
        let tile = codeOnly(try slice(try switcherSection(), from: "private func tile(_ style: VisualStyle) -> some View {",
                                      to: "// MARK: 手繪塗鴉／經典簡約"))
        XCTAssertNotNil(tile.range(of: #"VisualStylePreview\(style: style, palette: manager\.palette\)\s*\.frame\(maxWidth: Self\.styledPreviewMaxWidth\)"#,
                                   options: .regularExpression),
                        "B／C 卡的縮圖要封頂寬度")
    }

    // MARK: - 5. 主題色卡（DoodlePaletteSwitcher 的 1.16 格子）

    /// 主題色卡的名稱不在字中間折行（WP-D 回報：日文 375pt 寬「グリー／ン」「パープ／ル」；設定頁的 List
    /// 列連 6.9 吋也會）。假名名稱改一行、放不下整體縮小（最多 0.8）；中文、英文照 1.16 不加限制——
    /// 加了連設定頁 List 估列高的那一輪也會變，375pt 中文設定頁主題色列上方的空白就跟著變。
    /// 測試跑 zh-Hant，所以直接拿日文名稱渲染名稱函數。
    func testLegacyPaletteNamesDoNotBreakMidWord() throws {
        typealias S = DoodlePaletteSwitcher
        for name in ["ピンク", "ブルー", "グリーン", "パープル"] {
            XCTAssertTrue(S.nameBreaksMidWord(name), "\(name)：假名字與字之間都能斷，要一行")
        }
        for name in ["粉紅", "藍色", "綠色", "紫色", "Pink", "Blue", "Green", "Purple"] {
            XCTAssertFalse(S.nameBreaksMidWord(name), "\(name)：照 1.16，不加限制")
        }

        func height<V: View>(_ view: V, width: CGFloat) throws -> Int {
            let framed = view
                .environment(\.visualStyle, .doodle)
                .environment(\.parentUIStyle, .doodle)
                .environment(\.doodleTheme, DoodleTheme.resolve(style: .doodle, palette: .blue))
                .frame(width: width)
            return try XCTUnwrap(RenderedPixels(framed, scale: 2), "名稱渲染失敗（\(width)pt）").height
        }
        let oneLine = try height(S.legacyName(emoji: "🌸", name: "粉紅"), width: 200)
        // 對照：1.16 的寫法在 52pt 會把「🌿 グリーン」斷到第二行。
        let unfixed = try height(Text(verbatim: "🌿 グリーン").parentFont(.doodleBody(13)).parentInk(), width: 52)
        XCTAssertGreaterThan(unfixed, oneLine + 10, "對照組：52pt 放不下，1.16 的寫法會折行（\(unfixed) vs 一行 \(oneLine)）")
        let fixed = try height(S.legacyName(emoji: "🌿", name: "グリーン"), width: 52)
        XCTAssertLessThanOrEqual(fixed, oneLine + 2, "假名名稱一行、縮字（\(fixed) vs 一行 \(oneLine)）")
        // 中文名稱沒有被強制成一行：窄到放不下時照 1.16 可以折。
        let zhNarrow = try height(S.legacyName(emoji: "🌸", name: "粉紅"), width: 24)
        XCTAssertGreaterThan(zhNarrow, oneLine + 10, "中文名稱照 1.16 不加一行限制（\(zhNarrow) vs 一行 \(oneLine)）")

        // 格子裡用的是這個名稱函數（1.16 的字型與顏色不變）。
        let tile = codeOnly(try slice(try source(), from: "private func tile(_ palette: DoodlePalette) -> some View {",
                                      to: "struct VisualStyleSwitcher: View {"))
        XCTAssertTrue(tile.contains("Self.legacyName(emoji: palette.emoji, name: palette.displayName)"))
        XCTAssertFalse(tile.contains("Text(\"\\(palette.emoji) \\(palette.displayName)\")"), "名稱不再直接寫在格子裡")
        XCTAssertNotNil(tile.range(of: #"Text\("\\\(emoji\) \\\(name\)"\)\s*\.parentFont\(\.doodleBody\(13\)\)\s*\.parentInk\(\)\s*\.lineLimit\(singleLine \? 1 : nil\)\s*\.minimumScaleFactor\(singleLine \? 0\.8 : 1\)\s*\.fixedSize\(horizontal: false, vertical: singleLine\)"#,
                                   options: .regularExpression),
                        "假名名稱：一行、最多縮到 0.8、高度固定；其他照 1.16")
    }

    /// 1.17.1 回報「主題顏色」排版怪：1.16 的四格是 74pt 固定寬＋間距 12（共 332pt）靠左排。
    /// 手機手繪塗鴉的卡內只剩約 291pt（6.3 吋）——整張卡被撐到 368pt、左右各凸出上方「家長畫面風格」卡約 20pt；
    /// iPad 的全寬卡則四格擠在左邊、右半空白（上方畫面風格卡是兩欄平分）。修正：四格等寬平分、間距 4。
    func testLegacyPaletteRowFitsPhoneAndSpreadsOnIPad() throws {
        func env<V: View>(_ view: V, _ style: VisualStyle) -> some View {
            view
                .environment(\.visualStyle, style)
                .environment(\.parentUIStyle, style.parentUIStyle)
                .environment(\.doodleTheme, DoodleTheme.resolve(style: style, palette: .pink))
                .environment(\.styleTokens, StyleTokens.resolve(style: style, palette: .pink))
        }
        /// 照 List 列給的寬度提議排版（不硬套 frame），回傳卡片實際寬度——排不下時卡片會比提議寬。
        func naturalWidth(_ style: VisualStyle, proposed: CGFloat) throws -> Int {
            let renderer = ImageRenderer(content: env(DoodlePaletteSwitcher(), style))
            renderer.proposedSize = ProposedViewSize(width: proposed, height: nil)
            renderer.scale = 1
            return try XCTUnwrap(renderer.cgImage, "主題色卡渲染失敗（\(style)、\(proposed)pt）").width
        }
        // 手機：4.7／5.4 吋約 300、6.3 吋 327（手繪塗鴉卡扣掉右側硬陰影 3pt 的列寬）、6.9 吋 366。
        for style in [VisualStyle.doodle, .classic] {
            for proposed in [CGFloat(300), 327, 366] {
                let width = try naturalWidth(style, proposed: proposed)
                XCTAssertLessThanOrEqual(width, Int(proposed) + 1,
                                         "\(style)：\(proposed)pt 的列放不下四格，卡片被撐到 \(width)pt、左右凸出上方的卡")
            }
        }

        // iPad：四格平分全寬，最右一格落在卡片右四分之一（1.16 的寫法四格擠在左邊 350pt 內）。
        // 用手繪塗鴉量：格子的墨框是深色，卡片內其餘是淺色紙與漸層。
        let ink = try XCTUnwrap(rgb(DoodleTheme.resolve(style: .doodle, palette: .pink).ink))
        for width in [CGFloat(700), 1100] {
            let pixels = try XCTUnwrap(RenderedPixels(env(DoodlePaletteSwitcher(), .doodle).frame(width: width), scale: 1),
                                       "主題色卡渲染失敗（\(width)pt）")
            XCTAssertEqual(pixels.width, Int(width))
            // 卡片四邊各 24pt 內是墨色卡框，不算。
            let inner = 24..<(pixels.width - 24)
            var rightmost = -1
            for y in 24..<(pixels.height - 24) {
                for x in inner.reversed() where x > rightmost {
                    if pixels.matches(x, y, tuple(ink), tolerance: 40) { rightmost = x; break }
                }
            }
            XCTAssertGreaterThan(rightmost, pixels.width * 3 / 4,
                                 "\(width)pt：最右一格的墨框在 x=\(rightmost)，四格沒有平分整張卡")
        }

        // 原始碼守則：等寬欄位、四格最窄 260pt。
        let tile = codeOnly(try slice(try source(), from: "private func tile(_ palette: DoodlePalette) -> some View {",
                                      to: "struct VisualStyleSwitcher: View {"))
        XCTAssertNotNil(tile.range(of: #"\.padding\(\.vertical, 6\)\s*\.frame\(maxWidth: \.infinity\)\s*\.contentShape\(Rectangle\(\)\)"#,
                                   options: .regularExpression), "四格各佔等寬一欄、整欄可點")
        XCTAssertTrue(codeOnly(try source()).contains("HStack(spacing: Self.legacyTileSpacing) {"))
        XCTAssertLessThanOrEqual(4 * 62 + 3 * DoodlePaletteSwitcher.legacyTileSpacing, 291, "6.3 吋手繪塗鴉的卡內放得下四格")
    }

    // MARK: - Helpers

    /// sRGB 0–255 三通道（陣列才能餵 XCTAssertEqual）。
    private func rgb(_ color: Color) -> [Int]? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return [Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())]
    }

    /// `RenderedPixels.matches` 要的 tuple。
    private func tuple(_ c: [Int]) -> (Int, Int, Int) { (c[0], c[1], c[2]) }

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source() throws -> String {
        let url = repoRoot().appendingPathComponent("KidHabitTracker/Views/Doodle/DoodlePaletteSwitcher.swift")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(url.path)")
        }
        return text
    }

    private func switcherSection() throws -> String {
        try slice(try source(), from: "struct VisualStyleSwitcher: View {", to: "struct VisualStylePreview: View {")
    }

    private func previewSection() throws -> String {
        try slice(try source(), from: "struct VisualStylePreview: View {", to: nil)
    }

    /// 去掉整行註解（`//`／`///` 開頭），只留程式碼。
    private func codeOnly(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// `start` 起（含）到下一個 `end`（不含）的文字；`end` 為 nil 就到檔尾。
    private func slice(_ text: String, from start: String, to end: String?) throws -> String {
        let s = try XCTUnwrap(text.range(of: start), "找不到「\(start)」")
        guard let end else { return String(text[s.lowerBound...]) }
        let e = try XCTUnwrap(text.range(of: end, range: s.upperBound..<text.endIndex), "找不到「\(end)」")
        return String(text[s.lowerBound..<e.lowerBound])
    }
}
