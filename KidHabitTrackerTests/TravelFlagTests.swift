import XCTest
@testable import KidHabitTracker

/// 1.15 旅行回憶 — 國旗 emoji（TravelFlag，純函數）：
/// 合法兩碼 → regional indicator 對、大小寫不拘、空字串／非法長度／非字母 → nil。
final class TravelFlagTests: XCTestCase {

    func testTaiwanFlag() {
        XCTAssertEqual(TravelFlag.emoji(countryCode: "TW"), "🇹🇼")
    }

    func testJapanFlag() {
        XCTAssertEqual(TravelFlag.emoji(countryCode: "JP"), "🇯🇵")
    }

    func testLowercaseIsNormalized() {
        XCTAssertEqual(TravelFlag.emoji(countryCode: "jp"), "🇯🇵")
        XCTAssertEqual(TravelFlag.emoji(countryCode: "Tw"), "🇹🇼")
    }

    func testSurroundingWhitespaceIsTrimmed() {
        XCTAssertEqual(TravelFlag.emoji(countryCode: " TW "), "🇹🇼")
    }

    func testEmptyStringIsNil() {
        XCTAssertNil(TravelFlag.emoji(countryCode: ""))
        XCTAssertNil(TravelFlag.emoji(countryCode: "   "))
    }

    func testInvalidLengthIsNil() {
        XCTAssertNil(TravelFlag.emoji(countryCode: "J"))
        XCTAssertNil(TravelFlag.emoji(countryCode: "JPN"))
        XCTAssertNil(TravelFlag.emoji(countryCode: "TWJP"))
    }

    func testNonLetterIsNil() {
        XCTAssertNil(TravelFlag.emoji(countryCode: "1A"))
        XCTAssertNil(TravelFlag.emoji(countryCode: "T!"))
        XCTAssertNil(TravelFlag.emoji(countryCode: "台灣"))
    }

    func testFlagIsExactlyTwoRegionalIndicators() {
        let flag = TravelFlag.emoji(countryCode: "TW")
        XCTAssertEqual(flag?.unicodeScalars.count, 2)
        XCTAssertEqual(flag?.unicodeScalars.map(\.value), [0x1F1F9, 0x1F1FC])
    }
}
