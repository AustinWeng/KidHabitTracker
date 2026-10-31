import XCTest
@testable import KidHabitTracker

/// 1.17 第 4 個 PR：星星事件核心的純函式層（規格 §4.1 到 §4.8、§11.1 的 `StarEventLedger` 那一列）。
///
/// 這個檔案的重點不是「涵蓋每個 API」，而是把 §4.4 的五條不變式（I1 到 I5）與 §4.5 的每一種
/// 亂序、重放、衝突情境各寫成一個可重現的例子。星星是這個 App 最敏感的資料：**重複加或遺失**
/// 都是家長最在意的錯誤，所以每個測試都直接斷言「星星值」與「事件的結局」，不只斷言回傳型別。
final class StarEventLedgerTests: XCTestCase {

    // MARK: - 固定裝置

    private let childA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let childB = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
    private let epoch = "EPOCH-1"

    /// 曆法固定成 UTC，`dayKey` 才不會隨跑測試的機器時區變。
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    /// 2026-09-21 附近的固定時間；ISO8601 編碼只到秒，所以一律用整秒。
    private func t(_ offset: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + offset) }
    private var now: Date { t(0) }
    private var today: String { StarEventLedger.dayKey(now, calendar: calendar) }

    // MARK: - 建構工具

    private func childSnap(id: UUID, current: Int, total: Int, starsUpdatedAt: Date?) -> FamilySnapshotData.ChildSnap {
        FamilySnapshotData.ChildSnap(
            id: id, name: "測試小孩", avatarName: "bear",
            currentStars: current, totalStarsEarned: total,
            currentStreak: 0, longestStreak: 0, assignments: [],
            updatedAt: nil, streakUpdatedAt: nil, starsUpdatedAt: starsUpdatedAt,
            lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
            bonusHistory: nil, birthDate: nil, gender: nil, growthRecords: nil
        )
    }

    private func snapshot(_ children: [FamilySnapshotData.ChildSnap]) -> FamilySnapshotData {
        FamilySnapshotData(
            version: 4, exportedAt: t(-1_000), familyName: "測試家庭",
            levelDefinitions: [], taskTemplates: [], rewards: [], children: children,
            tombstones: nil, instances: nil, redemptions: nil, achievements: nil, penalties: nil,
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil,
            travelShareGeneration: nil, travelOwnerRecordName: nil
        )
    }

    /// 伺服器基準。**測試一律走 `ServerBaseline` 的正式入口**，
    /// 這個型別刻意沒有「從一組數值建構」的後門（§4.3 的 F1 第一號風險），
    /// 連「從一個現成的 `FamilySnapshotData` 建構」都沒有——只吃伺服器記錄的 dataJSON。
    private func baseline(_ entries: [(UUID, Int, Int)], clock: Date? = nil) -> ServerBaseline {
        serverBaseline(snapshot(entries.map {
            childSnap(id: $0.0, current: $0.1, total: $0.2, starsUpdatedAt: clock)
        }))
    }

    /// 把快照包成伺服器記錄再解回來，和正式路徑（PR6a 讀 family-<code>）同一條。
    private func serverBaseline(_ snapshot: FamilySnapshotData) -> ServerBaseline {
        var record = FamilyRecordDTO(recordName: "family-TESTCODE01")
        // 這兩個 `!` 在測試裡是刻意的：編不出來或解不回來就是測試本身壞了，要當場炸。
        record.dataJSON = try! JSONEncoder.snapshotEncoder.encode(snapshot)
        return ServerBaseline(serverRecord: record)!
    }

    private func award(child: UUID, assignment: UUID, day: String? = nil, stars: Int,
                       ep: String? = nil, by: String = StarEvent.creatorAuthor, at: Date? = nil) -> StarEvent {
        StarEvent.general(src: StarEventSource.taskAward(assignmentId: assignment, day: day ?? today),
                          child: child, dCur: stars, dTot: stars,
                          ep: ep ?? epoch, by: by, at: at ?? now, now: now)
    }

    private func spend(child: UUID, redemption: UUID, cost: Int) -> StarEvent {
        StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption),
                          child: child, dCur: -cost, dTot: 0,
                          ep: epoch, by: StarEvent.creatorAuthor, at: now, now: now)
    }

    /// 實測前必修 C：兌換被拒的退回（`rdm:<id>:refund`，＋cost／0）。
    private func refund(child: UUID, redemption: UUID, cost: Int, ep: String? = nil,
                        by: String = StarEvent.creatorAuthor) -> StarEvent {
        StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: redemption),
                          child: child, dCur: cost, dTot: 0,
                          ep: ep ?? epoch, by: by, at: now, now: now)
    }

    /// 實測前必修 C：約定的扣星／撤銷／補救（`pen:<id>:apply|revoke|makeup`）。
    private func penalty(_ src: String, child: UUID, delta: Int, ep: String? = nil,
                         by: String = StarEvent.creatorAuthor) -> StarEvent {
        StarEvent.general(src: src, child: child, dCur: delta, dTot: 0,
                          ep: ep ?? epoch, by: by, at: now, now: now)
    }

    /// 實測前必修 C 第二輪：可以指定世代與作者的兌換扣星（`rdm:<id>:spend`，−cost／0）。
    private func spend(child: UUID, redemption: UUID, cost: Int, ep: String, by: String) -> StarEvent {
        StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption),
                          child: child, dCur: -cost, dTot: 0, ep: ep, by: by, at: now, now: now)
    }

    /// 已套用集合（A）：這幾個 id 在更早的輪次就套用過了。
    private func appliedSet(_ ids: UUID...) -> AppliedStarEventSet {
        var set = AppliedStarEventSet()
        for id in ids { set.insert(id, firstSeenDay: ExtDay.day(for: now)) }
        return set
    }

    /// 已決定清單：`(id, 決定)`。
    private func decidedSet(_ entries: (UUID, DecidedStarEventSet.Decision)...) -> DecidedStarEventSet {
        var set = DecidedStarEventSet()
        for (id, decision) in entries { set.record(id, decision, day: ExtDay.day(for: now)) }
        return set
    }

    private func bonus(child: UUID, day: String? = nil, amount: Int, at: Date,
                       opId: UUID = UUID(), ep: String? = nil) -> StarEvent {
        StarEvent.bonusSet(child: child, dayKey: day ?? today, amount: amount,
                           ep: ep ?? epoch, by: StarEvent.creatorAuthor, opId: opId, at: at, now: now)
    }

    private func dated(_ events: [StarEvent], seenAt: Date? = nil) -> [DatedStarEvent] {
        events.map { DatedStarEvent(event: $0, serverSeenAt: seenAt ?? now) }
    }

    private func input(base: ServerBaseline,
                       candidates: [DatedStarEvent],
                       applied: AppliedStarEventSet = AppliedStarEventSet(),
                       decided: DecidedStarEventSet = DecidedStarEventSet(),
                       register: DailyBonusRegister = DailyBonusRegister(),
                       epoch: String? = nil,
                       approvedOldGenerationIds: Set<UUID> = [],
                       retentionDays: UInt32 = AppliedStarEventSet.defaultRetentionDays,
                       now overrideNow: Date? = nil,
                       children: Set<UUID>? = nil,
                       clockPolicy: StarClockPolicy = .advanceWhenChanged) -> StarApplyInput {
        StarApplyInput(base: base, candidates: candidates, applied: applied, decided: decided,
                       register: register, epoch: epoch ?? self.epoch,
                       approvedOldGenerationIds: approvedOldGenerationIds,
                       retentionDays: retentionDays,
                       now: overrideNow ?? now, knownChildIds: children ?? [childA, childB],
                       clockPolicy: clockPolicy, calendar: calendar)
    }

    /// 把 `newlyApplied` 灌進 A，模擬「條件寫入成功」。
    private func merged(_ applied: AppliedStarEventSet, _ result: StarApplyResult) -> AppliedStarEventSet {
        var set = applied
        for (id, day) in result.newlyApplied { set.insert(id, firstSeenDay: day) }
        return set
    }

    // MARK: - 1. §4.2 id 產生（UUIDv5）

    /// RFC 9562（原 RFC 4122）的標準測試向量。`www.example.com` 那一條是 RFC 正文的例子。
    func testUUIDv5MatchesPublishedTestVectors() {
        XCTAssertEqual(
            StarEventLedger.uuidV5(namespace: StarEventLedger.dnsNamespace, name: "www.example.com"),
            UUID(uuidString: "2ED6657D-E927-568B-95E1-2665A8AEA6A2")
        )
        XCTAssertEqual(
            StarEventLedger.uuidV5(namespace: StarEventLedger.dnsNamespace, name: "python.org"),
            UUID(uuidString: "886313E1-3B8A-5372-9B90-0C9AEE199E5D")
        )
        XCTAssertEqual(
            StarEventLedger.uuidV5(namespace: StarEventLedger.dnsNamespace, name: "www.example.org"),
            UUID(uuidString: "74738FF5-5367-5958-9AEE-98FFFDCD1876")
        )
    }

    /// 凍結的 namespace 常數＝`UUIDv5(DNS, "starevent.diandian.austinweng.com")`。
    /// **這個常數改掉等於全家所有既有事件 id 失效（會重複加星）**，所以用公式重算一次擋住手改。
    func testNamespaceConstantIsTheFrozenValue() {
        XCTAssertEqual(
            StarEventLedger.namespace,
            StarEventLedger.uuidV5(namespace: StarEventLedger.dnsNamespace,
                                   name: "starevent.diandian.austinweng.com")
        )
        XCTAssertEqual(StarEventLedger.namespace.uuidString, "F6AA0D8C-3CAA-5C89-BE76-4B8F7F9B993E")
    }

    /// 同一個使用者動作在不同裝置算出同一個 id；換指派或換日期就換 id。
    func testSameSourceGivesTheSameIdAndDifferentSourcesDiffer() {
        let assignment = UUID(uuidString: "0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001")!
        let other = UUID(uuidString: "0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0002")!
        let a = StarEventLedger.eventId(src: StarEventSource.taskAward(assignmentId: assignment, day: "20261002"))
        let b = StarEventLedger.eventId(src: StarEventSource.taskAward(assignmentId: assignment, day: "20261002"))
        let nextDay = StarEventLedger.eventId(src: StarEventSource.taskAward(assignmentId: assignment, day: "20261003"))
        let otherAssignment = StarEventLedger.eventId(src: StarEventSource.taskAward(assignmentId: other, day: "20261002"))

        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, nextDay)
        XCTAssertNotEqual(a, otherAssignment)
        // 黃金值：src 格式或雜湊算錯都會在這裡爆掉。
        XCTAssertEqual(a, UUID(uuidString: "4CD785A3-02E8-5EAC-95DB-BA75C1CA1F44"))
    }

    /// `name` 一律以 UTF-8 取位元組，**不做 Unicode 正規化**——所以組合字與預組字是不同的 id。
    /// （正規化才是危險的：同一個 src 在不同 OS 版本可能算出不同 id。）
    func testSourceBytesAreNotUnicodeNormalized() {
        let precomposed = StarEventLedger.eventId(src: "adj:\u{00E9}")
        let decomposed = StarEventLedger.eventId(src: "adj:e\u{0301}")
        XCTAssertNotEqual(precomposed, decomposed)
    }

    /// §4.2 的 src 表格逐條對照（格式是相容性合約，改了就等於既有事件 id 全失效）。
    func testSourceStringsMatchTheSpecTable() {
        let id = UUID(uuidString: "0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001")!
        XCTAssertEqual(StarEventSource.taskAward(assignmentId: id, day: "20261002"),
                       "asg:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001:20261002:award")
        XCTAssertEqual(StarEventSource.taskAwardWithoutAssignment(instanceId: id),
                       "asgx:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001:award")
        XCTAssertEqual(StarEventSource.rewardSpend(redemptionId: id),
                       "rdm:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001:spend")
        XCTAssertEqual(StarEventSource.rewardRefund(redemptionId: id),
                       "rdm:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001:refund")
        XCTAssertEqual(StarEventSource.penaltyApply(penaltyId: id),
                       "pen:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001:apply")
        XCTAssertEqual(StarEventSource.penaltyMakeup(penaltyId: id),
                       "pen:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001:makeup")
        XCTAssertEqual(StarEventSource.penaltyRevoke(penaltyId: id),
                       "pen:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001:revoke")
        XCTAssertEqual(StarEventSource.dailyBonusSet(childId: id, day: "20261002"),
                       "bonusset:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001:20261002")
        XCTAssertEqual(StarEventSource.adjustment(id), "adj:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001")
        XCTAssertEqual(StarEventSource.vaultRestore(childId: id, vaultRef: "v-7"),
                       "restore:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001:v-7")
        XCTAssertEqual(StarEventSource.familyImport(id), "import:0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0001")
    }

    func testDayKeyUsesTheSameImplementationAsTheBonusRegister() {
        XCTAssertEqual(StarEventLedger.dayKey(now, calendar: calendar),
                       DailyBonusRegister.dayKey(for: now, calendar: calendar))
    }

    /// **`dayKey` 不可以吃裝置的曆法識別碼。**（PR4 驗收必修 M1）
    ///
    /// iOS 的「設定 → 一般 → 語言與地區 → 行事曆」可以選民國曆／和曆／佛曆。同一時刻、
    /// 同一時區下，`dateComponents` 產出的 8 位數字分別是 20260921／01150921／00080921／
    /// 25690921——四個都通過 `parseDailyBonus` 的格式檢查，所以不會有任何地方報錯，只會安靜地錯：
    ///
    /// 1. **重複加星（F1）**：家裡一台公曆、一台民國曆，同一天核准同一個指派算出不同的 `src`
    ///    → 不同的 UUIDv5 → 各套用一次。全勤更嚴重：同一天分成兩格，各自全額生效。
    /// 2. **星星遺失（F2）**：建立者公曆、成員民國曆時，暫存器 cutoff 是字串比大小，
    ///    `"01150921" < "20260915"` 成立，成員送來的全勤事件會被判成過期、永遠不套用。
    func testDayKeyAndSourcesIgnoreTheDeviceCalendarIdentifier() {
        let assignment = UUID(uuidString: "0BDB1EF9-2A6E-4C2E-9C9A-7A5A2E3B0009")!
        let gregorianDay = StarEventLedger.dayKey(now, calendar: calendar)
        XCTAssertEqual(gregorianDay, "20260921")

        for identifier in [Calendar.Identifier.republicOfChina, .japanese, .buddhist] {
            var exotic = Calendar(identifier: identifier)
            exotic.timeZone = calendar.timeZone

            // 前提：沒有正規化的話，這個曆法真的會算出別的年份（測試本身不能空轉）。
            let rawYear = exotic.dateComponents([.year], from: now).year ?? 0
            XCTAssertNotEqual(rawYear, 2026, "\(identifier) 的年份本來就和公曆不同，正規化才有意義")

            XCTAssertEqual(StarEventLedger.dayKey(now, calendar: exotic), gregorianDay,
                           "\(identifier)：dayKey 必須固定是公曆日期")
            XCTAssertEqual(DailyBonusRegister.dayKey(for: now, calendar: exotic), gregorianDay)
            XCTAssertEqual(StarEventLedger.bonusCutoffDayKey(now: now, calendar: exotic), "20260915",
                           "\(identifier)：暫存器 cutoff 也要是公曆，否則字串比大小會把成員的事件判成過期")

            // src 與事件 id：同一個使用者動作，兩台裝置必須算出同一個 id（§4.2）。
            let exoticAward = award(child: childA, assignment: assignment,
                                    day: StarEventLedger.dayKey(now, calendar: exotic), stars: 3)
            let gregorianAward = award(child: childA, assignment: assignment, day: gregorianDay, stars: 3)
            XCTAssertEqual(exoticAward.src, gregorianAward.src, "\(identifier)：任務核准的 src 不能因曆法而不同")
            XCTAssertEqual(exoticAward.id, gregorianAward.id)

            let exoticBonus = bonus(child: childA, day: StarEventLedger.dayKey(now, calendar: exotic),
                                    amount: 3, at: now)
            XCTAssertEqual(exoticBonus.src, "bonusset:\(childA.uuidString):\(gregorianDay)")
            XCTAssertEqual(StarEventSource.parseDailyBonus(exoticBonus.src)?.day, gregorianDay)
        }
    }

    /// M1 的端對端版：成員在民國曆裝置上發出的全勤事件，建立者在公曆裝置上照樣套用，
    /// 不會掉進 `staleBonus`（修正前 `"01150921" < "20260915"`，這筆會永遠不套用）。
    func testBonusFromARepublicOfChinaCalendarDeviceIsNotTreatedAsStale() {
        var member = Calendar(identifier: .republicOfChina)
        member.timeZone = calendar.timeZone

        let event = bonus(child: childA, day: StarEventLedger.dayKey(now, calendar: member), amount: 3, at: now)
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated([event])))

        XCTAssertTrue(result.staleBonus.isEmpty, "民國曆裝置發出的全勤事件被判成過期＝星星遺失（F2）")
        XCTAssertTrue(result.malformed.isEmpty)
        XCTAssertEqual(result.values[childA]?.currentStars, 13)
        XCTAssertEqual(result.register.amount(childId: childA, dayKey: today), 3,
                       "暫存器的格子要落在公曆日期上，兩台裝置才會共用同一格")
    }

    // MARK: - 2. §4.1 資料格式

    /// 一般事件只寫 `dCur`／`dTot`，bonusset 只寫 `amount`。
    func testWireFormatKeysMatchTheSpec() throws {
        let general = award(child: childA, assignment: UUID(), stars: 5)
        let bonusEvent = bonus(child: childA, amount: 3, at: now)

        let generalJSON = try XCTUnwrap(JSONSerialization.jsonObject(
            with: XCTUnwrap(StarEvent.encodeList([general]))) as? [[String: Any]])
        XCTAssertEqual(Set(generalJSON[0].keys), ["id", "src", "child", "dCur", "dTot", "at", "ep", "by"])

        let bonusJSON = try XCTUnwrap(JSONSerialization.jsonObject(
            with: XCTUnwrap(StarEvent.encodeList([bonusEvent]))) as? [[String: Any]])
        XCTAssertEqual(Set(bonusJSON[0].keys), ["id", "src", "child", "amount", "at", "ep", "by"])
    }

    func testEventsRoundTripThroughJSON() throws {
        let events = [award(child: childA, assignment: UUID(), stars: 5),
                      spend(child: childB, redemption: UUID(), cost: 8),
                      bonus(child: childA, amount: 3, at: now)]
        let data = try XCTUnwrap(StarEvent.encodeList(events))
        let (decoded, issues) = StarEvent.decodeList(data)
        XCTAssertEqual(issues, [])
        XCTAssertEqual(decoded, events)
        XCTAssertEqual(decoded[0].kind, .general)
        XCTAssertEqual(decoded[2].kind, .bonusSet)
    }

    /// **一個壞欄位不可以吃掉整個成員的星星**：只丟壞掉的那一筆。
    func testListDecodeDropsOnlyTheBrokenEntry() throws {
        let good = award(child: childA, assignment: UUID(), stars: 5)
        let goodJSON = try XCTUnwrap(String(data: XCTUnwrap(StarEvent.encodeList([good])), encoding: .utf8))
        let inner = String(goodJSON.dropFirst().dropLast())            // 去掉外層 []
        let mixed = "[\(inner),{\"id\":\"not-a-uuid\",\"src\":\"asg:x\"},\(inner)]"

        let (events, issues) = StarEvent.decodeList(Data(mixed.utf8))
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(issues.count, 1)
        XCTAssertTrue(issues[0].contains("[1]"), issues[0])
    }

    /// 整包解不開 → 空陣列＋一筆 issue（失效方向是「退回 1.16 行為」，不是丟錯讓同步停擺）。
    func testWholeListDecodeFailureIsReportedNotThrown() {
        let (events, issues) = StarEvent.decodeList(Data("{不是陣列}".utf8))
        XCTAssertEqual(events, [])
        XCTAssertEqual(issues.count, 1)
    }

    /// §4.1：記錄時 `at` 超過 now＋1 天就改成 now（小孩 iPad 把時間調快）。
    func testRecordingClampsFutureTimestamps() {
        let fast = StarEvent.general(src: "adj:x", child: childA, dCur: 1, dTot: 1,
                                     ep: epoch, by: "m1", at: t(3 * 86_400), now: now)
        XCTAssertEqual(fast.at, now)

        let slightlyAhead = StarEvent.general(src: "adj:y", child: childA, dCur: 1, dTot: 1,
                                              ep: epoch, by: "m1", at: t(3_600), now: now)
        XCTAssertEqual(slightlyAhead.at, t(3_600), "只夾超過一天的，正常的時鐘偏差照留")
    }

    // MARK: - 3. §4.3 基準一定是伺服器值

    func testBaselineComesFromTheServerRecordDataJSON() throws {
        let data = try JSONEncoder.snapshotEncoder.encode(
            snapshot([childSnap(id: childA, current: 10, total: 40, starsUpdatedAt: t(-60))]))
        var record = FamilyRecordDTO(recordName: "family-TESTCODE01")
        record.dataJSON = data

        let base = try XCTUnwrap(ServerBaseline(serverRecord: record))
        XCTAssertEqual(base.values[childA], StarsValue(currentStars: 10, totalStarsEarned: 40, starsUpdatedAt: t(-60)))
    }

    /// dataJSON 缺或解不開 → 沒有基準，這一輪不套用任何事件。
    func testBaselineIsNilWithoutUsableDataJSON() {
        XCTAssertNil(ServerBaseline(serverRecord: FamilyRecordDTO(recordName: "family-TESTCODE01")))
        var broken = FamilyRecordDTO(recordName: "family-TESTCODE01")
        broken.dataJSON = Data("壞掉".utf8)
        XCTAssertNil(ServerBaseline(serverRecord: broken))
    }

    /// 等家長決定刪除的小孩不在 dataJSON、但 `extStarsWritten` 還記著他（基準暫存，設計 §5.5）：
    /// **只補 dataJSON 沒有的小孩**，dataJSON 有的一律以 dataJSON 為準；`.distantPast` 還原成「沒有時鐘」。
    func testBaselineMergingRecordedOnlyFillsChildrenMissingFromDataJSON() throws {
        let data = try JSONEncoder.snapshotEncoder.encode(
            snapshot([childSnap(id: childA, current: 10, total: 40, starsUpdatedAt: t(-60))]))
        var record = FamilyRecordDTO(recordName: "family-TESTCODE01")
        record.dataJSON = data
        let base = try XCTUnwrap(ServerBaseline(serverRecord: record))

        let merged = base.merging(recorded: [
            childA: StarsWrittenEntry(currentStars: 99, totalStarsEarned: 99, starsUpdatedAt: t(0)),
            childB: StarsWrittenEntry(currentStars: 20, totalStarsEarned: 30, starsUpdatedAt: .distantPast),
        ])

        XCTAssertEqual(merged.values[childA], StarsValue(currentStars: 10, totalStarsEarned: 40, starsUpdatedAt: t(-60)),
                       "dataJSON 有的小孩不被 extStarsWritten 蓋掉")
        XCTAssertEqual(merged.values[childB], StarsValue(currentStars: 20, totalStarsEarned: 30, starsUpdatedAt: nil),
                       "dataJSON 沒有的小孩從暫存補回；distantPast ＝ 沒有時鐘")
        XCTAssertEqual(base.merging(recorded: [:]), base)
        // 互為反函式：StarsValue → StarsWrittenEntry → StarsValue 不變（含 nil 時鐘）。
        let value = StarsValue(currentStars: 3, totalStarsEarned: 4, starsUpdatedAt: nil)
        XCTAssertEqual(StarsWrittenEntry(value).starsValue, value)
        XCTAssertEqual(StarsWrittenEntry(value).starsUpdatedAt, .distantPast)
    }

    /// §4.5「建立者本機加星後立刻同步」：基準取伺服器值，自己的事件只加一次。
    /// 這一條同時是 F1 的第一號風險——本機值早就含了 outbox 事件，拿它當基準就是重複加。
    func testCreatorLocalAwardIsAppliedExactlyOnceAcrossTwoRounds() {
        let event = award(child: childA, assignment: UUID(), stars: 5)

        // 第一輪：伺服器是 10，本機已經是 15（PointsService 直接改了 store）。
        let first = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated([event])))
        XCTAssertEqual(first.values[childA]?.currentStars, 15)
        XCTAssertEqual(first.values[childA]?.totalStarsEarned, 45)
        XCTAssertEqual(first.appliedOrder, [event.id])

        // 第二輪：伺服器已經是 15，同一筆事件還在 outbox 裡（還沒看到 A 就不會被移除）。
        let applied = merged(AppliedStarEventSet(), first)
        let second = StarEventLedger.apply(input(base: baseline([(childA, 15, 45)]),
                                                 candidates: dated([event]), applied: applied))
        XCTAssertEqual(second.values[childA]?.currentStars, 15, "第二輪不可以再加一次")
        XCTAssertEqual(second.newlyApplied, [:])
        XCTAssertEqual(second.skippedAlreadyApplied.map(\.id), [event.id])
    }

    // MARK: - 4. §4.4 I3／§4.5 重放與衝突

    /// §4.5「同一筆成員記錄被讀了兩次（重放）」：第二次時 id 已在 A，略過。
    func testReplayingTheSameMemberRecordAppliesOnce() {
        let events = [award(child: childA, assignment: UUID(), stars: 5),
                      spend(child: childA, redemption: UUID(), cost: 3)]
        let round1 = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated(events)))
        XCTAssertEqual(round1.values[childA]?.currentStars, 12)

        let round2 = StarEventLedger.apply(input(base: baseline([(childA, 12, 45)]),
                                                 candidates: dated(events),
                                                 applied: merged(AppliedStarEventSet(), round1)))
        XCTAssertEqual(round2.values[childA]?.currentStars, 12)
        XCTAssertEqual(round2.skippedAlreadyApplied.count, 2)
    }

    /// §4.5「建立者兩台 1.17 裝置同時套用同一批事件」：
    /// 一台的條件寫入成功，另一台從較新的記錄重算，那些 id 已在 A。
    func testSecondCreatorDeviceFindsNothingLeftAfterAConflict() {
        let events = [award(child: childA, assignment: UUID(), stars: 5)]
        let deviceOne = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated(events)))

        // 裝置二收到 serverRecordChanged，重讀伺服器（已含裝置一的結果與 A）再算一次。
        let deviceTwo = StarEventLedger.apply(input(base: baseline([(childA, 15, 45)]),
                                                    candidates: dated(events),
                                                    applied: merged(AppliedStarEventSet(), deviceOne)))
        XCTAssertEqual(deviceTwo.values[childA]?.currentStars, 15)
        XCTAssertEqual(deviceTwo.appliedOrder, [])
    }

    /// §4.5「寫入成功後、改本機之前 App 被殺掉」：
    /// 下一輪讀到的 canonical 已含這些事件，outbox 的同一筆看到 id 在 A 就不再套用。
    func testKilledAfterWriteBeforeLocalRecomputesTheSameValue() {
        let event = award(child: childA, assignment: UUID(), stars: 5)
        let written = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated([event])))

        let afterRelaunch = StarEventLedger.apply(input(base: baseline([(childA, 15, 45)]),
                                                        candidates: dated([event]),
                                                        applied: merged(AppliedStarEventSet(), written)))
        XCTAssertEqual(afterRelaunch.values[childA]?.currentStars, 15)
        XCTAssertTrue(afterRelaunch.newlyApplied.isEmpty)
    }

    /// §4.5「建立者和成員都核准了同一天同一個指派」：同一個 src ⇒ 同一個 id ⇒ 只套用一次。
    /// **同一輪同時讀到兩筆**也只能加一次（`skippedDuplicateInBatch`）。
    func testSameAssignmentApprovedOnTwoDevicesAppliesOnce() {
        let assignment = UUID()
        let creatorSide = award(child: childA, assignment: assignment, stars: 5, by: StarEvent.creatorAuthor)
        let memberSide = award(child: childA, assignment: assignment, stars: 5, by: "m1")
        XCTAssertEqual(creatorSide.id, memberSide.id)

        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([creatorSide, memberSide])))
        XCTAssertEqual(result.values[childA]?.currentStars, 15)
        XCTAssertEqual(result.appliedOrder.count, 1)
        XCTAssertEqual(result.skippedDuplicateInBatch.count, 1)
    }

    /// §4.2「同一個 id、兩台 δ 不同」（連續天數加成不同／一台部分完成）：
    /// 以第一個被套用的 δ 為準，另一台的本機值由下一輪重算修正。
    func testSameIdWithDifferentDeltasKeepsTheFirstApplied() {
        let assignment = UUID()
        let full = award(child: childA, assignment: assignment, stars: 6, at: t(10))
        let partial = award(child: childA, assignment: assignment, stars: 3, at: t(20))

        let result = StarEventLedger.apply(input(
            base: baseline([(childA, 10, 40)]),
            candidates: [DatedStarEvent(event: full, serverSeenAt: t(10)),
                         DatedStarEvent(event: partial, serverSeenAt: t(20))]))
        XCTAssertEqual(result.values[childA]?.currentStars, 16, "先被套用的 δ（＋6）為準")
        XCTAssertEqual(result.skippedDuplicateInBatch.map(\.dCur), [3])
    }

    /// §4.5 第一列：加法可交換，候選順序不影響結果；`appliedOrder` 也必須是決定性的。
    func testResultIsIndependentOfCandidateOrder() {
        let events = [award(child: childA, assignment: UUID(), stars: 5, at: t(1)),
                      spend(child: childA, redemption: UUID(), cost: 4),
                      award(child: childB, assignment: UUID(), stars: 2, at: t(3)),
                      bonus(child: childA, amount: 3, at: t(4))]
        let forward = dated(events)
        let backward = Array(forward.reversed())

        let base = baseline([(childA, 10, 40), (childB, 1, 1)])
        let a = StarEventLedger.apply(input(base: base, candidates: forward))
        let b = StarEventLedger.apply(input(base: base, candidates: backward))

        XCTAssertEqual(a.values, b.values)
        XCTAssertEqual(a.appliedOrder, b.appliedOrder)
        XCTAssertEqual(a.register, b.register)
        XCTAssertEqual(a.values[childA]?.currentStars, 10 + 5 - 4 + 3)
    }

    // MARK: - 5. §4.4 I4 世代與家長的決定

    /// `ep` ≠ 目前 extEpoch（開關關閉後又打開，generation 加 1）：不自動套用，等家長確認。
    func testOldGenerationEventsAreHeldForConfirmation() {
        let stale = award(child: childA, assignment: UUID(), stars: 5, ep: "EPOCH-0")
        let fresh = award(child: childA, assignment: UUID(), stars: 2)

        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([stale, fresh])))
        XCTAssertEqual(result.values[childA]?.currentStars, 12)
        XCTAssertEqual(result.needsConfirmation.map(\.id), [stale.id])
        XCTAssertNil(result.newlyApplied[stale.id], "等確認的事件不進 A")
    }

    /// §4.6：家長在確認卡上對舊世代事件按［套用］→ 走一般套用流程（進 A、算 δ），
    /// **不是在 ledger 外面自己加星**。其他檢查（年齡、小孩、上限）照走。
    func testParentApprovedOldGenerationEventIsAppliedThroughTheNormalPath() {
        let stale = award(child: childA, assignment: UUID(), stars: 5, ep: "EPOCH-0")

        let approved = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                   candidates: dated([stale]),
                                                   approvedOldGenerationIds: [stale.id]))
        XCTAssertEqual(approved.values[childA]?.currentStars, 15)
        XCTAssertEqual(approved.appliedOrder, [stale.id])
        XCTAssertTrue(approved.needsConfirmation.isEmpty)

        // 家長批准的是**那一筆**，不是整個舊世代。
        let otherStale = award(child: childA, assignment: UUID(), stars: 3, ep: "EPOCH-0")
        let partial = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                  candidates: dated([stale, otherStale]),
                                                  approvedOldGenerationIds: [stale.id]))
        XCTAssertEqual(partial.values[childA]?.currentStars, 15)
        XCTAssertEqual(partial.needsConfirmation.map(\.id), [otherStale.id])
    }

    /// 家長已經決定過的事件（［套用］或［略過］）不會再被套用一次。
    func testDecidedEventsAreNeverReapplied() {
        let skipped = award(child: childA, assignment: UUID(), stars: 5)
        let appliedBefore = award(child: childA, assignment: UUID(), stars: 7)
        var decided = DecidedStarEventSet()
        decided.record(skipped.id, .skipped, day: ExtDay.day(for: now))
        decided.record(appliedBefore.id, .applied, day: ExtDay.day(for: now))

        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([skipped, appliedBefore]),
                                                 decided: decided))
        XCTAssertEqual(result.values[childA]?.currentStars, 10)
        XCTAssertEqual(result.skippedAlreadyDecided.count, 2)
        XCTAssertTrue(result.newlyApplied.isEmpty)
    }

    // MARK: - 6. §4.4 I5 事件不會靜默消失

    /// §4.5「事件指到的小孩已被刪除（或延遲刪除中）」：事件保留、不套用、**不進 A**；
    /// 小孩復原後照常套用。
    func testEventsForAMissingChildAreHeldAndApplyAfterRestore() {
        let event = award(child: childB, assignment: UUID(), stars: 5)

        let held = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                               candidates: dated([event]), children: [childA]))
        XCTAssertEqual(held.heldForMissingChild.map(\.id), [event.id])
        XCTAssertTrue(held.newlyApplied.isEmpty)
        XCTAssertNil(held.values[childB])

        let restored = StarEventLedger.apply(input(base: baseline([(childA, 10, 40), (childB, 2, 2)]),
                                                   candidates: dated([event]), children: [childA, childB]))
        XCTAssertEqual(restored.values[childB]?.currentStars, 7)
    }

    /// §3.2 (g)：成員新建的小孩不在伺服器基準裡 → 從 0 起算，星星全部由事件決定。
    func testChildMissingFromBaselineStartsFromZero() {
        let event = award(child: childB, assignment: UUID(), stars: 4)
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated([event])))
        XCTAssertEqual(result.values[childB], StarsValue(currentStars: 4, totalStarsEarned: 4,
                                                         starsUpdatedAt: result.values[childB]?.starsUpdatedAt))
        XCTAssertEqual(result.values[childB]?.starsUpdatedAt, now)
    }

    /// 已經在基準裡、但要強制中和成 0 的小孩（建立者端合併成員新建的小孩時用）。
    func testNeutralizingBaselineZeroesTheChild() {
        let event = award(child: childA, assignment: UUID(), stars: 4)
        let base = baseline([(childA, 33, 99)]).neutralizing(childIds: [childA])
        let result = StarEventLedger.apply(input(base: base, candidates: dated([event])))
        XCTAssertEqual(result.values[childA]?.currentStars, 4)
        XCTAssertEqual(result.values[childA]?.totalStarsEarned, 4)
    }

    /// **每一筆候選事件都要落在某一個桶子裡**（I5：結局只有四種，不會靜默消失）。
    func testEveryCandidateLandsInExactlyOneBucket() {
        let alreadyApplied = award(child: childA, assignment: UUID(), stars: 1)
        let alreadyDecided = award(child: childA, assignment: UUID(), stars: 1)
        let oldEpoch = award(child: childA, assignment: UUID(), stars: 1, ep: "EPOCH-0")
        let tooOld = award(child: childA, assignment: UUID(), stars: 1)
        let missingChild = award(child: childB, assignment: UUID(), stars: 1)
        let duplicate = alreadyApplied
        let staleBonus = bonus(child: childA, day: StarEventLedger.dayKey(t(-20 * 86_400), calendar: calendar),
                               amount: 3, at: t(-20 * 86_400))
        let malformed = StarEvent(id: UUID(), src: "bonusset:不是UUID:20261002", child: childA,
                                  at: now, ep: epoch, by: "m1", amount: 3)
        let fine = award(child: childA, assignment: UUID(), stars: 1)
        // 實測前必修 C 的兩個新桶子：扣星已略過的退回、扣星還在等的退回。
        let skippedRedemption = UUID()
        let refundOfSkipped = refund(child: childA, redemption: skippedRedemption, cost: 4)
        let pendingRedemption = UUID()
        let pendingSpend = StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: pendingRedemption),
                                             child: childA, dCur: -3, dTot: 0, ep: "EPOCH-0",
                                             by: StarEvent.creatorAuthor, at: now, now: now)
        let refundOfPending = refund(child: childA, redemption: pendingRedemption, cost: 3)
        // 實測前必修 C 第二輪的兩個新桶子：退回已被略過的扣星、成員在 §6.5 捨棄的扣星。
        let creditSkippedRedemption = UUID()
        let spendOfSkippedRefund = spend(child: childA, redemption: creditSkippedRedemption, cost: 2)
        let discardedSpend = spend(child: childA, redemption: UUID(), cost: 5, ep: "EPOCH-0", by: "m1")
            .markedDiscarded()

        var applied = AppliedStarEventSet()
        applied.insert(alreadyApplied.id, firstSeenDay: ExtDay.day(for: now))
        var decided = DecidedStarEventSet()
        decided.record(alreadyDecided.id, .skipped, day: ExtDay.day(for: now))
        decided.record(StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: skippedRedemption)),
                       .skipped, day: ExtDay.day(for: now))
        decided.record(StarEventLedger.eventId(src: StarEventSource.rewardRefund(redemptionId: creditSkippedRedemption)),
                       .skipped, day: ExtDay.day(for: now))

        let candidates = dated([alreadyDecided, oldEpoch, missingChild, staleBonus, malformed, fine,
                                refundOfSkipped, pendingSpend, refundOfPending, spendOfSkippedRefund, discardedSpend])
            + [DatedStarEvent(event: alreadyApplied, serverSeenAt: now),
               DatedStarEvent(event: duplicate, serverSeenAt: now),
               DatedStarEvent(event: tooOld, serverSeenAt: t(-100 * 86_400))]

        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: candidates, applied: applied,
                                                 decided: decided, children: [childA]))

        // 1.17.1 第二輪（H）：`staleBonus` 不再是桶子——超過暫存器窗口的全勤事件照常套用（在 newlyApplied 裡），
        // `staleBonus` 只是診斷清單，不加進總數。
        let buckets = result.newlyApplied.count
            + result.skippedAlreadyApplied.count + result.skippedAlreadyDecided.count
            + result.skippedDuplicateInBatch.count + result.needsConfirmation.count
            + result.expired.count + result.heldForMissingChild.count
            + result.malformed.count + result.refusedAtCapacity.count
            + result.skippedWithPairedDebit.count + result.waitingForPairedDebit.count
            + result.skippedWithPairedCredit.count + result.skippedDiscardedByMember.count
        XCTAssertEqual(buckets, candidates.count, "有事件既沒被套用也沒被歸類＝靜默消失")
        XCTAssertEqual(result.expired.map(\.id), [tooOld.id])
        XCTAssertEqual(result.malformed.map(\.id), [malformed.id])
        XCTAssertEqual(result.staleBonus.map(\.id), [staleBonus.id], "診斷清單照樣有它")
        XCTAssertNotNil(result.newlyApplied[staleBonus.id], "第二輪（H）：照常套用、進 A")
        XCTAssertEqual(result.skippedWithPairedDebit.map(\.id), [refundOfSkipped.id])
        XCTAssertEqual(result.waitingForPairedDebit.map(\.id), [refundOfPending.id])
        XCTAssertEqual(result.skippedWithPairedCredit.map(\.id), [spendOfSkippedRefund.id])
        XCTAssertEqual(result.skippedDiscardedByMember.map(\.id), [discardedSpend.id])
        XCTAssertEqual(result.values[childA]?.currentStars, 14, "正常事件 ＋1、超過暫存器窗口的全勤 ＋3（第二輪 H）")
    }

    // MARK: - 6b. 實測前必修 C：退回跟著配對扣星（兌換被拒、撤銷約定、補救）

    /// 對應表：退回類的三種 src 各自對到扣星那一筆；其他一律 nil。id 段原樣保留（不正規化大小寫），
    /// 算出來的 id 才會和扣星那一筆逐位元組相同。
    func testPairedDebitMapsEachRefundToItsDebit() throws {
        let redemption = UUID()
        let record = UUID()
        XCTAssertEqual(StarEventSource.pairedDebit(of: StarEventSource.rewardRefund(redemptionId: redemption)),
                       StarEventSource.rewardSpend(redemptionId: redemption))
        XCTAssertEqual(StarEventSource.pairedDebit(of: StarEventSource.penaltyRevoke(penaltyId: record)),
                       StarEventSource.penaltyApply(penaltyId: record))
        XCTAssertEqual(StarEventSource.pairedDebit(of: StarEventSource.penaltyMakeup(penaltyId: record)),
                       StarEventSource.penaltyApply(penaltyId: record))
        for src in [StarEventSource.rewardSpend(redemptionId: redemption),
                    StarEventSource.penaltyApply(penaltyId: record),
                    StarEventSource.taskAward(assignmentId: UUID(), day: today),
                    StarEventSource.dailyBonusSet(childId: childA, day: today),
                    StarEventSource.adjustment(), StarEventSource.familyImport(),
                    "rdm:不是UUID:refund", "rdm:\(redemption.uuidString):refund:extra", "pen::revoke", ""] {
            XCTAssertNil(StarEventSource.pairedDebit(of: src), src)
        }
        let lower = "rdm:\(redemption.uuidString.lowercased()):refund"
        XCTAssertEqual(StarEventSource.pairedDebit(of: lower), "rdm:\(redemption.uuidString.lowercased()):spend",
                       "id 段原樣保留，不改大小寫")
        let refundEvent = refund(child: childA, redemption: redemption, cost: 3)
        XCTAssertEqual(StarEventLedger.pairedDebitId(of: refundEvent),
                       spend(child: childA, redemption: redemption, cost: 3).id)
        XCTAssertNil(StarEventLedger.pairedDebitId(of: bonus(child: childA, amount: 3, at: now)))
    }

    /// 略過後拒絕：扣星被家長略過（從沒進家庭資料），之後「拒絕」記的退回跟著略過——淨額 0，不是多 cost。
    func testRefundAfterTheSpendWasSkippedIsSkippedToo() {
        let redemption = UUID()
        let spendEvent = spend(child: childA, redemption: redemption, cost: 4)
        var decided = DecidedStarEventSet()
        decided.record(spendEvent.id, .skipped, day: ExtDay.day(for: now))

        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([refund(child: childA, redemption: redemption, cost: 4)]),
                                                 decided: decided))
        XCTAssertEqual(result.values[childA]?.currentStars, 10, "扣星沒扣過，退回也不能退")
        XCTAssertEqual(result.skippedWithPairedDebit.count, 1)
        XCTAssertTrue(result.newlyApplied.isEmpty, "不進 A（結局是略過，由呼叫端記進已決定清單）")
    }

    /// 拒絕後略過：扣星還在舊世代卡上等確認時就按了拒絕——退回跟著等（不套用、不上卡）；家長之後略過
    /// 扣星，下一輪退回跟著略過。和候選的先後順序無關。
    func testRefundRecordedBeforeTheSpendIsSkippedWaitsThenFollowsTheSkip() {
        let redemption = UUID()
        let oldSpend = StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption),
                                         child: childA, dCur: -4, dTot: 0, ep: "EPOCH-0",
                                         by: "member-1", at: t(-60), now: now)
        let refundEvent = refund(child: childA, redemption: redemption, cost: 4, by: "member-1")
        let base = baseline([(childA, 10, 40)])

        for candidates in [dated([oldSpend, refundEvent]), dated([refundEvent, oldSpend])] {
            let waiting = StarEventLedger.apply(input(base: base, candidates: candidates))
            XCTAssertEqual(waiting.values[childA]?.currentStars, 10)
            XCTAssertEqual(waiting.needsConfirmation.map(\.id), [oldSpend.id], "卡片上只有扣星那一筆")
            XCTAssertEqual(waiting.waitingForPairedDebit.map(\.id), [refundEvent.id])
            XCTAssertTrue(waiting.newlyApplied.isEmpty)
        }

        var decided = DecidedStarEventSet()
        decided.record(oldSpend.id, .skipped, day: ExtDay.day(for: now))
        let after = StarEventLedger.apply(input(base: base, candidates: dated([refundEvent, oldSpend]),
                                                decided: decided))
        XCTAssertEqual(after.values[childA]?.currentStars, 10, "兌換＋拒絕的淨額是 0")
        XCTAssertEqual(after.skippedWithPairedDebit.map(\.id), [refundEvent.id])
        XCTAssertEqual(after.skippedAlreadyDecided.map(\.id), [oldSpend.id])
    }

    /// 同上，家長改按［套用］扣星：扣星進 A，同一輪退回也照常套用——淨額 0。
    func testRefundFollowsTheSpendWhenTheParentAppliesIt() {
        let redemption = UUID()
        let oldSpend = StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption),
                                         child: childA, dCur: -4, dTot: 0, ep: "EPOCH-0",
                                         by: "member-1", at: t(-60), now: now)
        let refundEvent = refund(child: childA, redemption: redemption, cost: 4, by: "member-1")
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([refundEvent, oldSpend]),
                                                 approvedOldGenerationIds: [oldSpend.id]))
        XCTAssertEqual(result.values[childA]?.currentStars, 10)
        XCTAssertEqual(Set(result.appliedOrder), [oldSpend.id, refundEvent.id])
    }

    /// 套用後拒絕：扣星早就在 A（扣過了）→ 退回照常；同一批裡一起到也一樣。
    func testRefundAfterTheSpendWasAppliedIsApplied() {
        let redemption = UUID()
        let spendEvent = spend(child: childA, redemption: redemption, cost: 4)
        var applied = AppliedStarEventSet()
        applied.insert(spendEvent.id, firstSeenDay: ExtDay.day(for: now))
        let later = StarEventLedger.apply(input(base: baseline([(childA, 6, 40)]),
                                                candidates: dated([refund(child: childA, redemption: redemption, cost: 4)]),
                                                applied: applied))
        XCTAssertEqual(later.values[childA]?.currentStars, 10)
        XCTAssertTrue(later.skippedWithPairedDebit.isEmpty && later.waitingForPairedDebit.isEmpty)

        let together = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                   candidates: dated([refund(child: childA, redemption: redemption, cost: 4),
                                                                      spendEvent])))
        XCTAssertEqual(together.values[childA]?.currentStars, 10)
        XCTAssertEqual(together.appliedOrder.count, 2)

        // 已決定清單另外記了略過，但扣星在 A 裡＝扣過了：退回照常（先看 A）。
        var decided = DecidedStarEventSet()
        decided.record(spendEvent.id, .skipped, day: ExtDay.day(for: now))
        let appliedAndSkipped = StarEventLedger.apply(input(base: baseline([(childA, 6, 40)]),
                                                            candidates: dated([refund(child: childA, redemption: redemption, cost: 4)]),
                                                            applied: applied, decided: decided))
        XCTAssertEqual(appliedAndSkipped.values[childA]?.currentStars, 10)
    }

    /// 無扣星事件的舊兌換：開關關閉時代的兌換，扣星照 1.16 直接進了家庭資料、沒有事件——
    /// 哪裡都找不到配對扣星，退回照常（不然小孩就被扣了兩次）。
    func testRefundWithNoSpendEventAnywhereIsApplied() {
        let result = StarEventLedger.apply(input(base: baseline([(childA, 6, 40)]),
                                                 candidates: dated([refund(child: childA, redemption: UUID(), cost: 4)])))
        XCTAssertEqual(result.values[childA]?.currentStars, 10)
        XCTAssertEqual(result.appliedOrder.count, 1)
    }

    /// 約定撤銷：扣星（`pen:<id>:apply`）被略過 → 撤銷的退回也略過；扣星套用過 → 撤銷照常。
    func testRevokeFollowsThePenaltyApply() {
        let record = UUID()
        let apply = penalty(StarEventSource.penaltyApply(penaltyId: record), child: childA, delta: -5)
        let revoke = penalty(StarEventSource.penaltyRevoke(penaltyId: record), child: childA, delta: 5)
        var decided = DecidedStarEventSet()
        decided.record(apply.id, .skipped, day: ExtDay.day(for: now))
        let skipped = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                  candidates: dated([revoke]), decided: decided))
        XCTAssertEqual(skipped.values[childA]?.currentStars, 10)
        XCTAssertEqual(skipped.skippedWithPairedDebit.map(\.id), [revoke.id])

        var applied = AppliedStarEventSet()
        applied.insert(apply.id, firstSeenDay: ExtDay.day(for: now))
        let normal = StarEventLedger.apply(input(base: baseline([(childA, 5, 40)]),
                                                 candidates: dated([revoke]), applied: applied))
        XCTAssertEqual(normal.values[childA]?.currentStars, 10)
    }

    /// 補救：扣星被略過 → 補救的退回也略過；補救＋撤銷同一個約定時兩筆都跟著扣星走。
    func testMakeupFollowsThePenaltyApply() {
        let record = UUID()
        let apply = penalty(StarEventSource.penaltyApply(penaltyId: record), child: childA, delta: -6)
        let makeup = penalty(StarEventSource.penaltyMakeup(penaltyId: record), child: childA, delta: 2)
        let revoke = penalty(StarEventSource.penaltyRevoke(penaltyId: record), child: childA, delta: 4)
        var decided = DecidedStarEventSet()
        decided.record(apply.id, .skipped, day: ExtDay.day(for: now))
        let skipped = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                  candidates: dated([makeup, revoke]), decided: decided))
        XCTAssertEqual(skipped.values[childA]?.currentStars, 10)
        XCTAssertEqual(Set(skipped.skippedWithPairedDebit.map(\.id)), [makeup.id, revoke.id])

        // 扣星、補救、撤銷同一批到（都是目前世代）：6 − 6 ＋ 2 ＋ 4 → 淨額 0。
        let together = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                   candidates: dated([revoke, makeup, apply])))
        XCTAssertEqual(together.values[childA]?.currentStars, 10)
        XCTAssertEqual(together.appliedOrder.count, 3)
    }

    /// 扣星被略過時，舊世代的退回**不上卡片**（家長單獨按［套用］＝淨多星），直接跟著略過。
    /// （扣星在等、扣星被核准套用的兩種情況見下面第二輪的測試；名稱照實寫，不再宣稱「任何情況都不上卡」。）
    func testOldGenerationRefundOfASkippedSpendIsNotOfferedOnTheCard() {
        let skippedRedemption = UUID()
        let skippedSpend = spend(child: childA, redemption: skippedRedemption, cost: 4)
        let oldRefund = refund(child: childA, redemption: skippedRedemption, cost: 4, ep: "EPOCH-0")
        var decided = DecidedStarEventSet()
        decided.record(skippedSpend.id, .skipped, day: ExtDay.day(for: now))
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([oldRefund]), decided: decided,
                                                 approvedOldGenerationIds: [oldRefund.id]))
        XCTAssertEqual(result.values[childA]?.currentStars, 10, "家長就算對退回按了［套用］也不能多退")
        XCTAssertTrue(result.needsConfirmation.isEmpty)
        XCTAssertEqual(result.skippedWithPairedDebit.map(\.id), [oldRefund.id])
    }

    /// 成員顯示值（§4.3 第二段）用同一套規則：扣星還在等時，退回不算進畫面。
    func testDisplayValuesLeaveOutARefundWaitingForItsSpend() {
        let redemption = UUID()
        let oldSpend = StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption),
                                         child: childA, dCur: -4, dTot: 0, ep: "EPOCH-0",
                                         by: "member-1", at: t(-60), now: now)
        let values = StarEventLedger.displayValues(input(
            base: baseline([(childA, 10, 40)], clock: t(-600)),
            candidates: dated([oldSpend, refund(child: childA, redemption: redemption, cost: 4, by: "member-1")])))
        XCTAssertEqual(values[childA]?.currentStars, 10)
    }

    // MARK: - 6c. 實測前必修 C 第二輪：扣星與退回的淨額一定是 0

    /// **必須修（驗收判定第 1 條）**：成員在 E1 兌換又拒絕，兩筆都還沒合併就換成 E2。
    /// 第 1 輪卡片上只有扣星、退回等著；家長對扣星按［套用］；第 2 輪扣星套用，**退回在同一輪跟著套用**
    /// ——不再單獨上卡、等家長按預設［略過］（修正前第 2 輪退回上卡，照預設略過就停在 6）。第 3 輪什麼都不變。
    /// 建立者自己記的兩筆（`by: creator`）同一條規則：扣星是這一輪被核准收下的，退回跟著它。
    ///
    /// 負向對照：第二趟的 `followingPair` 改回 `false`（退回照舊過世代檢查）→ 第 2 輪退回上卡、值是 6，這一支必紅。
    func testOldGenerationRefundFollowsTheSpendTheParentApprovesInTheSameRound() {
        for author in ["member-1", StarEvent.creatorAuthor] {
            let redemption = UUID()
            let oldSpend = spend(child: childA, redemption: redemption, cost: 4, ep: "EPOCH-0", by: author)
            let oldRefund = refund(child: childA, redemption: redemption, cost: 4, ep: "EPOCH-0", by: author)
            let base = baseline([(childA, 10, 40)])

            let round1 = StarEventLedger.apply(input(base: base, candidates: dated([oldRefund, oldSpend])))
            XCTAssertEqual(round1.values[childA]?.currentStars, 10, author)
            XCTAssertEqual(round1.needsConfirmation.map(\.id), [oldSpend.id], "\(author)：卡片上只有扣星")
            XCTAssertEqual(round1.waitingForPairedDebit.map(\.id), [oldRefund.id], author)

            // 家長對扣星按［套用］。
            let round2 = StarEventLedger.apply(input(base: base, candidates: dated([oldRefund, oldSpend]),
                                                     approvedOldGenerationIds: [oldSpend.id]))
            XCTAssertEqual(round2.values[childA]?.currentStars, 10, "\(author)：兌換＋拒絕的淨額是 0（修正前是 6）")
            XCTAssertEqual(Set(round2.appliedOrder), [oldSpend.id, oldRefund.id], "\(author)：退回和扣星同一輪套用")
            XCTAssertTrue(round2.needsConfirmation.isEmpty, "\(author)：退回沒有單獨上卡")

            // 第 3 輪（兩筆都已經在 A）：什麼都不變，也沒有卡片。
            let round3 = StarEventLedger.apply(input(
                base: baseline([(childA, round2.values[childA]?.currentStars ?? -1, 40)]),
                candidates: dated([oldRefund, oldSpend]),
                applied: appliedSet(oldSpend.id, oldRefund.id),
                decided: decidedSet((oldSpend.id, .applied))))
            XCTAssertEqual(round3.values[childA]?.currentStars, 10, author)
            XCTAssertTrue(round3.needsConfirmation.isEmpty, author)
        }
    }

    /// 驗收判定裡約定那一條：扣星＋撤銷都在舊世代，家長按［套用］扣星 → 撤銷跟著，最後是 10（修正前是 5）。
    /// 退回比扣星晚一輪才到（家長核准扣星的那一輪退回還沒到）：已決定清單記著扣星是 applied，退回照樣跟著。
    func testPenaltyRevokeFollowsTheApprovedApplyInTheSameRoundOrLater() {
        let record = UUID()
        let oldApply = penalty(StarEventSource.penaltyApply(penaltyId: record), child: childA, delta: -5,
                               ep: "EPOCH-0", by: StarEvent.creatorAuthor)
        let oldRevoke = penalty(StarEventSource.penaltyRevoke(penaltyId: record), child: childA, delta: 5,
                                ep: "EPOCH-0", by: StarEvent.creatorAuthor)
        let together = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                   candidates: dated([oldRevoke, oldApply]),
                                                   approvedOldGenerationIds: [oldApply.id]))
        XCTAssertEqual(together.values[childA]?.currentStars, 10, "約定＋撤銷的淨額是 0（修正前是 5）")
        XCTAssertTrue(together.needsConfirmation.isEmpty)

        // 扣星上一輪就被核准並套用（A ＋ 已決定 applied），撤銷這一輪才到：一樣不上卡。
        let later = StarEventLedger.apply(input(base: baseline([(childA, 5, 40)]),
                                                candidates: dated([oldRevoke]),
                                                applied: appliedSet(oldApply.id),
                                                decided: decidedSet((oldApply.id, .applied))))
        XCTAssertEqual(later.values[childA]?.currentStars, 10)
        XCTAssertTrue(later.needsConfirmation.isEmpty)
    }

    /// **殘留一（驗收判定建議、性質測試 170 個序列）**：退回比扣星先套用（家長在建立者手機拒絕兌換時，成員的扣星
    /// 事件還沒到，配對找不到就照常退）→ 之後扣星以舊世代的身分到了：**跟著套用、不上卡**，淨額回到 0。
    /// 退回是家長在卡片上核准過的（已決定清單 applied、這一輪還沒進 A）也一樣；成員在 §6.5 捨棄過的扣星也一樣。
    ///
    /// 負向對照：第一趟的「退回已套用 → 扣星跟著套用」拿掉 → 扣星上卡、家長照預設略過就淨多 4，這一支必紅。
    func testSpendArrivingAfterItsRefundWasAppliedIsAppliedWithoutACard() {
        let redemption = UUID()
        let refundId = refund(child: childA, redemption: redemption, cost: 4).id
        let lateSpend = spend(child: childA, redemption: redemption, cost: 4, ep: "EPOCH-0", by: "member-1")
        // 退回先進了 A：伺服器上已經是 10＋4＝14。
        let result = StarEventLedger.apply(input(base: baseline([(childA, 14, 40)]),
                                                 candidates: dated([lateSpend]),
                                                 applied: appliedSet(refundId)))
        XCTAssertEqual(result.values[childA]?.currentStars, 10, "兌換＋拒絕的淨額是 0（修正前扣星上卡，預設略過就停在 14）")
        XCTAssertEqual(result.appliedOrder, [lateSpend.id])
        XCTAssertTrue(result.needsConfirmation.isEmpty, "扣星不給家長單獨略過")

        let approvedRefund = StarEventLedger.apply(input(base: baseline([(childA, 14, 40)]),
                                                         candidates: dated([lateSpend]),
                                                         decided: decidedSet((refundId, .applied))))
        XCTAssertEqual(approvedRefund.values[childA]?.currentStars, 10)

        let discardedButRefunded = StarEventLedger.apply(input(base: baseline([(childA, 14, 40)]),
                                                               candidates: dated([lateSpend.markedDiscarded()]),
                                                               applied: appliedSet(refundId)))
        XCTAssertEqual(discardedButRefunded.values[childA]?.currentStars, 10, "捨棄標記蓋不過已套用的退回")
        XCTAssertTrue(discardedButRefunded.skippedDiscardedByMember.isEmpty)
    }

    /// 第三輪（性質測試種子 1464、1559 抓到的）：扣星跟著已套用的退回，但這一輪小孩正在刪除中（不在 knownChildIds）
    /// → 扣星先保留（heldForMissingChild），而且標在 `followingPair`——呼叫端據此**不**把家長在舊世代卡上按的［略過］
    /// 記進已決定清單（記了就永遠擋住它，小孩復原後淨多 cost）。同一個標記也涵蓋「退回跟著核准過的扣星」；
    /// F25（建立者的舊世代退回、扣星更早就照一般規則扣過）照舊上卡、不標——家長在卡上的決定要算數。
    func testPairFollowersAreMarkedEvenWhenHeldForAChildBeingDeleted() {
        let redemption = UUID()
        let refundId = refund(child: childA, redemption: redemption, cost: 4).id
        let lateSpend = spend(child: childA, redemption: redemption, cost: 4, ep: "EPOCH-0", by: StarEvent.creatorAuthor)
        let held = StarEventLedger.apply(input(base: baseline([(childA, 14, 40)]),
                                               candidates: dated([lateSpend]),
                                               applied: appliedSet(refundId),
                                               children: [childB]))
        XCTAssertEqual(held.heldForMissingChild.map(\.id), [lateSpend.id], "小孩刪除中：先保留")
        XCTAssertTrue(held.needsConfirmation.isEmpty, "不上卡")
        XCTAssertEqual(held.followingPair, [lateSpend.id], "跟著已套用的退回——家長的［略過］不可以記")

        // 退回跟著家長核准過的扣星（已決定清單是 applied），這一輪小孩一樣在刪除中：一樣標記。
        let approvedRedemption = UUID()
        let debit = spend(child: childA, redemption: approvedRedemption, cost: 3)
        let credit = refund(child: childA, redemption: approvedRedemption, cost: 3, ep: "EPOCH-0")
        let follower = StarEventLedger.apply(input(base: baseline([(childA, 7, 40)]),
                                                   candidates: dated([credit]),
                                                   applied: appliedSet(debit.id),
                                                   decided: decidedSet((debit.id, .applied)),
                                                   children: [childB]))
        XCTAssertEqual(follower.heldForMissingChild.map(\.id), [credit.id])
        XCTAssertEqual(follower.followingPair, [credit.id])

        // F25：同一筆退回、扣星更早就照一般規則扣過（沒被核准）→ 照舊上卡，不標記。
        let f25 = StarEventLedger.apply(input(base: baseline([(childA, 7, 40)]),
                                              candidates: dated([credit]),
                                              applied: appliedSet(debit.id)))
        XCTAssertEqual(f25.needsConfirmation.map(\.id), [credit.id])
        XCTAssertTrue(f25.followingPair.isEmpty)
    }

    /// 退回在舊世代卡上被家長**單獨**略過（當時找不到扣星）→ 扣星之後到時跟著略過（淨額 0，不是淨少 cost）；
    /// 約定的另一筆退回（補救）之後才到、扣星也還沒到：跟著被略過的那一筆略過。
    func testSpendWhoseRefundWasSkippedAloneIsSkippedToo() {
        let redemption = UUID()
        let refundId = refund(child: childA, redemption: redemption, cost: 4).id
        let lateSpend = spend(child: childA, redemption: redemption, cost: 4, ep: epoch, by: "member-1")
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([lateSpend]),
                                                 decided: decidedSet((refundId, .skipped))))
        XCTAssertEqual(result.values[childA]?.currentStars, 10)
        XCTAssertEqual(result.skippedWithPairedCredit.map(\.id), [lateSpend.id])
        XCTAssertEqual(result.pairSkipped.map(\.id), [lateSpend.id], "呼叫端要把它記成略過")

        let record = UUID()
        let revokeId = penalty(StarEventSource.penaltyRevoke(penaltyId: record), child: childA, delta: 3).id
        let makeup = penalty(StarEventSource.penaltyMakeup(penaltyId: record), child: childA, delta: 2)
        let sibling = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                  candidates: dated([makeup]),
                                                  decided: decidedSet((revokeId, .skipped))))
        XCTAssertEqual(sibling.values[childA]?.currentStars, 10, "同一筆約定的撤銷被略過：補救也跟著略過")
        XCTAssertEqual(sibling.skippedWithPairedDebit.map(\.id), [makeup.id])
    }

    /// **殘留二（ledger 那一側）**：成員在 §6.5 捨棄的扣星（`discarded`）→ 以略過結案（呼叫端記進已決定清單），
    /// 同一批、或之後才到的退回跟著略過——兌換內容已經合併進家庭資料、家長之後按「拒絕」也不會淨多星。
    /// 家長先前在卡片上對這筆扣星按過［套用］的，照核准套用（退回跟著，淨額一樣是 0）。
    ///
    /// 負向對照：第一趟不看 `discarded` → 扣星上卡、退回等著；成員記錄上的扣星若因此消失（修正前的 `events: []`），
    /// 退回找不到配對就照常退 → 淨多 4（`MemberActivationTests` 那一支釘住成員那一側）。
    func testSpendDiscardedByTheMemberIsSkippedAndItsRefundFollows() {
        let redemption = UUID()
        let discarded = spend(child: childA, redemption: redemption, cost: 4, ep: "EPOCH-0", by: "member-1")
            .markedDiscarded()
        let laterRefund = refund(child: childA, redemption: redemption, cost: 4)

        let sameBatch = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                    candidates: dated([laterRefund, discarded])))
        XCTAssertEqual(sameBatch.values[childA]?.currentStars, 10)
        XCTAssertEqual(sameBatch.skippedDiscardedByMember.map(\.id), [discarded.id])
        XCTAssertEqual(sameBatch.skippedWithPairedDebit.map(\.id), [laterRefund.id])
        XCTAssertTrue(sameBatch.needsConfirmation.isEmpty, "捨棄的扣星不上卡")
        XCTAssertEqual(Set(sameBatch.pairSkipped.map(\.id)), [discarded.id, laterRefund.id])

        // 扣星的略過記下之後（已決定清單），退回才到。
        let later = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                candidates: dated([laterRefund]),
                                                decided: decidedSet((discarded.id, .skipped))))
        XCTAssertEqual(later.values[childA]?.currentStars, 10, "修正前：找不到配對扣星就照常退 → 14")

        let approved = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                   candidates: dated([laterRefund, discarded]),
                                                   approvedOldGenerationIds: [discarded.id]))
        XCTAssertEqual(approved.values[childA]?.currentStars, 10, "家長核准過：扣星＋退回一起套用")
        XCTAssertEqual(approved.appliedOrder.count, 2)
    }

    /// 成員記的舊世代退回跟著扣星走、不看自己的世代（成員寫不進家庭記錄，它不可能照 1.16 上傳過）：
    /// 扣星早就照一般規則扣過 → 照常退；哪裡都找不到扣星（開關關閉時代的舊兌換）→ 照常退，不變成星星遺失。
    func testMemberOldGenerationRefundFollowsItsSpendAcrossGenerations() {
        let redemption = UUID()
        let spendId = spend(child: childA, redemption: redemption, cost: 4).id
        let memberRefund = refund(child: childA, redemption: redemption, cost: 4, ep: "EPOCH-0", by: "member-1")
        let settled = StarEventLedger.apply(input(base: baseline([(childA, 6, 40)]),
                                                  candidates: dated([memberRefund]),
                                                  applied: appliedSet(spendId)))
        XCTAssertEqual(settled.values[childA]?.currentStars, 10)
        XCTAssertTrue(settled.needsConfirmation.isEmpty)

        let offEra = StarEventLedger.apply(input(base: baseline([(childA, 6, 40)]),
                                                 candidates: dated([refund(child: childA, redemption: UUID(), cost: 4,
                                                                           ep: "EPOCH-0", by: "member-1")])))
        XCTAssertEqual(offEra.values[childA]?.currentStars, 10, "開關關閉時代的舊兌換：扣星已直接進家庭資料，退回照常")
    }

    /// 規格 §4.9 的已知例外（建立者的舊世代退回）：扣星早就照一般規則扣過、沒被家長核准過 → 退回**照舊上卡**讓家長
    /// 決定。它可能是開關關閉那一輪還沒發布、已經照 1.16 上傳過的退回（建議一的情境），自動套用＝重複加星。
    /// 扣星被核准過、或和退回同一輪收下（扣星是目前世代，退回只是記的那一台還沒同步到新世代）→ 退回跟著扣星。
    func testCreatorOldGenerationRefundOfASpendSettledEarlierStillGoesToTheCard() {
        let redemption = UUID()
        let creatorSpend = spend(child: childA, redemption: redemption, cost: 4)
        let creatorRefund = refund(child: childA, redemption: redemption, cost: 4, ep: "EPOCH-0")

        let card = StarEventLedger.apply(input(base: baseline([(childA, 6, 40)]),
                                               candidates: dated([creatorRefund]),
                                               applied: appliedSet(creatorSpend.id)))
        XCTAssertEqual(card.values[childA]?.currentStars, 6)
        XCTAssertEqual(card.needsConfirmation.map(\.id), [creatorRefund.id])

        let approved = StarEventLedger.apply(input(base: baseline([(childA, 6, 40)]),
                                                   candidates: dated([creatorRefund]),
                                                   applied: appliedSet(creatorSpend.id),
                                                   decided: decidedSet((creatorSpend.id, .applied))))
        XCTAssertEqual(approved.values[childA]?.currentStars, 10)

        let sameRound = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                    candidates: dated([creatorRefund, creatorSpend])))
        XCTAssertEqual(sameRound.values[childA]?.currentStars, 10, "扣星是目前世代、同一輪收下：退回跟著")
        XCTAssertEqual(sameRound.appliedOrder.count, 2)
    }

    /// 同一筆退回同時有成員與建立者各記一份（兩邊都按了拒絕）：只要有一份是成員的，就照成員的規則——
    /// 兩份各走各的規則會讓同一個 id 一份上卡片、一份被套用。
    func testRefundRecordedByBothAMemberAndTheCreatorFollowsTheMemberRule() {
        let redemption = UUID()
        let spendId = spend(child: childA, redemption: redemption, cost: 4).id
        let creatorCopy = refund(child: childA, redemption: redemption, cost: 4, ep: "EPOCH-0")
        let memberCopy = refund(child: childA, redemption: redemption, cost: 4, ep: "EPOCH-0", by: "member-1")
        let result = StarEventLedger.apply(input(base: baseline([(childA, 6, 40)]),
                                                 candidates: [DatedStarEvent(event: creatorCopy, serverSeenAt: t(-10)),
                                                              DatedStarEvent(event: memberCopy, serverSeenAt: now)],
                                                 applied: appliedSet(spendId)))
        XCTAssertEqual(result.values[childA]?.currentStars, 10)
        XCTAssertEqual(result.appliedOrder, [creatorCopy.id])
        XCTAssertTrue(result.needsConfirmation.isEmpty, "同一個 id 不會一份上卡、一份套用")
        XCTAssertEqual(result.skippedDuplicateInBatch.count, 1)
    }

    /// 規格 §9 F27 (e)（性質測試排查種子 3028 那一類）：同一筆退回有成員記的一份（重開之後拒絕、目前世代），也有建立者
    /// **在最後一次關閉之前**記的一份（舊世代）——建立者那一份的效果可能已經在關閉期間照 1.16 上傳進了家庭資料。整個 id 照
    /// 建立者的舊世代退回處理：扣星早就扣過 → 上卡（建立者那一份代表），成員那一份是批內重複，這一輪一顆都不加。
    /// 家長按［略過］（預設）→ 兩份都落在已決定；按［套用］→ 只套用一次。
    /// 建立者那一份的 `ep` 可以是關閉那一刻的 epoch，也可以是更早、關閉之前開著就換掉的 epoch（只看 closedEpochs 抓不到）。
    ///
    /// 負向對照：第二趟不看關閉紀錄（`preCloseCreatorCreditIds` 恆空）→ 兩種 ep 都照成員的規則套用（10），這一支必紅。
    func testRefundWithAPreCloseCreatorCopyGoesToTheCardEvenWhenAMemberAlsoRecordedIt() {
        let redemption = UUID()
        let spendId = spend(child: childA, redemption: redemption, cost: 4).id
        // 最後一次關閉在 EPOCH-C；關閉之後換過一次（重開換世代）＝目前的 EPOCH-1。
        let history = SwitchCloseHistory(closedEpochs: ["EPOCH-C"], epochsSinceClose: [epoch])
        let memberCopy = refund(child: childA, redemption: redemption, cost: 4, by: "member-1")
        for creatorEpoch in ["EPOCH-C", "EPOCH-B"] {
            let creatorCopy = refund(child: childA, redemption: redemption, cost: 4, ep: creatorEpoch)
            // 成員那一份先到（成員記錄的伺服器時間比建立者這一輪的 now 早）。
            let candidates = [DatedStarEvent(event: memberCopy, serverSeenAt: t(-60)),
                              DatedStarEvent(event: creatorCopy, serverSeenAt: now)]
            var card = input(base: baseline([(childA, 10, 40)]), candidates: candidates, applied: appliedSet(spendId))
            card.closeHistory = history
            let result = StarEventLedger.apply(card)
            XCTAssertEqual(result.values[childA]?.currentStars, 10, "\(creatorEpoch)：不照成員的規則自動套用（修正前 14）")
            XCTAssertTrue(result.appliedOrder.isEmpty, creatorEpoch)
            XCTAssertEqual(result.needsConfirmation.map(\.id), [creatorCopy.id], "\(creatorEpoch)：整個 id 上卡，建立者那一份代表")
            XCTAssertEqual(result.needsConfirmation.first?.isMemberAuthored, false)
            XCTAssertEqual(result.skippedDuplicateInBatch.map(\.id), [memberCopy.id], "成員那一份是批內重複（每一筆候選都有桶子）")

            // 家長按［略過］（預設）→ 下一輪兩份都已決定，一顆都不加。
            var skipped = input(base: baseline([(childA, 10, 40)]), candidates: candidates, applied: appliedSet(spendId),
                                decided: decidedSet((creatorCopy.id, .skipped)))
            skipped.closeHistory = history
            let afterSkip = StarEventLedger.apply(skipped)
            XCTAssertEqual(afterSkip.values[childA]?.currentStars, 10)
            XCTAssertEqual(afterSkip.skippedAlreadyDecided.count, 2)

            // 家長按［套用］→ 只套用一次。
            var approved = input(base: baseline([(childA, 10, 40)]), candidates: candidates, applied: appliedSet(spendId),
                                 approvedOldGenerationIds: [creatorCopy.id])
            approved.closeHistory = history
            let afterApply = StarEventLedger.apply(approved)
            XCTAssertEqual(afterApply.values[childA]?.currentStars, 14)
            XCTAssertEqual(afterApply.appliedOrder, [creatorCopy.id])
        }
    }

    /// 同一條規則的另一側：建立者那一份是**最後一次關閉之後**才記的（`ep` 在關閉之後的 epoch 裡，之後開著又換過世代），
    /// 或這個家庭沒關過——它的效果不可能在關閉期間照 1.16 上傳過，照舊「有一份是成員記的就照成員的規則」（跟著已扣過的
    /// 扣星套用、不上卡）。
    func testRefundWithACreatorCopyRecordedAfterTheLastCloseStillFollowsTheMemberRule() {
        let redemption = UUID()
        let spendId = spend(child: childA, redemption: redemption, cost: 4).id
        let memberCopy = refund(child: childA, redemption: redemption, cost: 4, by: "member-1")
        let creatorCopy = refund(child: childA, redemption: redemption, cost: 4, ep: "EPOCH-R")
        let candidates = [DatedStarEvent(event: memberCopy, serverSeenAt: t(-60)),
                          DatedStarEvent(event: creatorCopy, serverSeenAt: now)]
        for history in [SwitchCloseHistory(closedEpochs: ["EPOCH-C"], epochsSinceClose: ["EPOCH-R", epoch]), .none] {
            var afterClose = input(base: baseline([(childA, 6, 40)]), candidates: candidates, applied: appliedSet(spendId))
            afterClose.closeHistory = history
            let result = StarEventLedger.apply(afterClose)
            XCTAssertEqual(result.values[childA]?.currentStars, 10)
            XCTAssertTrue(result.needsConfirmation.isEmpty)
            XCTAssertEqual(result.appliedOrder, [memberCopy.id])
        }
    }

    /// `SwitchCloseHistory.isBeforeLastClose`：沒關過一律 false；關過 → 關閉之後才出現的 epoch 是 false，其餘是 true。
    func testSwitchCloseHistoryJudgesEpochsBeforeTheLastClose() {
        XCTAssertFalse(SwitchCloseHistory.none.isBeforeLastClose("E1"))
        let history = SwitchCloseHistory(closedEpochs: ["E2"], epochsSinceClose: ["E3", "E4"])
        XCTAssertTrue(history.isBeforeLastClose("E2"), "關閉那一刻")
        XCTAssertTrue(history.isBeforeLastClose("E1"), "更早")
        XCTAssertFalse(history.isBeforeLastClose("E3"))
        XCTAssertFalse(history.isBeforeLastClose("E4"))
    }

    /// 兩個方向的對應表逐字對稱：每一個退回 src 的配對扣星，它的配對退回裡一定有這個 src，反之亦然。
    func testPairedCreditsIsTheExactInverseOfPairedDebit() {
        let redemption = UUID()
        let record = UUID()
        XCTAssertEqual(StarEventSource.pairedCredits(of: StarEventSource.rewardSpend(redemptionId: redemption)),
                       [StarEventSource.rewardRefund(redemptionId: redemption)])
        XCTAssertEqual(Set(StarEventSource.pairedCredits(of: StarEventSource.penaltyApply(penaltyId: record))),
                       [StarEventSource.penaltyRevoke(penaltyId: record), StarEventSource.penaltyMakeup(penaltyId: record)])
        for credit in [StarEventSource.rewardRefund(redemptionId: redemption),
                       StarEventSource.penaltyRevoke(penaltyId: record),
                       StarEventSource.penaltyMakeup(penaltyId: record)] {
            let debit = try? XCTUnwrap(StarEventSource.pairedDebit(of: credit))
            XCTAssertTrue(StarEventSource.pairedCredits(of: debit ?? "").contains(credit), credit)
        }
        for src in [StarEventSource.rewardRefund(redemptionId: redemption), StarEventSource.taskAward(assignmentId: UUID(), day: today),
                    "rdm:不是UUID:spend", "pen::apply", "rdm:\(redemption.uuidString):spend:extra", ""] {
            XCTAssertTrue(StarEventSource.pairedCredits(of: src).isEmpty, src)
        }
    }

    /// `discarded` 只在為真時寫進線上格式；舊資料（沒有這個 key）解出來是 false，一來一回不掉。
    func testDiscardedMarkerIsOnlyWrittenWhenSet() throws {
        let plain = spend(child: childA, redemption: UUID(), cost: 3)
        let plainKeys = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.snapshotEncoder.encode(plain)) as? [String: Any]).keys
        XCTAssertFalse(plainKeys.contains("discarded"), "沒有標記的事件線上格式和以前逐字相同")
        let marked = plain.markedDiscarded()
        let data = try JSONEncoder.snapshotEncoder.encode(marked)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["discarded"] as? Bool, true)
        let decoded = try JSONDecoder.snapshotDecoder.decode(StarEvent.self, from: data)
        XCTAssertEqual(decoded, marked)
        XCTAssertEqual(decoded.id, plain.id, "id 由 src 決定，標記不改 id")
        XCTAssertFalse(try JSONDecoder.snapshotDecoder.decode(StarEvent.self,
                                                              from: JSONEncoder.snapshotEncoder.encode(plain)).discarded)
    }

    // MARK: - 7. §4.4 I3 年齡、窗口與修剪

    /// 年齡以**伺服器時間**為準，不以成員給的 `at` 為準（`at` 可能被調快的時鐘拉到未來）。
    func testAgeUsesServerTimeNotTheEventTimestamp() {
        let fastClock = StarEvent.general(src: "adj:fast", child: childA, dCur: 5, dTot: 5,
                                          ep: epoch, by: "m1", at: t(0), now: now)
        let old = StarEvent.general(src: "adj:old", child: childA, dCur: 7, dTot: 7,
                                    ep: epoch, by: "m1", at: now, now: now)

        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: [
            DatedStarEvent(event: fastClock, serverSeenAt: t(-5 * 86_400)),   // 伺服器說 5 天前 → 接受
            DatedStarEvent(event: old, serverSeenAt: t(-95 * 86_400))         // 伺服器說 95 天前 → 過期
        ]))
        XCTAssertEqual(result.values[childA]?.currentStars, 15)
        XCTAssertEqual(result.expired.map(\.id), [old.id])
    }

    /// 1.17.1 第二輪（D）：成員端顯示值（`ignoresAcceptanceWindow`）不套接受窗口——第 91 天的保留事件仍算進顯示值；
    /// 建立者套用（預設）照舊以伺服器時間計齡。
    func testMemberDisplayIgnoresTheAcceptanceWindow() {
        let keep = StarEvent.general(src: "adj:keep", child: childA, dCur: 5, dTot: 5,
                                     ep: epoch, by: "m1", at: t(-91 * 86_400), now: now)
        let dated = [DatedStarEvent(event: keep, serverSeenAt: t(-91 * 86_400))]
        var memberInput = input(base: baseline([(childA, 37, 50)]), candidates: dated, clockPolicy: .keepCanonical)
        memberInput.ignoresAcceptanceWindow = true
        XCTAssertEqual(StarEventLedger.displayValues(memberInput)[childA]?.currentStars, 42, "第 91 天仍含 K")

        let creator = StarEventLedger.apply(input(base: baseline([(childA, 37, 50)]), candidates: dated))
        XCTAssertEqual(creator.expired.map(\.id), [keep.id], "建立者套用照舊計齡")
        XCTAssertEqual(creator.values[childA]?.currentStars, 37)
    }

    func testCreatorQuietNeedsADayAndWaitingStars() {
        let now = t(0)
        XCTAssertEqual(MemberCreatorQuiet.make(lastPublishedAt: t(-8 * 86_400 - 60), now: now, pendingStars: 4),
                       MemberCreatorQuiet(days: 8, stars: 4))
        XCTAssertEqual(MemberCreatorQuiet.make(lastPublishedAt: t(-8 * 86_400), now: now, pendingStars: 4)?.showsBanner, true)
        XCTAssertEqual(MemberCreatorQuiet.make(lastPublishedAt: t(-3 * 86_400), now: now, pendingStars: 4)?.showsBanner, false,
                       "設定頁寫、總覽要 7 天以上才出橫幅")
        XCTAssertNil(MemberCreatorQuiet.make(lastPublishedAt: t(-3_600), now: now, pendingStars: 4), "不到一天")
        XCTAssertNil(MemberCreatorQuiet.make(lastPublishedAt: t(-9 * 86_400), now: now, pendingStars: 0), "沒有在等的星星")
        XCTAssertNil(MemberCreatorQuiet.make(lastPublishedAt: nil, now: now, pendingStars: 4))
    }

    /// 接受窗口＝保留期 − 30 天，§2.3 縮減時兩者一起縮。
    func testAcceptanceWindowShrinksWithRetention() {
        XCTAssertEqual(AppliedStarEventSet.acceptanceWindowDays(retentionDays: 120), 90)
        XCTAssertEqual(AppliedStarEventSet.acceptanceWindowDays(retentionDays: 90), 60)

        let event = award(child: childA, assignment: UUID(), stars: 5)
        let seenAt = t(-70 * 86_400)
        let wide = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                               candidates: [DatedStarEvent(event: event, serverSeenAt: seenAt)],
                                               retentionDays: 120))
        XCTAssertEqual(wide.values[childA]?.currentStars, 15)

        let narrow = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: [DatedStarEvent(event: event, serverSeenAt: seenAt)],
                                                 retentionDays: 90))
        XCTAssertEqual(narrow.values[childA]?.currentStars, 10)
        XCTAssertEqual(narrow.expired.map(\.id), [event.id])
    }

    /// 1.17.1 第二輪 F13：裝置時鐘早於 2026-01-01（epochStart）時，`ExtDay.day` 夾成 0；
    /// 不可以因此把事件算成「幾百天前」而全部判過期。
    func testClockBeforeEpochStartIsTreatedAsWithinTheWindow() {
        let beforeEpoch = ExtDay.epochStart.addingTimeInterval(-200 * 86_400)   // 2025 年中
        // 成員端：事件在時鐘設錯時記下（serverSeenAt＝自己的 at），之後時鐘改回正確。
        XCTAssertTrue(StarEventLedger.isWithinAcceptanceWindow(serverSeenAt: beforeEpoch, now: now))
        // 現在的時鐘設錯，事件時間是真的。
        XCTAssertTrue(StarEventLedger.isWithinAcceptanceWindow(serverSeenAt: t(-95 * 86_400), now: beforeEpoch))
        // 兩端都正常時照舊：95 天前過期。
        XCTAssertFalse(StarEventLedger.isWithinAcceptanceWindow(serverSeenAt: t(-95 * 86_400), now: now))

        // 成員顯示值（`displayValues`，serverSeenAt＝min(at, now)）：時鐘設錯時記的 +5 仍然算進去。
        let wrongClock = StarEvent.general(src: "adj:wrong-clock", child: childA, dCur: 5, dTot: 5,
                                           ep: epoch, by: "m1", at: beforeEpoch, now: beforeEpoch)
        let display = StarEventLedger.displayValues(input(
            base: baseline([(childA, 10, 40)]),
            candidates: [DatedStarEvent(event: wrongClock, serverSeenAt: min(wrongClock.at, now))]))
        XCTAssertEqual(display[childA]?.currentStars, 15)
    }

    /// ledger 的接受窗口：A 裡的 id 被修掉之後，**以同一個伺服器時間**再送來的同一筆事件已經超過接受窗口，不會被重新套用。
    /// 1.17.2（X1）：這一支只釘 ledger 的窗口。規格 §4.4 I3 以前據此主張「id 被修剪時事件年齡一定已經超過 90 天」——
    /// 不成立（成員記錄被重寫後伺服器時間會變新）；修剪的例外現在靠「保留還在 active 成員記錄上的 id」
    /// （`CreatorEventPins`）與成員端的 upAt 規則（`MemberOutboxResolution.resolvedBySibling`），見
    /// `TimeTravelLongIdleScenarioTests` 的 X1 兩支。
    func testPrunedAppliedIdCannotComeBackBecauseTheEventIsAlreadyExpired() {
        let event = award(child: childA, assignment: UUID(), stars: 5)
        let seenAt = t(-121 * 86_400)

        var applied = AppliedStarEventSet()
        applied.insert(event.id, firstSeenDay: ExtDay.day(for: seenAt))
        applied.prune(today: ExtDay.day(for: now), retentionDays: 120)
        XCTAssertFalse(applied.contains(event.id), "前提：id 已經被修掉")

        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: [DatedStarEvent(event: event, serverSeenAt: seenAt)],
                                                 applied: applied))
        XCTAssertEqual(result.values[childA]?.currentStars, 10)
        XCTAssertEqual(result.expired.map(\.id), [event.id])
    }

    /// §2.3：A 到上限就停止接受新事件（而不是修剪窗口內的 id）。
    func testAtCapacityNewEventsAreRefusedNotApplied() {
        var applied = AppliedStarEventSet()
        let day = ExtDay.day(for: now)
        for _ in 0 ..< AppliedStarEventSet.capacity { applied.insert(UUID(), firstSeenDay: day) }
        XCTAssertTrue(applied.isAtCapacity)

        let event = award(child: childA, assignment: UUID(), stars: 5)
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([event]), applied: applied))
        XCTAssertEqual(result.values[childA]?.currentStars, 10)
        XCTAssertEqual(result.refusedAtCapacity.map(\.id), [event.id])
        XCTAssertEqual(applied.count, AppliedStarEventSet.capacity, "不修剪窗口內的 id")
    }

    // MARK: - 8. §4.2 全勤暫存器

    /// §4.5「全勤獎勵同一天關掉又打開」：暫存器取最終金額，差額只算一次。
    func testDailyBonusToggledOffAndOnConvergesToTheFinalAmount() {
        let events = [bonus(child: childA, amount: 3, at: t(10)),
                      bonus(child: childA, amount: 0, at: t(20)),
                      bonus(child: childA, amount: 3, at: t(30))]
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated(events)))
        XCTAssertEqual(result.values[childA]?.currentStars, 13)
        XCTAssertEqual(result.values[childA]?.totalStarsEarned, 43)
        XCTAssertEqual(result.register.amount(childId: childA, dayKey: today), 3)
        XCTAssertEqual(result.newlyApplied.count, 3, "贏家與輸家的 id 都要進 A，否則輸家永遠留在成員 outbox")
    }

    /// Stepper 3→4→3→4：只算「當天最終金額」的差額。
    func testDailyBonusStepperBackAndForthOnlyCountsTheFinalAmount() {
        let events = [bonus(child: childA, amount: 3, at: t(10)),
                      bonus(child: childA, amount: 4, at: t(20)),
                      bonus(child: childA, amount: 3, at: t(30)),
                      bonus(child: childA, amount: 4, at: t(40))]
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated(events)))
        XCTAssertEqual(result.values[childA]?.currentStars, 14)
        XCTAssertEqual(result.register.byChild[childA]?[today]?.at, t(40))
    }

    /// §4.5「兩台同一天各發一次」：不是加兩次，而是收斂成當天的金額。
    func testTwoDevicesIssuingTheSameDayBonusOnlyCountOnce() {
        let deviceOne = bonus(child: childA, amount: 3, at: t(10))
        let deviceTwo = bonus(child: childA, amount: 3, at: t(20))
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([deviceOne, deviceTwo])))
        XCTAssertEqual(result.values[childA]?.currentStars, 13)
        XCTAssertEqual(result.supersededBonus.map(\.id), [deviceOne.id])
        XCTAssertEqual(Set(result.newlyApplied.keys), [deviceOne.id, deviceTwo.id])
    }

    /// **亂序重放不可以把已經撤銷的全勤加回來**（F1 的第三號風險）。
    /// 暫存器已經被 t(500) 的撤銷決定過，後到的 t(200)（金額 3）必須 δ＝0。
    func testAnOlderBonusEventDoesNotResurrectARevokedBonus() {
        var register = DailyBonusRegister()
        register.set(DailyBonusRegister.Slot(amount: 0, opId: UUID(), at: t(500)), childId: childA, dayKey: today)

        let lateArrival = bonus(child: childA, amount: 3, at: t(200))
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([lateArrival]), register: register))
        XCTAssertEqual(result.values[childA]?.currentStars, 10)
        XCTAssertEqual(result.register.amount(childId: childA, dayKey: today), 0)
        XCTAssertEqual(result.supersededBonus.map(\.id), [lateArrival.id])
        XCTAssertNotNil(result.newlyApplied[lateArrival.id], "過時的事件也要進 A，否則永遠留在 outbox")
    }

    /// PR3 寫出的舊 JSON 沒有 `at`（解出 nil）：視為 `.distantPast`，照常被新事件決定。
    func testBonusSlotWithoutTimestampIsTreatedAsDistantPast() {
        var register = DailyBonusRegister()
        register.set(DailyBonusRegister.Slot(amount: 2, opId: UUID()), childId: childA, dayKey: today)

        let event = bonus(child: childA, amount: 5, at: t(100))
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([event]), register: register))
        XCTAssertEqual(result.values[childA]?.currentStars, 13, "δ＝5 − 2")
        XCTAssertEqual(result.register.byChild[childA]?[today]?.at, t(100))
    }

    /// PR3 的舊 JSON（沒有 `at`）仍然解得開，`at` 是 nil。
    func testBonusSlotDecodesFromPR3JSONWithoutTimestamp() throws {
        let json = Data("{\"\(childA.uuidString)\":{\"\(today)\":{\"amount\":3,\"opId\":\"\(UUID().uuidString)\"}}}".utf8)
        let register = try JSONDecoder.snapshotDecoder.decode(DailyBonusRegister.self, from: json)
        XCTAssertEqual(register.amount(childId: childA, dayKey: today), 3)
        XCTAssertNil(register.byChild[childA]?[today]?.at)
    }

    /// 暫存器只保留 7 天。1.17.1 第二輪（H）：更舊的 bonusset **照一般事件套用**（δ＝金額）、進 A，不寫回暫存器；
    /// `staleBonus` 只留診斷。修正前這一支釘的是「視為已決定、不套用」：建立者超過 7 天沒開，成員的全勤星就靜默消失（B1）。
    func testBonusOlderThanTheRegisterWindowIsAppliedAsAGeneralEvent() {
        let oldDay = StarEventLedger.dayKey(t(-9 * 86_400), calendar: calendar)
        let event = bonus(child: childA, day: oldDay, amount: 3, at: t(-9 * 86_400))
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated([event])))
        XCTAssertEqual(result.values[childA]?.currentStars, 13)
        XCTAssertEqual(result.values[childA]?.totalStarsEarned, 43)
        XCTAssertEqual(result.staleBonus.map(\.id), [event.id], "診斷")
        XCTAssertNotNil(result.newlyApplied[event.id], "進 A，成員才會從 outbox 移除它（I5）")
        XCTAssertNil(result.register.byChild[childA]?[oldDay], "暫存器不寫窗口外的格子")
    }

    /// H 的規格測試：成員第 1 天全勤 +2，建立者第 8 天才讀到（伺服器時間＝成員記錄的修改時間）→ canonical +2；
    /// 成員第 8 天的顯示值（同一個純函式、不套接受窗口）也仍含 +2。
    func testMemberBonusFromDay1ReadByTheCreatorOnDay8StillCounts() {
        let day1 = t(-7 * 86_400)
        let event = StarEvent.bonusSet(child: childA, dayKey: StarEventLedger.dayKey(day1, calendar: calendar),
                                       amount: 2, ep: epoch, by: "m1", at: day1, now: day1)
        let creator = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                  candidates: [DatedStarEvent(event: event, serverSeenAt: now)]))
        XCTAssertEqual(creator.values[childA]?.currentStars, 12, "canonical +2")
        XCTAssertEqual(creator.values[childA]?.totalStarsEarned, 42)
        XCTAssertNotNil(creator.newlyApplied[event.id])

        var member = input(base: baseline([(childA, 10, 40)]),
                           candidates: [DatedStarEvent(event: event, serverSeenAt: min(event.at, now))],
                           clockPolicy: .keepCanonical)
        member.ignoresAcceptanceWindow = true
        XCTAssertEqual(StarEventLedger.displayValues(member)[childA]?.currentStars, 12, "成員第 8 天顯示值仍含 +2")
        XCTAssertEqual(StarEventLedger.lateBonusEvents([event], now: now, calendar: calendar).map(\.id), [event.id],
                       "成員狀態卡的診斷計數")
    }

    /// 同一個窗口外的日子先設 2、再撤銷成 0：當天最後一筆（0）才算數，δ＝0；兩筆都進 A。
    func testStaleBonusDayUsesItsLastAmountOnly() {
        let oldDay = StarEventLedger.dayKey(t(-10 * 86_400), calendar: calendar)
        let set = bonus(child: childA, day: oldDay, amount: 2, at: t(-10 * 86_400))
        let revoke = bonus(child: childA, day: oldDay, amount: 0, at: t(-10 * 86_400 + 60))
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated([set, revoke])))
        XCTAssertEqual(result.values[childA]?.currentStars, 10)
        XCTAssertEqual(Set(result.newlyApplied.keys), [set.id, revoke.id])
        XCTAssertEqual(result.supersededBonus.map(\.id), [set.id])
    }

    /// 1.17.2（P3-3）：同一天先 +2（7 天內被建立者套用、暫存器記下那一格）、後改 +3，第二筆超過 7 天才到。
    /// 記錄上的暫存器是以「上次發布」的時間修剪的，那一格還在 → 照常扣，canonical 只多 1，不是 3；
    /// 窗口外的格子不寫回（留給這一次發布的修剪丟掉）。修正前窗口外一律 `slot = nil`，δ 會算成整個 3。
    func testStaleBonusDayStillUsesTheRegisterSlotLeftByTheLastPublish() {
        let dayStart = t(-9 * 86_400)
        let oldDay = StarEventLedger.dayKey(dayStart, calendar: calendar)
        let firstPublishAt = dayStart.addingTimeInterval(120)

        // 第 1 天：+2 在窗口內被套用，暫存器記下 2；發布時照正式路徑以發布當下修剪（那一格留著）。
        let first = bonus(child: childA, day: oldDay, amount: 2, at: dayStart)
        let firstRound = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                     candidates: dated([first], seenAt: dayStart.addingTimeInterval(60)),
                                                     now: firstPublishAt))
        XCTAssertEqual(firstRound.values[childA]?.currentStars, 12)
        var register = firstRound.register
        register.prune(today: firstPublishAt, calendar: calendar)
        XCTAssertEqual(register.amount(childId: childA, dayKey: oldDay), 2, "上次發布時那一格還在暫存器裡")

        // 第 10 天：同一天改成 +3 的那一筆才到（已經在暫存器窗口外）。
        let raised = bonus(child: childA, day: oldDay, amount: 3, at: dayStart.addingTimeInterval(600))
        let lateRound = StarEventLedger.apply(input(base: baseline([(childA, 12, 42)]),
                                                    candidates: dated([raised]),
                                                    applied: merged(AppliedStarEventSet(), firstRound),
                                                    register: register))
        XCTAssertEqual(lateRound.values[childA]?.currentStars, 13, "canonical 只多 1（3 − 2），不是 3")
        XCTAssertEqual(lateRound.values[childA]?.totalStarsEarned, 43)
        XCTAssertEqual(lateRound.staleBonus.map(\.id), [raised.id], "診斷照舊")
        XCTAssertNotNil(lateRound.newlyApplied[raised.id], "照常進 A")
        XCTAssertEqual(lateRound.register.byChild[childA]?[oldDay], register.byChild[childA]?[oldDay],
                       "窗口外的格子不寫回（原樣留給這一次發布的修剪）")
    }

    /// 1.17.2（P3-3）：窗口外、暫存器裡還有那一格，而且那一格比這一批的贏家新（已經被更新的操作決定過）
    /// → 和窗口內一樣整批過時，δ＝0；不會因為在窗口外就把舊的金額整個加回來。
    func testStaleBonusOlderThanTheRegisterSlotIsSuperseded() {
        let dayStart = t(-9 * 86_400)
        let oldDay = StarEventLedger.dayKey(dayStart, calendar: calendar)
        var register = DailyBonusRegister()
        register.set(DailyBonusRegister.Slot(amount: 0, opId: UUID(), at: dayStart.addingTimeInterval(500)),
                     childId: childA, dayKey: oldDay)

        let lateArrival = bonus(child: childA, day: oldDay, amount: 3, at: dayStart.addingTimeInterval(200))
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([lateArrival]), register: register))
        XCTAssertEqual(result.values[childA]?.currentStars, 10, "已經撤銷成 0 的那一天不會被舊的 +3 加回來")
        XCTAssertEqual(result.supersededBonus.map(\.id), [lateArrival.id])
        XCTAssertNotNil(result.newlyApplied[lateArrival.id])
        XCTAssertEqual(result.register.amount(childId: childA, dayKey: oldDay), 0)
    }

    /// 同一個 `at` 的兩筆：用 id 的位元組比大小，結果必須是決定性的。
    func testBonusTieIsBrokenByEventId() {
        let low = bonus(child: childA, amount: 2, at: t(10),
                        opId: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        let high = bonus(child: childA, amount: 9, at: t(10),
                         opId: UUID(uuidString: "FF000000-0000-0000-0000-000000000001")!)
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([low, high])))
        XCTAssertEqual(result.register.byChild[childA]?[today]?.opId, high.id)
        XCTAssertEqual(result.values[childA]?.currentStars, 19)
    }

    /// F6：成員把時鐘調快時，`at` 被夾到「伺服器時間＋5 分鐘」，搶不走後來那筆的贏家位置。
    func testFastMemberClockCannotWinTheBonusRegister() {
        let fast = bonus(child: childA, amount: 9, at: t(86_400))      // 宣稱一天後
        let later = bonus(child: childA, amount: 3, at: t(1_000))
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: [
            DatedStarEvent(event: fast, serverSeenAt: t(0)),            // 夾到 t(300)
            DatedStarEvent(event: later, serverSeenAt: t(1_000))
        ]))
        XCTAssertEqual(result.values[childA]?.currentStars, 13, "贏家是真正比較晚的那一筆")
        XCTAssertEqual(result.register.byChild[childA]?[today]?.opId, later.id)
    }

    /// bonusset 的 src 解不開、或 src 裡的小孩和 `child` 欄位不一致 → malformed，不套用。
    func testMalformedBonusSourceIsReported() {
        let mismatched = StarEvent(id: UUID(),
                                   src: StarEventSource.dailyBonusSet(childId: childB, day: today),
                                   child: childA, at: now, ep: epoch, by: "m1", amount: 3)
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated([mismatched])))
        XCTAssertEqual(result.malformed.map(\.id), [mismatched.id])
        XCTAssertEqual(result.values[childA]?.currentStars, 10)
    }

    /// 不同小孩、不同日期各自獨立記帳。
    func testBonusRegisterIsPerChildAndPerDay() {
        let yesterday = StarEventLedger.dayKey(t(-86_400), calendar: calendar)
        let events = [bonus(child: childA, amount: 3, at: t(10)),
                      bonus(child: childA, day: yesterday, amount: 2, at: t(-80_000)),
                      bonus(child: childB, amount: 5, at: t(10))]
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40), (childB, 0, 0)]),
                                                 candidates: dated(events)))
        XCTAssertEqual(result.values[childA]?.currentStars, 15)
        XCTAssertEqual(result.values[childB]?.currentStars, 5)
        XCTAssertEqual(result.register.amount(childId: childA, dayKey: yesterday), 2)
    }

    // MARK: - 9. §4.3 夾到 0 與星星時鐘

    /// §4.5「兩邊同時兌換」：夾到 0，並回報差額（建立者要寫 `starsClamped` 並出卡片）。
    func testClampToZeroReportsTheLostAmount() {
        let events = [spend(child: childA, redemption: UUID(), cost: 8),
                      spend(child: childA, redemption: UUID(), cost: 8)]
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]), candidates: dated(events)))
        XCTAssertEqual(result.values[childA]?.currentStars, 0)
        XCTAssertEqual(result.clamped, [ClampedStars(child: childA, lostCurrent: 6, lostTotal: 0)])
    }

    /// **先加完再夾**：夾到 0 不可以是順序相依的。
    func testClampHappensAfterSummingSoOrderDoesNotMatter() {
        let spendFirst = [spend(child: childA, redemption: UUID(), cost: 9),
                          award(child: childA, assignment: UUID(), stars: 7, at: t(5))]
        let awardFirst = Array(spendFirst.reversed())
        let base = baseline([(childA, 5, 40)])

        let a = StarEventLedger.apply(input(base: base, candidates: dated(spendFirst)))
        let b = StarEventLedger.apply(input(base: base, candidates: dated(awardFirst)))
        XCTAssertEqual(a.values[childA]?.currentStars, 3)
        XCTAssertEqual(b.values[childA]?.currentStars, 3)
        XCTAssertTrue(a.clamped.isEmpty)
    }

    /// `totalStarsEarned` 也會被夾（全勤撤銷在 1.16 就是 `max(0, …)`）。
    func testTotalStarsEarnedIsClampedToo() {
        var register = DailyBonusRegister()
        register.set(DailyBonusRegister.Slot(amount: 50, opId: UUID(), at: t(1)), childId: childA, dayKey: today)
        let revoke = bonus(child: childA, amount: 0, at: t(100))

        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)]),
                                                 candidates: dated([revoke]), register: register))
        XCTAssertEqual(result.values[childA]?.currentStars, 0)
        XCTAssertEqual(result.values[childA]?.totalStarsEarned, 0)
        XCTAssertEqual(result.clamped, [ClampedStars(child: childA, lostCurrent: 40, lostTotal: 10)])
    }

    /// §4.3：V ≠ B 時星星時鐘前推成 `max(now, B 的時鐘 ＋ 1 秒)`，讓 1.13／1.16 採用新值。
    func testStarsClockIsPushedPastTheBaselineClock() {
        let event = award(child: childA, assignment: UUID(), stars: 5)

        let normal = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)], clock: t(-600)),
                                                 candidates: dated([event])))
        XCTAssertEqual(normal.values[childA]?.starsUpdatedAt, now)

        // 基準的時鐘比 now 還新（舊版裝置把時鐘寫到未來）→ 用 B ＋ 1 秒。
        let future = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)], clock: t(5_000)),
                                                 candidates: dated([event])))
        XCTAssertEqual(future.values[childA]?.starsUpdatedAt, t(5_001))
    }

    /// 1.17.1 第二輪（E）：建立者前推時鐘用伺服器時間的估計（本機 now − 量到的偏差），不用建立者本機 now。
    /// 建立者時鐘快 10 分鐘（now＝t(600)、伺服器其實是 t(-60)）：canonical 的時鐘不會落在未來，成員在 t(0) 本機加的星
    /// 在 ③ 的最後寫入者勝不會被蓋回（F4 (a)）。
    func testStarsClockUsesTheServerClockNotTheCreatorsFastNow() {
        let event = award(child: childA, assignment: UUID(), stars: 5, at: t(-120))
        var creatorInput = input(base: baseline([(childA, 10, 40)], clock: t(-600)), candidates: dated([event], seenAt: t(-60)),
                                 now: t(600))
        creatorInput.serverClock = t(-60)
        let published = StarEventLedger.apply(creatorInput)
        XCTAssertEqual(published.values[childA]?.starsUpdatedAt, t(-60), "伺服器時間，不是建立者的 t(600)")

        // 成員在 t(0) 又加了 2 顆（本機時鐘 t(0)），之後才讀到這一版 canonical：本機時鐘比較新，不被蓋回。
        let canonical = snapshot([childSnap(id: childA, current: 15, total: 45, starsUpdatedAt: t(-60))])
        let local = snapshot([childSnap(id: childA, current: 17, total: 47, starsUpdatedAt: t(0))])
        let mergedSnap = SnapshotMergeService.merge(local: local, remote: canonical).merged
        XCTAssertEqual(mergedSnap.children.first?.currentStars, 17, "成員本機剛加的星不會在 ③ 被蓋回")

        // 拿不到伺服器時間：退回 now（既有行為）。
        let fallback = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)], clock: t(-600)),
                                                   candidates: dated([event]), now: t(600)))
        XCTAssertEqual(fallback.values[childA]?.starsUpdatedAt, t(600))
    }

    /// E：建立者時鐘偏差的量法——這一輪開始的本機時間 − 伺服器記下的寫入時間，只取快的那一側；伺服器現在時間＝本機 − 偏差。
    func testCreatorClockSkewIsMeasuredFromTheServerWriteTime() throws {
        let suite = "CreatorClockSkew-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(CreatorClockSkew.aheadBy(roundStartedAt: t(600), serverModifiedAt: t(5)), 595, "快了將近 10 分鐘")
        XCTAssertEqual(CreatorClockSkew.aheadBy(roundStartedAt: t(0), serverModifiedAt: t(2)), 0, "慢或準：0")
        XCTAssertNil(CreatorClockSkew.aheadBy(roundStartedAt: t(0), serverModifiedAt: nil))
        XCTAssertNil(CreatorClockSkew.serverNow(localNow: t(600), code: "C1", in: defaults), "沒量過：照舊用本機 now")
        CreatorClockSkew.note(595, code: "C1", in: defaults)
        XCTAssertEqual(CreatorClockSkew.serverNow(localNow: t(700), code: "C1", in: defaults), t(105))
        CreatorClockSkew.note(120, code: "C1", in: defaults)
        XCTAssertNil(CreatorClockSkew.serverNow(localNow: t(700), code: "C1", in: defaults), "快不到 5 分鐘：照舊")
        CreatorClockSkew.note(0, code: "C1", in: defaults)
        XCTAssertNil(CreatorClockSkew.serverNow(localNow: t(700), code: "C1", in: defaults), "時鐘修好：回到 0")
        // 第一次量到（用掉的是 0）、或時鐘剛變快：同一次同步補一輪把剛寫出去的時鐘拉回；量到的和用掉的差不多就不補。
        XCTAssertTrue(CreatorClockSkew.needsCorrection(used: 0, measured: 600))
        XCTAssertTrue(CreatorClockSkew.needsCorrection(used: 600, measured: 0),
                      "審查 P2-3 (a)：時鐘修回正常那一輪用了舊偏差，同樣補一輪")
        XCTAssertFalse(CreatorClockSkew.needsCorrection(used: 600, measured: 598))
        XCTAssertFalse(CreatorClockSkew.needsCorrection(used: 0, measured: 200))
        XCTAssertFalse(CreatorClockSkew.needsCorrection(used: 0, measured: nil))
    }

    /// E：這台時鐘已知偏快（給了 serverClock）時，B 的時鐘落在伺服器時間的未來超過 5 分鐘（＝之前用偏快的時鐘寫的）就拉回
    /// 伺服器時間——值有變的小孩不再「比 B 新一秒」、值沒變的小孩也一樣只改時鐘；不然 canonical 的時鐘永遠留在成員的未來。
    func testFutureBaselineClockIsPulledBackWhenTheCreatorClockIsKnownToBeFast() {
        let event = award(child: childA, assignment: UUID(), stars: 2)
        var fast = input(base: baseline([(childA, 10, 40), (childB, 7, 7)], clock: t(600)),
                         candidates: dated([event]), now: t(600))
        fast.serverClock = t(0)
        let result = StarEventLedger.apply(fast)
        XCTAssertEqual(result.values[childA]?.currentStars, 12)
        XCTAssertEqual(result.values[childA]?.starsUpdatedAt, t(0), "值有變：拉回伺服器時間，不是 B＋1 秒")
        XCTAssertEqual(result.values[childB]?.currentStars, 7)
        XCTAssertEqual(result.values[childB]?.starsUpdatedAt, t(0), "值沒變：只把時鐘拉回")

        // 審查 P2-3 (b)：只抵銷量到的偏差、不多拉。B 是更快的時鐘寫的（t(1800)），這一輪量到快 600 秒（now t(1200)、
        // 伺服器 t(600)）：拉回到 B − 600＝t(1200)，不是一口氣拉到 t(600)。
        var faster = input(base: baseline([(childA, 10, 40)], clock: t(1800)), candidates: dated([event]), now: t(1200))
        faster.serverClock = t(600)
        XCTAssertEqual(StarEventLedger.apply(faster).values[childA]?.starsUpdatedAt, t(1200))

        // B 只比伺服器時間快一點點（容忍內）：照常比 B 新一秒。
        var near = input(base: baseline([(childA, 10, 40)], clock: t(60)), candidates: dated([event]), now: t(600))
        near.serverClock = t(0)
        XCTAssertEqual(StarEventLedger.apply(near).values[childA]?.starsUpdatedAt, t(61))
    }

    func testStarsClockIsUntouchedWhenNothingChanged() {
        let result = StarEventLedger.apply(input(base: baseline([(childA, 10, 40)], clock: t(-600)), candidates: []))
        XCTAssertEqual(result.values[childA]?.starsUpdatedAt, t(-600))
    }

    // MARK: - 10. §4.3 顯示值

    /// 顯示與本機寫回：canonical ＋ 自己的待套用事件，**時鐘照 canonical**
    /// （憑空製造比 canonical 新的時鐘，下一輪自己就會被判成 §4.8 的無法解釋差異）。
    func testDisplayValuesKeepTheCanonicalClock() {
        let pending = [award(child: childA, assignment: UUID(), stars: 5),
                       spend(child: childA, redemption: UUID(), cost: 2)]
        let values = StarEventLedger.displayValues(input(base: baseline([(childA, 10, 40)], clock: t(-600)),
                                                         candidates: dated(pending)))
        XCTAssertEqual(values[childA]?.currentStars, 13)
        XCTAssertEqual(values[childA]?.totalStarsEarned, 45)
        XCTAssertEqual(values[childA]?.starsUpdatedAt, t(-600))
    }

    /// 已經進 A 的事件不再重複計入顯示值（不然畫面會比 canonical 多一份）。
    func testDisplayValuesIgnoreEventsAlreadyInTheAppliedSet() {
        let event = award(child: childA, assignment: UUID(), stars: 5)
        var applied = AppliedStarEventSet()
        applied.insert(event.id, firstSeenDay: ExtDay.day(for: now))

        let values = StarEventLedger.displayValues(input(base: baseline([(childA, 15, 45)], clock: t(-600)),
                                                         candidates: dated([event]), applied: applied))
        XCTAssertEqual(values[childA]?.currentStars, 15)
    }

    // MARK: - 11. §4.8 無法解釋的本機差異

    /// 1.17.1 第二輪（E）：判定只看值（本機 ≠ canonical ＋ 自己的待套用事件），**不比時鐘**；「是不是自己寫的」由呼叫端的
    /// 出處（`SelfWrittenStars`）判。修正前要求本機時鐘比 canonical 新：建立者時鐘快的時候 canonical 時鐘在未來，
    /// 同 Apple ID 1.16 兄弟裝置鏡射來的星星（F18）就再也不會出 §4.8 卡、被靜默覆寫（F4 (b)）。
    func testUnexplainedIsDecidedByValueNotByClock() {
        let canonical = StarsValue(currentStars: 10, totalStarsEarned: 40, starsUpdatedAt: t(-600))
        let expected = StarsValue(currentStars: 15, totalStarsEarned: 45, starsUpdatedAt: t(-600))

        // 本機和預期一致 → 不算差異。
        XCTAssertFalse(StarEventLedger.isUnexplained(
            local: StarsValue(currentStars: 15, totalStarsEarned: 45, starsUpdatedAt: t(-100)),
            canonical: canonical, expected: expected))
        // 值不同、本機時鐘比 canonical 舊（建立者時鐘快，canonical 時鐘在未來）→ 照樣算（以前是 false，F4）。
        XCTAssertTrue(StarEventLedger.isUnexplained(
            local: StarsValue(currentStars: 18, totalStarsEarned: 48, starsUpdatedAt: t(-900)),
            canonical: StarsValue(currentStars: 10, totalStarsEarned: 40, starsUpdatedAt: t(600)),
            expected: expected))
        // 值不同、本機時鐘**等於** canonical：1.17 照 canonical 時鐘重算寫回的值（被略過的事件退回去）→ 不算，照常覆蓋。
        XCTAssertFalse(StarEventLedger.isUnexplained(
            local: StarsValue(currentStars: 18, totalStarsEarned: 48, starsUpdatedAt: t(-600)),
            canonical: canonical, expected: expected))
        // 值不同、而且本機時鐘比較新 → 這一輪不覆蓋這個小孩。
        XCTAssertTrue(StarEventLedger.isUnexplained(
            local: StarsValue(currentStars: 18, totalStarsEarned: 48, starsUpdatedAt: t(-100)),
            canonical: canonical, expected: expected))
        // totalStarsEarned 單獨不同也算。
        XCTAssertTrue(StarEventLedger.isUnexplained(
            local: StarsValue(currentStars: 15, totalStarsEarned: 99, starsUpdatedAt: t(-100)),
            canonical: canonical, expected: expected))
    }

    /// 寬限期 30 分鐘**而且**至少 2 輪成功讀取，之後才出確認卡。
    func testConfirmationNeedsBothTheGracePeriodAndTwoReads() {
        let diff = UnexplainedStarDiff(childId: childA, firstSeenAt: t(-3_600), successfulReadsSince: 2,
                                       localValue: StarsValue(currentStars: 18, totalStarsEarned: 48),
                                       canonicalPlusPending: StarsValue(currentStars: 15, totalStarsEarned: 45))
        XCTAssertTrue(StarEventLedger.needsConfirmation(diff, now: now))

        var tooSoon = diff
        tooSoon.firstSeenAt = t(-60)
        XCTAssertFalse(StarEventLedger.needsConfirmation(tooSoon, now: now))

        var tooFewReads = diff
        tooFewReads.successfulReadsSince = 1
        XCTAssertFalse(StarEventLedger.needsConfirmation(tooFewReads, now: now))

        XCTAssertEqual(diff.currentDelta, 3)
        XCTAssertEqual(diff.totalDelta, 3)
    }

    func testUnexplainedDiffRoundTripsThroughJSON() throws {
        let diff = UnexplainedStarDiff(childId: childA, firstSeenAt: t(-3_600), successfulReadsSince: 3,
                                       localValue: StarsValue(currentStars: 18, totalStarsEarned: 48,
                                                              starsUpdatedAt: t(-100)),
                                       canonicalPlusPending: StarsValue(currentStars: 15, totalStarsEarned: 45,
                                                                        starsUpdatedAt: t(-600)))
        let data = try JSONEncoder.snapshotEncoder.encode(diff)
        XCTAssertEqual(try JSONDecoder.snapshotDecoder.decode(UnexplainedStarDiff.self, from: data), diff)
    }
}
