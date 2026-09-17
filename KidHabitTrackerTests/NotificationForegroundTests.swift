import XCTest
import UIKit
import UserNotifications
@testable import KidHabitTracker

/// 1.14：app 在前景時本地通知也要顯示（willPresent 策略）＋ AppDelegate 有掛 delegate。
final class NotificationForegroundTests: XCTestCase {

    func testForegroundNotificationsAreShownAsBannerListSound() {
        for id in [NotificationService.dailyReminderId, "task-reviewed-x", "reward-x", "task-submitted-x"] {
            let options = NotificationService.foregroundPresentationOptions(for: id)
            XCTAssertTrue(options.contains(.banner), id)
            XCTAssertTrue(options.contains(.list), id)
            XCTAssertTrue(options.contains(.sound), id)
        }
    }

    @MainActor
    func testAppDelegateInstallsNotificationCenterDelegate() {
        let center = UNUserNotificationCenter.current()
        let previous = center.delegate
        defer { center.delegate = previous }
        let delegate = AppDelegate()
        XCTAssertTrue(delegate.application(UIApplication.shared, didFinishLaunchingWithOptions: nil))
        XCTAssertTrue(center.delegate === delegate)
    }
}
