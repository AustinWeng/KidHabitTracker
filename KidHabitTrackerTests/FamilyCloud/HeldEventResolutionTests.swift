import XCTest
@testable import KidHabitTracker

/// 1.17.3 3a：指向已永久刪除小孩的成員事件，建立者以略過結案（`HeldEventResolution.permanentlyGone`）。
/// 設計：`DESIGN_sync_followups_2.md` 第 3 節 (c) 3a、(e) 單元。七個條件**全部**成立才算永久——這裡逐一做反例
/// （第 7 條是審查 P3-2 補的：held 事件的 `at` 晚於墓碑＝刪除之後還有人在用他）。
/// 事件預設記在 120 天前（早於預設 91 天的墓碑），其他條件的測試不受第 7 條影響。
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
                                    by: StarEvent.creatorAuthor, at: beforeTombstone, now: t0)
        let member = memberEvent("adj:member", child: gone)
        XCTAssertEqual(resolve(held: [own, member]), [member.id])
    }

    /// 同一個小孩有多筆 profile 墓碑：看最新的一筆（刪除之後又復活、又刪掉）。
    func testNewestProfileTombstoneDecides() {
        let snapshot = snapshot(children: [alive], tombstones: [tombstone(gone, ageDays: 150), tombstone(gone, ageDays: 20)])
        XCTAssertEqual(resolve(held: [memberEvent("adj:1", child: gone)], snapshot: snapshot), [])
    }

    // MARK: - 條件 7（審查 P3-2）：刪除之後還有人替他記星星

    /// 成員按了［保留］、但他的內容這一輪沒進合併鏈（記錄塞滿而內容延後、或超過 60 天沒更新）：他在［保留］之後記的星星
    /// 送上了記錄、這一輪 held——`at` 晚於墓碑，**整個小孩**都不結案（連刪除之前的那幾筆也不結案）。
    func testHeldEventRecordedAfterTheTombstoneKeepsTheWholeChildOpen() {
        let old = memberEvent("adj:before", child: gone)
        let afterKeep = memberEvent("adj:after-keep", child: gone, at: t0.addingTimeInterval(-10 * 86_400))
        XCTAssertEqual(resolve(held: [old, afterKeep]), [], "墓碑 91 天前、這一筆是 10 天前記的 → 還有人在用他")
        XCTAssertEqual(resolve(held: [old]), [old.id], "對照：沒有晚於墓碑的事件 → 照常結案")
    }

    /// 晚於墓碑的那一筆是建立者自己的（不分作者，多擋只是不結案）→ 不結案。
    func testLateCreatorEventAlsoKeepsItOpen() {
        let member = memberEvent("adj:member", child: gone)
        let lateOwn = StarEvent.general(src: "adj:own-late", child: gone, dCur: 1, dTot: 1, ep: epoch,
                                        by: StarEvent.creatorAuthor, at: t0.addingTimeInterval(-5 * 86_400), now: t0)
        XCTAssertEqual(resolve(held: [member, lateOwn]), [])
    }

    /// 剛好等於墓碑時間不算「晚於」；別的小孩晚於墓碑的事件不影響這個小孩。
    func testOnlyEventsOfThatChildStrictlyAfterTheTombstoneCount() {
        let atTombstone = memberEvent("adj:same-second", child: gone, at: t0.addingTimeInterval(-91 * 86_400))
        let otherChildLate = memberEvent("adj:other", child: UUID(), at: t0)
        XCTAssertEqual(resolve(held: [atTombstone, otherChildLate]), [atTombstone.id])
    }

    /// 看的是**最新**的 profile 墓碑：刪除、［保留］復活之後又被刪掉——第一次刪除之後、第二次刪除之前記的事件不擋（它們早於
    /// 最新的墓碑），第二次刪除之後記的才擋。
    func testLateEventIsMeasuredAgainstTheNewestTombstone() {
        let snapshot = snapshot(children: [alive], tombstones: [tombstone(gone, ageDays: 200), tombstone(gone, ageDays: 100)])
        let between = memberEvent("adj:between", child: gone, at: t0.addingTimeInterval(-150 * 86_400))
        XCTAssertEqual(resolve(held: [between], snapshot: snapshot), [between.id], "第二次刪除之前記的 → 照常結案")
        let afterSecond = memberEvent("adj:after-second", child: gone, at: t0.addingTimeInterval(-50 * 86_400))
        XCTAssertEqual(resolve(held: [between, afterSecond], snapshot: snapshot), [], "第二次刪除之後記的 → 不結案")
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

    /// 預設的事件時間：120 天前，早於預設 91 天的墓碑（第 7 條不擋）。
    private var beforeTombstone: Date { t0.addingTimeInterval(-120 * 86_400) }

    private func memberEvent(_ src: String, child: UUID, delta: Int = 1, at: Date? = nil) -> StarEvent {
        StarEvent.general(src: src, child: child, dCur: delta, dTot: max(delta, 0), ep: epoch, by: "_m1",
                          at: at ?? beforeTombstone, now: t0)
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
