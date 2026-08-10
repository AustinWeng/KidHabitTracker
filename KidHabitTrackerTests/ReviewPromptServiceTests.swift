import XCTest
@testable import KidHabitTracker

/// 1.12 評分請求計數邏輯：里程碑 5/25/60、同版本只提示一次。
final class ReviewPromptServiceTests: XCTestCase {

    private var defaults: UserDefaults!
    private let suiteName = "ReviewPromptServiceTests"

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suiteName)
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func approve(version: String = "1.12.0") -> Bool {
        ReviewPromptService.recordApprovalAndShouldPrompt(
            defaults: defaults, currentVersion: version
        )
    }

    func testPromptsExactlyAtMilestones() {
        var promptedAt: [Int] = []
        for n in 1...70 where approve(version: "v\(n)") {
            // 每次換版本，讓「同版本一次」的守門不干擾里程碑本身的驗證。
            promptedAt.append(n)
        }
        XCTAssertEqual(promptedAt, [5, 25, 60])
    }

    func testSameVersionPromptsOnlyOnce() {
        // 第 5 次：同版本第一次跨里程碑 → 提示。
        for _ in 1...4 { XCTAssertFalse(approve()) }
        XCTAssertTrue(approve())
        // 第 25 次：版本沒變 → 不再提示。
        for _ in 6...24 { XCTAssertFalse(approve()) }
        XCTAssertFalse(approve())
    }

    func testNewVersionAllowsNextMilestone() {
        for _ in 1...5 { _ = approve(version: "1.12.0") }
        // 升版後走到下一個里程碑（第 25 次）→ 再提示一次。
        for _ in 6...24 { XCTAssertFalse(approve(version: "1.13.0")) }
        XCTAssertTrue(approve(version: "1.13.0"))
    }

    func testCountPersistsInDefaults() {
        for _ in 1...3 { _ = approve() }
        XCTAssertEqual(defaults.integer(forKey: ReviewPromptService.approvalCountKey), 3)
        XCTAssertNil(defaults.string(forKey: ReviewPromptService.lastPromptVersionKey))
        for _ in 4...5 { _ = approve() }
        XCTAssertEqual(defaults.string(forKey: ReviewPromptService.lastPromptVersionKey), "1.12.0")
    }
}
