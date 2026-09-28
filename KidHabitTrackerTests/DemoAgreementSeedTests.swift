import XCTest
import SwiftData
@testable import KidHabitTracker

#if DEBUG
/// 1.17：商店截圖示範資料裡「今天建立」的約定，0 點到 1 點之間種資料也要落在今天。
///
/// 起因：進行中那筆約定的建立時間原本是「種資料當下減 1 小時」，0:00–0:59 種的會落到昨天；
/// 小孩今天頁只列今天建立的約定（`AgreementNoticeTracker.isCreatedToday`），「和爸媽的約定」卡
/// 就不見了（商店截圖 iPad 01 在 0 點後重拍時少了這張卡）。
///
/// 直接呼叫種示範約定的那一段（`DataSeeder.seedDemoAgreements`），把「現在」固定在台北時間
/// 2026-09-24 的幾個時刻；只動示範資料，新使用者的種子資料與正式資料不經過這裡。
@MainActor
final class DemoAgreementSeedTests: XCTestCase {

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        return try ModelContainer(for: schema,
                                  configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }

    private let taipei: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return calendar
    }()

    /// 台北時間 2026-09-24 hh:mm:ss。
    private func at(_ hour: Int, _ minute: Int, _ second: Int = 0) throws -> Date {
        try XCTUnwrap(taipei.date(from: DateComponents(
            year: 2026, month: 9, day: 24, hour: hour, minute: minute, second: second
        )))
    }

    private struct Seeded {
        let container: ModelContainer
        let active: PenaltyRecord
        let redeemed: PenaltyRecord
        let makeup: TaskInstance
    }

    /// 在「現在＝now」種一份示範約定。
    private func seed(now: Date) throws -> Seeded {
        let container = try makeContainer()
        let context = ModelContext(container)
        let family = Family(name: "家", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "star.fill")
        context.insert(child)
        DataSeeder.seedDemoAgreements(for: child, now: now, calendar: taipei, in: context)
        try context.save()

        let records = try context.fetch(FetchDescriptor<PenaltyRecord>())
        XCTAssertEqual(records.count, 2)
        let active = try XCTUnwrap(records.first { $0.statusEnum == .active })
        let redeemed = try XCTUnwrap(records.first { $0.statusEnum == .redeemed })
        let makeup = try XCTUnwrap(try context.fetch(FetchDescriptor<TaskInstance>()).first)
        XCTAssertEqual(active.makeupInstanceId, makeup.id)
        XCTAssertEqual(active.child?.id, child.id)
        return Seeded(container: container, active: active, redeemed: redeemed, makeup: makeup)
    }

    /// 0 點到 1 點之間種的：進行中的約定仍是「今天建立」（今天頁的約定卡照樣出現），
    /// 補救任務也是今天的；建立時間不晚於種資料的當下。
    func testAgreementSeededJustAfterMidnightIsStillToday() throws {
        for (hour, minute, second) in [(0, 0, 0), (0, 0, 1), (0, 12, 0), (0, 30, 0), (0, 59, 59)] {
            let now = try at(hour, minute, second)
            let seeded = try seed(now: now)
            let label = String(format: "%02d:%02d:%02d 種的", hour, minute, second)
            XCTAssertTrue(AgreementNoticeTracker.isCreatedToday(seeded.active.createdAt, now: now, calendar: taipei),
                          "\(label)約定建立在 \(seeded.active.createdAt)，今天頁看不到")
            XCTAssertEqual(seeded.active.createdAt, taipei.startOfDay(for: now), "\(label)：不早於今天 00:00")
            XCTAssertLessThanOrEqual(seeded.active.createdAt, now)
            XCTAssertTrue(taipei.isDate(seeded.makeup.date, inSameDayAs: now), "\(label)補救任務要是今天的")
        }
    }

    /// 1 點以後種的維持原本的「一小時前」（白天重拍的畫面不變）。
    func testAgreementSeededLaterInTheDayIsOneHourEarlier() throws {
        for (hour, minute) in [(1, 0), (1, 30), (9, 41), (23, 59)] {
            let now = try at(hour, minute)
            let seeded = try seed(now: now)
            XCTAssertEqual(seeded.active.createdAt, now.addingTimeInterval(-3600), "\(hour):\(minute) 種的")
            XCTAssertTrue(AgreementNoticeTracker.isCreatedToday(seeded.active.createdAt, now: now, calendar: taipei))
        }
    }

    /// 已賺回的那筆仍是 6 天前（「我的」頁歷史），不受影響。
    func testRedeemedAgreementStaysSixDaysAgo() throws {
        let now = try at(0, 30)
        let seeded = try seed(now: now)
        XCTAssertEqual(seeded.redeemed.createdAt, taipei.date(byAdding: .day, value: -6, to: now))
        XCTAssertFalse(AgreementNoticeTracker.isCreatedToday(seeded.redeemed.createdAt, now: now, calendar: taipei))
        XCTAssertEqual(seeded.redeemed.redeemedStars, 1)
    }

    /// 整份示範資料（`seedScreenshotDemoData`）也走同一段：阿倢有一筆今天建立的進行中約定。
    func testFullDemoDataHasTodaysAgreement() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        DataSeeder.seedScreenshotDemoData(in: context)
        try context.save()
        let records = try context.fetch(FetchDescriptor<PenaltyRecord>())
        let active = records.filter { $0.statusEnum == .active }
        XCTAssertEqual(active.count, 1)
        XCTAssertEqual(active.first?.child?.name, DataSeeder.demoElderChildName)
        XCTAssertTrue(active.allSatisfy { AgreementNoticeTracker.isCreatedToday($0.createdAt) })
    }
}
#endif
