import CloudKit
import StoreKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 6a 個 PR：建立者路線的**行為**測試（規格 §3.2 八步、§3.4、§4.3、§4.4 I2、§7.1、§9 的
/// F1／F2／F15；SYNC_PR6A_DESIGN.md §2、§7、§8、§9）。
///
/// 和 `MemberRouteTests` 同一種切法：用 `CloudKitSyncService(gateway:outbox:creatorStore:)` 把真的那一條
/// 路跑完，斷言的是對外行為（gateway 呼叫序列、寫上去的欄位、本機 store、旗標、回傳值）。
/// `CreatorPublishTests` 驗的是零件（步驟 5–7 的純函式與 publisher）；這裡驗的是零件有沒有被接成一條線
/// ——上一輪驗收 FAIL 的主因正是「零件齊全、產品碼呼叫點為 0」。
///
/// | 鐵則 | 這裡的測試 |
/// |---|---|
/// | 開關關閉時和 1.16 逐字相同（含 AppConfig 說「關」而記錄上沒有 extSyncState） | `testSwitchOffKeepsTheExact116CallSequence`、`testTrustedOffConfigWithNoSyncStateWritesNothingExtra` |
/// | 星星基準一律伺服器值，衝突重試用較新的記錄重建 B | `testConflictRetryRebuildsTheBaselineFromTheFresherRecord` |
/// | 先寫成功再改本機 | `testWriteFailureLeavesLocalStarsOutboxAndMirrorUntouched` |
/// | 每一份成員記錄合併前都呼叫 mayStillMerge（F15） | `testFamilyGoneMidBatchNeverPublishes` |
/// | 成員事件被套用、內容合併、名單前進（§3.2 步驟 3–7 接成一條線） | `testActiveMemberEventsAreAppliedContentMergedAndRosterAdvanced` |
/// | 等家長決定刪除的小孩不算「已知」：事件留成 held、不進 A，［保留］後才套用（§4.5、I5） | `testEventsForAChildParkedByAMemberTombstoneAreHeldUntilTheParentKeepsHim` |
/// | ［保留］那一輪 B[X] 從 `extStarsWritten` 的基準暫存補回，不是 0（設計 §5.5；F2 第二層） | 同上（初值 20／30 → 25／35）、`testCreatorsOwnHeldEventIsAppliedTogetherWithTheMembersAfterKeep` |
/// | ［刪除］之後暫存停掉、held 事件保留（建立者自己的 90 天過期、過期在回合開頭做；成員的等墓碑滿 90 天由 3a 以略過結案，見 `HeldEventResolutionTests`）（§4.4 I5、§4.5） | `testConfirmingTheDeletionDropsTheParkedBaselineButKeepsHeldEventsForExpiry`、`testOutboxEventsOlderThan90DaysExpireAtTheStartOfTheRound` |
/// | 另一台建立者裝置（本機從沒有 X）續帶暫存、不進 dataJSON；這台持有 vault（刪除紀錄指向這台）→ vault 過期後照樣丟（設計 §5.5 的續帶；1.17.2 6b） | `testAnotherCreatorDeviceThatNeverHadTheChildCarriesHisStashForward`、`testTheDeletingDeviceDropsAStashAnotherDeviceCarriedForward` |
@MainActor
final class CreatorRouteTests: XCTestCase {

    private let code = "TESTCODE01"
    /// 這台＝釘住的建立者＝記錄的建立者。
    private let me = "_creator_A"
    private let member = "_member_B"
    private let otherMember = "_member_C"
    private let epoch = "ep-1"
    private var familyName: String { "family-\(code)" }
    private var tombstoneName: String { "family-\(code)-tombstone" }
    private var memberName: String { "family-\(code)-m-\(member)" }
    private var otherMemberName: String { "family-\(code)-m-\(otherMember)" }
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
         // PR7 §4.8 出處與［加進家庭］安全閘：每輪重算都會寫，別讓同代碼的其他測試類別讀到。
         SelfWrittenStars.key(code: code),
         StarSiblingWriters.key(code: code),
         // PR7 驗收 UI 接線：成員狀態卡的兩個一次性提示（被略過、過期）。
         SkippedStarEventsNotice.key(code: code),
         SeenExpiredStarEvents.key(code: code),
         MemberDiscoveryThrottle.key(code: code),
         MemberRecordLabel.key(for: code),
         // 實測前必修 E：舊版覆寫的持久層（建立者路線偵測到才寫）。
         LegacyOverwriteStore.key(code: code),
         // F30：開關關閉期間擋住「拒絕」的持久清單（建立者路線每輪寫）。
         RedemptionDenyHold.key(code: code)]
    }

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = Dictionary(uniqueKeysWithValues: touchedKeys.map { ($0, defaults.object(forKey: $0)) })
        for key in touchedKeys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        // 建立者路線的前提：釘住的建立者就是這台。
        _ = FamilyCreatorPin.pinIfAbsent(me, code: code)
        ICloudSignInTestOverride.forced = true
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CreatorRouteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        outbox = StarEventOutbox(directory: directory)
        store = CreatorSyncStore(directory: directory)
        // 記錄器和服務共用同一個暫存 outbox：建立者在這台記的事件才會被這一輪發布。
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

    // MARK: - 1. 開關關閉：和 1.16 逐字相同

    /// 釘住的建立者是這台、伺服器上沒有 extSyncState：呼叫序列必須和 1.16 逐字相同，寫上去的剛好四個 key。
    func testSwitchOffKeepsTheExact116CallSequence() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: me)

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "saveFamilyRecord"],
                       "1.16 的序列：刪除標記 → 家庭記錄 → 條件寫入，連身分都不問")
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName"])
        XCTAssertFalse(StarEventRecorder.shared.isRecording)
        XCTAssertNil(MemberSyncState.load(code: code), "開關從沒開過：連一次 UserDefaults 寫入都不該有")
    }

    /// 鐵則的邊角：Austin 的 AppConfig 記錄存在但是「關」（預設值）、記錄上又還沒有 extSyncState
    /// ——建立者**不可以**因此多寫一個 `extSyncState.on = false`。開關從沒開過的家庭一個位元都不多。
    func testTrustedOffConfigWithNoSyncStateWritesNothingExtra() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: me)
        saveTrustedConfig(on: false, generation: 0)

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "saveFamilyRecord"])
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName"],
                       "記錄上沒有 extSyncState 而 AppConfig 是關閉 → 什麼 ext 都不寫")
    }

    // MARK: - 2. 建立者路線：寫 family-<code> 且回 true（§3.2 ⑥⑧）

    /// 成員 0 人、發現查詢已在節流內：和 1.16 只差一次身分查詢；ext 和 dataJSON 在**同一次**寫入。
    func testCreatorRouteWithNoMembersPublishesInOneSaveAndReturnsTrue() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world)
        MemberDiscoveryThrottle.save(MemberDiscoveryThrottle.State(lastQueryAt: Date()), code: code)
        // 1.17.1 第二輪 F14：冷啟動已經讀過 AppConfig（記錄不存在 → unverifiable）的常態；沒有快取時同步路徑會先補讀一次。
        AppConfigCache(config: nil, verdict: AppConfigSwitch.Verdict.unverifiable.storageValue,
                       fetchedAt: Date()).save(to: .standard)

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded, "⑧：只有 family-<code> 條件寫入成功才回 true")
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "currentUserRecordName", "saveFamilyRecord"],
                       "成員 0 人時和 1.16 只差一次身分查詢（名單空 → 不批次讀；節流內 → 不查詢）")
        let writes = await gateway.savedFields
        XCTAssertEqual(writes.count, 1, "I2：整輪只有一次條件寫入")
        let keys = Set(try XCTUnwrap(writes.last).fields.keys)
        for key in ["familyCode", "dataJSON", "updatedAt", "deviceName",
                    FamilyRecordExtras.Key.epoch, FamilyRecordExtras.Key.appliedStarEvents,
                    FamilyRecordExtras.Key.roster, FamilyRecordExtras.Key.syncState,
                    FamilyRecordExtras.Key.dataHash, FamilyRecordExtras.Key.starsWritten] {
            XCTAssertTrue(keys.contains(key), "同一次寫入要帶 \(key)")
        }
        XCTAssertNotNil(service.lastSyncTime)
        XCTAssertNil(service.syncError)
        // 設計 §7.2：建立者的記錄器已啟用，epoch 取伺服器上的、role 是 creator。
        XCTAssertTrue(StarEventRecorder.shared.isRecording)
        XCTAssertEqual(StarEventRecorder.shared.session?.epoch, epoch)
        XCTAssertEqual(StarEventRecorder.shared.session?.by, StarEvent.creatorAuthor)
        let state = try XCTUnwrap(MemberSyncState.load(code: code))
        XCTAssertEqual(state.role, FamilySyncRoute.creator.diagnosticName)
        XCTAssertTrue(state.activated)
        XCTAssertNotNil(store.loadMirror(code: code), "⑦：寫成功之後才有鏡像")
        XCTAssertFalse(service.creatorExtrasRebuilt, "第一次啟用不是「被舊版重建」")
    }

    /// §3.4：發現查詢把不在名單上的成員加成 pending（不合併內容），10 分鐘內第二輪不再查。
    func testDiscoveryAddsAPendingMemberAndIsThrottled() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world)
        let event = memberEvent(child: kid.id, delta: 5)
        await gateway.setMemberRecord(memberRecord(events: [event]))

        let service = makeService(gateway)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let queries = await gateway.memberQueries
        XCTAssertEqual(queries, [FakeFamilyCloudGateway.MemberQuery(familyCode: code, limit: MemberRecordStore.queryLimit)])
        let fetchesFirstRound = await gateway.callCount("fetchMemberRecords")
        XCTAssertEqual(fetchesFirstRound, 0, "名單在讀取時是空的，沒有人可以批次讀")
        let roster = try await serverRoster(gateway)
        XCTAssertEqual(roster.status(memberId: member), MemberRosterStatus.pending)
        XCTAssertEqual(kid.currentStars, 0, "pending 的成員：內容不合併、事件不套用")
        let appliedFirstRound = try await serverApplied(gateway)
        XCTAssertFalse(appliedFirstRound.contains(event.id))

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let queriesAfter = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(queriesAfter, 1, "10 分鐘內不再查")
        let batches = await gateway.memberFetchBatches
        XCTAssertEqual(batches, [[memberName]], "pending 也在批次讀清單裡（記 lastSeenAt）")
        let after = try await serverRoster(gateway)
        XCTAssertEqual(after.status(memberId: member), MemberRosterStatus.pending, "合併流程永遠不改 status")
        XCTAssertNotNil(after.member(memberId: member)?.lastSeenAt)
        XCTAssertEqual(kid.currentStars, 0)
    }

    // MARK: - 3. 成員事件被套用、內容合併、名單前進（§3.2 ③④⑤⑥⑦ 接成一條線）

    func testActiveMemberEventsAreAppliedContentMergedAndRosterAdvanced() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        // 成員手上：同一個小孩星星是 99（要被中和掉）、多了一個成員新建的小孩「小寶」。
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, clone in
            clone.currentStars = 99
            clone.totalStarsEarned = 99
            clone.starsUpdatedAt = Date()
            let newborn = UserProfile(family: family2, name: "小寶", role: .child, avatarName: "figure.child")
            newborn.currentStars = 50
            newborn.totalStarsEarned = 50
            return [newborn]
        }
        let event = memberEvent(child: kid.id, delta: 5)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, events: [event], tag: "tag-1"))

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let batches = await gateway.memberFetchBatches
        XCTAssertEqual(batches, [[memberName]], "③a：名單上的 active 成員以 recordID 批次讀")
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 1, "I2：一次條件寫入")
        // ⑤⑥：V ＝ B ＋ δ 寫進上傳快照（不是成員的 99，也不是 99＋5）。
        let published = try await serverSnapshot(gateway)
        let publishedKid = try XCTUnwrap(published.children.first { $0.id == kid.id })
        XCTAssertEqual(publishedKid.currentStars, 8)
        XCTAssertEqual(publishedKid.totalStarsEarned, 15)
        // (g)：成員新建的小孩內容合併進來，但星星群組中和成 0——星星只走事件。
        let newbornOnServer = try XCTUnwrap(published.children.first { $0.name == "小寶" })
        XCTAssertEqual(newbornOnServer.currentStars, 0)
        // A 與 dataJSON 同一次寫出。
        let applied = try await serverApplied(gateway)
        XCTAssertTrue(applied.contains(event.id))
        // ⑦：本機 store 用同一個值與同一個時鐘（線上格式只到秒）。
        XCTAssertEqual(kid.currentStars, 8)
        XCTAssertEqual(kid.totalStarsEarned, 15)
        XCTAssertEqual(kid.starsUpdatedAt?.timeIntervalSince1970 ?? 0,
                       publishedKid.starsUpdatedAt?.timeIntervalSince1970 ?? -1, accuracy: 1)
        let localNewborn = try XCTUnwrap((world.family.profiles ?? []).first { $0.name == "小寶" }, "④：內容合併進本機")
        XCTAssertEqual(localNewborn.currentStars, 0)
        // 名單：只有真的合併過內容的 active 成員前進 absorbedTag。
        let roster = try await serverRoster(gateway)
        XCTAssertEqual(roster.member(memberId: member)?.absorbedTag, "tag-1")
        XCTAssertEqual(roster.status(memberId: member), MemberRosterStatus.active)
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("applied=1"), true, service.creatorRoundDiagnostic ?? "nil")
    }

    /// 成員新建的小孩這一輪才合併進本機：合併之後他就在匯出快照裡（V 有落點），事件**同一輪**套用
    /// （規格 §4.5：成員新建小孩並在上面加星 → 星星群組中和成 0，星星全部由事件決定）。
    /// `knownChildIds` 從合併之後的匯出快照推，所以「合併進來」和「可以套用」是同一件事，
    /// 不必再等下一輪。第二輪記錄沒變（tag 相同）仍然解事件，但 id 已在 A → 不重複加（I3）。
    func testMemberCreatedChildEventsAreAppliedTheRoundHeIsMergedIn() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        var newbornId: UUID?
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, _ in
            let newborn = UserProfile(family: family2, name: "小寶", role: .child, avatarName: "figure.child")
            newborn.currentStars = 50      // 成員手上的星星值要被 (g) 中和掉，只有事件算數
            newborn.totalStarsEarned = 50
            newbornId = newborn.id
            return [newborn]
        }
        let event = memberEvent(child: try XCTUnwrap(newbornId), delta: 7)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, events: [event], tag: "tag-1"))
        let service = makeService(gateway)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        let newborn = try XCTUnwrap((world.family.profiles ?? []).first { $0.id == newbornId })
        XCTAssertEqual(newborn.currentStars, 7, "第一輪：小孩合併進來、在匯出快照裡 → 事件同一輪套用（0 ＋ 7，不是 50 ＋ 7）")
        XCTAssertEqual(newborn.totalStarsEarned, 7)
        let appliedFirst = try await serverApplied(gateway)
        XCTAssertTrue(appliedFirst.contains(event.id))
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("applied=1"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("held=0"), true, service.creatorRoundDiagnostic ?? "nil")
        let publishedFirst = try await serverSnapshot(gateway)
        XCTAssertEqual(publishedFirst.children.first { $0.id == newbornId }?.currentStars, 7)
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(newborn.currentStars, 7, "第二輪：記錄沒變（tag 相同）仍然解事件，id 已在 A → 不重複加")
        XCTAssertEqual(newborn.totalStarsEarned, 7)
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("applied=0"), true, service.creatorRoundDiagnostic ?? "nil")
        let publishedSecond = try await serverSnapshot(gateway)
        XCTAssertEqual(publishedSecond.children.first { $0.id == newbornId }?.currentStars, 7)
    }

    /// 規格 §4.5 最後兩列、I5（驗收發現的星星遺失）：成員 B 早上給小孩 X 加了 5 顆（e1），下午刪掉 X
    /// （標記也在 B 的記錄裡）。建立者晚上同步：X 被成員的標記判死 → park 進 `PendingChildDeletions`
    /// 等家長決定，匯出快照沒有他 ⇒ **e1 不能套用**：套進 V 沒有落點、id 又記進 A，成員端看到 id 在 A
    /// 就清掉 outbox，家長隔天按［保留］時那 5 顆永遠回不來。正確的結局：e1 留成 `heldForMissingChild`、
    /// 不進 A、本機不動；家長按［保留］（走產品碼 `PendingChildDeletionDecision.keep`）之後下一輪——
    /// 成員記錄一個位元都沒變、tag 相同也照樣解事件（設計 §8.2 風險 3）——才套用。
    ///
    /// **第二層（複驗發現）**：park 那一輪的匯出排除 X，之後 dataJSON 就沒有他；［保留］那一輪 B 沒有 X，
    /// ledger 拿 0 當基準 → V ＝ 0 ＋ 5，X 原本的星星整組遺失，本機 20 對不上又被判成 §4.8 無法解釋
    /// （伺服器 5、本機 20、unexplained=1）。所以小孩初值刻意不是 0（20／30）——0 ＋ 5 剛好等於正解，
    /// 看不出基準遺失。正解 25／35，兩邊都要是，unexplained 要是 0；基準來自 park 那一輪留在
    /// `extStarsWritten` 的暫存（設計 §5.5）。
    func testEventsForAChildParkedByAMemberTombstoneAreHeldUntilTheParentKeepsHim() async throws {
        saveTrustedConfig(on: true, generation: 1, heldHours: 0)   // 6b：這裡測 park 之後的記帳，延遲關掉
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        // 小孩的活動時鐘固定在過去：成員「下午」寫的標記（now）一定比它新 → 合併時判死。
        kid.updatedAt = canonicalClock
        kid.currentStars = 20
        kid.totalStarsEarned = 30
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        // 成員手上：X 已經刪掉（帶刪除標記），同一份記錄還帶著早上給 X 加 5 顆的事件。
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, clone in
            family2.appendTombstone(id: clone.id, kind: .profile)
            clone.modelContext?.delete(clone)
            return []
        }
        XCTAssertFalse(memberSnapshot.children.contains { $0.id == kid.id })
        XCTAssertTrue(memberSnapshot.tombstones?.contains { $0.id == kid.id } ?? false)
        let event = memberEvent(child: kid.id, delta: 5)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, events: [event], tag: "tag-1"))
        let service = makeService(gateway)

        // 第一輪：X 被 park，e1 留著、不進 A、本機不動。
        let uploadedFirst = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploadedFirst)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kid.id), "成員的標記把 X 判死 → park、等家長決定")
        XCTAssertTrue((world.family.profiles ?? []).contains { $0.id == kid.id }, "park 不是刪：X 還在 store 裡")
        let appliedFirst = try await serverApplied(gateway)
        XCTAssertFalse(appliedFirst.contains(event.id), "e1 不能進 A：V 沒有 X 的落點")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("held=1"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("applied=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(kid.currentStars, 20, "本機不動")
        XCTAssertEqual(kid.totalStarsEarned, 30)
        XCTAssertEqual(kid.starsUpdatedAt, canonicalClock)
        let publishedFirst = try await serverSnapshot(gateway)
        XCTAssertFalse(publishedFirst.children.contains { $0.id == kid.id }, "等家長決定的小孩不上傳")
        XCTAssertTrue(publishedFirst.tombstones?.contains { $0.id == kid.id } ?? false, "成員的標記併進 canonical")
        let carriedFirst = try await serverStarsWritten(gateway)
        XCTAssertEqual(carriedFirst[kid.id]?.currentStars, 20, "park 那一輪：X 在 B 裡的值留在 extStarsWritten 當基準暫存")
        XCTAssertEqual(carriedFirst[kid.id]?.totalStarsEarned, 30)
        XCTAssertEqual(carriedFirst[kid.id]?.starsUpdatedAt.timeIntervalSince1970 ?? 0,
                       canonicalClock.timeIntervalSince1970, accuracy: 1)
        let rosterFirst = try await serverRoster(gateway)
        XCTAssertEqual(rosterFirst.member(memberId: member)?.absorbedTag, "tag-1", "內容已吸收：第二輪只解事件")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)

        // 家長按［保留］：走產品碼那一條（updatedAt 推到標記之後、拿掉這台的標記、移出清單）。
        try PendingChildDeletionDecision.keep(kid, family: world.family, context: world.context)
        XCTAssertFalse(PendingChildDeletions.ids().contains(kid.id))

        // 第二輪：成員記錄沒變（tag 相同）→ 只解事件；X 回到匯出快照、dataJSON 沒有他 → B[X] 從暫存補回
        // 20／30，e1 這一輪套用 → 25／35。
        let uploadedSecond = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploadedSecond)
        XCTAssertFalse(PendingChildDeletions.ids().contains(kid.id), "保留之後不會再被同一個標記 park 回去")
        XCTAssertEqual(kid.currentStars, 25, "第二輪：B[X] ＝ 暫存的 20，e1 套用 → 25（不是 0 ＋ 5）")
        XCTAssertEqual(kid.totalStarsEarned, 35)
        let appliedSecond = try await serverApplied(gateway)
        XCTAssertTrue(appliedSecond.contains(event.id))
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("applied=1"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("held=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("unexplained=0"), true, service.creatorRoundDiagnostic ?? "nil")
        let publishedSecond = try await serverSnapshot(gateway)
        let kidOnServer = try XCTUnwrap(publishedSecond.children.first { $0.id == kid.id }, "保留後 X 重新上傳")
        XCTAssertEqual(kidOnServer.currentStars, 25)
        XCTAssertEqual(kidOnServer.totalStarsEarned, 35)
        XCTAssertEqual(kid.starsUpdatedAt?.timeIntervalSince1970 ?? 0,
                       kidOnServer.starsUpdatedAt?.timeIntervalSince1970 ?? -1, accuracy: 1,
                       "本機和上傳的那一份同一個星星時鐘（§4.3）")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty, "20 對得上暫存的基準，不是無法解釋的差異")
        let carriedSecond = try await serverStarsWritten(gateway)
        XCTAssertEqual(carriedSecond[kid.id]?.currentStars, 25, "X 回到快照後 extStarsWritten 照快照重算")
    }

    /// (c2)：建立者自己在這台也給 X 加過 3 顆（e0 在 outbox、本機已經照 PointsService 改成 23／33），
    /// 成員的記錄帶著 X 的標記和 e1（+5）。park 那一輪 e0 與 e1 都留成 held——e0 留在 outbox（步驟 7 只清
    /// 進 A／已決定的）。家長按［保留］後兩筆同一輪套用：V ＝ 20 ＋ 3 ＋ 5 ＝ 28／38，本機和伺服器都是，
    /// A 含兩個 id，outbox 清掉 e0。修法前是 0 ＋ 3 ＋ 5 ＝ 8。這一條同時擋掉「保留那一輪先上傳本機值、
    /// 事件再 held 一輪」的錯誤修法：本機 23 已含 e0，拿它當基準再套 e0 就是重複加星（F1）。
    func testCreatorsOwnHeldEventIsAppliedTogetherWithTheMembersAfterKeep() async throws {
        saveTrustedConfig(on: true, generation: 1, heldHours: 0)   // 6b：延遲關掉
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.currentStars = 20
        kid.totalStarsEarned = 30
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        // 家長在這台給 X 加了 3 顆：事件已在 outbox（committed），本機也已經照 PointsService 改了
        // （星星時鐘比 canonical 新，但 updatedAt 沒動——成員的標記仍然比 X 的活動時鐘新）。
        let own = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 3, dTot: 3,
                                    ep: epoch, by: StarEvent.creatorAuthor)
        try outbox.appendPending(own, code: code, epoch: epoch)
        try outbox.commit(ids: [own.id], code: code)
        kid.currentStars = 23
        kid.totalStarsEarned = 33
        kid.starsUpdatedAt = canonicalClock.addingTimeInterval(60)
        try world.context.save()
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, clone in
            family2.appendTombstone(id: clone.id, kind: .profile)
            clone.modelContext?.delete(clone)
            return []
        }
        let event = memberEvent(child: kid.id, delta: 5)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, events: [event], tag: "tag-1"))
        let service = makeService(gateway)

        // 第一輪：X 被 park，e0 與 e1 都 held、都不進 A；e0 留在 outbox；本機不動；暫存 20／30。
        let uploadedFirst = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploadedFirst)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kid.id))
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("held=2"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("applied=0"), true, service.creatorRoundDiagnostic ?? "nil")
        let appliedFirst = try await serverApplied(gateway)
        XCTAssertFalse(appliedFirst.contains(own.id))
        XCTAssertFalse(appliedFirst.contains(event.id))
        XCTAssertEqual(outbox.allEvents(code: code).map(\.event.id), [own.id], "held 的自家事件留在 outbox")
        XCTAssertEqual(kid.currentStars, 23)
        XCTAssertEqual(kid.totalStarsEarned, 33)
        let carried = try await serverStarsWritten(gateway)
        XCTAssertEqual(carried[kid.id]?.currentStars, 20, "暫存的是 B 裡的 canonical 值，不是含 e0 的本機 23")
        XCTAssertEqual(carried[kid.id]?.totalStarsEarned, 30)
        let publishedFirst = try await serverSnapshot(gateway)
        XCTAssertFalse(publishedFirst.children.contains { $0.id == kid.id })
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)

        try PendingChildDeletionDecision.keep(kid, family: world.family, context: world.context)

        // 第二輪：B[X] ＝ 20／30（暫存），e0 ＋ e1 同一輪套用 → 28／38；§4.8 的比對對象是 B ＋ e0 ＝ 23，
        // 本機 23 對得上 → 不是無法解釋，寫回 V。
        let uploadedSecond = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploadedSecond)
        XCTAssertEqual(kid.currentStars, 28, "20 ＋ 3 ＋ 5（修法前 0 ＋ 3 ＋ 5 ＝ 8）")
        XCTAssertEqual(kid.totalStarsEarned, 38)
        let appliedSecond = try await serverApplied(gateway)
        XCTAssertTrue(appliedSecond.contains(own.id))
        XCTAssertTrue(appliedSecond.contains(event.id))
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("applied=2"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("held=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("unexplained=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "e0 進了 A → 步驟 7 清掉")
        let publishedSecond = try await serverSnapshot(gateway)
        let kidOnServer = try XCTUnwrap(publishedSecond.children.first { $0.id == kid.id })
        XCTAssertEqual(kidOnServer.currentStars, 28)
        XCTAssertEqual(kidOnServer.totalStarsEarned, 38)
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)
    }

    /// 家長按［刪除］（走產品碼 `PendingChildDeletionDecision.confirmDelete`）：X 從 store 消失、標記寫進本機。
    /// 6b（設計 §5.3、P2）：X 的 vault 檔還在 30 天內 → 仍算 `parkedChildIds`，基準暫存**繼續留**在
    /// `extStarsWritten`（vault 復原時 B[X] 才不會從 0 起算）；vault 過期（31 天）之後的那一輪才拿掉——1.17.2 6b：
    /// 因為記錄上 X 的刪除紀錄 vaultRef 指向這台（這台持有 vault）；指向別台或沒有 vaultRef 的會照「不認得」續帶。
    /// e0／e1 仍然是候選、仍然 held（I5：不進 A、不靜默消失），e0 留在 outbox。1.17.3 3a：「保留到 90 天過期」只對建立者自己的
    /// 事件（e0）成立；成員的事件（e1）要等小孩**永久刪除**（墓碑滿 90 天、刪除紀錄與 vault 都過期等六個條件）才由建立者以略過
    /// 結案——這裡墓碑是當下、刪除紀錄還在，所以 `held=2` 照舊（`HeldEventResolutionTests`）。
    func testConfirmingTheDeletionDropsTheParkedBaselineButKeepsHeldEventsForExpiry() async throws {
        saveTrustedConfig(on: true, generation: 1, heldHours: 0)   // 6b：延遲關掉
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let kidId = kid.id
        kid.updatedAt = canonicalClock
        kid.currentStars = 20
        kid.totalStarsEarned = 30
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        let own = StarEvent.general(src: StarEventSource.adjustment(), child: kidId, dCur: 3, dTot: 3,
                                    ep: epoch, by: StarEvent.creatorAuthor)
        try outbox.appendPending(own, code: code, epoch: epoch)
        try outbox.commit(ids: [own.id], code: code)
        kid.currentStars = 23
        kid.totalStarsEarned = 33
        kid.starsUpdatedAt = canonicalClock.addingTimeInterval(60)
        try world.context.save()
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, clone in
            family2.appendTombstone(id: clone.id, kind: .profile)
            clone.modelContext?.delete(clone)
            return []
        }
        let event = memberEvent(child: kidId, delta: 5)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, events: [event], tag: "tag-1"))
        let service = makeService(gateway)

        let uploadedPark = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploadedPark)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kidId))
        let carriedWhileParked = try await serverStarsWritten(gateway)
        XCTAssertEqual(carriedWhileParked[kidId]?.currentStars, 20, "park：暫存在")

        // 家長按［刪除］：走產品碼那一條（寫標記、刪列、移出清單）。
        try PendingChildDeletionDecision.confirmDelete(kid, family: world.family, context: world.context)
        XCTAssertFalse(PendingChildDeletions.ids().contains(kidId))
        XCTAssertFalse((world.family.profiles ?? []).contains { $0.id == kidId }, "刪除是真的刪")

        let uploadedAfterDelete = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploadedAfterDelete)
        let carriedAfterDelete = try await serverStarsWritten(gateway)
        XCTAssertEqual(carriedAfterDelete[kidId]?.currentStars, 20, "vault 還在 30 天內 → 暫存繼續留（6b P2）")
        let publishedAfterDelete = try await serverSnapshot(gateway)
        XCTAssertFalse(publishedAfterDelete.children.contains { $0.id == kidId })
        XCTAssertTrue(publishedAfterDelete.tombstones?.contains { $0.id == kidId } ?? false)
        let applied = try await serverApplied(gateway)
        XCTAssertFalse(applied.contains(own.id), "小孩不在 → 事件不進 A（I5）")
        XCTAssertFalse(applied.contains(event.id))
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("held=2"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("applied=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(outbox.allEvents(code: code).map(\.event.id), [own.id], "held 的事件留在 outbox，等 90 天過期")
        XCTAssertTrue(outbox.expiredEvents(code: code).isEmpty, "還沒 90 天，不能提早過期")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)

        // vault 過期（31 天後的回合開頭修剪掉）：X 不再 parked、這台認得他、刪除紀錄指向這台的 vault → 暫存這一輪才停掉。
        let vault = DeletionVault.sibling(of: directory)
        XCTAssertEqual(vault.childIds(code: code, now: Date()), [kidId], "前置：偵測那一輪寫了 X 的 vault 檔")
        XCTAssertEqual(vault.prune(code: code, now: Date().addingTimeInterval(31 * 86_400)), 1)
        let uploadedAfterExpiry = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploadedAfterExpiry)
        let carriedAfterExpiry = try await serverStarsWritten(gateway)
        XCTAssertNil(carriedAfterExpiry[kidId], "vault 過期、不 parked、這台認得他 → 丟")
        XCTAssertEqual(outbox.allEvents(code: code).map(\.event.id), [own.id], "e0 仍然 held")
    }

    /// 複驗 F2 的邊角（設計 §5.5 的續帶）：建立者 Apple ID 的另一台 1.17（B 台）在 X 建立到被成員刪除的
    /// 整段期間都沒同步過，本機從來沒有 X。A 台 park X 並發布之後（dataJSON 沒有 X、extStarsWritten 有
    /// X＝20），B 台的下一輪：merge 沒有 X 可 park、`parkedChildIds` 是空的——修法前 extStarsWritten 就
    /// 不再帶 X，家長之後在 A 台按［保留］→ B[X]＝nil → V＝0＋5、本機 20 被判成無法解釋。現在 B 台認出
    /// 「記錄上有、我不認得」的暫存原樣續帶（不進 dataJSON、e1 照樣 held）、鏡像記下它是續帶的，所以 B 台
    /// 再跑一輪也不會把它當成「上一輪有、現在沒有＝我刪掉的」；A 台按［保留］得 25／35、unexplained＝0。
    func testAnotherCreatorDeviceThatNeverHadTheChildCarriesHisStashForward() async throws {
        let devices = try await parkOnDeviceAThenCarryOnDeviceB()
        let kid = devices.kid

        // B 台那一輪的結果：續帶、不進 dataJSON、e1 held、鏡像記下續帶。
        XCTAssertTrue(PendingChildDeletions.ids().isEmpty, "B 台沒有 X，merge 沒有東西可 park")
        XCTAssertFalse((devices.worldB.family.profiles ?? []).contains { $0.id == kid.id }, "B 台本機仍然沒有 X")
        let carriedByB = try await serverStarsWritten(devices.gateway)
        XCTAssertEqual(carriedByB[kid.id]?.currentStars, 20, "B 台不認得 X → 暫存原樣續帶")
        XCTAssertEqual(carriedByB[kid.id]?.totalStarsEarned, 30)
        let publishedByB = try await serverSnapshot(devices.gateway)
        XCTAssertFalse(publishedByB.children.contains { $0.id == kid.id }, "續帶不進 dataJSON")
        let appliedAfterB = try await serverApplied(devices.gateway)
        XCTAssertFalse(appliedAfterB.contains(devices.event.id), "e1 在 B 台照樣 held、不進 A")
        XCTAssertEqual(devices.serviceB.creatorRoundDiagnostic?.contains("held=1"), true,
                       devices.serviceB.creatorRoundDiagnostic ?? "nil")
        let mirrorB = try XCTUnwrap(devices.storeB.loadMirror(code: code))
        XCTAssertEqual(mirrorB.carriedForward, [kid.id], "B 台的鏡像記下：這一筆是續帶的、不是我認得的")
        XCTAssertFalse(mirrorB.recognizedChildIds.contains(kid.id))

        // B 台再跑一輪：拿著自己的鏡像仍然不算認得 → 還是續帶。
        let uploadedB2 = await devices.serviceB.syncAndWait(family: devices.worldB.family,
                                                            profiles: devices.worldB.profiles,
                                                            context: devices.worldB.context)
        XCTAssertTrue(uploadedB2)
        let carriedAgain = try await serverStarsWritten(devices.gateway)
        XCTAssertEqual(carriedAgain[kid.id]?.currentStars, 20, "第二輪照樣續帶")

        // 回到 A 台：家長按［保留］→ B[X] 從 B 台續帶的暫存補回 20，e1 套用 → 25／35。
        PendingChildDeletions.replace(with: devices.parkedOnA)
        try PendingChildDeletionDecision.keep(kid, family: devices.world.family, context: devices.world.context)
        let uploadedA2 = await devices.serviceA.syncAndWait(family: devices.world.family,
                                                            profiles: devices.world.profiles,
                                                            context: devices.world.context)
        XCTAssertTrue(uploadedA2)
        XCTAssertEqual(kid.currentStars, 25, "B[X] ＝ 續帶的 20，e1 套用 → 25（修法前 B 台洗掉暫存 → 0 ＋ 5）")
        XCTAssertEqual(kid.totalStarsEarned, 35)
        let appliedAfterKeep = try await serverApplied(devices.gateway)
        XCTAssertTrue(appliedAfterKeep.contains(devices.event.id))
        let publishedAfterKeep = try await serverSnapshot(devices.gateway)
        XCTAssertEqual(publishedAfterKeep.children.first { $0.id == kid.id }?.currentStars, 25)
        XCTAssertEqual(publishedAfterKeep.children.first { $0.id == kid.id }?.totalStarsEarned, 35)
        XCTAssertEqual(devices.serviceA.creatorRoundDiagnostic?.contains("unexplained=0"), true,
                       devices.serviceA.creatorRoundDiagnostic ?? "nil")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty, "20 對得上基準，不是無法解釋的差異")
    }

    /// 反向確認（跨裝置）：B 台續帶過的暫存，A 台按［刪除］之後——6b（P2）：A 台的 vault 還有 X（30 天）
    /// → 仍算 parked → 暫存留著、B 台也照樣續帶；A 台的 vault 過期之後那一輪才被丟（A 台的鏡像記得自己
    /// park 過 X，現在他既不在 store 也不在 vault，而且記錄上 X 的刪除紀錄 vaultRef 指向 A 台 ＝ A 台持有 vault、
    /// 家長決定刪除；1.17.2 6b。這個類別的兩台共用行程內同一個識別碼，所以 vaultRef 對 B 台也算「這台」——
    /// B 台本來就不認得 X，走的是「不認得」那條，不受影響）；B 台再跑一輪，記錄上已經沒有東西可續帶，鏡像的續帶集合也跟著清空。
    func testTheDeletingDeviceDropsAStashAnotherDeviceCarriedForward() async throws {
        let devices = try await parkOnDeviceAThenCarryOnDeviceB()
        let kid = devices.kid
        let kidId = kid.id
        let carriedByB = try await serverStarsWritten(devices.gateway)
        XCTAssertEqual(carriedByB[kidId]?.currentStars, 20, "前置：B 台續帶了")

        // 回到 A 台：家長按［刪除］（走產品碼那一條）。
        PendingChildDeletions.replace(with: devices.parkedOnA)
        XCTAssertEqual(store.loadMirror(code: code)?.recognizedChildIds.contains(kidId), true, "A 台的鏡像認得 X（自己 park 的）")
        try PendingChildDeletionDecision.confirmDelete(kid, family: devices.world.family, context: devices.world.context)
        XCTAssertFalse(PendingChildDeletions.ids().contains(kidId))
        let uploadedA2 = await devices.serviceA.syncAndWait(family: devices.world.family,
                                                            profiles: devices.world.profiles,
                                                            context: devices.world.context)
        XCTAssertTrue(uploadedA2)
        let afterDelete = try await serverStarsWritten(devices.gateway)
        XCTAssertEqual(afterDelete[kidId]?.currentStars, 20, "6b：A 台的 vault 還有 X → 暫存留著（P2）")
        XCTAssertEqual(store.loadMirror(code: code)?.starsWritten[kidId]?.currentStars, 20)
        XCTAssertTrue(store.loadMirror(code: code)?.carriedForward.isEmpty ?? false, "自己 vault 內的不算續帶")
        let appliedAfterDelete = try await serverApplied(devices.gateway)
        XCTAssertFalse(appliedAfterDelete.contains(devices.event.id), "e1 仍然 held（I5）")

        // B 台再跑一輪：記錄上還有 X 的暫存、刪除紀錄也還有他 → 照樣續帶。
        PendingChildDeletions.replace(with: [])
        let uploadedB2 = await devices.serviceB.syncAndWait(family: devices.worldB.family,
                                                            profiles: devices.worldB.profiles,
                                                            context: devices.worldB.context)
        XCTAssertTrue(uploadedB2)
        let afterB2 = try await serverStarsWritten(devices.gateway)
        XCTAssertEqual(afterB2[kidId]?.currentStars, 20)
        XCTAssertEqual(devices.storeB.loadMirror(code: code)?.carriedForward, [kidId])

        // A 台的 vault 過期（31 天）：A 台認得 X、現在既不在 store 也不在 vault、刪除紀錄指向 A 台的 vault → 丟，
        // 即使 B 台剛續帶過。
        let vaultA = DeletionVault.sibling(of: directory)
        XCTAssertEqual(vaultA.prune(code: code, now: Date().addingTimeInterval(31 * 86_400)), 1)
        let uploadedA3 = await devices.serviceA.syncAndWait(family: devices.world.family,
                                                            profiles: devices.world.profiles,
                                                            context: devices.world.context)
        XCTAssertTrue(uploadedA3)
        let afterExpiry = try await serverStarsWritten(devices.gateway)
        XCTAssertNil(afterExpiry[kidId], "A 台認得 X、現在沒有了 → 丟")
        XCTAssertEqual(store.loadMirror(code: code)?.starsWritten[kidId], nil)

        // B 台再跑一輪：記錄上沒有 X 的暫存，沒有東西可續帶；鏡像的續帶集合清空。
        let uploadedB3 = await devices.serviceB.syncAndWait(family: devices.worldB.family,
                                                            profiles: devices.worldB.profiles,
                                                            context: devices.worldB.context)
        XCTAssertTrue(uploadedB3)
        let afterB3 = try await serverStarsWritten(devices.gateway)
        XCTAssertNil(afterB3[kidId])
        XCTAssertEqual(devices.storeB.loadMirror(code: code)?.carriedForward, [])
    }

    /// §4.4 I5／§4.5：outbox 裡超過 90 天的事件在**回合開頭**移進 `expired`（`StarEventOutbox.expire`）。
    /// 建立者自己的事件 `serverSeenAt` 一律是 now，ledger 永遠不會判它過期——沒有這一步，指到已刪小孩的
    /// held 事件會永遠每輪當候選，指到還在的小孩的 91 天舊事件則會被套進 V（本機沒有它，又變成 §4.8 差異）。
    func testOutboxEventsOlderThan90DaysExpireAtTheStartOfTheRound() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world)
        let now = Date()
        // 91 天前的兩筆：一筆指到還在的小孩（+100，本機沒有反映它），一筆指到早就永久刪除的小孩。
        let staleOwn = StarEvent.general(src: "adj:stale-own", child: kid.id, dCur: 100, dTot: 100,
                                         ep: epoch, by: StarEvent.creatorAuthor,
                                         at: now.addingTimeInterval(-91 * 86_400), now: now)
        let staleOrphan = StarEvent.general(src: "adj:stale-orphan", child: UUID(), dCur: 4, dTot: 4,
                                            ep: epoch, by: StarEvent.creatorAuthor,
                                            at: now.addingTimeInterval(-91 * 86_400), now: now)
        // 今天的一筆：家長剛加 2 顆，本機已經是 2／2。
        let fresh = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 2, dTot: 2,
                                      ep: epoch, by: StarEvent.creatorAuthor)
        for event in [staleOwn, staleOrphan, fresh] { try outbox.appendPending(event, code: code, epoch: epoch) }
        try outbox.commit(ids: [staleOwn.id, staleOrphan.id, fresh.id], code: code)
        kid.currentStars = 2
        kid.totalStarsEarned = 2
        kid.starsUpdatedAt = now
        try world.context.save()
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded)

        XCTAssertEqual(Set(outbox.expiredEvents(code: code).map(\.id)), [staleOwn.id, staleOrphan.id],
                       "超過 90 天的移進 expired（有提示，不是靜默消失）")
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "今天那一筆進了 A 被清掉；過期的不在候選裡")
        let applied = try await serverApplied(gateway)
        XCTAssertTrue(applied.contains(fresh.id))
        XCTAssertFalse(applied.contains(staleOwn.id), "過期的事件不套用、不進 A")
        XCTAssertFalse(applied.contains(staleOrphan.id))
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("applied=1"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("held=0"), true, service.creatorRoundDiagnostic ?? "nil")
        XCTAssertEqual(kid.currentStars, 2, "0 ＋ 2；91 天前的 +100 沒有套上去")
        XCTAssertEqual(kid.totalStarsEarned, 2)
        let published = try await serverSnapshot(gateway)
        XCTAssertEqual(published.children.first { $0.id == kid.id }?.currentStars, 2)
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)
    }

    /// 1.17.1 第二輪 L2：建立者自己的 outbox 過期也要提示（以前只有成員路線有）：設定頁同步卡出現建立者版的文案，
    /// ［知道了］之後不再提示；同一個代碼的「已提示」集合和成員共用。
    func testCreatorExpiredOutboxEventsAreAnnouncedUntilAcknowledged() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world)
        let now = Date()
        let stale = StarEvent.general(src: "adj:stale-creator", child: kid.id, dCur: 3, dTot: 3,
                                      ep: epoch, by: StarEvent.creatorAuthor,
                                      at: now.addingTimeInterval(-91 * 86_400), now: now)
        try outbox.appendPending(stale, code: code, epoch: epoch)
        try outbox.commit(ids: [stale.id], code: code)
        let service = makeService(gateway)

        XCTAssertFalse(TwoWaySyncNoticesView.hasAny(service))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.creatorExpiredStarEvents, 1)
        XCTAssertEqual(service.memberExpiredStarEvents, 0, "成員版的提示不混用")
        XCTAssertTrue(TwoWaySyncNoticesView.hasAny(service), "設定頁同步卡會顯示")
        XCTAssertEqual(TwoWaySyncNoticeText.creatorExpired(1),
                       String(localized: "這台記下的 1 筆星星變動超過 90 天沒能發布到家庭資料，已不再嘗試。"))

        service.acknowledgeExpiredStarEvents()
        XCTAssertEqual(service.creatorExpiredStarEvents, 0)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.creatorExpiredStarEvents, 0, "看過就不再提示")
    }

    /// (c)：舊世代的事件不自動套用，列為等家長確認（§4.6、F17）。
    func testOldGenerationMemberEventsWaitForConfirmation() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        let stale = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 5, dTot: 5,
                                      ep: "ep-0", by: member)
        await gateway.setMemberRecord(memberRecord(events: [stale]))

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertEqual(kid.currentStars, 0, "ep ≠ extEpoch：不套用")
        let applied = try await serverApplied(gateway)
        XCTAssertFalse(applied.contains(stale.id))
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("confirm=1"), true, service.creatorRoundDiagnostic ?? "nil")
    }

    /// 實測前必修 C（端到端）：成員在扣星被略過之後按了「拒絕」——建立者這一輪不退星，
    /// 把退回以略過寫進 extDecidedStarEvents（和 V、A 同一次寫入），同步實驗室的
    /// creatorRound 看得到 `paired=1/0`。
    ///
    /// 負向對照（驗收時手動跑）：把 `StarEventLedger.apply` 第一趟的
    /// `if let debitId = pairedDebitId(of: event) { … }` 拿掉 → 這一支必翻紅（退回照單全收，多 4 顆）。
    func testMembersRefundOfASkippedSpendIsNotAppliedAndIsRecordedAsSkipped() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 10
        kid.totalStarsEarned = 20
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let redemption = UUID()
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
        var decided = DecidedStarEventSet()
        decided.record(spendId, .skipped, day: ExtDay.day(for: Date()))
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)],
                                decided: decided)
        let refund = StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: redemption), child: kid.id,
                                       dCur: 4, dTot: 0, ep: epoch, by: member)
        await gateway.setMemberRecord(memberRecord(events: [refund]))

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let published = try await serverSnapshot(gateway)
        XCTAssertEqual(published.children.first { $0.id == kid.id }?.currentStars, 10, "扣星沒扣過，退回也不退")
        XCTAssertEqual(kid.currentStars, 10)
        let extras = FamilyRecordExtras.decode(from: try await gateway.fetchFamilyRecord(name: familyName)).extras
        XCTAssertEqual(extras.decided.decision(for: refund.id), .skipped, "衍生的決定：和扣星一樣是略過")
        XCTAssertEqual(extras.decided.decision(for: spendId), .skipped)
        XCTAssertFalse(extras.applied.contains(refund.id))
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("paired=1/0"), true, service.creatorRoundDiagnostic ?? "nil")
    }

    // MARK: - 4. 建立者自己的 outbox（§3.2 ⑤⑦、§4.4 I5）

    func testCreatorOutboxEventIsPublishedThenRemoved() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world)
        // 家長在這台加了 2 顆：事件已經在 outbox（committed），本機也已經照 PointsService 改了。
        let own = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 2, dTot: 2,
                                    ep: epoch, by: StarEvent.creatorAuthor)
        try outbox.appendPending(own, code: code, epoch: epoch)
        try outbox.commit(ids: [own.id], code: code)
        kid.currentStars = 5
        kid.totalStarsEarned = 12
        kid.starsUpdatedAt = Date()
        try world.context.save()

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let published = try await serverSnapshot(gateway)
        XCTAssertEqual(published.children.first { $0.id == kid.id }?.currentStars, 5, "V ＝ B(3) ＋ 自己的 2")
        let applied = try await serverApplied(gateway)
        XCTAssertTrue(applied.contains(own.id))
        XCTAssertTrue(outbox.allEvents(code: code).isEmpty, "⑦：id 進了 A 才從 outbox 移除")
        XCTAssertEqual(kid.currentStars, 5, "本機值解釋得了（B ＋ 自己的事件），不留 §4.8 旗標")
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)
        let mirror = try XCTUnwrap(store.loadMirror(code: code))
        XCTAssertEqual(mirror.epoch, epoch)
        XCTAssertTrue(mirror.applied.contains(own.id))
    }

    // MARK: - 5. 先寫成功再改本機（F2）

    func testWriteFailureLeavesLocalStarsOutboxAndMirrorUntouched() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        let seededFields = await gateway.fields(of: familyName)
        let event = memberEvent(child: kid.id, delta: 5)
        await gateway.setMemberRecord(memberRecord(events: [event]))
        let own = StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 1, dTot: 1,
                                    ep: epoch, by: StarEvent.creatorAuthor)
        try outbox.appendPending(own, code: code, epoch: epoch)
        try outbox.commit(ids: [own.id], code: code)
        await gateway.setErrorAlways("saveFamilyRecord", FamilyCloudError(code: .networkUnavailable, message: "offline"))

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertEqual(kid.currentStars, 3, "寫入失敗：本機星星一格都不動")
        XCTAssertEqual(kid.totalStarsEarned, 10)
        XCTAssertEqual(outbox.allEvents(code: code).map(\.event.id), [own.id], "outbox 留著，下一輪再送")
        XCTAssertNil(store.loadMirror(code: code), "鏡像只在寫成功之後才寫")
        let afterFields = await gateway.fields(of: familyName)
        XCTAssertEqual(afterFields["dataJSON"], seededFields["dataJSON"], "伺服器沒變")
        XCTAssertEqual(service.syncError?.hasPrefix("同步失敗："), true, service.syncError ?? "nil")
        XCTAssertNil(service.lastSyncTime)
    }

    // MARK: - 6. 衝突重試：B 一定從較新的記錄重建（F1，設計 §8.1 風險 1）

    func testConflictRetryRebuildsTheBaselineFromTheFresherRecord() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let event = memberEvent(child: kid.id, delta: 5)
        // 「別台已經把同一批事件套進去了」的較新版本：星星 8／15，A 含這筆 id。
        kid.currentStars = 8
        kid.totalStarsEarned = 15
        kid.starsUpdatedAt = canonicalClock.addingTimeInterval(1)
        try world.context.save()
        let fresherData = try JSONEncoder.snapshotEncoder.encode(
            FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: []))
        var appliedOnServer = AppliedStarEventSet()
        appliedOnServer.insert(event.id, firstSeenDay: ExtDay.day(for: Date()))
        // 這一輪讀到的版本：星星 3／10、A 空。
        kid.currentStars = 3
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        await gateway.setMemberRecord(memberRecord(events: [event]))
        await gateway.setConflicts(1, serverFields: [
            "dataJSON": .data(fresherData),
            FamilyRecordExtras.Key.appliedStarEvents: .data(appliedOnServer.packed())
        ])

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 2, "一次衝突 ＋ 一次成功")
        let fetches = await gateway.callCount("fetchMemberRecords")
        XCTAssertEqual(fetches, 1, "衝突重試不重讀成員記錄")
        let published = try await serverSnapshot(gateway)
        XCTAssertEqual(published.children.first { $0.id == kid.id }?.currentStars, 8,
                       "B 從較新的記錄（8）重建、id 已在 A → 不再加：是 8 不是 13")
        XCTAssertEqual(kid.currentStars, 8)
        XCTAssertEqual(kid.totalStarsEarned, 15)
    }

    // MARK: - 7. 重入（F15）

    /// 批次讀成員記錄期間家長離開了家庭（代碼被清掉）：這一輪什麼都不可以寫、也不能 crash。
    func testFamilyGoneMidBatchNeverPublishes() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        await gateway.setMemberRecord(memberRecord(events: [memberEvent(child: kid.id, delta: 5)]))
        MemberDiscoveryThrottle.save(MemberDiscoveryThrottle.State(lastQueryAt: Date()), code: code)
        // 每個呼叫 300 ms：Fake 在進入 fetchMemberRecords 時先記下呼叫再睡——趁它睡的時候清掉代碼。
        await gateway.setDelay(.milliseconds(300))

        let service = makeService(gateway)
        let running = Task { @MainActor in
            await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        }
        var reachedBatch = false
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(20))
            let calls = await gateway.calls
            if calls.last == "fetchMemberRecords" { reachedBatch = true; break }
        }
        XCTAssertTrue(reachedBatch, "前提：真的已經在批次讀成員記錄")
        UserDefaults.standard.removeObject(forKey: "familyCode")   // ← 離開家庭／清除這台（批次讀還在等回應）
        let uploaded = await running.value

        XCTAssertFalse(uploaded)
        let batches = await gateway.memberFetchBatches
        XCTAssertEqual(batches.count, 1, "批次讀真的送出去了（回來之後才發現代碼換了）")
        let writes = await gateway.savedFields
        XCTAssertTrue(writes.isEmpty, "代碼換掉之後一個位元都不可以寫")
        XCTAssertEqual(kid.currentStars, 0, "本機也一格都沒動")
    }

    // MARK: - 8. 版本閘門（照 1.16）

    func testNewerServerSnapshotBlocksTheCreatorRoute() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        let fromTheFuture = Data(#"{"version":99,"familyName":"未來"}"#.utf8)
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: true, generation: 1, decidedAt: Date())
        var fields = extras.encodedFields()
        fields["dataJSON"] = .data(fromTheFuture)
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: me)

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        XCTAssertTrue(service.syncBlockedNeedsUpgrade)
        let writes = await gateway.savedFields
        XCTAssertTrue(writes.isEmpty, "不可以用舊格式覆寫新版寫的資料")
        let fetches = await gateway.callCount("fetchMemberRecords")
        XCTAssertEqual(fetches, 0, "整輪停在 ②，成員記錄也不讀")
        let queries = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(queries, 0)
    }

    // MARK: - 9. 名單：記錄已不在、批次讀逐筆失敗（§3.2 ③a）

    func testMissingMemberRecordIsMarkedButKeptOnTheRoster() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        // 記錄不存在（成員離開或換了 Apple ID）。

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let batches = await gateway.memberFetchBatches
        XCTAssertEqual(batches, [[memberName]])
        let roster = try await serverRoster(gateway)
        XCTAssertNotNil(roster.member(memberId: member)?.missingSince, "標記「記錄已不在」")
        XCTAssertEqual(roster.status(memberId: member), MemberRosterStatus.active, "不從名單刪掉，交給家長決定")
    }

    /// partialFailure 逐筆：一位讀失敗（不是 unknownItem）只略過那一位、下一輪再讀；另一位照常合併。
    func testPartialFetchFailureSkipsOnlyThatMember() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [
            rosterMember(member, status: MemberRosterStatus.active),
            rosterMember(otherMember, status: MemberRosterStatus.active)
        ])
        let fromB = memberEvent(child: kid.id, delta: 5)
        await gateway.setMemberRecord(memberRecord(events: [fromB], tag: "tag-B"))
        var fromC = memberRecord(events: [StarEvent.general(src: StarEventSource.adjustment(), child: kid.id,
                                                             dCur: 9, dTot: 9, ep: epoch, by: otherMember)],
                                 tag: "tag-C")
        fromC.recordName = otherMemberName
        fromC.creatorUserRecordName = otherMember
        fromC.memberId = otherMember
        await gateway.setMemberRecord(fromC)
        await gateway.setMemberFetchError(otherMemberName, FamilyCloudError(code: .networkUnavailable, message: "flaky"), once: true)

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertEqual(kid.currentStars, 5, "B 的事件套用了，C 的這一輪略過")
        let roster = try await serverRoster(gateway)
        XCTAssertNil(roster.member(memberId: otherMember)?.absorbedTag, "讀失敗的那一位名單一格都不動")
        XCTAssertNil(roster.member(memberId: otherMember)?.missingSince, "讀失敗 ≠ 記錄不在")
        XCTAssertEqual(service.creatorRoundDiagnostic?.contains("skipped=1"), true, service.creatorRoundDiagnostic ?? "nil")
    }

    // MARK: - 10. 開關接線（設計 §7.1 B／C、§7.2）

    /// 雞生蛋的解：記錄上還沒有 extSyncState、這台手上有新鮮且驗證過的 AppConfig 說「開」
    /// → 走 1.16 的 read-merge-write，只多寫開關欄位（state-only），不讀成員、不套事件。
    /// 下一輪 extSyncState.on 已經在記錄上 → 才走完整的建立者路線。
    ///
    /// 雙向開啟 G5：「下一輪」現在在**同一次同步**裡補跑（`stateChangeFollowUp`）——以前要等下一次回前景或下一個修改，
    /// 開關剛打開時審核員與家長要多開關幾次 App。負向對照：拿掉 state-only 寫開之後的 `stateChangeFollowUp = true`
    /// → 第一次同步只有前四個呼叫、記錄器沒開，這一支必紅。
    func testStateOnlyPublishTurnsTheSwitchOnThenTheNextRoundTakesTheCreatorRoute() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: me)
        saveTrustedConfig(on: true, generation: 1)

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let calls = await gateway.calls
        XCTAssertEqual(Array(calls.prefix(4)), ["fetchFamilyRecord", "fetchFamilyRecord", "currentUserRecordName", "saveFamilyRecord"],
                       "state-only：和 1.16 只差一次身分查詢，不讀成員、不查詢")
        XCTAssertEqual(Array(calls.dropFirst(4)),
                       ["fetchFamilyRecord", "fetchFamilyRecord", "currentUserRecordName", "queryMemberRecords", "saveFamilyRecord"],
                       "G5：同一次同步補跑一輪完整的建立者路線（名單空 → 只有發現查詢）")
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "G5：開關寫開的那一次同步就啟用了記錄器")
        let after = await gateway.fields(of: familyName)
        let state = try JSONDecoder.snapshotDecoder.decode(ExtSyncState.self,
                                                           from: try XCTUnwrap(after[FamilyRecordExtras.Key.syncState]?.dataValue))
        XCTAssertTrue(state.on)
        XCTAssertEqual(state.generation, 1)
        let newEpoch = try XCTUnwrap(after[FamilyRecordExtras.Key.epoch]?.stringValue)
        XCTAssertFalse(newEpoch.isEmpty, "第一次開啟：建立 extEpoch")
        let dataJSON = try XCTUnwrap(after["dataJSON"]?.dataValue)
        XCTAssertEqual(after[FamilyRecordExtras.Key.dataHash]?.stringValue, FamilyRecordExtras.hash(ofDataJSON: dataJSON),
                       "§4.7：只要有 extEpoch 就維護 extDataHash")
        XCTAssertNotNil(after[FamilyRecordExtras.Key.starsWritten])
        XCTAssertFalse(service.creatorExtrasRebuilt, "第一次開啟不是「被舊版重建」")
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        XCTAssertEqual(StarEventRecorder.shared.session?.epoch, newEpoch, "epoch 一律取伺服器上的")
        XCTAssertEqual(MemberSyncState.load(code: code)?.role, FamilySyncRoute.creator.diagnosticName)

        // 之後一般的一輪：開關已經在記錄上、不必再寫，不多補（發現查詢在 10 分鐘節流內）。
        await gateway.reset()
        let second = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(second)
        let secondCalls = await gateway.calls
        XCTAssertEqual(secondCalls, ["fetchFamilyRecord", "fetchFamilyRecord", "currentUserRecordName", "saveFamilyRecord"],
                       "一般的建立者路線一輪，沒有補跑")
        XCTAssertTrue(StarEventRecorder.shared.isRecording)
    }

    /// 關閉方向：AppConfig 說「關」（kill switch）時 effectiveOn 已經是 false，建立者仍然要把
    /// `extSyncState.on = false` 寫出去，成員才會照 extSyncState 停下來；記錄器也要停。
    func testStateOnlyPublishWritesTheSwitchOffAndDeactivatesTheRecorder() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        await gateway.setMemberRecord(memberRecord(events: [memberEvent(child: kid.id, delta: 5)]))
        // 上一輪還是建立者路線：記錄器啟用中。
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: StarEvent.creatorAuthor),
                                          generation: 1, role: FamilySyncRoute.creator.diagnosticName)
        saveTrustedConfig(on: false, generation: 1)

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let fetches = await gateway.callCount("fetchMemberRecords")
        XCTAssertEqual(fetches, 0, "關閉：不讀成員、不套事件")
        let queries = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(queries, 0)
        let after = await gateway.fields(of: familyName)
        let state = try JSONDecoder.snapshotDecoder.decode(ExtSyncState.self,
                                                           from: try XCTUnwrap(after[FamilyRecordExtras.Key.syncState]?.dataValue))
        XCTAssertFalse(state.on)
        XCTAssertEqual(after[FamilyRecordExtras.Key.epoch]?.stringValue, epoch, "關閉不換 epoch")
        let roster = try await serverRoster(gateway)
        XCTAssertEqual(roster.status(memberId: member), MemberRosterStatus.active, "名單原樣")
        XCTAssertEqual(kid.currentStars, 0, "成員的事件沒被套用")
        XCTAssertFalse(StarEventRecorder.shared.isRecording, "設計 §7.2：route 退回 legacy → deactivate")
        XCTAssertEqual(MemberSyncState.load(code: code)?.activated, false)
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 1, "G5：寫關不補跑（下一輪一樣是 1.16 路線）")
    }

    /// §3.6 的建立者 guard：整個家庭被刪掉時，建立者自己沒有成員記錄，不該多打網路呼叫去找。
    func testCreatorSkipsMemberRecordCleanupAfterFamilyDeletion() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await gateway.seedFamilyRecord(
            name: tombstoneName,
            fields: ["dataJSON": .data(FamilyDeletionMarker(issuer: .creator, deviceId: "_other").encoded())],
            creator: me)
        // 記錄不在 ＋ 標記是釘住的建立者寫的 ＝ deletedByCreator。
        MemberSyncState(epoch: epoch, generation: 1, by: StarEvent.creatorAuthor,
                        role: FamilySyncRoute.creator.diagnosticName, activated: true).save(code: code)

        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded)
        for method in ["fetchMemberRecords", "queryMemberRecords", "deleteRecord", "saveFamilyRecord"] {
            let count = await gateway.callCount(method)
            XCTAssertEqual(count, 0, "建立者不該為了找自己的成員記錄呼叫 \(method)")
        }
    }

    // MARK: - 11. 結構保證（原始碼比對）

    /// 設計 §0 的四條鐵則在 `performCreatorSync` 裡的對應物。
    func testCreatorSyncBodyKeepsTheStructuralGuarantees() throws {
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        let body = try section(from: "private func performCreatorSync(", in: sync)
        XCTAssertFalse(body.contains("saveFamilyRecord"), "整條建立者路線唯一的寫入點在 CreatorPublisher.publish")
        XCTAssertFalse(body.contains("ServerBaseline("), "B 只能在 CreatorServerState 裡從伺服器記錄建")
        XCTAssertFalse(body.contains("currentStars ="), "本機星星只在 CreatorPublishCommit 裡改")
        for required in ["CreatorPublisher(gateway:", "CreatorPublishCommit.commit(", "MemberMergeGate.prepare(",
                         // 1.17.3（審查 P3-2）：成員記錄仍只在 ③a 讀一次，待讀名單改成輪流（帶這台上次嘗試的時間）。
                         "MemberMergeGate.fold(", "mergeRemoteChain(",
                         "roster.fetchTargets(lastAttemptedAt: pinState.lastAttemptedAt)", "fetchMembers(names: targets)",
                         "MemberDiscoveryThrottle.shouldQuery", "loadMirror(code:", "loadApprovals(code:",
                         "mayStillMerge", "strippingTravelShare()", "return true",
                         "deletionDetector.newDeletions(", "deletionStore.record(", "localDiaryActivity(of:"] {
            XCTAssertTrue(body.contains(required), "建立者路線要接上 \(required)")
        }
        // 6b（F3）：日誌先於任何本機改動——`deletionStore.record(` 在 `mergeRemoteChain(` 之前，
        // 而且 `preRound`／日記時鐘在 `build` 閉包之外（衝突重試不重取）。
        let recordAt = try XCTUnwrap(body.range(of: "deletionStore.record(")).lowerBound
        let mergeAt = try XCTUnwrap(body.range(of: "mergeRemoteChain(")).lowerBound
        XCTAssertLessThan(recordAt, mergeAt, "每筆刪除先寫日誌再動本機")
        let preRoundAt = try XCTUnwrap(body.range(of: "let preRound = FamilySnapshotData(")).lowerBound
        let buildAt = try XCTUnwrap(body.range(of: ".publish(serverRecord: record")).lowerBound
        XCTAssertLessThan(preRoundAt, buildAt, "preRound 在任何合併之前取一次，衝突重試不重取")
        XCTAssertFalse(body.contains("EmptyPendingPublishSource"), "正式路線用真的日誌，不是 6a 的空實作")
        // fold 之前的 await（批次讀、發現、背景解碼）回來之後都要再 mayStillMerge（F15）。
        XCTAssertGreaterThanOrEqual(body.components(separatedBy: "Self.mayStillMerge(family: family, code: code)").count - 1, 4)
        // 分流：`case .creator:` 接的是 performCreatorSync，不再是 break。
        let perform = try section(from: "private func performSync(", in: sync)
        let creatorCase = try XCTUnwrap(perform.range(of: "case .creator:"))
        let afterCase = String(perform[creatorCase.upperBound...].prefix(400))
        XCTAssertTrue(afterCase.contains("performCreatorSync("), "case .creator 要呼叫 performCreatorSync")
        XCTAssertFalse(String(afterCase.prefix(200)).contains("break"))
        // 開關的讀取不在同步路徑上：noteFamilySyncGate 仍是同步函式，performSync 不碰 AppConfigReader。
        XCTAssertFalse(perform.contains("AppConfigReader"))
        XCTAssertFalse(perform.contains("refreshIfStale"))
        let gate = try section(from: "private func noteFamilySyncGate(", in: sync)
        XCTAssertFalse(gate.contains("await"))
        // 實測前必修第二輪（建議一）：改走 `creatorStateDecision`（同一套規則，多回報「重開被擋下」）。
        XCTAssertTrue(gate.contains("AppConfigSwitch.creatorStateDecision("))
        // App 的兩個讀取時機（§7.3 表格第 1 列）。
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertEqual(app.components(separatedBy: "CloudKitSyncService.shared.refreshAppConfigIfStale()").count - 1, 2,
                       "冷啟動（init）與回前景（scenePhase）各一次")
    }

    // MARK: - 12. 實測前必修 A：本機除錯覆寫接進同步閘門（§7.3 最後一列）

    /// 覆寫＝開 → 閘門開：AppConfig 是新鮮可信的 0（kill switch）、記錄上還沒有 extSyncState 的 1.16 家庭，
    /// Austin 的建立者裝置選「強制開啟」→ 走建立者路線，寫出 `extSyncState.on = true`（generation 取
    /// AppConfig 的 0）與 extEpoch，記錄器以 creator 啟用（實測腳本 2-2「A 開」）。同步實驗室的診斷列
    /// 下一輪讀到的就是剛寫出去的開關。
    ///
    /// 負向對照：閘門的 `debugOverride:` 改回寫死 nil → 照 AppConfig＝0 走 1.16、只寫四個 key，這一支必紅。
    func testOverrideOnOpensTheGateAndWritesTheSwitchOnDespiteAnOffAppConfig() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: austin)
        saveTrustedConfig(on: false, generation: 0)
        DebugSwitchOverride.setStored(true)
        let service = makeService(gateway, environment: .sandbox)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertEqual(service.debugOverrideReading(), .value(true))
        XCTAssertEqual(service.twoWaySyncRoute, .creator, "覆寫＝開蓋過 kill switch：走建立者路線")
        let state = try await serverSyncState(gateway)
        XCTAssertTrue(state.on, "建立者把覆寫的開關寫給全家")
        XCTAssertEqual(state.generation, 0, "generation 取驗證過的 AppConfig（0）")
        let fields = await gateway.fields(of: familyName)
        let newEpoch = try XCTUnwrap(fields[FamilyRecordExtras.Key.epoch]?.stringValue)
        XCTAssertFalse(newEpoch.isEmpty, "第一次打開：建立 extEpoch")
        XCTAssertTrue(StarEventRecorder.shared.isRecording)
        XCTAssertEqual(StarEventRecorder.shared.session?.epoch, newEpoch)
        XCTAssertEqual(MemberSyncState.load(code: code)?.role, FamilySyncRoute.creator.diagnosticName)
        XCTAssertNil(service.lastReadFamilySwitch, "這一輪讀到的記錄還沒有開關與 epoch")

        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertEqual(service.lastReadFamilySwitch?.on, true)
        XCTAssertEqual(service.lastReadFamilySwitch?.generation, 0)
        XCTAssertEqual(service.lastReadFamilySwitch?.summary, "on=true gen=0 epoch=\(newEpoch.prefix(8))")
    }

    /// 成員那一側（實測腳本的 B）：允許名單上的成員選「強制開啟」，AppConfig 是新鮮可信的 0（kill switch）——
    /// 照覆寫走成員路線（寫自己的成員記錄、記錄器以 member 啟用），仍然不碰 family-<code>、回 false（F12）。
    ///
    /// 負向對照：閘門不讀覆寫 → kill switch 讓 B 回到 1.16（照 1.16 寫回 family-<code>），這一支必紅。
    func testOverrideOnPutsAnAllowListedMemberOnTheMemberRouteDespiteTheKillSwitch() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        // 釘住的建立者＝記錄的建立者＝`me`（setUp 釘的），這台是允許名單上的第二個帳號。
        await gateway.setMe(allowListedMember)
        await seedCreatorFamily(gateway, world: world,
                                roster: [rosterMember(allowListedMember, status: MemberRosterStatus.active)])
        saveTrustedConfig(on: false, generation: 1)
        DebugSwitchOverride.setStored(true)
        let service = makeService(gateway, environment: .sandbox)
        var mine = MemberRecordDTO(recordName: "family-\(code)-m-\(allowListedMember)")
        mine.creatorUserRecordName = allowListedMember
        mine.memberId = allowListedMember
        mine.familyCode = code
        mine.state = MemberRecordState.active
        mine.epoch = epoch
        mine.activation = MemberActivation(activatedAt: Date(timeIntervalSince1970: 1), generation: 1,
                                           reviewedByDevice: [service.memberDeviceTag]).encoded()
        mine.modificationDate = Date()
        await gateway.setMemberRecord(mine)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded, "F12：成員路線一律回 false")
        XCTAssertEqual(service.twoWaySyncRoute, .member, "覆寫＝開蓋過 kill switch：走成員路線")
        let familyWrites = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(familyWrites, 0, "成員絕不寫 family-<code>")
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 1, "寫自己的成員記錄")
        XCTAssertTrue(StarEventRecorder.shared.isRecording)
        XCTAssertEqual(MemberSyncState.load(code: code)?.role, FamilySyncRoute.member.diagnosticName)
    }

    /// 覆寫＝關、記錄上是開：建立者把 `on = false` 寫出去（state-only，不換 epoch、不讀成員），記錄器停。
    /// AppConfig 是新鮮可信的「開」——關閉的原因只有覆寫。
    ///
    /// 負向對照：閘門不讀覆寫 → 照 AppConfig 走建立者路線、開關還是開，這一支必紅。
    func testOverrideOffWritesTheSwitchOffAndStopsTheRecorder() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await seedCreatorFamily(gateway, world: world, generation: 1, creator: austin)
        saveTrustedConfig(on: true, generation: 1)
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: StarEvent.creatorAuthor),
                                          generation: 1, role: FamilySyncRoute.creator.diagnosticName)
        DebugSwitchOverride.setStored(false)
        let service = makeService(gateway, environment: .sandbox)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let state = try await serverSyncState(gateway)
        XCTAssertFalse(state.on, "覆寫＝關：建立者把 off 寫給全家，成員才會照 extSyncState 停")
        XCTAssertEqual(state.generation, 1, "關閉不換世代")
        let fields = await gateway.fields(of: familyName)
        XCTAssertEqual(fields[FamilyRecordExtras.Key.epoch]?.stringValue, epoch, "關閉不換 epoch")
        let memberFetches = await gateway.callCount("fetchMemberRecords")
        XCTAssertEqual(memberFetches, 0, "關閉：不讀成員、不套事件")
        XCTAssertFalse(StarEventRecorder.shared.isRecording)
        XCTAssertEqual(MemberSyncState.load(code: code)?.activated, false)
        XCTAssertNil(service.twoWaySyncRoute)
    }

    /// 必修 A (b)：覆寫＝關、記錄上本來沒有 extSyncState → 不寫。AppConfig 是新鮮可信的「開」也一樣
    /// （沒有覆寫的話，建立者這一輪就會把 on 寫出去）。環境與身分讀好之後（冷啟動那一次，不在同步路徑上），
    /// 一輪的呼叫序列與寫入逐字等於 1.16。
    ///
    /// 負向對照：拿掉 `creatorStateWrite` 覆寫分支的 (b) guard → 多問身分、寫出 `on = false` 與 extEpoch，這一支必紅。
    func testOverrideOffOnANeverOpenedFamilyWritesExactlyThe116Keys() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: austin)
        saveTrustedConfig(on: true, generation: 1)
        DebugSwitchOverride.setStored(false)
        let service = makeService(gateway, environment: .sandbox)
        _ = await service.startDebugOverrideResolution()?.value
        XCTAssertEqual(service.debugOverrideReading(), .value(false))
        await gateway.reset()

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "saveFamilyRecord"],
                       "1.16 的序列：刪除標記 → 家庭記錄 → 條件寫入")
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName"])
        XCTAssertNil(MemberSyncState.load(code: code))
        XCTAssertNil(service.lastReadFamilySwitch, "記錄上沒有開關與 epoch：診斷列一次都不寫")
    }

    /// 必修 A (a)：冷啟動時環境還沒讀到（這裡用「讀不到」模擬：AppTransaction 失敗）——這一輪**不寫開關、
    /// 不停用記錄器**，整輪不做。記錄上是開、AppConfig 是新鮮可信的 0：照「沒有覆寫」走的話，這一輪會被
    /// kill switch 寫成 off、記錄器被停——正是 Austin 試跑中的家庭會出事的那一輪。
    ///
    /// 負向對照：`DebugOverrideContext.reading` 把讀不到當成「沒有覆寫」（`.none`）→ 這一支必紅。
    func testUnreadyOverrideContextNeitherWritesTheSwitchNorStopsTheRecorder() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await seedCreatorFamily(gateway, world: world, generation: 1, creator: austin)
        saveTrustedConfig(on: false, generation: 1)
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: StarEvent.creatorAuthor),
                                          generation: 1, role: FamilySyncRoute.creator.diagnosticName)
        DebugSwitchOverride.setStored(true)
        let service = makeService(gateway, environment: nil)
        let before = await gateway.fields(of: familyName)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded, "這一輪整輪不做")
        XCTAssertEqual(service.debugOverrideReading(), .notReady)
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 0, "不寫開關，也不照 1.16 上傳")
        let after = await gateway.fields(of: familyName)
        XCTAssertEqual(after, before, "家庭記錄一個位元都沒動（extSyncState 還是開）")
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "記錄器沒被停：這一輪加的星照樣有事件")
        XCTAssertEqual(MemberSyncState.load(code: code)?.activated, true)
        XCTAssertNil(service.syncError)
    }

    /// 同一條規則的另一半：環境讀到了（TestFlight）、身分還沒讀到（CloudKit 一時問不到）→ 同樣整輪不做；
    /// 身分讀到之後的下一輪照覆寫走建立者路線，kill switch 沒有把試跑中的家庭關掉（也不會就此卡住）。
    func testUnknownIdentitySkipsTheRoundThenTheNextRoundFollowsTheOverride() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await seedCreatorFamily(gateway, world: world, generation: 1, creator: austin)
        saveTrustedConfig(on: false, generation: 1)
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: StarEvent.creatorAuthor),
                                          generation: 1, role: FamilySyncRoute.creator.diagnosticName)
        DebugSwitchOverride.setStored(true)
        await gateway.setIdentityFailures(1)
        let service = makeService(gateway, environment: .sandbox)

        let first = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(first)
        XCTAssertEqual(service.debugOverrideReading(), .notReady)
        let firstSaves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(firstSaves, 0)
        XCTAssertTrue(StarEventRecorder.shared.isRecording)

        let second = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(second, "身分讀到了：照覆寫走建立者路線")
        XCTAssertEqual(service.debugOverrideReading(), .value(true))
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        let state = try await serverSyncState(gateway)
        XCTAssertTrue(state.on, "kill switch 沒有把試跑中的家庭關掉")
        XCTAssertEqual(state.generation, 1)
        XCTAssertTrue(StarEventRecorder.shared.isRecording)
    }

    /// App Store 環境（production）：存下的覆寫值不算數（fail-closed），連身分都不為它問——TestFlight 換成
    /// App Store 版時 UserDefaults 會留著，就是這個情境。開關從沒開過的家庭仍然逐字等於 1.16。
    func testAppStoreEnvironmentIgnoresAStoredOverrideAndStaysExactly116() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: austin)
        saveTrustedConfig(on: false, generation: 0)
        DebugSwitchOverride.setStored(true)
        let service = makeService(gateway, environment: .production)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertEqual(service.debugOverrideReading(), .none)
        let calls = await gateway.calls
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "saveFamilyRecord"], "連身分都不問")
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName"])
        XCTAssertFalse(StarEventRecorder.shared.isRecording)
        XCTAssertNil(MemberSyncState.load(code: code))
    }

    /// 必修 A (c)：AppConfig（新鮮可信）說「關、generation 1」，記錄上是「開、generation 2」
    /// → 寫出 `off／2`，不把 generation 往回寫（修正前 AppConfigSwitch.swift:197「只要不同就寫」會寫 1）；
    /// 關閉不換 epoch。
    ///
    /// 負向對照：沒有覆寫那一支的 generation 改回直接用 AppConfig 的值 → 這一支必紅。
    func testSwitchOffNeverWritesASmallerGenerationThanTheRecord() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, generation: 2)
        saveTrustedConfig(on: false, generation: 1)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let state = try await serverSyncState(gateway)
        XCTAssertFalse(state.on)
        XCTAssertEqual(state.generation, 2, "generation 只往上走")
        let fields = await gateway.fields(of: familyName)
        XCTAssertEqual(fields[FamilyRecordExtras.Key.epoch]?.stringValue, epoch)
    }

    /// 實測腳本 10-5／10-6：開關先被關掉（記錄上 `off／0`），Austin 把 AppConfig 的 generation 改成 1
    /// （memberSyncEnabled 維持 0），A 選「強制開啟」→ 寫出 `on／1` 並換新的 extEpoch（舊世代事件從此要家長
    /// 確認）。腳本：「第 10 步的換世代完全靠這一條」。
    func testOverrideOnWithABumpedGenerationRotatesTheEpoch() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await seedCreatorFamily(gateway, world: world, generation: 0, on: false, creator: austin)
        saveTrustedConfig(on: false, generation: 1)
        DebugSwitchOverride.setStored(true)
        let service = makeService(gateway, environment: .sandbox)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let state = try await serverSyncState(gateway)
        XCTAssertTrue(state.on)
        XCTAssertEqual(state.generation, 1, "generation 取驗證過的 AppConfig（1）")
        let fields = await gateway.fields(of: familyName)
        let rotated = try XCTUnwrap(fields[FamilyRecordExtras.Key.epoch]?.stringValue)
        XCTAssertNotEqual(rotated, epoch, "generation 變大 → 換 epoch")
        XCTAssertEqual(StarEventRecorder.shared.session?.epoch, rotated)
    }

    // MARK: - 13. 實測前必修 E：開關關閉時的 1.16 寫入也維護 extDataHash／extStarsWritten（§7.3 最後一條）

    /// 實測腳本第 10 步的形狀：A 的開關已經關了（記錄上 `off／1`、有 extEpoch），這一輪照 1.16 寫回
    /// （關閉期間加過星）→ 同一次寫入帶上新的 extDataHash 與 extStarsWritten，其他 ext 欄位一個都不寫。
    /// 下一輪 A 選「強制開啟」走建立者路線，讀到的是自己剛寫的記錄——**不能**被判成舊版裝置寫過
    /// （沒有舊版覆寫卡、沒有 30 天的「舊版裝置」警示），關閉期間加的星星原樣保留。
    ///
    /// 負向對照：1.16 那一段不疊這兩個欄位（`legacyUploadExtras` 回 nil）→ 這一支必紅。
    func testSwitchOffWriteKeepsTheHashSoTheNextCreatorRoundSeesNoLegacyWriter() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await seedCreatorFamily(gateway, world: world, generation: 1, on: false, creator: austin)
        saveTrustedConfig(on: false, generation: 1)
        let seeded = await gateway.fields(of: familyName)
        // 開關關閉期間照 1.16 加星（沒有事件）。
        kid.currentStars = 7
        kid.totalStarsEarned = 7
        kid.starsUpdatedAt = Date()
        try world.context.save()
        let service = makeService(gateway, environment: .sandbox)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertNil(service.twoWaySyncRoute, "開關關閉：1.16 路線")
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName",
                                                FamilyRecordExtras.Key.dataHash, FamilyRecordExtras.Key.starsWritten],
                       "只多這兩個欄位；開關、epoch、A、名單都不重寫")
        let after = await gateway.fields(of: familyName)
        let dataJSON = try XCTUnwrap(after["dataJSON"]?.dataValue)
        XCTAssertEqual(after[FamilyRecordExtras.Key.dataHash]?.stringValue, FamilyRecordExtras.hash(ofDataJSON: dataJSON),
                       "雜湊＝這一次真的寫出去的 dataJSON")
        let written = try await serverStarsWritten(gateway)
        XCTAssertEqual(written[kid.id]?.currentStars, 7)
        for key in [FamilyRecordExtras.Key.syncState, FamilyRecordExtras.Key.epoch,
                    FamilyRecordExtras.Key.appliedStarEvents, FamilyRecordExtras.Key.roster] {
            XCTAssertEqual(after[key], seeded[key], "\(key) 原封不動")
        }

        // 下一輪：Austin 先在 Console 把 generation 加 1（實測腳本 10-5；實測前必修第二輪建議一——
        // 關閉之後沒換過世代就不能重開），A 選「強制開啟」→ 建立者路線讀到剛才那一筆。
        saveTrustedConfig(on: false, generation: 2)
        DebugSwitchOverride.setStored(true)
        let reopened = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(reopened)
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        XCTAssertNil(service.creatorLegacyOverwrite, "開關關閉時的 1.17 寫入不是舊版裝置寫的")
        XCTAssertFalse(LegacyOverwriteStore.hasRecentDetection(code: code), "沒有 30 天的舊版裝置警示")
        XCTAssertTrue(LegacyOverwriteStore.load(code: code).children.isEmpty, "沒有舊版覆寫卡")
        XCTAssertEqual(kid.currentStars, 7, "關閉期間加的星星原樣保留")
        XCTAssertEqual(kid.totalStarsEarned, 7)
    }

    /// 基準暫存（設計 §5.5）：等家長決定刪除的小孩 X 不在 dataJSON 裡，他在 B 裡的星星只剩 extStarsWritten
    /// 記得。開關關閉那幾輪的 1.16 寫入要把暫存續帶——只寫快照裡的小孩的話暫存被洗掉，重新打開後家長按
    /// ［保留］就從 0 起算（F2 第二層）。
    ///
    /// 負向對照：`integrityFields` 的星星改成只寫 `starsWritten(of: snapshot)` → 這一支必紅。
    func testSwitchOffWriteCarriesTheParkedChildsBaselineStash() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.currentStars = 20
        kid.totalStarsEarned = 30
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
        PendingChildDeletions.replace(with: [kid.id])
        // 記錄：park 那一輪之後 dataJSON 已經沒有 X，extStarsWritten 還記著他的 20／30。
        let withoutKid = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [kid.id])
        let data = try JSONEncoder.snapshotEncoder.encode(withoutKid)
        var fields: [String: FamilyFieldValue] = [
            "familyCode": .string(code),
            "dataJSON": .data(data),
            "updatedAt": .date(canonicalClock),
            "deviceName": .string("_seeded_device")
        ]
        var extras = FamilyRecordExtras()
        extras.syncState = ExtSyncState(on: false, generation: 1, decidedAt: canonicalClock)
        extras.epoch = epoch
        extras.roster = FamilyRosterPayload(members: [])
        extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: data)
        extras.starsWritten = [kid.id: StarsWrittenEntry(currentStars: 20, totalStarsEarned: 30,
                                                         starsUpdatedAt: canonicalClock)]
        for (key, value) in extras.encodedFields() { fields[key] = value }
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: me)
        saveTrustedConfig(on: false, generation: 1)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let published = try await serverSnapshot(gateway)
        XCTAssertFalse(published.children.contains { $0.id == kid.id }, "等家長決定的小孩照 1.16 不上傳")
        let carried = try await serverStarsWritten(gateway)
        XCTAssertEqual(carried[kid.id]?.currentStars, 20, "暫存續帶，不被洗掉")
        XCTAssertEqual(carried[kid.id]?.totalStarsEarned, 30)
        let after = await gateway.fields(of: familyName)
        XCTAssertEqual(after[FamilyRecordExtras.Key.dataHash]?.stringValue,
                       FamilyRecordExtras.hash(ofDataJSON: try XCTUnwrap(after["dataJSON"]?.dataValue)))
    }

    /// 保守的那一側：開關開著、這一輪只是拿不到身分（`.waitingForIdentity`，1.16 那一段照樣上傳）而記錄器
    /// 還在記——本機星星可能含還沒發布的事件，這次上傳之後下一輪建立者路線會再套一次。這種寫入**不**替它
    /// 更新雜湊（仍然只寫 1.16 的四個 key），留給 §4.7 在下一輪標出來、不讓它無聲通過。
    ///
    /// 負向對照：拿掉 `legacyUploadExtras` 的記錄器 guard（沒有待結算事件、記錄器開著 → nil）→ 多寫兩個欄位，這一支必紅。
    func testWaitingRoundWithAnActiveRecorderDoesNotRefreshTheHash() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world)
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: StarEvent.creatorAuthor),
                                          generation: 1, role: FamilySyncRoute.creator.diagnosticName)
        await gateway.setIdentityFailures(1)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded, "拿不到身分的那一輪照 1.16 上傳（既有行為）")
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName"])
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "暫時狀態不停記錄器（既有行為）")
    }

    // MARK: - 14. 實測前必修第二輪：覆寫重開、覆寫卡住的提示、同步實驗室的 ext 那一行

    /// **建議一**：覆寫從「強制關閉」改回「強制開啟」、中間沒把 generation 加 1。
    /// 前置：開關開著（記錄 on／1、epoch ep-1），建立者在這台加了 3 顆星（事件在 outbox、還沒發布，本機已經是 3）。
    /// 1. 強制關閉 → 這一輪把開關寫成關（`offEpoch`＝ep-1），照 1.16 把本機（含那 3 顆）上傳：canonical 3。
    ///    實測前必修第三輪（必修二）：同一次寫入把那一筆記進 A（效果已經在上傳的星星裡）；事件仍留在 outbox。
    /// 2. 強制開啟、AppConfig 的 generation 仍是 1 → **不重開**（記錄仍是關、不走建立者路線、同步實驗室顯示
    ///    要先加 generation），canonical 仍是 3。修正前：用沒換過的 epoch 重開，outbox 那一筆再套一次 → 6。
    /// 3. Austin 把 generation 加 1 → 重開並換世代。那一筆已在 A：不上舊世代卡、不再套一次，canonical 仍是 3，
    ///    建立者路線照 §4.4 I5 把它從 outbox 移除。（必修二之前：它變成舊世代、上卡等家長確認。）
    ///
    /// 負向對照：`AppConfigSwitch.reopenNeedsNewGeneration` 一律回 false → 第 2 步重開、canonical 變 6，這一支必紅。
    func testOverrideOffThenOnWithoutAGenerationBumpNeverReappliesTheOutbox() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await seedCreatorFamily(gateway, world: world, generation: 1, on: true, creator: austin)
        saveTrustedConfig(on: false, generation: 1)
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: StarEvent.creatorAuthor),
                                          generation: 1, role: FamilySyncRoute.creator.diagnosticName)
        let recorded = StarEventRecorder.shared.record(writing: kid) { session in
            StarEvent.general(src: StarEventSource.adjustment(), child: kid.id, dCur: 3, dTot: 3,
                              ep: session.epoch, by: session.by)
        }
        XCTAssertEqual(recorded, .recorded)
        kid.currentStars += 3
        kid.totalStarsEarned += 3
        kid.starsUpdatedAt = Date()
        try world.context.save()
        StarEventRecorder.shared.commit()
        let service = makeService(gateway, environment: .sandbox)

        // 1. 強制關閉。
        DebugSwitchOverride.setStored(false)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        var state = try await serverSyncState(gateway)
        XCTAssertFalse(state.on)
        XCTAssertEqual(state.offEpoch, epoch, "記下關閉那一刻的 epoch")
        var canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 3, "關閉那一輪照 1.16 上傳（含還沒發布的那 3 顆）")
        let pending = try XCTUnwrap(outbox.committedEvents(code: code).first)
        XCTAssertEqual(outbox.committedEvents(code: code).count, 1, "事件留在 outbox（§7.3 不刪任何東西）")
        let appliedAtOff = try await serverApplied(gateway)
        XCTAssertTrue(appliedAtOff.contains(pending.id), "必修二：效果已經在上傳的星星裡 → 同一次寫入記進 A")

        // 2. 強制開啟、generation 沒加。
        DebugSwitchOverride.setStored(true)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        state = try await serverSyncState(gateway)
        XCTAssertFalse(state.on, "關閉之後沒換過世代：開關維持關閉")
        XCTAssertTrue(service.switchReopenBlocked, "同步實驗室顯示要先把 generation 加 1")
        XCTAssertNotEqual(service.twoWaySyncRoute, .creator)
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 3, "修正前：用沒換過的 epoch 重開，那一筆再套一次 → 6")

        // 3. Austin 在 Console 把 generation 加 1（AppConfig 仍是 0）。
        saveTrustedConfig(on: false, generation: 2)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        state = try await serverSyncState(gateway)
        XCTAssertTrue(state.on)
        XCTAssertEqual(state.generation, 2)
        XCTAssertNil(state.offEpoch)
        XCTAssertFalse(service.switchReopenBlocked)
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        let fields = await gateway.fields(of: familyName)
        XCTAssertNotEqual(fields[FamilyRecordExtras.Key.epoch]?.stringValue, epoch, "重開的同一次寫入換世代")
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 3, "已在 A：不自動再套一次")
        XCTAssertTrue(service.creatorPendingConfirmations.isEmpty, "必修二：效果已在 canonical 的事件不上舊世代卡")
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "建立者路線看到它在 A 就從 outbox 移除（§4.4 I5）")
        XCTAssertEqual(kid.currentStars, 3)
    }

    /// 實測腳本 10-1／10-5／10-6 的順序照樣走得通：A 跟隨 AppConfig＝0 把開關寫成關（`offEpoch`＝E1）；
    /// Austin 在關閉期間把 generation 加 1 → A 重讀，關閉中換成 E2；A 選「強制開啟」→ 重開，**不再換**世代。
    func testScriptOrderBumpWhileOffThenReopenKeepsTheSecondEpoch() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await seedCreatorFamily(gateway, world: world, generation: 0, on: true, creator: austin)
        let service = makeService(gateway, environment: .sandbox)

        // 10-1：AppConfig＝0（新鮮可信）→ A 寫出關。
        saveTrustedConfig(on: false, generation: 0)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        var state = try await serverSyncState(gateway)
        XCTAssertFalse(state.on)
        XCTAssertEqual(state.offEpoch, epoch)

        // 10-5：generation 0 → 1（memberSyncEnabled 維持 0）→ 關閉中換世代。
        saveTrustedConfig(on: false, generation: 1)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        state = try await serverSyncState(gateway)
        XCTAssertFalse(state.on)
        XCTAssertEqual(state.generation, 1)
        XCTAssertEqual(state.offEpoch, epoch, "關閉那一刻的世代沒變")
        let rotatedFields = await gateway.fields(of: familyName)
        let e2 = try XCTUnwrap(rotatedFields[FamilyRecordExtras.Key.epoch]?.stringValue)
        XCTAssertNotEqual(e2, epoch, "E2 在 10-5 出現")

        // 10-6：強制開啟 → 重開，epoch 維持 E2。
        DebugSwitchOverride.setStored(true)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        state = try await serverSyncState(gateway)
        XCTAssertTrue(state.on)
        XCTAssertEqual(state.generation, 1)
        XCTAssertFalse(service.switchReopenBlocked)
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        let after = await gateway.fields(of: familyName)[FamilyRecordExtras.Key.epoch]?.stringValue
        XCTAssertEqual(after, e2, "10-6：世代在 10-5 已經換過，這一步不再換")
    }

    /// **建議二**：存了覆寫、AppTransaction 讀不到 → 這一輪整輪不做（既有行為），而且**設定頁同步卡講得出原因**
    /// （`debugOverrideStall`）；身分讀不到是另一個原因。按［清除開關覆寫］之後，下一輪照 AppConfig 與家庭記錄走。
    ///
    /// 負向對照：`performSync` 不設 `debugOverrideStall` → 這一支必紅（修正前：安靜跳過，同步卡什麼都不說）。
    func testUnreadyOverrideShowsAStallReasonAndClearingItResumesSync() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await seedCreatorFamily(gateway, world: world, generation: 1, creator: austin)
        saveTrustedConfig(on: true, generation: 1)
        DebugSwitchOverride.setStored(true)
        let service = makeService(gateway, environment: nil)
        XCTAssertNil(service.debugOverrideStall)

        let first = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(first, "整輪不做")
        XCTAssertEqual(service.debugOverrideStall, .environmentUnavailable)
        XCTAssertFalse(SettingsView.debugOverrideStallText(.environmentUnavailable).isEmpty)
        XCTAssertNotNil(service.lastFamilySwitchReading, "整輪不做的那一輪，ext 那一行照樣更新")

        service.clearDebugOverride()
        XCTAssertNil(service.debugOverrideStall)
        XCTAssertFalse(DebugSwitchOverride.hasStoredValue(), "＝同步實驗室選回「跟隨遠端開關」")
        let second = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(second, "照 AppConfig（開）與家庭記錄走")
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        XCTAssertNil(service.debugOverrideStall)

        // 身分讀不到（環境是 TestFlight）：原因不同，下一輪讀到了就自己收掉。
        let gateway2 = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway2)
        await seedCreatorFamily(gateway2, world: world, generation: 1, creator: austin)
        DebugSwitchOverride.setStored(true)
        await gateway2.setIdentityFailures(1)
        let service2 = makeService(gateway2, environment: .sandbox)
        _ = await service2.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service2.debugOverrideStall, .identityUnavailable)
        _ = await service2.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertNil(service2.debugOverrideStall, "讀到了就收掉")
    }

    /// **建議三**：同步實驗室「ext 那一行」分清「這次開 App 還沒讀到」「記錄上沒有擴充欄位」「讀到的開關」，都帶讀到的
    /// 時間；讀到開關時格式和實測腳本一致（`ext on=… gen=… epoch=…`，關閉中多帶 `offEpoch=…`）。
    ///
    /// 負向對照：記錄上沒有擴充欄位時不寫（修正前的「開關從沒開過一次都不寫」）→ 第二段必紅。
    func testSyncLabExtLineDistinguishesNotReadNoExtFieldsAndTheSwitch() async throws {
        XCTAssertNil(makeService(FakeFamilyCloudGateway()).lastFamilySwitchReading)
        XCTAssertEqual(SyncLabView.extLine(nil), String(localized: "ext：這次開 App 還沒讀到家庭記錄"))

        let world = try makeWorld()
        let plain = FakeFamilyCloudGateway()
        await plain.setMe(me)
        await plain.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: me)
        let service = makeService(plain)
        let before = Date()
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        guard case .noExtFields(let readAt)? = service.lastFamilySwitchReading else {
            return XCTFail("開關從沒開過的家庭：記錄上沒有擴充欄位，實際 \(String(describing: service.lastFamilySwitchReading))")
        }
        XCTAssertGreaterThanOrEqual(readAt, before)
        XCTAssertEqual(SyncLabView.extLine(service.lastFamilySwitchReading),
                       String(localized: "ext：記錄上沒有擴充欄位（開關從沒開過）"))
        XCTAssertEqual(SyncLabView.extLine(.recordMissing(readAt: before)), String(localized: "ext：雲端沒有這個家庭的記錄"))

        let withExt = FakeFamilyCloudGateway()
        await withExt.setMe(me)
        await seedCreatorFamily(withExt, world: world, generation: 1)
        saveTrustedConfig(on: true, generation: 1)
        let service2 = makeService(withExt)
        _ = await service2.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(SyncLabView.extLine(service2.lastFamilySwitchReading), "ext on=true gen=1 epoch=\(epoch)")

        let closed = FamilySwitchReading(extras: {
            var extras = FamilyRecordExtras()
            extras.epoch = "1A2B3C4D-XXXX"
            extras.syncState = ExtSyncState(on: false, generation: 1, decidedAt: before, offEpoch: "9F8E7D6C-YYYY")
            return extras
        }(), readAt: before)
        XCTAssertEqual(SyncLabView.extLine(closed), "ext on=false gen=1 epoch=1A2B3C4D offEpoch=9F8E7D6C")
    }

    // MARK: - 15. 實測前必修第三輪：重開防護只擋建立者（必修一）、建立者照 1.16 上傳時的結算（必修二）

    /// **必修一**（實測腳本 10-1／10-2）：B 是允許名單上的成員、選了強制開啟；A 已經把家庭記錄寫成關
    /// （`offEpoch`＝E1，epoch 仍是 E1，還沒換世代），AppConfig 是新鮮可信的 0。B 同步：
    /// 照原本的成員路線走——記錄器開著、寫自己的成員記錄、不碰 family-<code>、同步實驗室沒有「要先加 generation」的
    /// 紅字；接著兌換，事件 ep＝E1 進 outbox（10-2 的「已送出，等建立家庭的手機合併」）。
    ///
    /// 負向對照：`AppConfigSwitch.overrideReopenBlocked` 拿掉「只對建立者」的條件 → B 被擋回 1.16（記錄器停、
    /// 不寫成員記錄、兌換回 `.notRecording`），這一支必紅。紅字那一條：`noteFamilySyncGate` 拿掉 `creatorDevice &&`
    /// → `switchReopenBlocked` 在成員上變成 true，這一支也紅。
    func testMemberForcedOnStaysOnTheMemberRouteWhileTheRecordIsClosed() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        // 釘住的建立者＝記錄的建立者＝`me`（setUp 釘的）；這台是允許名單上的第二個帳號。
        await gateway.setMe(allowListedMember)
        await seedCreatorFamily(gateway, world: world,
                                roster: [rosterMember(allowListedMember, status: MemberRosterStatus.active)],
                                generation: 1, on: false, offEpoch: epoch)
        saveTrustedConfig(on: false, generation: 1)
        DebugSwitchOverride.setStored(true)
        let service = makeService(gateway, environment: .sandbox)
        await gateway.setMemberRecord(activatedMemberRecord(allowListedMember, generation: 1, service: service))

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertFalse(uploaded, "F12：成員路線一律回 false")
        XCTAssertEqual(service.debugOverrideReading(), .value(true))
        XCTAssertEqual(service.twoWaySyncRoute, .member, "記錄是關、沒換世代：成員的強制開啟照樣走成員路線")
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "記錄器開著")
        XCTAssertEqual(MemberSyncState.load(code: code)?.role, FamilySyncRoute.member.diagnosticName)
        XCTAssertEqual(MemberSyncState.load(code: code)?.activated, true)
        let memberWrites = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberWrites, 1, "照常寫自己的成員記錄")
        let familyWrites = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(familyWrites, 0, "成員絕不寫 family-<code>")
        XCTAssertFalse(service.switchReopenBlocked, "「要先把 generation 加 1」的紅字只在建立者裝置出現")
        XCTAssertNil(service.memberPausedStarEvents, "不是「雙向同步暫停中」")

        // 10-2：關閉期間 B 兌換 → 事件 ep＝E1 進 outbox，等建立者重開時上舊世代卡。
        let outcome = StarEventRecorder.shared.record(writing: kid) { session in
            StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: UUID()), child: kid.id,
                              dCur: -3, dTot: 0, ep: session.epoch, by: session.by)
        }
        XCTAssertEqual(outcome, .recorded)
        StarEventRecorder.shared.commit()
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.ep), [epoch])
    }

    /// **必修一**的另一半：建立者裝置（允許名單上的 Austin＝釘住的建立者＝記錄的建立者）在同樣的記錄上選強制開啟、
    /// generation 沒加 → 照舊擋下：開關維持關閉、不走建立者路線、記錄器不開，同步實驗室有紅字。
    ///
    /// 負向對照：`isCreatorDevice` 恆回 false（或 `reopenNeedsNewGeneration` 恆回 false）→ 用沒換過的 epoch 重開，這一支必紅。
    func testCreatorForcedOnWithoutAGenerationBumpIsStillBlocked() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await seedCreatorFamily(gateway, world: world, generation: 1, on: false, creator: austin, offEpoch: epoch)
        saveTrustedConfig(on: false, generation: 1)
        DebugSwitchOverride.setStored(true)
        let service = makeService(gateway, environment: .sandbox)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded, "照 1.16 上傳")
        let state = try await serverSyncState(gateway)
        XCTAssertFalse(state.on, "關閉之後沒換過世代：開關維持關閉")
        XCTAssertEqual(state.offEpoch, epoch)
        XCTAssertTrue(service.switchReopenBlocked, "建立者裝置：同步實驗室顯示要先把 generation 加 1")
        XCTAssertNil(service.twoWaySyncRoute, "不走建立者路線")
        XCTAssertFalse(StarEventRecorder.shared.isRecording)
        let fields = await gateway.fields(of: familyName)
        XCTAssertEqual(fields[FamilyRecordExtras.Key.epoch]?.stringValue, epoch, "沒有換世代")
    }

    /// **必修二**（上一輪驗收探針，家長對舊卡按［套用］）：初值 10、兌換 4 顆。
    /// ```
    ///  R0  A 兌換，扣星在 outbox 還沒發布             本機 6、canonical 10
    ///  R1  強制關閉：照 1.16 上傳本機，同一次寫入把扣星記進 A    canonical 6
    ///  R2  generation 加 1、強制開啟 → 換世代：扣星已在 A → 不上舊世代卡、不再扣一次   canonical 6
    ///  R3  家長拒絕，退回 ep＝新世代：扣星已在 A → 退回照常套用         canonical 10
    ///  R4  家長對扣星按［套用］（另一台的舊卡片、或卡片殘留）→ 不影響          canonical 10
    /// ```
    /// 修正前：R2 上卡、R3 退回跟著等、R4 按套用＝扣第二次、退回跟著套用 → 6（淨少 4）。
    ///
    /// 負向對照：結算拿掉（`legacyUploadExtras` 傳 `ownEvents: []`）→ R2 有卡、R4 停在 6，這一支必紅。
    func testOffRoundSettlesAPendingSpendSoARejectionAfterReopenNetsZeroWhenTheCardIsApplied() async throws {
        let rounds = try await offRoundSpendThenReject(choice: .applied)
        XCTAssertEqual(rounds.canonical, [10, 6, 6, 10, 10], "R0 到 R4")
        XCTAssertTrue(rounds.spendInAAtR1, "R1：扣星和含它效果的 dataJSON 同一次寫入進 A")
        XCTAssertFalse(rounds.cardAtR2, "R2：效果已在 canonical 的扣星不上舊世代卡")
        XCTAssertTrue(rounds.refundInA)
        XCTAssertEqual(rounds.local, 10)
    }

    /// 同上，家長按［略過］：一樣回到 10（修正前：兩筆都記略過，停在 6）。
    func testOffRoundSettlesAPendingSpendSoARejectionAfterReopenNetsZeroWhenTheCardIsSkipped() async throws {
        let rounds = try await offRoundSpendThenReject(choice: .skipped)
        XCTAssertEqual(rounds.canonical, [10, 6, 6, 10, 10], "R0 到 R4")
        XCTAssertTrue(rounds.spendInAAtR1)
        XCTAssertFalse(rounds.cardAtR2)
        XCTAssertTrue(rounds.refundInA)
        XCTAssertFalse(rounds.spendSkipped, "扣星已在 A：舊卡片上的［略過］不記（A 裡有它就是套用過了）")
        XCTAssertEqual(rounds.local, 10)
    }

    /// **必修二的 minBuild 路徑**（上一輪驗收建議一）：記錄是開、這台低於 minBuild → 照 1.16 上傳（記錄器先停），
    /// 同一次寫入把 outbox 裡效果已在上傳的扣星記進 A、雜湊跟著更新。升級之後同一個世代的建立者路線看到它在 A，
    /// 不再扣一次；之後拒絕照常退回。
    ///
    /// 修正前：雜湊照樣更新（§4.7 偵測不到），升級後同一個 epoch 把 outbox 再套一次 → 2。
    /// 負向對照：結算拿掉 → 升級那一輪 canonical 2，這一支必紅。
    func testBelowMinBuildRoundSettlesTheOutboxSoTheUpgradeDoesNotApplyItAgain() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        try setStars(kid, 10, in: world)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, generation: 1)
        activateCreatorRecorderForTest()
        let redemption = UUID()
        try recordStarChange(kid, src: StarEventSource.rewardSpend(redemptionId: redemption), dCur: -4, in: world)
        // Austin 把 minBuild 調到這台之上；開關仍是開。
        saveTrustedConfig(on: true, generation: 1, minBuild: 999)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertNil(service.twoWaySyncRoute, "低於 minBuild：1.16 路線")
        XCTAssertFalse(StarEventRecorder.shared.isRecording, "記錄器先停")
        let state = try await serverSyncState(gateway)
        XCTAssertTrue(state.on, "minBuild 不替全家改開關：記錄仍是開")
        var canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 6)
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
        let applied = try await serverApplied(gateway)
        XCTAssertTrue(applied.contains(spendId), "效果已在上傳的扣星同一次寫入進 A")
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName",
                                                FamilyRecordExtras.Key.dataHash, FamilyRecordExtras.Key.starsWritten,
                                                FamilyRecordExtras.Key.appliedStarEvents],
                       "只多結算真的改到的 A；開關、epoch、已決定、名單都不重寫")

        // 升級：這台的 build 過了 minBuild（這裡把 minBuild 放回 0）→ 同一個世代的建立者路線。
        saveTrustedConfig(on: true, generation: 1, minBuild: 0)
        let upgraded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(upgraded)
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 6, "修正前：同一個世代把 outbox 那一筆再扣一次 → 2")
        XCTAssertNil(service.creatorLegacyOverwrite, "低於 minBuild 的那次寫入交代得出來，不是舊版覆寫")
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "看到它在 A 就從 outbox 移除（§4.4 I5）")
        let fields = await gateway.fields(of: familyName)
        XCTAssertEqual(fields[FamilyRecordExtras.Key.epoch]?.stringValue, epoch, "同一個世代")

        // 家長拒絕：扣星在 A（照一般規則扣過）→ 目前世代的退回照常套用，淨額回到 0。
        try recordStarChange(kid, src: StarEventSource.rewardRefund(redemptionId: redemption), dCur: 4, in: world)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 10)
        XCTAssertEqual(kid.currentStars, 10)
    }

    /// minBuild 路徑的保守那一側：記錄仍是開（升級後同一個世代會自動套用沒結算的事件），這台有待結算的扣星、上傳的
    /// 星星卻交代不出來（本機另外混了別台鏡射來的 −1）→ **整次不結算、也不更新雜湊**，只寫 1.16 的四個 key；
    /// 升級後的建立者路線由 §4.7 標出「舊版改過星星」（有卡片讓家長處理），不讓它無聲通過。
    ///
    /// 負向對照：記錄仍是開、交代不出來時照樣寫雜湊（拿掉 `legacyUploadExtras` 的 `settlement.isComplete` 條件）→
    /// 多寫雜湊、升級後偵測不到，這一支必紅。
    func testBelowMinBuildRoundThatCannotExplainTheUploadIsLeftToTheLegacyDetection() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        try setStars(kid, 10, in: world)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, generation: 1)
        activateCreatorRecorderForTest()
        try recordStarChange(kid, src: StarEventSource.rewardSpend(redemptionId: UUID()), dCur: -4, in: world)
        // 別台鏡射進來的變動（沒有事件）：本機 6 → 5。
        kid.currentStars -= 1
        kid.starsUpdatedAt = Date()
        try world.context.save()
        saveTrustedConfig(on: true, generation: 1, minBuild: 999)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName"],
                       "交代不出來：不結算、不更新雜湊")
        let applied = try await serverApplied(gateway)
        XCTAssertTrue(applied.entries.isEmpty)

        saveTrustedConfig(on: true, generation: 1, minBuild: 0)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        XCTAssertEqual(service.creatorLegacyOverwrite?.changedStars, true,
                       "§4.7：上一次寫 dataJSON 的沒有交代清楚，建立者路線標出來（家長有卡片可以處理）")
    }

    /// 同一條規則、**這台沒有待結算事件**的那一種（第三輪性質測試抓到）：記錄仍是開、這台低於 minBuild，本機混了同一個
    /// Apple ID 另一台建立者裝置鏡射進來的 +3（事件還在那一台的 outbox）→ 上傳的星星交代不出來 → 一樣**不更新雜湊**，
    /// 只寫 1.16 的四個 key，升級後的建立者路線由 §4.7 標出來。修正前這一種照樣更新雜湊：那一台之後照同一個世代把自己的
    /// +3 套用，效果第二次進家庭資料，沒有任何卡片。
    ///
    /// 負向對照：`LegacyUploadSettlement.writePlan` 沒有待結算事件的那一支只看記錄器（修正前）→ 多寫雜湊，這一支必紅。
    func testBelowMinBuildRoundWithoutOwnEventsButAMirroredChangeIsLeftToTheLegacyDetection() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        try setStars(kid, 10, in: world)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, generation: 1)
        activateCreatorRecorderForTest()
        // 另一台建立者裝置加的 +3（事件在它的 outbox）經私有庫鏡射進來：本機 10 → 13。
        kid.currentStars += 3
        kid.totalStarsEarned += 3
        kid.starsUpdatedAt = Date()
        try world.context.save()
        saveTrustedConfig(on: true, generation: 1, minBuild: 999)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertTrue(outbox.committedEvents(code: code).isEmpty, "前提：這台自己沒有待結算的事件")
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName"],
                       "記錄仍是開、上傳有別台鏡射來的變動：不更新雜湊")

        saveTrustedConfig(on: true, generation: 1, minBuild: 0)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        XCTAssertEqual(service.creatorLegacyOverwrite?.changedStars, true,
                       "§4.7：那一台之後照同一個世代套用自己的 +3 之前，家長就有卡片可以處理")
    }

    /// 規格 §9 F27 (f)（性質測試排查種子 15434）的接線：這台低於 minBuild（記錄仍是開、同一個世代），outbox 有一筆
    /// **舊世代**的 +9（效果早就在家庭資料：基準 20 已含它，事件在卡上等家長決定）與目前世代的扣星 −5，本機另外混了
    /// 同一個 Apple ID 另一台隔天核准同一個任務、鏡射進來的 +9（事件在那一台的 outbox）→ 本機 24／29。
    /// 修正前：結算拿「舊世代當成核准過」碰巧對上數字，兩筆記進 A、雜湊跟著更新，另一台之後在同一個世代把自己的 +9
    /// 再套一次（淨多 9、沒有卡片）。修正後只認一般假設：對不上 → 只寫 1.16 的四個 key，升級後由 §4.7 標出來。
    ///
    /// 負向對照：`legacyUploadExtras` 傳給結算的 `recordStaysOn` 恆為 false（或 `settle` 不看它）→ 多寫雜湊與 A，這一支必紅。
    func testBelowMinBuildRoundDoesNotSettleOldGenerationEventsAgainstAMirroredChange() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        try setStars(kid, 20, in: world)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, generation: 1)
        // 舊世代（ep-0）記下的 +9：效果早就在家庭資料裡（基準 20 已含它），本機不再動。
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: "ep-0", by: StarEvent.creatorAuthor),
                                          generation: 0, role: FamilySyncRoute.creator.diagnosticName)
        let oldAward = StarEventRecorder.shared.record { session in
            StarEvent.general(src: StarEventSource.taskAward(assignmentId: UUID(), day: "20260921"), child: kid.id,
                              dCur: 9, dTot: 9, ep: session.epoch, by: session.by)
        }
        XCTAssertEqual(oldAward, .recorded)
        StarEventRecorder.shared.commit()
        // 目前世代（ep-1）的扣星 −5：本機 20 → 15。
        activateCreatorRecorderForTest()
        try recordStarChange(kid, src: StarEventSource.penaltyApply(penaltyId: UUID()), dCur: -5, in: world)
        // 另一台建立者裝置的 +9（事件在它的 outbox）經私有庫鏡射進來：本機 15／20 → 24／29。
        kid.currentStars += 9
        kid.totalStarsEarned += 9
        kid.starsUpdatedAt = Date()
        try world.context.save()
        saveTrustedConfig(on: true, generation: 1, minBuild: 999)
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        XCTAssertNil(service.twoWaySyncRoute, "低於 minBuild：1.16 路線")
        XCTAssertEqual(Set(outbox.committedEvents(code: code).map(\.ep)), ["ep-0", epoch],
                       "前提：舊世代的 +9 與目前世代的 −5 都還在這台 outbox")
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertEqual(Set(write.fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName"],
                       "記錄仍是開：只認一般假設，對不上 → 不結算、不更新雜湊（修正前多寫雜湊與 A）")
        let applied = try await serverApplied(gateway)
        XCTAssertTrue(applied.entries.isEmpty, "修正前：兩筆都記進 A，另一台的 +9 之後在同一個世代再套一次")
        let canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 24, "照 1.16 上傳本機（既有行為）")

        saveTrustedConfig(on: true, generation: 1, minBuild: 0)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        XCTAssertEqual(service.creatorLegacyOverwrite?.changedStars, true,
                       "§4.7：上一次寫 dataJSON 的沒有交代清楚，家長有卡片可以處理（修正前這一輪什麼都看不出來）")
    }

    /// 規格 §9 F27 (e)（性質測試排查種子 3028 那一類）的端到端：
    /// ```
    ///  R0  兌換 −4 早就扣過（扣星在 A）；這台拒絕：退回 +4 進 outbox（ep-1），本機 6 → 10；另一台鏡射來 +1 → 11
    ///  R1  kill switch：寫「關」、照 1.16 上傳 11——那個小孩交代不出來，退回沒結算；關閉紀錄記下 ep-1
    ///  R2  Austin 加 generation、重開：換世代（關閉之後的 epoch 記下新的那一個）
    ///  R3  成員也拒絕同一筆兌換（同一個退回 id、目前世代）；這台的建立者路線兩份都在 → 整個 id 上卡，canonical 維持 11
    ///  R4  家長照預設［略過］→ 已決定清單記略過，canonical 11（扣星 −4、退回 +4 各一次，淨額 0）
    /// ```
    /// 修正前 R3 照「有一份是成員記的就照成員的規則」自動套用 → 15（淨多 4、沒有卡片）。
    ///
    /// 負向對照：由開轉關時不記關閉紀錄（或帳本第二趟不看它）→ R3 變成 15，這一支必紅。
    func testRefundUploadedThroughTheOffRoundIsNotAppliedAgainWhenAMemberAlsoRejectsAfterReopen() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        try setStars(kid, 6, in: world)
        let redemption = UUID()
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
        let refundSrc = StarEventSource.rewardRefund(redemptionId: redemption)
        let refundId = StarEventLedger.eventId(src: refundSrc)
        var spendApplied = AppliedStarEventSet()
        spendApplied.insert(spendId, firstSeenDay: ExtDay.day(for: canonicalClock))
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)],
                                generation: 1, applied: spendApplied)
        // R0：這台拒絕（退回 +4 在 outbox），另一台鏡射來的 +1 沒有事件。
        activateCreatorRecorderForTest()
        try recordStarChange(kid, src: refundSrc, dCur: 4, in: world)
        kid.currentStars += 1
        kid.totalStarsEarned += 1
        kid.starsUpdatedAt = Date()
        try world.context.save()
        let service = makeService(gateway)

        // R1：kill switch。
        saveTrustedConfig(on: false, generation: 1)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        var state = try await serverSyncState(gateway)
        XCTAssertFalse(state.on)
        XCTAssertEqual(state.closedEpochs, [epoch], "由開轉關：記下那一刻的 epoch")
        var canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 11, "照 1.16 上傳：退回的 +4 與鏡射的 +1 都進了家庭資料")
        var applied = try await serverApplied(gateway)
        XCTAssertFalse(applied.contains(refundId), "那個小孩交代不出來：退回沒結算")
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [refundId])

        // R2：加 generation、重開 → 換世代。
        saveTrustedConfig(on: true, generation: 2)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        state = try await serverSyncState(gateway)
        XCTAssertTrue(state.on)
        let reopenedFields = await gateway.fields(of: familyName)
        let reopenedEpoch = try XCTUnwrap(reopenedFields[FamilyRecordExtras.Key.epoch]?.stringValue)
        XCTAssertNotEqual(reopenedEpoch, epoch)
        XCTAssertEqual(state.closedEpochs, [epoch], "重開之後關閉紀錄照樣留著")
        XCTAssertEqual(state.epochsSinceClose, [reopenedEpoch])

        // R3：成員也拒絕同一筆兌換；這台的建立者路線。
        let memberRefund = StarEvent.general(src: refundSrc, child: kid.id, dCur: 4, dTot: 0, ep: reopenedEpoch, by: member)
        XCTAssertEqual(memberRefund.id, refundId)
        var record = memberRecord(events: [memberRefund], tag: "tag-2")
        record.epoch = reopenedEpoch
        await gateway.setMemberRecord(record)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 11, "修正前：照成員的規則自動套用 → 15（淨多 4、沒有卡片）")
        applied = try await serverApplied(gateway)
        XCTAssertFalse(applied.contains(refundId))
        XCTAssertEqual(service.creatorPendingConfirmations.map(\.id), [refundId], "整個 id 上卡（建立者那一份代表）")

        // R4：家長照預設［略過］。
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        _ = service.recordOldGenerationDecision(ids: [refundId], decision: .skipped, proof: proof)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let fields = await gateway.fields(of: familyName)
        XCTAssertEqual(DecidedStarEventSet.unpack(fields[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue)
            .decision(for: refundId), .skipped)
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 11, "兌換＋拒絕淨額 0")
        XCTAssertTrue(service.creatorPendingConfirmations.isEmpty)
    }

    /// **必修二的改寫**：本機含了一筆帳本不會套用的退回——扣星已經被家長略過（已決定清單），這台卻按了拒絕（退回 +4，
    /// 還在 outbox）。開關關閉那一輪照 1.16 上傳就是把這 4 顆送進家庭資料（淨多 4）。改成：上傳的星星群組換成帳本的值
    /// （10），寫入成功之後本機也拿掉那 4 顆；退回先留在 outbox，下一輪本機不再含它的效果時才記成略過。
    ///
    /// 負向對照：結算不做改寫（拿掉 `LegacyUploadSettlement.settle` 的改寫假設）→ canonical 14，這一支必紅。
    func testRefundOfASkippedSpendIsTakenOutOfTheOffRoundUploadAndOutOfTheLocalStore() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        try setStars(kid, 10, in: world)
        let redemption = UUID()
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
        let refundId = StarEventLedger.eventId(src: StarEventSource.rewardRefund(redemptionId: redemption))
        var decided = DecidedStarEventSet()
        decided.record(spendId, .skipped, day: ExtDay.day(for: canonicalClock))
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, generation: 1, decided: decided)
        activateCreatorRecorderForTest()
        try recordStarChange(kid, src: StarEventSource.rewardRefund(redemptionId: redemption), dCur: 4, in: world)
        XCTAssertEqual(kid.currentStars, 14)
        saveTrustedConfig(on: false, generation: 1)   // kill switch：這一輪寫關
        let service = makeService(gateway)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let closed = try await serverSyncState(gateway)
        XCTAssertFalse(closed.on)
        var canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 10, "修正前：照 1.16 把本機的 14 上傳 → 淨多 4")
        XCTAssertEqual(kid.currentStars, 10, "寫入成功之後本機拿掉那 4 顆")
        XCTAssertEqual(kid.totalStarsEarned, 10)
        XCTAssertEqual(outbox.committedEvents(code: code).map(\.id), [refundId], "退回先留在 outbox")
        var fields = await gateway.fields(of: familyName)
        XCTAssertNil(DecidedStarEventSet.unpack(fields[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue)
            .decision(for: refundId), "本機含它的效果時先不記略過")

        // 下一輪（開關仍是關）：本機已經不含它的效果 → 同一次寫入記成略過，canonical 維持 10。
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 10)
        fields = await gateway.fields(of: familyName)
        XCTAssertEqual(DecidedStarEventSet.unpack(fields[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue)
            .decision(for: refundId), .skipped, "扣星已被略過：退回跟著略過")
        XCTAssertEqual(kid.currentStars, 10)
    }

    /// **必修二的「讀不到身分」路徑**：開關開著、這一輪拿不到身分（`.waitingForIdentity`，1.16 那一段照樣上傳、記錄器
    /// 還開著）。以前這種寫入一律不更新雜湊、留給 §4.7；現在上傳的星星完全交代得出來（＝伺服器基準＋這台自己的事件）
    /// 時，同一次寫入把事件記進 A、雜湊跟著更新：下一輪建立者路線不再套一次，也沒有假的舊版覆寫卡。
    ///
    /// 負向對照：結算拿掉 → 這一輪只寫四個 key、下一輪把 +3 再套一次（6）且標成舊版覆寫，這一支必紅。
    func testWaitingForIdentityRoundSettlesTheOutboxWhenTheUploadIsFullyExplained() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world)
        activateCreatorRecorderForTest()
        try recordStarChange(kid, src: StarEventSource.adjustment(), dCur: 3, dTot: 3, in: world)
        let awardId = try XCTUnwrap(outbox.committedEvents(code: code).first?.id)
        await gateway.setIdentityFailures(1)
        let service = makeService(gateway)

        let first = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(first, "拿不到身分的那一輪照 1.16 上傳（既有行為）")
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "暫時狀態不停記錄器（既有行為）")
        let applied = try await serverApplied(gateway)
        XCTAssertTrue(applied.contains(awardId))
        let writes = await gateway.savedFields
        let write = try XCTUnwrap(writes.last)
        XCTAssertTrue(write.fields.keys.contains(FamilyRecordExtras.Key.dataHash), "交代得出來：雜湊跟著更新")

        let second = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(second)
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        let canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 3, "修正前：建立者路線把 outbox 那一筆再套一次 → 6")
        XCTAssertNil(service.creatorLegacyOverwrite)
        XCTAssertEqual(kid.currentStars, 3)
    }

    // MARK: - 16. F30：開關關閉期間，扣星還沒算進家庭星星的兌換不能拒絕（規格 §9、§13 第 7 項）

    /// **F30**：扣星還在舊世代卡上時關掉開關，關閉期間家長想拒絕同一筆兌換，換世代重開後卡片照預設略過。
    /// ```
    ///  R1 開：合併成員的舊世代扣星 −3（上卡），拒絕反灰                                     canonical 12
    ///  R2 kill switch：寫關、卡片清掉；拒絕仍反灰（暫停中）→ 家長按拒絕被擋，再一輪 1.16 上傳      12
    ///  R3 generation 加 1、開：state-only 寫開並換世代，再一輪建立者路線：同一張卡又出現           12
    ///  R4 卡片照預設略過並發布；再按拒絕（建立者路線，退回記成事件）→ 退回跟著扣星略過            12
    /// ```
    /// 修正前（規格 §9 F30 記的探針）：R2 的拒絕不反灰，記錄器停著、退回不是事件，照 1.16 上傳 12 → 15；
    /// R3 同一張卡又出現，R4 照預設略過停在 15（正確是 12，多 3）。
    ///
    /// 負向對照：`RedemptionDenyGate.block` 不看持久清單（或 `noteCreatorRound` 不寫 `RedemptionDenyHold`）→
    /// R2 的拒絕成功、canonical 停在 15，這一支必紅。
    func testF30DenyOfASpendOnTheOldGenerationCardStaysBlockedWhileTheSwitchIsOff() async throws {
        let f30 = try await f30World()
        let (world, kid, redemption, spend, gateway, service) = (f30.world, f30.kid, f30.redemption, f30.spend,
                                                                f30.gateway, f30.service)
        // R1：卡片上有這筆兌換的扣星。
        XCTAssertEqual(service.creatorPendingConfirmations.map(\.id), [spend.id])
        XCTAssertEqual(service.redemptionDenyBlock(redemptionId: redemption.id), .onCard)
        XCTAssertEqual(RedemptionDenyHold.load(code: code), [spend.id], "發布成功之後存下持久清單")
        var canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 12)

        // R2：kill switch。
        saveTrustedConfig(on: false, generation: 1)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let closed = try await serverSyncState(gateway)
        XCTAssertFalse(closed.on)
        XCTAssertNil(service.twoWaySyncRoute)
        XCTAssertTrue(service.creatorPendingConfirmations.isEmpty, "回到 1.16 路線：記憶體裡的卡片清掉")
        XCTAssertFalse(StarEventRecorder.shared.isRecording, "記錄器停了：這時拒絕，退回不會是事件")
        XCTAssertEqual(service.redemptionDenyBlock(redemptionId: redemption.id), .switchPaused,
                       "修正前：卡片清掉之後就不反灰")
        let deniedWhileOff = try parentDenies(redemption, kid: kid, service: service, in: world)
        XCTAssertFalse(deniedWhileOff, "關閉期間拒絕照樣反灰")
        XCTAssertEqual(redemption.status, .requested)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 12, "修正前：關閉期間的拒絕照 1.16 上傳 → 15")

        // R3：generation 加 1、開關打開 → 換世代重開，同一張卡又出現。
        try await reopenWithANewGeneration(f30)
        XCTAssertEqual(service.creatorPendingConfirmations.map(\.id), [spend.id], "同一張卡又出現")
        XCTAssertEqual(service.redemptionDenyBlock(redemptionId: redemption.id), .onCard)

        // R4：卡片照預設略過；發布之後拒絕（建立者路線上，退回記成事件、跟著扣星略過）。
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertTrue(service.recordOldGenerationDecision(ids: [spend.id], decision: .skipped, proof: proof))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertNil(service.redemptionDenyBlock(redemptionId: redemption.id),
                     "開著：退回會記成事件、由帳本跟著扣星略過，可以拒絕")
        let denied = try parentDenies(redemption, kid: kid, service: service, in: world)
        XCTAssertTrue(denied)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 12, "淨額 0（修正前停在 15）")
        XCTAssertEqual(kid.currentStars, 12)
        let refundId = StarEventLedger.eventId(src: StarEventSource.rewardRefund(redemptionId: redemption.id))
        let fields = await gateway.fields(of: familyName)
        XCTAssertEqual(DecidedStarEventSet.unpack(fields[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue)
            .decision(for: refundId), .skipped, "退回跟著扣星略過")
        XCTAssertTrue(RedemptionDenyHold.load(code: code).isEmpty, "兌換處理掉之後清單也清掉")
    }

    /// F30 的同一類（這一輪找到的）：家長先在舊世代卡上按［略過］（扣星永遠不進家庭資料），兌換還在等處理時開關被關掉，
    /// 關閉期間拒絕 → 退回照 1.16 進家庭資料，淨多 cost 顆（開著時拒絕沒事：退回跟著扣星略過）。
    ///
    /// 負向對照：`RedemptionDenyHold.held` 拿掉「被略過的扣星」→ 關閉期間拒絕成功、canonical 15，這一支必紅。
    func testF30SkippedSpendOfAStillPendingRedemptionCannotBeDeniedWhileTheSwitchIsOff() async throws {
        let f30 = try await f30World()
        let (world, kid, redemption, spend, gateway, service) = (f30.world, f30.kid, f30.redemption, f30.spend,
                                                                f30.gateway, f30.service)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertTrue(service.recordOldGenerationDecision(ids: [spend.id], decision: .skipped, proof: proof))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(service.creatorPendingConfirmations.isEmpty)
        XCTAssertNil(service.redemptionDenyBlock(redemptionId: redemption.id), "開著：可以拒絕（退回會跟著略過）")
        XCTAssertEqual(RedemptionDenyHold.load(code: code), [spend.id], "被略過、兌換還在等處理：關閉期間要擋")

        saveTrustedConfig(on: false, generation: 1)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertEqual(service.redemptionDenyBlock(redemptionId: redemption.id), .switchPaused)
        let deniedWhileOff = try parentDenies(redemption, kid: kid, service: service, in: world)
        XCTAssertFalse(deniedWhileOff)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        var canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 12, "修正前：關閉期間的拒絕照 1.16 上傳 → 15")

        try await reopenWithANewGeneration(f30)
        XCTAssertNil(service.redemptionDenyBlock(redemptionId: redemption.id), "重開之後可以拒絕")
        XCTAssertTrue(try parentDenies(redemption, kid: kid, service: service, in: world))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 12)
        XCTAssertEqual(kid.currentStars, 12)
    }

    /// 修正不過度擋：卡片上按［套用］、發布成功（扣星已進家庭資料，12 → 9）之後，關閉期間照 1.16 拒絕是對的（9 → 12），
    /// 持久清單已經把它拿掉，拒絕不反灰。
    ///
    /// 負向對照：`RedemptionDenyHold.held` 不看 A（被套用的也留在清單）→ 關閉期間反灰，這一支必紅。
    func testF30HoldIsReleasedOnceTheCardIsAppliedSoDenyingWhileOffStillWorks() async throws {
        let f30 = try await f30World()
        let (world, kid, redemption, spend, gateway, service) = (f30.world, f30.kid, f30.redemption, f30.spend,
                                                                f30.gateway, f30.service)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        XCTAssertTrue(service.recordOldGenerationDecision(ids: [spend.id], decision: .applied, proof: proof))
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        var canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 9, "套用：扣星進家庭資料")
        XCTAssertTrue(RedemptionDenyHold.load(code: code).isEmpty, "扣星在 A：不再擋")

        saveTrustedConfig(on: false, generation: 1)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertNil(service.redemptionDenyBlock(redemptionId: redemption.id))
        XCTAssertTrue(try parentDenies(redemption, kid: kid, service: service, in: world), "關閉期間照 1.16 拒絕")
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        canonical = try await serverSnapshot(gateway)
        XCTAssertEqual(canonical.children.first?.currentStars, 12, "扣過的星星退回來：淨額 0")
    }

    // MARK: - 17. 雙向開啟 G5：狀態改了之後補一輪同步

    /// **允許之後補一輪**：家長按［允許］→ 這一輪發布把名單寫成 active，但這一輪的合併關卡用的還是舊名單（pending：
    /// 只記最後出現時間、不合併）。以前要等下一次同步才合併那台的修改（探針：按「允許」的那一輪不會合併內容）；
    /// 現在同一次同步補跑一輪，成員的 +5 在這一次 `syncAndWait` 裡就進了家庭資料。
    ///
    /// 負向對照：拿掉 `performCreatorSync` 裡「允許寫進名單 → stateChangeFollowUp」→ 這一次同步之後 +5 還沒套用，必紅。
    func testAllowingAPendingMemberMergesItsChangesInTheSameSync() async throws {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.pending)])
        let event = memberEvent(child: kid.id, delta: 5)
        await gateway.setMemberRecord(memberRecord(events: [event]))
        saveTrustedConfig(on: true, generation: 1)
        MemberDiscoveryThrottle.save(MemberDiscoveryThrottle.State(lastQueryAt: Date()), code: code)
        let service = makeService(gateway)
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        service.enqueueRosterDecision(.allow, memberId: member, proof: proof)

        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        XCTAssertTrue(uploaded)
        let roster = try await serverRoster(gateway)
        XCTAssertEqual(roster.status(memberId: member), MemberRosterStatus.active)
        let applied = try await serverApplied(gateway)
        XCTAssertTrue(applied.contains(event.id), "G5：允許的那一次同步就合併了那台的事件（修正前要等下一次同步）")
        XCTAssertEqual(kid.currentStars, 5)
        let saves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(saves, 2, "寫名單那一輪＋補跑的一輪")

        // 沒有新的決定：一般的一輪，不再補。
        await gateway.reset()
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let nextSaves = await gateway.callCount("saveFamilyRecord")
        XCTAssertEqual(nextSaves, 1)
    }

    /// **AppConfig 讀回來之後補一輪**：開關從沒開過的家庭、AppConfig 原本是關，這一輪照 1.16 同步（閘門記下用的是「關」）。
    /// 之後 Austin 在 Console 打開、這台讀回「開」（冷啟動與回前景的讀取、同步實驗室的重讀都一樣）——以前要等下一次回前景
    /// 或下一個修改才輪到開關生效；現在沒有同步在跑時請 App 的根畫面排一輪（`appConfigSyncRequests`），那一輪寫開、
    /// 再補一輪走建立者路線。
    ///
    /// 負向對照：`refreshAppConfigNow` 拿掉 `requestSyncIfAppConfigChanged()`（或閘門不記 `lastGateAppConfigInputs`）→
    /// 請求數停在 0，這一支必紅。
    func testAppConfigTurnedOnAfterTheRoundAsksForAnotherSync() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: me)
        saveTrustedConfig(on: false, generation: 0)
        let service = makeService(gateway)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertNil(service.twoWaySyncRoute, "前提：開關關、1.16 路線")
        XCTAssertEqual(service.appConfigSyncRequests, 0)

        await gateway.setAppConfig(trustedAppConfig(on: true, generation: 0))
        await service.refreshAppConfigNow()

        XCTAssertEqual(service.appConfigSyncRequests, 1, "讀回的開關和上一輪用的不同：請 App 排一輪")
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        let state = try await serverSyncState(gateway)
        XCTAssertTrue(state.on, "排的那一輪把開關寫開")
        XCTAssertEqual(service.twoWaySyncRoute, .creator, "同一次同步補跑建立者路線")

        // 再讀一次、值沒變：不再請求。
        await service.refreshAppConfigNow()
        XCTAssertEqual(service.appConfigSyncRequests, 1)
    }

    /// **鐵則**：開關從沒開過的家庭，AppConfig 讀回來仍是關（只有 generation 或 minBuild 變了）→ 不請求任何一輪，
    /// 寫出去的仍然只有 1.16 的四個 key、呼叫序列不變（1.16 根本不讀 AppConfig）。
    ///
    /// 負向對照：`AppConfigGateInputs.needsFollowUpSync` 拿掉「開關從沒開過、AppConfig 也不是開就不補」→ 請求數變 1，必紅。
    func testAppConfigChangesThatKeepANeverOpenedFamilyOffAskForNothing() async throws {
        let world = try makeWorld()
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await gateway.seedFamilyRecord(name: familyName, fields: try snapshotFields(of: world), creator: me)
        saveTrustedConfig(on: false, generation: 0)
        let service = makeService(gateway)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)

        await gateway.setAppConfig(trustedAppConfig(on: false, generation: 3, minBuild: 2))
        await service.refreshAppConfigNow()

        XCTAssertEqual(service.appConfigSyncRequests, 0, "判斷不會變：不多跑一輪")
        let writes = await gateway.savedFields
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(Set(try XCTUnwrap(writes.last).fields.keys), ["familyCode", "dataJSON", "updatedAt", "deviceName"])
    }

    /// Console 上的 AppConfig（驗證會過：建立者與最後修改者都是寫死的擁有者）。
    private func trustedAppConfig(on: Bool, generation: Int64, minBuild: Int64 = 0) -> AppConfigDTO {
        AppConfigDTO(memberSyncEnabled: on, generation: generation, minBuild: minBuild,
                     heldChildDeletionHours: 24, note: nil, updatedAt: Date(),
                     creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                     lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName)
    }

    // MARK: F30 的測試輔助

    private struct F30World {
        let world: World
        let kid: UserProfile
        let redemption: RewardRedemption
        let spend: StarEvent
        let gateway: FakeFamilyCloudGateway
        let service: CloudKitSyncService
    }

    /// 家庭 12 顆；成員 B 在舊世代（ep-0）兌換 3 顆，兌換本身已經合併進這台（`requested`），扣星事件在 B 的成員記錄上。
    /// 開關開、generation 1、epoch ep-1；跑完 R1（建立者路線，扣星上舊世代卡）才回傳。
    private func f30World() async throws -> F30World {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        try setStars(kid, 12, in: world)
        let reward = Reward(family: world.family, title: "測試獎勵", iconName: "gift", cost: 3, tier: .small)
        world.context.insert(reward)
        let redemption = RewardRedemption(reward: reward, redeemedBy: kid)
        world.context.insert(redemption)
        try world.context.save()
        let spend = StarEvent.general(src: StarEventSource.rewardSpend(redemptionId: redemption.id), child: kid.id,
                                      dCur: -3, dTot: 0, ep: "ep-0", by: member)
        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        await gateway.setMemberRecord(memberRecord(events: [spend]))
        saveTrustedConfig(on: true, generation: 1)
        let service = makeService(gateway)
        let uploaded = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploaded, "前置：R1 發布成功")
        XCTAssertEqual(service.twoWaySyncRoute, .creator)
        return F30World(world: world, kid: kid, redemption: redemption, spend: spend, gateway: gateway, service: service)
    }

    /// generation 加 1、開關打開（Console 的重開順序），同步到建立者路線跑過一輪。
    private func reopenWithANewGeneration(_ f30: F30World) async throws {
        saveTrustedConfig(on: true, generation: 2)
        for _ in 0..<2 where f30.service.twoWaySyncRoute != .creator {
            _ = await f30.service.syncAndWait(family: f30.world.family, profiles: f30.world.profiles,
                                              context: f30.world.context)
        }
        let reopened = try await serverSyncState(f30.gateway)
        XCTAssertTrue(reopened.on)
        XCTAssertEqual(reopened.generation, 2)
        XCTAssertEqual(f30.service.twoWaySyncRoute, .creator)
        let reopenedEpoch = await f30.gateway.fields(of: familyName)[FamilyRecordExtras.Key.epoch]?.stringValue
        XCTAssertNotEqual(reopenedEpoch, epoch, "重開換了世代")
    }

    /// 家長在獎勵管理按「拒絕」，照 `RewardManagementView.handleRedemption` 的順序：閘門反灰就什麼都不做（回 false）；
    /// 否則記錄器開著就記退回事件，本機加回星星、存檔、commit。
    private func parentDenies(_ redemption: RewardRedemption, kid: UserProfile, service: CloudKitSyncService,
                              in world: World) throws -> Bool {
        guard redemption.status == .requested else { return false }
        if service.redemptionDenyBlock(redemptionId: redemption.id) != nil { return false }
        redemption.status = .denied
        let outcome = StarEventRecorder.shared.record(writing: kid) { session in
            StarEvent.general(src: StarEventSource.rewardRefund(redemptionId: redemption.id), child: kid.id,
                              dCur: redemption.pointsSpent, dTot: 0, ep: session.epoch, by: session.by)
        }
        XCTAssertNotEqual(outcome, .failed)
        kid.currentStars += redemption.pointsSpent
        kid.updatedAt = Date()
        kid.starsUpdatedAt = Date()
        redemption.resolvedAt = Date()
        redemption.updatedAt = Date()
        try world.context.save()
        StarEventRecorder.shared.commit()
        return true
    }

    // MARK: 必修二的測試輔助

    private struct OffRoundRounds {
        /// R0（seed）到 R4 的 canonical currentStars。
        var canonical: [Int]
        var spendInAAtR1 = false
        var cardAtR2 = false
        var refundInA = false
        var spendSkipped = false
        var local = -1
    }

    /// 上一輪驗收探針的情境（見 `testOffRoundSettlesAPendingSpend…`）。`choice`：R4 家長對扣星按的決定。
    private func offRoundSpendThenReject(choice: DecidedStarEventSet.Decision) async throws -> OffRoundRounds {
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        try setStars(kid, 10, in: world)
        let gateway = FakeFamilyCloudGateway()
        await becomeAllowListedCreator(gateway)
        await seedCreatorFamily(gateway, world: world, generation: 1, on: true, creator: austin)
        saveTrustedConfig(on: false, generation: 1)
        activateCreatorRecorderForTest()
        let redemption = UUID()
        let spendId = StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption))
        let refundId = StarEventLedger.eventId(src: StarEventSource.rewardRefund(redemptionId: redemption))
        let seeded = try await serverSnapshot(gateway)
        var rounds = OffRoundRounds(canonical: [seeded.children.first?.currentStars ?? -1])
        // R0：兌換，扣星在 outbox 還沒發布。
        try recordStarChange(kid, src: StarEventSource.rewardSpend(redemptionId: redemption), dCur: -4, in: world)
        let service = makeService(gateway, environment: .sandbox)

        // R1：強制關閉。
        DebugSwitchOverride.setStored(false)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        rounds.canonical.append(try await serverSnapshot(gateway).children.first?.currentStars ?? -1)
        rounds.spendInAAtR1 = try await serverApplied(gateway).contains(spendId)

        // R2：Austin 把 generation 加 1、選強制開啟 → 換世代重開。
        saveTrustedConfig(on: false, generation: 2)
        DebugSwitchOverride.setStored(true)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        rounds.canonical.append(try await serverSnapshot(gateway).children.first?.currentStars ?? -1)
        rounds.cardAtR2 = service.creatorPendingConfirmations.contains { $0.id == spendId }
        let reopened = try await serverSyncState(gateway)
        XCTAssertTrue(reopened.on)
        let reopenedEpoch = await gateway.fields(of: familyName)[FamilyRecordExtras.Key.epoch]?.stringValue
        XCTAssertNotEqual(reopenedEpoch, epoch, "R2 換了世代")

        // R3：家長拒絕（退回 ep＝新世代）。
        try recordStarChange(kid, src: StarEventSource.rewardRefund(redemptionId: redemption), dCur: 4, in: world)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        rounds.canonical.append(try await serverSnapshot(gateway).children.first?.currentStars ?? -1)

        // R4：家長對扣星按下決定（另一台的舊卡片、或殘留的卡片），再同步兩輪。
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        _ = service.recordOldGenerationDecision(ids: [spendId], decision: choice, proof: proof)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        _ = await service.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        rounds.canonical.append(try await serverSnapshot(gateway).children.first?.currentStars ?? -1)
        let applied = try await serverApplied(gateway)
        rounds.refundInA = applied.contains(refundId)
        let fields = await gateway.fields(of: familyName)
        rounds.spendSkipped = DecidedStarEventSet.unpack(fields[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue)
            .decision(for: spendId) == .skipped
        rounds.local = kid.currentStars
        return rounds
    }

    private func setStars(_ kid: UserProfile, _ stars: Int, in world: World) throws {
        kid.currentStars = stars
        kid.totalStarsEarned = stars
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()
    }

    /// 上一輪還是建立者路線：記錄器以 creator、epoch ep-1 啟用中。
    private func activateCreatorRecorderForTest() {
        StarEventRecorder.shared.activate(StarEventRecorder.Session(code: code, epoch: epoch, by: StarEvent.creatorAuthor),
                                          generation: 1, role: FamilySyncRoute.creator.diagnosticName)
    }

    /// 這台在變動點記一筆事件、改本機星星、存檔、commit（`PointsService` 的順序）。兌換與拒絕退回只動 currentStars
    /// （§4.2 的表：`dTot` 是 0），加星兩欄都動。
    private func recordStarChange(_ kid: UserProfile, src: String, dCur: Int, dTot: Int = 0, in world: World) throws {
        let outcome = StarEventRecorder.shared.record(writing: kid) { session in
            StarEvent.general(src: src, child: kid.id, dCur: dCur, dTot: dTot, ep: session.epoch, by: session.by)
        }
        XCTAssertEqual(outcome, .recorded)
        kid.currentStars += dCur
        kid.totalStarsEarned += dTot
        kid.starsUpdatedAt = Date()
        try world.context.save()
        StarEventRecorder.shared.commit()
    }

    /// 允許名單上的成員自己那一筆已啟用的成員記錄（這台在這個 generation 檢視過）。
    private func activatedMemberRecord(_ memberId: String, generation: Int64,
                                       service: CloudKitSyncService) -> MemberRecordDTO {
        var mine = MemberRecordDTO(recordName: "family-\(code)-m-\(memberId)")
        mine.creatorUserRecordName = memberId
        mine.memberId = memberId
        mine.familyCode = code
        mine.state = MemberRecordState.active
        mine.epoch = epoch
        mine.activation = MemberActivation(activatedAt: Date(timeIntervalSince1970: 1), generation: generation,
                                           reviewedByDevice: [service.memberDeviceTag]).encoded()
        mine.modificationDate = Date()
        return mine
    }

    // MARK: 必修 A／E 的測試輔助

    /// 允許名單上的帳號（覆寫只對允許名單生效）。
    private var austin: String { AppConfigSwitch.trustedOwnerRecordName }
    /// 允許名單上的第二個帳號（實測腳本的 B）。
    private let allowListedMember = "_0544601fc739392b1e7796165fef0e3f"

    /// 覆寫測試的前提：這台＝允許名單上的 Austin＝釘住的建立者（記錄的建立者由各測試 seed 成 `austin`）。
    private func becomeAllowListedCreator(_ gateway: FakeFamilyCloudGateway) async {
        UserDefaults.standard.removeObject(forKey: FamilyCreatorPin.key(for: code))
        _ = FamilyCreatorPin.pinIfAbsent(austin, code: code)
        await gateway.setMe(austin)
    }

    /// 覆寫閘門的環境由測試注入（模擬器的 `AppTransaction` 不可靠）；nil＝讀不到。
    private func makeService(_ gateway: FakeFamilyCloudGateway,
                             environment: AppStore.Environment?) -> CloudKitSyncService {
        CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store,
                            environmentResolver: { environment })
    }

    private func serverSyncState(_ gateway: FakeFamilyCloudGateway) async throws -> ExtSyncState {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields[FamilyRecordExtras.Key.syncState]?.dataValue)
        return try JSONDecoder.snapshotDecoder.decode(ExtSyncState.self, from: data)
    }

    // MARK: - 測試世界

    private struct World {
        let container: ModelContainer
        let context: ModelContext
        let family: Family
        let profiles: [UserProfile]
    }

    private func makeWorld(withChild: Bool = true) throws -> World {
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
        var profiles: [UserProfile] = []
        if withChild {
            let child = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
            context.insert(child)
            profiles = [child]
        }
        try context.save()
        return World(container: container, context: context, family: family, profiles: profiles)
    }

    private func makeService(_ gateway: FakeFamilyCloudGateway) -> CloudKitSyncService {
        CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
    }

    /// 兩台建立者裝置（同一個 Apple ID）：A 台＝這個測試類別預設的 `outbox`／`store`；B 台有自己的
    /// outbox 與鏡像目錄、本機從來沒有 X。
    private struct TwoCreatorDevices {
        let world: World
        let kid: UserProfile
        let event: StarEvent
        let gateway: FakeFamilyCloudGateway
        let serviceA: CloudKitSyncService
        let worldB: World
        let serviceB: CloudKitSyncService
        let storeB: CreatorSyncStore
        /// A 台 park 那一輪之後的 `PendingChildDeletions`（回到 A 台之前要先放回去）。
        let parkedOnA: Set<UUID>
    }

    /// 共同前置：A 台 park X（20／30）並發布（暫存 20／30 在 extStarsWritten），然後 B 台跑一輪。
    /// 測試程序裡 `PendingChildDeletions` 是共用的 UserDefaults，B 台那一輪之前先清空模擬「B 台沒有
    /// park 任何人」；回傳時仍是 B 台的狀態（空）。
    private func parkOnDeviceAThenCarryOnDeviceB() async throws -> TwoCreatorDevices {
        saveTrustedConfig(on: true, generation: 1, heldHours: 0)   // 6b：延遲關掉，第一輪就 park
        let world = try makeWorld()
        let kid = try XCTUnwrap(world.profiles.first)
        kid.updatedAt = canonicalClock
        kid.currentStars = 20
        kid.totalStarsEarned = 30
        kid.starsUpdatedAt = canonicalClock
        try world.context.save()

        let gateway = FakeFamilyCloudGateway()
        await gateway.setMe(me)
        await seedCreatorFamily(gateway, world: world, roster: [rosterMember(member, status: MemberRosterStatus.active)])
        let memberSnapshot = try memberWorldSnapshot(cloning: world) { family2, clone in
            family2.appendTombstone(id: clone.id, kind: .profile)
            clone.modelContext?.delete(clone)
            return []
        }
        let event = memberEvent(child: kid.id, delta: 5)
        await gateway.setMemberRecord(memberRecord(snapshot: memberSnapshot, events: [event], tag: "tag-1"))
        let serviceA = makeService(gateway)

        // A 台：park X，暫存 20／30。
        let uploadedA1 = await serviceA.syncAndWait(family: world.family, profiles: world.profiles, context: world.context)
        XCTAssertTrue(uploadedA1)
        XCTAssertTrue(PendingChildDeletions.ids().contains(kid.id), "前置：A 台 park 了 X")
        let carriedByA = try await serverStarsWritten(gateway)
        XCTAssertEqual(carriedByA[kid.id]?.currentStars, 20, "前置：A 台留下暫存")
        let parkedOnA = PendingChildDeletions.ids()

        // B 台：自己的目錄（outbox、鏡像）、本機沒有 X、沒有 park 任何人。
        PendingChildDeletions.replace(with: [])
        let worldB = try makeWorld(withChild: false)
        let directoryB = directory.appendingPathComponent("deviceB", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryB, withIntermediateDirectories: true)
        let storeB = CreatorSyncStore(directory: directoryB)
        let serviceB = CloudKitSyncService(gateway: gateway, outbox: StarEventOutbox(directory: directoryB),
                                           creatorStore: storeB)
        let uploadedB1 = await serviceB.syncAndWait(family: worldB.family, profiles: worldB.profiles, context: worldB.context)
        XCTAssertTrue(uploadedB1)
        return TwoCreatorDevices(world: world, kid: kid, event: event, gateway: gateway, serviceA: serviceA,
                                 worldB: worldB, serviceB: serviceB, storeB: storeB, parkedOnA: parkedOnA)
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

    /// 建立者路線的完整前提：開關開（extSyncState.on）、有 extEpoch、名單、記錄的建立者是這台
    /// （釘住的建立者也是這台）。`extDataHash`／`extStarsWritten` 和 dataJSON 對得起來（§4.7 不誤報）。
    /// `on`／`creator`（實測前必修 A／E 的測試用）：記錄上的開關可以是關（開過又關掉的家庭）；
    /// 記錄的建立者可以換成允許名單上的帳號（覆寫只對允許名單生效）。
    private func seedCreatorFamily(_ gateway: FakeFamilyCloudGateway,
                                   world: World,
                                   roster members: [FamilyRosterPayload.Member] = [],
                                   generation: Int64 = 1,
                                   on: Bool = true,
                                   creator: String? = nil,
                                   decided: DecidedStarEventSet = DecidedStarEventSet(),
                                   offEpoch: String? = nil,
                                   applied: AppliedStarEventSet = AppliedStarEventSet()) async {
        var fields = (try? snapshotFields(of: world)) ?? [:]
        let data = fields["dataJSON"]?.dataValue ?? Data()
        let exported = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        var extras = FamilyRecordExtras()
        extras.decided = decided
        extras.applied = applied
        extras.syncState = ExtSyncState(on: on, generation: generation, decidedAt: canonicalClock, offEpoch: offEpoch)
        extras.epoch = epoch
        extras.roster = FamilyRosterPayload(members: members)
        extras.dataHash = FamilyRecordExtras.hash(ofDataJSON: data)
        extras.starsWritten = CreatorPublishPlanner.starsWritten(of: exported)
        for (key, value) in extras.encodedFields() { fields[key] = value }
        await gateway.seedFamilyRecord(name: familyName, fields: fields, creator: creator ?? me)
    }

    private func rosterMember(_ memberId: String, status: String) -> FamilyRosterPayload.Member {
        FamilyRosterPayload.Member(memberId: memberId, recordName: "family-\(code)-m-\(memberId)",
                                   status: status, firstSeenAt: canonicalClock)
    }

    /// 成員 B 的記錄：三者一致（creator＝memberId＝名字裡的 id）、familyCode 對、剛寫的。
    private func memberRecord(snapshot: FamilySnapshotData? = nil,
                              events: [StarEvent] = [],
                              tag: String = "tag-1") -> MemberRecordDTO {
        var record = MemberRecordDTO(recordName: memberName)
        record.creatorUserRecordName = member
        record.memberId = member
        record.familyCode = code
        record.state = MemberRecordState.active
        record.epoch = epoch
        record.schemaV = MemberRecordPlanner.schemaVersion
        record.dataJSON = snapshot.flatMap { try? MemberSnapshotCodec.payload($0) }
        record.starEventsJSON = events.isEmpty ? nil : StarEvent.encodeList(events, encoder: MemberRecordCoder.encoder)
        record.recordChangeTag = tag
        record.modificationDate = Date()
        record.updatedAt = Date()
        return record
    }

    /// 成員記錄帶來、建立者還沒套用的一筆一般事件（`by` 是成員）。
    private func memberEvent(child: UUID, delta: Int) -> StarEvent {
        StarEvent.general(src: StarEventSource.adjustment(), child: child,
                          dCur: delta, dTot: max(delta, 0), ep: epoch, by: member)
    }

    /// 成員手上那份家庭資料：把建立者的快照合併進第二個 store（小孩 id 相同），再依 `mutate` 改動，
    /// 匯出成成員記錄的 dataJSON（剝旅行四欄，走成員記錄的 canonical encoder）。
    private func memberWorldSnapshot(cloning world: World,
                                     mutate: (Family, UserProfile) throws -> [UserProfile]) throws -> FamilySnapshotData {
        let world2 = try makeWorld(withChild: false)
        let creatorSnapshot = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        try SnapshotMergeService.mergeRemote(creatorSnapshot, into: world2.family, context: world2.context)
        let kid = try XCTUnwrap(world.profiles.first)
        let clone = try XCTUnwrap((world2.family.profiles ?? []).first { $0.id == kid.id },
                                  "合併應該把同 id 的小孩帶進第二個 store")
        for inserted in try mutate(world2.family, clone) { world2.context.insert(inserted) }
        try world2.context.save()
        return FamilySnapshotData(from: world2.family, profiles: world2.family.profiles ?? [], hiddenChildIds: [])
            .strippingTravelShare()
    }

    /// `heldHours`：6b 的 §5.4 延遲時數。測 park 之後的星星記帳時傳 0（延遲關掉＝6a 行為），
    /// 記錄上的 extSyncState 是 on／generation 1，所以 on: true、generation: 1 不會觸發 state-only 寫入。
    /// `minBuild`：實測前必修第三輪（必修二的 minBuild 路徑）——這個測試 host 的 build 是 1（project.yml 的
    /// CURRENT_PROJECT_VERSION），傳 999 就是「這台低於 minBuild」。
    private func saveTrustedConfig(on: Bool, generation: Int64, heldHours: Int64? = 24, minBuild: Int64 = 0) {
        AppConfigCache(
            config: AppConfigDTO(memberSyncEnabled: on, generation: generation, minBuild: minBuild,
                                 heldChildDeletionHours: heldHours, note: nil, updatedAt: Date(),
                                 creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                                 lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName),
            verdict: AppConfigSwitch.Verdict.trusted.storageValue, fetchedAt: Date(),
            lastKnownMinBuild: minBuild, lastKnownGeneration: generation
        ).save(to: .standard)
    }

    // MARK: - 讀伺服器上的結果

    private func serverSnapshot(_ gateway: FakeFamilyCloudGateway) async throws -> FamilySnapshotData {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        return try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
    }

    private func serverRoster(_ gateway: FakeFamilyCloudGateway) async throws -> FamilyRoster {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields[FamilyRecordExtras.Key.roster]?.dataValue)
        return FamilyRoster(try JSONDecoder.snapshotDecoder.decode(FamilyRosterPayload.self, from: data))
    }

    private func serverApplied(_ gateway: FakeFamilyCloudGateway) async throws -> AppliedStarEventSet {
        let fields = await gateway.fields(of: familyName)
        return AppliedStarEventSet.unpack(fields[FamilyRecordExtras.Key.appliedStarEvents]?.dataValue)
    }

    /// 記錄上的 `extStarsWritten`（§4.7；也是 parked 小孩的基準暫存，設計 §5.5）。
    private func serverStarsWritten(_ gateway: FakeFamilyCloudGateway) async throws -> [UUID: StarsWrittenEntry] {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields[FamilyRecordExtras.Key.starsWritten]?.dataValue)
        let byString = try JSONDecoder.snapshotDecoder.decode([String: StarsWrittenEntry].self, from: data)
        return Dictionary(uniqueKeysWithValues: byString.compactMap { key, entry in UUID(uuidString: key).map { ($0, entry) } })
    }

    // MARK: - 原始碼比對輔助（和 MemberRouteTests 同一套）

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

    private func section(from marker: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: marker), marker)
        let rest = text[start.upperBound...]
        let ends = ["\n    private func ", "\n    static func ", "\n    func ", "\n    private enum ",
                    "\n    private var ", "\n    private struct ", "\n    private static var ",
                    "\n    private static func ", "\n    @MainActor\n", "\n    // MARK: ", "\n    #if DEBUG\n"]
            .compactMap { rest.range(of: $0)?.lowerBound }
        return String(rest[..<(ends.min() ?? rest.endIndex)])
    }
}
