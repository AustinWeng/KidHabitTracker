import XCTest
@testable import KidHabitTracker

/// 1.17.3 3a：指向已永久刪除小孩的成員事件，建立者以略過結案（`HeldEventResolution.permanentlyGone`）。
/// 設計：`DESIGN_sync_followups_2.md` 第 3 節 (c) 3a、(e) 單元。六個條件**全部**成立才算永久——這裡逐一做反例。
final class HeldEventResolutionTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let gone = UUID(uuidString: "DDDDDDDD-0000-0000-0000-000000000001")!
    private let alive = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let epoch = "ep-1"

    // MARK: - 正例

    /// 六個條件都成立：這個小孩的成員事件全部結案（扣星與退回一起），其他小孩的不收。
    func testAllSixConditionsHoldResolvesEveryMemberEventOfThatChild() {
        let e1 = memberEvent("adj:1", child: gone), e2 = memberEvent("adj:2", child: gone, delta: -2)
        let other = memberEvent("adj:3", child: UUID())
        XCTAssertEqual(resolve(held: [e1, e2, other]), [e1.id, e2.id])
    }

    /// 剛好 90 天也算（`deletedAt ≤ now − 90 天`）。
    func testExactlyNinetyDaysCounts() {
        let e = memberEvent("adj:1", child: gone)
        XCTAssertEqual(resolve(held: [e], tombstoneAge: 90), [e.id])
    }

    // MARK: - 反例：每個條件各一

    /// 條件 6：墓碑 89 天 → 還不算永久（成員裝置上可能還有沒按的兩段式卡片）。
    func testTombstoneYoungerThanNinetyDaysIsNotPermanent() {
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], tombstoneAge: 89), [])
    }

    /// 條件 6：沒有墓碑（被 180 天修剪掉、或從來沒有過——例如內容還沒合併的新小孩）→ 不結案。
    func testNoTombstoneIsNotPermanent() {
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], tombstoneAge: nil), [])
    }

    /// 條件 6：只有別種實體（範本）的墓碑剛好用同一個 id → 不算。
    func testNonProfileTombstoneDoesNotCount() {
        let snapshot = snapshot(children: [alive], tombstones: [
            FamilySnapshotData.TombstoneSnap(id: gone, kind: Tombstone.Kind.template.rawValue,
                                             deletedAt: t0.addingTimeInterval(-200 * 86_400))
        ])
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], snapshot: snapshot), [])
    }

    /// 條件 3：刪除紀錄還有他的 profile 紀錄（「最近刪除」還能復原）→ 不結案。
    func testDeletionLogEntryKeepsItOpen() {
        let log = [DeletionLogEntry(kind: Tombstone.Kind.profile.rawValue, entityId: gone.uuidString,
                                    deletedAt: t0.addingTimeInterval(-10 * 86_400))]
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], deletionLog: log), [])
        // 別種紀錄（夾到 0）不算 profile 紀錄。
        let clamped = [DeletionLogEntry(kind: DeletionLogEntry.starsClampedKind, entityId: gone.uuidString,
                                        deletedAt: t0.addingTimeInterval(-10 * 86_400))]
        XCTAssertEqual(resolve(held: [memberEvent("adj:2", child: gone)], deletionLog: clamped).count, 1)
    }

    /// 條件 2：parked（`PendingChildDeletions` ∪ vault 30 天內）→ 不結案（［保留］或 vault 復原就套用）。
    func testParkedChildIsNotPermanent() {
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], parked: [gone]), [])
    }

    /// 條件 2：在延遲清單（§5.4）→ 不結案。
    func testDelayedDeletionIsNotPermanent() {
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], heldTombstones: [gone]), [])
    }

    /// 條件 4：寫入之前記錄上的 `extStarsWritten` 有他（另一台建立者裝置 park 中、或 vault 續帶中）→ 不結案。
    func testStarsWrittenBeforeThisRoundKeepsItOpen() {
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], starsWrittenBefore: [gone]), [])
    }

    /// 條件 5：這一輪合併鏈上的成員快照有他（成員按過［保留］或還在用他）→ 不結案。
    func testMemberSnapshotStillHavingHimKeepsItOpen() {
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], memberSnapshotChildIds: [gone]), [])
    }

    /// 條件 1：合併後的匯出快照有他（防呆：ledger 不會把快照裡的小孩判 held，但純函式自己也要擋）。
    func testChildInTheSnapshotIsNotPermanent() {
        let snapshot = snapshot(children: [alive, gone], tombstones: [tombstone(gone, ageDays: 100)])
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], snapshot: snapshot), [])
    }

    /// 建立者自己的事件不收（照舊走 outbox 90 天過期）。
    func testCreatorEventsAreNotResolved() {
        let own = StarEvent.general(src: "adj:own", child: gone, dCur: 1, dTot: 1, ep: epoch,
                                    by: StarEvent.creatorAuthor, at: t0, now: t0)
        let member = memberEvent("adj:member", child: gone)
        XCTAssertEqual(resolve(held: [own, member]), [member.id])
    }

    /// 同一個小孩有多筆 profile 墓碑：看最新的一筆（刪除之後又復活、又刪掉）。
    func testNewestProfileTombstoneDecides() {
        let snapshot = snapshot(children: [alive], tombstones: [tombstone(gone, ageDays: 150), tombstone(gone, ageDays: 20)])
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], snapshot: snapshot), [])
    }

    // MARK: - 工具

    private func resolve(held: [StarEvent],
                         tombstoneAge: Double? = 91,
                         snapshot explicit: FamilySnapshotData? = nil,
                         parked: Set<UUID> = [],
                         heldTombstones: Set<UUID> = [],
                         deletionLog: [DeletionLogEntry] = [],
                         starsWrittenBefore: Set<UUID> = [],
                         memberSnapshotChildIds: Set<UUID> = []) -> Set<UUID> {
        let snapshot = explicit ?? self.snapshot(children: [alive],
                                                 tombstones: tombstoneAge.map { [tombstone(gone, ageDays: $0)] } ?? [])
        return HeldEventResolution.permanentlyGone(held: held, snapshot: snapshot, parked: parked,
                                                   heldTombstoneChildIds: heldTombstones, deletionLog: deletionLog,
                                                   starsWrittenBefore: starsWrittenBefore,
                                                   memberSnapshotChildIds: memberSnapshotChildIds, now: t0)
    }

    private func memberEvent(_ src: String, child: UUID, delta: Int = 1) -> StarEvent {
        StarEvent.general(src: src, child: child, dCur: delta, dTot: max(delta, 0), ep: epoch, by: "_m1", at: t0, now: t0)
    }

    private func tombstone(_ id: UUID, ageDays: Double) -> FamilySnapshotData.TombstoneSnap {
        FamilySnapshotData.TombstoneSnap(id: id, kind: Tombstone.Kind.profile.rawValue,
                                         deletedAt: t0.addingTimeInterval(-ageDays * 86_400))
    }

    private func snapshot(children: [UUID], tombstones: [FamilySnapshotData.TombstoneSnap]) -> FamilySnapshotData {
        let snaps = children.map { id in
            FamilySnapshotData.ChildSnap(
                id: id, name: "小孩", avatarName: "bear",
                currentStars: 5, totalStarsEarned: 5,
                currentStreak: 0, longestStreak: 0, assignments: [],
                updatedAt: t0, streakUpdatedAt: t0, starsUpdatedAt: t0,
                lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
                bonusHistory: nil, birthDate: nil, gender: nil, growthRecords: nil)
        }
        return FamilySnapshotData(
            version: 4, exportedAt: t0, familyName: "測試家庭",
            levelDefinitions: [], taskTemplates: [], rewards: [], children: snaps,
            tombstones: tombstones, instances: nil, redemptions: nil, achievements: nil, penalties: nil,
            penaltyCapEnabled: true, penaltyCap: 5, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil,
            travelOwnerRecordName: nil)
    }
}
