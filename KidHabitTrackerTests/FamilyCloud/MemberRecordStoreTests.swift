import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 5 個 PR：`MemberRecordStore` 的純函式與 I/O 薄殼（規格 §2.4、§3.1、§3.5、§6.2）。
///
/// 這個檔案只測**不需要 `CloudKitSyncService`** 的部分；成員路線的分流與
/// 「開關關閉時完全不寫」在 `MemberRouteTests`。
final class MemberRecordStoreTests: XCTestCase {

    private let code = "TESTCODE01"
    private let me = "_member_A"
    private var preferredName: String { "family-\(code)-m-\(me)" }

    // MARK: - 1. 記錄名稱（§2.4）

    func testPreferredNameParsesBackToTheMemberId() {
        let parsed = MemberRecordName.parse(preferredName, code: code)
        XCTAssertEqual(parsed?.memberId, me)
        XCTAssertNil(parsed?.suffix, "預設名字沒有亂數後綴")
    }

    func testRandomSuffixParsesBackToTheMemberId() {
        let name = MemberRecordName.suffixed(code: code, me: me, suffix: "ABC23456")
        XCTAssertEqual(name, "\(preferredName)-ABC23456")
        let parsed = MemberRecordName.parse(name, code: code)
        XCTAssertEqual(parsed?.memberId, me)
        XCTAssertEqual(parsed?.suffix, "ABC23456")
    }

    /// 反例：長度不對、字母表外的字元、別的家庭代碼——都不可以被當成後綴或自己的記錄。
    func testNameParsingCounterExamples() {
        XCTAssertNil(MemberRecordName.parse("family-OTHERCODE-m-\(me)", code: code), "別的家庭代碼")
        XCTAssertNil(MemberRecordName.parse("family-\(code)-m-", code: code), "沒有 memberId")
        XCTAssertNil(MemberRecordName.parse("family-\(code)", code: code), "不是成員記錄")

        // 9 碼、小寫、含字母表外的字元 → 不算後綴，整段都是 memberId。
        for tail in ["ABC234567", "abc23456", "ABCDEFG1"] {
            let parsed = MemberRecordName.parse("\(preferredName)-\(tail)", code: code)
            XCTAssertEqual(parsed?.memberId, "\(me)-\(tail)", tail)
            XCTAssertNil(parsed?.suffix, tail)
        }
    }

    func testRandomSuffixUsesTheUnambiguousAlphabet() {
        for _ in 0..<50 {
            let suffix = MemberRecordName.randomSuffix()
            XCTAssertEqual(suffix.count, MemberRecordName.suffixLength)
            XCTAssertTrue(suffix.allSatisfy { MemberRecordName.suffixAlphabet.contains($0) })
        }
    }

    // MARK: - 2. 三者一致驗證（§2.4「讀取時的驗證」）

    func testIdentityNeedsCreatorMemberIdAndNameToAgree() {
        var record = MemberRecordDTO(recordName: preferredName)
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        XCTAssertEqual(MemberRecordPlanner.verifyIdentity(record: record, code: code, me: me),
                       .ok(memberId: me))

        var forgedMemberId = record
        forgedMemberId.memberId = "_someone_else"
        XCTAssertEqual(MemberRecordPlanner.verifyIdentity(record: forgedMemberId, code: code, me: me),
                       .mismatch(reason: "creator-vs-memberid"))

        // 搶名（F10）：別人以自己的 Apple ID 建了 `family-<code>-m-<我>`。
        var squatted = MemberRecordDTO(recordName: preferredName)
        squatted.creatorUserRecordName = "_squatter"
        squatted.memberId = "_squatter"
        squatted.familyCode = code
        XCTAssertEqual(MemberRecordPlanner.verifyIdentity(record: squatted, code: code, me: me),
                       .mismatch(reason: "memberid-vs-name"))

        var wrongFamily = record
        wrongFamily.familyCode = "OTHERCODE1"
        XCTAssertEqual(MemberRecordPlanner.verifyIdentity(record: wrongFamily, code: code, me: me),
                       .mismatch(reason: "family-code"))
    }

    func testIdentityResolvesDefaultOwnerBeforeComparing() {
        var record = MemberRecordDTO(recordName: preferredName)
        record.creatorUserRecordName = CKCurrentUserDefaultName   // 伺服器對「自己」回這個
        record.memberId = me
        record.familyCode = code
        XCTAssertEqual(MemberRecordPlanner.verifyIdentity(record: record, code: code, me: me),
                       .ok(memberId: me))
    }

    func testIdentityWithoutOurOwnNameSkipsTheRecord() {
        var record = MemberRecordDTO(recordName: preferredName)
        record.creatorUserRecordName = me
        record.memberId = me
        XCTAssertEqual(MemberRecordPlanner.verifyIdentity(record: record, code: code, me: nil),
                       .unknownSelf)
    }

    // MARK: - 3. contentHash（§2.4；設計 §2.4 的規格缺口）

    /// 同一份內容、兩個不同的陣列順序 → hash 必須相同。
    /// `FamilySnapshotData(from:)` 的陣列直接來自 SwiftData 關聯，順序不保證跨 fetch 穩定；
    /// 不正規化的話成員每一輪都會重寫記錄，§3.1 步驟 7 的節流整個廢掉。
    func testContentHashIgnoresArrayOrder() throws {
        let a = Fixture.snapshot(childNames: ["小倢", "沛沛"], templateTitles: ["刷牙", "收玩具"])
        let b = Fixture.snapshot(childNames: ["沛沛", "小倢"], templateTitles: ["收玩具", "刷牙"])
        XCTAssertEqual(try MemberSnapshotCodec.contentHash(a), try MemberSnapshotCodec.contentHash(b))
    }

    func testContentHashIgnoresExportedAt() throws {
        let a = Fixture.snapshot(exportedAt: Date(timeIntervalSince1970: 1_000))
        let b = Fixture.snapshot(exportedAt: Date(timeIntervalSince1970: 9_999_999))
        XCTAssertEqual(try MemberSnapshotCodec.contentHash(a), try MemberSnapshotCodec.contentHash(b))
    }

    func testContentHashChangesWhenContentChanges() throws {
        let a = Fixture.snapshot(templateTitles: ["刷牙"])
        let b = Fixture.snapshot(templateTitles: ["刷牙牙"])
        XCTAssertNotEqual(try MemberSnapshotCodec.contentHash(a), try MemberSnapshotCodec.contentHash(b))
    }

    /// §3.1 步驟 6d：排除星星群組與時間戳之後比。星星變了、內容沒變 → 視為沒有內容差異。
    func testComparableHashIgnoresStarsAndTimestamps() throws {
        let a = Fixture.snapshot(updatedAt: Date(timeIntervalSince1970: 1_000), childStars: 42)
        let b = Fixture.snapshot(updatedAt: Date(timeIntervalSince1970: 2_000), childStars: 37)
        XCTAssertEqual(try MemberSnapshotCodec.comparableHash(a), try MemberSnapshotCodec.comparableHash(b))
        let c = Fixture.snapshot(templateTitles: ["刷牙", "洗手"],
                                 updatedAt: Date(timeIntervalSince1970: 2_000), childStars: 37)
        XCTAssertNotEqual(try MemberSnapshotCodec.comparableHash(b), try MemberSnapshotCodec.comparableHash(c))
    }

    // MARK: - 4. 旅行四欄（§9 F12）

    /// `travelShareURL` 是 CKShare 的邀請連結；成員記錄在 `_icloud` 讀得到的公開庫，
    /// 漏出去等於把旅行相簿交給任何知道家庭代碼的人。`travelOwnerRecordName` 還會讓成員搶走 owner。
    func testMemberPayloadNeverCarriesTravelFields() throws {
        let withTravel = Fixture.snapshot(travel: true)
        XCTAssertNotNil(withTravel.travelShareURL, "前提：fixture 真的帶了旅行四欄")

        let stripped = withTravel.strippingTravelShare()
        let filtered = MemberSnapshotCodec.filtered(stripped, discarding: DiscardList())
        let clamped = MemberSnapshotCodec.clampingTimestamps(filtered, to: Date())
        let payload = try MemberSnapshotCodec.payload(clamped)
        let decoded = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: payload)

        XCTAssertNil(decoded.travelShareURL)
        XCTAssertNil(decoded.travelShareUpdatedAt)
        XCTAssertNil(decoded.travelShareGeneration)
        XCTAssertNil(decoded.travelOwnerRecordName)
    }

    /// **這一條是真的踩到過的退化。** `JSONEncoder` 沒有 `.sortedKeys` 時，key 的順序
    /// 來自雜湊種子：同一個 process 裡編碼兩次就可能給出不同的位元組。成員記錄靠
    /// 「和記錄上目前的值比」決定要不要寫，位元組不穩定＝每一輪都重寫記錄。
    func testMemberRecordJSONFieldsEncodeDeterministically() throws {
        let activation = MemberActivation(activatedAt: Date(timeIntervalSince1970: 1), generation: 1,
                                          reviewedByDevice: ["c12edc8a"])
        let blobs = (0..<20).map { _ in activation.encoded() }
        XCTAssertEqual(Set(blobs.map { $0 ?? Data() }).count, 1, "同一個值編碼二十次必須是同一份位元組")
        // 解出來再編回去也要一樣（記錄上的那一版是上一輪寫的）。
        XCTAssertEqual(MemberActivation.decode(activation.encoded())?.encoded(), activation.encoded())

        let list = DiscardList(entries: [
            DiscardedEntry(id: UUID(), kind: DiscardedEntry.Kind.template, discardedVersion: Date()),
            DiscardedEntry(id: UUID(), kind: DiscardedEntry.Kind.reward, discardedVersion: Date())
        ])
        XCTAssertEqual(Set((0..<20).map { _ in list.encoded() ?? Data() }).count, 1)
        XCTAssertEqual(DiscardList.decode(list.encoded()).encoded(), list.encoded())
    }

    /// 位元組不同、語意相同時不重寫（記錄可能是別的版本寫的）。
    func testUnchangedComparesDecodedValuesNotBytes() throws {
        let activation = MemberActivation(activatedAt: Date(timeIntervalSince1970: 1), generation: 1,
                                          reviewedByDevice: ["c12edc8a"])
        var mine = MemberRecordDTO(recordName: preferredName)
        mine.state = MemberRecordState.active
        mine.contentHash = "abc"
        mine.epoch = "epoch-1"
        mine.activation = activation.encoded()

        var theirs = mine
        // 舊版（或別的 encoder 設定）寫出來的同一個值：key 順序不同。
        theirs.activation = Data("""
        {"generation":1,"activatedAt":"1970-01-01T00:00:01Z","reviewedByDevice":["c12edc8a"]}
        """.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        XCTAssertNotEqual(mine.activation, theirs.activation, "前提：位元組真的不同")
        XCTAssertTrue(MemberRecordPlanner.unchanged(mine, comparedTo: theirs))
    }

    // MARK: - 5. 捨棄清單（§6.2、F20）

    func testDiscardListBlocksOnlyTheDiscardedVersion() {
        let id = UUID()
        let discardedAt = Date(timeIntervalSince1970: 1_000)
        let list = DiscardList(entries: [DiscardedEntry(id: id, kind: DiscardedEntry.Kind.template,
                                                        discardedVersion: discardedAt)])
        XCTAssertTrue(list.blocks(id: id, kind: DiscardedEntry.Kind.template, updatedAt: discardedAt),
                      "捨棄當下那一版擋下來")
        XCTAssertFalse(list.blocks(id: id, kind: DiscardedEntry.Kind.template,
                                   updatedAt: discardedAt.addingTimeInterval(1)),
                       "F20：捨棄之後家長又改過的新版本照常送出")
        XCTAssertFalse(list.blocks(id: id, kind: DiscardedEntry.Kind.reward, updatedAt: discardedAt),
                       "kind 不同就不是同一筆")
    }

    /// §6.3：小孩永久排除（放行一次就把整棵子樹送出去）。
    func testDiscardedChildIsPermanent() {
        let id = UUID()
        let list = DiscardList(entries: [DiscardedEntry(id: id, kind: DiscardedEntry.Kind.profile,
                                                        discardedVersion: Date(timeIntervalSince1970: 0))])
        XCTAssertTrue(list.blocks(id: id, kind: DiscardedEntry.Kind.profile, updatedAt: .distantFuture))
        XCTAssertEqual(list.profileIds, [id])
    }

    func testDiscardListMergeKeepsTheNewerVersion() {
        let id = UUID()
        let older = DiscardList(entries: [DiscardedEntry(id: id, kind: DiscardedEntry.Kind.reward,
                                                         discardedVersion: Date(timeIntervalSince1970: 100))])
        let newer = DiscardList(entries: [DiscardedEntry(id: id, kind: DiscardedEntry.Kind.reward,
                                                         discardedVersion: Date(timeIntervalSince1970: 500))])
        XCTAssertEqual(older.merged(with: newer).entries.first?.discardedVersion,
                       Date(timeIntervalSince1970: 500))
        XCTAssertEqual(newer.merged(with: older).entries.first?.discardedVersion,
                       Date(timeIntervalSince1970: 500), "聯集和順序無關")
        XCTAssertEqual(older.merged(with: newer).entries.count, 1)
    }

    func testFilteredDropsTheDiscardedVersionAndKeepsTheNewerOne() {
        let discardedAt = Date(timeIntervalSince1970: 1_000)
        let stale = UUID()
        let edited = UUID()
        let snapshot = Fixture.snapshot(templates: [
            (stale, "被捨棄的", discardedAt),
            (edited, "捨棄之後又改過的", discardedAt.addingTimeInterval(60))
        ])
        let list = DiscardList(entries: [
            DiscardedEntry(id: stale, kind: DiscardedEntry.Kind.template, discardedVersion: discardedAt),
            DiscardedEntry(id: edited, kind: DiscardedEntry.Kind.template, discardedVersion: discardedAt)
        ])
        let filtered = MemberSnapshotCodec.filtered(snapshot, discarding: list)
        XCTAssertEqual(filtered.taskTemplates.compactMap(\.id), [edited])
    }

    // MARK: - 6. 時間戳夾限（§3.1 步驟 6c、F6）

    func testClampingCapsClocksButKeepsSemanticDates() {
        let limit = Date(timeIntervalSince1970: 1_000)
        let future = Date(timeIntervalSince1970: 9_999_999)
        let snapshot = Fixture.snapshot(exportedAt: future, updatedAt: future,
                                        instanceDate: future, birthDate: future)
        let clamped = MemberSnapshotCodec.clampingTimestamps(snapshot, to: limit)

        XCTAssertEqual(clamped.exportedAt, limit)
        XCTAssertEqual(clamped.taskTemplates.first?.updatedAt, limit)
        XCTAssertEqual(clamped.children.first?.updatedAt, limit)
        XCTAssertEqual(clamped.instances?.first?.updatedAt, limit)
        // 語意日期不夾：夾它們等於竄改資料本身。
        XCTAssertEqual(clamped.instances?.first?.date, future)
        XCTAssertEqual(clamped.children.first?.birthDate, future)
    }

    // MARK: - 7. 寫入決策（§3.1 步驟 6-7）

    func testPlanSkipsWhenRemoved() {
        let plan = MemberRecordPlanner.plan(Fixture.inputs(me: me, code: code,
                                                           rosterStatus: MemberRosterStatus.removed))
        XCTAssertEqual(plan, .skip(reason: .removed), "被移除之後一個欄位都不再寫")
    }

    func testPlanSkipsWhenTheReviewIsNotDone() {
        let plan = MemberRecordPlanner.plan(Fixture.inputs(me: me, code: code, activation: nil))
        XCTAssertEqual(plan, .skip(reason: .notActivated))
    }

    func testPlanWritesWhenThereIsNoRecordYet() throws {
        let plan = MemberRecordPlanner.plan(Fixture.inputs(me: me, code: code))
        guard case .write(let dto, let base) = plan else { return XCTFail("應該要寫") }
        XCTAssertNil(base, "沒有既有記錄就是新建")
        XCTAssertEqual(dto.memberId, me)
        XCTAssertEqual(dto.familyCode, code)
        XCTAssertEqual(dto.state, MemberRecordState.active)
        XCTAssertEqual(dto.schemaV, 1)
        XCTAssertNotNil(dto.dataJSON)
        XCTAssertNotNil(dto.contentHash)
    }

    /// §2.4：和「記錄上目前的值」比，**不是**和這台上次寫的值比。
    /// `MemberRecordPlanner` 沒有任何持久狀態，所以誤用在型別層面就做不出來。
    func testPlanComparesAgainstTheRecordItself() throws {
        var inputs = Fixture.inputs(me: me, code: code)
        guard case .write(let first, _) = MemberRecordPlanner.plan(inputs) else { return XCTFail("應該要寫") }

        // 記錄上已經是同一份內容 → 不寫。
        var onServer = first
        onServer.updatedAt = inputs.now.addingTimeInterval(-60)
        inputs.existing = onServer
        XCTAssertEqual(MemberRecordPlanner.plan(inputs), .skip(reason: .noChange))

        // 記錄上的 contentHash 被別的東西改過（例如同 Apple ID 的另一台寫了別的內容）→ 要重寫。
        onServer.contentHash = "deadbeef"
        inputs.existing = onServer
        guard case .write = MemberRecordPlanner.plan(inputs) else {
            return XCTFail("記錄上的值不同就要重寫")
        }
    }

    /// §3.1 步驟 7 的例外：記錄超過 30 天、仍有未決事件 → 強制重寫一次，
    /// 避免被建立者端的 60 天時效擋掉。
    func testPlanForcesARewriteForStaleRecordsWithPendingEvents() throws {
        var inputs = Fixture.inputs(me: me, code: code, events: [Fixture.event()])
        guard case .write(let first, _) = MemberRecordPlanner.plan(inputs) else { return XCTFail("應該要寫") }

        var stale = first
        stale.updatedAt = inputs.now.addingTimeInterval(-31 * 86_400)
        inputs.existing = stale
        guard case .write = MemberRecordPlanner.plan(inputs) else {
            return XCTFail("超過 30 天又有未決事件 → 強制重寫")
        }

        var fresh = first
        fresh.updatedAt = inputs.now.addingTimeInterval(-29 * 86_400)
        inputs.existing = fresh
        XCTAssertEqual(MemberRecordPlanner.plan(inputs), .skip(reason: .noChange), "29 天不重寫")
    }

    /// 1.17.1 第二輪（審查 P2-4）：**沒有事件**、內容也沒變的記錄，修改時間（伺服器時間）超過 30 天 → 照樣原樣重寫一次，
    /// 建立者名單的「久未同步」才會在那台打開 App 後消失。重寫的內容沿用記錄上那一份（dataJSON／contentHash／
    /// starEventsJSON 一個位元都不動），只更新 updatedAt；29 天不重寫。
    func testPlanRewritesAStaleRecordEvenWithoutEvents() throws {
        var inputs = Fixture.inputs(me: me, code: code)
        inputs.events = []
        guard case .write(let first, _) = MemberRecordPlanner.plan(inputs) else { return XCTFail("應該要寫") }

        var stale = first
        stale.dataJSON = Data(#"{"on-the-record":true}"#.utf8)   // 記錄上那一份的位元組（內容雜湊相同）
        stale.modificationDate = inputs.now.addingTimeInterval(-31 * 86_400)
        stale.updatedAt = inputs.now.addingTimeInterval(-31 * 86_400)
        inputs.existing = stale
        guard case .write(let refreshed, let base) = MemberRecordPlanner.plan(inputs) else {
            return XCTFail("31 天沒更新 → 沒有事件也要原樣重寫")
        }
        XCTAssertEqual(base, stale, "條件寫入以記錄上那一版為底")
        XCTAssertEqual(refreshed.dataJSON, stale.dataJSON, "dataJSON 沿用記錄上那一份，不重新匯出")
        XCTAssertEqual(refreshed.contentHash, stale.contentHash)
        XCTAssertEqual(refreshed.starEventsJSON, stale.starEventsJSON)
        XCTAssertEqual(refreshed.updatedAt, inputs.now, "只更新修改時間")
        XCTAssertTrue(MemberRecordPlanner.unchanged(refreshed, comparedTo: stale))

        var fresh = first
        fresh.modificationDate = inputs.now.addingTimeInterval(-29 * 86_400)
        fresh.updatedAt = inputs.now.addingTimeInterval(-29 * 86_400)
        inputs.existing = fresh
        XCTAssertEqual(MemberRecordPlanner.plan(inputs), .skip(reason: .noChange), "29 天不重寫")
    }

    /// idle 縮減（§2.4、F14）：建立者已經吸收完 → 不帶內容，而且 `dataJSON` 要**真的被清掉**。
    func testIdleClearsTheContentFieldsOnTheServer() throws {
        var inputs = Fixture.inputs(me: me, code: code)
        inputs.hasLocalOnlyContent = false
        inputs.differsFromCanonical = false
        inputs.events = []
        inputs.absorbedTagMatches = true
        guard case .write(let dto, _) = MemberRecordPlanner.plan(inputs) else { return XCTFail("應該要寫") }
        XCTAssertEqual(dto.state, MemberRecordState.idle)
        XCTAssertNil(dto.dataJSON)
        XCTAssertNil(dto.contentHash)
        XCTAssertTrue(dto.clearedFields.contains(MemberRecordDTO.Field.dataJSON),
                      "只是不寫 dataJSON 不夠：伺服器上那 200–300 KB 會原封不動留著（F14）")
        XCTAssertTrue(dto.clearedFields.contains(MemberRecordDTO.Field.contentHash))
        XCTAssertNotNil(dto.activation, "啟用狀態與捨棄清單是 §6.4 給第二台的權威值，不清")
    }

    /// 建立者還沒合併過這一位時 `absorbedTag` 是 nil，永遠不會誤判成 idle。
    func testIdleNeedsTheCreatorToHaveAbsorbedThisVersion() throws {
        var inputs = Fixture.inputs(me: me, code: code)
        inputs.hasLocalOnlyContent = false
        inputs.differsFromCanonical = false
        inputs.events = []
        inputs.absorbedTagMatches = false
        guard case .write(let dto, _) = MemberRecordPlanner.plan(inputs) else { return XCTFail("應該要寫") }
        XCTAssertEqual(dto.state, MemberRecordState.active)
        XCTAssertNotNil(dto.dataJSON)
    }

    // MARK: - 8. 事件聯集（§2.4）

    func testEventsAreUnionedByIdAndDropWhatIsAlreadyAppliedOrDecided() {
        let shared = Fixture.event()
        let onlyOnRecord = Fixture.event()
        let onlyInOutbox = Fixture.event()
        let alreadyApplied = Fixture.event()
        let alreadyDecided = Fixture.event()

        var applied = AppliedStarEventSet()
        applied.insert(alreadyApplied.id, firstSeenDay: 1)
        var decided = DecidedStarEventSet()
        decided.record(alreadyDecided.id, .applied, day: 1)

        let merged = MemberRecordPlanner.mergeEvents(
            recorded: [shared, onlyOnRecord, alreadyApplied],
            outbox: [shared, onlyInOutbox, alreadyDecided],
            applied: applied,
            decided: decided
        )
        XCTAssertEqual(Set(merged.map(\.id)), Set([shared, onlyOnRecord, onlyInOutbox].map(\.id)))
        XCTAssertEqual(merged.count, 3, "同一個 id 只留一筆")
    }

    // MARK: - 9. locateMine（§2.4 的找法）

    func testLocateMineUsesThePreferredNameFirst() async {
        let gateway = FakeFamilyCloudGateway()
        let store = MemberRecordStore(gateway: gateway)
        let location = await store.locateMine(code: code, me: me)
        XCTAssertEqual(location, .absent(preferredName: preferredName))
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchMemberRecords"], "沒撞名就不查詢（查詢是最終一致、而且要索引）")
    }

    func testLocateMineFindsItsOwnRecordByQueryWhenTheNameIsTaken() async {
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMemberRecord(Fixture.record(name: preferredName, creator: "_squatter",
                                                     memberId: "_squatter", code: code))
        let suffixed = MemberRecordName.suffixed(code: code, me: me, suffix: "ABC23456")
        await gateway.setMemberRecord(Fixture.record(name: suffixed, creator: me, memberId: me, code: code))

        let store = MemberRecordStore(gateway: gateway)
        let location = await store.locateMine(code: code, me: me)
        guard case .mine(let dto) = location else { return XCTFail("應該用查詢找回自己那一筆") }
        XCTAssertEqual(dto.recordName, suffixed)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchMemberRecords", "queryMemberRecords"])
    }

    func testLocateMineFallsBackToARandomSuffixOnlyWhenTheQuerySucceeds() async {
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMemberRecord(Fixture.record(name: preferredName, creator: "_squatter",
                                                     memberId: "_squatter", code: code))
        let store = MemberRecordStore(gateway: gateway)
        guard case .absent(let name) = await store.locateMine(code: code, me: me) else {
            return XCTFail("查詢成功、查不到自己的 → 用亂數後綴建新的")
        }
        XCTAssertEqual(MemberRecordName.parse(name, code: code)?.memberId, me)
        XCTAssertNotNil(MemberRecordName.parse(name, code: code)?.suffix)
    }

    /// **`.undecided` 不等於 `.absent`。** 查詢失敗（F9 沒索引、離線）時退回「用亂數後綴建新記錄」，
    /// 會在每次離線之後多留一筆帶著完整家庭資料的孤兒記錄（F14 的放大器）。
    func testLocateMineNeverInventsARecordWhenTheQueryFails() async {
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMemberRecord(Fixture.record(name: preferredName, creator: "_squatter",
                                                     memberId: "_squatter", code: code))
        await gateway.setErrorAlways("queryMemberRecords",
                                     FamilyCloudError(code: .serverRejectedRequest, message: "no index"))
        let store = MemberRecordStore(gateway: gateway)
        let located = await store.locateMine(code: code, me: me)
        XCTAssertEqual(located, .undecided(reason: "no-index"))
    }

    func testLocateMineIsUndecidedWhenOffline() async {
        let gateway = FakeFamilyCloudGateway()
        await gateway.goOffline()
        let store = MemberRecordStore(gateway: gateway)
        let located = await store.locateMine(code: code, me: me)
        XCTAssertEqual(located, .undecided(reason: "offline"))
    }

    // MARK: - 10. 離開與清理佇列（§3.5、§3.6）

    /// 順序是「先清空內容、再刪記錄」，不是「先刪、刪不掉就算了」：
    /// `state = left` 的記錄如果刪不掉，200–300 KB 的家庭資料會以明文留在公開庫（F14）。
    func testLeavingClearsTheContentBeforeDeleting() async throws {
        let defaults = try Self.scratchDefaults()
        let gateway = FakeFamilyCloudGateway()
        var seeded = Fixture.record(name: preferredName, creator: me, memberId: me, code: code)
        seeded.dataJSON = Data("家庭資料".utf8)
        seeded.state = MemberRecordState.active
        await gateway.setMemberRecord(seeded)
        let stored = await gateway.memberRecords[preferredName]
        let base = try XCTUnwrap(stored)

        let store = MemberRecordStore(gateway: gateway)
        let deleted = await store.retire(recordName: preferredName, base: base, code: code, me: me,
                                         reason: .leaving, defaults: defaults)
        XCTAssertTrue(deleted)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["saveMemberRecord", "deleteRecord"], "先寫 left＋清內容，再刪")
        let writes = await gateway.memberSaves
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(write.state, MemberRecordState.left)
        XCTAssertTrue(write.clearedFields.contains(MemberRecordDTO.Field.dataJSON))
        XCTAssertNil(write.dataJSON)
        XCTAssertTrue(PendingMemberRecordCleanup.entries(in: defaults).isEmpty)
    }

    func testRemovedDeletesWithoutWritingAnything() async throws {
        let defaults = try Self.scratchDefaults()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMemberRecord(Fixture.record(name: preferredName, creator: me, memberId: me, code: code))
        let stored = await gateway.memberRecords[preferredName]
        let base = try XCTUnwrap(stored)

        let store = MemberRecordStore(gateway: gateway)
        _ = await store.retire(recordName: preferredName, base: base, code: code, me: me,
                               reason: .removed, defaults: defaults)
        let saves = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(saves, 0, "§3.1 步驟 4：被移除之後停止寫入")
        let deleted = await gateway.deletedNames
        XCTAssertEqual(deleted, [preferredName])
    }

    func testFailedDeleteGoesIntoTheRetryQueue() async throws {
        let defaults = try Self.scratchDefaults()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMemberRecord(Fixture.record(name: preferredName, creator: me, memberId: me, code: code))
        let stored = await gateway.memberRecords[preferredName]
        let base = try XCTUnwrap(stored)
        await gateway.setErrorAlways("deleteRecord", FamilyCloudError(code: .networkUnavailable, message: "offline"))

        let store = MemberRecordStore(gateway: gateway)
        let deleted = await store.retire(recordName: preferredName, base: base, code: code, me: me,
                                         reason: .removed, defaults: defaults)
        XCTAssertFalse(deleted)
        XCTAssertEqual(PendingMemberRecordCleanup.entries(in: defaults).map(\.recordName), [preferredName])
    }

    func testCleanupQueueDrainsAndTreatsMissingAsDone() async throws {
        let defaults = try Self.scratchDefaults()
        let gateway = FakeFamilyCloudGateway()
        PendingMemberRecordCleanup.enqueue("family-OLDCODE-m-\(me)", in: defaults)
        PendingMemberRecordCleanup.enqueue(preferredName, in: defaults)
        await gateway.setMemberRecord(Fixture.record(name: preferredName, creator: me, memberId: me, code: code))

        let store = MemberRecordStore(gateway: gateway)
        let removed = await store.drainCleanupQueue(defaults: defaults)
        XCTAssertEqual(removed, 2, "unknownItem 視為成功")
        XCTAssertTrue(PendingMemberRecordCleanup.entries(in: defaults).isEmpty)
    }

    func testCleanupQueueGivesUpAfterTheRetentionWindow() throws {
        let defaults = try Self.scratchDefaults()
        let now = Date()
        PendingMemberRecordCleanup.enqueue("family-OLDCODE-m-\(me)",
                                           now: now.addingTimeInterval(-181 * 86_400), in: defaults)
        XCTAssertTrue(PendingMemberRecordCleanup.entries(now: now, in: defaults).isEmpty,
                      "換了 Apple ID 之後不要每次開 App 都打一次 CloudKit")
    }

    /// **這個 key 跨家庭保留**：離開家庭時本機代碼會先被清掉，佇列若跟著清掉，
    /// 那筆帶著完整家庭資料的記錄就永遠留在公開庫（F14）。
    func testDeviceLocalWipeKeepsTheMemberRecordCleanupQueue() throws {
        let defaults = try Self.scratchDefaults()
        defaults.set(code, forKey: "familyCode")
        PendingMemberRecordCleanup.enqueue(preferredName, in: defaults)

        DeviceLocalWipe.arm(in: defaults)

        XCTAssertNil(defaults.string(forKey: "familyCode"), "前提：arm() 真的跑過了")
        XCTAssertEqual(PendingMemberRecordCleanup.entries(in: defaults).map(\.recordName), [preferredName],
                       "arm() 絕不能把這個 key 清掉：本機代碼已經沒了，只剩這份清單知道要刪哪一筆")
    }

    // MARK: - 10b. 1.17.3 P2-1：兄弟裝置離開只摘自己的代號（設計 DESIGN_sync_followups_2.md 第 1 節 D1）

    /// `departure` 的五種輸入：兩個代號（摘自己）、只剩自己、沒有 activation、空陣列、解不開；外加「自己本來就不在」。
    /// detach 寫出的 `clearedFields` **剛好是** dataJSON、contentHash——多清 starEventsJSON 就是 F2（兄弟送出、建立者
    /// 還沒套用的事件跟著不見）。不設 state、不碰事件／捨棄清單／暱稱／epoch：`memberFields` 不寫 nil 欄位，它們原樣留著。
    func testDepartureDecisionOnlyDetachesWhileAnotherDeviceRemains() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let activatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        var record = Fixture.record(name: preferredName, creator: me, memberId: me, code: code)
        record.dataJSON = Data("家庭資料".utf8)
        record.contentHash = "hash"
        record.starEventsJSON = StarEvent.encodeList([Fixture.event()])
        record.discardedJSON = DiscardList(entries: [DiscardedEntry(id: UUID(), kind: DiscardedEntry.Kind.template,
                                                                    discardedVersion: now)]).encoded()
        record.label = "媽媽的 iPhone"
        record.epoch = "epoch-1"

        // 兩個代號：只摘掉自己的。
        record.activation = MemberActivation(activatedAt: activatedAt, generation: 3,
                                             reviewedByDevice: ["aaaa1111", "bbbb2222"]).encoded()
        guard case .detach(let dto) = MemberRecordPlanner.departure(existing: record, deviceTag: "bbbb2222", now: now) else {
            return XCTFail("還有另一台：只摘代號")
        }
        XCTAssertEqual(dto.recordName, preferredName)
        XCTAssertEqual(MemberActivation.decode(dto.activation),
                       MemberActivation(activatedAt: activatedAt, generation: 3, reviewedByDevice: ["aaaa1111"]),
                       "同一個 activatedAt／generation，只少這台的代號")
        XCTAssertEqual(dto.clearedFields, [MemberRecordDTO.Field.dataJSON, MemberRecordDTO.Field.contentHash],
                       "剛好清 dataJSON、contentHash（多清事件＝F2）")
        XCTAssertNil(dto.state, "不改 state（left 會停掉兄弟的 upAt 規則，idle 可能被建立者整筆跳過）")
        XCTAssertNil(dto.starEventsJSON, "不寫事件＝原樣留著")
        XCTAssertNil(dto.discardedJSON)
        XCTAssertNil(dto.label)
        XCTAssertNil(dto.epoch)
        XCTAssertNil(dto.dataJSON)
        XCTAssertNil(dto.contentHash)
        XCTAssertEqual(dto.familyCode, code)
        XCTAssertEqual(dto.memberId, me)
        XCTAssertEqual(dto.updatedAt, now)

        // 自己本來就不在：照樣 detach（清內容），代號原樣。
        guard case .detach(let notMine) = MemberRecordPlanner.departure(existing: record, deviceTag: "cccc3333",
                                                                         now: now) else {
            return XCTFail("自己不在、別台在：照樣只清內容")
        }
        XCTAssertEqual(MemberActivation.decode(notMine.activation)?.reviewedByDevice, ["aaaa1111", "bbbb2222"])
        XCTAssertEqual(notMine.clearedFields, [MemberRecordDTO.Field.dataJSON, MemberRecordDTO.Field.contentHash])

        // 只剩自己：最後一台。
        record.activation = MemberActivation(activatedAt: activatedAt, generation: 3,
                                             reviewedByDevice: ["bbbb2222"]).encoded()
        XCTAssertEqual(MemberRecordPlanner.departure(existing: record, deviceTag: "bbbb2222", now: now), .retireWhole)

        // 空陣列：沒有任何裝置。
        record.activation = MemberActivation(activatedAt: activatedAt, generation: 3, reviewedByDevice: []).encoded()
        XCTAssertEqual(MemberRecordPlanner.departure(existing: record, deviceTag: "bbbb2222", now: now), .retireWhole)

        // 沒有 activation（§6 沒做完的記錄）。
        record.activation = nil
        XCTAssertEqual(MemberRecordPlanner.departure(existing: record, deviceTag: "bbbb2222", now: now), .retireWhole)

        // 解不開（比這台新的格式）：看不懂的不刪——只清內容、不寫 activation。
        record.activation = Data(#"{"future":true}"#.utf8)
        guard case .detach(let unknown) = MemberRecordPlanner.departure(existing: record, deviceTag: "bbbb2222",
                                                                        now: now) else {
            return XCTFail("activation 解不開：detach（不刪、不改 activation）")
        }
        XCTAssertNil(unknown.activation, "看不懂的 activation 原樣留著（nil＝不覆寫）")
        XCTAssertEqual(unknown.clearedFields, [MemberRecordDTO.Field.dataJSON, MemberRecordDTO.Field.contentHash])
        XCTAssertNil(unknown.state)
    }

    /// D2：`retire(.detaching)` 在記錄上還有別台代號時只寫一次（條件寫入）、**不刪、不進佇列**；寫上去的是少一個代號的
    /// activation 與清空的 dataJSON／contentHash，事件、捨棄清單、暱稱、state 原樣留著。
    func testDetachingRetireOnlyWritesAndKeepsTheRecordForTheSibling() async throws {
        let defaults = try Self.scratchDefaults()
        let gateway = FakeFamilyCloudGateway()
        let event = Fixture.event()
        await gateway.setMemberRecord(Self.sharedRecord(name: preferredName, me: me, code: code,
                                                        tags: ["aaaa1111", "bbbb2222"], events: [event]))
        let stored = await gateway.memberRecords[preferredName]
        let base = try XCTUnwrap(stored)

        let store = MemberRecordStore(gateway: gateway)
        let done = await store.retire(recordName: preferredName, base: base, code: code, me: me,
                                      reason: .detaching, defaults: defaults, deviceTag: "bbbb2222")
        XCTAssertTrue(done, "這台的部分收乾淨了")
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["saveMemberRecord"], "只寫一次，沒有刪除")
        let writes = await gateway.memberSaves
        XCTAssertEqual(try XCTUnwrap(writes.last).clearedFields,
                       [MemberRecordDTO.Field.dataJSON, MemberRecordDTO.Field.contentHash], "剛好清兩個欄位")
        let after = await gateway.memberRecords[preferredName]
        let record = try XCTUnwrap(after, "記錄留給同一個 Apple ID 的另一台")
        XCTAssertEqual(MemberActivation.decode(record.activation)?.reviewedByDevice, ["aaaa1111"])
        XCTAssertNil(record.dataJSON, "F14：家庭資料內容清掉")
        XCTAssertNil(record.contentHash)
        XCTAssertEqual(StarEvent.decodeList(record.starEventsJSON).events.map(\.id), [event.id], "事件原樣留著（F2）")
        XCTAssertEqual(record.state, MemberRecordState.active, "state 不變")
        XCTAssertEqual(record.label, "暱稱")
        XCTAssertNotNil(record.discardedJSON)
        XCTAssertTrue(PendingMemberRecordCleanup.entries(in: defaults).isEmpty, "不進佇列")
    }

    /// D2：第一次寫入 `serverRecordChanged`（另一台剛寫過、多了一個代號與一筆事件）→ 以記錄名重讀、照較新的那一版重算再寫。
    func testDetachingRetireRereadsAndRecomputesOnConflict() async throws {
        let defaults = try Self.scratchDefaults()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMemberRecord(Self.sharedRecord(name: preferredName, me: me, code: code,
                                                        tags: ["aaaa1111", "bbbb2222"], events: []))
        let stale = await gateway.memberRecords[preferredName]
        let base = try XCTUnwrap(stale)
        let siblingEvent = Fixture.event()
        var newer = Self.sharedRecord(name: preferredName, me: me, code: code,
                                      tags: ["aaaa1111", "bbbb2222", "cccc3333"], events: [siblingEvent])
        newer.recordChangeTag = "newer"
        await gateway.setMemberRecord(newer)

        let store = MemberRecordStore(gateway: gateway)
        let done = await store.retire(recordName: preferredName, base: base, code: code, me: me,
                                      reason: .detaching, defaults: defaults, deviceTag: "bbbb2222")
        XCTAssertTrue(done)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["saveMemberRecord", "fetchMemberRecords", "saveMemberRecord"], "衝突 → 重讀 → 重寫")
        let after = await gateway.memberRecords[preferredName]
        let record = try XCTUnwrap(after)
        XCTAssertEqual(MemberActivation.decode(record.activation)?.reviewedByDevice, ["aaaa1111", "cccc3333"],
                       "照較新的那一版重算：另一台剛加的代號留著")
        XCTAssertEqual(StarEvent.decodeList(record.starEventsJSON).events.map(\.id), [siblingEvent.id])
        let deleted = await gateway.deletedNames
        XCTAssertTrue(deleted.isEmpty)
    }

    /// D2：寫不出去（離線）→ 佇列記一筆 mode＝detach；`retireMine` 找不到自己（離線）也記 detach，不是刪除。
    func testDetachingRetireQueuesADetachWhenItCannotWrite() async throws {
        let defaults = try Self.scratchDefaults()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMemberRecord(Self.sharedRecord(name: preferredName, me: me, code: code,
                                                        tags: ["aaaa1111", "bbbb2222"], events: []))
        let stored = await gateway.memberRecords[preferredName]
        let base = try XCTUnwrap(stored)
        await gateway.setErrorAlways("saveMemberRecord", FamilyCloudError(code: .networkUnavailable, message: "offline"))

        let store = MemberRecordStore(gateway: gateway)
        let done = await store.retire(recordName: preferredName, base: base, code: code, me: me,
                                      reason: .detaching, defaults: defaults, deviceTag: "bbbb2222")
        XCTAssertFalse(done)
        let entries = PendingMemberRecordCleanup.entries(in: defaults)
        XCTAssertEqual(entries.map(\.recordName), [preferredName])
        XCTAssertEqual(entries.map(\.mode), [PendingMemberRecordCleanup.Mode.detach], "記的是摘代號，不是刪除")
        let deleted = await gateway.deletedNames
        XCTAssertTrue(deleted.isEmpty, "絕不刪除")

        let offlineDefaults = try Self.scratchDefaults(function: "\(#function).undecided")
        let offline = FakeFamilyCloudGateway()
        await offline.goOffline()
        let undecided = await MemberRecordStore(gateway: offline)
            .retireMine(code: code, me: me, reason: .detaching, defaults: offlineDefaults, deviceTag: "bbbb2222")
        XCTAssertFalse(undecided)
        let queued = PendingMemberRecordCleanup.entries(in: offlineDefaults)
        XCTAssertEqual(queued.map(\.recordName), [preferredName])
        XCTAssertEqual(queued.map(\.mode), [PendingMemberRecordCleanup.Mode.detach])
    }

    /// D2：這台是最後一台（記錄上只剩自己的代號）→ 照現行告別寫入（state left、清三個欄位）再刪除。
    func testDetachingRetireOfTheLastDeviceStillSaysFarewellAndDeletes() async throws {
        let defaults = try Self.scratchDefaults()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMemberRecord(Self.sharedRecord(name: preferredName, me: me, code: code,
                                                        tags: ["bbbb2222"], events: [Fixture.event()]))
        let stored = await gateway.memberRecords[preferredName]
        let base = try XCTUnwrap(stored)

        let store = MemberRecordStore(gateway: gateway)
        let done = await store.retire(recordName: preferredName, base: base, code: code, me: me,
                                      reason: .detaching, defaults: defaults, deviceTag: "bbbb2222")
        XCTAssertTrue(done)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["saveMemberRecord", "deleteRecord"], "先寫 left＋清內容，再刪")
        let writes = await gateway.memberSaves
        let farewell = try XCTUnwrap(writes.last)
        XCTAssertEqual(farewell.state, MemberRecordState.left)
        XCTAssertEqual(farewell.clearedFields, [MemberRecordDTO.Field.dataJSON, MemberRecordDTO.Field.contentHash,
                                                MemberRecordDTO.Field.starEventsJSON])
        let after = await gateway.memberRecords[preferredName]
        XCTAssertNil(after)
    }

    /// D3：佇列裡的 detach 項目（本機已經沒有家庭代碼）。還有別台 → 只摘代號、不刪；只剩自己 → 告別＋刪除；
    /// 記錄不在 → 移除項目；三種都出佇列。
    func testCleanupQueueDetachEntriesFollowTheDepartureDecision() async throws {
        let defaults = try Self.scratchDefaults()
        let gateway = FakeFamilyCloudGateway()
        let siblingName = "family-OTHERCODE-m-\(me)"
        let lastName = "family-LASTCODE01-m-\(me)"
        let goneName = "family-GONECODE01-m-\(me)"
        await gateway.setMemberRecord(Self.sharedRecord(name: siblingName, me: me, code: "OTHERCODE",
                                                        tags: ["aaaa1111", "bbbb2222"], events: []))
        await gateway.setMemberRecord(Self.sharedRecord(name: lastName, me: me, code: "LASTCODE01",
                                                        tags: ["bbbb2222"], events: []))
        for name in [siblingName, lastName, goneName] {
            PendingMemberRecordCleanup.enqueue(name, mode: PendingMemberRecordCleanup.Mode.detach, in: defaults)
        }

        let removed = await MemberRecordStore(gateway: gateway).drainCleanupQueue(defaults: defaults,
                                                                                  deviceTag: "bbbb2222")
        XCTAssertEqual(removed, 3)
        XCTAssertTrue(PendingMemberRecordCleanup.entries(in: defaults).isEmpty)
        let records = await gateway.memberRecords
        let sibling = try XCTUnwrap(records[siblingName], "還有別台：記錄留著")
        XCTAssertEqual(MemberActivation.decode(sibling.activation)?.reviewedByDevice, ["aaaa1111"])
        XCTAssertNil(sibling.dataJSON)
        XCTAssertNil(records[lastName], "最後一台：告別＋刪除")
        let deleted = await gateway.deletedNames
        XCTAssertEqual(deleted, [lastName], "只刪最後一台那一筆")
    }

    /// D3：detach 項目的記錄名屬於這台**目前的**家庭代碼＝這台又加入同一個家庭、正在用它 → 跳過（不讀、不寫、不刪）。
    /// 舊項目（沒有 mode）照舊直接刪，不看代碼。拿不到這台的代號、或讀回來不是自己的 → 留著。
    func testCleanupQueueSkipsDetachEntriesOfTheCurrentFamilyButStillDeletesLegacyEntries() async throws {
        let defaults = try Self.scratchDefaults()
        defaults.set(code, forKey: "familyCode")
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMemberRecord(Self.sharedRecord(name: preferredName, me: me, code: code,
                                                        tags: ["bbbb2222"], events: []))
        PendingMemberRecordCleanup.enqueue(preferredName, mode: PendingMemberRecordCleanup.Mode.detach, in: defaults)

        let store = MemberRecordStore(gateway: gateway)
        let skipped = await store.drainCleanupQueue(defaults: defaults, deviceTag: "bbbb2222")
        XCTAssertEqual(skipped, 0)
        let calls = await gateway.calls
        XCTAssertTrue(calls.isEmpty, "屬於目前家庭的 detach 項目：一個網路呼叫都不打")
        XCTAssertEqual(PendingMemberRecordCleanup.entries(in: defaults).map(\.recordName), [preferredName],
                       "留給成員路線 ⑦ 撤銷")

        // 拿不到這台的代號：分不出哪一個是自己的 → 留著。
        defaults.removeObject(forKey: "familyCode")
        let noTag = await store.drainCleanupQueue(defaults: defaults, deviceTag: nil)
        XCTAssertEqual(noTag, 0)
        let stillThere = await gateway.memberRecords[preferredName]
        XCTAssertNotNil(stillThere)
        XCTAssertEqual(PendingMemberRecordCleanup.entries(in: defaults).count, 1)

        // 讀回來不是自己的（換了 Apple ID）→ 不碰、留著。
        let otherDefaults = try Self.scratchDefaults(function: "\(#function).other")
        let squatted = FakeFamilyCloudGateway()
        await squatted.setMemberRecord(Fixture.record(name: preferredName, creator: "_squatter",
                                                      memberId: "_squatter", code: code))
        PendingMemberRecordCleanup.enqueue(preferredName, mode: PendingMemberRecordCleanup.Mode.detach, in: otherDefaults)
        let notMine = await MemberRecordStore(gateway: squatted).drainCleanupQueue(defaults: otherDefaults,
                                                                                    deviceTag: "bbbb2222")
        XCTAssertEqual(notMine, 0)
        let squattedSaves = await squatted.callCount("saveMemberRecord")
        let squattedDeletes = await squatted.deletedNames
        XCTAssertEqual(squattedSaves, 0)
        XCTAssertTrue(squattedDeletes.isEmpty)

        // 舊項目（沒有 mode）：屬於目前家庭也照舊刪——語意和 1.17.2 相同。
        let legacyDefaults = try Self.scratchDefaults(function: "\(#function).legacy")
        legacyDefaults.set(code, forKey: "familyCode")
        let legacy = FakeFamilyCloudGateway()
        await legacy.setMemberRecord(Fixture.record(name: preferredName, creator: me, memberId: me, code: code))
        PendingMemberRecordCleanup.enqueue(preferredName, in: legacyDefaults)
        let deleted = await MemberRecordStore(gateway: legacy).drainCleanupQueue(defaults: legacyDefaults,
                                                                                  deviceTag: "bbbb2222")
        XCTAssertEqual(deleted, 1)
        let legacyDeleted = await legacy.deletedNames
        XCTAssertEqual(legacyDeleted, [preferredName])
    }

    /// D3：佇列格式。1.17.2 寫的 JSON（沒有 mode）照樣解得開（mode＝nil）；新項目只多一個 optional key，
    /// 舊項目重寫時不會多出 mode。
    func testCleanupQueueReadsTheOldFormatAndOnlyAddsAnOptionalKey() throws {
        let defaults = try Self.scratchDefaults()
        let old = #"[{"recordName":"family-OLDCODE-m-_member_A","queuedAt":"2026-10-30T00:00:00Z"}]"#
        defaults.set(Data(old.utf8), forKey: PendingMemberRecordCleanup.key)
        let now = ISO8601DateFormatter().date(from: "2026-10-31T00:00:00Z")!
        let entries = PendingMemberRecordCleanup.entries(now: now, in: defaults)
        XCTAssertEqual(entries.map(\.recordName), ["family-OLDCODE-m-_member_A"])
        XCTAssertEqual(entries.map(\.mode), [nil], "舊項目＝刪除")

        PendingMemberRecordCleanup.enqueue(preferredName, mode: PendingMemberRecordCleanup.Mode.detach, now: now,
                                           in: defaults)
        let data = try XCTUnwrap(defaults.data(forKey: PendingMemberRecordCleanup.key))
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(raw.count, 2)
        XCTAssertNil(raw[0]["mode"], "舊項目重寫時不多出 key")
        XCTAssertEqual(raw[1]["mode"] as? String, "detach")
        XCTAssertEqual(MemberRecordName.familyCode(of: preferredName), code, "清佇列時從記錄名拿家庭代碼")
        XCTAssertEqual(MemberRecordName.familyCode(of: "\(preferredName)-ABC23456"), code)
        XCTAssertNil(MemberRecordName.familyCode(of: "family-\(code)"))
        XCTAssertNil(MemberRecordName.familyCode(of: "something-else"))
    }

    // MARK: - 11. 批次讀與發現查詢（§3.2 步驟 3a、§3.4；PR6a）

    /// 每位成員的記錄名字（建立者要讀的那些）。
    private func peerName(_ index: Int) -> String {
        "family-\(code)-m-" + String(format: "_p%02d", index)
    }

    private func seedPeers(_ gateway: FakeFamilyCloudGateway, count: Int) async {
        for index in 1...count {
            let name = peerName(index)
            let memberId = String(format: "_p%02d", index)
            await gateway.setMemberRecord(Fixture.record(name: name, creator: memberId,
                                                         memberId: memberId, code: code))
        }
    }

    /// 規格 §3.2：「單次操作上限是 400 個 item 與 2 MB，成員記錄每筆約 300 KB，
    /// 所以批次讀每次最多 5 筆，分批讀取。」
    func testBatchReadSendsAtMostFiveNamesPerCall() async {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 12)
        let store = MemberRecordStore(gateway: gateway)

        let names = (1...12).map { peerName($0) }
        let outcome = await store.fetchMembers(names: names)

        XCTAssertEqual(outcome.batchCount, 3)
        let batches = await gateway.memberFetchBatches
        XCTAssertEqual(batches.map(\.count), [5, 5, 2])
        XCTAssertEqual(batches.flatMap { $0 }, names, "分批不改順序，也不漏人")
        XCTAssertEqual(outcome.found.map(\.recordName), names)
        XCTAssertEqual(outcome.missing, [])
        XCTAssertEqual(outcome.skipped, [])
        XCTAssertNil(outcome.diagnostic)
    }

    func testBatchReadNeverTouchesTheGatewayForAnEmptyList() async {
        let gateway = FakeFamilyCloudGateway()
        let store = MemberRecordStore(gateway: gateway)
        let outcome = await store.fetchMembers(names: [])
        XCTAssertEqual(outcome.batchCount, 0)
        let calls = await gateway.calls
        XCTAssertEqual(calls, [], "名單是空的（還沒有成員）就一個網路呼叫都不多")
    }

    func testBatchReadDeduplicatesNames() async {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 2)
        let store = MemberRecordStore(gateway: gateway)
        let outcome = await store.fetchMembers(names: [peerName(1), peerName(1), peerName(2)])
        let batches = await gateway.memberFetchBatches
        XCTAssertEqual(batches, [[peerName(1), peerName(2)]])
        XCTAssertEqual(outcome.found.count, 2)
    }

    /// 逐筆處理的第一種：`unknownItem` ＝ 記錄不在（成員離開或換了 Apple ID）。
    func testMissingRecordsComeBackAsMissingNotAsFailures() async {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 2)
        let store = MemberRecordStore(gateway: gateway)

        let outcome = await store.fetchMembers(names: [peerName(1), peerName(9), peerName(2)])
        XCTAssertEqual(outcome.found.map(\.recordName), [peerName(1), peerName(2)])
        XCTAssertEqual(outcome.missing, [peerName(9)])
        XCTAssertEqual(outcome.skipped, [])
    }

    /// 逐筆處理的第二種：**其他錯誤只讓這一位這一輪略過**，同一批的其他人照常回來。
    /// 這一條是這個 PR 的主要退化風險：誤判成 `missing` 會讓名單標成「記錄已不在」，
    /// 家長會以為成員離開了；整批丟錯則會讓所有人的星星事件都晚一輪。
    func testOnePerItemErrorSkipsOnlyThatMember() async {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 3)
        await gateway.setMemberFetchError(peerName(2), FamilyCloudError(code: .networkFailure,
                                                                        message: "item failed"))
        let store = MemberRecordStore(gateway: gateway)

        let outcome = await store.fetchMembers(names: [peerName(1), peerName(2), peerName(3)])
        XCTAssertEqual(outcome.found.map(\.recordName), [peerName(1), peerName(3)])
        XCTAssertEqual(outcome.missing, [])
        XCTAssertEqual(outcome.skipped, [MemberRecordStore.SkippedMember(recordName: peerName(2),
                                                                         reason: "offline")])
        XCTAssertNil(outcome.diagnostic, "整批沒有失敗")
        XCTAssertEqual(outcome.batchCount, 1)
    }

    /// 逐筆的 `unknownItem` 錯誤照正式 gateway 的規則映成「記錄不在」。
    func testAPerItemUnknownItemIsTreatedAsAMissingRecord() async {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 2)
        await gateway.setMemberFetchError(peerName(1), FamilyCloudError(code: .unknownItem))
        let store = MemberRecordStore(gateway: gateway)

        let outcome = await store.fetchMembers(names: [peerName(1), peerName(2)])
        XCTAssertEqual(outcome.missing, [peerName(1)])
        XCTAssertEqual(outcome.found.map(\.recordName), [peerName(2)])
    }

    /// 整批失敗（離線、未登入）：這一批和還沒送出的批次都算「這一輪略過」，
    /// **一個都不會被誤判成記錄不在**，而且不再多打 N 次註定失敗的網路。
    func testAWholeBatchFailureSkipsEveryoneLeftWithoutInventingMissingRecords() async {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 12)
        await gateway.setErrorOnce("fetchMemberRecords", FamilyCloudError(code: .networkUnavailable,
                                                                          message: "offline"))
        let store = MemberRecordStore(gateway: gateway)

        let names = (1...12).map { peerName($0) }
        let outcome = await store.fetchMembers(names: names)

        XCTAssertEqual(outcome.diagnostic, "offline")
        XCTAssertEqual(outcome.found, [])
        XCTAssertEqual(outcome.missing, [], "離線不等於記錄不在")
        XCTAssertEqual(outcome.skipped.map(\.recordName), names)
        let fetchCalls = await gateway.callCount("fetchMemberRecords")
        XCTAssertEqual(fetchCalls, 1, "剩下的批次不再送出")
    }

    /// 三個桶子加起來一定等於傳進去的名字：漏掉一位＝他的內容與星星事件永遠讀不到。
    func testEveryRequestedNameLandsInExactlyOneBucket() async {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 6)
        await gateway.setMemberFetchError(peerName(3), FamilyCloudError(code: .requestRateLimited))
        let store = MemberRecordStore(gateway: gateway)

        let names = (1...6).map { peerName($0) } + [peerName(42)]
        let outcome = await store.fetchMembers(names: names)
        let covered = outcome.found.map(\.recordName) + outcome.missing + outcome.skipped.map(\.recordName)
        XCTAssertEqual(Set(covered), Set(names))
        XCTAssertEqual(covered.count, names.count)
        XCTAssertEqual(outcome.results.count, names.count)
    }

    /// 1.17.2 H4-3：成員記錄長大之後，5 筆一批超過單次 2 MB → 整批丟 `limitExceeded`。改成一筆一筆讀，
    /// 結果照樣歸進三個桶子（加起來＝傳進去的名字），其他批次不受影響。修復前：整批 5 位全部「這一輪略過」，
    /// 而且每一輪都一樣——他們的星星事件永遠讀不到。
    func testAnOversizedBatchFallsBackToOneByOneReads() async {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 6)
        for index in 1...4 {
            guard var record = await gateway.memberRecords[peerName(index)] else { return XCTFail("前置") }
            record.dataJSON = Data(repeating: 0x20, count: 600_000)   // 4 × 600 KB > 2 MB
            await gateway.setMemberRecord(record)
        }
        await gateway.setMemberFetchError(peerName(5), FamilyCloudError(code: .networkFailure, message: "item failed"))
        let store = MemberRecordStore(gateway: gateway)

        let names = (1...6).map { peerName($0) } + [peerName(42)]
        let outcome = await store.fetchMembers(names: names)

        XCTAssertEqual(outcome.found.map(\.recordName), [1, 2, 3, 4, 6].map { peerName($0) },
                       "太大的那一批改逐筆讀，每一位都讀到")
        XCTAssertEqual(outcome.missing, [peerName(42)])
        XCTAssertEqual(outcome.skipped.map(\.recordName), [peerName(5)], "逐筆錯誤只略過那一位")
        XCTAssertNil(outcome.diagnostic)
        let covered = outcome.found.map(\.recordName) + outcome.missing + outcome.skipped.map(\.recordName)
        XCTAssertEqual(Set(covered), Set(names))
        XCTAssertEqual(covered.count, names.count, "三個桶子加起來＝傳進去的名字")
        let batches = await gateway.memberFetchBatches
        XCTAssertEqual(batches.map(\.count), [5, 1, 1, 1, 1, 1, 2], "整批一次、逐筆五次、下一批照常")
        XCTAssertEqual(outcome.batchCount, 7)
    }

    /// 逐筆讀的途中遇到帳號／網路層級的錯誤：照舊停掉剩下的（這一批剩下的與之後的批次都算略過），不誤判成記錄不在。
    func testOneByOneFallbackStillStopsOnAnAccountLevelError() async {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 7)
        for index in 1...5 {
            guard var record = await gateway.memberRecords[peerName(index)] else { return XCTFail("前置") }
            record.dataJSON = Data(repeating: 0x20, count: 500_000)
            await gateway.setMemberRecord(record)
        }
        // 第 1 次呼叫（整批 5 × 500 KB）照 Fake 的 2 MB 規則丟 limitExceeded；第 2 次（逐筆第一位）照常；第 3 次離線。
        let hooked = HookedFamilyCloudGateway(base: gateway)
        let counter = H43FetchCounter()
        await hooked.setMemberFetchHook { _ in
            if await counter.next() == 3 {
                await gateway.setErrorOnce("fetchMemberRecords",
                                           FamilyCloudError(code: .networkUnavailable, message: "offline"))
            }
        }
        let store = MemberRecordStore(gateway: hooked)
        let names = (1...7).map { peerName($0) }
        let outcome = await store.fetchMembers(names: names)
        XCTAssertEqual(outcome.found.map(\.recordName), [peerName(1)])
        XCTAssertEqual(outcome.missing, [], "離線不等於記錄不在")
        XCTAssertEqual(outcome.skipped.map(\.recordName), (2...7).map { peerName($0) })
        XCTAssertEqual(outcome.diagnostic, "offline")
    }

    /// 薄殼的結果直接餵給名單狀態機：這是 §3.2 步驟 3 → 4a 的接縫。
    func testBatchResultsUpdateTheRosterInOneStep() async throws {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 2)
        await gateway.setMemberFetchError(peerName(2), FamilyCloudError(code: .networkFailure))
        let store = MemberRecordStore(gateway: gateway)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        var roster = FamilyRoster(FamilyRosterPayload(members: [
            .init(memberId: "_p01", recordName: peerName(1), status: MemberRosterStatus.active, firstSeenAt: now),
            .init(memberId: "_p02", recordName: peerName(2), status: MemberRosterStatus.active, firstSeenAt: now),
            .init(memberId: "_p03", recordName: peerName(3), status: MemberRosterStatus.active, firstSeenAt: now)
        ]))
        let outcome = await store.fetchMembers(names: roster.fetchTargets)
        let noted = roster.noteFetch(outcome.results, code: code, me: "_creator_A", now: now)

        XCTAssertEqual(noted.seen, ["_p01"])
        XCTAssertEqual(noted.missing, [peerName(3)], "沒種的那一筆＝記錄不在")
        XCTAssertEqual(noted.skipped, [peerName(2)])
        // 1.17.1 第二輪（M12）：lastSeenAt 記**記錄的 modificationDate**，不是讀到的 now（這支原本釘的是 now）。
        let seenRecord = outcome.results.compactMap { result -> MemberRecordDTO? in
            if case .found(let dto) = result, dto.memberId == "_p01" { return dto }
            return nil
        }.first
        XCTAssertNotNil(seenRecord?.modificationDate)
        XCTAssertEqual(try XCTUnwrap(roster.member(memberId: "_p01")).lastSeenAt, seenRecord?.modificationDate)
        XCTAssertNil(try XCTUnwrap(roster.member(memberId: "_p02")).lastSeenAt, "略過的一格都不動")
        XCTAssertEqual(try XCTUnwrap(roster.member(memberId: "_p03")).missingSince, now)
    }

    // MARK: 發現查詢（§3.4）

    func testDiscoverQueriesWithTheTwentyResultLimit() async {
        let gateway = FakeFamilyCloudGateway()
        await seedPeers(gateway, count: 3)
        let store = MemberRecordStore(gateway: gateway)

        guard case .records(let records) = await store.discover(code: code) else {
            return XCTFail("查詢應該成功")
        }
        XCTAssertEqual(records.count, 3)
        let queries = await gateway.memberQueries
        XCTAssertEqual(queries, [FakeFamilyCloudGateway.MemberQuery(familyCode: code, limit: 20)],
                       "§3.4：resultsLimit 20")
    }

    /// F9：索引沒部署／離線 → `.failed`，呼叫端才不會把它當成「沒有新成員」而更新節流計時。
    func testDiscoverReportsWhyItFailedInsteadOfReturningNothing() async {
        let gateway = FakeFamilyCloudGateway()
        await gateway.setErrorAlways("queryMemberRecords", FamilyCloudError(code: .serverRejectedRequest))
        let store = MemberRecordStore(gateway: gateway)
        let noIndex = await store.discover(code: code)
        XCTAssertEqual(noIndex, .failed(reason: "no-index"))

        let offline = FakeFamilyCloudGateway()
        await offline.goOffline()
        let offlineResult = await MemberRecordStore(gateway: offline).discover(code: code)
        XCTAssertEqual(offlineResult, .failed(reason: "offline"))
    }

    // MARK: - 測試工具

    /// 每支測試一個乾淨的 suite，不污染 `UserDefaults.standard`。
    private static func scratchDefaults(function: String = #function) throws -> UserDefaults {
        let name = "MemberRecordStoreTests.\(function)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// 1.17.3（P2-1）：同一個 Apple ID 共用的那一筆（帶內容、事件、捨棄清單、暱稱與 activation 的代號）。
    private static func sharedRecord(name: String, me: String, code: String, tags: [String],
                                     events: [StarEvent]) -> MemberRecordDTO {
        var dto = Fixture.record(name: name, creator: me, memberId: me, code: code)
        dto.dataJSON = Data("家庭資料".utf8)
        dto.contentHash = "hash"
        dto.epoch = "epoch-1"
        dto.label = "暱稱"
        dto.starEventsJSON = events.isEmpty ? nil : StarEvent.encodeList(events)
        dto.discardedJSON = DiscardList(entries: [DiscardedEntry(id: UUID(), kind: DiscardedEntry.Kind.template,
                                                                 discardedVersion: Date(timeIntervalSince1970: 1))])
            .encoded()
        dto.activation = MemberActivation(activatedAt: Date(timeIntervalSince1970: 1), generation: 1,
                                          reviewedByDevice: tags).encoded()
        return dto
    }

    private enum Fixture {

        static func record(name: String, creator: String?, memberId: String?, code: String) -> MemberRecordDTO {
            var dto = MemberRecordDTO(recordName: name)
            dto.creatorUserRecordName = creator
            dto.memberId = memberId
            dto.familyCode = code
            dto.state = MemberRecordState.active
            dto.modificationDate = Date()
            return dto
        }

        static func event(child: UUID = UUID()) -> StarEvent {
            StarEvent(id: UUID(), src: "test", child: child, at: Date(), ep: "epoch-1", by: "_member_A", dCur: 1, dTot: 1)
        }

        static func inputs(me: String, code: String,
                           rosterStatus: String? = MemberRosterStatus.active,
                           activation: MemberActivation? = MemberActivation(activatedAt: Date(timeIntervalSince1970: 1),
                                                                            generation: 1,
                                                                            reviewedByDevice: ["abcd1234"]),
                           events: [StarEvent] = []) -> MemberWriteInputs {
            let snapshot = try? MemberSnapshotCodec.encodedPayload(snapshot())
            return MemberWriteInputs(
                recordName: "family-\(code)-m-\(me)", code: code, me: me, existing: nil,
                rosterStatus: rosterStatus, snapshot: snapshot, events: events,
                discarded: DiscardList(), activation: activation, epoch: "epoch-1",
                hasLocalOnlyContent: true, differsFromCanonical: true, absorbedTagMatches: false,
                now: Date(timeIntervalSince1970: 1_800_000_000)
            )
        }

        /// 直接構造快照（不經 SwiftData），純函式測試才不用開 ModelContainer。
        static func snapshot(childNames: [String] = ["小倢"],
                             templateTitles: [String] = ["刷牙"],
                             templates: [(UUID, String, Date)]? = nil,
                             exportedAt: Date = Date(timeIntervalSince1970: 1_000),
                             updatedAt: Date = Date(timeIntervalSince1970: 500),
                             instanceDate: Date = Date(timeIntervalSince1970: 400),
                             birthDate: Date = Date(timeIntervalSince1970: 300),
                             childStars: Int = 10,
                             travel: Bool = false) -> FamilySnapshotData {
            // 名字 → 固定 id，兩種順序才是「同一份內容」。
            func id(_ seed: String) -> UUID {
                let bytes = Array(seed.utf8.prefix(16)) + Array(repeating: UInt8(0), count: 16)
                return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                                   bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
            }
            let templateSnaps = (templates ?? templateTitles.map { (id($0), $0, updatedAt) }).map {
                FamilySnapshotData.TemplateSnap(id: $0.0, title: $0.1, taskDescription: nil,
                                                iconName: "star", category: "daily", difficulty: "easy",
                                                pointValue: 2, requiresProof: false, sortOrder: 0,
                                                updatedAt: $0.2)
            }
            let children = childNames.map { name in
                FamilySnapshotData.ChildSnap(
                    id: id(name), name: name, avatarName: "figure.child",
                    currentStars: childStars, totalStarsEarned: childStars,
                    currentStreak: 0, longestStreak: 0, assignments: [],
                    updatedAt: updatedAt, streakUpdatedAt: updatedAt, starsUpdatedAt: updatedAt,
                    lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
                    bonusHistory: nil, birthDate: birthDate, gender: nil, growthRecords: []
                )
            }
            let instance = FamilySnapshotData.InstanceSnap(
                id: id("instance"), assignmentId: id("assignment"), date: instanceDate,
                status: "pending", pointsAwarded: 0, submittedAt: nil, reviewedAt: nil,
                updatedAt: updatedAt
            )
            return FamilySnapshotData(
                version: 4, exportedAt: exportedAt, familyName: "測試家庭",
                levelDefinitions: [], taskTemplates: templateSnaps, rewards: [], children: children,
                tombstones: [], instances: [instance], redemptions: [], achievements: [], penalties: [],
                penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
                travelShareURL: travel ? "https://www.icloud.com/share/FAKE" : nil,
                travelShareUpdatedAt: travel ? updatedAt : nil,
                travelShareGeneration: travel ? 3 : nil,
                travelOwnerRecordName: travel ? "_creator_A" : nil
            )
        }
    }
}

/// H4-3 測試用：數 `fetchMemberRecords` 被呼叫了幾次。
private actor H43FetchCounter {
    private var calls = 0
    func next() -> Int {
        calls += 1
        return calls
    }
}
