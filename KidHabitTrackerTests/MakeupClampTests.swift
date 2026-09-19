import XCTest
import SwiftData
@testable import KidHabitTracker

/// 1.13：補救任務承諾的星數 clamp 到「實際扣掉」的數字——餘額 0 或已達每日
/// 上限時實扣 0，就不建立補救任務；今天頁卡、審核列、約定卡三處同一個數字。
@MainActor
final class MakeupClampTests: XCTestCase {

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

    func testMakeupEarnBackClampsToActualDeduction() {
        XCTAssertEqual(AgreementSheetView.makeupEarnBack(requested: 3, actualDeduction: 0), 0,
                       "餘額 0 → 沒有東西可以賺回 → 不建補救任務")
        XCTAssertEqual(AgreementSheetView.makeupEarnBack(requested: 3, actualDeduction: 1), 1)
        XCTAssertEqual(AgreementSheetView.makeupEarnBack(requested: 1, actualDeduction: 3), 1,
                       "家長自訂較小的賺回額度維持有效")
        XCTAssertEqual(AgreementSheetView.makeupEarnBack(requested: 3, actualDeduction: 3), 3)
        XCTAssertEqual(AgreementSheetView.makeupEarnBack(requested: -1, actualDeduction: 3), 0)
    }

    /// 承諾（卡片畫幾顆星）＝實際賺回：clamp 後的 pointValue 經 redeemPenalty
    /// 一定全額給回，不會出現「畫 3 顆、只給 0」。
    func testClampedPromiseIsFullyHonouredAtRedemption() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "figure.child")
        child.currentStars = 1
        context.insert(child)
        try context.save()

        // 家長要扣 3、只剩 1 → 實扣 1。
        let actual = PointsService.applyPenalty(child: child, stars: 3)
        XCTAssertEqual(actual, 1)
        let record = PenaltyRecord(child: child, reason: "說謊", stars: actual)
        let earnBack = AgreementSheetView.makeupEarnBack(requested: 3, actualDeduction: actual)
        let makeup = TaskInstance(makeupFor: child, title: "幫忙做家事", pointValue: earnBack, date: Date().startOfDay)
        record.makeupInstanceId = makeup.id
        context.insert(makeup)
        context.insert(record)
        try context.save()

        // 今天頁卡與審核列都畫 maxPoints 顆星＝1，約定卡 remainingStars＝1。
        XCTAssertEqual(makeup.maxPoints, 1)
        XCTAssertEqual(record.remainingStars, 1)
        let giveBack = PointsService.redeemPenalty(record: record, child: child, makeupPointValue: makeup.makeupPointValue)
        XCTAssertEqual(giveBack, makeup.maxPoints, "賺回的星數要等於卡片承諾的星數")
        XCTAssertEqual(child.currentStars, 1)
    }

    /// 實扣 0 的約定沒有補救任務：記錄仍在（理由透明），但不掛 makeupInstanceId。
    func testZeroDeductionRecordHasNoMakeup() throws {
        let container = try makeContainer()   // 必須留在區域變數，否則 context 失去 container 會 trap
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "figure.child")
        child.currentStars = 0
        context.insert(child)
        try context.save()

        let actual = PointsService.applyPenalty(child: child, stars: 3)
        XCTAssertEqual(actual, 0)
        let earnBack = AgreementSheetView.makeupEarnBack(requested: 3, actualDeduction: actual)
        XCTAssertEqual(earnBack, 0)
        let record = PenaltyRecord(child: child, reason: "說謊", stars: actual)
        if earnBack > 0 {
            record.makeupInstanceId = UUID()   // 不會走到這裡
        }
        context.insert(record)
        try context.save()
        XCTAssertNil(record.makeupInstanceId)
        XCTAssertFalse(record.hasPendingMakeup)
        XCTAssertTrue((child.makeupInstances ?? []).isEmpty)
    }
}
