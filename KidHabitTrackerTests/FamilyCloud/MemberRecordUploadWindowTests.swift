import XCTest
@testable import KidHabitTracker

/// 1.17.2 H4-1：成員記錄的上傳視窗（`MemberRecordPlanner.uploadWindow`）。
/// 設計：`DESIGN_sync_followups.md` 第 2 節 (c) H4-1、(e) 第 1 點。
///
/// 記錄上已有的事件一律帶上（X1 C2 規則成立的前提：記錄上的事件只會因為有了結局而消失）；新的依 `at` 由舊到新、
/// 配對（§4.9）同進，事件 JSON ≤ `uploadEventBytesCap`、整筆 ≤ `uploadRecordBytesTarget`；光是內容加上記錄上已有的
/// 事件就超過整筆預算時，內容延後送出（`deferContent`）。
final class MemberRecordUploadWindowTests: XCTestCase {

    private let code = "WINDOW0001"
    private let me = "_0123456789abcdef0123456789abcdef"   // 真的 userRecordName 的形狀：底線＋32 個 hex
    private let epoch = UUID().uuidString
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let child = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!

    // MARK: - 實測每筆事件的 bytes（預算常數的依據）

    /// 印出各種事件在成員記錄上（`MemberRecordCoder.encoder`：ISO8601＋sortedKeys）的實際大小，並釘住
    /// 「預算÷最大一筆」的筆數下限，常數改了會在這裡看到。
    func testPrintsTheRealEncodedBytesOfEachEventKind() throws {
        let redemption = UUID(), penalty = UUID()
        let samples: [(String, StarEvent)] = [
            ("asg 任務核准", general(StarEventSource.taskAward(assignmentId: UUID(), day: "20261031"), 5, 5)),
            ("asgx 無指派核准", general(StarEventSource.taskAwardWithoutAssignment(instanceId: UUID()), 5, 5)),
            ("adj 校正", general(StarEventSource.adjustment(), -3, 0)),
            ("rdm 兌換扣星", general(StarEventSource.rewardSpend(redemptionId: redemption), -120, 0)),
            ("rdm 兌換退回", general(StarEventSource.rewardRefund(redemptionId: redemption), 120, 0)),
            ("pen 約定扣星", general(StarEventSource.penaltyApply(penaltyId: penalty), -2, 0)),
            ("pen 補救", general(StarEventSource.penaltyMakeup(penaltyId: penalty), 2, 0)),
            ("bonusset 全勤", StarEvent.bonusSet(child: child, dayKey: "20261031", amount: 10, ep: epoch, by: me,
                                                at: t0, now: t0)),
            ("rdm 捨棄的扣星", general(StarEventSource.rewardSpend(redemptionId: UUID()), -120, 0).markedDiscarded()),
            ("import 匯入", general(StarEventSource.familyImport(), 1_234, 1_234)),
        ]
        var largest = 0
        for (name, event) in samples {
            let bytes = try MemberRecordCoder.encoder.encode(event).count
            largest = max(largest, bytes)
            print("[H4-BYTES] \(name)：\(bytes) B")
        }
        let mixed = (0..<1_000).map { samples[$0 % samples.count].1 }.enumerated().map { index, event -> StarEvent in
            var copy = event
            copy.id = UUID()
            copy.at = t0.addingTimeInterval(Double(index))
            return copy
        }
        let list = try XCTUnwrap(StarEvent.encodeList(mixed, encoder: MemberRecordCoder.encoder))
        print("[H4-BYTES] 1,000 筆混合陣列：\(list.count) B，平均 \(list.count / 1_000) B／筆；最大單筆 \(largest) B")
        print("[H4-BYTES] 預算：事件 \(MemberRecordPlanner.uploadEventBytesCap) B、整筆 \(MemberRecordPlanner.uploadRecordBytesTarget) B"
              + "、額外開銷 \(MemberRecordPlanner.uploadRecordOverheadBytes) B")
        XCTAssertLessThan(largest, 400, "單筆事件不該超過 400 B（格式變了要回頭看預算）")
        XCTAssertGreaterThanOrEqual(MemberRecordPlanner.uploadEventBytesCap / (largest + 1), 1_300,
                                    "一個視窗至少送得出 1,300 筆最大的事件")
        XCTAssertLessThan(MemberRecordPlanner.uploadRecordBytesTarget, FamilySnapshotSizeCheck.recordLimitBytes,
                          "整筆預算在 CloudKit 1 MB 之內")
    }

    // MARK: - 視窗規則

    /// 4,000 筆新事件、記錄上沒有：送出的事件 JSON ≤ 預算、是最舊的那一批（依 at）。
    func testFreshBacklogSendsTheOldestBatchWithinTheBudget() throws {
        let events = (0..<4_000).map { adjustment(at: t0.addingTimeInterval(Double($0) * 60)) }
        let window = MemberRecordPlanner.uploadWindow(events: events.shuffled(), recordedIds: [],
                                                      dataBytes: 250_000, otherBytes: 1_000)
        XCTAssertFalse(window.deferContent)
        XCTAssertFalse(window.events.isEmpty)
        XCTAssertLessThan(window.events.count, 4_000, "超過預算的留在下一窗")
        let bytes = try XCTUnwrap(StarEvent.encodeList(window.events, encoder: MemberRecordCoder.encoder)).count
        XCTAssertLessThanOrEqual(bytes, MemberRecordPlanner.uploadEventBytesCap, "事件 JSON 不超過預算")
        XCTAssertLessThanOrEqual(250_000 + bytes + 1_000 + MemberRecordPlanner.uploadRecordOverheadBytes,
                                 MemberRecordPlanner.uploadRecordBytesTarget, "整筆不超過預算")
        let sent = Set(window.events.map(\.id))
        let oldest = Set(events.prefix(window.events.count).map(\.id))
        XCTAssertEqual(sent, oldest, "送出的是最舊的那一批")
    }

    /// 記錄上已有 3,000 筆、outbox 再 2,000 筆：記錄上的一筆都不少（即使已經超過事件預算）。
    /// 1.17.3（H4-4 3b）改：以前「新的不再加」——記錄上的事件永遠沒有結局時，新事件就永遠送不出去；現在新事件還能再送
    /// 最多 `uploadNewEventReserveBytes`（最舊的那一批）。
    func testRecordedEventsAreAlwaysCarriedEvenOverTheBudget() throws {
        let recorded = (0..<3_000).map { adjustment(at: t0.addingTimeInterval(Double($0))) }
        let fresh = (0..<2_000).map { adjustment(at: t0.addingTimeInterval(-Double($0) - 10)) }
        let window = MemberRecordPlanner.uploadWindow(events: recorded + fresh, recordedIds: Set(recorded.map(\.id)),
                                                      dataBytes: 0, otherBytes: 0)
        XCTAssertTrue(Set(window.events.map(\.id)).isSuperset(of: recorded.map(\.id)), "記錄上已有的一律帶上")
        let freshIds = Set(fresh.map(\.id))
        let added = window.events.filter { freshIds.contains($0.id) }
        XCTAssertFalse(added.isEmpty, "3b：已經超過事件預算，新事件仍有保留的位置")
        let addedBytes = try XCTUnwrap(StarEvent.encodeList(added, encoder: MemberRecordCoder.encoder)).count
        XCTAssertLessThanOrEqual(addedBytes, MemberRecordPlanner.uploadNewEventReserveBytes + 2, "3b：最多一份保留預算")
        let oldestFresh = Set(fresh.sorted { $0.at < $1.at }.prefix(added.count).map(\.id))
        XCTAssertEqual(Set(added.map(\.id)), oldestFresh, "加的是最舊的那一批")
    }

    /// 1.17.3（H4-4 3b）：記錄上已有 2,100 筆（約 590 KB，超過事件預算）、dataJSON 200 KB、新事件 300 筆 →
    /// 新事件至少收了一組、累計 ≤ 32,000 B，整筆 ≤ 900 KB，內容照送。
    func testNewEventsKeepAReserveWhenRecordedEventsFillTheBudget() throws {
        let recorded = (0..<2_100).map { adjustment(at: t0.addingTimeInterval(Double($0))) }
        let fresh = (0..<300).map { adjustment(at: t0.addingTimeInterval(10_000 + Double($0))) }
        let recordedBytes = try XCTUnwrap(StarEvent.encodeList(recorded, encoder: MemberRecordCoder.encoder)).count
        XCTAssertGreaterThan(recordedBytes, MemberRecordPlanner.uploadEventBytesCap, "前置：記錄上已有的吃滿事件預算")
        let window = MemberRecordPlanner.uploadWindow(events: recorded + fresh, recordedIds: Set(recorded.map(\.id)),
                                                      dataBytes: 200_000, otherBytes: 1_000)
        XCTAssertFalse(window.deferContent, "內容照送")
        let freshIds = Set(fresh.map(\.id))
        let added = window.events.filter { freshIds.contains($0.id) }
        XCTAssertFalse(added.isEmpty, "新事件至少一組")
        XCTAssertLessThan(added.count, fresh.count, "保留預算有上限")
        let addedBytes = try XCTUnwrap(StarEvent.encodeList(added, encoder: MemberRecordCoder.encoder)).count
        XCTAssertLessThanOrEqual(addedBytes, MemberRecordPlanner.uploadNewEventReserveBytes + 2, "累計 ≤ 32,000 B")
        let total = try XCTUnwrap(StarEvent.encodeList(window.events, encoder: MemberRecordCoder.encoder)).count
        XCTAssertLessThanOrEqual(200_000 + total + 1_000 + MemberRecordPlanner.uploadRecordOverheadBytes,
                                 MemberRecordPlanner.uploadRecordBytesTarget, "整筆 ≤ 900 KB")
        XCTAssertEqual(Set(window.events.map(\.id)).intersection(recorded.map(\.id)).count, recorded.count,
                       "記錄上已有的照樣全帶")
    }

    /// 1.17.3（H4-4 3b）：記錄上已有的不到「預算 − 保留」時，結果和沒有保留預算時逐筆相同（沒有行為改變）。
    func testReserveChangesNothingWhileTheRecordedEventsLeaveRoom() {
        let recorded = (0..<1_000).map { adjustment(at: t0.addingTimeInterval(Double($0))) }
        let fresh = (0..<3_000).map { adjustment(at: t0.addingTimeInterval(10_000 + Double($0))) }
        let events = (recorded + fresh).shuffled()
        let withReserve = MemberRecordPlanner.uploadWindow(events: events, recordedIds: Set(recorded.map(\.id)),
                                                           dataBytes: 200_000, otherBytes: 1_000)
        let without = MemberRecordPlanner.uploadWindow(events: events, recordedIds: Set(recorded.map(\.id)),
                                                       dataBytes: 200_000, otherBytes: 1_000, newEventReserveBytes: 0)
        XCTAssertEqual(withReserve, without)
        XCTAssertLessThan(withReserve.events.count, events.count, "前置：預算有在限制")
    }

    /// 記錄上已有 100 筆、outbox 再 100 筆、預算還夠：全部送出。
    func testEverythingFitsWhenTheBudgetAllows() {
        let recorded = (0..<100).map { adjustment(at: t0.addingTimeInterval(Double($0))) }
        let fresh = (0..<100).map { adjustment(at: t0.addingTimeInterval(1_000 + Double($0))) }
        let window = MemberRecordPlanner.uploadWindow(events: recorded + fresh, recordedIds: Set(recorded.map(\.id)),
                                                      dataBytes: 300_000, otherBytes: 2_000)
        XCTAssertEqual(Set(window.events.map(\.id)), Set((recorded + fresh).map(\.id)))
        XCTAssertFalse(window.deferContent)
    }

    /// 配對（§4.9）同進：扣星排在窗口最後一個位置時，它的退回（時間在很後面）也一起帶上。
    func testPairedRefundTravelsWithItsSpend() throws {
        let redemption = UUID()
        let spend = general(StarEventSource.rewardSpend(redemptionId: redemption), -50, 0, at: t0)
        let refund = general(StarEventSource.rewardRefund(redemptionId: redemption), 50, 0,
                             at: t0.addingTimeInterval(9_999_999))
        let filler = (0..<4_000).map { adjustment(at: t0.addingTimeInterval(Double($0 + 1))) }
        let window = MemberRecordPlanner.uploadWindow(events: filler + [refund, spend], recordedIds: [],
                                                      dataBytes: 0, otherBytes: 0)
        let sent = Set(window.events.map(\.id))
        XCTAssertTrue(sent.contains(spend.id), "最舊的扣星一定在第一窗")
        XCTAssertTrue(sent.contains(refund.id), "它的退回（時間最晚）跟著同進")
        // 反方向：退回在記錄上、扣星還沒送過——扣星一定跟著帶上。
        let carried = MemberRecordPlanner.uploadWindow(events: filler + [refund, spend], recordedIds: [refund.id],
                                                       dataBytes: 0, otherBytes: 0)
        XCTAssertTrue(Set(carried.events.map(\.id)).isSuperset(of: [refund.id, spend.id]))
    }

    /// 光是內容加上記錄上已有的事件就超過整筆預算：內容延後送出，事件照預算送。
    func testContentIsDeferredWhenItCannotFitWithTheRecordedEvents() {
        let recorded = (0..<350).map { adjustment(at: t0.addingTimeInterval(Double($0))) }   // 約 100 KB
        let window = MemberRecordPlanner.uploadWindow(events: recorded, recordedIds: Set(recorded.map(\.id)),
                                                      dataBytes: 850_000, otherBytes: 1_000)
        XCTAssertTrue(window.deferContent, "850 KB 內容＋約 100 KB 記錄上的事件 > 900 KB")
        XCTAssertEqual(window.events.count, 350, "記錄上的事件照帶")
    }

    /// 內容剛好卡在預算邊緣、記錄上沒有事件：內容也要延後，讓最舊的一組新事件送得出去（每一輪一定有進度）。
    func testContentNeverStarvesTheEvents() {
        let fresh = (0..<10).map { adjustment(at: t0.addingTimeInterval(Double($0))) }
        let window = MemberRecordPlanner.uploadWindow(events: fresh, recordedIds: [],
                                                      dataBytes: 891_700, otherBytes: 0)
        XCTAssertTrue(window.deferContent, "內容＋最舊一筆＋開銷 > 900 KB")
        XCTAssertEqual(window.events.count, 10, "內容延後之後事件全部送得出去")
    }

    // MARK: - plan 整合

    /// 4,000 筆新事件、`existing == nil`：寫出去的事件 ≤ 預算、是最舊的一批；idle 看完整事件（不是 idle）。
    func testPlanWritesTheWindowAndIdleLooksAtEveryEvent() throws {
        let events = (0..<4_000).map { adjustment(at: t0.addingTimeInterval(Double($0) * 60)) }
        let plan = MemberRecordPlanner.plan(inputs(events: events, existing: nil, dataBytes: 200_000))
        guard case .write(let dto, _) = plan else { return XCTFail("要寫") }
        XCTAssertEqual(dto.state, MemberRecordState.active, "還有事件沒送完：不是 idle")
        let sent = StarEvent.decodeList(dto.starEventsJSON).events
        XCTAssertFalse(sent.isEmpty)
        XCTAssertLessThan(sent.count, events.count)
        XCTAssertLessThanOrEqual(try XCTUnwrap(dto.starEventsJSON).count, MemberRecordPlanner.uploadEventBytesCap)
        XCTAssertNotNil(dto.dataJSON, "內容照送")
    }

    /// 內容延後：dataJSON 與 contentHash 都清掉（走 snapshot＝nil 那一條），事件照送。
    func testPlanDefersTheContentWhenTheRecordWouldBeTooLarge() throws {
        let recorded = (0..<350).map { adjustment(at: t0.addingTimeInterval(Double($0))) }
        var existing = MemberRecordDTO(recordName: "family-\(code)-m-\(me)")
        existing.starEventsJSON = StarEvent.encodeList(recorded, encoder: MemberRecordCoder.encoder)
        existing.state = MemberRecordState.active
        existing.modificationDate = t0
        let plan = MemberRecordPlanner.plan(inputs(events: recorded, existing: existing, dataBytes: 850_000))
        guard case .write(let dto, _) = plan else { return XCTFail("要寫") }
        XCTAssertNil(dto.dataJSON)
        XCTAssertNil(dto.contentHash)
        XCTAssertTrue(dto.clearedFields.contains(MemberRecordDTO.Field.dataJSON))
        XCTAssertTrue(dto.clearedFields.contains(MemberRecordDTO.Field.contentHash))
        XCTAssertEqual(StarEvent.decodeList(dto.starEventsJSON).events.count, 350)
        XCTAssertTrue(MemberRecordPlanner.contentDeferred(plan: plan, existing: existing), "診斷看得出來")
    }

    /// 視窗滿了、又沒有新的結局：不會每一輪都重寫。
    /// 1.17.3（H4-4 3b）改：以前第二輪就 noChange；現在記錄上已有的吃滿事件預算時，新事件還有一份保留預算，所以每一輪
    /// 最多再多送 32 KB，直到「帶著內容的整筆」到 900 KB（留一組的空間）才 noChange（有上限、會收斂）——內容一直照送，
    /// 不會因為保留預算自己長出來的事件被延後。
    func testFullWindowWithoutChangesIsNoChange() throws {
        let events = (0..<4_000).map { adjustment(at: t0.addingTimeInterval(Double($0) * 60)) }
        let first = MemberRecordPlanner.plan(inputs(events: events, existing: nil, dataBytes: 200_000))
        guard case .write(var written, _) = first else { return XCTFail("要寫") }
        var previous = StarEvent.decodeList(written.starEventsJSON).events.count
        var rounds = 0
        while true {
            rounds += 1
            XCTAssertLessThanOrEqual(rounds, 20, "會收斂")
            if rounds > 20 { return }
            written.recordChangeTag = "tag-\(rounds)"
            written.modificationDate = t0
            written.clearedFields = []
            let next = MemberRecordPlanner.plan(inputs(events: events, existing: written, dataBytes: 200_000))
            guard case .write(let dto, _) = next else {
                XCTAssertEqual(next, .skip(reason: .noChange), "視窗內容和記錄上的一樣")
                break
            }
            let onRecord = StarEvent.decodeList(dto.starEventsJSON).events
            XCTAssertGreaterThan(onRecord.count, previous, "每一輪只會多、不會重寫一樣的東西")
            let added = try XCTUnwrap(StarEvent.encodeList(Array(onRecord.suffix(onRecord.count - previous)),
                                                           encoder: MemberRecordCoder.encoder)).count
            XCTAssertLessThanOrEqual(added, MemberRecordPlanner.uploadNewEventReserveBytes + 2, "每一輪最多一份保留預算")
            XCTAssertNotNil(dto.dataJSON, "內容照送：保留預算不把內容擠成延後")
            let total = 200_000 + (dto.starEventsJSON?.count ?? 0) + MemberRecordPlanner.uploadRecordOverheadBytes
            XCTAssertLessThanOrEqual(total, MemberRecordPlanner.uploadRecordBytesTarget, "帶內容的整筆 ≤ 900 KB")
            previous = onRecord.count
            written = dto
        }
        XCTAssertGreaterThan(rounds, 1, "3b：視窗滿之後第一輪仍會再送一份保留預算")
    }

    /// 沒打開視窗＝和 1.17.1 一樣整批寫。1.17.3（審查 P3-1）起成員路線與 §6 啟用都打開視窗（§6 的 outbox 移除改用完整
    /// 集合重算，不再拿寫上去的反推），旗標關閉只剩測試在用；斷言不變。
    func testPlanWithoutTheWindowWritesEveryEventLikeBefore() {
        let events = (0..<4_000).map { adjustment(at: t0.addingTimeInterval(Double($0) * 60)) }
        let plan = MemberRecordPlanner.plan(inputs(events: events, existing: nil, dataBytes: 200_000, window: false))
        guard case .write(let dto, _) = plan else { return XCTFail("要寫") }
        XCTAssertEqual(StarEvent.decodeList(dto.starEventsJSON).events.count, 4_000, "整批寫（記錄大小交給 CloudKit 判）")
        XCTAssertNotNil(dto.dataJSON)
    }

    /// 1.17.3（審查 P3-1，E1）：`forcedEventIds` 和記錄上已有的一樣一律帶上、配對同進——最新的一筆舊世代扣星（帶捨棄
    /// 標記）排在 4,000 筆後面，照樣在第一窗，它的退回也在；沒給的話它會被延後。
    func testForcedEventsAreCarriedLikeRecordedOnes() throws {
        let events = (0..<4_000).map { adjustment(at: t0.addingTimeInterval(Double($0) * 60)) }
        let redemption = UUID()
        let spend = general(StarEventSource.rewardSpend(redemptionId: redemption), -4, 0,
                            at: t0.addingTimeInterval(9_999_999)).markedDiscarded()
        let refund = general(StarEventSource.rewardRefund(redemptionId: redemption), 4, 0,
                             at: t0.addingTimeInterval(9_999_999))
        var forced = inputs(events: events + [spend, refund], existing: nil, dataBytes: 0)
        forced.snapshot = nil
        forced.forcedEventIds = [spend.id]
        guard case .write(let dto, _) = MemberRecordPlanner.plan(forced) else { return XCTFail("要寫") }
        let sent = Set(StarEvent.decodeList(dto.starEventsJSON).events.map(\.id))
        XCTAssertTrue(sent.contains(spend.id), "強制帶上")
        XCTAssertTrue(sent.contains(refund.id), "配對同進")
        XCTAssertLessThan(sent.count, events.count, "前置：視窗有延後東西")

        var plain = forced
        plain.forcedEventIds = []
        guard case .write(let without, _) = MemberRecordPlanner.plan(plain) else { return XCTFail("要寫") }
        XCTAssertFalse(Set(StarEvent.decodeList(without.starEventsJSON).events.map(\.id)).contains(spend.id),
                       "對照：沒強制時最新的一筆被延後")
    }

    // MARK: - 1.17.3（審查 P3-6）：視窗延後的事件反映在上傳狀態

    /// 純函式：完整事件裡有 id 不在記錄上（被視窗延後）→「還有 N 筆在排隊」，寫了沒寫都一樣；沒有延後的照舊分
    /// 「已送出」（這一輪寫了）與「已是最新」（沒寫）。以前沒寫就一律「已是最新」，視窗滿時會誤導。
    func testUploadStateSaysHowManyEventsTheWindowHeldBack() {
        let events = (0..<5).map { adjustment(at: t0.addingTimeInterval(Double($0) * 60)) }
        let ids = events.map(\.id)
        let at = t0.addingTimeInterval(3_600)
        XCTAssertEqual(MemberUploadState.afterMemberWrite(wrote: false, events: events, onRecord: Set(ids.prefix(2)), at: at),
                       .submittedWithBacklog(at: at, waiting: 3), "視窗滿而 noChange：不是「已是最新」")
        XCTAssertEqual(MemberUploadState.afterMemberWrite(wrote: true, events: events, onRecord: Set(ids.prefix(4)), at: at),
                       .submittedWithBacklog(at: at, waiting: 1), "這一輪寫了一窗、還有剩：一樣講排隊筆數")
        XCTAssertEqual(MemberUploadState.afterMemberWrite(wrote: false, events: events, onRecord: Set(ids), at: at),
                       .upToDate(at: at), "全部都在記錄上、沒寫：已是最新")
        XCTAssertEqual(MemberUploadState.afterMemberWrite(wrote: true, events: events, onRecord: Set(ids), at: at),
                       .submittedWaitingForMerge(at: at), "全部都在記錄上、這一輪寫了：已送出")
        XCTAssertEqual(MemberUploadState.afterMemberWrite(wrote: false, events: [], onRecord: [], at: at),
                       .upToDate(at: at), "沒有事件")
        XCTAssertEqual(MemberUploadState.afterMemberWrite(wrote: false, events: [], onRecord: Set(ids), at: at),
                       .upToDate(at: at), "記錄上多出來的（已經有結局、這一輪沒帶）不算排隊")
    }

    /// 狀態卡那一句：講出筆數與時間，三語都編進 App bundle（不是退回中文 key）。
    func testUploadBacklogTextIsLocalized() throws {
        let text = TwoWaySyncNoticeText.memberUploadBacklog(waiting: 1_234, time: "10:05")
        XCTAssertTrue(text.contains("10:05"))
        XCTAssertTrue(text.contains("1234") || text.contains("1,234"), text)
        let key = "已送出一批，還有 %lld 筆星星變動在這台排隊，建立家庭的手機合併這一批之後會接著送出（%@）。"
        for lproj in ["en", "ja", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"), lproj)
            let bundle = try XCTUnwrap(Bundle(path: path))
            let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
            XCTAssertNotEqual(value, "MISSING", "\(lproj) 缺這一句")
            XCTAssertTrue(value.contains("lld") && value.contains("@"), "\(lproj) 兩個參數都在：\(value)")
            if lproj != "zh-Hant" { XCTAssertNotEqual(value, key, "\(lproj) 還是中文原文") }
        }
    }

    // MARK: - 工具

    private func general(_ src: String, _ dCur: Int, _ dTot: Int, at: Date? = nil) -> StarEvent {
        // now＝at：不讓記錄端的「at 超過 now＋1 天就改成 now」把排序用的時間夾平。
        StarEvent.general(src: src, child: child, dCur: dCur, dTot: dTot, ep: epoch, by: me,
                          at: at ?? t0, now: at ?? t0)
    }

    private func adjustment(at: Date) -> StarEvent {
        general(StarEventSource.adjustment(), 1, 1, at: at)
    }

    private func inputs(events: [StarEvent], existing: MemberRecordDTO?, dataBytes: Int,
                        window: Bool = true) -> MemberWriteInputs {
        let payload = MemberSnapshotPayload(dataJSON: Data(repeating: 0x20, count: dataBytes), contentHash: "hash-\(dataBytes)")
        return MemberWriteInputs(
            recordName: "family-\(code)-m-\(me)", code: code, me: me, existing: existing,
            rosterStatus: MemberRosterStatus.active, snapshot: payload, events: events, discarded: DiscardList(),
            activation: MemberActivation(activatedAt: t0, generation: 1, reviewedByDevice: ["tag"]),
            epoch: epoch, hasLocalOnlyContent: false, differsFromCanonical: true, absorbedTagMatches: false,
            now: t0.addingTimeInterval(60), appliesUploadWindow: window)
    }
}
