import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 6a 個 PR：建立者路線的**步驟 5、6、7**
/// （規格 §3.2 步驟 5–7、§4.3、§4.4 I1–I3、§4.6、§4.7、§4.8、§8、§9 的 F1／F2／F3／F5／F15／F17／F18；
/// SYNC_PR6A_DESIGN.md §2、§5、§8）。
///
/// 這一層要守住的四條鐵則，以及它們在這個檔案裡的對應測試：
///
/// | 鐵則 | 測試 |
/// |---|---|
/// | 星星基準一律伺服器值，衝突重試要用**較新的記錄**重建 B | `testConflictRetryRebuildsTheBaselineFromTheFresherRecord` |
/// | 套用結果與記帳（A）在**同一次**條件寫入 | `testStarsAndAppliedSetAreWrittenInOneSave` |
/// | 先寫成功再改本機 | `testFailedSaveLeavesTheLocalStoreUntouched`、`testCommitWritesStarsThenClearsOutboxThenSavesMirror` |
/// | 每一次嘗試都重新合併、重入時停手 | `testConflictRetryRebuildsTheContentFromTheFresherRecord`、`testFamilyGoneDuringTheRetryNeverSavesAgain` |
/// | 比這台新的記錄整輪不發布（版本探測在解碼之前，照 1.16） | `testRecordFromANewerAppStopsTheRoundBeforeBuildAndSave`、`testConflictRetryOntoANewerAppRecordStopsToo` |
/// | §4.8 的比對對象是「B ＋ 自己的事件」，不是含成員 δ 的 V | `testMemberStarsReachTheCreatorsStoreWhenTheParentAlsoAwardedThisRound`、`testLocalExtraNotExplainedByOwnEventsIsStillFlaggedEvenWithMemberEvents` |
/// | 換世代與寫新 generation 綁死 | `testRotationAlwaysLandsTheNewGenerationInTheSameWrite` |
/// | parked 小孩的基準暫存：這台 park 的帶 B 值、別台 park 的（這台不認得）續帶、這台認得卻沒了的丟（設計 §5.5）；1.17.2 6b：認得卻沒了、但 vault 在別台（刪除經私有庫鏡射過來）的續帶 | `testParkedChildKeepsHisBaselineInExtStarsWrittenAndItSeedsTheNextRoundsB`、`testStashOfAChildThisDeviceNeverKnewIsCarriedForwardAndTheMirrorRemembersThat`、`testStashOfAChildThisDeviceRecognizedLastRoundIsDroppedOnceHeIsGone`、`testRecognizedChildGoneIsCarriedForwardOnlyWhenHisVaultIsOnAnotherDevice`、`testStateOnlyPublishCarriesTheStashOfAChildWhoseVaultIsOnAnotherDevice`、`testForeignVaultChildIdsReadTheDeviceOutOfTheVaultRef` |
/// | §4.7 逐一比對只看 dataJSON 有的小孩，暫存項目不算「舊版改過」 | `testLegacyWriteBackDoesNotReportAParkedStashAsAnOverwrite` |
@MainActor
final class CreatorPublishTests: XCTestCase {

    // MARK: - 固定值

    private let code = "TESTCODE01"
    private var familyName: String { "family-\(code)" }
    private let me = "_creator_A"
    private let member = "_m1"
    private let epoch = "ep-1"
    /// 整秒起算：線上格式是 ISO8601，只到秒。
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let childA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let childB = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!

    private var directory: URL!
    private var store: CreatorSyncStore!
    private var outbox: StarEventOutbox!
    private var defaults: UserDefaults!
    private let defaultsSuite = "CreatorPublishTests"

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CreatorPublishTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = CreatorSyncStore(directory: directory)
        outbox = StarEventOutbox(directory: directory)
        defaults = UserDefaults(suiteName: defaultsSuite)
        defaults.removePersistentDomain(forName: defaultsSuite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: defaultsSuite)
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - 步驟 5：事件套用（§4.3）

    /// **整個 PR 風險最高的一條**：基準是伺服器值，不是合併後的本機值。
    ///
    /// 本機的星星早就含了 outbox 這一筆（`PointsService` 加完星就寫 store），拿本機值當基準
    /// 再加一次 ＝ 每一輪都把自己的事件重加一次（F1）。
    func testBaselineIsTheServerValueNotTheMergedLocalSnapshot() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let event = award("asg:a:award", child: childA, delta: 5)

        // 本機匯出已經是 10（事件已經反映在本機 store 上）。
        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 10], outbox: [event]))

        XCTAssertEqual(outcome.values[childA]?.currentStars, 10, "V ＝ B(5) ＋ δ(5)，不是本機的 10 再加 5")
        let saved = try await savedSnapshot(gateway)
        XCTAssertEqual(saved.children.first?.currentStars, 10)
        XCTAssertEqual(outcome.extras.applied.count, 1, "這一筆要進 A，下一輪才不會再套一次")
        XCTAssertTrue(outcome.extras.applied.contains(event.id))
    }

    /// 已經在 A 裡的事件不會被再套用一次（§4.4 I3 重放）。
    func testEventAlreadyInTheAppliedSetIsNotAppliedAgain() async throws {
        let event = award("asg:a:award", child: childA, delta: 5)
        var applied = AppliedStarEventSet()
        applied.insert(event.id, firstSeenDay: ExtDay.day(for: t0))
        let gateway = await seeded(serverStars: [childA: 10], applied: applied)
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 10], outbox: [event]))

        XCTAssertEqual(outcome.values[childA]?.currentStars, 10, "重放不加星")
        XCTAssertEqual(outcome.plan.result.skippedAlreadyApplied.count, 1)
        XCTAssertTrue(outcome.plan.result.appliedOrder.isEmpty)
    }

    /// **V 沒有的小孩保留匯出值，不要寫 0**（F2）。
    /// 建立者剛建的小孩還沒進過 canonical，所以 B 裡沒有他；照「缺就是 0」寫的話，
    /// 他上傳的第一輪星星就被洗成 0。
    func testChildMissingFromTheBaselineKeepsItsExportedStars() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        // childB 只在本機（剛建的），伺服器上還沒有。
        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 5, childB: 30]))

        XCTAssertNil(outcome.values[childB], "B 沒有他，V 也不該憑空生一個 0")
        let saved = try await savedSnapshot(gateway)
        let uploaded = saved.children.first { $0.id == childB }
        XCTAssertEqual(uploaded?.currentStars, 30, "匯出值原樣上傳")
        XCTAssertEqual(uploaded?.totalStarsEarned, 30)
    }

    /// 另一半：B 沒有這個小孩、但這一輪**有他的事件**（建立者剛建的小孩、家長已經核准過任務）
    /// → V 從 0 起算＝Σδ，寫進上傳快照與本機（本機也只反映那些事件，§4.8 解釋得了）。
    /// 這是規格 S8 的設計：復原／匯入／調整一律轉成事件，星星只由事件決定，
    /// 所以不會有「匯出值 30 ＋ δ」這種算法。
    func testChildMissingFromTheBaselineWithEventsStartsFromZero() async throws {
        let world = try makeWorld()
        let child = try XCTUnwrap(world.profiles.first)
        child.currentStars = 4                   // 本機只反映那一筆事件
        child.totalStarsEarned = 4
        child.starsUpdatedAt = at(-100)
        try world.context.save()

        let gateway = await seeded(serverStars: [childB: 7])      // canonical 還沒有這個小孩
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [child.id: 4, childB: 7],
                                                         outbox: [award("asg:new:award", child: child.id, delta: 4)]))

        XCTAssertNil(outcome.baselineValues[child.id], "B 沒有他")
        XCTAssertEqual(outcome.values[child.id]?.currentStars, 4, "0 ＋ 4，不是匯出值再加 4")
        XCTAssertEqual(outcome.values[child.id]?.totalStarsEarned, 4)
        XCTAssertEqual(outcome.values[child.id]?.starsUpdatedAt, t0, "V ≠ B（沒有）⇒ 時鐘前推到 now")
        let saved = try await savedSnapshot(gateway)
        XCTAssertEqual(saved.children.first { $0.id == child.id }?.currentStars, 4)
        XCTAssertEqual(outcome.extras.applied.count, 1)

        let report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                                 store: store, outbox: outbox, defaults: defaults)
        XCTAssertTrue(report.unexplained.isEmpty, "本機的 4 就是那一筆事件，解釋得了")
        XCTAssertEqual(report.starsWritten, 1)
        XCTAssertEqual(child.currentStars, 4)
        XCTAssertEqual(child.starsUpdatedAt, t0, "本機和寫出去的那一份用同一個星星時鐘")
    }

    /// `overwritingStars` 的直接單元測試（純函式，和上面那條的兩個方向）。
    func testOverwritingStarsReplacesKnownChildrenAndKeepsTheRest() throws {
        let snapshot = snapshot(stars: [childA: 5, childB: 30], clock: t0)
        let overwritten = CreatorPublishPlanner.overwritingStars(
            snapshot, with: [childA: StarsValue(currentStars: 12, totalStarsEarned: 40, starsUpdatedAt: at(60))])

        let a = overwritten.children.first { $0.id == childA }
        let b = overwritten.children.first { $0.id == childB }
        XCTAssertEqual(a?.currentStars, 12)
        XCTAssertEqual(a?.totalStarsEarned, 40)
        XCTAssertEqual(a?.starsUpdatedAt, at(60), "V 自己的時鐘也要寫進去")
        XCTAssertEqual(b?.currentStars, 30, "字典裡沒有的小孩原封不動")
        XCTAssertEqual(b?.starsUpdatedAt, t0)
    }

    /// 1.17.1 第二輪（E）：context 帶了伺服器時間的估計（建立者時鐘快的時候）→ V 的時鐘用它，不用建立者本機的 now（F4）。
    func testStarClockUsesTheServerNowEstimateWhenTheCreatorClockIsFast() async throws {
        let gateway = await seeded(serverStars: [childA: 5], clock: at(-600))
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        var fast = context()
        fast.serverNow = at(-300)
        let outcome = try await CreatorPublisher(gateway: gateway).publish(serverRecord: record, context: fast) { _ in
            self.content(localStars: [self.childA: 5], outbox: [self.award("asg:a:award", child: self.childA, delta: 3)])
        }
        XCTAssertEqual(outcome.values[childA]?.starsUpdatedAt, at(-300), "伺服器時間的估計，不是建立者本機的 now")
    }

    /// V ≠ B 的小孩把星星時鐘前推成 `max(now, B 的時鐘＋1 秒)`，沒變的不動（§4.3）。
    /// 1.13／1.16 用最後寫入者勝讀到新值時才會採用它。
    func testStarClockIsAdvancedOnlyForChildrenWhoseValueChanged() async throws {
        let gateway = await seeded(serverStars: [childA: 5, childB: 7], clock: at(-600))
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 5, childB: 7],
                                                         outbox: [award("asg:a:award", child: childA, delta: 3)]))

        XCTAssertEqual(outcome.values[childA]?.starsUpdatedAt, t0, "now 比 B 的時鐘＋1 秒新")
        XCTAssertEqual(outcome.values[childB]?.starsUpdatedAt, at(-600), "沒變的小孩照 B 的時鐘")
    }

    /// 夾到 0 要留紀錄（§4.3：`extDeletionLogJSON`，kind＝`starsClamped`；卡片在 PR7）。
    func testClampedStarsAreRecordedInTheDeletionLog() async throws {
        let gateway = await seeded(serverStars: [childA: 2])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 2],
                                                         outbox: [award("rdm:a:spend", child: childA, delta: -5)]))

        XCTAssertEqual(outcome.values[childA]?.currentStars, 0, "夾到 0，不寫負數")
        XCTAssertEqual(outcome.plan.result.clamped.count, 1)
        let logged = outcome.extras.deletionLog.filter { $0.kind == DeletionLogEntry.starsClampedKind }
        XCTAssertEqual(logged.count, 1)
        XCTAssertEqual(logged.first?.entityId, childA.uuidString)
        // 6b（設計 §4.3）：鍵一律整秒（經 ISO8601 一來一回不變）、`publishedAt` 有值。
        let entry = try XCTUnwrap(logged.first)
        XCTAssertEqual(entry.deletedAt, DeletionKey.wholeSecond(entry.deletedAt), "deletedAt 取整秒")
        XCTAssertNotNil(entry.publishedAt)
        let roundTripped = try JSONDecoder.snapshotDecoder.decode(
            [DeletionLogEntry].self, from: try JSONEncoder.snapshotEncoder.encode([entry]))
        XCTAssertEqual(roundTripped.first?.key, entry.key, "鍵經記錄一來一回不變")
    }

    /// 6b（設計 §4.3、P8）：記錄上既有的與 journal 同鍵 → 只有一筆、記錄為底；journal 的 `decision` 非 nil
    /// 才覆蓋；新的一筆 `publishedAt` 缺就填 now；同一輪 journal 裡重複的鍵也只留一筆。
    /// 情境：commit 在「寫入成功、journal.clear 之前」被殺掉，下一輪同一筆再進來。
    func testDeletionLogIsDeduplicatedByKeyAndTheRecordWins() async throws {
        let id = UUID().uuidString
        let existing = DeletionLogEntry(kind: "template", entityId: id, deletedAt: at(-60), title: "刷牙",
                                        byMemberId: member, publishedAt: at(-50))
        // 同一筆、帶毫秒（鍵取整秒後相同）、標題不同：記錄為底，標題不被蓋掉。
        let duplicate = DeletionLogEntry(kind: "template", entityId: id.lowercased(),
                                         deletedAt: at(-60).addingTimeInterval(0.4), title: "別的標題")
        let decisionUpdate = DeletionLogEntry(kind: "template", entityId: id, deletedAt: at(-60),
                                              decision: DeletionDecision.kept.rawValue)
        let fresh = DeletionLogEntry(kind: "reward", entityId: UUID().uuidString, deletedAt: at(-30.7))

        let merged = CreatorPublishPlanner.mergedDeletionLog(existing: [existing],
                                                             journal: [duplicate, decisionUpdate, fresh, fresh],
                                                             now: t0)

        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].title, "刷牙", "記錄既有的為底")
        XCTAssertEqual(merged[0].publishedAt, at(-50))
        XCTAssertEqual(merged[0].byMemberId, member)
        XCTAssertEqual(merged[0].decision, "kept", "journal 的決定覆蓋")
        XCTAssertEqual(merged[1].kind, "reward")
        XCTAssertEqual(merged[1].deletedAt, DeletionKey.wholeSecond(at(-30.7)), "新的一筆也取整秒")
        XCTAssertEqual(merged[1].publishedAt, t0, "publishedAt 缺就填 now")
        // 走整條 plan：記錄上已有一筆、journal 又帶同一筆 → 寫出去仍是一筆，而且它算「已發布」（step 7 會清）。
        var seedExtras = FamilyRecordExtras()
        seedExtras.deletionLog = [existing]
        let gateway = await seeded(serverStars: [childA: 5], extras: seedExtras)
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        var round = content(localStars: [childA: 5])
        round.journal = [duplicate]
        let outcome = try await publish(gateway, record: record, content: round)
        XCTAssertEqual(outcome.extras.deletionLog.filter { $0.entityId == id }.count, 1)
        XCTAssertEqual(outcome.plan.publishedJournalEntries.count, 1, "同鍵已在記錄上 → 這一筆算已發布、step 7 清掉")
    }

    /// 實測前必修 B：`vaultDeviceName` 和 `vaultRef` 綁在一起。journal 把參照換成另一台的 vault（P8 兩台建立者
    /// 裝置都偵測到、或另一台按［刪除］新建了 vault）→ 名字跟著換成那一台的（那台沒取名＝nil），不會留下
    /// 「完整資料存在『上一台』」；參照沒變、或只帶決定的更新 → 名字不動（舊 build 寫過的名字照常顯示）。
    func testVaultDeviceNameFollowsTheVaultRef() {
        let id = UUID().uuidString
        let refA = DeletionVault.ref(device: "DEVICE-A", fileName: "a.json")
        let refB = DeletionVault.ref(device: "DEVICE-B", fileName: "b.json")
        let published = DeletionLogEntry(kind: "template", entityId: id, deletedAt: at(-60), title: "刷牙",
                                         byMemberId: member, publishedAt: at(-50), vaultRef: refA,
                                         vaultDeviceName: "Austin 的 iPhone")
        func merged(_ journal: DeletionLogEntry, onto existing: DeletionLogEntry) -> DeletionLogEntry? {
            let entries = CreatorPublishPlanner.mergedDeletionLog(existing: [existing], journal: [journal], now: t0)
            XCTAssertEqual(entries.count, 1, "同鍵只有一筆")
            return entries.first
        }

        let named = DeletionLogEntry(kind: "template", entityId: id, deletedAt: at(-60), vaultRef: refB,
                                     vaultDeviceName: "爸爸的 iPad")
        XCTAssertEqual(merged(named, onto: published)?.vaultRef, refB, "journal 的參照照舊覆蓋")
        XCTAssertEqual(merged(named, onto: published)?.vaultDeviceName, "爸爸的 iPad", "名字跟著參照換成那一台的")

        let unnamed = DeletionLogEntry(kind: "template", entityId: id, deletedAt: at(-60), vaultRef: refB)
        XCTAssertEqual(merged(unnamed, onto: published)?.vaultRef, refB)
        XCTAssertNil(merged(unnamed, onto: published)?.vaultDeviceName,
                     "那一台沒取名 → nil（讀的那台顯示「另一台家長裝置」），不是上一台的名字")

        let sameRef = DeletionLogEntry(kind: "template", entityId: id, deletedAt: at(-60), vaultRef: refA)
        XCTAssertEqual(merged(sameRef, onto: published)?.vaultDeviceName, "Austin 的 iPhone", "參照沒變：名字不動")

        var legacy = published
        legacy.vaultDeviceName = "iPhone"   // 舊 build 寫過的 `UIDevice.name`
        let decisionOnly = DeletionLogEntry(kind: "template", entityId: id, deletedAt: at(-60),
                                            decision: DeletionDecision.kept.rawValue)
        let kept = merged(decisionOnly, onto: legacy)
        XCTAssertEqual(kept?.decision, "kept")
        XCTAssertEqual(kept?.vaultRef, refA)
        XCTAssertEqual(kept?.vaultDeviceName, "iPhone", "只帶決定：舊資料已寫的名字照常顯示")
    }

    /// 全勤獎勵走暫存器（§4.2）：`amount` 是「這次操作之後當天的金額」，不是差額；
    /// 套用時算的是「目標值 − 暫存器目前值」，而且暫存器要跟著寫出去，
    /// 否則同一天後續的操作會拿 0 當基準再加一次（F1）。
    func testDailyBonusGoesThroughTheRegisterAndIsWrittenOut() async throws {
        let day = StarEventLedger.dayKey(t0)
        var register = DailyBonusRegister()
        register.set(DailyBonusRegister.Slot(amount: 2, opId: UUID(), at: at(-300)), childId: childA, dayKey: day)
        let gateway = await seeded(serverStars: [childA: 5], register: register)
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let bonus = StarEvent.bonusSet(child: childA, dayKey: day, amount: 5,
                                       ep: epoch, by: StarEvent.creatorAuthor, at: t0, now: t0)

        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 8], outbox: [bonus]))

        XCTAssertEqual(outcome.values[childA]?.currentStars, 8, "差額是 5 − 2 ＝ 3，不是整筆 5")
        XCTAssertEqual(outcome.extras.dailyBonus.amount(childId: childA, dayKey: day), 5,
                       "暫存器要跟著寫出去")
        XCTAssertTrue(outcome.extras.applied.contains(bonus.id))
    }

    // MARK: - 步驟 6：一次條件寫入（§4.4 I2）

    /// **套用結果與記帳在同一次寫入**：分兩次寫，中間斷線就是「已套用沒記帳」，
    /// 下一輪再套一次（F1）。整輪只能有一次 `saveFamilyRecord`。
    func testStarsAndAppliedSetAreWrittenInOneSave() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.reset()

        _ = try await publish(gateway, record: record,
                              content: content(localStars: [childA: 5],
                                               outbox: [award("asg:a:award", child: childA, delta: 5)]))

        let saves = await gateway.savedFields
        XCTAssertEqual(saves.count, 1, "整輪只有一次條件寫入")
        let fields = try XCTUnwrap(saves.first?.fields)
        XCTAssertNotNil(fields["dataJSON"]?.dataValue)
        XCTAssertNotNil(fields[FamilyRecordExtras.Key.appliedStarEvents]?.dataValue)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["saveFamilyRecord"], "步驟 6 不多打任何網路呼叫")
    }

    /// 寫出去的 key ＝ 1.16 的四個 ＋ 這一版認得的 ext。**不認得的 ext key 一個都不動**
    /// （`encodedFields()` 只產生 `Key.all`，條件寫入又沿用伺服器原件）。
    func testWrittenKeysAreTheLegacyFourPlusKnownExtOnly() async throws {
        let gateway = await seeded(serverStars: [childA: 5],
                                   extraFields: ["extFutureThing": .string("1.18 的欄位")])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.reset()

        _ = try await publish(gateway, record: record, content: content(localStars: [childA: 5]))

        let saves = await gateway.savedFields
        let fields = try XCTUnwrap(saves.first?.fields)
        let unknown = Set(fields.keys).subtracting(FamilyRecordExtras.Key.all).subtracting(FamilyRecordDTO.knownKeys)
        XCTAssertTrue(unknown.isEmpty, "多寫了不該寫的 key：\(unknown)")
        XCTAssertEqual(fields["familyCode"]?.stringValue, code)
        XCTAssertEqual(fields["deviceName"]?.stringValue, "_this_device")
        let onServer = await gateway.fields(of: familyName)
        XCTAssertEqual(onServer["extFutureThing"]?.stringValue, "1.18 的欄位", "這一版不認得的欄位留在伺服器上")
    }

    /// **F1 風險第 1 名：衝突重試沿用舊的 `ServerBaseline`。**
    ///
    /// 別台在我們讀到寫出去之間，已經把同一批事件套進去、A 也更新了。重試時若只重算 fields、
    /// 沒重建 B，就會是「舊的 B ＋ 同一批 δ」＝星星加兩次。
    func testConflictRetryRebuildsTheBaselineFromTheFresherRecord() async throws {
        let event = award("asg:a:award", child: childA, delta: 5)
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        // 別台先寫成功：伺服器現在是 B＝10，而且 A 已經含這筆 id。
        var appliedElsewhere = AppliedStarEventSet()
        appliedElsewhere.insert(event.id, firstSeenDay: ExtDay.day(for: t0))
        let fresherData = try JSONEncoder.snapshotEncoder.encode(snapshot(stars: [childA: 10], clock: at(1)))
        await gateway.setConflicts(1, serverFields: [
            "dataJSON": .data(fresherData),
            FamilyRecordExtras.Key.appliedStarEvents: .data(appliedElsewhere.packed()),
            FamilyRecordExtras.Key.epoch: .string(epoch),
            FamilyRecordExtras.Key.dataHash: .string(FamilyRecordExtras.hash(ofDataJSON: fresherData))
        ])

        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 10], outbox: [event]))

        XCTAssertEqual(outcome.attempts, 2)
        XCTAssertEqual(outcome.values[childA]?.currentStars, 10, "B＋10 是重複加星（F1）；正確答案是 10")
        let saved = try await savedSnapshot(gateway)
        XCTAssertEqual(saved.children.first?.currentStars, 10)
        XCTAssertEqual(outcome.extras.applied.count, 1, "A 不會有重複的 id")
        XCTAssertEqual(outcome.plan.result.skippedAlreadyApplied.count, 1, "重試時這一筆已經在 A 裡")
    }

    /// 衝突重試要用**較新的 canonical** 重新合併、重新匯出：沿用第一次的匯出，
    /// 等於把別台剛寫進去的內容蓋掉（1.16 的重試也是重新 merge 再 save）。
    func testConflictRetryRebuildsTheContentFromTheFresherRecord() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let fresherData = try JSONEncoder.snapshotEncoder.encode(snapshot(stars: [childA: 5],
                                                                          clock: t0, familyName: "別台改的名字"))
        await gateway.setConflicts(1, serverFields: [
            "dataJSON": .data(fresherData),
            FamilyRecordExtras.Key.epoch: .string(epoch),
            FamilyRecordExtras.Key.dataHash: .string(FamilyRecordExtras.hash(ofDataJSON: fresherData))
        ])

        var seenCanonicalNames: [String] = []
        let publisher = CreatorPublisher(gateway: gateway)
        _ = try await publisher.publish(serverRecord: record, context: context()) { state in
            seenCanonicalNames.append(state.decoded.snapshot.familyName)
            // 呼叫端這一輪真的會做的事：拿這一次的 canonical 去合併、再匯出。
            return self.content(localStars: [self.childA: 5], familyName: state.decoded.snapshot.familyName)
        }

        XCTAssertEqual(seenCanonicalNames, ["測試家庭", "別台改的名字"], "每一次嘗試都要重跑步驟 2c–4")
        let saved = try await savedSnapshot(gateway)
        XCTAssertEqual(saved.familyName, "別台改的名字")
    }

    /// 連續衝突超過 2 次就把錯誤丟出去（和 1.16 的 `maxConflictRetries` 同一個值），
    /// **而且一個字都沒改本機**（拿不到 outcome ＝ 步驟 7 做不了）。
    func testConflictGivesUpAfterTwoRetries() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.setConflicts(5)
        await gateway.reset()

        do {
            _ = try await publish(gateway, record: record, content: content(localStars: [childA: 5]))
            XCTFail("應該丟 serverRecordChanged")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.code, .serverRecordChanged)
        }
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 3, "第一次 ＋ 兩次重試")
    }

    /// `PendingPublishJournal`（F3）：衝突重試**不清、不重算**，寫成功之後才清，而且只清一次。
    func testJournalSurvivesTheConflictAndIsClearedOnceAfterSuccess() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.setConflicts(2)
        let entries = [DeletionLogEntry(kind: "template", entityId: UUID().uuidString, deletedAt: at(-60)),
                       DeletionLogEntry(kind: "reward", entityId: UUID().uuidString, deletedAt: at(-30))]
        let journal = RecordingJournal(entries)

        var round = content(localStars: [childA: 5])
        round.journal = journal.entries(code: code)
        let outcome = try await publish(gateway, record: record, content: round)

        XCTAssertEqual(outcome.attempts, 3)
        XCTAssertEqual(outcome.extras.deletionLog.count, 2, "重試不會讓 journal 被寫兩份")
        XCTAssertEqual(journal.clearCount, 0, "寫成功之前一次都不清")

        let world = try makeWorld()
        CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                    store: store, outbox: outbox, journal: journal, defaults: defaults)
        XCTAssertEqual(journal.clearCount, 1)
        XCTAssertEqual(journal.cleared.count, 2)
    }

    /// 名單：**只有真的合併過內容的 active 成員**才前進 `absorbedTag`；
    /// 只是「看到記錄」的只更新 `lastSeenAt`（否則那一位的內容會被下一輪永久跳過，F2）。
    func testOnlyAbsorbedMembersAdvanceTheirAbsorbedTag() async throws {
        let roster = FamilyRosterPayload(members: [
            rosterMember(member, status: MemberRosterStatus.active),
            rosterMember("_m2", status: MemberRosterStatus.active)
        ])
        let gateway = await seeded(serverStars: [childA: 5], roster: roster)
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        var round = content(localStars: [childA: 5])
        round.roster.absorbed = [MemberMergeGate.AbsorbedMember(memberId: member, recordChangeTag: "tag-9")]
        round.roster.sighted = [MemberMergeGate.SightedMember(memberId: "_m2",
                                                              recordName: "family-\(code)-m-_m2", label: "媽媽")]
        let outcome = try await publish(gateway, record: record, content: round)

        let absorbed = try XCTUnwrap(outcome.plan.roster.member(memberId: member))
        XCTAssertEqual(absorbed.absorbedTag, "tag-9")
        XCTAssertEqual(absorbed.lastMergedAt, t0)
        let sighted = try XCTUnwrap(outcome.plan.roster.member(memberId: "_m2"))
        XCTAssertNil(sighted.absorbedTag, "沒合併內容的不能前進 tag")
        XCTAssertEqual(sighted.lastSeenAt, t0)
        XCTAssertEqual(sighted.label, "媽媽")
    }

    /// PR7 驗收必修 3（§2.4）：成員改了暱稱、而且這一輪又被合併（absorbed）時，名單上的暱稱也要更新——
    /// 一直有新修改的成員每一輪都是 absorbed、永遠走不到 sighted，暱稱會永遠停在舊的（或「未命名的裝置」）。
    /// 記錄上沒有暱稱時不覆蓋名單上既有的（和 `sawRecord` 同一條規則）。
    func testAbsorbedMemberCarriesTheNicknameOntoTheRoster() async throws {
        var named = rosterMember(member, status: MemberRosterStatus.active)
        named.label = "舊名字"
        var keep = rosterMember("_m2", status: MemberRosterStatus.active)
        keep.label = "阿嬤的 iPad"
        let gateway = await seeded(serverStars: [childA: 5],
                                   roster: FamilyRosterPayload(members: [named, keep]))
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        var round = content(localStars: [childA: 5])
        round.roster.absorbed = [
            MemberMergeGate.AbsorbedMember(memberId: member, recordChangeTag: "tag-9", label: "媽媽的 iPhone"),
            MemberMergeGate.AbsorbedMember(memberId: "_m2", recordChangeTag: "tag-3", label: nil),
        ]
        let outcome = try await publish(gateway, record: record, content: round)

        XCTAssertEqual(outcome.plan.roster.member(memberId: member)?.label, "媽媽的 iPhone")
        XCTAssertEqual(outcome.plan.roster.member(memberId: member)?.absorbedTag, "tag-9")
        XCTAssertEqual(outcome.plan.roster.member(memberId: "_m2")?.label, "阿嬤的 iPad", "記錄上沒有暱稱不覆蓋")
    }

    // MARK: - 步驟 7：寫入成功之後

    /// **先寫成功再改本機。** 寫入失敗時本機星星、outbox、鏡像一個位元都不動——
    /// `CreatorPublishOutcome` 的 init 是 fileprivate，只有 `publish` 的成功分支做得出來，
    /// 所以「寫入失敗卻改了本機」在型別層面就寫不出來。
    func testFailedSaveLeavesTheLocalStoreUntouched() async throws {
        let world = try makeWorld()
        let child = try XCTUnwrap(world.profiles.first)
        child.currentStars = 7
        child.totalStarsEarned = 7
        try world.context.save()

        let gateway = await seeded(serverStars: [child.id: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.setErrorAlways("saveFamilyRecord",
                                     FamilyCloudError(code: .networkUnavailable, message: "offline"))
        let event = award("asg:a:award", child: child.id, delta: 2)
        try outbox.appendPending(event, code: code, epoch: epoch)
        try outbox.commit(ids: [event.id], code: code)

        do {
            _ = try await publish(gateway, record: record,
                                  content: content(localStars: [child.id: 7], outbox: [event]))
            XCTFail("寫入失敗時不該回 outcome")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.code, .networkUnavailable)
        }

        XCTAssertEqual(child.currentStars, 7, "本機星星不變")
        XCTAssertEqual(outbox.committedEvents(code: code).count, 1, "事件還在 outbox（I5）")
        XCTAssertNil(store.loadMirror(code: code), "鏡像沒被寫")
    }

    /// 步驟 7 的五件事，順序固定：本機星星 → outbox → 鏡像 → 日誌 → 決定集合。
    func testCommitWritesStarsThenClearsOutboxThenSavesMirror() async throws {
        let world = try makeWorld()
        let child = try XCTUnwrap(world.profiles.first)
        child.currentStars = 10
        child.totalStarsEarned = 10
        child.starsUpdatedAt = at(-5)
        try world.context.save()

        let gateway = await seeded(serverStars: [child.id: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let event = award("asg:a:award", child: child.id, delta: 5)
        try outbox.appendPending(event, code: code, epoch: epoch)
        try outbox.commit(ids: [event.id], code: code)

        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [child.id: 10], outbox: [event]))
        let report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                                 store: store, outbox: outbox, defaults: defaults)

        XCTAssertEqual(child.currentStars, 10)
        XCTAssertEqual(child.starsUpdatedAt, outcome.values[child.id]?.starsUpdatedAt,
                       "本機和寫出去的那一份用同一個星星時鐘")
        XCTAssertEqual(report.outboxRemoved, 1)
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "id 已經進 A，事件可以移除了（I5）")
        let mirror = try XCTUnwrap(store.loadMirror(code: code))
        XCTAssertEqual(mirror.epoch, epoch)
        XCTAssertTrue(mirror.applied.contains(event.id))
        XCTAssertTrue(report.mirrorSaved)
    }

    /// §4.8／F18：本機時鐘比 canonical 新、值又對不起來（同一個 Apple ID 上的 1.16 裝置
    /// 經鏡射改的）→ **這一輪不覆蓋**，只記下差異與發現時間（確認卡在 PR7）。
    func testUnexplainedLocalDifferenceIsNotOverwritten() async throws {
        let world = try makeWorld()
        let child = try XCTUnwrap(world.profiles.first)
        child.currentStars = 99
        child.totalStarsEarned = 99
        child.starsUpdatedAt = at(300)          // 比 canonical 新
        try world.context.save()

        let gateway = await seeded(serverStars: [child.id: 5], clock: at(-600))
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let outcome = try await publish(gateway, record: record, content: content(localStars: [child.id: 99]))
        let report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                                 store: store, outbox: outbox, defaults: defaults)

        XCTAssertEqual(report.unexplained, [child.id])
        XCTAssertEqual(child.currentStars, 99, "不覆蓋")
        XCTAssertEqual(report.starsWritten, 0)
        let diffs = UnexplainedStarStore.load(code: code, in: defaults)
        XCTAssertEqual(diffs[child.id]?.currentDelta, 94)
    }

    /// §4.6／F17：家長按［套用］的舊世代事件，**在同一次寫入裡**記進 `extDecidedStarEvents`，
    /// 寫成功之後才從本機的決定集合移除；而且決定集合綁 epoch，換世代就作廢。
    func testApprovedOldGenerationIsConsumedAndEpochScoped() async throws {
        let stale = award("asg:old:award", child: childA, delta: 4, ep: "ep-0")
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        // 還沒批准：只列出來等確認，一顆星都不加。
        let before = try await publish(gateway, record: record,
                                       content: content(localStars: [childA: 5], outbox: [stale]))
        XCTAssertEqual(before.plan.result.needsConfirmation.map(\.id), [stale.id])
        XCTAssertEqual(before.values[childA]?.currentStars, 5)

        // 家長按［套用］。
        XCTAssertTrue(store.recordDecision([stale.id], decision: .applied, code: code, epoch: epoch))
        let fresher = try await gateway.fetchFamilyRecord(name: familyName)
        var round = content(localStars: [childA: 5], outbox: [stale])
        round.approvals = store.loadApprovals(code: code, epoch: epoch)
        let outcome = try await publish(gateway, record: fresher, content: round)

        XCTAssertEqual(outcome.values[childA]?.currentStars, 9)
        XCTAssertEqual(outcome.extras.decided.decision(for: stale.id), .applied,
                       "和 A 同一次寫入，下一輪才不會再問一次")
        XCTAssertEqual(outcome.plan.consumedApprovals, [stale.id])

        let world = try makeWorld()
        CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                    store: store, outbox: outbox, defaults: defaults)
        XCTAssertTrue(store.loadApprovals(code: code, epoch: epoch).isEmpty, "處理完就從本機移除")
        XCTAssertTrue(store.loadApprovals(code: code, epoch: "ep-2").isEmpty, "換世代：同意作廢，不是永久白名單")
    }

    /// F15：`await` 期間家長又按了一筆決定 → 步驟 7 只移除這一輪處理掉的 id，
    /// **絕不整份覆蓋**，剛按的那一筆要還在。
    func testParentDecisionDuringThePublishIsNotClobbered() async throws {
        let stale = award("asg:old:award", child: childA, delta: 4, ep: "ep-0")
        let laterDecision = UUID()
        XCTAssertTrue(store.recordDecision([stale.id], decision: .applied, code: code, epoch: epoch))

        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        var round = content(localStars: [childA: 5], outbox: [stale])
        round.approvals = store.loadApprovals(code: code, epoch: epoch)
        await gateway.setDelay(.milliseconds(120))

        let publisher = CreatorPublisher(gateway: gateway)
        let task = Task { @MainActor in
            try await publisher.publish(serverRecord: record, context: self.context()) { _ in round }
        }
        try await Task.sleep(for: .milliseconds(40))
        // 同步進行中，家長在確認卡上按了［略過］。
        XCTAssertTrue(store.recordDecision([laterDecision], decision: .skipped, code: code, epoch: epoch))
        let outcome = try await task.value

        let world = try makeWorld()
        CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                    store: store, outbox: outbox, defaults: defaults)
        let left = store.loadApprovals(code: code, epoch: epoch)
        XCTAssertEqual(left.skipped, [laterDecision], "同步中按的那一筆不能被蓋掉")
        XCTAssertTrue(left.applied.isEmpty)
    }

    /// V 沒有這個小孩（只在這台的小孩、等家長決定刪除的小孩）→ 本機那一格一個位元都不碰。
    /// 拿 0 當基準覆蓋就是把他的星星清成 0（F2）。
    func testCommitNeverTouchesChildrenMissingFromV() async throws {
        let world = try makeWorld()
        let child = try XCTUnwrap(world.profiles.first)
        child.currentStars = 12
        child.totalStarsEarned = 12
        try world.context.save()

        // 伺服器上只有另一個小孩，本機這一位還沒進過 canonical。
        let gateway = await seeded(serverStars: [childB: 4])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let outcome = try await publish(gateway, record: record, content: content(localStars: [childB: 4]))
        let report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                                 store: store, outbox: outbox, defaults: defaults)

        XCTAssertEqual(child.currentStars, 12)
        XCTAssertEqual(report.starsWritten, 0)
        XCTAssertTrue(report.unexplained.isEmpty)
    }

    /// §4.8 的比對對象是「B ＋ **這台自己的**事件」，不含成員事件（驗收必修 1）。
    ///
    /// B＝5（時鐘 T0）→ 家長在建立者手機核准任務 +5（本機 10、時鐘比 T0 新）→ 成員記錄帶 +3
    /// → V＝13 寫上雲端。步驟 7 若拿 V 當 expected：本機 10 ≠ 13 而且時鐘較新 ⇒ 誤判「無法解釋」
    /// ⇒ 不覆蓋，成員那 3 顆星在建立者手機上永遠看不到、還累積一筆假的 UnexplainedStarDiff
    /// （F2／F18 反向）。正確答案：自己的 +5 解釋得了本機的 10，寫回 V＝13。
    func testMemberStarsReachTheCreatorsStoreWhenTheParentAlsoAwardedThisRound() async throws {
        let world = try makeWorld()
        let child = try XCTUnwrap(world.profiles.first)
        child.currentStars = 10
        child.totalStarsEarned = 10
        child.starsUpdatedAt = at(-100)          // 家長剛按過：比 canonical 的 at(-600) 新
        try world.context.save()

        let gateway = await seeded(serverStars: [child.id: 5], clock: at(-600))
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let own = award("asg:a:award", child: child.id, delta: 5)
        let outcome = try await publish(
            gateway, record: record,
            content: content(localStars: [child.id: 10], outbox: [own],
                             memberEvents: [memberAward("asg:b:award", child: child.id, delta: 3, seenAt: at(-200))]))
        XCTAssertEqual(outcome.values[child.id]?.currentStars, 13, "V ＝ B(5) ＋ 自己的 5 ＋ 成員的 3")
        XCTAssertEqual(outcome.plan.ownExpectedValues[child.id]?.currentStars, 10, "比對對象只含自己的事件")
        XCTAssertEqual(outcome.plan.ownExpectedValues[child.id]?.starsUpdatedAt, at(-600), "比對對象的時鐘照 canonical")

        let report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                                 store: store, outbox: outbox, defaults: defaults)

        XCTAssertTrue(report.unexplained.isEmpty, "家長自己加的 5 顆可以解釋本機的 10")
        XCTAssertEqual(report.starsWritten, 1)
        XCTAssertEqual(child.currentStars, 13, "成員的 3 顆星在建立者本機看得到")
        XCTAssertEqual(child.totalStarsEarned, 13)
        XCTAssertEqual(child.starsUpdatedAt, outcome.values[child.id]?.starsUpdatedAt)
        XCTAssertTrue(UnexplainedStarStore.load(code: code, in: defaults).isEmpty, "不記假的差異")
    }

    /// 反向：本機比「B ＋ 自己的事件」還多 2 顆（同一個 Apple ID 的 1.16 裝置經鏡射改的），
    /// 成員事件**不能**拿來解釋這個差額——照樣判成無法解釋、不覆蓋。這一條特別挑 V 剛好等於本機值
    /// 的情境：拿 V 當比對對象會把這個差異漏掉，F18 的保護就被上一條的修法放寬了。
    func testLocalExtraNotExplainedByOwnEventsIsStillFlaggedEvenWithMemberEvents() async throws {
        let world = try makeWorld()
        let child = try XCTUnwrap(world.profiles.first)
        child.currentStars = 12                  // B(5) ＋ 自己的 5 ＋ 來路不明的 2
        child.totalStarsEarned = 12
        child.starsUpdatedAt = at(-100)
        try world.context.save()

        let gateway = await seeded(serverStars: [child.id: 5], clock: at(-600))
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let own = award("asg:a:award", child: child.id, delta: 5)
        let outcome = try await publish(
            gateway, record: record,
            content: content(localStars: [child.id: 12], outbox: [own],
                             memberEvents: [memberAward("asg:b:award", child: child.id, delta: 2, seenAt: at(-200))]))
        XCTAssertEqual(outcome.values[child.id]?.currentStars, 12, "V 剛好也是 12——拿 V 比就會漏掉這個差異")

        let report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                                 store: store, outbox: outbox, defaults: defaults)

        XCTAssertEqual(report.unexplained, [child.id])
        XCTAssertEqual(report.starsWritten, 0)
        XCTAssertEqual(child.currentStars, 12, "不覆蓋")
        let diff = try XCTUnwrap(UnexplainedStarStore.load(code: code, in: defaults)[child.id])
        XCTAssertEqual(diff.canonicalPlusPending.currentStars, 10, "記的是「B ＋ 自己的事件」")
        XCTAssertEqual(diff.localValue.currentStars, 12)
    }

    /// 和成員路線一致：等家長決定刪除的小孩（PendingChildDeletions）與捨棄清單裡的小孩，
    /// 步驟 7 一格都不碰——他們不在比對範圍，也不該被 V 覆蓋。
    func testCommitSkipsChildrenPendingDeletionOrDiscarded() async throws {
        let world = try makeWorld()
        let child = try XCTUnwrap(world.profiles.first)
        child.currentStars = 3
        child.totalStarsEarned = 3
        // 時鐘和 canonical 一樣（1.17 照 canonical 時鐘重算寫回的值）：不擋的話一定會被 V 覆蓋。1.17.1 第二輪（E）以前這裡
        // 用「比 canonical 舊」，靠的是 §4.8 的時鐘規則；現在 §4.8 只看值與出處（時鐘相等才算交代得出來）。
        child.starsUpdatedAt = at(-600)
        try world.context.save()

        let gateway = await seeded(serverStars: [child.id: 5], clock: at(-600))
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let outcome = try await publish(gateway, record: record, content: content(localStars: [child.id: 5]))

        PendingChildDeletions.replace(with: [child.id], in: defaults)
        var report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                                 store: store, outbox: outbox, defaults: defaults)
        XCTAssertEqual(child.currentStars, 3, "等家長決定刪除的小孩不碰")
        XCTAssertEqual(report.starsWritten, 0)

        PendingChildDeletions.replace(with: [], in: defaults)
        let discarded = DiscardList(entries: [DiscardedEntry(id: child.id, kind: DiscardedEntry.Kind.profile,
                                                              discardedVersion: t0)])
        report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                             store: store, outbox: outbox, discarded: discarded, defaults: defaults)
        XCTAssertEqual(child.currentStars, 3, "捨棄清單裡的小孩不碰")
        XCTAssertEqual(report.starsWritten, 0)

        // 對照組：兩個都不在 → 照常覆蓋成 V。
        report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                             store: store, outbox: outbox, defaults: defaults)
        XCTAssertEqual(child.currentStars, 5)
        XCTAssertEqual(report.starsWritten, 1)
    }

    /// 家長按過［套用］、但 id 已經在 A（上一輪套用成功而本機決定集合沒清到，或別台先套用了）：
    /// 這一輪落在 skippedAlreadyApplied，照樣要 consume、也要記成 .applied——否則永遠不被清掉，
    /// PR7 的確認卡就一直在。
    func testApprovedIdAlreadyInTheAppliedSetIsStillConsumed() async throws {
        let stale = award("asg:old:award", child: childA, delta: 4, ep: "ep-0")
        var applied = AppliedStarEventSet()
        applied.insert(stale.id, firstSeenDay: ExtDay.day(for: t0))
        let gateway = await seeded(serverStars: [childA: 9], applied: applied)
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        XCTAssertTrue(store.recordDecision([stale.id], decision: .applied, code: code, epoch: epoch))

        var round = content(localStars: [childA: 9], outbox: [stale])
        round.approvals = store.loadApprovals(code: code, epoch: epoch)
        let outcome = try await publish(gateway, record: record, content: round)

        XCTAssertEqual(outcome.values[childA]?.currentStars, 9, "已在 A：不再套一次")
        XCTAssertEqual(outcome.plan.result.skippedAlreadyApplied.map(\.id), [stale.id])
        XCTAssertEqual(outcome.plan.consumedApprovals, [stale.id])
        XCTAssertEqual(outcome.extras.decided.decision(for: stale.id), .applied)

        let world = try makeWorld()
        CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                    store: store, outbox: outbox, defaults: defaults)
        XCTAssertTrue(store.loadApprovals(code: code, epoch: epoch).isEmpty, "卡片可以收掉了")
    }

    // MARK: - 實測前必修 C：退回跟著配對扣星，衍生的略過和 A 同一次寫入

    /// 扣星被家長略過之後才按「拒絕」：退回不套用，而且**在同一次條件寫入裡**以 skipped 記進
    /// extDecidedStarEvents——成員（或這台的 outbox）看到才會移除（§4.4 I5）；不記的話它每一輪都卡著。
    func testRefundOfASkippedSpendIsRecordedAsSkippedInTheSameWrite() async throws {
        let redemption = UUID()
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
        var seed = FamilyRecordExtras()
        seed.decided.record(spendId, .skipped, day: ExtDay.day(for: at(-3_600)))
        let gateway = await seeded(serverStars: [childA: 10], extras: seed)
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let refund = award(StarEventSource.rewardRefund(redemptionId: redemption), child: childA, delta: 4)
        try outbox.appendPending(refund, code: code, epoch: epoch)
        try outbox.commit(ids: [refund.id], code: code)

        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 14], outbox: [refund]))

        XCTAssertEqual(outcome.values[childA]?.currentStars, 10, "扣星沒扣過，退回也不能退")
        XCTAssertEqual(outcome.plan.result.skippedWithPairedDebit.map(\.id), [refund.id])
        XCTAssertEqual(outcome.extras.decided.decision(for: refund.id), .skipped)
        XCTAssertFalse(outcome.extras.applied.contains(refund.id))
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 1, "衍生的決定和 V、A 同一次寫入")
        let saved = FamilyRecordExtras.decode(from: try await gateway.fetchFamilyRecord(name: familyName)).extras
        XCTAssertEqual(saved.decided.decision(for: refund.id), .skipped, "真的寫上伺服器")
        XCTAssertEqual(saved.decided.decision(for: spendId), .skipped, "扣星原本的決定不動")

        let world = try makeWorld()
        CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                    store: store, outbox: outbox, defaults: defaults)
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "有了結局（略過）就從 outbox 移除")
    }

    /// 扣星還在舊世代卡上等確認：退回跟著等——不進 A、不記決定、留在 outbox，也不上卡片。
    func testRefundWaitingForItsSpendStaysOutOfTheRecordAndInTheOutbox() async throws {
        let redemption = UUID()
        let oldSpend = award(StarEventSource.rewardSpend(redemptionId: redemption), child: childA, delta: -4, ep: "ep-0")
        let refund = award(StarEventSource.rewardRefund(redemptionId: redemption), child: childA, delta: 4)
        let gateway = await seeded(serverStars: [childA: 10])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        for event in [oldSpend, refund] { try outbox.appendPending(event, code: code, epoch: epoch) }
        try outbox.commit(ids: [oldSpend.id, refund.id], code: code)

        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 10], outbox: [oldSpend, refund]))

        XCTAssertEqual(outcome.values[childA]?.currentStars, 10)
        XCTAssertEqual(outcome.plan.result.needsConfirmation.map(\.id), [oldSpend.id], "卡片上只有扣星")
        XCTAssertEqual(outcome.plan.result.waitingForPairedDebit.map(\.id), [refund.id])
        XCTAssertNil(outcome.extras.decided.decision(for: refund.id))
        XCTAssertFalse(outcome.extras.applied.contains(refund.id))

        let world = try makeWorld()
        CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                    store: store, outbox: outbox, defaults: defaults)
        XCTAssertEqual(Set(outbox.allEvents(code: code).map(\.event.id)), [oldSpend.id, refund.id],
                       "兩筆都還沒有結局，都留著（I5）")
    }

    // MARK: - 實測前必修 C 第二輪：扣星與退回的淨額一定是 0（planner 那一側）

    /// **必須修（驗收判定第 1 條）走完整個 planner**：扣星與退回都在舊世代。第 1 輪卡片上只有扣星；家長按［套用］
    /// （本機決定集合，綁 epoch）；第 2 輪**同一次寫入**裡扣星與退回都進 A、值回到 10，扣星記成 applied、核准被消化，
    /// 退回沒有上卡片。修正前第 2 輪只套用扣星（6），退回單獨上卡，家長照預設按［略過］就永遠少 4。
    func testApprovedOldSpendCarriesItsRefundInTheSameWrite() async throws {
        let redemption = UUID()
        let oldSpend = award(StarEventSource.rewardSpend(redemptionId: redemption), child: childA, delta: -4, ep: "ep-0")
        let oldRefund = award(StarEventSource.rewardRefund(redemptionId: redemption), child: childA, delta: 4, ep: "ep-0")
        let gateway = await seeded(serverStars: [childA: 10])
        for event in [oldSpend, oldRefund] { try outbox.appendPending(event, code: code, epoch: "ep-0") }
        try outbox.commit(ids: [oldSpend.id, oldRefund.id], code: code)

        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let first = try await publish(gateway, record: record,
                                      content: content(localStars: [childA: 10], outbox: [oldSpend, oldRefund]))
        XCTAssertEqual(first.plan.result.needsConfirmation.map(\.id), [oldSpend.id], "卡片上只有扣星")
        XCTAssertEqual(first.values[childA]?.currentStars, 10)

        XCTAssertTrue(store.recordDecision([oldSpend.id], decision: .applied, code: code, epoch: epoch))
        let fresher = try await gateway.fetchFamilyRecord(name: familyName)
        var round = content(localStars: [childA: 10], outbox: [oldSpend, oldRefund])
        round.approvals = store.loadApprovals(code: code, epoch: epoch)
        let second = try await publish(gateway, record: fresher, content: round)

        XCTAssertEqual(second.values[childA]?.currentStars, 10, "兌換＋拒絕的淨額是 0（修正前是 6）")
        XCTAssertTrue(second.extras.applied.contains(oldSpend.id))
        XCTAssertTrue(second.extras.applied.contains(oldRefund.id), "退回和扣星同一次寫入進 A")
        XCTAssertTrue(second.plan.result.needsConfirmation.isEmpty, "退回沒有單獨上卡")
        XCTAssertEqual(second.extras.decided.decision(for: oldSpend.id), .applied)
        XCTAssertEqual(second.plan.consumedApprovals, [oldSpend.id])

        let world = try makeWorld()
        CreatorPublishCommit.commit(second, children: world.profiles, context: world.context,
                                    store: store, outbox: outbox, defaults: defaults)
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "兩筆都有了結局，從 outbox 移除")
        XCTAssertTrue(store.loadApprovals(code: code, epoch: epoch).isEmpty)
    }

    /// **殘留二（planner 那一側）**：成員記錄帶來 §6.5 捨棄的扣星（`discarded`），建立者這台 outbox 有家長剛按的
    /// 「拒絕」退回——扣星以略過結案、退回跟著略過，兩筆都在**同一次寫入**以 skipped 記進 extDecidedStarEvents
    /// （成員看到就從記錄移除；之後同一筆退回再到也找得到結局）。值不變。
    func testDiscardedSpendFromAMemberRecordIsRecordedAsSkippedWithItsRefund() async throws {
        let redemption = UUID()
        let discarded = DatedStarEvent(
            event: StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption), child: childA,
                                     dCur: -4, dTot: 0, ep: "ep-0", by: member, at: at(-300), now: at(-300))
                .markedDiscarded(),
            serverSeenAt: at(-200))
        let refund = award(StarEventSource.rewardRefund(redemptionId: redemption), child: childA, delta: 4)
        try outbox.appendPending(refund, code: code, epoch: epoch)
        try outbox.commit(ids: [refund.id], code: code)
        let gateway = await seeded(serverStars: [childA: 10])
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 14], outbox: [refund],
                                                         memberEvents: [discarded]))

        XCTAssertEqual(outcome.values[childA]?.currentStars, 10, "修正前：扣星被丟掉，退回照常退 → 14")
        XCTAssertEqual(outcome.plan.result.skippedDiscardedByMember.map(\.id), [discarded.event.id])
        XCTAssertEqual(outcome.plan.result.skippedWithPairedDebit.map(\.id), [refund.id])
        XCTAssertEqual(outcome.extras.decided.decision(for: discarded.event.id), .skipped)
        XCTAssertEqual(outcome.extras.decided.decision(for: refund.id), .skipped)
        XCTAssertTrue(outcome.plan.result.needsConfirmation.isEmpty, "捨棄的扣星不上卡")
        let saved = FamilyRecordExtras.decode(from: try await gateway.fetchFamilyRecord(name: familyName)).extras
        XCTAssertEqual(saved.decided.decision(for: discarded.event.id), .skipped, "真的寫上伺服器")
    }

    /// **殘留一（planner 那一側）**：退回早就在 A，扣星（舊世代）這一輪才到，而家長剛好在卡片上對它按了［略過］
    /// ——扣星照樣跟著退回套用（淨額 0），而且**不**另記一筆略過（A 裡有它就是套用過了），核准被消化、卡片收掉。
    func testSkipPressedOnASpendWhoseRefundIsAlreadyAppliedDoesNotStick() async throws {
        let redemption = UUID()
        let refundId = StarEventLedger.eventId(src: StarEventSource.rewardRefund(redemptionId: redemption))
        let lateSpend = award(StarEventSource.rewardSpend(redemptionId: redemption), child: childA, delta: -4, ep: "ep-0")
        var applied = AppliedStarEventSet()
        applied.insert(refundId, firstSeenDay: ExtDay.day(for: at(-3_600)))
        let gateway = await seeded(serverStars: [childA: 14], applied: applied)
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        XCTAssertTrue(store.recordDecision([lateSpend.id], decision: .skipped, code: code, epoch: epoch))

        var round = content(localStars: [childA: 14], outbox: [lateSpend])
        round.approvals = store.loadApprovals(code: code, epoch: epoch)
        let outcome = try await publish(gateway, record: record, content: round)

        XCTAssertEqual(outcome.values[childA]?.currentStars, 10, "修正前：扣星上卡被略過 → 淨多 4")
        XCTAssertTrue(outcome.extras.applied.contains(lateSpend.id))
        XCTAssertNil(outcome.extras.decided.decision(for: lateSpend.id), "不記一筆和事實對不上的略過")
        XCTAssertEqual(outcome.plan.consumedApprovals, [lateSpend.id])
        XCTAssertTrue(outcome.plan.result.needsConfirmation.isEmpty)
    }

    /// 第三輪（性質測試種子 1464、1559 抓到的）：退回早就在 A，扣星（舊世代）還在卡上時家長按了［略過］，但發布
    /// 這一輪小孩正在刪除中（park，不在快照裡）→ 扣星先保留、**不**記略過；家長［保留］、小孩回到快照的下一輪，
    /// 扣星照樣跟著退回套用（淨額 0）。修正前這一輪就把略過記進已決定清單，扣星從此被擋住——淨多 4。
    func testSkipPressedOnASpendHeldForAParkedChildDoesNotStickAndItFollowsItsRefundLater() async throws {
        let redemption = UUID()
        let refundId = StarEventLedger.eventId(src: StarEventSource.rewardRefund(redemptionId: redemption))
        let lateSpend = award(StarEventSource.rewardSpend(redemptionId: redemption), child: childA, delta: -4, ep: "ep-0")
        var applied = AppliedStarEventSet()
        applied.insert(refundId, firstSeenDay: ExtDay.day(for: at(-3_600)))
        let gateway = await seeded(serverStars: [childA: 14, childB: 5], applied: applied)
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        XCTAssertTrue(store.recordDecision([lateSpend.id], decision: .skipped, code: code, epoch: epoch))

        var parked = content(localStars: [childB: 5], outbox: [lateSpend])   // childA 等家長決定刪除
        parked.parkedChildIds = [childA]
        parked.approvals = store.loadApprovals(code: code, epoch: epoch)
        let first = try await publish(gateway, record: record, content: parked)

        XCTAssertEqual(first.plan.result.heldForMissingChild.map(\.id), [lateSpend.id])
        XCTAssertNil(first.extras.decided.decision(for: lateSpend.id), "修正前：略過被記下，扣星永遠被擋住（淨多 4）")
        XCTAssertFalse(first.extras.applied.contains(lateSpend.id))
        XCTAssertEqual(first.plan.consumedApprovals, [lateSpend.id], "家長的決定照樣消化，卡片收掉")

        // 家長［保留］：childA 回到快照，扣星跟著早就套用的退回。
        let second = try await publish(gateway, record: try await gateway.fetchFamilyRecord(name: familyName),
                                       content: content(localStars: [childA: 14, childB: 5], outbox: [lateSpend]))
        XCTAssertTrue(second.extras.applied.contains(lateSpend.id))
        XCTAssertEqual(second.values[childA]?.currentStars, 10, "兌換＋拒絕的淨額是 0")
    }

    /// 第三輪（性質測試排查種子 8095、8174、8831、11354 抓到的）：扣星已經被家長在一台核准、套用（已決定清單記著
    /// applied），另一台還掛著舊卡片、家長在那一台按了［略過］——**不可以**把略過記進去（A 裡有它就是套用過了）。
    /// 修正前 applied 被蓋成 skipped：之後才到的建立者舊世代退回找不到「扣星被核准過」，照 F25 上卡，預設略過就
    /// 淨少 4。
    func testSkipOnAStaleCardDoesNotOverwriteTheApprovalOfAnAlreadyAppliedSpend() async throws {
        let redemption = UUID()
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
        var applied = AppliedStarEventSet()
        applied.insert(spendId, firstSeenDay: ExtDay.day(for: at(-3_600)))
        var approvedOnTheOtherDevice = FamilyRecordExtras()
        approvedOnTheOtherDevice.decided.record(spendId, .applied, day: ExtDay.day(for: at(-3_600)))
        let gateway = await seeded(serverStars: [childA: 6], applied: applied, extras: approvedOnTheOtherDevice)
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        XCTAssertTrue(store.recordDecision([spendId], decision: .skipped, code: code, epoch: epoch))

        var staleCard = content(localStars: [childA: 6])
        staleCard.approvals = store.loadApprovals(code: code, epoch: epoch)
        let first = try await publish(gateway, record: record, content: staleCard)
        XCTAssertEqual(first.extras.decided.decision(for: spendId), .applied, "修正前：家長的核准被蓋成略過")
        XCTAssertEqual(first.plan.consumedApprovals, [spendId], "舊卡片上的決定照樣消化")

        // 建立者另一台（換世代之後還沒同步過）記的退回之後才到：扣星被核准過 → 跟著套用，不上卡。
        let lateRefund = award(StarEventSource.rewardRefund(redemptionId: redemption), child: childA, delta: 4, ep: "ep-0")
        let second = try await publish(gateway, record: try await gateway.fetchFamilyRecord(name: familyName),
                                       content: content(localStars: [childA: 6], outbox: [lateRefund]))
        XCTAssertTrue(second.plan.result.needsConfirmation.isEmpty, "修正前：照 F25 上卡，預設略過淨少 4")
        XCTAssertEqual(second.values[childA]?.currentStars, 10, "兌換＋拒絕的淨額是 0")
    }

    /// 同一個事件 id 有兩份（兩台都核准了同一天同一個指派）：舊世代那一份在卡上被家長按了［略過］，同一輪另一份
    /// （目前世代）照常套用——略過不記（A 裡有它就是套用過了；已決定清單不可以和事實對不上）。
    /// 第三輪：扣星跟著退回改由 `followingPair` 擋住之後，這是 `newlyApplied` 那個條件還單獨擋著的情況
    /// （負向對照 f：拿掉它，這一支和性質測試的 (D) 會紅）。
    func testSkipOnAnOldCopyDoesNotStickWhenAnotherCopyIsAppliedInTheSameRound() async throws {
        let src = StarEventSource.taskAward(assignmentId: UUID(), day: "20260921")
        let oldCopy = award(src, child: childA, delta: 3, ep: "ep-0")
        let freshCopy = award(src, child: childA, delta: 3)
        XCTAssertEqual(oldCopy.id, freshCopy.id, "同一個 src ⇒ 同一個 id")
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        XCTAssertTrue(store.recordDecision([oldCopy.id], decision: .skipped, code: code, epoch: epoch))

        var round = content(localStars: [childA: 5], outbox: [oldCopy],
                            memberEvents: [DatedStarEvent(event: freshCopy, serverSeenAt: at(-60))])
        round.approvals = store.loadApprovals(code: code, epoch: epoch)
        let outcome = try await publish(gateway, record: record, content: round)

        XCTAssertTrue(outcome.extras.applied.contains(freshCopy.id))
        XCTAssertEqual(outcome.values[childA]?.currentStars, 8)
        XCTAssertNil(outcome.extras.decided.decision(for: oldCopy.id), "A 裡有它就是套用過了")
        XCTAssertEqual(outcome.plan.consumedApprovals, [oldCopy.id])
    }

    /// 規格 §9 F27 (e)（性質測試排查種子 3028 的最小序列）：這台拒絕了一筆早就扣過的兌換（退回 +4，在最後一次關閉之前記的，
    /// ep-0）；關閉那一輪照 1.16 上傳時那個小孩交代不出來、退回沒結算，效果已經在家庭資料（基準 10＝6＋4）。重開（換世代
    /// ep-1）之後成員也拒絕同一筆兌換（同一個退回 id、目前世代）。同一輪兩份都在：整個 id 上卡（建立者那一份代表），V＝10；
    /// 家長照預設［略過］→ 那一次寫入記成略過，之後兩份都已決定。兌換＋拒絕淨額 0。
    ///
    /// 負向對照：planner 不把記錄上的關閉紀錄交給帳本（或帳本第二趟不看它）→ 照成員的規則自動套用 V＝14，這一支必紅。
    func testRefundUploadedDuringACloseIsCardedWhenAMemberAlsoRejectsAfterReopen() async throws {
        let redemption = UUID()
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
        var applied = AppliedStarEventSet()
        applied.insert(spendId, firstSeenDay: ExtDay.day(for: at(-86_400)))
        // 記錄上的開關：關過一次（關閉那一刻是 ep-0），重開那一次換到 ep-1。
        let reopened = ExtSyncState(on: true, generation: 2, decidedAt: at(-3_600),
                                    closedEpochs: ["ep-0"], epochsSinceClose: [epoch])
        let gateway = await seeded(serverStars: [childA: 10], applied: applied,
                                   extraFields: [FamilyRecordExtras.Key.syncState:
                                                    .data(try JSONEncoder.snapshotEncoder.encode(reopened))])
        let creatorCopy = refundEvent(child: childA, cost: 4, ep: "ep-0", redemption: redemption)
        let memberCopy = DatedStarEvent(
            event: StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: redemption), child: childA,
                                     dCur: 4, dTot: 0, ep: epoch, by: member, at: at(-60), now: at(-60)),
            serverSeenAt: at(-60))
        XCTAssertEqual(creatorCopy.id, memberCopy.event.id, "同一筆兌換的拒絕＝同一個退回 id")

        let first = try await publish(gateway, record: try await gateway.fetchFamilyRecord(name: familyName),
                                      content: content(localStars: [childA: 10], outbox: [creatorCopy],
                                                       memberEvents: [memberCopy]))
        XCTAssertEqual(first.values[childA]?.currentStars, 10, "修正前：照成員的規則自動套用 → 14（淨多 4）")
        XCTAssertFalse(first.extras.applied.contains(creatorCopy.id))
        XCTAssertEqual(first.plan.result.needsConfirmation.map(\.id), [creatorCopy.id], "整個 id 上卡，建立者那一份代表")
        XCTAssertEqual(first.extras.syncState?.closedEpochs, ["ep-0"], "記錄上的關閉紀錄原樣續帶")

        // 家長照預設［略過］：那一次寫入記成略過。
        XCTAssertTrue(store.recordDecision([creatorCopy.id], decision: .skipped, code: code, epoch: epoch))
        var decide = content(localStars: [childA: 10], outbox: [creatorCopy], memberEvents: [memberCopy])
        decide.approvals = store.loadApprovals(code: code, epoch: epoch)
        let second = try await publish(gateway, record: try await gateway.fetchFamilyRecord(name: familyName),
                                       content: decide)
        XCTAssertEqual(second.values[childA]?.currentStars, 10)
        XCTAssertEqual(second.extras.decided.decision(for: creatorCopy.id), .skipped)
        XCTAssertEqual(second.plan.consumedApprovals, [creatorCopy.id])

        // 之後兩份都已決定：一顆都不加、不再上卡。扣星 −4 在 A、退回 +4 照 1.16 進過一次 → 淨額 0。
        let third = try await publish(gateway, record: try await gateway.fetchFamilyRecord(name: familyName),
                                      content: content(localStars: [childA: 10], outbox: [creatorCopy],
                                                       memberEvents: [memberCopy]))
        XCTAssertEqual(third.values[childA]?.currentStars, 10)
        XCTAssertTrue(third.plan.result.needsConfirmation.isEmpty)
        XCTAssertEqual(third.plan.result.skippedAlreadyDecided.count, 2)
    }

    // MARK: - 實測前必修第三輪（必修二）：建立者裝置照 1.16 上傳時的結算（`LegacyUploadSettlement`）

    /// H1：上傳的星星＝伺服器基準＋這台自己目前世代的事件 → 那幾筆記進 A（不帶 δ），上傳的快照一個位元都不變。
    /// 成員記的事件不算（成員寫不進 family-<code>，它的事件只經過帳本進家庭資料）。
    ///
    /// 負向對照：`settle` 不記 `applied`（或呼叫端傳空的 outbox）→ 這一支必紅。
    func testLegacySettlementRecordsOwnEventsWhoseEffectIsAlreadyInTheUpload() async throws {
        let gateway = await seeded(serverStars: [childA: 10, childB: 5])
        let state = try await serverState(gateway)
        let spend = spendEvent(child: childA, cost: 4)
        let memberEvent = StarEvent.general(src: "asg:m:award", child: childB, dCur: 2, dTot: 2, ep: epoch,
                                            by: member, at: t0, now: t0)
        let upload = uploadSnapshot([childA: (6, 10), childB: (5, 5)])

        let settlement = LegacyUploadSettlement.settle(state: state, snapshot: upload,
                                                       ownEvents: [spend, memberEvent], recordStaysOn: false, now: t0)

        XCTAssertEqual(Set(settlement.applied.keys), [spend.id], "效果已在上傳的扣星記進 A；成員的事件不碰")
        XCTAssertEqual(settlement.applied[spend.id], ExtDay.day(for: t0))
        XCTAssertTrue(settlement.skipped.isEmpty)
        XCTAssertTrue(settlement.rewrites.isEmpty)
        XCTAssertTrue(settlement.hasOwnPendingEvents)
        XCTAssertTrue(settlement.isComplete)
        let canonicalEncoder = JSONEncoder.snapshotEncoder
        canonicalEncoder.outputFormatting.insert(.sortedKeys)   // JSON 的 key 順序不固定，比內容要先排序
        XCTAssertEqual(try canonicalEncoder.encode(settlement.snapshot), try canonicalEncoder.encode(upload),
                       "沒有改寫：上傳的快照原封不動")

        var extras = state.extras
        settlement.apply(to: &extras, today: ExtDay.day(for: t0))
        XCTAssertTrue(extras.applied.contains(spend.id))
        XCTAssertFalse(extras.applied.contains(memberEvent.id))

        // 效果不在上傳裡（例如合併時 canonical 的較新值蓋掉了本機）：對不上 → 不結算，事件留著。
        let notInUpload = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (10, 10), childB: (5, 5)]),
                                                        ownEvents: [spend], recordStaysOn: false, now: t0)
        XCTAssertTrue(notInUpload.applied.isEmpty)
        XCTAssertEqual(notInUpload.unexplained, [childA])
        XCTAssertFalse(notInUpload.isComplete)
    }

    /// H2：這台自己的**舊世代**事件（換世代之後這台還沒發布過，效果還在本機）也在上傳裡 → 一樣記進 A。
    /// 效果不在上傳裡（換世代那一輪建立者路線已經把本機設回 canonical）→ 照一般規則（H1）對得上、不記。
    ///
    /// 負向對照：拿掉 H2（只試一般規則）→ 第一段變成交代不出來，這一支必紅。
    func testLegacySettlementCountsOwnOldGenerationEventsWhoseEffectIsStillLocal() async throws {
        let gateway = await seeded(serverStars: [childA: 10])
        let state = try await serverState(gateway)
        let oldSpend = spendEvent(child: childA, cost: 4, ep: "ep-0")

        let stillLocal = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (6, 10)]),
                                                       ownEvents: [oldSpend], recordStaysOn: false, now: t0)
        XCTAssertEqual(Set(stillLocal.applied.keys), [oldSpend.id])
        XCTAssertTrue(stillLocal.isComplete)

        let alreadyReverted = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (10, 10)]),
                                                            ownEvents: [oldSpend], recordStaysOn: false, now: t0)
        XCTAssertTrue(alreadyReverted.applied.isEmpty, "效果不在上傳裡：留在 outbox，之後上卡讓家長決定")
        XCTAssertTrue(alreadyReverted.isComplete, "上傳＝伺服器基準＋帳本會套用的（沒有），交代得出來")
    }

    /// 規格 §9 F27 (f)（性質測試排查種子 15434 的最小序列）：這一次不寫開關、寫完之後記錄仍是開、世代不變（低於 minBuild）。
    /// 伺服器基準 20／20 已經含這台一筆舊世代 +9 的效果（關閉那一輪照 1.16 上傳過，當時那個小孩交代不出來、沒結算，
    /// 事件還在卡上等家長決定）；這一次上傳＝基準 −5（這台目前世代的扣星）＋9（同一個 Apple ID 另一台隔天核准同一個任務、
    /// 鏡射進來，事件在那一台的 outbox）＝24／29。H2（舊世代的 +9 當成家長核准過）碰巧對上：修正前宣稱完全交代得出來、
    /// 兩筆都記進 A、雜湊跟著更新，另一台的 +9 之後在同一個世代再套用一次（淨多 9、沒有卡片）。記錄仍是開時只試 H1：
    /// 對不上 → 不結算，`writePlan` 整次留給 §4.7。寫開關的那一輪（寫完之後是關、或這一次就換世代）同一份輸入照舊兩種都試。
    ///
    /// 負向對照：`settle` 不看 `recordStaysOn`（照舊兩種都試）→ 第一段的斷言必紅。
    func testLegacySettlementWhileTheRecordStaysOnDoesNotMatchOldGenerationEventsAgainstAMirroredChange() async throws {
        let gateway = await seeded(serverStars: [childA: 20])
        let state = try await serverState(gateway)
        let oldAward = award(StarEventSource.taskAward(assignmentId: UUID(), day: "20260921"),
                             child: childA, delta: 9, ep: "ep-0")
        let penalty = StarEvent.general(src: StarEventSource.penaltyApply(penaltyId: UUID()), child: childA,
                                        dCur: -5, dTot: 0, ep: epoch, by: StarEvent.creatorAuthor, at: t0, now: t0)
        let upload = uploadSnapshot([childA: (24, 29)])

        let staysOn = LegacyUploadSettlement.settle(state: state, snapshot: upload, ownEvents: [oldAward, penalty],
                                                    recordStaysOn: true, now: t0)
        XCTAssertTrue(staysOn.applied.isEmpty, "記錄仍是開：不拿舊世代的 +9 去對另一台鏡射來的 +9（修正前兩筆都記進 A）")
        XCTAssertEqual(staysOn.unexplained, [childA])
        XCTAssertFalse(staysOn.isComplete)
        XCTAssertEqual(LegacyUploadSettlement.writePlan(writesSwitch: false, recorderActive: false, recordStaysOn: true,
                                                        settlement: staysOn), .legacyOnly,
                       "整次不結算、不更新雜湊，留給 §4.7（修正前是 integrityWithSettlement）")

        // 寫開關的那一輪（關閉那一輪、關閉期間換世代、重開）：照舊兩種都試，H2 對上就結算（沒結算的之後一定是舊世代）。
        let switchRound = LegacyUploadSettlement.settle(state: state, snapshot: upload, ownEvents: [oldAward, penalty],
                                                        recordStaysOn: false, now: t0)
        XCTAssertEqual(Set(switchRound.applied.keys), [oldAward.id, penalty.id])
        XCTAssertTrue(switchRound.isComplete)

        // 記錄仍是開、上傳＝基準＋這台目前世代的事件（沒有鏡射）：H1 照樣結算、雜湊照常；舊世代的 +9 留給卡片。
        let explained = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (15, 20)]),
                                                      ownEvents: [oldAward, penalty], recordStaysOn: true, now: t0)
        XCTAssertEqual(Set(explained.applied.keys), [penalty.id])
        XCTAssertTrue(explained.isComplete)
        XCTAssertEqual(LegacyUploadSettlement.writePlan(writesSwitch: false, recorderActive: false, recordStaysOn: true,
                                                        settlement: explained), .integrityWithSettlement)
    }

    /// 改寫：本機含了帳本這一輪不會套用的扣退效果——
    /// (1) 扣星已被略過、這台按了拒絕（退回跟著略過）；(2) 扣星還在舊世代卡上（本機早就不含它）、這台按了拒絕
    /// （退回跟著等）。照 1.16 上傳都是淨多 4：上傳改成帳本的值、記下本機要拿掉的差額，退回留在 outbox（不記略過）。
    ///
    /// 負向對照：拿掉改寫假設 → 兩段都變成交代不出來、照 1.16 上傳 14，這一支必紅。
    func testLegacySettlementRewritesTheUploadWhenLocalCarriesARefundTheLedgerHoldsBack() async throws {
        let redemption = UUID()
        let spend = spendEvent(child: childA, cost: 4, redemption: redemption)
        let refund = refundEvent(child: childA, cost: 4, redemption: redemption)
        var decided = DecidedStarEventSet()
        decided.record(spend.id, .skipped, day: ExtDay.day(for: at(-3_600)))
        var seed = FamilyRecordExtras()
        seed.decided = decided
        let gateway = await seeded(serverStars: [childA: 10], extras: seed)
        let state = try await serverState(gateway)

        let skippedSpend = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (14, 10)]),
                                                         ownEvents: [refund], recordStaysOn: false, now: t0)
        let rewrite = try XCTUnwrap(skippedSpend.rewrites[childA])
        XCTAssertEqual(rewrite.uploaded.currentStars, 14)
        XCTAssertEqual(rewrite.corrected.currentStars, 10)
        XCTAssertEqual(rewrite.removedCurrent, 4)
        XCTAssertEqual(rewrite.removedTotal, 0)
        XCTAssertEqual(skippedSpend.snapshot.children.first?.currentStars, 10, "上傳改成帳本的值")
        XCTAssertTrue(skippedSpend.skipped.isEmpty, "本機還含它的效果：先不記略過")
        XCTAssertTrue(skippedSpend.applied.isEmpty)
        XCTAssertTrue(skippedSpend.isComplete)

        // 本機拿掉那 4 顆之後：上傳＝帳本的值 → 退回照配對規則記成略過。
        let afterLocalFix = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (10, 10)]),
                                                          ownEvents: [refund], recordStaysOn: false, now: t0)
        XCTAssertEqual(afterLocalFix.skipped, [refund.id])
        XCTAssertTrue(afterLocalFix.rewrites.isEmpty)

        // (2) 扣星在舊世代卡上（還在這台 outbox、本機早就不含它），退回是目前世代、本機含它。
        let plain = await seeded(serverStars: [childA: 10])
        let plainState = try await serverState(plain)
        let oldSpend = spendEvent(child: childA, cost: 4, ep: "ep-0", redemption: redemption)
        let waiting = LegacyUploadSettlement.settle(state: plainState, snapshot: uploadSnapshot([childA: (14, 10)]),
                                                    ownEvents: [oldSpend, refund], recordStaysOn: false, now: t0)
        XCTAssertEqual(waiting.rewrites[childA]?.corrected.currentStars, 10)
        XCTAssertTrue(waiting.applied.isEmpty, "扣星還在卡上、退回跟著等：兩筆都不結算")
        XCTAssertTrue(waiting.skipped.isEmpty)
    }

    /// 交代不出來的小孩不結算：本機混了別台鏡射來的星星（沒有事件）；沒有這台事件的小孩和伺服器基準不同也一樣算
    /// 「交代不出來」（`isComplete` 由它決定——記錄仍是開時，交代不出來的上傳留給 §4.7）。
    func testLegacySettlementLeavesUnexplainedChildrenAlone() async throws {
        let gateway = await seeded(serverStars: [childA: 10, childB: 5])
        let state = try await serverState(gateway)
        let spend = spendEvent(child: childA, cost: 4)

        let mirrored = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (5, 10), childB: (5, 5)]),
                                                     ownEvents: [spend], recordStaysOn: false, now: t0)
        XCTAssertTrue(mirrored.applied.isEmpty, "本機 5 ≠ 伺服器 10 − 4：不猜")
        XCTAssertTrue(mirrored.rewrites.isEmpty)
        XCTAssertEqual(mirrored.unexplained, [childA])

        let otherChild = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (6, 10), childB: (7, 7)]),
                                                       ownEvents: [spend], recordStaysOn: false, now: t0)
        XCTAssertEqual(Set(otherChild.applied.keys), [spend.id], "對得上的小孩照樣結算")
        XCTAssertEqual(otherChild.unexplained, [childB], "沒有這台事件的小孩和伺服器基準不同")
        XCTAssertFalse(otherChild.isComplete)
    }

    /// `LegacyUploadSettlement.writePlan`（`legacyUploadExtras` 的判斷，性質測試呼叫同一個）逐條：寫開關 → state-only；
    /// 寫完之後記錄仍是開（或記錄器還在記）而上傳交代不出來 → 只寫 1.16 的四個 key，**不論這台有沒有待結算事件**（沒有的話，
    /// 交代不出來的是別台鏡射進來的變動——第三輪性質測試抓到以前這一種照樣更新雜湊）；記錄是關 → 照常更新雜湊與結算；
    /// 記錄器還在記、這台沒有待結算事件 → 照舊不更新。
    ///
    /// 負向對照：沒有待結算事件的那一支只看記錄器（修正前）→ 標了「別台鏡射」的那一條紅。
    func testLegacyWritePlanLeavesAnyUnexplainedUploadToTheLegacyDetectionWhileTheRecordStaysOn() async throws {
        let gateway = await seeded(serverStars: [childA: 10, childB: 5])
        let state = try await serverState(gateway)
        let spend = spendEvent(child: childA, cost: 4)
        let explained = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (6, 10), childB: (5, 5)]),
                                                      ownEvents: [spend], recordStaysOn: false, now: t0)
        let unexplained = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (5, 10), childB: (5, 5)]),
                                                        ownEvents: [spend], recordStaysOn: false, now: t0)
        let mirroredOnly = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (10, 10), childB: (8, 8)]),
                                                         ownEvents: [], recordStaysOn: false, now: t0)
        let unchanged = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (10, 10), childB: (5, 5)]),
                                                      ownEvents: [], recordStaysOn: false, now: t0)
        XCTAssertTrue(explained.isComplete)
        XCTAssertFalse(unexplained.isComplete)
        XCTAssertFalse(mirroredOnly.hasOwnPendingEvents)
        XCTAssertFalse(mirroredOnly.isComplete)

        func plan(_ settlement: LegacyUploadSettlement, switchWrite: Bool = false, recorder: Bool = false,
                  staysOn: Bool) -> LegacyUploadSettlement.WritePlan {
            LegacyUploadSettlement.writePlan(writesSwitch: switchWrite, recorderActive: recorder,
                                             recordStaysOn: staysOn, settlement: settlement)
        }
        XCTAssertEqual(plan(unexplained, switchWrite: true, staysOn: true), .stateOnly)
        XCTAssertEqual(plan(explained, staysOn: true), .integrityWithSettlement, "低於 minBuild、完全交代得出來：結算")
        XCTAssertEqual(plan(unexplained, staysOn: true), .legacyOnly, "記錄仍是開、這台的事件交代不出來：留給 §4.7")
        XCTAssertEqual(plan(mirroredOnly, staysOn: true), .legacyOnly,
                       "記錄仍是開、沒有這台的事件，上傳卻有別台鏡射來的變動：一樣留給 §4.7（修正前會更新雜湊）")
        XCTAssertEqual(plan(unchanged, staysOn: true), .integrity, "沒有這台的事件、上傳也和伺服器一樣：雜湊照常")
        XCTAssertEqual(plan(mirroredOnly, staysOn: false), .integrity, "記錄是關：照 1.16 上傳、雜湊照常維護（實測前必修 E）")
        XCTAssertEqual(plan(unexplained, staysOn: false), .integrityWithSettlement, "記錄是關：交代得出來的小孩照樣結算")
        XCTAssertEqual(plan(unchanged, recorder: true, staysOn: true), .legacyOnly, "記錄器還在記、沒有這台的事件：照舊不更新")
        XCTAssertEqual(plan(explained, recorder: true, staysOn: false), .integrityWithSettlement)
    }

    /// A 在這一筆記錄上解不開（長度不是 20 的倍數）：一筆都不結算——寫回去會把解不開的原值洗成空的。
    func testLegacySettlementSettlesNothingWhenTheAppliedSetCannotBeDecoded() async throws {
        let gateway = await seeded(serverStars: [childA: 10],
                                   extraFields: [FamilyRecordExtras.Key.appliedStarEvents: .data(Data(repeating: 1, count: 7))])
        let state = try await serverState(gateway)
        XCTAssertFalse(state.decodeIssues.isEmpty)

        let settlement = LegacyUploadSettlement.settle(state: state, snapshot: uploadSnapshot([childA: (6, 10)]),
                                                       ownEvents: [spendEvent(child: childA, cost: 4)], recordStaysOn: false, now: t0)
        XCTAssertTrue(settlement.applied.isEmpty)
        XCTAssertEqual(settlement.unexplained, [childA])
    }

    /// 全勤暫存器跟著結算走：這台記的 bonusset 效果已在上傳 → 那一筆進 A、暫存器那一格換成它的金額；
    /// 1.16 那一段的雜湊寫入只多帶真的改到的欄位（A、暫存器），已決定清單沒變就不寫。
    func testLegacySettlementMovesTheBonusRegisterAndWritesOnlyTheFieldsItChanged() async throws {
        let gateway = await seeded(serverStars: [childA: 10])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let state = try CreatorServerState(record: record, context: context())
        let day = DailyBonusRegister.dayKey(for: t0)
        let bonus = StarEvent.bonusSet(child: childA, dayKey: day, amount: 3, ep: epoch,
                                       by: StarEvent.creatorAuthor, at: t0, now: t0)
        let upload = uploadSnapshot([childA: (13, 13)])

        let settlement = LegacyUploadSettlement.settle(state: state, snapshot: upload, ownEvents: [bonus], recordStaysOn: false, now: t0)

        XCTAssertEqual(Set(settlement.applied.keys), [bonus.id])
        XCTAssertEqual(settlement.register.amount(childId: childA, dayKey: day), 3)
        let data = try JSONEncoder.snapshotEncoder.encode(settlement.snapshot)
        let fields = CreatorStateOnlyPublish.integrityFields(state: state, dataJSON: data, snapshot: settlement.snapshot,
                                                             context: context(), settlement: settlement)
        XCTAssertEqual(Set(fields.keys), [FamilyRecordExtras.Key.dataHash, FamilyRecordExtras.Key.starsWritten,
                                          FamilyRecordExtras.Key.appliedStarEvents, FamilyRecordExtras.Key.dailyBonus])
        XCTAssertTrue(AppliedStarEventSet.unpack(fields[FamilyRecordExtras.Key.appliedStarEvents]?.dataValue).contains(bonus.id))
        let plainFields = CreatorStateOnlyPublish.integrityFields(state: state, dataJSON: data, snapshot: settlement.snapshot,
                                                                  context: context())
        XCTAssertEqual(Set(plainFields.keys), [FamilyRecordExtras.Key.dataHash, FamilyRecordExtras.Key.starsWritten],
                       "沒有結算：照實測前必修 E 只寫兩個欄位")
    }

    // MARK: - 步驟 2：版本探測（語意照 1.16 的版本閘門）

    /// 記錄由比這台新的 App 寫出（`version` 比 `FamilySnapshotData.currentVersion` 大）→ **整輪不發布**：
    /// `build` 不會被呼叫、`saveFamilyRecord` 一次都不會發生，丟 `.needsUpgrade`（呼叫端設
    /// `syncBlockedNeedsUpgrade`）。1.16 的閘門說「不能讀也不能覆寫」：v5 用 v4 解會「成功」，
    /// 整份寫回就把新欄位弄丟、還把 extDataHash 更新成「1.17 寫的」，§4.7 也偵測不到。
    func testRecordFromANewerAppStopsTheRoundBeforeBuildAndSave() async throws {
        let newer = try newerSnapshotData(version: 99)
        let gateway = await seeded(serverStars: [childA: 5], extraFields: ["dataJSON": .data(newer)])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.reset()

        var builds = 0
        let publisher = CreatorPublisher(gateway: gateway)
        do {
            _ = try await publisher.publish(serverRecord: record, context: context()) { _ in
                builds += 1
                return self.content(localStars: [self.childA: 5])
            }
            XCTFail("應該丟 needsUpgrade")
        } catch let error as CreatorPublishError {
            XCTAssertEqual(error, .needsUpgrade(version: 99))
        }
        XCTAssertEqual(builds, 0, "連合併都不做")
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 0, "不覆寫")
        let onServer = await gateway.fields(of: familyName)
        XCTAssertEqual(SnapshotVersionProbe.version(of: try XCTUnwrap(onServer["dataJSON"]?.dataValue)), 99,
                       "伺服器上那一份一個位元都沒動")
    }

    /// 衝突重試拿到的較新記錄也可能是新版寫的（另一台剛升級）：第二次嘗試一樣停手，不再寫。
    func testConflictRetryOntoANewerAppRecordStopsToo() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let newer = try newerSnapshotData(version: 5)
        await gateway.setConflicts(1, serverFields: ["dataJSON": .data(newer)])
        await gateway.reset()

        var builds = 0
        let publisher = CreatorPublisher(gateway: gateway)
        do {
            _ = try await publisher.publish(serverRecord: record, context: context()) { _ in
                builds += 1
                return self.content(localStars: [self.childA: 5])
            }
            XCTFail("應該丟 needsUpgrade")
        } catch let error as CreatorPublishError {
            XCTAssertEqual(error, .needsUpgrade(version: 5))
        }
        XCTAssertEqual(builds, 1, "第一次正常合併；重試時探測到新版就停")
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 1, "只有那一次遇到衝突的嘗試，沒有第二次寫入")
    }

    /// 同版本但 dataJSON 解不開 → `.noBaseline`（沒有基準就沒有正確答案），同樣不合併、不寫。
    func testUndecodableRecordStopsWithNoBaseline() async throws {
        let gateway = await seeded(serverStars: [childA: 5],
                                   extraFields: ["dataJSON": .data(Data("{\"version\":4,\"children\":\"nope\"}".utf8))])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.reset()

        var builds = 0
        do {
            _ = try await CreatorPublisher(gateway: gateway).publish(serverRecord: record, context: context()) { _ in
                builds += 1
                return self.content(localStars: [self.childA: 5])
            }
            XCTFail("應該丟 noBaseline")
        } catch let error as CreatorPublishError {
            XCTAssertEqual(error, .noBaseline)
        }
        XCTAssertEqual(builds, 0)
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 0)
    }

    // MARK: - §7.3：換世代與寫新 generation 綁死

    /// `configGeneration` 只能從 `syncStateToWrite` 推出：要寫 generation 2 → 換一個新 epoch
    /// **而且**新的 extSyncState 在同一次寫入落地；下一輪記錄上已經是 generation 2 → keep。
    /// 呼叫端沒有辦法「只換 epoch、不寫 generation」——那會讓每一輪都換一個新 epoch，
    /// 全部事件永久停在 needsConfirmation（F17 的緩解反過來咬人）。
    func testRotationAlwaysLandsTheNewGenerationInTheSameWrite() async throws {
        let gateway = await seeded(serverStars: [childA: 5])      // 記錄上：generation 1、epoch ep-1
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let next = ExtSyncState(on: true, generation: 2, decidedAt: t0)

        var decisions: [FamilyRecordExtras.EpochDecision] = []
        let rotated = try await CreatorPublisher(gateway: gateway)
            .publish(serverRecord: record, context: context(syncState: next)) { state in
                decisions.append(state.epochDecision)
                return self.content(localStars: [self.childA: 5])
            }
        XCTAssertEqual(decisions, [.rotate(from: epoch, to: "ep-new", reason: .generationChanged)])
        XCTAssertEqual(rotated.epoch, "ep-new")
        XCTAssertEqual(rotated.extras.syncState?.generation, 2)
        let written = try await gateway.fetchFamilyRecord(name: familyName)
        let onServer = FamilyRecordExtras.decode(from: written).extras
        XCTAssertEqual(onServer.epoch, "ep-new")
        XCTAssertEqual(onServer.syncState?.generation, 2, "新 generation 和新 epoch 同一次寫入")

        // 同一個 context 再跑一輪：記錄上已經是 generation 2 → keep，不會每一輪換一個 epoch。
        let kept = try await CreatorPublisher(gateway: gateway)
            .publish(serverRecord: written, context: context(syncState: next)) { state in
                decisions.append(state.epochDecision)
                return self.content(localStars: [self.childA: 5])
            }
        XCTAssertEqual(decisions.last, .keep("ep-new"))
        XCTAssertEqual(kept.epoch, "ep-new")

        // 沒有要寫的狀態 ⇒ 不可能換世代（型別上沒有第二個入口）。
        XCTAssertNil(CreatorPublishContext(code: code, deviceIdentifier: "d").configGeneration)
        XCTAssertEqual(CreatorPublishContext(code: code, deviceIdentifier: "d", syncStateToWrite: next).configGeneration, 2)
    }

    // MARK: - 重入（F15）

    /// 重試之間家庭被離開／清除／刪掉：`build` 回 nil ＝ 這一輪停手，**第二次寫入不會發生**。
    func testFamilyGoneDuringTheRetryNeverSavesAgain() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.setConflicts(1)
        await gateway.reset()

        var builds = 0
        let publisher = CreatorPublisher(gateway: gateway)
        do {
            _ = try await publisher.publish(serverRecord: record, context: context()) { _ in
                builds += 1
                // 第二次＝衝突重試：這時家庭已經不在了（mayStillMerge 翻假）。
                return builds == 1 ? self.content(localStars: [self.childA: 5]) : nil
            }
            XCTFail("應該停手")
        } catch let error as CreatorPublishError {
            XCTAssertEqual(error, .stopped)
        }

        XCTAssertEqual(builds, 2)
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 1, "只有那一次失敗的嘗試，沒有第二次寫入")
    }

    // MARK: - §4.6：擴充欄位被舊版重建（F5）

    /// 1.16 在記錄不存在時新建了一筆 ＝ 只有四個欄位，ext* 全沒了。
    /// 用本機鏡像還原 A、已決定與全勤暫存器；名單全部退回 pending；換一個新的 extEpoch。
    func testExtrasLostToLegacyRebuildRestoresFromTheMirrorAndResetsTheRoster() async throws {
        let oldEvent = UUID()
        var mirrorApplied = AppliedStarEventSet()
        mirrorApplied.insert(oldEvent, firstSeenDay: ExtDay.day(for: t0))
        var mirrorRegister = DailyBonusRegister()
        mirrorRegister.set(DailyBonusRegister.Slot(amount: 3, opId: UUID(), at: at(-100)),
                           childId: childA, dayKey: StarEventLedger.dayKey(t0))
        // childB 正等家長決定刪除：dataJSON 早就沒有他，只有上一次寫出去的 extStarsWritten（鏡像裡）
        // 還記著他的 canonical 值（設計 §5.5）。
        let parkedEntry = StarsWrittenEntry(currentStars: 7, totalStarsEarned: 9, starsUpdatedAt: at(-200))
        let mirror = AppliedMirror(epoch: epoch, applied: mirrorApplied, register: mirrorRegister,
                                   starsWritten: [childA: StarsWrittenEntry(currentStars: 5, totalStarsEarned: 5,
                                                                            starsUpdatedAt: at(-600)),
                                                  childB: parkedEntry],
                                   savedAt: at(-10))
        XCTAssertTrue(store.saveMirror(mirror, code: code))
        XCTAssertEqual(store.loadMirror(code: code)?.starsWritten, mirror.starsWritten, "starsWritten 一起存檔、讀回")

        // 1.16 新建的記錄：只有四個 key。
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        let data = try JSONEncoder.snapshotEncoder.encode(snapshot(stars: [childA: 5], clock: at(-600)))
        await gateway.seedFamilyRecord(name: familyName, fields: [
            "familyCode": .string(code), "dataJSON": .data(data),
            "updatedAt": .date(at(-60)), "deviceName": .string("_legacy_iphone")
        ], creator: me)
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        var seen: CreatorServerState?
        let publisher = CreatorPublisher(gateway: gateway)
        let outcome = try await publisher.publish(
            serverRecord: record,
            context: context(mirror: store.loadMirror(code: code))
        ) { state in
            seen = state
            var content = self.content(localStars: [self.childA: 5])
            content.parkedChildIds = [self.childB]
            return content
        }

        let state = try XCTUnwrap(seen)
        XCTAssertTrue(state.extrasRebuilt)
        XCTAssertTrue(state.restoredFromMirror)
        XCTAssertEqual(state.epoch, "ep-new", "換一個新的 extEpoch")
        XCTAssertTrue(outcome.extras.applied.contains(oldEvent), "A 還原回來，舊事件不會再被套用一次")
        XCTAssertEqual(outcome.extras.dailyBonus.amount(childId: childA, dayKey: StarEventLedger.dayKey(t0)), 3,
                       "暫存器一起還原，同一天的 bonusset 才不會拿 0 當基準再加一次")
        XCTAssertEqual(outcome.extras.epoch, "ep-new")
        XCTAssertEqual(state.baseline.values[childB], parkedEntry.starsValue,
                       "parked 小孩的基準從鏡像的 starsWritten 補回 B（dataJSON 沒有他）")
        XCTAssertEqual(state.baseline.values[childA]?.currentStars, 5, "dataJSON 有的小孩以 dataJSON 為準")
        XCTAssertEqual(outcome.extras.starsWritten[childB], parkedEntry, "暫存跟著這一次寫入繼續帶")
        XCTAssertEqual(outcome.extras.starsWritten[childA]?.currentStars, 5)
    }

    /// 基準暫存的完整一圈（設計 §5.5；驗收複驗的 F2 第二層）：
    /// park 那一輪 dataJSON 還有 childA＝20、匯出快照沒有他 → `extStarsWritten` 留下 20；
    /// ［保留］那一輪 dataJSON 沒有他、他回到快照（本機 20）、事件 +5 → B[childA] ＝ 20、V ＝ 25，
    /// 而且 `baselineValues`（§4.8 的比對基準）也是 20，本機 20 才不會被判成無法解釋。
    func testParkedChildKeepsHisBaselineInExtStarsWrittenAndItSeedsTheNextRoundsB() async throws {
        let gateway = await seeded(serverStars: [childA: 20, childB: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        var parked = content(localStars: [childB: 5])      // 快照沒有 childA（等家長決定刪除）
        parked.parkedChildIds = [childA]
        let first = try await publish(gateway, record: record, content: parked)

        let savedFirst = try await savedSnapshot(gateway)
        XCTAssertNil(savedFirst.children.first { $0.id == childA }, "parked 的小孩不上傳")
        XCTAssertEqual(first.extras.starsWritten[childA]?.currentStars, 20, "B 裡的值留在 extStarsWritten")
        XCTAssertEqual(first.extras.starsWritten[childA]?.starsUpdatedAt, at(-600))
        XCTAssertEqual(first.extras.starsWritten[childB]?.currentStars, 5)

        let fresher = try await gateway.fetchFamilyRecord(name: familyName)
        XCTAssertNil(ServerBaseline(serverRecord: fresher)?.values[childA], "光看 dataJSON 已經沒有 childA")
        let second = try await publish(gateway, record: fresher,
                                       content: content(localStars: [childA: 20, childB: 5],
                                                        outbox: [award("asg:a:award", child: childA, delta: 5)]))

        XCTAssertEqual(second.baselineValues[childA]?.currentStars, 20, "B[childA] 從 extStarsWritten 補回")
        XCTAssertEqual(second.values[childA]?.currentStars, 25, "20 ＋ 5，不是 0 ＋ 5")
        XCTAssertEqual(second.plan.ownExpectedValues[childA]?.currentStars, 25, "§4.8 的比對對象也從 20 起算")
        let saved = try await savedSnapshot(gateway)
        XCTAssertEqual(saved.children.first { $0.id == childA }?.currentStars, 25)
        XCTAssertEqual(second.extras.starsWritten[childA]?.currentStars, 25, "回到快照後照快照重算")

        // 第三輪：沒有 parked、沒有事件 → B 直接是 dataJSON 的 25，暫存已經不需要。
        let third = try await publish(gateway, record: try await gateway.fetchFamilyRecord(name: familyName),
                                      content: content(localStars: [childA: 25, childB: 5]))
        XCTAssertEqual(third.baselineValues[childA]?.currentStars, 25)
        XCTAssertEqual(third.values[childA]?.currentStars, 25)
    }

    /// 1.17.3 3a（H4-4）：成員事件指向**已永久刪除**的小孩（快照沒有、profile 墓碑 91 天、沒有刪除紀錄、不 parked、
    /// 記錄上的 `extStarsWritten` 沒有他、沒有成員快照帶著他）→ planner 在同一次寫入裡記成略過：已決定含它們、A 不含、
    /// V 不變（其他小孩的事件照常套用）、`heldResolved` 計數。對照：墓碑只有 89 天、記錄上的暫存還有他、成員快照有他、
    /// 或（審查 P3-2）有一筆他的 held 事件是墓碑之後才記的 → 照舊 held、不結案。
    /// 指向 childB 的事件都記在刪除之前（100 天前），記錄的伺服器時間是 1 分鐘前（窗口內，所以是 held 不是 expired）。
    func testMemberEventsForAPermanentlyDeletedChildAreSkippedInTheSameWrite() async throws {
        func beforeDeletion(_ src: String, delta: Int, by author: String) -> StarEvent {
            StarEvent.general(src: src, child: childB, dCur: delta, dTot: delta, ep: epoch, by: author,
                              at: at(-100 * 86_400), now: t0)
        }
        let gone1 = DatedStarEvent(event: beforeDeletion("asg:gone:1", delta: 3, by: member), serverSeenAt: at(-60))
        let gone2 = DatedStarEvent(event: beforeDeletion("asg:gone:2", delta: 1, by: member), serverSeenAt: at(-60))
        let live = memberAward("asg:live", child: childA, delta: 2, seenAt: at(-60))
        let own = beforeDeletion("asg:own-gone", delta: 4, by: StarEvent.creatorAuthor)
        func round(tombstoneDays: Double, extra: [DatedStarEvent] = []) -> CreatorRoundContent {
            var round = content(localStars: [childA: 10], outbox: [own], memberEvents: [gone1, gone2, live] + extra)
            round.snapshot = round.snapshot.replacingTombstones([
                FamilySnapshotData.TombstoneSnap(id: childB, kind: Tombstone.Kind.profile.rawValue,
                                                 deletedAt: at(-tombstoneDays * 86_400))
            ])
            return round
        }

        let gateway = await seeded(serverStars: [childA: 10])
        let outcome = try await publish(gateway, record: try await gateway.fetchFamilyRecord(name: familyName),
                                        content: round(tombstoneDays: 91))
        XCTAssertEqual(Set(outcome.plan.result.heldForMissingChild.map(\.id)), [gone1.event.id, gone2.event.id, own.id],
                       "前置：三筆都 held（小孩不在快照）")
        XCTAssertEqual(outcome.extras.decided.decision(for: gone1.event.id), .skipped, "成員事件以略過結案")
        XCTAssertEqual(outcome.extras.decided.decision(for: gone2.event.id), .skipped)
        XCTAssertNil(outcome.extras.decided.decision(for: own.id), "建立者自己的事件不收（照舊走 outbox 90 天過期）")
        XCTAssertFalse(outcome.extras.applied.contains(gone1.event.id), "略過不進 A")
        XCTAssertFalse(outcome.extras.applied.contains(gone2.event.id))
        XCTAssertTrue(outcome.extras.applied.contains(live.event.id), "其他小孩的事件照常套用")
        XCTAssertEqual(outcome.values[childA]?.currentStars, 12, "V＝B＋其他小孩的 δ")
        XCTAssertNil(outcome.values[childB], "已刪除的小孩不在 V")
        XCTAssertEqual(outcome.plan.heldResolved, 2)
        let written = DecidedStarEventSet.unpack(await gateway.fields(of: familyName)[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue)
        XCTAssertEqual(written.decision(for: gone1.event.id), .skipped, "和 A 同一次條件寫入")

        // 對照一：墓碑 89 天 → 不結案。
        let young = await seeded(serverStars: [childA: 10])
        let notYet = try await publish(young, record: try await young.fetchFamilyRecord(name: familyName),
                                       content: round(tombstoneDays: 89))
        XCTAssertNil(notYet.extras.decided.decision(for: gone1.event.id), "墓碑未滿 90 天：照舊 held")
        XCTAssertEqual(notYet.plan.heldResolved, 0)

        // 對照二：記錄上的暫存還有他（另一台 park 中、或 vault 續帶中）→ 不結案。
        let stash = StarsWrittenEntry(currentStars: 7, totalStarsEarned: 7, starsUpdatedAt: at(-200))
        let carried = await seeded(serverStars: [childA: 10], extraFields: [
            FamilyRecordExtras.Key.starsWritten: starsWrittenField([childA: entry(10, clock: at(-600)), childB: stash])
        ])
        let stashed = try await publish(carried, record: try await carried.fetchFamilyRecord(name: familyName),
                                        content: round(tombstoneDays: 91))
        XCTAssertNil(stashed.extras.decided.decision(for: gone1.event.id), "extStarsWritten 有他：照舊 held")

        // 對照三：合併鏈上的成員快照有他 → 不結案。
        let busy = await seeded(serverStars: [childA: 10])
        var withMember = round(tombstoneDays: 91)
        withMember.memberSnapshotChildIds = [childB]
        let kept = try await publish(busy, record: try await busy.fetchFamilyRecord(name: familyName), content: withMember)
        XCTAssertNil(kept.extras.decided.decision(for: gone1.event.id), "成員快照有他：照舊 held")

        // 對照四（審查 P3-2）：成員按了［保留］、內容這一輪沒合併，但他之後記的一筆送上了記錄（`at` 晚於墓碑）→ 整個小孩不結案。
        let stillUsed = await seeded(serverStars: [childA: 10])
        let afterKeep = memberAward("adj:after-keep", child: childB, delta: 1, seenAt: at(-60))
        let late = try await publish(stillUsed, record: try await stillUsed.fetchFamilyRecord(name: familyName),
                                     content: round(tombstoneDays: 91, extra: [afterKeep]))
        XCTAssertTrue(late.plan.result.heldForMissingChild.contains { $0.id == afterKeep.event.id }, "前置：那一筆也 held")
        XCTAssertNil(late.extras.decided.decision(for: gone1.event.id), "刪除之後還有人替他記星星：照舊 held")
        XCTAssertNil(late.extras.decided.decision(for: afterKeep.event.id))
        XCTAssertEqual(late.plan.heldResolved, 0)
    }

    /// 暫存的來源限定 `ServerBaseline`：從沒進過 canonical 的 parked 小孩沒有東西可帶（不會寫本機值）。
    func testParkedChildUnknownToTheServerIsNotCarried() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        var parked = content(localStars: [childA: 5])
        parked.parkedChildIds = [childB]
        let outcome = try await publish(gateway, record: record, content: parked)
        XCTAssertNil(outcome.extras.starsWritten[childB])
        XCTAssertEqual(outcome.extras.starsWritten[childA]?.currentStars, 5)
    }

    /// 續帶（設計 §5.5；複驗 F2 的邊角）：記錄上既有 childB 的基準暫存（另一台建立者裝置 park 的），
    /// 這台從來沒有他——不在快照、不 parked、沒有鏡像可認 → 原樣續帶：值取 B（記錄上的），不進 dataJSON，
    /// `carriedForward` 記下他。步驟 7 把這個集合寫進鏡像；下一輪拿著這份鏡像**照樣續帶**——他在鏡像的
    /// `starsWritten` 裡，但被 `carriedForward` 排除，不會被當成「這台上一輪認得、現在沒有了＝刪掉了」。
    func testStashOfAChildThisDeviceNeverKnewIsCarriedForwardAndTheMirrorRemembersThat() async throws {
        let stash = StarsWrittenEntry(currentStars: 20, totalStarsEarned: 30, starsUpdatedAt: at(-200))
        // 6b：續帶只對「記錄上還有 profile 刪除紀錄」的小孩做（另一台 park 他時記的那一筆）。
        let gateway = await seeded(serverStars: [childA: 5], extras: extrasWithDeletionLog(of: childB), extraFields: [
            FamilyRecordExtras.Key.starsWritten: starsWrittenField([childA: entry(5, clock: at(-600)), childB: stash])
        ])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        XCTAssertNil(ServerBaseline(serverRecord: record)?.values[childB], "dataJSON 沒有 childB")

        // 第一輪：沒有鏡像（這台從沒發布過）。
        let first = try await publish(gateway, record: record, content: content(localStars: [childA: 5]))
        XCTAssertEqual(first.baselineValues[childB], stash.starsValue, "B 從 extStarsWritten 補回")
        XCTAssertEqual(first.extras.starsWritten[childB], stash, "不認得 → 續帶")
        XCTAssertEqual(first.plan.carriedForward, [childB])
        XCTAssertEqual(first.extras.starsWritten[childA]?.currentStars, 5)
        let saved = try await savedSnapshot(gateway)
        XCTAssertNil(saved.children.first { $0.id == childB }, "續帶不進 dataJSON")

        // 步驟 7：鏡像記下「這一筆是續帶的」。
        let world = try makeWorld()
        _ = CreatorPublishCommit.commit(first, children: world.profiles, context: world.context,
                                        store: store, outbox: outbox, defaults: defaults)
        let mirror = try XCTUnwrap(store.loadMirror(code: code))
        XCTAssertEqual(mirror.starsWritten[childB], stash)
        XCTAssertEqual(mirror.carriedForward, [childB])
        XCTAssertEqual(mirror.recognizedChildIds, [childA], "認得的只有快照裡的 childA")

        // 第二輪：拿著自己的鏡像，childB 仍然不算這台認得的 → 還是續帶。
        let fresher = try await gateway.fetchFamilyRecord(name: familyName)
        let second = try await CreatorPublisher(gateway: gateway)
            .publish(serverRecord: fresher, context: context(mirror: mirror)) { _ in
                self.content(localStars: [self.childA: 5])
            }
        XCTAssertEqual(second.extras.starsWritten[childB], stash, "第二輪照樣續帶")
        XCTAssertEqual(second.plan.carriedForward, [childB])
        XCTAssertEqual(second.baselineValues[childB], stash.starsValue)
    }

    /// 反向確認：鏡像說這台上一輪**認得** childB（在快照裡或這台 park 的），這一輪他既不在快照也沒
    /// parked ＝ 這台按了［刪除］→ 暫存丟掉、不續帶；B 這一輪仍然有他（丟的是寫出去的那一份，不是讀進來的）。
    /// 同一份鏡像、但他還 parked → 照 parked 那一半帶。1.17.2 6b：這一份記錄沒有刪除紀錄（續帶與「vault 在別台」
    /// 都是空的）所以照舊丟；刪除紀錄指向別台的 vault（刪除經私有庫鏡射過來）時改成續帶，見
    /// `testRecognizedChildGoneIsCarriedForwardOnlyWhenHisVaultIsOnAnotherDevice`。
    func testStashOfAChildThisDeviceRecognizedLastRoundIsDroppedOnceHeIsGone() async throws {
        let stash = StarsWrittenEntry(currentStars: 20, totalStarsEarned: 30, starsUpdatedAt: at(-200))
        let gateway = await seeded(serverStars: [childA: 5], extraFields: [
            FamilyRecordExtras.Key.starsWritten: starsWrittenField([childA: entry(5, clock: at(-600)), childB: stash])
        ])
        let recognizing = AppliedMirror(epoch: epoch,
                                        starsWritten: [childA: entry(5, clock: at(-600)), childB: stash],
                                        savedAt: at(-10))
        XCTAssertEqual(recognizing.recognizedChildIds, [childA, childB])

        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let gone = try await CreatorPublisher(gateway: gateway)
            .publish(serverRecord: record, context: context(mirror: recognizing)) { _ in
                self.content(localStars: [self.childA: 5])            // childB 不在快照、不 parked
            }
        XCTAssertEqual(gone.baselineValues[childB], stash.starsValue, "讀進來的 B 這一輪還有他")
        XCTAssertNil(gone.extras.starsWritten[childB], "認得、現在沒有了 → 丟")
        XCTAssertTrue(gone.plan.carriedForward.isEmpty)
        XCTAssertEqual(gone.extras.starsWritten[childA]?.currentStars, 5)

        // 同一份鏡像、childB 還 parked：parked 那一半帶，不算續帶。
        let again = await seeded(serverStars: [childA: 5], extras: extrasWithDeletionLog(of: childB), extraFields: [
            FamilyRecordExtras.Key.starsWritten: starsWrittenField([childA: entry(5, clock: at(-600)), childB: stash])
        ])
        let parkedRecord = try await again.fetchFamilyRecord(name: familyName)
        let kept = try await CreatorPublisher(gateway: again)
            .publish(serverRecord: parkedRecord, context: context(mirror: recognizing)) { _ in
                var content = self.content(localStars: [self.childA: 5])
                content.parkedChildIds = [self.childB]
                return content
            }
        XCTAssertEqual(kept.extras.starsWritten[childB], stash, "parked → 帶")
        XCTAssertTrue(kept.plan.carriedForward.isEmpty, "parked 帶的不算續帶")
    }

    /// 1.17.2 6b（`DESIGN_sync_followups.md` 第 3 節）：鏡像認得 childB、他這一輪不在快照也沒 parked、記錄上有他的暫存——
    /// 丟或續帶看記錄上那筆 profile 刪除紀錄的 `vaultRef` 指向誰。指向**別台**（或沒有 vaultRef）＝刪除是同一個 Apple ID 的
    /// 另一台做的、經私有庫鏡射過來：這台沒按［刪除］、也沒有 vault 撐 30 天 → 照「不認得」那條續帶（記成 carriedForward，
    /// 期限仍是紀錄的 30 天）。指向**這台**＝這台按了［刪除］或這台偵測到、而 vault 已過期 → 照舊丟。
    /// 修法前三種都丟（第一種與第三種是 6b 的缺口：另一台按［保留］寫回時 B 沒有他，(g) 中和成 0）。
    func testRecognizedChildGoneIsCarriedForwardOnlyWhenHisVaultIsOnAnotherDevice() async throws {
        let stash = StarsWrittenEntry(currentStars: 20, totalStarsEarned: 30, starsUpdatedAt: at(-200))
        let recognizing = AppliedMirror(epoch: epoch,
                                        starsWritten: [childA: entry(5, clock: at(-600)), childB: stash],
                                        savedAt: at(-10))
        XCTAssertEqual(recognizing.recognizedChildIds, [childA, childB], "前置：這台上一輪認得 childB")
        let cases: [(label: String, vaultRef: String?, carried: Bool)] = [
            ("vault 在別台", "other-device|20260922T000000Z-profile-\(childB.uuidString).json", true),
            ("vault 在這台", "_this_device|20260922T000000Z-profile-\(childB.uuidString).json", false),
            ("沒有 vaultRef", nil, true),
        ]
        for item in cases {
            var seed = FamilyRecordExtras()
            seed.deletionLog = [DeletionLogEntry(kind: "profile", entityId: childB.uuidString, deletedAt: at(-300),
                                                 title: "沛沛", publishedAt: at(-290), vaultRef: item.vaultRef)]
            let gateway = await seeded(serverStars: [childA: 5], extras: seed, extraFields: [
                FamilyRecordExtras.Key.starsWritten: starsWrittenField([childA: entry(5, clock: at(-600)), childB: stash])
            ])
            let record = try await gateway.fetchFamilyRecord(name: familyName)
            let outcome = try await CreatorPublisher(gateway: gateway)
                .publish(serverRecord: record, context: context(mirror: recognizing)) { _ in
                    self.content(localStars: [self.childA: 5])            // childB 不在快照、不 parked
                }
            XCTAssertEqual(outcome.baselineValues[childB], stash.starsValue, "\(item.label)：讀進來的 B 這一輪還有他")
            if item.carried {
                XCTAssertEqual(outcome.extras.starsWritten[childB], stash, "\(item.label)：刪除是別台做的 → 續帶")
                XCTAssertEqual(outcome.plan.carriedForward, [childB], "\(item.label)：記成續帶（下一輪鏡像不再算認得）")
            } else {
                XCTAssertNil(outcome.extras.starsWritten[childB], "\(item.label)：這台持有 vault、已過期 → 丟")
                XCTAssertTrue(outcome.plan.carriedForward.isEmpty, item.label)
            }
            XCTAssertEqual(outcome.extras.starsWritten[childA]?.currentStars, 5, item.label)
            let saved = try await savedSnapshot(gateway)
            XCTAssertNil(saved.children.first { $0.id == childB }, "\(item.label)：續帶不進 dataJSON")
        }
    }

    /// 6b：state-only 發布（開關還沒生效／已經不再生效那幾輪）用同一條規則——vault 在別台的小孩續帶，在這台的丟。
    func testStateOnlyPublishCarriesTheStashOfAChildWhoseVaultIsOnAnotherDevice() async throws {
        let stash = StarsWrittenEntry(currentStars: 20, totalStarsEarned: 30, starsUpdatedAt: at(-200))
        let recognizing = AppliedMirror(epoch: epoch,
                                        starsWritten: [childA: entry(5, clock: at(-600)), childB: stash],
                                        savedAt: at(-10))
        for (label, device, carried) in [("vault 在別台", "other-device", true), ("vault 在這台", "_this_device", false)] {
            var seed = FamilyRecordExtras()
            seed.deletionLog = [DeletionLogEntry(kind: "profile", entityId: childB.uuidString, deletedAt: at(-300),
                                                 title: "沛沛", publishedAt: at(-290),
                                                 vaultRef: DeletionVault.ref(device: device, fileName: "f.json"))]
            let gateway = await seeded(serverStars: [childA: 5], extras: seed, extraFields: [
                FamilyRecordExtras.Key.starsWritten: starsWrittenField([childA: entry(5, clock: at(-600)), childB: stash])
            ])
            let record = try await gateway.fetchFamilyRecord(name: familyName)
            let state = try CreatorServerState(record: record, context: context(mirror: recognizing))
            let upload = snapshot(stars: [childA: 5], clock: t0)
            let fields = CreatorStateOnlyPublish.fields(state: state,
                                                        dataJSON: try JSONEncoder.snapshotEncoder.encode(upload),
                                                        snapshot: upload, context: context(mirror: recognizing))
            let data = try XCTUnwrap(fields[FamilyRecordExtras.Key.starsWritten]?.dataValue)
            let written = try JSONDecoder.snapshotDecoder.decode([String: StarsWrittenEntry].self, from: data)
            if carried {
                XCTAssertEqual(written[childB.uuidString], stash, "\(label)：續帶")
            } else {
                XCTAssertNil(written[childB.uuidString], "\(label)：丟")
            }
        }
    }

    /// 6b 的判定（純函式）：只看 profile 紀錄；vaultRef 的裝置不是這台、沒有 vaultRef、或解不開 → 算「vault 在別台」。
    func testForeignVaultChildIdsReadTheDeviceOutOfTheVaultRef() {
        let childC = UUID(uuidString: "CCCCCCCC-0000-0000-0000-000000000003")!
        let childD = UUID(uuidString: "DDDDDDDD-0000-0000-0000-000000000004")!
        let template = UUID(uuidString: "7E7E7E7E-0000-0000-0000-000000000031")!
        let log = [
            DeletionLogEntry(kind: "profile", entityId: childA.uuidString, deletedAt: at(-10), vaultRef: "other-device|a.json"),
            DeletionLogEntry(kind: "profile", entityId: childB.uuidString, deletedAt: at(-10), vaultRef: "_this_device|b.json"),
            DeletionLogEntry(kind: "profile", entityId: childC.uuidString, deletedAt: at(-10)),
            DeletionLogEntry(kind: "profile", entityId: childD.uuidString, deletedAt: at(-10), vaultRef: "沒有分隔線"),
            DeletionLogEntry(kind: "template", entityId: template.uuidString, deletedAt: at(-10), vaultRef: "other-device|t.json"),
            DeletionLogEntry(kind: DeletionLogEntry.starsClampedKind, entityId: childB.uuidString, deletedAt: at(-10)),
        ]
        XCTAssertEqual(CreatorPublishPlanner.foreignVaultChildIds(in: log, device: "_this_device"), [childA, childC, childD])
        XCTAssertEqual(CreatorPublishPlanner.foreignVaultChildIds(in: log, device: "other-device"), [childB, childC, childD])
        XCTAssertTrue(CreatorPublishPlanner.foreignVaultChildIds(in: [], device: "_this_device").isEmpty)
    }

    /// 續帶的壽命（6b 設計 §5.4、P1）：記錄上有 childB 的暫存、這台不認得他，但記錄上**沒有**他的 profile
    /// 刪除紀錄（30 天後被修剪掉，或從來沒有）→ 不續帶、`carriedForward` 空。沒有這一條，所有認得 X 的
    /// 裝置都不再發布時，孤兒暫存會被別台永遠續帶。負向對照：上一支測試同一份記錄多了紀錄就續帶。
    func testStashWithoutADeletionLogEntryIsNotCarriedForward() async throws {
        let stash = StarsWrittenEntry(currentStars: 20, totalStarsEarned: 30, starsUpdatedAt: at(-200))
        var seed = FamilyRecordExtras()
        // 只有一筆**過期**的紀錄（31 天前）：planner 先修剪再算續帶 → 等於沒有。
        seed.deletionLog = [DeletionLogEntry(kind: "profile", entityId: childB.uuidString, deletedAt: at(-31 * 86_400),
                                             title: "沛沛", publishedAt: at(-31 * 86_400))]
        let gateway = await seeded(serverStars: [childA: 5], extras: seed, extraFields: [
            FamilyRecordExtras.Key.starsWritten: starsWrittenField([childA: entry(5, clock: at(-600)), childB: stash])
        ])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let outcome = try await publish(gateway, record: record, content: content(localStars: [childA: 5]))
        XCTAssertEqual(outcome.baselineValues[childB], stash.starsValue, "讀進來的 B 這一輪還有他")
        XCTAssertNil(outcome.extras.starsWritten[childB], "沒有（30 天內的）刪除紀錄 → 不續帶")
        XCTAssertTrue(outcome.plan.carriedForward.isEmpty)
        XCTAssertTrue(outcome.extras.deletionLog.isEmpty, "過期的紀錄被修剪掉")
        XCTAssertEqual(outcome.extras.starsWritten[childA]?.currentStars, 5)
        // 純函式層面：`carryable` 不含就不帶，含就帶。
        let baseline = try XCTUnwrap(ServerBaseline(serverRecord: record)).merging(recorded: [childB: stash])
        let without = CreatorPublishPlanner.starsWritten(of: snapshot(stars: [childA: 5], clock: t0), carrying: [],
                                                         recorded: [childB: stash], recognized: [], carryable: [],
                                                         from: baseline)
        XCTAssertNil(without.entries[childB])
        let with = CreatorPublishPlanner.starsWritten(of: snapshot(stars: [childA: 5], clock: t0), carrying: [],
                                                      recorded: [childB: stash], recognized: [], carryable: [childB],
                                                      from: baseline)
        XCTAssertEqual(with.entries[childB], stash)
        XCTAssertEqual(with.carriedForward, [childB])
    }

    /// 6b §6.4 的退路：到期時本機標記被重蓋成 now，家長之後按［刪除］的決定更新帶的鍵是重蓋後的時間，
    /// 記錄上那一筆摘要的鍵是成員原始的時間 → 同 (id, kind)、還沒決定、不晚於決定時標記的那一筆吃下
    /// 決定（不多一筆），而且這筆決定更新算「已發布」（step 7 清掉）。決定不能往**更新**的紀錄套
    /// （成員之後又刪一次的那筆不受影響）。
    func testDecisionUpdateWithARestampedKeyLandsOnTheOriginalEntry() async throws {
        let id = childB.uuidString
        let original = DeletionLogEntry(kind: "profile", entityId: id, deletedAt: at(-90_000), title: "沛沛",
                                        byMemberId: member, publishedAt: at(-89_000))
        let newer = DeletionLogEntry(kind: "profile", entityId: id, deletedAt: at(-10), title: "沛沛",
                                     byMemberId: member, publishedAt: at(-5))
        let restamped = DeletionLogEntry(kind: "profile", entityId: id, deletedAt: at(-3_600),
                                         title: "沛沛", decision: DeletionDecision.deleted.rawValue)

        let merged = CreatorPublishPlanner.mergeDeletionLog(existing: [original, newer], journal: [restamped], now: t0)
        XCTAssertEqual(merged.entries.count, 2, "決定更新不多一筆")
        XCTAssertEqual(merged.entries[0].decision, "deleted", "落在原始那一筆（deletedAt ≤ 決定時標記）")
        XCTAssertNil(merged.entries[1].decision, "更新的那一筆（成員又刪一次）不受影響")
        XCTAssertEqual(merged.absorbed[restamped.key], original.key)
        // 沒有可吃下的（都已決定）→ 當成新的一筆。
        var decided = original
        decided.decision = "kept"
        let fresh = CreatorPublishPlanner.mergeDeletionLog(existing: [decided], journal: [restamped], now: t0)
        XCTAssertEqual(fresh.entries.count, 2)
        XCTAssertEqual(fresh.entries[1].deletedAt, at(-3_600))
        XCTAssertEqual(fresh.absorbed[restamped.key], restamped.key)
        // 沒有決定的 journal 項目不走退路（不同時間＝不同筆）。
        let plain = DeletionLogEntry(kind: "profile", entityId: id, deletedAt: at(-3_600), title: "沛沛")
        XCTAssertEqual(CreatorPublishPlanner.mergedDeletionLog(existing: [original], journal: [plain], now: t0).count, 2)

        // 走整條 plan：記錄上有原始那一筆、journal 帶重蓋鍵的決定更新 → 寫出去仍是一筆、決定套上、算已發布。
        var seed = FamilyRecordExtras()
        seed.deletionLog = [original]
        let gateway = await seeded(serverStars: [childA: 5], extras: seed)
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        var round = content(localStars: [childA: 5])
        round.journal = [restamped]
        let outcome = try await publish(gateway, record: record, content: round)
        XCTAssertEqual(outcome.extras.deletionLog.count, 1)
        XCTAssertEqual(outcome.extras.deletionLog.first?.decision, "deleted")
        XCTAssertEqual(outcome.extras.deletionLog.first?.deletedAt, at(-90_000), "鍵仍是成員原始的時間")
        XCTAssertEqual(outcome.plan.publishedJournalEntries.map(\.key), [restamped.key], "決定更新算已發布 → step 7 清掉")
    }

    /// 名單在 §4.6 之後全部退回 pending（成員要重新被核准）。
    func testExtrasRebuildResetsEveryMemberToPending() async throws {
        let roster = FamilyRosterPayload(members: [rosterMember(member, status: MemberRosterStatus.active)])
        // 記錄上有 roster 與 dataJSON，但沒有 extEpoch＝ext 被重建過的樣子。
        var extras = FamilyRecordExtras()
        extras.roster = roster
        let gateway = await seeded(serverStars: [childA: 5], extras: extras, includeEpoch: false)
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        var seen: CreatorServerState?
        let publisher = CreatorPublisher(gateway: gateway)
        let outcome = try await publisher.publish(serverRecord: record, context: context()) { state in
            seen = state
            return self.content(localStars: [self.childA: 5])
        }

        XCTAssertEqual(seen?.membersResetToPending, 1)
        XCTAssertEqual(outcome.plan.roster.member(memberId: member)?.status, MemberRosterStatus.pending)
        XCTAssertNil(outcome.plan.roster.member(memberId: member)?.absorbedTag)
    }

    /// 鏡像的 epoch 和伺服器目前的 epoch 不同（中間換過世代）→ 只還原 A 與已決定，
    /// **不還原暫存器**（跨世代的全勤目標值沒有意義）。6a 唯一的呼叫點傳的是 nil，
    /// 所以這一條用純函式直接測。
    func testMirrorFromAnotherEpochDoesNotRestoreTheBonusRegister() throws {
        let id = UUID()
        var applied = AppliedStarEventSet()
        applied.insert(id, firstSeenDay: 1)
        var register = DailyBonusRegister()
        register.set(DailyBonusRegister.Slot(amount: 5, opId: UUID(), at: t0),
                     childId: childA, dayKey: "20260921")
        let entry = StarsWrittenEntry(currentStars: 7, totalStarsEarned: 9, starsUpdatedAt: t0)
        let mirror = AppliedMirror(epoch: "ep-0", applied: applied, register: register,
                                   starsWritten: [childB: entry], savedAt: t0)

        let sameEpoch = mirror.restored(into: FamilyRecordExtras(), serverEpoch: nil)
        XCTAssertTrue(sameEpoch.applied.contains(id))
        XCTAssertEqual(sameEpoch.dailyBonus.amount(childId: childA, dayKey: "20260921"), 5)
        XCTAssertEqual(sameEpoch.starsWritten[childB], entry)

        let otherEpoch = mirror.restored(into: FamilyRecordExtras(), serverEpoch: "ep-9")
        XCTAssertTrue(otherEpoch.applied.contains(id), "A 照還原")
        XCTAssertEqual(otherEpoch.dailyBonus.amount(childId: childA, dayKey: "20260921"), 0, "暫存器不還原")
        XCTAssertEqual(otherEpoch.starsWritten[childB], entry, "星星基準不是事件記帳，不看 epoch 照還原")

        // 記錄上已經有的小孩不被鏡像蓋掉（只補沒有的）。
        var existing = FamilyRecordExtras()
        existing.starsWritten = [childB: StarsWrittenEntry(currentStars: 1, totalStarsEarned: 1, starsUpdatedAt: t0)]
        XCTAssertEqual(mirror.restored(into: existing, serverEpoch: nil).starsWritten[childB]?.currentStars, 1)
    }

    /// 鏡像檔的兩個新欄位都是 optional：`starsWritten`（8810ce3）與 `carriedForward`（續帶）。
    /// 先確認新格式存讀互為反函式，再把兩個欄位從檔案裡拿掉模擬舊版寫的檔——照樣解得開，兩者為空、
    /// `recognizedChildIds` 為空（舊檔沒有續帶的概念，什麼都不算認得＝什麼都不會被丟）。
    func testMirrorFileWithoutStarsWrittenOrCarriedForwardStillLoads() throws {
        let id = UUID()
        var applied = AppliedStarEventSet()
        applied.insert(id, firstSeenDay: 1)
        let mirror = AppliedMirror(epoch: epoch, applied: applied,
                                   starsWritten: [childA: entry(7, clock: at(-600)), childB: entry(9, clock: at(-300))],
                                   carriedForward: [childB], savedAt: t0)
        XCTAssertTrue(store.saveMirror(mirror, code: code))
        XCTAssertEqual(store.loadMirror(code: code), mirror, "新格式：存讀互為反函式（含 carriedForward）")
        XCTAssertEqual(store.loadMirror(code: code)?.recognizedChildIds, [childA])

        // 舊版寫的檔：mirror 物件裡沒有這兩個 key。
        let url = store.fileURL(code: code)
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var stored = try XCTUnwrap(file["mirror"] as? [String: Any])
        XCTAssertNotNil(stored.removeValue(forKey: "starsWritten"))
        XCTAssertNotNil(stored.removeValue(forKey: "carriedForward"))
        file["mirror"] = stored
        try JSONSerialization.data(withJSONObject: file).write(to: url)

        let legacy = try XCTUnwrap(store.loadMirror(code: code), "舊格式照樣解得開")
        XCTAssertEqual(legacy.epoch, epoch)
        XCTAssertTrue(legacy.applied.contains(id), "A 還在")
        XCTAssertTrue(legacy.starsWritten.isEmpty)
        XCTAssertTrue(legacy.carriedForward.isEmpty)
        XCTAssertTrue(legacy.recognizedChildIds.isEmpty)
    }

    // MARK: - 1.17.3（審查 P3-2，F6）：`<code>.creator.json` 的 `pins` 區塊

    /// 存讀互為反函式（記憶的 id 打包成 16 B 一筆）；空狀態＝沒有這個區塊。
    func testPinStateRoundTripsThroughTheCreatorFile() {
        XCTAssertTrue(store.loadPins(code: code).isEmpty, "沒有檔＝空狀態")
        let ids: Set<UUID> = [UUID(), UUID(), UUID()]
        let pins = PinState(lastAttemptedAt: ["m1": at(-60), "m2": at(-120)],
                            memory: ["m1": PinState.Memory(ids: ids, readAt: at(-60)),
                                     "m3": PinState.Memory(ids: [], readAt: at(-30))],
                            firstMissedAt: ["m2": at(-86_400)])
        XCTAssertTrue(store.savePins(pins, code: code))
        XCTAssertEqual(store.loadPins(code: code), pins)
        XCTAssertTrue(store.savePins(PinState(), code: code))
        XCTAssertTrue(store.loadPins(code: code).isEmpty)
    }

    /// 1.17.2 留下的檔（沒有 `pins`）照樣解得開：鏡像與決定都在、保留狀態是空的；寫了 `pins` 之後舊欄位不受影響。
    func testCreatorFileWithoutPinsStillLoads() throws {
        let mirror = AppliedMirror(epoch: epoch, savedAt: t0)
        XCTAssertTrue(store.saveMirror(mirror, code: code))
        XCTAssertTrue(store.recordDecision([childA], decision: .skipped, code: code, epoch: epoch))
        let url = store.fileURL(code: code)
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertNil(file["pins"], "前置：舊格式沒有 pins")

        XCTAssertTrue(store.loadPins(code: code).isEmpty)
        XCTAssertEqual(store.loadMirror(code: code), mirror)
        XCTAssertTrue(store.savePins(PinState(firstMissedAt: ["m1": t0]), code: code))
        XCTAssertEqual(store.loadMirror(code: code), mirror, "寫 pins 不動鏡像")
        XCTAssertEqual(store.loadApprovals(code: code, epoch: epoch).skipped, [childA], "寫 pins 不動家長的決定")
    }

    /// `saveMirror`／`recordDecision`／`clearApprovals` 都是讀-改-寫整個檔，不會把 `pins` 洗掉；`clear(code:)` 整檔刪。
    func testMirrorAndApprovalWritesKeepThePinState() {
        let pins = PinState(lastAttemptedAt: ["m1": at(-60)],
                            memory: ["m1": PinState.Memory(ids: [UUID()], readAt: at(-60))],
                            firstMissedAt: ["m2": at(-120)])
        XCTAssertTrue(store.savePins(pins, code: code))
        XCTAssertTrue(store.saveMirror(AppliedMirror(epoch: epoch, savedAt: t0), code: code))
        XCTAssertEqual(store.loadPins(code: code), pins, "saveMirror 之後還在")
        XCTAssertTrue(store.recordDecision([childA, childB], decision: .applied, code: code, epoch: epoch))
        XCTAssertEqual(store.loadPins(code: code), pins, "recordDecision 之後還在")
        XCTAssertTrue(store.clearApprovals([childA], code: code, epoch: epoch))
        XCTAssertEqual(store.loadPins(code: code), pins, "clearApprovals 之後還在")
        store.clear(code: code)
        XCTAssertTrue(store.loadPins(code: code).isEmpty, "clear：整檔刪")
        XCTAssertNil(store.loadMirror(code: code))
    }

    // MARK: - §4.7：偵測舊版寫入者覆寫星星

    /// 1.16 寫回 dataJSON（只有四個 key，ext 留著）→ `SHA256(dataJSON) != extDataHash`，
    /// 再逐一比對 `extStarsWritten`：值不同的小孩就是被舊版改過的（卡片在 PR7）。
    func testLegacyWriteBackKeepsExtAndIsDetectedAsAStarOverwrite() async throws {
        let gateway = await seeded(serverStars: [childA: 42])
        // 1.16 那台改了星星並用最後寫入者勝寫回：只設四個欄位。
        let legacyData = try JSONEncoder.snapshotEncoder.encode(snapshot(stars: [childA: 37], clock: at(-30)))
        try await gateway.saveOverwritingFamilyRecord(name: familyName, fields: [
            "familyCode": .string(code), "dataJSON": .data(legacyData),
            "updatedAt": .date(at(-20)), "deviceName": .string("_legacy_iphone")
        ])
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        // 混版本矩陣（§8）：ext* 還在。
        XCTAssertEqual(record.ext[FamilyRecordExtras.Key.epoch]?.stringValue, epoch)

        var seen: CreatorServerState?
        let publisher = CreatorPublisher(gateway: gateway)
        _ = try await publisher.publish(serverRecord: record, context: context()) { state in
            seen = state
            return self.content(localStars: [self.childA: 37])
        }

        let overwrite = try XCTUnwrap(seen?.legacyOverwrite)
        XCTAssertEqual(overwrite.deviceName, "_legacy_iphone")
        XCTAssertEqual(overwrite.children.count, 1)
        XCTAssertEqual(overwrite.children.first?.recorded.currentStars, 42, "1.17 上次寫出去的")
        XCTAssertEqual(overwrite.children.first?.current.currentStars, 37, "舊版現在寫的")
        XCTAssertEqual(seen?.epoch, epoch, "ext 還在，不換 epoch")
    }

    /// §4.7 與 §5.5 共用 `extStarsWritten` 之後唯一的護欄：1.16 寫回時 ext 帶著 parked childB 的基準暫存
    /// （dataJSON 沒有他）→ 逐一比對只看 dataJSON 有的小孩，`children` 只有真的被改的 childA、
    /// **不含 childB**（他不是「星星被改」，是等家長決定刪除）；暫存照樣補進 B、照樣續留在這一輪的寫入。
    func testLegacyWriteBackDoesNotReportAParkedStashAsAnOverwrite() async throws {
        let stash = StarsWrittenEntry(currentStars: 20, totalStarsEarned: 30, starsUpdatedAt: at(-200))
        let gateway = await seeded(serverStars: [childA: 42], extraFields: [
            FamilyRecordExtras.Key.starsWritten: starsWrittenField([childA: entry(42, clock: at(-600)), childB: stash])
        ])
        let legacyData = try JSONEncoder.snapshotEncoder.encode(snapshot(stars: [childA: 37], clock: at(-30)))
        try await gateway.saveOverwritingFamilyRecord(name: familyName, fields: [
            "familyCode": .string(code), "dataJSON": .data(legacyData),
            "updatedAt": .date(at(-20)), "deviceName": .string("_legacy_iphone")
        ])
        let record = try await gateway.fetchFamilyRecord(name: familyName)

        var seen: CreatorServerState?
        let outcome = try await CreatorPublisher(gateway: gateway)
            .publish(serverRecord: record, context: context()) { state in
                seen = state
                var content = self.content(localStars: [self.childA: 37])
                content.parkedChildIds = [self.childB]
                return content
            }

        let state = try XCTUnwrap(seen)
        let overwrite = try XCTUnwrap(state.legacyOverwrite, "雜湊對不起來 → 是舊版寫的")
        XCTAssertEqual(overwrite.children.map(\.childId), [childA], "只有 dataJSON 有、值又不同的小孩")
        XCTAssertEqual(overwrite.children.first?.recorded.currentStars, 42)
        XCTAssertEqual(overwrite.children.first?.current.currentStars, 37)
        XCTAssertEqual(state.baseline.values[childB], stash.starsValue, "暫存照樣補進 B")
        XCTAssertEqual(outcome.extras.starsWritten[childB], stash, "parked → 這一輪照樣帶")
        XCTAssertEqual(outcome.extras.starsWritten[childA]?.currentStars, 37, "dataJSON 有的照快照重算")
    }

    /// 上一次寫 dataJSON 的就是 1.17（雜湊對得起來）→ 不誤報。
    func testNoLegacyDetectionWhenTheHashMatches() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        var seen: CreatorServerState?
        let publisher = CreatorPublisher(gateway: gateway)
        _ = try await publisher.publish(serverRecord: record, context: context()) { state in
            seen = state
            return self.content(localStars: [self.childA: 5])
        }
        XCTAssertNil(seen?.legacyOverwrite)
    }

    /// 這一輪寫出去的 `extDataHash`／`extStarsWritten` 要對得上剛寫出去的 dataJSON，
    /// 否則下一輪會把自己誤判成舊版覆寫（§4.7）。
    func testWrittenHashAndStarsMatchTheUploadedSnapshot() async throws {
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 5],
                                                         outbox: [award("asg:a:award", child: childA, delta: 5)]))

        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        XCTAssertEqual(fields[FamilyRecordExtras.Key.dataHash]?.stringValue,
                       FamilyRecordExtras.hash(ofDataJSON: data))
        XCTAssertEqual(outcome.extras.starsWritten[childA]?.currentStars, 10)
        XCTAssertEqual(outcome.extras.starsWritten[childA]?.starsUpdatedAt,
                       outcome.values[childA]?.starsUpdatedAt)
    }

    // MARK: - §2.3：整筆大小

    /// 大小算的是**整筆記錄**（dataJSON ＋ 全部 ext 欄位），不是只算 dataJSON（§2.3、F13）。
    func testByteCountCoversTheWholeRecordAndTheLadderShrinksInOrder() {
        let fields: [String: FamilyFieldValue] = [
            "dataJSON": .data(Data(count: 1_000)),
            FamilyRecordExtras.Key.appliedStarEvents: .data(Data(count: 500)),
            FamilyRecordExtras.Key.epoch: .string("ep-1"),
            "updatedAt": .date(t0)
        ]
        let count = CreatorPublishPlanner.byteCount(of: fields)
        XCTAssertGreaterThan(count, 1_500, "ext 欄位也要算進去")

        XCTAssertEqual(FamilyRecordBudget.ladder.count, 4)
        XCTAssertEqual(FamilyRecordBudget.ladder.map(\.deletionLogRetentionDays), [30, 14, 14, 14])
        XCTAssertEqual(FamilyRecordBudget.ladder.map(\.retentionDays), [120, 120, 90, 90])
        XCTAssertEqual(FamilyRecordBudget.ladder.map(\.stopAbsorbing), [false, false, false, true])
        // 接受窗口永遠是保留期 − 30（I3 的安全邊界，兩者一起縮）。
        XCTAssertEqual(AppliedStarEventSet.acceptanceWindowDays(retentionDays: 90), 60)
    }

    // MARK: - PR7 驗收必修 1：§4.8 出處（建立者路線，寫入點 (b)）

    /// 本機值本來就等於 V（這一輪不用改寫）也記成出處——建立者版的「值相同也記」。
    /// 之後這台自己的事件在淨變動 0 的一輪被套用、本機寫回又沒發生（例如被殺掉），
    /// 下一輪本機值仍然等於出處，才能直接採用 V、不留旗標。
    ///
    /// 負向對照（驗收時手動跑）：把 `applyStarsToLocalStore` 裡「值相同也記」拿掉 → 必翻紅。
    func testCreatorRecordsProvenanceEvenWhenNothingIsRewritten() async throws {
        let world = try makeWorld()
        let child = try XCTUnwrap(world.profiles.first)
        child.currentStars = 5
        child.totalStarsEarned = 5
        child.starsUpdatedAt = at(-600)
        try world.context.save()

        let gateway = await seeded(serverStars: [child.id: 5], clock: at(-600))
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let outcome = try await publish(gateway, record: record, content: content(localStars: [child.id: 5]))
        let report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                                 store: store, outbox: outbox, defaults: defaults)

        XCTAssertEqual(report.starsWritten, 0, "前置：本機值就是 V，不用改寫")
        XCTAssertEqual(SelfWrittenStars.load(code: code, in: defaults)[child.id], StarsValue(of: child),
                       "沒改寫也記成出處（交代得出來的值）")
    }

    /// 發布的 await 期間家長又在這台加了 3 顆（事件已 committed，但不在這一輪算 V 的候選裡）：
    /// 本機值＝出處也**不能**直接採用 V——V 不含這一筆，採用了就是把剛加的星星退回去。
    /// 這一輪照 PR6a 的規則記旗標不覆蓋，下一輪事件算進來就解開。
    ///
    /// 負向對照（驗收時手動跑）：把 `lateOwnChildIds` 的判斷拿掉 → 必翻紅（本機被退回 5）。
    func testOwnEventRecordedDuringThePublishIsNotRolledBackBySelfHeal() async throws {
        let world = try makeWorld()
        let child = try XCTUnwrap(world.profiles.first)
        child.currentStars = 8
        child.totalStarsEarned = 8
        child.starsUpdatedAt = at(60)            // 發布途中按的：比 canonical 新
        try world.context.save()
        // 出處跟著這一筆寫入累加過（寫入點 (d)）：本機值＝出處。
        SelfWrittenStars.record([child.id: StarsValue(of: child)], code: code, in: defaults)

        let gateway = await seeded(serverStars: [child.id: 5], clock: at(-600))
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        // 這一輪的候選（建構快照那一刻的 outbox）沒有它……
        let outcome = try await publish(gateway, record: record, content: content(localStars: [child.id: 5]))
        // ……但它在 commit 之前已經進了 outbox（committed）。
        let late = award("adj:late", child: child.id, delta: 3)
        try outbox.appendPending(late, code: code, epoch: epoch)
        try outbox.commit(ids: [late.id], code: code)

        let report = CreatorPublishCommit.commit(outcome, children: world.profiles, context: world.context,
                                                 store: store, outbox: outbox, defaults: defaults)

        XCTAssertEqual(child.currentStars, 8, "不能把剛加的 3 顆退回去")
        XCTAssertEqual(report.unexplained, [child.id], "這一輪照 PR6a 的規則記旗標不覆蓋")
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [late.id], "事件留著，下一輪套用")
    }

    // MARK: - 原始碼比對（把兩條結構性保證釘住）

    /// 1. `saveFamilyRecord` 在建立者發布路徑上**只有一個呼叫點**（I2：一次條件寫入）。
    /// 2. `ServerBaseline`／`CreatorServerState` 在**重試迴圈裡面**建立（F1 風險第 1 名）。
    /// 3. 本機星星的寫回只吃 `CreatorPublishOutcome`（先寫成功再改本機）。
    func testPublisherKeepsTheStructuralGuarantees() throws {
        let text = try source("KidHabitTracker/Services/FamilyCloud/CreatorPublisher.swift")
        XCTAssertEqual(text.components(separatedBy: "gateway.saveFamilyRecord").count - 1, 1,
                       "整條發布路徑只能有一個 saveFamilyRecord")
        let loop = try XCTUnwrap(text.range(of: "while true {"))
        let save = try XCTUnwrap(text.range(of: "gateway.saveFamilyRecord"))
        let state = try XCTUnwrap(text.range(of: "CreatorServerState(record: record"))
        XCTAssertTrue(loop.upperBound < state.lowerBound && state.lowerBound < save.lowerBound,
                      "B 必須在重試迴圈裡、條件寫入之前重建")
        XCTAssertTrue(text.contains("fileprivate init(plan:"),
                      "outcome 的 init 不能開放：它是「寫入成功」的唯一憑證")
        XCTAssertTrue(text.contains("_ outcome: CreatorPublishOutcome"),
                      "本機星星的寫回只能吃 outcome")
        XCTAssertTrue(text.contains("expected: ownExpected)"),
                      "§4.8 的比對對象是 ownExpectedValues（B ＋ 自己的事件），不是 V")

        // 4. 版本探測在解碼 canonical 之前（照 1.16：synthesized Codable 會把不認識的欄位靜默丟掉）。
        let planner = try source("KidHabitTracker/Services/FamilyCloud/CreatorPublishPlanner.swift")
        let probe = try XCTUnwrap(planner.range(of: "SnapshotVersionProbe.isFromNewerApp(data)"))
        let decode = try XCTUnwrap(planner.range(of: "ServerDecodedSnapshot(serverRecord: record)"))
        XCTAssertLessThan(probe.lowerBound, decode.lowerBound, "版本探測一定在解碼 canonical 之前")
        // 5. 換世代的依據只能從 syncStateToWrite 推出（沒有獨立的 configGeneration 欄位）。
        XCTAssertTrue(planner.contains("var configGeneration: Int64? { syncStateToWrite?.generation }"))
        XCTAssertFalse(planner.contains("self.configGeneration ="), "configGeneration 不能是可以單獨設定的欄位")
    }

    // MARK: - 工具

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func context(mirror: AppliedMirror? = nil,
                         syncState: ExtSyncState? = nil) -> CreatorPublishContext {
        CreatorPublishContext(code: code, deviceIdentifier: "_this_device",
                              writer: "1.17.0(3)|_this_device", now: t0,
                              calendar: .current,
                              syncStateToWrite: syncState, mirror: mirror,
                              newEpoch: { "ep-new" })
    }

    /// `localStars`／`me` 來自合併關卡的 `Context`；`knownChildIds` 由 `CreatorRoundContent` 從
    /// 匯出快照推出（這裡的快照用同一份 `localStars` 建，所以兩者一致——只有真的把小孩從快照
    /// 拿掉，例如等家長決定刪除，兩者才會不同）。`memberEvents` 是成員記錄帶來的候選事件
    /// （`serverSeenAt`＝成員記錄的 modificationDate）。
    private func content(localStars: [UUID: Int],
                         outbox events: [StarEvent] = [],
                         memberEvents: [DatedStarEvent] = [],
                         familyName: String = "測試家庭") -> CreatorRoundContent {
        let gate = MemberMergeGate.Context(
            code: code, me: me, epoch: epoch, now: t0,
            localStars: localStars.mapValues {
                StarsValue(currentStars: $0, totalStarsEarned: $0, starsUpdatedAt: t0)
            })
        return CreatorRoundContent(snapshot: snapshot(stars: localStars, clock: t0, familyName: familyName),
                                   gate: gate,
                                   memberCandidates: memberEvents,
                                   creatorOutbox: events)
    }

    private func publish(_ gateway: FakeFamilyCloudGateway,
                         record: FamilyRecordDTO,
                         content: CreatorRoundContent) async throws -> CreatorPublishOutcome {
        try await CreatorPublisher(gateway: gateway)
            .publish(serverRecord: record, context: context()) { _ in content }
    }

    /// 記錄上有這個小孩的 profile 刪除紀錄（另一台 park 他時記的）：續帶的前提（6b P1）。
    private func extrasWithDeletionLog(of childId: UUID) -> FamilyRecordExtras {
        var extras = FamilyRecordExtras()
        extras.deletionLog = [DeletionLogEntry(kind: "profile", entityId: childId.uuidString, deletedAt: at(-300),
                                               title: "沛沛", byMemberId: member, publishedAt: at(-290))]
        return extras
    }

    private func entry(_ stars: Int, clock: Date) -> StarsWrittenEntry {
        StarsWrittenEntry(currentStars: stars, totalStarsEarned: stars, starsUpdatedAt: clock)
    }

    /// 記錄上的 `extStarsWritten` 欄位，照產品碼的編碼器編（`seeded` 的 `extraFields` 用：可以塞
    /// dataJSON 沒有的小孩，模擬別台留下的基準暫存）。
    private func starsWrittenField(_ entries: [UUID: StarsWrittenEntry]) -> FamilyFieldValue {
        var extras = FamilyRecordExtras()
        extras.starsWritten = entries
        return extras.encodedFields()[FamilyRecordExtras.Key.starsWritten] ?? .data(Data())
    }

    private func award(_ src: String, child: UUID, delta: Int, ep: String? = nil) -> StarEvent {
        StarEvent.general(src: src, child: child, dCur: delta, dTot: max(delta, 0),
                          ep: ep ?? epoch, by: StarEvent.creatorAuthor, at: t0, now: t0)
    }

    /// 建立者在這台兌換（`rdm:<id>:spend`，只動 currentStars）。
    private func spendEvent(child: UUID, cost: Int, ep: String? = nil, redemption: UUID = UUID()) -> StarEvent {
        StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption), child: child,
                          dCur: -cost, dTot: 0, ep: ep ?? epoch, by: StarEvent.creatorAuthor, at: t0, now: t0)
    }

    /// 建立者在這台拒絕兌換（`rdm:<id>:refund`，只動 currentStars）。
    private func refundEvent(child: UUID, cost: Int, ep: String? = nil, redemption: UUID) -> StarEvent {
        StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: redemption), child: child,
                          dCur: cost, dTot: 0, ep: ep ?? epoch, by: StarEvent.creatorAuthor, at: t0, now: t0)
    }

    /// 這一筆伺服器記錄算出來的 `CreatorServerState`（B、A、已決定、暫存器、epoch 都取自它）。
    private func serverState(_ gateway: FakeFamilyCloudGateway) async throws -> CreatorServerState {
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        return try CreatorServerState(record: record, context: context())
    }

    /// 1.16 那一段要上傳的快照：每個小孩的 (currentStars, totalStarsEarned) 分開給（兌換、退回只動前者）。
    private func uploadSnapshot(_ values: [UUID: (Int, Int)]) -> FamilySnapshotData {
        let base = snapshot(stars: values.mapValues(\.0), clock: t0)
        return CreatorPublishPlanner.overwritingStars(base, with: values.mapValues {
            StarsValue(currentStars: $0.0, totalStarsEarned: $0.1, starsUpdatedAt: t0)
        })
    }

    /// 成員記錄帶來的事件：作者是成員，`serverSeenAt` 是成員記錄的 modificationDate（§4.4 I3）。
    private func memberAward(_ src: String, child: UUID, delta: Int, seenAt: Date) -> DatedStarEvent {
        DatedStarEvent(event: StarEvent.general(src: src, child: child, dCur: delta, dTot: max(delta, 0),
                                                ep: epoch, by: member, at: seenAt, now: seenAt),
                       serverSeenAt: seenAt)
    }

    /// 「比這台新的 App」寫出的 dataJSON：`version` 比 `FamilySnapshotData.currentVersion` 大。
    private func newerSnapshotData(version: Int) throws -> Data {
        try JSONEncoder.snapshotEncoder.encode(snapshot(stars: [childA: 5], clock: t0, version: version))
    }

    private func rosterMember(_ memberId: String, status: String) -> FamilyRosterPayload.Member {
        FamilyRosterPayload.Member(memberId: memberId, recordName: "family-\(code)-m-\(memberId)",
                                   status: status, firstSeenAt: at(-86_400))
    }

    private func snapshot(stars: [UUID: Int], clock: Date?, familyName: String = "測試家庭",
                          version: Int = 4) -> FamilySnapshotData {
        let children = stars.sorted { ExtBinary.less($0.key, $1.key) }.map { id, value in
            FamilySnapshotData.ChildSnap(
                id: id, name: "小孩", avatarName: "bear",
                currentStars: value, totalStarsEarned: value,
                currentStreak: 0, longestStreak: 0, assignments: [],
                updatedAt: clock, streakUpdatedAt: clock, starsUpdatedAt: clock,
                lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
                bonusHistory: nil, birthDate: nil, gender: nil, growthRecords: nil)
        }
        return FamilySnapshotData(
            version: version, exportedAt: t0, familyName: familyName,
            levelDefinitions: [], taskTemplates: [], rewards: [], children: children,
            tombstones: nil, instances: nil, redemptions: nil, achievements: nil, penalties: nil,
            penaltyCapEnabled: true, penaltyCap: 5, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil,
            travelOwnerRecordName: nil)
    }

    /// 伺服器上那一筆 `family-<code>`：dataJSON ＋ 一組對得起來的 ext（`extDataHash`
    /// 和 `extStarsWritten` 都照這一份 dataJSON 算，§4.7 才不會誤報）。
    private func seeded(serverStars: [UUID: Int],
                        clock: Date? = nil,
                        applied: AppliedStarEventSet = AppliedStarEventSet(),
                        register: DailyBonusRegister = DailyBonusRegister(),
                        roster: FamilyRosterPayload? = nil,
                        extras seed: FamilyRecordExtras? = nil,
                        includeEpoch: Bool = true,
                        extraFields: [String: FamilyFieldValue] = [:]) async -> FakeFamilyCloudGateway {
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        let exported = snapshot(stars: serverStars, clock: clock ?? at(-600))
        let data = (try? JSONEncoder.snapshotEncoder.encode(exported)) ?? Data()
        var extras = seed ?? FamilyRecordExtras()
        if includeEpoch { extras.epoch = epoch }
        extras.applied = applied
        extras.dailyBonus = register
        if let roster { extras.roster = roster }
        extras.syncState = ExtSyncState(on: true, generation: 1, decidedAt: at(-86_400))
        if includeEpoch {
            extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: data)
            extras.starsWritten = CreatorPublishPlanner.starsWritten(of: exported)
        }
        var fields = extras.encodedFields()
        fields["familyCode"] = .string(code)
        fields["dataJSON"] = .data(data)
        fields["updatedAt"] = .date(at(-60))
        fields["deviceName"] = .string("_seeded_device")
        for (key, value) in extraFields { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: me)
        return gateway
    }

    private func savedSnapshot(_ gateway: FakeFamilyCloudGateway) async throws -> FamilySnapshotData {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        return try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
    }

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    private struct World {
        var container: ModelContainer
        var context: ModelContext
        var family: Family
        var profiles: [UserProfile]
    }

    private func makeWorld() throws -> World {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        context.insert(child)
        try context.save()
        return World(container: container, context: context, family: family, profiles: [child])
    }
}

/// `PendingPublishJournal` 的測試替身：記下 `clear` 被呼叫幾次、清掉哪些項目。
/// 6b 的正式實作會是檔案；6a 只要能驗「衝突重試不清、成功之後只清一次」（F3）。
private final class RecordingJournal: PendingPublishSource, @unchecked Sendable {

    private let lock = NSLock()
    private var stored: [DeletionLogEntry]
    private(set) var cleared: [DeletionLogEntry] = []
    private(set) var clearCount = 0

    init(_ entries: [DeletionLogEntry]) { stored = entries }

    func entries(code: String) -> [DeletionLogEntry] {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func clear(_ written: [DeletionLogEntry], code: String) {
        lock.lock(); defer { lock.unlock() }
        clearCount += 1
        cleared.append(contentsOf: written)
        let keys = Set(written.map { "\($0.kind)|\($0.entityId)" })
        stored.removeAll { keys.contains("\($0.kind)|\($0.entityId)") }
    }
}

// MARK: - 1.17.6 B1-P1-1：衝突重試要重判總開關

extension CreatorPublishTests {

    /// kill switch 當輪的建立者兄弟衝突：A 已照 1.16 上傳（含 B 鏡射過去的 +3）並把開關寫成關；B 的條件寫入衝突、
    /// 重試讀到 `on == false` 的記錄 → 這一輪整個停手，不得再把自己的 +3 套一次。
    func testConflictRetryOntoASwitchedOffRecordStops() async throws {
        let event = award("asg:a:award", child: childA, delta: 3)
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let offData = try JSONEncoder.snapshotEncoder.encode(snapshot(stars: [childA: 8], clock: at(1)))
        let off = ExtSyncState(on: false, generation: 1, decidedAt: at(1), offEpoch: epoch)
        await gateway.setConflicts(1, serverFields: [
            "dataJSON": .data(offData),
            FamilyRecordExtras.Key.epoch: .string(epoch),
            FamilyRecordExtras.Key.dataHash: .string(FamilyRecordExtras.hash(ofDataJSON: offData)),
            FamilyRecordExtras.Key.syncState: .data(try JSONEncoder.snapshotEncoder.encode(off))
        ])
        await gateway.reset()

        var builds = 0
        do {
            _ = try await CreatorPublisher(gateway: gateway).publish(serverRecord: record, context: context()) { _ in
                builds += 1
                return self.content(localStars: [self.childA: 8], outbox: [event])
            }
            XCTFail("應該丟 stopped")
        } catch let error as CreatorPublishError {
            XCTAssertEqual(error, .stopped)
        }
        XCTAssertEqual(builds, 1, "重試讀到開關已關，不再合併")
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 1, "只有那一次遇到衝突的嘗試，沒有第二次寫入")
        let saved = try await savedSnapshot(gateway)
        XCTAssertEqual(saved.children.first?.currentStars, 8, "星星沒有重複加（8＋3＝11 是 F1）")
        let onServer = FamilyRecordExtras.decode(from: try await gateway.fetchFamilyRecord(name: familyName)).extras
        XCTAssertEqual(onServer.syncState?.on, false, "記錄維持「關」")
    }

    /// 回歸：衝突後較新記錄開關仍是開的 → 照常重試成功。
    func testConflictRetryOntoARecordStillOnRetriesAsBefore() async throws {
        let event = award("asg:a:award", child: childA, delta: 3)
        let gateway = await seeded(serverStars: [childA: 5])
        let record = try await gateway.fetchFamilyRecord(name: familyName)
        let fresherData = try JSONEncoder.snapshotEncoder.encode(snapshot(stars: [childA: 5], clock: at(1)))
        let on = ExtSyncState(on: true, generation: 1, decidedAt: at(-86_400))
        await gateway.setConflicts(1, serverFields: [
            "dataJSON": .data(fresherData),
            FamilyRecordExtras.Key.epoch: .string(epoch),
            FamilyRecordExtras.Key.dataHash: .string(FamilyRecordExtras.hash(ofDataJSON: fresherData)),
            FamilyRecordExtras.Key.syncState: .data(try JSONEncoder.snapshotEncoder.encode(on))
        ])

        let outcome = try await publish(gateway, record: record,
                                        content: content(localStars: [childA: 8], outbox: [event]))
        XCTAssertEqual(outcome.attempts, 2, "重試一次成功")
        XCTAssertEqual(outcome.values[childA]?.currentStars, 8, "B 5 ＋ 自己的 +3")
        let saved = try await savedSnapshot(gateway)
        XCTAssertEqual(saved.children.first?.currentStars, 8)
    }
}
