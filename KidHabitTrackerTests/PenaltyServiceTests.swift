import XCTest
import SwiftData
@testable import KidHabitTracker

/// Unit tests for the 1.9 agreement (約定) star mechanics in PointsService:
/// deduction floor, daily cap math, earn-back clamping, revoke refunds, and
/// the "totalStarsEarned never moves" invariant. In-memory SwiftData store,
/// no CloudKit.
@MainActor
final class PenaltyServiceTests: XCTestCase {

    private func makeInMemoryContainer() throws -> ModelContainer {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    /// Family + one child with the given star balance.
    private func makeFixture(
        in context: ModelContext, currentStars: Int, totalEarned: Int
    ) -> (family: Family, child: UserProfile) {
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "face.smiling")
        child.currentStars = currentStars
        child.totalStarsEarned = totalEarned
        context.insert(child)
        return (family, child)
    }

    // MARK: applyPenalty — floor at zero, actual-deduction return value

    func testApplyPenaltyFloorsAtZeroAndReturnsActual() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let (_, child) = makeFixture(in: context, currentStars: 1, totalEarned: 120)

        // Asked for 3, balance has 1 → actually deducts 1, floor stays 0.
        let actual = PointsService.applyPenalty(child: child, stars: 3)
        XCTAssertEqual(actual, 1)
        XCTAssertEqual(child.currentStars, 0)
        // Level progress never regresses.
        XCTAssertEqual(child.totalStarsEarned, 120)
        // Real star mutation bumps the stars-group clock (B1).
        XCTAssertNotNil(child.starsUpdatedAt)

        // Empty balance → nothing to deduct, clock untouched by a no-op.
        let again = PointsService.applyPenalty(child: child, stars: 2)
        XCTAssertEqual(again, 0)
        XCTAssertEqual(child.currentStars, 0)
    }

    func testApplyPenaltyNormalDeduction() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let (_, child) = makeFixture(in: context, currentStars: 42, totalEarned: 127)

        let actual = PointsService.applyPenalty(child: child, stars: 2)
        XCTAssertEqual(actual, 2)
        XCTAssertEqual(child.currentStars, 40)
        XCTAssertEqual(child.totalStarsEarned, 127)
    }

    // MARK: Daily cap

    func testDailyCapCountsTodaysRecordsAcrossFamily() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let (family, child) = makeFixture(in: context, currentStars: 42, totalEarned: 127)
        let sibling = UserProfile(family: family, name: "沛沛", role: .child, avatarName: "star")
        sibling.currentStars = 18
        context.insert(sibling)
        family.dailyPenaltyCapEnabled = true
        family.dailyPenaltyCap = 5

        XCTAssertEqual(PointsService.todaysPenaltyTotal(for: family), 0)
        XCTAssertEqual(PointsService.remainingPenaltyAllowanceToday(for: family), 5)

        // Two records today (2 + 2, across both children) → 4 used, 1 left.
        context.insert(PenaltyRecord(child: child, reason: "沒收拾玩具", stars: 2))
        context.insert(PenaltyRecord(child: sibling, reason: "賴皮拖延", stars: 2))
        try context.save()
        XCTAssertEqual(PointsService.todaysPenaltyTotal(for: family), 4)
        XCTAssertEqual(PointsService.remainingPenaltyAllowanceToday(for: family), 1)

        // Yesterday's record does not count against today's cap.
        let old = PenaltyRecord(child: child, reason: "說謊", stars: 3)
        old.createdAt = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        context.insert(old)
        try context.save()
        XCTAssertEqual(PointsService.todaysPenaltyTotal(for: family), 4)

        // One more star today reaches the cap → nothing left.
        context.insert(PenaltyRecord(child: child, reason: "動手推人", stars: 1))
        try context.save()
        XCTAssertEqual(PointsService.remainingPenaltyAllowanceToday(for: family), 0)

        // Cap disabled → unlimited.
        family.dailyPenaltyCapEnabled = false
        XCTAssertEqual(PointsService.remainingPenaltyAllowanceToday(for: family), .max)
    }

    // MARK: redeemPenalty — clamped earn-back, idempotency

    func testRedeemNeverExceedsActualDeductionAndIsIdempotent() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let (_, child) = makeFixture(in: context, currentStars: 40, totalEarned: 127)
        let record = PenaltyRecord(child: child, reason: "沒收拾玩具", stars: 2)
        context.insert(record)

        // Earn-back configured higher (5) than the deduction (2) → clamped.
        let giveBack = PointsService.redeemPenalty(record: record, child: child, makeupPointValue: 5)
        XCTAssertEqual(giveBack, 2)
        XCTAssertEqual(child.currentStars, 42)
        XCTAssertEqual(record.statusEnum, .redeemed)
        XCTAssertEqual(record.redeemedStars, 2)
        // Earn-back restores balance; it is NOT new earning.
        XCTAssertEqual(child.totalStarsEarned, 127)

        // Second call (double-approve / sync race) is a no-op.
        let again = PointsService.redeemPenalty(record: record, child: child, makeupPointValue: 5)
        XCTAssertEqual(again, 0)
        XCTAssertEqual(child.currentStars, 42)
        XCTAssertEqual(record.redeemedStars, 2)
    }

    func testRedeemSmallerEarnBackLeavesRemainder() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let (_, child) = makeFixture(in: context, currentStars: 40, totalEarned: 127)
        let record = PenaltyRecord(child: child, reason: "說謊", stars: 3)
        context.insert(record)

        // Parent configured a partial earn-back (+1 of −3).
        let giveBack = PointsService.redeemPenalty(record: record, child: child, makeupPointValue: 1)
        XCTAssertEqual(giveBack, 1)
        XCTAssertEqual(child.currentStars, 41)
        XCTAssertEqual(record.redeemedStars, 1)
        XCTAssertEqual(record.remainingStars, 2)
        XCTAssertEqual(record.statusEnum, .redeemed)
    }

    // MARK: revokePenalty — net refund

    func testRevokeRefundsNetDeduction() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let (_, child) = makeFixture(in: context, currentStars: 40, totalEarned: 127)

        // Plain revoke: full actual deduction comes back.
        let record = PenaltyRecord(child: child, reason: "沒收拾玩具", stars: 2)
        context.insert(record)
        let refund = PointsService.revokePenalty(record: record, child: child)
        XCTAssertEqual(refund, 2)
        XCTAssertEqual(child.currentStars, 42)
        XCTAssertEqual(child.totalStarsEarned, 127)

        // Revoke AFTER redemption: stars already earned back → nothing more.
        let redeemedRecord = PenaltyRecord(child: child, reason: "賴皮拖延", stars: 2)
        redeemedRecord.redeemedStars = 2
        redeemedRecord.statusEnum = .redeemed
        context.insert(redeemedRecord)
        let refund2 = PointsService.revokePenalty(record: redeemedRecord, child: child)
        XCTAssertEqual(refund2, 0)
        XCTAssertEqual(child.currentStars, 42)
    }

    // MARK: totalStarsEarned invariant across the whole lifecycle

    func testTotalStarsEarnedNeverMovesThroughFullLifecycle() throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let (_, child) = makeFixture(in: context, currentStars: 10, totalEarned: 200)

        let actual = PointsService.applyPenalty(child: child, stars: 4)
        let record = PenaltyRecord(child: child, reason: "動手推人", stars: actual)
        context.insert(record)
        XCTAssertEqual(child.totalStarsEarned, 200)

        _ = PointsService.redeemPenalty(record: record, child: child, makeupPointValue: 4)
        XCTAssertEqual(child.totalStarsEarned, 200)
        XCTAssertEqual(child.currentStars, 10)   // −4 then +4

        let actual2 = PointsService.applyPenalty(child: child, stars: 3)
        let record2 = PenaltyRecord(child: child, reason: "說謊", stars: actual2)
        context.insert(record2)
        _ = PointsService.revokePenalty(record: record2, child: child)
        XCTAssertEqual(child.totalStarsEarned, 200)
        XCTAssertEqual(child.currentStars, 10)   // −3 then refund +3
    }
}
