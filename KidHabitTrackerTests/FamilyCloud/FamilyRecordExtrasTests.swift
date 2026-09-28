import XCTest
@testable import KidHabitTracker

/// 1.17 第 3 個 PR：ext* 擴充欄位的編解碼與保留（規格 §2.3、§4.6、§4.7；§11.1 那一列）。
///
/// 規格 §11.1 寫明這裡**只驗本機編解碼**——「舊版四欄寫回後伺服器保留 ext*」要靠
/// 階段 0 的做法 C 實測，不是單元測試能證明的事。
final class FamilyRecordExtrasTests: XCTestCase {

    private let childA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let childB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    /// 把 `encodedFields()` 的結果放回一筆記錄上，模擬「寫上去再讀回來」。
    private func roundTrip(_ extras: FamilyRecordExtras, dataJSON: Data? = nil) -> (FamilyRecordExtras, [String]) {
        var record = FamilyRecordDTO(recordName: "family-TESTCODE01")
        record.dataJSON = dataJSON
        record.ext = extras.encodedFields()
        return FamilyRecordExtras.decode(from: record)
    }

    // MARK: - 1. 每個欄位 round-trip

    func testEveryFieldSurvivesARoundTrip() {
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: 3, decidedAt: Date(timeIntervalSince1970: 1_700_000_000))
        extras.epoch = "EPOCH-1"
        extras.applied.insert(childA, firstSeenDay: 10)
        extras.applied.insert(childB, firstSeenDay: 20)
        extras.decided.record(childA, .skipped, day: 11)
        extras.decided.record(childB, .applied, day: 12)
        extras.dailyBonus.set(.init(amount: 3, opId: childA), childId: childA, dayKey: "20261002")
        extras.roster = FamilyRosterPayload(members: [
            .init(memberId: "_m1", recordName: "family-X-m-_m1", label: "媽媽的 iPhone",
                  status: "pending", firstSeenAt: Date(timeIntervalSince1970: 1_700_000_100))
        ])
        extras.deletionLog = [
            DeletionLogEntry(kind: "task", entityId: childA.uuidString,
                             deletedAt: Date(timeIntervalSince1970: 1_700_000_400),
                             title: "刷牙", byLabel: "媽媽的 iPhone")
        ]
        extras.heldTombstones = [
            HeldTombstone(childId: childB, tombstoneAt: Date(timeIntervalSince1970: 1_700_000_200),
                          heldUntil: Date(timeIntervalSince1970: 1_700_086_600))
        ]
        extras.dataHash = String(repeating: "a", count: 64)
        extras.starsWritten = [childA: StarsWrittenEntry(currentStars: 42, totalStarsEarned: 99,
                                                         starsUpdatedAt: Date(timeIntervalSince1970: 1_700_000_300))]
        extras.writer = "1.17.0(3)|_device"

        let (decoded, issues) = roundTrip(extras)
        XCTAssertEqual(issues, [])
        XCTAssertEqual(decoded, extras)
    }

    func testEmptyExtrasRoundTripToEmptyExtras() {
        let (decoded, issues) = roundTrip(FamilyRecordExtras())
        XCTAssertEqual(issues, [])
        XCTAssertEqual(decoded, FamilyRecordExtras())
    }

    // MARK: - 2. 保留規則（§2.2）

    /// `encodedFields()` **只**產生 `Key.all` 裡的 key。這是「伺服器上這一版不認得的
    /// 欄位不會被清掉」的第一道保證（第二道是 `saveFamilyRecord` 只覆寫傳進去的 key，
    /// 第三道是條件寫入沿用伺服器記錄物件）。
    func testEncodedFieldsNeverProducesAKeyThisVersionDoesNotOwn() {
        var extras = FamilyRecordExtras()
        extras.epoch = "E"
        extras.syncState = ExtSyncState(on: false, generation: 0, decidedAt: Date())
        extras.dataHash = "deadbeef"
        extras.writer = "w"
        extras.roster = FamilyRosterPayload()
        let keys = Set(extras.encodedFields().keys)
        XCTAssertTrue(keys.isSubset(of: FamilyRecordExtras.Key.all), "多出來的 key：\(keys.subtracting(FamilyRecordExtras.Key.all))")
        XCTAssertEqual(FamilyRecordExtras.Key.all.count, 11, "規格 §2.3 就是 11 個欄位")
        XCTAssertTrue(FamilyRecordExtras.Key.all.allSatisfy { $0.hasPrefix("ext") })
        XCTAssertTrue(FamilyRecordExtras.Key.all.isDisjoint(with: FamilyRecordDTO.knownKeys),
                      "ext 欄位不可以和 1.16 的四個欄位重疊")
    }

    /// 伺服器上有這一版不認得的 ext 欄位：解碼時忽略，編碼時**不產生**它，
    /// 所以條件寫入不會覆寫到它。
    func testUnknownServerFieldsAreNeitherReadNorWritten() {
        var record = FamilyRecordDTO(recordName: "family-TESTCODE01")
        record.ext = ["extEpoch": .string("E"), "extFromTheFuture": .string("keep me"), "extFutureBytes": .data(Data([1, 2, 3]))]
        let (extras, issues) = FamilyRecordExtras.decode(from: record)
        XCTAssertEqual(issues, [])
        XCTAssertEqual(extras.epoch, "E")
        let written = extras.encodedFields()
        XCTAssertNil(written["extFromTheFuture"])
        XCTAssertNil(written["extFutureBytes"])
    }

    // MARK: - 3. 壞掉的欄位只影響自己（decode 絕不丟錯）

    func testABrokenFieldDoesNotTakeTheOthersDown() {
        var record = FamilyRecordDTO(recordName: "family-TESTCODE01")
        record.ext = [
            "extEpoch": .string("E"),
            "extSyncState": .data(Data("這不是 JSON".utf8)),
            "extAppliedStarEvents": .data(Data(repeating: 7, count: 19)),   // 不是 20 的倍數
            "extDecidedStarEvents": .data(Data(repeating: 7, count: 22)),   // 不是 21 的倍數
            "extDailyBonus": .data(Data("壞掉".utf8)),
            "extRosterJSON": .data(Data("壞掉".utf8)),
            "extDeletionLogJSON": .data(Data("壞掉".utf8)),
            "extHeldTombstonesJSON": .data(Data("壞掉".utf8)),
            "extStarsWritten": .data(Data("壞掉".utf8)),
            "extDataHash": .string("abc"),
            "extWriter": .string("w")
        ]
        let (extras, issues) = FamilyRecordExtras.decode(from: record)
        XCTAssertEqual(issues.count, 8, "八個壞掉的欄位各記一筆：\(issues)")
        XCTAssertEqual(extras.epoch, "E", "好的欄位照常解")
        XCTAssertEqual(extras.dataHash, "abc")
        XCTAssertEqual(extras.writer, "w")
        XCTAssertNil(extras.syncState)
        XCTAssertEqual(extras.applied.count, 0)
        XCTAssertEqual(extras.decided.count, 0)
        XCTAssertTrue(extras.dailyBonus.byChild.isEmpty)
        XCTAssertNil(extras.roster)
        XCTAssertEqual(extras.deletionLog, [])
        XCTAssertEqual(extras.heldTombstones, [])
        XCTAssertTrue(extras.starsWritten.isEmpty)
    }

    /// 型別不對（該是 Bytes 的欄位被寫成字串）也不可以讓解碼爆掉。
    func testWrongFieldTypesAreIgnored() {
        var record = FamilyRecordDTO(recordName: "family-TESTCODE01")
        record.ext = ["extAppliedStarEvents": .string("我不是二進位"), "extEpoch": .int64(7)]
        let (extras, issues) = FamilyRecordExtras.decode(from: record)
        XCTAssertEqual(issues, [])
        XCTAssertEqual(extras.applied.count, 0)
        XCTAssertNil(extras.epoch)
    }

    // MARK: - 4. AppliedStarEventSet（§2.3、§4.4）

    func testAppliedSetPacksTwentyBytesPerEntryInIdOrder() {
        var set = AppliedStarEventSet()
        set.insert(childB, firstSeenDay: 2)
        set.insert(childA, firstSeenDay: 1)
        let packed = set.packed()
        XCTAssertEqual(packed.count, 2 * AppliedStarEventSet.entryBytes)
        XCTAssertEqual([UInt8](packed)[0], 0x11, "依 id 排序：childA（0x11…）在前")
        XCTAssertEqual([UInt8](packed)[20], 0x22)
        // little-endian 的 firstSeenDay
        XCTAssertEqual(Array([UInt8](packed)[16 ..< 20]), [1, 0, 0, 0])

        var shuffled = AppliedStarEventSet()
        shuffled.insert(childA, firstSeenDay: 1)
        shuffled.insert(childB, firstSeenDay: 2)
        XCTAssertEqual(shuffled.packed(), packed, "插入順序不影響打包結果（排序穩定）")
        XCTAssertEqual(AppliedStarEventSet.unpack(packed), set)
    }

    func testAppliedSetIsMonotonic() {
        var set = AppliedStarEventSet()
        set.insert(childA, firstSeenDay: 10)
        set.insert(childA, firstSeenDay: 99)
        XCTAssertEqual(set.entries[childA], 10, "已存在的 id 不更新 firstSeenDay（I1 單調）")
        XCTAssertTrue(set.contains(childA))
        XCTAssertFalse(set.contains(childB))
    }

    func testAppliedSetPruneAndAcceptanceWindow() {
        var set = AppliedStarEventSet()
        set.insert(childA, firstSeenDay: 100)   // 今天是 221 → 121 天前
        set.insert(childB, firstSeenDay: 101)   // 120 天前
        set.prune(today: 221, retentionDays: 120)
        XCTAssertFalse(set.contains(childA))
        XCTAssertTrue(set.contains(childB), "剛好 120 天的留著")

        // §2.3 縮減：保留期 90，接受窗口跟著縮成 60（保留期 − 30 的安全邊界）。
        XCTAssertEqual(AppliedStarEventSet.acceptanceWindowDays(retentionDays: 120), 90)
        XCTAssertEqual(AppliedStarEventSet.acceptanceWindowDays(retentionDays: 90), 60)
        XCTAssertEqual(AppliedStarEventSet.acceptanceWindowDays(retentionDays: 10), 0)

        var recent = AppliedStarEventSet()
        recent.insert(childA, firstSeenDay: 50)
        recent.prune(today: 40, retentionDays: 90)
        XCTAssertTrue(recent.contains(childA), "時鐘倒退（day 比今天大）不可以把 id 刪掉")
    }

    func testAppliedSetCapacity() {
        var set = AppliedStarEventSet()
        XCTAssertFalse(set.isAtCapacity)
        for _ in 0 ..< AppliedStarEventSet.capacity { set.insert(UUID(), firstSeenDay: 1) }
        XCTAssertTrue(set.isAtCapacity, "到 8,000 筆就停止接受新事件（不修剪窗口內的 id）")
        XCTAssertEqual(set.packed().count, AppliedStarEventSet.capacity * 20)
    }

    func testAppliedSetRejectsMalformedData() {
        XCTAssertEqual(AppliedStarEventSet.unpack(Data(repeating: 1, count: 19)).count, 0)
        XCTAssertEqual(AppliedStarEventSet.unpack(Data()).count, 0)
        XCTAssertEqual(AppliedStarEventSet.unpack(nil).count, 0)
        XCTAssertFalse(AppliedStarEventSet.isWellFormed(Data(repeating: 1, count: 19)))
        XCTAssertTrue(AppliedStarEventSet.isWellFormed(Data(repeating: 1, count: 40)))
        XCTAssertTrue(AppliedStarEventSet.isWellFormed(nil))
    }

    // MARK: - 5. DecidedStarEventSet（§4.6）

    func testDecidedSetPacksTwentyOneBytesPerEntry() {
        var set = DecidedStarEventSet()
        set.record(childA, .applied, day: 5)
        set.record(childB, .skipped, day: 6)
        let packed = set.packed()
        XCTAssertEqual(packed.count, 2 * DecidedStarEventSet.entryBytes)
        XCTAssertEqual([UInt8](packed)[16], DecidedStarEventSet.Decision.applied.rawValue)
        XCTAssertEqual(DecidedStarEventSet.unpack(packed), set)
        XCTAssertEqual(set.decision(for: childB), .skipped)
        XCTAssertNil(set.decision(for: UUID()))
    }

    func testDecidedSetLatestDecisionWinsAndUnknownBytesAreSkipped() {
        var set = DecidedStarEventSet()
        set.record(childA, .applied, day: 5)
        set.record(childA, .skipped, day: 9)
        XCTAssertEqual(set.decision(for: childA), .skipped)

        var bytes = [UInt8](set.packed())
        bytes[16] = 99   // 認不得的 decision
        let decoded = DecidedStarEventSet.unpack(Data(bytes))
        XCTAssertEqual(decoded.count, 0, "認不得的那一筆略過，不丟錯")
        XCTAssertEqual(DecidedStarEventSet.unpack(Data(repeating: 1, count: 22)).count, 0)
    }

    func testDecidedSetPrune() {
        var set = DecidedStarEventSet()
        set.record(childA, .applied, day: 1)
        set.record(childB, .skipped, day: 200)
        set.prune(today: 200, retentionDays: 120)
        XCTAssertNil(set.decision(for: childA))
        XCTAssertEqual(set.decision(for: childB), .skipped)
    }

    // MARK: - 6. DailyBonusRegister（§4.2）

    func testDailyBonusJSONShapeMatchesTheSpec() throws {
        var register = DailyBonusRegister()
        let opId = UUID()
        register.set(.init(amount: 3, opId: opId), childId: childA, dayKey: "20261002")
        let data = try JSONEncoder.snapshotEncoder.encode(register)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let byChild = try XCTUnwrap(raw[childA.uuidString] as? [String: Any], "外層 key 是小孩 id 字串")
        let slot = try XCTUnwrap(byChild["20261002"] as? [String: Any], "內層 key 是 yyyyMMdd")
        XCTAssertEqual(slot["amount"] as? Int, 3)
        XCTAssertEqual(slot["opId"] as? String, opId.uuidString)
        XCTAssertEqual(try JSONDecoder.snapshotDecoder.decode(DailyBonusRegister.self, from: data), register)
    }

    func testDailyBonusKeepsSevenDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let today = Date(timeIntervalSince1970: 1_767_225_600)   // 2026-01-01
        var register = DailyBonusRegister()
        for offset in 0 ..< 10 {
            let day = calendar.date(byAdding: .day, value: -offset, to: today) ?? today
            register.set(.init(amount: offset, opId: UUID()),
                         childId: childA, dayKey: DailyBonusRegister.dayKey(for: day, calendar: calendar))
        }
        register.set(.init(amount: 1, opId: UUID()), childId: childB, dayKey: "壞掉的key")
        register.prune(today: today, keepingDays: 7, calendar: calendar)

        XCTAssertEqual(register.byChild[childA]?.count, 7, "今天加前 6 天")
        XCTAssertEqual(register.amount(childId: childA, dayKey: "20260101"), 0)
        XCTAssertEqual(register.amount(childId: childA, dayKey: "20251226"), 6)
        XCTAssertEqual(register.amount(childId: childA, dayKey: "20251225"), 0, "第 8 天已經被修剪掉")
        XCTAssertNil(register.byChild[childB], "壞掉的日期 key 丟掉，空的小孩也一起清掉")
    }

    // MARK: - 7. 雜湊與舊版偵測（§4.7）

    func testHashUsesTheStandardSHA256Vector() {
        XCTAssertEqual(FamilyRecordExtras.hash(ofDataJSON: Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(FamilyRecordExtras.hash(ofDataJSON: Data()).count, 64)
    }

    func testLegacyWriterDetection() {
        let payload = Data(#"{"version":4}"#.utf8)
        var record = FamilyRecordDTO(recordName: "family-TESTCODE01")
        record.dataJSON = payload

        var noEpoch = FamilyRecordExtras()
        noEpoch.dataHash = FamilyRecordExtras.hash(ofDataJSON: Data("別的東西".utf8))
        XCTAssertFalse(FamilyRecordExtras.wasLastWrittenByLegacyApp(record: record, extras: noEpoch),
                       "沒有 extEpoch＝1.17 從來沒寫過這個家庭，不做任何判斷")

        var matching = FamilyRecordExtras()
        matching.epoch = "E"
        matching.dataHash = FamilyRecordExtras.hash(ofDataJSON: payload)
        XCTAssertFalse(FamilyRecordExtras.wasLastWrittenByLegacyApp(record: record, extras: matching))

        var stale = matching
        stale.dataHash = FamilyRecordExtras.hash(ofDataJSON: Data("舊版寫的".utf8))
        XCTAssertTrue(FamilyRecordExtras.wasLastWrittenByLegacyApp(record: record, extras: stale),
                      "雜湊對不上＝上一次寫 dataJSON 的是舊版")

        var noHash = FamilyRecordExtras()
        noHash.epoch = "E"
        XCTAssertFalse(FamilyRecordExtras.wasLastWrittenByLegacyApp(record: record, extras: noHash),
                       "有 epoch 沒有 hash 是「擴充欄位不完整」，不可以誤報成舊版覆寫")
    }

    // MARK: - 8. epoch（§4.6、§7.3）

    func testDecideEpoch() {
        let fixed: @Sendable () -> String = { "NEW" }
        // 第一次啟用：記錄上還沒有 dataJSON。
        XCTAssertEqual(
            FamilyRecordExtras.decideEpoch(current: nil, recordHasDataJSON: false, extSyncState: nil,
                                           configGeneration: 1, newEpoch: fixed),
            .create("NEW", reason: .firstActivation)
        )
        // 有 dataJSON 卻沒有 extEpoch＝舊版新建了記錄，擴充欄位掉了（§4.6 第 1 條）。
        XCTAssertEqual(
            FamilyRecordExtras.decideEpoch(current: nil, recordHasDataJSON: true, extSyncState: nil,
                                           configGeneration: 1, newEpoch: fixed),
            .create("NEW", reason: .extrasLostToLegacyRebuild)
        )
        XCTAssertTrue(FamilyRecordExtras.extrasLostToLegacyRebuild(current: nil, recordHasDataJSON: true))
        XCTAssertTrue(FamilyRecordExtras.extrasLostToLegacyRebuild(current: "", recordHasDataJSON: true))
        XCTAssertFalse(FamilyRecordExtras.extrasLostToLegacyRebuild(current: "E", recordHasDataJSON: true))

        let state = ExtSyncState(on: true, generation: 2, decidedAt: Date())
        // generation 沒變 → 不換（裝置離線多久、看到幾次切換都不影響）。
        XCTAssertEqual(
            FamilyRecordExtras.decideEpoch(current: "OLD", recordHasDataJSON: true, extSyncState: state,
                                           configGeneration: 2, newEpoch: fixed),
            .keep("OLD")
        )
        XCTAssertEqual(
            FamilyRecordExtras.decideEpoch(current: "OLD", recordHasDataJSON: true, extSyncState: state,
                                           configGeneration: nil, newEpoch: fixed),
            .keep("OLD")
        )
        // generation 變大 → 換世代。
        XCTAssertEqual(
            FamilyRecordExtras.decideEpoch(current: "OLD", recordHasDataJSON: true, extSyncState: state,
                                           configGeneration: 3, newEpoch: fixed),
            .rotate(from: "OLD", to: "NEW", reason: .generationChanged)
        )
        // 記錄上沒有 extSyncState（第一次），AppConfig.generation 是 1 → 也算變大。
        XCTAssertEqual(
            FamilyRecordExtras.decideEpoch(current: "OLD", recordHasDataJSON: true, extSyncState: nil,
                                           configGeneration: 1, newEpoch: fixed),
            .rotate(from: "OLD", to: "NEW", reason: .generationChanged)
        )
    }

    // MARK: - 9. 刪除紀錄與延遲標記（§5.3、§5.4）

    func testDeletionLogPruning() {
        let now = Date()
        let fresh = DeletionLogEntry(kind: "task", entityId: "a", deletedAt: now.addingTimeInterval(-3_600))
        let old = DeletionLogEntry(kind: "task", entityId: "b", deletedAt: now.addingTimeInterval(-31 * 86_400))
        XCTAssertEqual(DeletionLogEntry.pruned([fresh, old], now: now), [fresh], "超過 30 天的丟掉")

        let many = (0 ..< 250).map {
            DeletionLogEntry(kind: "task", entityId: "\($0)", deletedAt: now.addingTimeInterval(-Double($0)))
        }
        let pruned = DeletionLogEntry.pruned(many, now: now)
        XCTAssertEqual(pruned.count, DeletionLogEntry.limit)
        XCTAssertEqual(pruned.first?.entityId, "0", "上限到了先丟最舊的")
    }

    func testHeldTombstoneDueDate() {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let held = HeldTombstone(childId: childA, tombstoneAt: at,
                                 heldUntil: HeldTombstone.heldUntil(tombstoneAt: at, hours: 24))
        XCTAssertFalse(held.isDue(at: at.addingTimeInterval(86_399)))
        XCTAssertTrue(held.isDue(at: at.addingTimeInterval(86_400)))
        // heldChildDeletionHours = 0 → 立即發布（Austin 可以把延遲關掉）。
        XCTAssertEqual(HeldTombstone.heldUntil(tombstoneAt: at, hours: 0), at)
        XCTAssertEqual(HeldTombstone.heldUntil(tombstoneAt: at, hours: -5), at, "負數當成 0")
    }

    // MARK: - 10. extStarsWritten 的線上格式（§2.3）

    func testStarsWrittenUsesThePositionalArrayFormat() throws {
        var extras = FamilyRecordExtras()
        extras.starsWritten = [childA: StarsWrittenEntry(currentStars: 42, totalStarsEarned: 99,
                                                         starsUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000))]
        let data = try XCTUnwrap(extras.encodedFields()[FamilyRecordExtras.Key.starsWritten]?.dataValue)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [Any]])
        let entry = try XCTUnwrap(raw[childA.uuidString])
        XCTAssertEqual(entry.count, 3, "規格 §2.3：[currentStars, totalStarsEarned, starsUpdatedAt]")
        XCTAssertEqual(entry[0] as? Int, 42)
        XCTAssertEqual(entry[1] as? Int, 99)
        XCTAssertEqual(entry[2] as? String, "2023-11-14T22:13:20Z")
    }

    // MARK: - 11. 修剪整包

    func testPruneAppliesEveryRetentionRule() {
        let now = Date()
        let today = ExtDay.day(for: now)
        var extras = FamilyRecordExtras()
        extras.applied.insert(childA, firstSeenDay: today > 200 ? today - 200 : 0)
        extras.applied.insert(childB, firstSeenDay: today)
        extras.decided.record(childA, .applied, day: today > 200 ? today - 200 : 0)
        extras.deletionLog = [DeletionLogEntry(kind: "task", entityId: "old", deletedAt: now.addingTimeInterval(-40 * 86_400))]
        extras.dailyBonus.set(.init(amount: 1, opId: UUID()), childId: childA,
                              dayKey: DailyBonusRegister.dayKey(for: now.addingTimeInterval(-30 * 86_400)))

        extras.prune(now: now)

        XCTAssertFalse(extras.applied.contains(childA))
        XCTAssertTrue(extras.applied.contains(childB))
        XCTAssertNil(extras.decided.decision(for: childA))
        XCTAssertEqual(extras.deletionLog, [])
        XCTAssertTrue(extras.dailyBonus.byChild.isEmpty)
    }

    func testExtDayCountsFrom2026() {
        XCTAssertEqual(ExtDay.day(for: ExtDay.epochStart), 0)
        XCTAssertEqual(ExtDay.day(for: ExtDay.epochStart.addingTimeInterval(86_400)), 1)
        XCTAssertEqual(ExtDay.day(for: ExtDay.epochStart.addingTimeInterval(-86_400)), 0, "2026 以前一律夾到 0")
        XCTAssertEqual(ExtDay.date(forDay: 10), ExtDay.epochStart.addingTimeInterval(10 * 86_400))
    }
}
