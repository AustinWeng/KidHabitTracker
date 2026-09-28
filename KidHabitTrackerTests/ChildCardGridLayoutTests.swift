import XCTest
@testable import KidHabitTracker

/// 1.17「誰在使用？」小孩卡片分排（Austin 2026-09-19 回報 3 個以上小孩被截掉）。
final class ChildCardGridLayoutTests: XCTestCase {
    // iPhone 17 Pro：402 − 左右 20 內距 × 2
    private let iPhoneWidth: CGFloat = 362
    // iPhone SE：375 − 40
    private let iPhoneSEWidth: CGFloat = 335
    // iPad Pro 13 直向：1032 − 40
    private let iPadWidth: CGFloat = 992

    func testOneAndTwoChildrenKeepSideBySideLayout() {
        let one = ChildCardGridLayout(count: 1, availableWidth: iPhoneWidth)
        XCTAssertEqual(one.rows, [0..<1])
        XCTAssertEqual(one.cardWidth ?? 0, iPhoneWidth, accuracy: 0.01)

        let two = ChildCardGridLayout(count: 2, availableWidth: iPhoneWidth)
        XCTAssertEqual(two.rows, [0..<2])
        XCTAssertEqual(two.cardWidth ?? 0, (iPhoneWidth - 16) / 2, accuracy: 0.01)
        XCTAssertEqual(two.ringSize, ChildCardGridLayout.fullRingSize)
    }

    func testThreeOrMoreChildrenWrapIntoRowsOfTwoOnIPhone() {
        XCTAssertEqual(ChildCardGridLayout(count: 3, availableWidth: iPhoneWidth).rows, [0..<2, 2..<3])
        XCTAssertEqual(ChildCardGridLayout(count: 4, availableWidth: iPhoneWidth).rows, [0..<2, 2..<4])
        XCTAssertEqual(ChildCardGridLayout(count: 5, availableWidth: iPhoneWidth).rows, [0..<2, 2..<4, 4..<5])
    }

    func testEveryCardStaysWideEnoughForItsRing() throws {
        for width in [iPhoneSEWidth, iPhoneWidth, iPadWidth] {
            for count in 1...7 {
                let layout = ChildCardGridLayout(count: count, availableWidth: width)
                let cardWidth = try XCTUnwrap(layout.cardWidth)
                XCTAssertGreaterThanOrEqual(cardWidth, ChildCardGridLayout.minCardWidth, "width \(width) count \(count)")
                // 星環加左右內距（14×2）不超出卡片
                XCTAssertLessThanOrEqual(layout.ringSize + 28, cardWidth, "width \(width) count \(count)")
                // 每個小孩剛好出現一次、依序
                XCTAssertEqual(layout.rows.flatMap { Array($0) }, Array(0..<count))
            }
        }
    }

    func testIPhoneSEShrinksTheRingInsteadOfClipping() {
        let layout = ChildCardGridLayout(count: 4, availableWidth: iPhoneSEWidth)
        XCTAssertEqual(layout.perRow, 2)
        XCTAssertLessThan(layout.ringSize, ChildCardGridLayout.fullRingSize)
        XCTAssertGreaterThanOrEqual(layout.ringSize, ChildCardGridLayout.minRingSize)
    }

    func testIPadFitsUpToFourPerRow() {
        XCTAssertEqual(ChildCardGridLayout(count: 4, availableWidth: iPadWidth).rows, [0..<4])
        XCTAssertEqual(ChildCardGridLayout(count: 5, availableWidth: iPadWidth).rows, [0..<4, 4..<5])
    }

    func testBeforeWidthIsMeasuredFallsBackToAtMostTwoPerRow() {
        let layout = ChildCardGridLayout(count: 4, availableWidth: 0)
        XCTAssertNil(layout.cardWidth)
        XCTAssertEqual(layout.rows, [0..<2, 2..<4])
    }

    func testNoChildren() {
        let layout = ChildCardGridLayout(count: 0, availableWidth: iPhoneWidth)
        XCTAssertTrue(layout.rows.isEmpty)
    }
}
