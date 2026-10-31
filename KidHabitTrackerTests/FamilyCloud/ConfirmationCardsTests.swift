import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 7 個 PR：四種確認卡與 §4.8 旗標出處機制（規格 §4.3、§4.6、§4.7、§4.8；
/// SYNC_PR7_DESIGN.md §2）。
///
/// | 驗收項 | 這裡的測試 |
/// |---|---|
/// | §4.8 出處正向：自己寫的殘留 → 直接採用重算值、清旗標、不出卡（成員路線） | `testSelfWrittenResidualAdoptsCanonicalAndClearsTheFlag` |
/// | §4.8 出處負向（F18 釘點）：1.16 鏡射來的值 → 照舊出卡、不覆蓋（成員路線） | `testMirroredSiblingValueStillRaisesTheCardF18` |
/// | §4.8 出處正向＋負向（建立者路線，同一條規則接在 `applyStarsToLocalStore`） | `testCreatorRouteSelfWrittenResidualAdoptsTheRecalculatedValue`、`testCreatorRouteMirroredValueStillFlags` |
/// | §4.8 決定後不再出：［加進家庭］記一筆 `adj:`、記 `decidedAt`、按第二次無效 | `testAddToFamilyRecordsOneAdjustmentAndSuppressesTheCard` |
/// | §4.8［以家庭資料為準]：覆寫成 canonicalPlusPending（含時鐘）＋清旗標＋記出處 | `testAdoptCanonicalOverwritesClearsFlagAndRecordsProvenance` |
/// | §4.7 卡：三個選擇的差額、決定資料流（adj: 進 outbox、store 清掉、失敗保留） | `testLegacyOverwriteChoiceAdjustments`、`testResolveLegacyOverwriteFlow` |
/// | §4.6 第 2 條卡：舊世代事件暴露、［略過］寫進 extDecidedStarEvents、［套用］下一輪套用 | `testOldGenerationEventsSurfaceThenSkipWritesDecided`、`testOldGenerationApplyAppliesNextRound` |
/// | §4.3 夾到 0 橫幅：出現一次、關閉持久 | `testClampAlertSurfacesOnceAndDismissalPersists` |
/// | §4.6 第 1 條資訊卡：同 epoch 看過不再出、換家庭清掉 | `testSeenExtrasRebuiltLifecycle` |
/// | 卡片觸發的純判定（寬限期、decidedAt、分組、夾到 0 過濾、設定頁 gate） | `testUnexplainedCardVisibility`、`testOldGenerationGrouping`、`testStarsClampedAlertFiltersSeenAndOld`、`testHasAnyCardGate` |
/// | 出處三元組全等（含時鐘；R2 的方向安全） | `testSelfWrittenStarsRoundTripAndJudgment` |
///
/// 負向對照（不進版、驗收時手動跑）：把 `recalculateLocalStars`／`applyStarsToLocalStore`
/// 的 `SelfWrittenStars.isSelfWritten` 判斷拿掉 → 正向兩支必翻紅；把判斷改成
/// 「沒有待套用事件就清旗標」→ F18 兩支（這裡的負向＋`MemberRouteTests` 既有）必翻紅。
@MainActor
final class ConfirmationCardsTests: XCTestCase {

    private let code = "CARDTEST01"
    private let creator = "_creator_A"
    private let member = "_member_B"
    private let epoch = "ep-1"
    private let oldEpoch = "ep-0"
    private var familyName: String { "family-\(code)" }
    private var memberName: String { "family-\(code)-m-\(member)" }
    private var myMemberName: String { "family-\(code)-m-\(creator)" }
    private let canonicalClock = Date(timeIntervalSince1970: 1_700_000_000)

    private var directory: URL!
    private var outbox: StarEventOutbox!
    private var store: CreatorSyncStore!
    private var savedDefaults: [String: Any?] = [:]
    private var touchedKeys: [String] {
        ["familyCode",
         FamilyCreatorPin.key(for: code),
         TravelShareSettings.iCloudSyncKey,
         AppConfigCache.defaultsKey,
         DebugSwitchOverride.defaultsKey,
         PendingChildDeletions.key,
         PendingMemberRecordCleanup.key,
         MemberSyncState.key(code: code),
         UnexplainedStarStore.key(code: code),
         MemberDiscoveryThrottle.key(code: code),
         MemberRecordLabel.key(for: code),
         LegacyOverwriteStore.key(code: code),
         RemovedNoticeAcknowledged.key(code: code),
         SelfWrittenStars.key(code: code),
         StarSiblingWriters.key(code: code),
         // PR7 驗收 UI 接線：成員狀態卡的兩個一次性提示（被略過、過期）。
         SkippedStarEventsNotice.key(code: code),
         SeenExpiredStarEvents.key(code: code),
         SeenExtrasRebuilt.key(code: code),
         // F30：開關關閉期間擋住「拒絕」的持久清單（建立者路線每輪寫）。
         RedemptionDenyHold.key(code: code)]
    }

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = Dictionary(uniqueKeysWithValues: touchedKeys.map { ($0, defaults.object(forKey: $0)) })
        for key in touchedKeys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        ICloudSignInTestOverride.forced = true
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfirmationCardsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: directory)
        store = CreatorSyncStore(directory: directory)
        StarEventRecorder.shared.configure(outbox: outbox)
        StarEventRecorder.shared.deactivate(code: code)
    }

    override func tearDown() async throws {
        ICloudSignInTestOverride.forced = nil
        StarEventRecorder.shared.deactivate(code: code)
        StarEventRecorder.shared.configure(outbox: .default(), defaults: .standard)
        let defaults = UserDefaults.standard
        for (key, value) in savedDefaults {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        savedDefaults = [:]
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - 1. 純判定

    /// 出處 store 的 round-trip 保住時鐘的**全精度**（snapshotEncoder 的 ISO8601 會截次秒，
    /// 截了就永遠對不上）；判定是三元組全等——時鐘差一點點就不算（R2：寧可多一張卡，
    /// 也不能把別台的值誤判成自己寫的）。
    func testSelfWrittenStarsRoundTripAndJudgment() {
        let child = UUID()
        let clock = Date(timeIntervalSinceReferenceDate: 761_234_567.891_234)
        let value = StarsValue(currentStars: 8, totalStarsEarned: 15, starsUpdatedAt: clock)
        SelfWrittenStars.record([child: value], code: code)
        let loaded = SelfWrittenStars.load(code: code)
        XCTAssertEqual(loaded[child], value, "round-trip 不能掉精度")

        XCTAssertTrue(SelfWrittenStars.isSelfWritten(local: value, recorded: loaded[child]))
        XCTAssertFalse(SelfWrittenStars.isSelfWritten(local: value, recorded: nil), "沒有記錄＝不是自己寫的")
        let skewed = StarsValue(currentStars: 8, totalStarsEarned: 15,
                                starsUpdatedAt: clock.addingTimeInterval(0.001))
        XCTAssertFalse(SelfWrittenStars.isSelfWritten(local: skewed, recorded: loaded[child]),
                       "時鐘差 1ms 就不是同一筆（三元組全等）")
        let differentValue = StarsValue(currentStars: 9, totalStarsEarned: 15, starsUpdatedAt: clock)
        XCTAssertFalse(SelfWrittenStars.isSelfWritten(local: differentValue, recorded: loaded[child]))

        // merge：只更新這一輪寫過的小孩。
        let other = UUID()
        SelfWrittenStars.record([other: .zero], code: code)
        XCTAssertEqual(SelfWrittenStars.load(code: code)[child], value)

        SelfWrittenStars.clear(code: code)
        XCTAssertTrue(SelfWrittenStars.load(code: code).isEmpty)
    }

    /// §2.1 三個選擇 → `adj:` 差額（目標值 − 目前 canonical 值，§4.7）。
    func testLegacyOverwriteChoiceAdjustments() {
        let entry = LegacyOverwriteStore.ChildEntry(
            recorded: StarsWrittenEntry(currentStars: 42, totalStarsEarned: 50, starsUpdatedAt: canonicalClock),
            current: StarsWrittenEntry(StarsValue(currentStars: 37, totalStarsEarned: 45,
                                                  starsUpdatedAt: canonicalClock)),
            deviceName: "舊 iPad", writtenAt: canonicalClock, detectedAt: canonicalClock)

        XCTAssertNil(LegacyOverwriteChoice.keepCurrent.adjustment(for: entry), "［保留］什麼都不寫")
        let restore = LegacyOverwriteChoice.restoreRecorded.adjustment(for: entry)
        XCTAssertEqual(restore?.dCur, 5, "42 − 37")
        XCTAssertEqual(restore?.dTot, 5, "50 − 45")
        let raise = LegacyOverwriteChoice.manual(40).adjustment(for: entry)
        XCTAssertEqual(raise?.dCur, 3)
        XCTAssertEqual(raise?.dTot, 3, "補星星時累積同步加（任務加星語意）")
        let lower = LegacyOverwriteChoice.manual(30).adjustment(for: entry)
        XCTAssertEqual(lower?.dCur, -7)
        XCTAssertEqual(lower?.dTot, 0, "扣星星時累積不動（兌換語意）")
    }

    /// §2.3 分組：依小孩、決定性排序；ids 與淨差額給整組按鈕用。
    func testOldGenerationGrouping() {
        let childA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let childB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let e1 = StarEvent.general(src: "adj:1", child: childB, dCur: 5, dTot: 5, ep: oldEpoch, by: member)
        let e2 = StarEvent.general(src: "adj:2", child: childA, dCur: -2, dTot: 0, ep: oldEpoch, by: member)
        let e3 = StarEvent.general(src: "adj:3", child: childB, dCur: 1, dTot: 1, ep: oldEpoch, by: member)
        let groups = OldGenerationGroup.groups(from: [e1, e2, e3])
        XCTAssertEqual(groups.map(\.childId), [childA, childB], "小孩 id 位元組排序")
        XCTAssertEqual(groups[1].events.count, 2)
        XCTAssertEqual(groups[1].ids, [e1.id, e3.id])
        XCTAssertEqual(groups[1].netCurrentDelta, 6)
    }

    /// 實測前必修 C：兌換的「拒絕」只在**這筆兌換的扣星**還在舊世代卡上時反灰；
    /// 沒有卡片（開關關閉、或從沒換過世代）時和 1.16 一樣可以拒絕。
    func testRedemptionDenyIsBlockedOnlyWhileItsSpendIsOnTheOldGenerationCard() {
        let redemption = UUID()
        let child = UUID()
        let spend = StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption), child: child,
                                      dCur: -3, dTot: 0, ep: oldEpoch, by: member)
        let otherSpend = StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: UUID()), child: child,
                                           dCur: -2, dTot: 0, ep: oldEpoch, by: member)
        let refund = StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: redemption), child: child,
                                       dCur: 3, dTot: 0, ep: oldEpoch, by: member)
        XCTAssertFalse(RedemptionDenyGate.isBlocked(redemptionId: redemption, pendingConfirmations: []))
        XCTAssertTrue(RedemptionDenyGate.isBlocked(redemptionId: redemption, pendingConfirmations: [otherSpend, spend]))
        XCTAssertFalse(RedemptionDenyGate.isBlocked(redemptionId: redemption, pendingConfirmations: [otherSpend, refund]),
                       "只看這筆兌換的扣星")
    }

    /// F30（規格 §9、§13 第 7 項）：開關關閉期間擋住「拒絕」的持久清單——卡片上的扣星（只收兌換的扣星）、
    /// 被略過而兌換還在等處理的扣星；已套用（在 A）、家長按過［套用］、兌換已經處理掉的都不收。
    ///
    /// 負向對照：`held` 拿掉第二種（被略過的扣星）→ 這一支與 `CreatorRouteTests` 的
    /// `testF30SkippedSpendOfAStillPendingRedemptionCannotBeDeniedWhileTheSwitchIsOff` 翻紅。
    func testRedemptionDenyHoldKeepsCardSpendsAndSkippedSpendsOfPendingRedemptions() {
        let child = UUID()
        let onCard = UUID(), refundOnCard = UUID(), skipped = UUID(), skippedButApplied = UUID()
        let skippedButHandled = UUID(), approvedOnCard = UUID(), neverAnEvent = UUID()
        func spendId(_ redemption: UUID) -> UUID {
            StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
        }
        let card = [
            StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: onCard), child: child,
                              dCur: -3, dTot: 0, ep: oldEpoch, by: member),
            StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: refundOnCard), child: child,
                              dCur: 3, dTot: 0, ep: oldEpoch, by: member),
            StarEvent.general(src: StarEventSource.penaltyApply(penaltyId: UUID()), child: child,
                              dCur: -2, dTot: 0, ep: oldEpoch, by: member),
            StarEvent.general(src: "adj:\(UUID().uuidString)", child: child, dCur: -1, dTot: 0,
                              ep: oldEpoch, by: member)
        ]
        var applied = AppliedStarEventSet()
        applied.insert(spendId(skippedButApplied), firstSeenDay: 1)
        var decided = DecidedStarEventSet()
        decided.record(spendId(skipped), .skipped, day: 1)
        decided.record(spendId(skippedButApplied), .skipped, day: 1)
        decided.record(spendId(skippedButHandled), .skipped, day: 1)
        decided.record(spendId(approvedOnCard), .applied, day: 1)

        let held = RedemptionDenyHold.held(
            pendingConfirmations: card,
            requestedRedemptionIds: [onCard, skipped, skippedButApplied, approvedOnCard, neverAnEvent],
            applied: applied, decided: decided)

        XCTAssertEqual(held, [spendId(onCard), spendId(skipped)],
                       "卡片上的兌換扣星＋被略過、兌換還在等處理的扣星；其他都不收")
        XCTAssertTrue(RedemptionDenyHold.held(pendingConfirmations: [], requestedRedemptionIds: [UUID()],
                                              applied: AppliedStarEventSet(), decided: DecidedStarEventSet()).isEmpty,
                      "開關關閉時代的兌換（沒有扣星事件）不擋")
        XCTAssertTrue(RedemptionDenyHold.isRedemptionSpend(StarEventSource.rewardSpend(redemptionId: UUID())))
        XCTAssertFalse(RedemptionDenyHold.isRedemptionSpend(StarEventSource.rewardRefund(redemptionId: UUID())))
        XCTAssertFalse(RedemptionDenyHold.isRedemptionSpend("rdm:not-a-uuid:spend"))

        // 持久層：值沒變不寫、空的就移除 key、只動這個代碼。
        RedemptionDenyHold.replace(held, code: code)
        XCTAssertEqual(RedemptionDenyHold.load(code: code), held)
        XCTAssertTrue(RedemptionDenyHold.load(code: "OTHERCODE9").isEmpty)
        RedemptionDenyHold.replace([], code: code)
        XCTAssertNil(UserDefaults.standard.object(forKey: RedemptionDenyHold.key(code: code)))
    }

    /// F30 的閘門：在建立者路線上只看記憶體裡的卡片（實測前必修 C 的原樣）；不在建立者路線上（開關關閉、這次開 App
    /// 還沒跑完一輪）再加看持久清單。說明文字：卡片那一種／暫停中那一種（家庭記錄上的開關是關時）。
    ///
    /// 負向對照：`block` 拿掉持久清單那一段 → 這一支與 `CreatorRouteTests.testF30…` 兩支翻紅。
    func testDenyGateReadsTheHeldListOnlyOffTheCreatorRoute() {
        let redemption = UUID()
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
        let spend = StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption), child: UUID(),
                                      dCur: -3, dTot: 0, ep: oldEpoch, by: member)
        XCTAssertEqual(RedemptionDenyGate.block(redemptionId: redemption, pendingConfirmations: [spend],
                                                heldSpendIds: [], onCreatorRoute: true, syncPaused: false),
                       .onCard)
        XCTAssertNil(RedemptionDenyGate.block(redemptionId: redemption, pendingConfirmations: [],
                                              heldSpendIds: [spendId], onCreatorRoute: true, syncPaused: false),
                     "建立者路線上：家長剛在卡上決定（記憶體已收掉）就能拒絕，退回記成事件、由帳本配對")
        XCTAssertEqual(RedemptionDenyGate.block(redemptionId: redemption, pendingConfirmations: [],
                                                heldSpendIds: [spendId], onCreatorRoute: false, syncPaused: true),
                       .switchPaused, "開關關閉期間：看持久清單")
        XCTAssertEqual(RedemptionDenyGate.block(redemptionId: redemption, pendingConfirmations: [],
                                                heldSpendIds: [spendId], onCreatorRoute: false, syncPaused: false),
                       .onCard, "這次開 App 還沒跑完一輪：照卡片那一種說明")
        XCTAssertNil(RedemptionDenyGate.block(redemptionId: redemption, pendingConfirmations: [],
                                              heldSpendIds: [UUID()], onCreatorRoute: false, syncPaused: true),
                     "只看這筆兌換的扣星")
        XCTAssertNil(RedemptionDenyGate.block(redemptionId: redemption, pendingConfirmations: [],
                                              heldSpendIds: [], onCreatorRoute: false, syncPaused: false),
                     "開關從沒開過的家庭：兩個來源都是空的")

        // 服務層接線：開關從沒開過（沒有卡片、沒有清單、沒跑過雙向路線）→ 可以拒絕。
        let service = CloudKitSyncService(gateway: FakeFamilyCloudGateway(), outbox: outbox, creatorStore: store)
        XCTAssertNil(service.redemptionDenyBlock(redemptionId: redemption))
        RedemptionDenyHold.replace([spendId], code: code)
        XCTAssertEqual(service.redemptionDenyBlock(redemptionId: redemption), .onCard,
                       "冷啟動還沒跑完一輪：照持久清單擋")
    }

    /// 實測前必修 C＋F30：畫面真的接到閘門——按鈕反灰、兩種說明文字三語齊全，
    /// `handleRedemption` 在按鈕之外再擋一次。
    func testRedemptionRowGreysOutDenyThroughTheGate() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: root.appendingPathComponent("KidHabitTracker/Views/Parent/RewardManagementView.swift"),
                              encoding: .utf8)
        XCTAssertTrue(view.contains("CloudKitSyncService.shared.redemptionDenyBlock(redemptionId: redemption.id)"))
        XCTAssertFalse(view.contains("pendingConfirmations: CloudKitSyncService.shared.creatorPendingConfirmations"),
                       "F30：不再只看記憶體裡的卡片")
        XCTAssertTrue(view.contains("denyBlock: denyBlock(redemption)"))
        XCTAssertTrue(view.contains(".disabled(denyBlock != nil)"))
        XCTAssertTrue(view.contains("if !approved, denyBlock(redemption) != nil { return }"))
        let sync = try String(contentsOf: root.appendingPathComponent("KidHabitTracker/Services/CloudKitSyncService.swift"),
                              encoding: .utf8)
        XCTAssertTrue(sync.contains("RedemptionDenyHold.replace(RedemptionDenyHold.held(pendingConfirmations: creatorPendingConfirmations,"),
                      "寫入點：建立者路線發布成功之後（noteCreatorRound）")
        // 只比對到函式名＋左括號：成員等建立家庭的手機寫出開關時，這個函式多了一個參數（`keepingMemberWaitingForCreator`）。
        let clear = try XCTUnwrap(sync.range(of: "private func clearTwoWayRouteStatus("))
        let clearBody = sync[clear.upperBound...].prefix(1_500)
        XCTAssertFalse(clearBody.contains("RedemptionDenyHold"), "回到 1.16 路線時不清持久清單")
        let keys = ["這筆兌換的扣星還在總覽的卡片上等你決定，決定之後才能拒絕。",
                    "雙向同步暫停中：這筆兌換的星星還沒從孩子的星星扣掉，現在拒絕會多還給孩子。等雙向同步恢復之後再拒絕。"]
        let catalog = try JSONSerialization.jsonObject(
            with: Data(contentsOf: root.appendingPathComponent("KidHabitTracker/Resources/Localizable.xcstrings")))
            as? [String: Any]
        let strings = catalog?["strings"] as? [String: Any]
        for key in keys {
            XCTAssertTrue(view.contains("String(localized: \"\(key)\")"), key)
            let entry = strings?[key] as? [String: Any]
            let localizations = entry?["localizations"] as? [String: Any]
            for language in ["en", "ja", "zh-Hant"] {
                let unit = (localizations?[language] as? [String: Any])?["stringUnit"] as? [String: Any]
                XCTAssertEqual(unit?["state"] as? String, "translated", "\(language)：\(key)")
                XCTAssertFalse((unit?["value"] as? String ?? "").isEmpty, language)
            }
        }
    }

    /// §2.4：只出還沒看過、保留期內的 starsClamped 紀錄。
    func testStarsClampedAlertFiltersSeenAndOld() {
        let now = Date()
        let fresh = DeletionLogEntry(kind: DeletionLogEntry.starsClampedKind, entityId: UUID().uuidString,
                                     deletedAt: now.addingTimeInterval(-3_600))
        let seen = DeletionLogEntry(kind: DeletionLogEntry.starsClampedKind, entityId: UUID().uuidString,
                                    deletedAt: now.addingTimeInterval(-7_200))
        let stale = DeletionLogEntry(kind: DeletionLogEntry.starsClampedKind, entityId: UUID().uuidString,
                                     deletedAt: now.addingTimeInterval(-31 * 86_400))
        let deletion = DeletionLogEntry(kind: "profile", entityId: UUID().uuidString,
                                        deletedAt: now, byMemberId: member)
        let alerts = StarsClampedAlert.build(log: [fresh, seen, stale, deletion],
                                             seen: [CreatorDeletionStore.bannerKey(seen.key)], now: now)
        XCTAssertEqual(alerts.map(\.entityId), [fresh.entityId], "看過的、過期的、一般刪除都不出")
    }

    /// §4.6 第 1 條資訊卡：偵測記 pending epoch → 顯示；［知道了］→ 同 epoch 不再顯示；
    /// 新的重建（新 epoch）→ 再顯示；離開／清除連出處一起清。
    func testSeenExtrasRebuiltLifecycle() {
        XCTAssertNil(SeenExtrasRebuilt.pendingEpoch(code: code))
        SeenExtrasRebuilt.noteDetected(epoch: "ep-2", code: code)
        XCTAssertEqual(SeenExtrasRebuilt.pendingEpoch(code: code), "ep-2")
        SeenExtrasRebuilt.acknowledge(code: code)
        XCTAssertNil(SeenExtrasRebuilt.pendingEpoch(code: code), "看過即收")
        SeenExtrasRebuilt.noteDetected(epoch: "ep-2", code: code)
        XCTAssertNil(SeenExtrasRebuilt.pendingEpoch(code: code), "同 epoch 不再顯示")
        SeenExtrasRebuilt.noteDetected(epoch: "ep-3", code: code)
        XCTAssertEqual(SeenExtrasRebuilt.pendingEpoch(code: code), "ep-3", "再一次重建＝新 epoch，重新出卡")

        SelfWrittenStars.record([UUID(): .zero], code: code)
        MemberDeparture.clearLocalSyncState(code: code, outbox: outbox, creatorStore: store,
                                            deletionStore: CreatorDeletionStore(directory: directory))
        XCTAssertNil(SeenExtrasRebuilt.pendingEpoch(code: code), "離開／清除一起清")
        XCTAssertTrue(SelfWrittenStars.load(code: code).isEmpty, "出處也一起清")
    }

    /// §2.2 觸發：寬限期（30 分鐘＋2 輪）過了才出卡；按過［加進家庭］（decidedAt）不再出。
    func testUnexplainedCardVisibility() {
        let child = UUID()
        let now = Date()
        let young = UnexplainedStarDiff(childId: child, firstSeenAt: now.addingTimeInterval(-60),
                                        successfulReadsSince: 5,
                                        localValue: .zero, canonicalPlusPending: .zero)
        XCTAssertTrue(UnexplainedStarCard.visibleDiffs([child: young], now: now).isEmpty, "30 分鐘沒到")
        let fewReads = UnexplainedStarDiff(childId: child, firstSeenAt: now.addingTimeInterval(-3_600),
                                           successfulReadsSince: 1,
                                           localValue: .zero, canonicalPlusPending: .zero)
        XCTAssertTrue(UnexplainedStarCard.visibleDiffs([child: fewReads], now: now).isEmpty, "至少 2 輪")
        let ripe = UnexplainedStarDiff(childId: child, firstSeenAt: now.addingTimeInterval(-3_600),
                                       successfulReadsSince: 2,
                                       localValue: StarsValue(currentStars: 8, totalStarsEarned: 15),
                                       canonicalPlusPending: StarsValue(currentStars: 3, totalStarsEarned: 10))
        XCTAssertEqual(UnexplainedStarCard.visibleDiffs([child: ripe], now: now).count, 1)
        var decided = ripe
        decided.decidedAt = now
        XCTAssertTrue(UnexplainedStarCard.visibleDiffs([child: decided], now: now).isEmpty, "決定後不再出")
        XCTAssertEqual(UnexplainedStarCard.signedDelta(ripe.currentDelta), "+5")
        XCTAssertEqual(UnexplainedStarCard.signedDelta(-3), "-3")
    }

    /// 設定頁同步區那一列的守門：一張卡都沒有就不長列。
    func testHasAnyCardGate() throws {
        let service = CloudKitSyncService(gateway: FakeFamilyCloudGateway(), outbox: outbox, creatorStore: store)
        XCTAssertFalse(SyncConfirmationCardsView.hasAnyCard(service: service, code: code))

        LegacyOverwriteStore.record(legacyOverwrite(childId: UUID()), code: code)
        XCTAssertTrue(SyncConfirmationCardsView.hasAnyCard(service: service, code: code))
        LegacyOverwriteStore.clear(code: code)

        let child = UUID()
        let ripe = UnexplainedStarDiff(childId: child, firstSeenAt: Date().addingTimeInterval(-3_600),
                                       successfulReadsSince: 2,
                                       localValue: StarsValue(currentStars: 8, totalStarsEarned: 15),
                                       canonicalPlusPending: StarsValue(currentStars: 3, totalStarsEarned: 10))
        UnexplainedStarStore.save([child: ripe], code: code)
        XCTAssertTrue(SyncConfirmationCardsView.hasAnyCard(service: service, code: code))
        UnexplainedStarStore.clear(code: code)
        XCTAssertFalse(SyncConfirmationCardsView.hasAnyCard(service: service, code: code))
    }

    // MARK: - 2. §4.8 出處機制：成員路線

    /// **正向**：無法解釋的差異，但本機值＝「這台自己最後寫的」三元組（殘留）→
    /// 直接採用重算值、清旗標、更新出處，不出卡片。
    ///
    /// 負向對照（驗收時手動跑）：把 `recalculateLocalStars` 裡的
    /// `SelfWrittenStars.isSelfWritten` 判斷拿掉，這一支必翻紅（差異會被記成旗標、
    /// 本機不覆蓋——「自己寫的」情況出了假卡片）。
    func testSelfWrittenResidualAdoptsCanonicalAndClearsTheFlag() async throws {
        _ = FamilyCreatorPin.pinIfAbsent("_creator_X", code: code)
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
        await seedFamilyForMemberRoute(gateway, world: world, me: "_member_me",
                                       pinnedCreator: "_creator_X",
                                       reviewedBy: service.memberDeviceTag)

        // 這台自己上一輪寫進 store 的值（例如照當時的 canonical＋pending 寫的 8/15），
        // 之後 canonical 退回 3/10（例如事件被另一台判成略過後的重建）：時鐘比 canonical 新。
        let residualClock = canonicalClock.addingTimeInterval(600)
        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = residualClock
        try world.context.save()
        SelfWrittenStars.record([kid.id: StarsValue(currentStars: 8, totalStarsEarned: 15,
                                                    starsUpdatedAt: residualClock)], code: code)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(kid.currentStars, 3, "自己寫的殘留：直接採用重算值")
        XCTAssertEqual(kid.totalStarsEarned, 10)
        XCTAssertEqual(kid.starsUpdatedAt, canonicalClock, "時鐘照 canonical（§4.3）")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty, "旗標自己翻回來，不出卡")
        XCTAssertEqual(SelfWrittenStars.load(code: code)[kid.id],
                       StarsValue(currentStars: 3, totalStarsEarned: 10, starsUpdatedAt: canonicalClock),
                       "出處跟著更新成這一輪寫的值")
    }

    /// **負向（F18 釘點）**：同 Apple ID 的 1.16 裝置加的星星經鏡射寫進本機 store——
    /// 值和「自己最後寫的」**不等**（是別台寫的）→ 照舊記旗標、這一輪不覆蓋。
    ///
    /// 這一支同時是「不能用『沒有待套用事件就清旗標』」的機器釘點：F18 正好一筆待套用
    /// 事件都沒有，改成那種寫法這一支必翻紅（本機值會被靜默蓋掉、旗標被清）。
    func testMirroredSiblingValueStillRaisesTheCardF18() async throws {
        _ = FamilyCreatorPin.pinIfAbsent("_creator_X", code: code)
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
        await seedFamilyForMemberRoute(gateway, world: world, me: "_member_me",
                                       pinnedCreator: "_creator_X",
                                       reviewedBy: service.memberDeviceTag)

        // 出處記的是這台上一輪寫的 canonical 值（3/10）……
        SelfWrittenStars.record([kid.id: StarsValue(currentStars: 3, totalStarsEarned: 10,
                                                    starsUpdatedAt: canonicalClock)], code: code)
        // ……然後 1.16 兄弟裝置加了 5 顆，經私有庫鏡射寫進本機（時鐘是那台的、比較新）。
        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = Date()
        try world.context.save()

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(kid.currentStars, 8, "§4.8：鏡射來的差異這一輪不覆蓋（F18 不靜默遺失）")
        let diff = try XCTUnwrap(UnexplainedStarStore.load(code: code)[kid.id], "差異記下來，寬限期後出卡")
        XCTAssertEqual(diff.currentDelta, 5)
        XCTAssertNil(diff.decidedAt)
        XCTAssertEqual(SelfWrittenStars.load(code: code)[kid.id]?.currentStars, 3,
                       "出處不動（這一輪沒有寫 store）")
    }

    /// §2.2［加進家庭］：一筆 `adj:` 進 outbox（committed）、旗標保留、`decidedAt` 記下，
    /// 卡片不再出現、按第二次無效（不會重複加星）。金額＝本機 − 出處（這裡兩者之差正好 ＋5）；
    /// 按下之後出處＝本機值（別台的那一份已經有事件交代了）。
    func testAddToFamilyRecordsOneAdjustmentAndSuppressesTheCard() throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = canonicalClock.addingTimeInterval(900)
        try world.context.save()
        SelfWrittenStars.record([kid.id: StarsValue(currentStars: 3, totalStarsEarned: 10,
                                                    starsUpdatedAt: canonicalClock)], code: code)
        let ripe = UnexplainedStarDiff(childId: kid.id, firstSeenAt: Date().addingTimeInterval(-3_600),
                                       successfulReadsSince: 2,
                                       localValue: StarsValue(currentStars: 8, totalStarsEarned: 15),
                                       canonicalPlusPending: StarsValue(currentStars: 3, totalStarsEarned: 10))
        UnexplainedStarStore.save([kid.id: ripe], code: code)
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: creator))

        let service = CloudKitSyncService(gateway: FakeFamilyCloudGateway(), outbox: outbox, creatorStore: store)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertTrue(service.addUnexplainedDiffToFamily(childId: kid.id, code: code,
                                                         profiles: world.profiles, proof: proof))

        let events = outbox.committedEvents(code: code)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.dCur, 5, "差額＝本機 − 出處")
        XCTAssertEqual(events.first?.dTot, 5)
        XCTAssertEqual(events.first?.src.hasPrefix("adj:"), true)
        let stored = try XCTUnwrap(UnexplainedStarStore.load(code: code)[kid.id])
        XCTAssertNotNil(stored.decidedAt, "決定記下來")
        XCTAssertTrue(UnexplainedStarCard.visibleDiffs([kid.id: stored], now: Date()).isEmpty, "卡片不再出")
        XCTAssertEqual(SelfWrittenStars.load(code: code)[kid.id], StarsValue(of: kid),
                       "按下之後出處＝本機值：下一輪重算直接採用 canonical＋待套用（含這筆 adj）")

        XCTAssertFalse(service.addUnexplainedDiffToFamily(childId: kid.id, code: code,
                                                          profiles: world.profiles, proof: proof),
                       "按第二次無效（不會第二筆 adj）")
        XCTAssertEqual(outbox.committedEvents(code: code).count, 1)
    }

    /// §2.2［以家庭資料為準］：覆寫成 `canonicalPlusPending`（含它的時鐘）＋清旗標＋記出處。
    func testAdoptCanonicalOverwritesClearsFlagAndRecordsProvenance() throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = Date()
        try world.context.save()
        let target = StarsValue(currentStars: 3, totalStarsEarned: 10, starsUpdatedAt: canonicalClock)
        let ripe = UnexplainedStarDiff(childId: kid.id, firstSeenAt: Date().addingTimeInterval(-3_600),
                                       successfulReadsSince: 2,
                                       localValue: StarsValue(currentStars: 8, totalStarsEarned: 15),
                                       canonicalPlusPending: target)
        UnexplainedStarStore.save([kid.id: ripe], code: code)

        let service = CloudKitSyncService(gateway: FakeFamilyCloudGateway(), outbox: outbox, creatorStore: store)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertTrue(service.adoptCanonicalStars(childId: kid.id, code: code, profiles: world.profiles,
                                                  context: world.context, proof: proof))

        XCTAssertEqual(kid.currentStars, 3)
        XCTAssertEqual(kid.totalStarsEarned, 10)
        XCTAssertEqual(kid.starsUpdatedAt, canonicalClock, "含它的時鐘")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty, "旗標清掉")
        XCTAssertEqual(SelfWrittenStars.load(code: code)[kid.id], target, "寫入點 (c)：出處記下")
    }

    // MARK: - 3. §4.8 出處機制：建立者路線

    /// 正向（建立者路線）：`applyStarsToLocalStore` 的同一條出處規則。
    func testCreatorRouteSelfWrittenResidualAdoptsTheRecalculatedValue() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(creator, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(creator)
        await seedCreatorFamily(gateway, world: world)

        // 本機是殘留的 8/15（時鐘比 canonical 新），而且就是這台自己寫的。
        let residualClock = canonicalClock.addingTimeInterval(600)
        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = residualClock
        try world.context.save()
        SelfWrittenStars.record([kid.id: StarsValue(currentStars: 8, totalStarsEarned: 15,
                                                    starsUpdatedAt: residualClock)], code: code)

        let service = CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles,
                                                 context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertEqual(kid.currentStars, 3, "自己寫的殘留：採用 V（＝B，沒有事件）")
        XCTAssertEqual(kid.totalStarsEarned, 10)
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("unexplained=0"), true,
                       service.creatorRoundDiagnostic ?? "nil")
    }

    /// 負向（建立者路線）：出處對不上（別台鏡射來的）→ 照舊記旗標、不覆蓋。
    func testCreatorRouteMirroredValueStillFlags() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(creator, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(creator)
        await seedCreatorFamily(gateway, world: world)

        SelfWrittenStars.record([kid.id: StarsValue(currentStars: 3, totalStarsEarned: 10,
                                                    starsUpdatedAt: canonicalClock)], code: code)
        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = Date()
        try world.context.save()

        let service = CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles,
                                                 context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertEqual(kid.currentStars, 8, "鏡射來的差異不覆蓋")
        let diff = try XCTUnwrap(UnexplainedStarStore.load(code: code)[kid.id])
        XCTAssertEqual(diff.currentDelta, 5)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("unexplained=1"), true,
                       service.creatorRoundDiagnostic ?? "nil")
    }

    /// 1.17.1 第二輪 F9（取代 PR7 的「上一次是這台自己寫的 → 給［加進家庭］」）：同一個 Apple ID 的另一台建立者
    /// 裝置 A 校正 +5（事件留在 A 的 outbox、A 還沒發布就關 App），私有庫把 8 顆鏡射到這台。A 從沒寫過
    /// family-<code>，這台以前看不出有兄弟 → 給［加進家庭］+5 → A 之後發布又 +5（雙加）。現在建立者路線一律
    /// 記成有兄弟：差異照樣記下（不靜默）、§4.8 卡只給［以家庭資料為準］、服務層入口也不記事件。
    func testCreatorRouteNeverOffersAddToFamilyEvenWhenThisDeviceWroteLast() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(creator, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(creator)
        await seedCreatorFamily(gateway, world: world, lastWriter: CloudKitSyncService.localDeviceIdentifier)
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
        let first = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(first)
        XCTAssertTrue(StarSiblingWriters.isKnown(code: code), "建立者路線一律記（上一次是這台自己寫的也一樣）")

        kid.currentStars = 8                      // 同 Apple ID 的 A 台校正 +5，還沒發布就經私有庫鏡射進來
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = Date()
        try world.context.save()
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(kid.currentStars, 8, "鏡射來的差異這一輪不覆蓋")
        XCTAssertNotNil(UnexplainedStarStore.load(code: code)[kid.id], "差異照樣記下（不靜默）")

        XCTAssertNil(UnexplainedStarCard.addableDelta(
            local: StarsValue(of: kid), recorded: SelfWrittenStars.load(code: code)[kid.id],
            siblingWriterKnown: StarSiblingWriters.isKnown(code: code)), "卡片只給［以家庭資料為準］")
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertFalse(service.addUnexplainedDiffToFamily(childId: kid.id, code: code,
                                                          profiles: world.profiles, proof: proof))
        XCTAssertTrue(outbox.committedEvents(code: code).filter { $0.src.hasPrefix("adj:") }.isEmpty,
                      "這台不補加：A 之後自己發布那 +5，家庭資料只會多 5 顆")
    }

    /// PR7 驗收必修 1「按鈕本身」（建立者路線）：family-<code> 上一次是同一個 Apple ID 的**另一台**寫的
    /// （`deviceName` 不是這台）——那台會自己把星星送進家庭資料（1.17 發布事件、舊版直接寫星星），
    /// 鏡射進這台的那一份這台分辨不出是不是它已經（或即將）送出的，［加進家庭］不給、服務層入口不記。
    ///
    /// 負向對照（驗收時手動跑）：把建立者路線 build 裡的 `StarSiblingWriters.note` 拿掉 → 必翻紅。
    func testCreatorRouteWithholdsAddToFamilyOnceAnotherDeviceWroteTheFamilyRecord() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(creator, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(creator)
        await seedCreatorFamily(gateway, world: world)       // deviceName＝"_seeded_device"：別台寫的
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
        let first = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(first)
        XCTAssertTrue(StarSiblingWriters.isKnown(code: code))

        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = Date()
        try world.context.save()
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertNotNil(UnexplainedStarStore.load(code: code)[kid.id], "差異照樣記下（不靜默）")

        XCTAssertNil(UnexplainedStarCard.addableDelta(
            local: StarsValue(of: kid), recorded: SelfWrittenStars.load(code: code)[kid.id],
            siblingWriterKnown: StarSiblingWriters.isKnown(code: code)))
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertFalse(service.addUnexplainedDiffToFamily(childId: kid.id, code: code,
                                                          profiles: world.profiles, proof: proof))
        XCTAssertTrue(outbox.committedEvents(code: code).filter { $0.src.hasPrefix("adj:") }.isEmpty)
    }

    /// ［加進家庭］金額的純判定：沒有出處、差額為 0、已知有會自己送星星的兄弟裝置 → 都不給（nil）。
    func testAddableDeltaRefusesWheneverItCannotBeSafe() {
        let local = StarsValue(currentStars: 8, totalStarsEarned: 15, starsUpdatedAt: canonicalClock)
        XCTAssertNil(UnexplainedStarCard.addableDelta(local: local, recorded: nil, siblingWriterKnown: false),
                     "沒有出處＝不知道哪一部分是自己的")
        XCTAssertNil(UnexplainedStarCard.addableDelta(local: local, recorded: local, siblingWriterKnown: false),
                     "差額全是自己的殘留")
        let anchor = StarsValue(currentStars: 6, totalStarsEarned: 13, starsUpdatedAt: canonicalClock)
        XCTAssertNil(UnexplainedStarCard.addableDelta(local: local, recorded: anchor, siblingWriterKnown: true),
                     "兄弟裝置的事件可能已經（或即將）套用")
        let delta = UnexplainedStarCard.addableDelta(local: local, recorded: anchor, siblingWriterKnown: false)
        XCTAssertEqual(delta?.cur, 2)
        XCTAssertEqual(delta?.tot, 2)
    }

    // MARK: - 4. §4.6 第 2 條：舊世代事件卡的決定資料流

    /// 舊世代事件浮出 → ［略過］→ 下一輪寫進 `extDecidedStarEvents`（skipped）、星星不動、
    /// 卡片資料清空。
    func testOldGenerationEventsSurfaceThenSkipWritesDecided() async throws {
        let (world, kid, event, gateway, service) = try await seedOldGenerationRound()

        XCTAssertEqual(service.creatorPendingConfirmations.map(\.id), [event.id], "卡片的資料源")
        XCTAssertEqual(kid.currentStars, 3, "ep 不同：不自動套用（§4.6）")

        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertTrue(service.recordOldGenerationDecision(ids: [event.id], decision: .skipped, proof: proof))
        XCTAssertTrue(service.creatorPendingConfirmations.isEmpty, "決定後卡片立刻收掉")

        let second = await service.syncAndWait(family: world.family, profiles: world.profiles,
                                               context: world.context)
        XCTAssertTrue(second)
        XCTAssertEqual(kid.currentStars, 3, "略過＝星星不動")
        let decided = try await serverDecided(gateway)
        XCTAssertEqual(decided.decision(for: event.id), .skipped, "skipped 寫進 extDecidedStarEvents")
        XCTAssertTrue(service.creatorPendingConfirmations.isEmpty, "下一輪也不再問")
    }

    /// ［套用］→ 下一輪跳過 ep 檢查套用（其餘關卡照走）、id 進 A、也記進已決定。
    func testOldGenerationApplyAppliesNextRound() async throws {
        let (world, kid, event, gateway, service) = try await seedOldGenerationRound()

        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertTrue(service.recordOldGenerationDecision(ids: [event.id], decision: .applied, proof: proof))

        let second = await service.syncAndWait(family: world.family, profiles: world.profiles,
                                               context: world.context)
        XCTAssertTrue(second)
        XCTAssertEqual(kid.currentStars, 8, "套用：3 ＋ 5")
        XCTAssertEqual(kid.totalStarsEarned, 15)
        let applied = try await serverApplied(gateway)
        XCTAssertTrue(applied.contains(event.id), "id 進 A（I2：和 V 同一次寫出）")
        XCTAssertTrue(service.creatorPendingConfirmations.isEmpty)
    }

    /// 沒跑過建立者路線（`creatorEpoch` 還是 nil）時，決定進不去——不會寫進錯的 epoch。
    func testOldGenerationDecisionNeedsACreatorRound() throws {
        let world = try makeWorld()
        let service = CloudKitSyncService(gateway: FakeFamilyCloudGateway(), outbox: outbox, creatorStore: store)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertFalse(service.recordOldGenerationDecision(ids: [UUID()], decision: .skipped, proof: proof))
    }

    // MARK: - 5. §4.3 夾到 0 橫幅

    /// 成員事件把星星扣到負 → 夾到 0、記 log → 橫幅出現一次；關閉寫進 seenBanners，
    /// 下一輪不再出。
    func testClampAlertSurfacesOnceAndDismissalPersists() async throws {
        _ = FamilyCreatorPin.pinIfAbsent(creator, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(creator)
        await seedCreatorFamily(gateway, world: world,
                                roster: [rosterMember(member, status: MemberRosterStatus.active)])
        let overdraw = StarEvent.general(src: "adj:overdraw", child: kid.id, dCur: -10, dTot: 0,
                                         ep: epoch, by: member)
        await gateway.setMemberRecord(memberRecord(events: [overdraw]))

        let service = CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles,
                                                 context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertEqual(kid.currentStars, 0, "夾到 0（§4.3）")
        let alert = try XCTUnwrap(service.creatorClampAlerts.first, "橫幅資料源")
        XCTAssertEqual(alert.entityId, kid.id.uuidString)
        XCTAssertNil(service.creatorNewDeletionBanner, "夾到 0 不走刪除橫幅")

        service.dismissClampAlert(alert)
        XCTAssertTrue(service.creatorClampAlerts.isEmpty)

        let second = await service.syncAndWait(family: world.family, profiles: world.profiles,
                                               context: world.context)
        XCTAssertTrue(second)
        XCTAssertTrue(service.creatorClampAlerts.isEmpty, "看過的不再出（seenBanners 持久）")
    }

    // MARK: - 6. §4.7 舊版覆寫卡的決定資料流

    /// ［改成 42］記一筆 `adj:` 進 outbox 並清掉該小孩的偵測紀錄；記錄器未啟用時回 false、
    /// 紀錄保留（卡片還在，家長可以再試）；［保留］只清紀錄、不記事件。
    func testResolveLegacyOverwriteFlow() throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertNil(ParentPINProof.verify(pin: "9999", family: world.family), "錯的 PIN 鑄不出憑證")
        let service = CloudKitSyncService(gateway: FakeFamilyCloudGateway(), outbox: outbox, creatorStore: store)

        // 記錄器未啟用：決定不能收尾（事件記不進 outbox），偵測紀錄保留。
        LegacyOverwriteStore.record(legacyOverwrite(childId: kid.id), code: code)
        XCTAssertFalse(service.resolveLegacyOverwrite(childId: kid.id, code: code,
                                                      choice: .restoreRecorded, proof: proof))
        XCTAssertFalse(LegacyOverwriteStore.load(code: code).children.isEmpty, "失敗保留")

        // 啟用後：［改成 42］→ +5/+5 的 adj: 事件、紀錄清掉。
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch,
                                                                    by: StarEvent.creatorAuthor))
        XCTAssertTrue(service.resolveLegacyOverwrite(childId: kid.id, code: code,
                                                     choice: .restoreRecorded, proof: proof))
        let events = outbox.committedEvents(code: code)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.dCur, 5)
        XCTAssertEqual(events.first?.dTot, 5)
        XCTAssertEqual(events.first?.by, StarEvent.creatorAuthor)
        XCTAssertTrue(LegacyOverwriteStore.load(code: code).children.isEmpty, "決定後才清")

        // ［保留 37］：只清紀錄，不多任何事件。
        LegacyOverwriteStore.record(legacyOverwrite(childId: kid.id), code: code)
        XCTAssertTrue(service.resolveLegacyOverwrite(childId: kid.id, code: code,
                                                     choice: .keepCurrent, proof: proof))
        XCTAssertEqual(outbox.committedEvents(code: code).count, 1, "沒有新事件")
        XCTAssertTrue(LegacyOverwriteStore.load(code: code).children.isEmpty)

        // 已經沒有這個小孩的紀錄：回 false（卡片殭屍防呆）。
        XCTAssertFalse(service.resolveLegacyOverwrite(childId: kid.id, code: code,
                                                      choice: .keepCurrent, proof: proof))
    }

    // MARK: - 測試世界與前置

    private struct World {
        let container: ModelContainer
        let context: ModelContext
        let family: Family
        let profiles: [UserProfile]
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

    private func snapshotFields(of world: World) throws -> [String: FamilyFieldValue] {
        let snapshot = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        return [
            "familyCode": .string(code),
            "dataJSON": .data(try JSONEncoder.snapshotEncoder.encode(snapshot)),
            "updatedAt": .date(canonicalClock),
            "deviceName": .string("_seeded_device")
        ]
    }

    /// 建立者路線的完整前提（同 CreatorRouteTests.seedCreatorFamily）。
    private func seedCreatorFamily(_ gateway: FakeFamilyCloudGateway,
                                   world: World,
                                   roster members: [FamilyRosterPayload.Member] = [],
                                   generation: Int64 = 1,
                                   lastWriter: String = "_seeded_device") async {
        var fields = (try? snapshotFields(of: world)) ?? [:]
        fields["deviceName"] = .string(lastWriter)
        let data = fields["dataJSON"]?.dataValue ?? Data()
        let exported = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: generation, decidedAt: canonicalClock)
        extras.epoch = epoch
        extras.roster = FamilyRosterPayload(members: members)
        extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: data)
        extras.starsWritten = CreatorPublishPlanner.starsWritten(of: exported)
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: creator)
    }

    /// 成員路線的完整前提（同 FamilyMembersFlowTests：名單 active＋這台已完成 §6 檢視）。
    private func seedFamilyForMemberRoute(_ gateway: FakeFamilyCloudGateway, world: World,
                                          me: String, pinnedCreator: String,
                                          reviewedBy deviceTag: String) async {
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: 1, decidedAt: Date())
        extras.epoch = epoch
        extras.roster = FamilyRosterPayload(members: [
            FamilyRosterPayload.Member(memberId: me, recordName: "family-\(code)-m-\(me)",
                                       status: MemberRosterStatus.active, firstSeenAt: Date())
        ])
        var fields = (try? snapshotFields(of: world)) ?? [:]
        for (key, value) in extras.encodedFields() { fields[key] = value }
        // 成員路線：記錄的建立者＝釘住的建立者＝別人，這台的 Apple ID 是成員。
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: pinnedCreator)
        await gateway.setMe(me)

        var record = MemberRecordDTO(recordName: "family-\(code)-m-\(me)")
        record.creatorUserRecordName = me
        record.memberId = me
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.schemaV = MemberRecordPlanner.schemaVersion
        record.activation = MemberActivation(activatedAt: Date(timeIntervalSince1970: 1),
                                             generation: 1,
                                             reviewedByDevice: [deviceTag]).encoded()
        record.modificationDate = Date()
        await gateway.setMemberRecord(record)
    }

    /// 舊世代事件卡的共同前置：canonical 3/10、成員記錄帶一筆 ep=ep-0 的 +5 事件、跑一輪。
    private func seedOldGenerationRound() async throws
        -> (World, UserProfile, StarEvent, FakeFamilyCloudGateway, CloudKitSyncService) {
        _ = FamilyCreatorPin.pinIfAbsent(creator, code: code)
        saveTrustedConfig(on: true, generation: 1)
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(creator)
        await seedCreatorFamily(gateway, world: world,
                                roster: [rosterMember(member, status: MemberRosterStatus.active)])
        let event = StarEvent.general(src: "adj:old-gen", child: kid.id, dCur: 5, dTot: 5,
                                      ep: oldEpoch, by: member)
        await gateway.setMemberRecord(memberRecord(events: [event]))

        let service = CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles,
                                                 context: world.context)
        XCTAssertTrue(uploaded, "前置：第一輪成功發布")
        return (world, kid, event, gateway, service)
    }

    private func rosterMember(_ memberId: String, status: String) -> FamilyRosterPayload.Member {
        FamilyRosterPayload.Member(memberId: memberId, recordName: "family-\(code)-m-\(memberId)",
                                   status: status, firstSeenAt: canonicalClock)
    }

    private func memberRecord(events: [StarEvent]) -> MemberRecordDTO {
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = member
        record.memberId = member
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.schemaV = MemberRecordPlanner.schemaVersion
        record.starEventsJSON = StarEvent.encodeList(events, encoder: MemberRecordCoder.encoder)
        record.recordChangeTag = "tag-1"
        record.modificationDate = Date()
        record.updatedAt = Date()
        return record
    }

    private func legacyOverwrite(childId: UUID) -> CreatorLegacyOverwrite {
        CreatorLegacyOverwrite(
            deviceName: "舊 iPad", writtenAt: canonicalClock,
            children: [CreatorLegacyOverwrite.ChildDiff(
                childId: childId,
                recorded: StarsWrittenEntry(currentStars: 42, totalStarsEarned: 50,
                                            starsUpdatedAt: canonicalClock),
                current: StarsValue(currentStars: 37, totalStarsEarned: 45,
                                    starsUpdatedAt: canonicalClock))])
    }

    private func saveTrustedConfig(on: Bool, generation: Int64, heldHours: Int64? = 24) {
        AppConfigCache(
            config: AppConfigDTO(memberSyncEnabled: on, generation: generation, minBuild: 0,
                                 heldChildDeletionHours: heldHours, note: nil, updatedAt: Date(),
                                 creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                                 lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName),
            verdict: AppConfigSwitch.Verdict.trusted.storageValue, fetchedAt: Date(),
            lastKnownMinBuild: 0, lastKnownGeneration: generation
        ).save(to: .standard)
    }

    // MARK: - 讀伺服器上的結果

    private func serverApplied(_ gateway: FakeFamilyCloudGateway) async throws -> AppliedStarEventSet {
        let fields = await gateway.fields(of: familyName)
        return AppliedStarEventSet.unpack(fields[FamilyRecordExtras.Key.appliedStarEvents]?.dataValue)
    }

    private func serverDecided(_ gateway: FakeFamilyCloudGateway) async throws -> DecidedStarEventSet {
        let fields = await gateway.fields(of: familyName)
        return DecidedStarEventSet.unpack(fields[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue)
    }
}
