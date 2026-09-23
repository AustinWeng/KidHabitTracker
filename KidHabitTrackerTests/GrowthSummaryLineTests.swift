import XCTest
import SwiftUI
@testable import KidHabitTracker

/// 1.17：家長總覽「成長紀錄」列的副標（`GrowthMeasurementSummaryText`）不從日期中間斷行。
///
/// 起因：整句「127.9 cm・26.5 kg（2026年9月13日）」原本是一個會自動換行的 Text，中日文每個字
/// 之間都能斷行；6.9 吋 iPhone 放不下，商店截圖 08 斷成「2026年9」「月13日)」。改成一行放得下
/// 就一行，放不下時日期整段移到第二行。
///
/// 用 `ImageRenderer` 畫出來量：幾行字、最後一行的墨跡寬度和「整段日期單獨畫」一樣寬。
/// 字型固定用清爽繪本的次要說明（SF Rounded bold 13；中文落到 PingFang TC），和畫面一致。
@MainActor
final class GrowthSummaryLineTests: XCTestCase {

    private let values = "127.9 cm・26.5 kg"
    private let date = "2026年9月13日"
    private let font = Font.system(size: 13, weight: .bold, design: .rounded)
    /// 6.9 吋 iPhone 家長總覽成長列副標實際拿到的寬度約 190pt；這裡取 180，iPhone 17 Pro 更窄。
    private let narrowWidth: CGFloat = 180

    private func render<V: View>(_ view: V, width: CGFloat) throws -> RenderedPixels {
        let sized = view
            .font(font)
            .foregroundStyle(Color.black)
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        return try XCTUnwrap(RenderedPixels(sized, scale: 2))
    }

    /// 日期單獨畫一行時的墨跡寬度（像素）。
    private func dateInkWidth() throws -> Int {
        let pixels = try render(Text(date).lineLimit(1).fixedSize(), width: 400)
        let bands = pixels.inkBands()
        XCTAssertEqual(bands.count, 1)
        return pixels.inkWidth(rows: bands[0].top...bands[0].bottom)
    }

    func testOneLineWhenItFits() throws {
        let pixels = try render(GrowthMeasurementSummaryText(values: values, date: date), width: 600)
        XCTAssertEqual(pixels.inkBands().count, 1, "寬度夠時維持原本的一行")
    }

    func testDateMovesWholeToSecondLineWhenNarrow() throws {
        let pixels = try render(GrowthMeasurementSummaryText(values: values, date: date), width: narrowWidth)
        let bands = pixels.inkBands()
        XCTAssertEqual(bands.count, 2, "放不下時是兩行：數值一行、日期一行")
        guard bands.count == 2 else { return }
        let lastLine = pixels.inkWidth(rows: bands[1].top...bands[1].bottom)
        let wholeDate = try dateInkWidth()
        // 第二行就是完整的日期（縮字只在極窄寬度才會發生，這裡不該縮）。
        XCTAssertEqual(Double(lastLine), Double(wholeDate), accuracy: 3,
                       "第二行 \(lastLine)px，完整日期 \(wholeDate)px")
    }

    /// 負向對照：原本的寫法（整句一個 Text、不限行數）在同樣寬度下也是兩行，
    /// 但第二行只剩日期的後半段——比完整日期窄得多。
    func testOldSingleTextSplitsInsideTheDate() throws {
        let old = Text(GrowthMeasurementSummaryText.oneLine(values: values, date: date))
        let pixels = try render(old, width: narrowWidth)
        let bands = pixels.inkBands()
        XCTAssertEqual(bands.count, 2)
        guard bands.count == 2 else { return }
        let lastLine = pixels.inkWidth(rows: bands[1].top...bands[1].bottom)
        let wholeDate = try dateInkWidth()
        XCTAssertLessThan(lastLine, wholeDate - 20, "舊寫法的第二行應該只有日期的一部分")
    }

    /// 兩行版和原本自動斷成兩行的高度相同：成長紀錄卡的列高不變，下面的卡片不會位移
    /// （經典簡約的總覽除了這兩列的字，其他像素都和修改前相同）。
    /// 負向對照：數值、日期各放一個 Text 疊起來（VStack），高度就和原本不同。
    func testTwoLineHeightMatchesTheOldWrappedText() throws {
        let old = try render(Text(GrowthMeasurementSummaryText.oneLine(values: values, date: date)),
                             width: narrowWidth)
        let new = try render(GrowthMeasurementSummaryText(values: values, date: date), width: narrowWidth)
        XCTAssertEqual(new.height, old.height)

        let stacked = VStack(alignment: .leading, spacing: 0) {
            Text(values).lineLimit(1)
            Text(date).lineLimit(1)
        }
        XCTAssertNotEqual(try render(stacked, width: narrowWidth).height, old.height)
    }

    /// 一行版的字串和 1.16 起的格式相同（同一個 String Catalog key「%@（%@）」）。
    func testOneLineTextKeepsTheShippedFormat() {
        let expected = String(localized: "\(values)（\(date)）")
        XCTAssertEqual(GrowthMeasurementSummaryText.oneLine(values: values, date: date), expected)
        XCTAssertEqual(GrowthMeasurementSummaryText(values: values, date: date).oneLine, expected)
    }

    /// 數值與日期從同一筆紀錄組出來；缺的值寫「身高 —」「體重 —」。
    func testPartsComeFromOneRecord() {
        let day = Date(timeIntervalSince1970: 1_789_000_000)
        let full = GrowthRecord(child: nil, date: day, heightCm: 127.9, weightKg: 26.5)
        let parts = GrowthMeasurementSummaryText.parts(for: full)
        XCTAssertEqual(parts.values, "127.9 cm・26.5 kg")
        XCTAssertEqual(parts.date, day.formatted(date: .abbreviated, time: .omitted))

        let heightOnly = GrowthRecord(child: nil, date: day, heightCm: 120.0)
        XCTAssertEqual(GrowthMeasurementSummaryText.parts(for: heightOnly).values,
                       "120.0 cm・" + String(localized: "體重 —"))
    }
}
