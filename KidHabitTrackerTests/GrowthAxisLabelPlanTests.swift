import XCTest
@testable import KidHabitTracker

/// 1.17 B／C 成長曲線 X 軸標籤的取捨（`GrowthAxisLabelPlan`）。數字取自 iPhone 17 Pro 糖果貼紙
/// 實測：刻度間距 36.3pt、格線 x＝59.4 起、圖表加右側留白那一層寬 298pt。
final class GrowthAxisLabelPlanTests: XCTestCase {

    private let step: CGFloat = 36.33
    private let firstTick: CGFloat = 59.4
    private let rightEdge: CGFloat = 298

    /// 繁中 SF Rounded bold 11「7.2 歲」…「8.2 歲」的文字框寬（實測）。
    private let zhWidths: [CGFloat] = [30.3, 31.0, 30.7, 31.0, 32.7, 32.3]
    /// 英文「7.2 yrs」…「8.2 yrs」的文字框寬（實測）。
    private let enWidths: [CGFloat] = [36.6, 37.3, 37.0, 37.3, 39.0, 38.6]

    private func metrics(widths: [CGFloat], rightEdge: CGFloat? = nil) -> GrowthAxisLabelMetrics {
        var metrics = GrowthAxisLabelMetrics()
        for (index, width) in widths.enumerated() {
            metrics.values[index] = 7.2 + 0.2 * Double(index)
            metrics.naturalWidths[index] = width
            metrics.tickXs[index] = firstTick + step * CGFloat(index)
        }
        metrics.rightEdge = rightEdge ?? self.rightEdge
        return metrics
    }

    func testNoPlanUntilEveryTickIsMeasured() {
        XCTAssertNil(GrowthAxisLabelPlan.make(count: 6, metrics: GrowthAxisLabelMetrics()))

        var missingEdge = metrics(widths: zhWidths)
        missingEdge.rightEdge = nil
        XCTAssertNil(GrowthAxisLabelPlan.make(count: 6, metrics: missingEdge))

        var missingWidth = metrics(widths: zhWidths)
        missingWidth.naturalWidths[3] = nil
        XCTAssertNil(GrowthAxisLabelPlan.make(count: 6, metrics: missingWidth))

        var missingTick = metrics(widths: zhWidths)
        missingTick.tickXs[5] = nil
        XCTAssertNil(GrowthAxisLabelPlan.make(count: 6, metrics: missingTick))

        // 刻度變多、新的那個還沒量到：也要等。
        XCTAssertNil(GrowthAxisLabelPlan.make(count: 7, metrics: metrics(widths: zhWidths)))
    }

    /// 中文放得下：六個全標，最後一個照自然寬度（伸進右側留白，不再是「8.2…」）。
    func testLabelsThatFitAreAllShown() throws {
        let plan = try XCTUnwrap(GrowthAxisLabelPlan.make(count: 6, metrics: metrics(widths: zhWidths)))
        XCTAssertEqual(plan.visible, Set(0...5))
        for index in 0...5 {
            XCTAssertEqual(try XCTUnwrap(plan.widths[index]), zhWidths[index] + GrowthAxisLabelPlan.slack, accuracy: 0.001)
        }
    }

    /// 英文放不下：隔一個標（0、2、4），最後一個一定標；4 和最後一個相撞，讓位。
    func testLabelsThatDoNotFitShowEveryOtherTickAndAlwaysTheLast() throws {
        let plan = try XCTUnwrap(GrowthAxisLabelPlan.make(count: 6, metrics: metrics(widths: enWidths)))
        XCTAssertEqual(plan.visible, [0, 2, 5])
        // 每個要標的標籤都拿到自然寬度——不縮、不截。
        XCTAssertEqual(try XCTUnwrap(plan.widths[0]), enWidths[0] + GrowthAxisLabelPlan.slack, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(plan.widths[2]), enWidths[2] + GrowthAxisLabelPlan.slack, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(plan.widths[5]), enWidths[5] + GrowthAxisLabelPlan.slack, accuracy: 0.001)
        XCTAssertNil(plan.widths[4])
        // 標出來的標籤彼此不撞：前一個的右緣＋最小間距 ≤ 下一個的左緣。
        let shown = plan.visible.sorted()
        for (a, b) in zip(shown, shown.dropFirst()) {
            let start = { (index: Int) in self.firstTick + self.step * CGFloat(index) }
            XCTAssertLessThanOrEqual(start(a) + plan.widths[a]! + GrowthAxisLabelPlan.minimumGap - GrowthAxisLabelPlan.slack,
                                     start(b) + 0.001)
        }
    }

    /// 刻度數是奇數時，隔一個剛好落在最後一個上：倒數第二個（隔兩格）不撞，不必讓位。
    func testSecondToLastStaysWhenItDoesNotCollide() throws {
        let plan = try XCTUnwrap(GrowthAxisLabelPlan.make(count: 5, metrics: metrics(widths: Array(enWidths.prefix(5)))))
        XCTAssertEqual(plan.visible, [0, 2, 4])
    }

    /// 決定依據是量到的寬度，不是語言：同樣是英文，刻度間距夠寬就全標。
    func testDecisionFollowsMeasuredWidthNotLanguage() throws {
        var wide = GrowthAxisLabelMetrics()
        for (index, width) in enWidths.enumerated() {
            wide.naturalWidths[index] = width
            wide.tickXs[index] = firstTick + 45 * CGFloat(index)
        }
        wide.rightEdge = firstTick + 45 * 5 + 60
        let plan = try XCTUnwrap(GrowthAxisLabelPlan.make(count: 6, metrics: wide))
        XCTAssertEqual(plan.visible, Set(0...5))
    }

    /// 最後一道防線：右緣太近時，最後一個標籤只拿到剩下的寬度（畫面上由 minimumScaleFactor 縮字）。
    func testLastLabelGetsOnlyTheRoomLeftBeforeTheEdge() throws {
        let lastTick = firstTick + step * 5
        let tightEdge = lastTick + GrowthAxisLabelPlan.labelInset + 30 + GrowthAxisLabelPlan.edgeMargin
        let plan = try XCTUnwrap(GrowthAxisLabelPlan.make(count: 6, metrics: metrics(widths: zhWidths, rightEdge: tightEdge)))
        // 隔開不會讓最後一個多出空間，所以照樣全標。
        XCTAssertEqual(plan.visible, Set(0...5))
        XCTAssertEqual(try XCTUnwrap(plan.widths[5]), 30, accuracy: 0.001)
        // 30 / 32.8 ≈ 0.91：縮字還在 70% 以內，不會被截。
        XCTAssertGreaterThanOrEqual(30 / (zhWidths[5] + GrowthAxisLabelPlan.slack), 0.7)
    }

    func testSingleTickIsAlwaysShown() throws {
        let plan = try XCTUnwrap(GrowthAxisLabelPlan.make(count: 1, metrics: metrics(widths: [38.6])))
        XCTAssertEqual(plan.visible, [0])
        XCTAssertEqual(try XCTUnwrap(plan.widths[0]), 38.6 + GrowthAxisLabelPlan.slack, accuracy: 0.001)
    }
}
