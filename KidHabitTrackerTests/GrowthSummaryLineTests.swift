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

    // MARK: - 大字級（1.17 獨立驗收必修）

    /// 會跟著系統字級放大的兩種字：經典簡約的次要說明（`.footnote`），以及日文介面兩種新風格的
    /// Zen Maru Gothic Bold 13（`Font.custom` 預設跟著 `.body` 放大）。
    /// 中英文的兩種新風格是固定點數的 SF Rounded，不跟字級放大。
    private func scalingFonts() throws -> [(name: String, font: Font)] {
        let zenMaru = DoodleFontFamily.zenMaruBold.rawValue
        XCTAssertTrue(DoodleFontFamily.isRegistered(zenMaru), "App 內附的 Zen Maru 要註冊得到")
        return [
            ("經典簡約 .footnote", ParentFontSpec.doodleBody(13).classicFont),
            ("日文 Zen Maru 13", .custom(zenMaru, size: 13)),
        ]
    }

    private func render<V: View>(_ view: V, width: CGFloat, font: Font,
                                 size: DynamicTypeSize) throws -> RenderedPixels {
        let sized = view
            .font(font)
            .foregroundStyle(Color.black)
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, size)
        return try XCTUnwrap(RenderedPixels(sized, scale: 2))
    }

    /// AX1–AX5、寬 150／190pt：數值和日期都完整畫出來。
    ///
    /// 量法：數值、日期各自單獨畫（同字型、同字級、同寬、不限行數）＝完整內容要佔的行。副標的行數
    /// 要等於兩者相加，最後一行的墨跡寬度要等於日期單獨畫時最後一行的寬度（沒有被換成「…」、
    /// 也沒有整段縮小）。原本的寫法（兩行版限兩行）寬 150pt 從 AX1 起、190pt 從 AX3 起只剩兩行，
    /// 日期被截掉。
    func testLargeTextNeverCutsTheDate() throws {
        let sizes: [DynamicTypeSize] = [
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5,
        ]
        for (name, font) in try scalingFonts() {
            for date in [date, "Sep 13, 2026"] {
                for width in [150, 190] as [CGFloat] {
                    for size in sizes {
                        let label = "\(name) \(size) 寬 \(Int(width))pt「\(date)」"
                        let pixels = try render(GrowthMeasurementSummaryText(values: values, date: date),
                                                width: width, font: font, size: size)
                        let valuesAlone = try render(Text(values), width: width, font: font, size: size)
                        let dateAlone = try render(Text(date), width: width, font: font, size: size)
                        let bands = pixels.inkBands()
                        let valueBands = valuesAlone.inkBands()
                        let dateBands = dateAlone.inkBands()
                        XCTAssertEqual(bands.count, valueBands.count + dateBands.count,
                                       "\(label)：\(bands.count) 行，完整內容要 \(valueBands.count)＋\(dateBands.count) 行")
                        guard let last = bands.last, let dateLast = dateBands.last else {
                            XCTFail("\(label)：沒有墨跡")
                            continue
                        }
                        let lastWidth = pixels.inkWidth(rows: last.top...last.bottom)
                        let dateLastWidth = dateAlone.inkWidth(rows: dateLast.top...dateLast.bottom)
                        XCTAssertEqual(Double(lastWidth), Double(dateLastWidth), accuracy: 3,
                                       "\(label)：最後一行 \(lastWidth)px，日期的最後一行 \(dateLastWidth)px")
                    }
                }
            }
        }
    }

    /// 預設字級：和這次修改前（兩行版限兩行）逐像素相同——iPhone 上本來就剛好兩行、iPad 一行，
    /// 商店截圖不用重拍。三種字（清爽繪本 SF Rounded、經典簡約 .footnote、日文 Zen Maru）、
    /// 中英日期、寬 150–600pt 都比。
    func testDefaultSizeRendersExactlyAsBefore() throws {
        /// 7bd7b6a 的寫法（只差在兩行版有 `.lineLimit(2)`）。兩行版和 App 一樣用 `String` 變數建
        /// `Text`（原樣顯示）；直接寫字串內插會變成 `LocalizedStringKey`，日文 Zen Maru 的字形寬度會不同。
        struct TwoLineLimited: View {
            let values: String
            let date: String
            var body: some View {
                let twoLines: String = "\(values)\n\(date)"
                ViewThatFits(in: .horizontal) {
                    Text(GrowthMeasurementSummaryText.oneLine(values: values, date: date))
                        .lineLimit(1)
                    Text(twoLines)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        let fonts: [(name: String, font: Font)] = [(name: "清爽繪本 SF Rounded 13", font: font)]
            + (try scalingFonts())
        for (name, font) in fonts {
            for date in [date, "Sep 13, 2026"] {
                for width in [150, 180, 190, 240, 600] as [CGFloat] {
                    let now = try render(GrowthMeasurementSummaryText(values: values, date: date),
                                         width: width, font: font, size: .large)
                    let before = try render(TwoLineLimited(values: values, date: date),
                                            width: width, font: font, size: .large)
                    XCTAssertTrue(now.samePixels(as: before),
                                  "\(name) 寬 \(Int(width))pt「\(date)」：預設字級的畫面變了")
                }
            }
        }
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
