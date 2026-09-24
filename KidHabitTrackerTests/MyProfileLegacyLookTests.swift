import XCTest
import SwiftUI
@testable import KidHabitTracker

/// 1.17 塗鴉加回 WP-B：小孩端「我的」頁（MyProfileView）在手繪塗鴉／經典簡約走 1.16
/// （970e021）原樣的 `legacyBody`，糖果貼紙／清爽繪本走 `styledBody`；legacy 版也接上
/// 1.17 的行為修正（生日膠囊 44pt 命中區、等級圖示 storedSymbol、等級列合併朗讀），
/// 畫面風格卡放在 1.16 主題配色卡的位置。
///
/// 1. `bodyVariant(for:)`：doodle／classic → legacy，candy／storybook → styled；
///    `body` 真的用它分支（原始碼守則）。
/// 2. legacy 區塊是 1.16 的畫法：系統大標、80pt 頭像＋鉛筆徽章、五張 systemBackground
///    白卡、外層間距 24、徽章未獲得 .gray 0.3、`LegacyStatCard`；不碰 1.17 的
///    tokens／doodleCardStyle／pageHeader；styled 區塊維持 1.17 結構。
/// 3. legacy 區塊接上的行為修正，以及切換器的位置（約定之後、徽章之前）。
/// 4. `styleHitArea` 修飾器視覺中性：渲染尺寸與每個像素都和沒套時一樣。
@MainActor
final class MyProfileLegacyLookTests: XCTestCase {

    // MARK: - 1. 分支對應

    func testLegacyLookStylesUseLegacyBody() {
        XCTAssertEqual(MyProfileView.bodyVariant(for: .doodle), .legacy, "手繪塗鴉走 1.16 原樣")
        XCTAssertEqual(MyProfileView.bodyVariant(for: .classic), .legacy,
                       "經典簡約在 ParentTabView 之外也是 1.16 手繪（小孩端不會拿到，但規則要一致）")
        XCTAssertEqual(MyProfileView.bodyVariant(for: .candy), .styled)
        XCTAssertEqual(MyProfileView.bodyVariant(for: .storybook), .styled)
        for style in VisualStyle.allCases {
            XCTAssertEqual(MyProfileView.bodyVariant(for: style) == .legacy, style.isLegacyLook,
                           "\(style) 的分支必須跟 isLegacyLook 一致")
        }
    }

    func testBodyBranchesOnBodyVariant() throws {
        let text = try source()
        let body = try slice(text, from: "    var body: some View {", to: "    enum BodyVariant")
        XCTAssertTrue(body.contains("switch Self.bodyVariant(for: visualStyle)"), "body 用 bodyVariant 分支")
        XCTAssertNotNil(body.range(of: #"case \.legacy:\s*legacyBody"#, options: .regularExpression),
                        "legacy 分支接 legacyBody")
        XCTAssertNotNil(body.range(of: #"case \.styled:\s*styledBody"#, options: .regularExpression),
                        "styled 分支接 styledBody")
        XCTAssertTrue(text.contains("style.isLegacyLook ? .legacy : .styled"), "對應規則就是 isLegacyLook")
        XCTAssertFalse(text.contains("不保留 1.16 分支"), "檔頭註解不能再說「不保留 1.16 分支」")
    }

    // MARK: - 2. legacy 是 1.16 的畫法；styled 維持 1.17

    func testLegacyBodyKeeps116Layout() throws {
        let legacy = try legacySection()
        XCTAssertTrue(legacy.contains(".navigationTitle(\"我的\")"), "1.16 是系統大標")
        XCTAssertFalse(legacy.contains("navigationBarTitleDisplayMode(.inline)"), "1.16 不是 inline 標題")
        XCTAssertFalse(legacy.contains("pageHeader"), "1.16 沒有頁內大標與星星膠囊")
        XCTAssertFalse(legacy.contains("avatarRow"), "1.16 沒有換頭像列（頭像本身可點）")
        XCTAssertTrue(legacy.contains("VStack(spacing: 24) {"), "外層間距 24")
        XCTAssertTrue(legacy.contains("size: 80,"), "80pt 頭像")
        XCTAssertTrue(legacy.contains("Image(systemName: \"pencil.circle.fill\")"), "頭像右下鉛筆徽章")
        XCTAssertTrue(legacy.contains("Capsule().fill(Color(.systemBackground))"), "系統白底生日膠囊")
        XCTAssertEqual(occurrences(of: ".fill(Color(.systemBackground))", in: legacy), 5,
                       "生日膠囊＋本週總覽／等級／約定／徽章四張白卡（統計格在 LegacyStatCard）")
        XCTAssertEqual(occurrences(of: "RoundedRectangle(cornerRadius: 16)", in: legacy), 3, "等級／約定／徽章白卡圓角 16")
        XCTAssertTrue(legacy.contains("RoundedRectangle(cornerRadius: 14)"), "本週總覽白卡圓角 14")
        XCTAssertTrue(legacy.contains(".foregroundStyle(earned ? Color.appPrimary : .gray.opacity(0.3))"),
                      "徽章未獲得 .gray 0.3")
        XCTAssertEqual(occurrences(of: "LegacyStatCard(", in: legacy), 5, "五格統計都用 1.16 的統計格")
        XCTAssertNil(legacy.range(of: #"(?<!Legacy)StatCard\("#, options: .regularExpression),
                     "legacy 不用 1.17 重寫版的 StatCard")
        XCTAssertTrue(legacy.contains(".padding(.trailing, DoodleTokens.shadowOffset.width)"), "約定卡外留硬影空間（1.16）")
        XCTAssertTrue(legacy.contains("VStack(spacing: 14) {"), "約定卡間距 14（1.16）")
        XCTAssertTrue(legacy.contains(".modifier(chrome)"), "共用外殼（sheet／回選人頁）")
        for forbidden in ["tokens.", "doodleCardStyle", ".styleDisplay(", ".styleTitle(", ".styleBody(",
                          ".styleCaption(", ".styleHeadline(", ".styleNumber(", "StyleStar", "StarBadge",
                          "highlighterMark"] {
            XCTAssertFalse(legacy.contains(forbidden), "legacy 不碰 1.17 的 \(forbidden)")
        }

        let statCard = try slice(try source(), from: "struct LegacyStatCard: View {", to: nil)
        XCTAssertTrue(statCard.contains("RoundedRectangle(cornerRadius: 12)"))
        XCTAssertTrue(statCard.contains(".fill(Color(.systemBackground))"))
        XCTAssertTrue(statCard.contains(".shadow(color: .black.opacity(0.04), radius: 4, y: 2)"))
        XCTAssertTrue(statCard.contains(".font(.title2)"))
        XCTAssertTrue(statCard.contains(".padding(.vertical, 16)"))
        XCTAssertFalse(statCard.contains("tokens"), "1.16 統計格不讀 StyleTokens")
    }

    func testStyledBodyKeeps117Layout() throws {
        let styled = try slice(try source(), from: "private var styledBody: some View {",
                               to: "private var candy: Bool")
        XCTAssertTrue(styled.contains(".navigationBarTitleDisplayMode(.inline)"))
        XCTAssertTrue(styled.contains("pageHeader"))
        XCTAssertTrue(styled.contains("VStack(spacing: 14) {"))
        XCTAssertTrue(styled.contains("avatarRow"))
        XCTAssertTrue(styled.contains(".modifier(chrome)"))
        XCTAssertFalse(styled.contains("legacy"), "styled 不混進 legacy 區塊")
    }

    // MARK: - 3. legacy 接上的行為修正與切換器位置

    func testLegacyBodyCarriesBehaviourFixes() throws {
        let legacy = try legacySection()
        XCTAssertTrue(legacy.contains("Image(storedSymbol: child?.levelIcon ?? \"leaf\")"), "等級圖示走 storedSymbol")
        XCTAssertFalse(legacy.contains("Image(systemName: child?.levelIcon"), "1.16 的 Image(systemName:) 找不到符號會留白")
        XCTAssertTrue(legacy.contains(".accessibilityElement(children: .combine)"), "等級列合併朗讀")
        XCTAssertTrue(legacy.contains(".accessibilityHint(\"修改生日\")"))

        // 生日膠囊的命中區：在 Button label 內、接在 1.16 的膠囊描邊之後。
        let header = try slice(legacy, from: "private var legacyProfileHeader", to: "private var legacyWeeklySummaryCard")
        let stroke = try XCTUnwrap(header.range(of: "Capsule().stroke(Color.gray.opacity(0.2), lineWidth: 1)"))
        let hit = try XCTUnwrap(header.range(of: ".styleHitArea(11)"), "生日膠囊 44pt 命中區（視覺中性修飾器）")
        let plain = try XCTUnwrap(header.range(of: ".buttonStyle(.plain)", range: stroke.upperBound..<header.endIndex))
        XCTAssertLessThan(stroke.upperBound, hit.lowerBound)
        XCTAssertLessThan(hit.upperBound, plain.lowerBound, "命中區修飾器要在 label 內（buttonStyle 之前）")

        // 區塊順序照 1.16；切換器在約定之後、徽章之前，畫面風格卡在主題配色卡前面。
        let body = try slice(legacy, from: "private var legacyBody: some View {", to: "private var legacyProfileHeader")
        let order = ["legacyProfileHeader", "legacyWeeklySummaryCard", "legacyLevelSection", "legacyStatsSection",
                     "legacyAgreementSection", "VisualStyleSwitcher()", "DoodlePaletteSwitcher()", "legacyBadgesSection"]
        var positions: [String.Index] = []
        for name in order {
            positions.append(try XCTUnwrap(body.range(of: name), "legacyBody 少了 \(name)").lowerBound)
        }
        XCTAssertEqual(positions, positions.sorted(), "區塊順序：個人區、本週總覽、等級、統計、約定、切換器、徽章")
        XCTAssertNotNil(body.range(of: #"legacyAgreementSection\s*\.id\(Self\.agreementSectionAnchor\)"#,
                                   options: .regularExpression),
                        "今天頁跳約定區的錨點也在 legacy 路")
    }

    // MARK: - 4. 命中區修飾器視覺中性

    func testStyleHitAreaKeepsRenderedPixels() throws {
        let capsule = Text("8 歲 2 個月")
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white))
            .overlay(Capsule().stroke(Color.gray.opacity(0.2), lineWidth: 1))
        let plain = try XCTUnwrap(RenderedPixels(capsule, scale: 2))
        let padded = try XCTUnwrap(RenderedPixels(capsule.styleHitArea(11), scale: 2))
        XCTAssertEqual(plain.width, padded.width, "版面盒寬度不變")
        XCTAssertEqual(plain.height, padded.height, "版面盒高度不變")
        XCTAssertTrue(plain.samePixels(as: padded), "命中區修飾器不改任何像素")
    }

    // MARK: - Helpers

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source() throws -> String {
        let url = repoRoot().appendingPathComponent("KidHabitTracker/Views/Child/MyProfileView.swift")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(url.path)")
        }
        return text
    }

    private func legacySection() throws -> String {
        try slice(try source(), from: "// MARK: - 1.16 手繪塗鴉／經典簡約（legacyBody", to: "// MARK: - 兩條 body 共用的外殼")
    }

    /// `start` 起（含）到下一個 `end`（不含）的文字；`end` 為 nil 就到檔尾。
    private func slice(_ text: String, from start: String, to end: String?) throws -> String {
        let s = try XCTUnwrap(text.range(of: start), "找不到「\(start)」")
        guard let end else { return String(text[s.lowerBound...]) }
        let e = try XCTUnwrap(text.range(of: end, range: s.upperBound..<text.endIndex), "找不到「\(end)」")
        return String(text[s.lowerBound..<e.lowerBound])
    }

    private func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }
}
