import XCTest
import SwiftUI
@testable import KidHabitTracker

/// 1.17：清爽繪本的旅行地點卡，暖灰色帶跟著標題列的高度（`StyleHeaderBand`），
/// 區塊標題不再壓在色帶下緣。
///
/// 起因：家長頁背景的色帶固定 136pt（`StyleBackdrop.Band.parent`）。地點卡是沒有導覽列的 sheet，
/// 標題列（回憶章 88pt）＋上方 14pt 內距之後，「當時」剛好從 121pt 開始，被 136pt 的下緣切過
/// （商店截圖 03 的六張）。
///
/// 用 `ImageRenderer` 畫一張縮小版的地點卡（背景＋標題列＋區塊標題）量色帶下緣與標題位置。
@MainActor
final class StyleHeaderBandTests: XCTestCase {

    /// 清爽繪本 `warmGray` #F6F3EE。
    private let warmGray = (0xF6, 0xF3, 0xEE)
    private let width: CGFloat = 390
    private let topPadding: CGFloat = 14
    private let spacing: CGFloat = 15

    @ViewBuilder
    private func header(height: CGFloat, contentBand: Bool) -> some View {
        let stand = Color.clear.frame(height: height)
        if contentBand {
            stand.modifier(StyleHeaderBand(horizontalBleed: 20))
        } else {
            stand
        }
    }

    /// 縮小版的地點卡：`contentBand` true＝這次的修法；false＝原本（背景固定 136pt 色帶）。
    private func sheet(headerHeight: CGFloat, contentBand: Bool,
                       style: VisualStyle = .storybook, parentStyle: ParentUIStyle = .doodle) -> some View {
        ZStack(alignment: .top) {
            DoodlePaperBackground(showsBand: !contentBand)
            VStack(alignment: .leading, spacing: spacing) {
                header(height: headerHeight, contentBand: contentBand)
                Text("當時")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.black)
            }
            .padding(.horizontal, 20)
            .padding(.top, topPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: width, height: 420)
        .environment(\.visualStyle, style)
        .environment(\.parentUIStyle, parentStyle)
        .environment(\.styleTokens, StyleTokens.resolve(style: style, palette: .pink))
    }

    private func render(_ view: some View) throws -> RenderedPixels {
        try XCTUnwrap(RenderedPixels(view, scale: 1))
    }

    /// 畫面中線上，最後一列暖灰的下一列（＝色帶下緣，pt）。沒有暖灰回傳 nil。
    private func bandBottom(_ pixels: RenderedPixels) -> Int? {
        let x = pixels.width / 2
        var last: Int?
        for y in 0..<pixels.height where pixels.matches(x, y, warmGray) {
            last = y
        }
        return last.map { $0 + 1 }
    }

    /// 區塊標題的墨跡上下緣（x 20–80 之間的深色像素）。
    private func titleInkRows(_ pixels: RenderedPixels, below minY: Int) -> ClosedRange<Int>? {
        var top: Int?, bottom: Int?
        for y in minY..<pixels.height {
            let dark = (20..<80).contains { x in
                let p = pixels.rgba(x, y)
                return p.r + p.g + p.b < 300
            }
            if dark {
                if top == nil { top = y }
                bottom = y
            }
        }
        guard let top, let bottom else { return nil }
        return top...bottom
    }

    func testBandFollowsTheHeaderHeight() throws {
        for headerHeight in [92, 140] as [CGFloat] {
            let pixels = try render(sheet(headerHeight: headerHeight, contentBand: true))
            let expected = Int(topPadding + headerHeight + 16)
            XCTAssertEqual(bandBottom(pixels), expected, "標題列 \(headerHeight)pt 時色帶下緣")
        }
    }

    func testSectionTitleSitsBelowTheBand() throws {
        for headerHeight in [92, 140] as [CGFloat] {
            let pixels = try render(sheet(headerHeight: headerHeight, contentBand: true))
            let band = try XCTUnwrap(bandBottom(pixels))
            let title = try XCTUnwrap(titleInkRows(pixels, below: Int(topPadding)))
            XCTAssertGreaterThanOrEqual(title.lowerBound, band + 10,
                                        "標題列 \(headerHeight)pt：「當時」\(title) 要在色帶下緣 \(band) 之下")
        }
    }

    /// 負向對照：原本背景固定 136pt 的色帶。標題列 100pt（地名兩行）時「當時」的墨跡跨過色帶
    /// 下緣；92pt（商店截圖 03 的回憶章高度）時整個字貼在色帶下緣裡面、沒有留白；標題列再高，
    /// 色帶也不會跟著變高。
    func testFixedBackdropBandCutsThroughTheSectionTitle() throws {
        let pixels = try render(sheet(headerHeight: 100, contentBand: false))
        let band = try XCTUnwrap(bandBottom(pixels))
        XCTAssertEqual(band, Int(StyleBackdrop.Band.parent.height))
        let title = try XCTUnwrap(titleInkRows(pixels, below: Int(topPadding)))
        XCTAssertTrue(title.lowerBound < band && band <= title.upperBound,
                      "「當時」\(title) 應該跨過色帶下緣 \(band)")

        let snug = try render(sheet(headerHeight: 92, contentBand: false))
        let snugTitle = try XCTUnwrap(titleInkRows(snug, below: Int(topPadding)))
        XCTAssertLessThan(snugTitle.lowerBound, band, "「當時」\(snugTitle) 從色帶裡面開始")
        XCTAssertLessThan(band - snugTitle.upperBound, 10, "「當時」\(snugTitle) 貼著色帶下緣 \(band)")

        let taller = try render(sheet(headerHeight: 140, contentBand: false))
        XCTAssertEqual(bandBottom(taller), Int(StyleBackdrop.Band.parent.height))
    }

    /// 只有清爽繪本（家長端非經典簡約）才由內容畫色帶；糖果貼紙沒有色帶，手繪塗鴉與經典簡約
    /// 兩條路不變。
    func testOnlyStorybookDrawsTheContentBand() throws {
        XCTAssertTrue(StyleHeaderBand.isActive(parentStyle: .doodle, visualStyle: .storybook))
        XCTAssertFalse(StyleHeaderBand.isActive(parentStyle: .doodle, visualStyle: .candy))
        XCTAssertFalse(StyleHeaderBand.isActive(parentStyle: .doodle, visualStyle: .classic))
        XCTAssertFalse(StyleHeaderBand.isActive(parentStyle: .doodle, visualStyle: .doodle), "手繪塗鴉沒有色帶")
        XCTAssertFalse(StyleHeaderBand.isActive(parentStyle: .classic, visualStyle: .storybook))
        XCTAssertFalse(StyleHeaderBand.isActive(parentStyle: .classic, visualStyle: .classic))
        XCTAssertFalse(StyleHeaderBand.isActive(parentStyle: .classic, visualStyle: .doodle))
        XCTAssertEqual(VisualStyle.allCases.filter { StyleHeaderBand.isActive(parentStyle: .doodle, visualStyle: $0) },
                       [.storybook])

        let candy = try render(sheet(headerHeight: 92, contentBand: true, style: .candy))
        XCTAssertNil(bandBottom(candy), "糖果貼紙不畫暖灰色帶")
        let classic = try render(sheet(headerHeight: 92, contentBand: true, style: .classic, parentStyle: .classic))
        XCTAssertNil(bandBottom(classic), "經典簡約不畫暖灰色帶")
    }
}
