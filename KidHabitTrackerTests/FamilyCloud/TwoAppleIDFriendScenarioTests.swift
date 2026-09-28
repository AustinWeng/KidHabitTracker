import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 雙向同步在開關打開之後的**兩個 Apple ID 端到端**：小孩在成員 iPad（另一個 Apple ID、用家庭代碼加入）
/// 提交任務，媽媽手機（建立家庭的 Apple ID）要出現待審核、審得了，星星要回到 iPad；反方向（在 iPad 上由家長
/// 核准、媽媽退回）也一樣。1.16 的使用者回報的正是「iPad 上交的任務，媽媽手機收不到點數」。
///
/// **搭法**：兩台「裝置」共用一個 `FakeFamilyCloudGateway`（＝公開庫），各自有自己的 ModelContainer、outbox 目錄、
/// `CreatorSyncStore`、`CloudKitSyncService`。每台自己的 UserDefaults key（`perDeviceKeys`，含 AppConfig 快取——
/// 每台各自讀開關）在切換裝置時整組換掉；`StarEventRecorder.shared` 重新指到那台的 outbox、以那台的
/// MemberSyncState `prime`（＝那台冷啟動時的狀態）；閘道的身分切成那台的 Apple ID。閘道打開
/// `enforceCreatorWrite`：FamilySync 只有記錄的建立者寫得動（1.16 起的正式權限），成員照 1.16 寫回會被拒。
///
/// UI 動作（`TodayView` 的提交、`ApprovalQueueView` 的通過／退回、`RewardShopView` 的兌換）逐行照抄資料面；
/// UI 副作用（通知、評分框、`sync()`）不做，同步由測試一輪一輪自己跑。每一輪成員路線都順便檢查 F12
/// （成員絕不寫 family-<code>、一律回 false）——`MemberRouteTests` 的原始碼比對在這裡變成行為斷言。
///
/// 已知限制：`CloudKitSyncService.deviceIdentifier` 是行程內共用的靜態值，兩台會一樣——只影響同一個 Apple ID 的
/// 兄弟裝置判定與刪除紀錄的裝置參照，這個情境用不到。
///
/// | 情境 | 測試 |
/// |---|---|
/// | iPad 提交 → 媽媽手機待審核 → 核准 → 星星回到 iPad | `testFriendScenario_submitOnMemberApproveOnCreator_starsReturnToMember` |
/// | 媽媽退回 → iPad 顯示退回、不彈回；小孩重交照樣進待審核 | `testFriendScenario_rejectOnCreatorShowsRejectedOnMember` |
/// | 家長在 iPad 上核准 → 事件傳回媽媽手機、只套用一次 | `testFriendScenario_approveOnMemberIsAppliedOnceByCreator` |
/// | 只有 iPad 核准：媽媽手機收事件、不收 iPad 的星星值（§3.2 (g)）；兩位家長核准同一件只加一次 | `…_memberOnlyApproval_creatorTakesTheEventNotTheMembersStarValue`、`…_bothParentsApproveTheSameTask_awardedOnce` |
/// | iPad 自己改過星星（時鐘比家庭資料新）→ 照樣採用「家庭資料＋自己還沒套用的事件」 | `testFriendScenario_memberWithStarChangeStillAdoptsCanonical` |
/// | 第一次啟用（§6）之前什麼都不寫；啟用時這段期間的提交照 canonical 退回、要重交 | `testFriendScenario_unactivatedMemberWritesNothing`、`testFriendScenario_firstActivationResetsSubmissionsMadeBeforeIt` |
/// | 開關關閉後再開（§6.5）：iPad 簡短檢視一次，不必重新允許 | `testFriendScenario_killSwitchThenReopen_memberReviewsAgainWithoutReapproval` |
/// | 負向：開關關閉＝1.16 單向；名單 pending 不合併；iPad 低於 minBuild 維持 1.16 | `…_switchOffKeepsItOneWay`、`…_pendingMemberIsNotMerged`、`…_belowMinBuildMemberStaysLegacy` |
/// | 開關已開、媽媽手機還沒寫出開關：iPad 講「等建立家庭的那支手機」 | `testFriendScenario_memberSeesWaitingTextWhileCreatorHasNotTurnedOn` |
/// | 已知限制：iPad 時鐘快超過 5 分鐘時退回會彈回（釘住現況） | `testFriendScenario_fastMemberClock_…` 兩支 |
/// | WP-G（F31）：快錶時 iPad 設定頁出現時鐘偏快提示；時鐘正常、開關關閉、建立者都不出現 | `…_fastMemberClock_rejectionBouncesBackEndToEnd`、`…_rejectOnCreatorShowsRejectedOnMember`、`…_switchOffKeepsItOneWay`、`testClockAheadNotice_thresholdAndRouteGate` |
/// | G5：媽媽手機寫開、按允許的那一次同步就補跑一輪（不必再回前景一次） | `stageA`、`testFriendScenario_pendingMemberIsNotMerged` |
/// | F30：iPad 兌換的扣星在媽媽手機上卡時媽媽手機的「拒絕」反灰；持久清單只在媽媽手機 | `testFriendScenario_redemptionDenyHoldStaysOnTheCreatorPhone` |
@MainActor
final class TwoAppleIDFriendScenarioTests: XCTestCase {

    private let code = "FRIEND2WAY"
    private let creatorId = "_creator_mom"
    private let memberId = "_member_ipad"
    private var familyName: String { "family-\(code)" }
    private var memberRecordName: String { "family-\(code)-m-\(memberId)" }

    private var root: URL!
    private var gateway: FakeFamilyCloudGateway!
    private var savedDefaults: [String: Any?] = [:]
    private var current: Device?
    private var devices: [Device] = []
    /// 新裝置第一次讀到的 AppConfig（`setConfig` 沒指定裝置時也寫這一份）。
    private var configForNewDevices: AppConfigCache?

    /// 兩台內容一樣的 key：家庭代碼、釘住的建立者（兩台都釘媽媽）、iCloud 同步開關、除錯覆寫（從沒設過）。
    private var sharedKeys: [String] {
        ["familyCode", FamilyCreatorPin.key(for: code), TravelShareSettings.iCloudSyncKey,
         DebugSwitchOverride.defaultsKey]
    }

    /// 每台自己的 key：切換裝置時整組存起來、再換成另一台的。
    private var perDeviceKeys: [String] {
        [AppConfigCache.defaultsKey, FamilyRoleStore.key,
         PendingChildDeletions.key, PendingMemberRecordCleanup.key,
         MemberSyncState.key(code: code), UnexplainedStarStore.key(code: code),
         SelfWrittenStars.key(code: code), StarSiblingWriters.key(code: code),
         SkippedStarEventsNotice.key(code: code), SeenExpiredStarEvents.key(code: code),
         MemberDiscoveryThrottle.key(code: code), MemberRecordLabel.key(for: code),
         LegacyOverwriteStore.key(code: code), SeenExtrasRebuilt.key(code: code),
         CreatorDeviceLabel.key(for: code), RemovedNoticeAcknowledged.key(code: code),
         FamilyDeletedNotice.key,
         // F30：「拒絕」反灰的持久清單，只有建立者路線發布成功時寫（每台自己的）。
         RedemptionDenyHold.key(code: code)]
    }

    private struct World {
        let container: ModelContainer
        let context: ModelContext
        let family: Family
    }

    @MainActor
    private final class Device {
        let label: String
        let me: String
        let world: World
        let directory: URL
        let outbox: StarEventOutbox
        let store: CreatorSyncStore
        let service: CloudKitSyncService
        /// 不在前景時，這台的 per-device UserDefaults。
        var defaults: [String: Any] = [:]

        init(label: String, me: String, world: World, directory: URL,
             outbox: StarEventOutbox, store: CreatorSyncStore, service: CloudKitSyncService) {
            self.label = label
            self.me = me
            self.world = world
            self.directory = directory
            self.outbox = outbox
            self.store = store
            self.service = service
        }

        var profiles: [UserProfile] { world.family.profiles ?? [] }
        func kid(_ id: UUID) -> UserProfile? { profiles.first { $0.id == id } }
        func instance(_ id: UUID) -> TaskInstance? {
            ((try? world.context.fetch(FetchDescriptor<TaskInstance>())) ?? []).first { $0.id == id }
        }
        func reward(_ id: UUID) -> Reward? {
            ((try? world.context.fetch(FetchDescriptor<Reward>())) ?? []).first { $0.id == id }
        }
    }

    private struct Seed {
        let kidId: UUID
        let instance1: UUID
        let instance2: UUID
        let rewardId: UUID
    }

    private struct Pair {
        let creator: Device
        let ipad: Device
        let seed: Seed
    }

    // MARK: - setUp／tearDown

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        let keys = sharedKeys + perDeviceKeys
        savedDefaults = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        for key in keys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        // 兩台都把 family-<code> 的建立者（媽媽）釘成建立者（iPad 第一次讀到記錄時也會釘成同一個值）。
        _ = FamilyCreatorPin.pinIfAbsent(creatorId, code: code)
        ICloudSignInTestOverride.forced = true
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TwoAppleIDFriendScenario-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        gateway = FakeFamilyCloudGateway()
        await gateway.setEnforceCreatorWrite(true)
        current = nil
        devices = []
        configForNewDevices = nil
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
        current = nil
        devices = []
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: - 1. 正向主線：iPad 提交 → 媽媽手機待審核 → 核准 → 星星回到 iPad

    func testFriendScenario_submitOnMemberApproveOnCreator_starsReturnToMember() async throws {
        let p = try await bringUp()
        let s = p.seed
        let base = try await serverKid(s.kidId)

        // ① iPad 小孩提交（TodayView 的提交），iPad 同步：成員記錄帶著這筆提交。
        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "1-1 iPad 送出提交")
        let recorded = try await memberRecordInstance(s.instance1)
        XCTAssertEqual(recorded?.status, TaskStatus.submitted.rawValue, "成員快照帶著這筆提交")
        guard case .submittedWaitingForMerge = p.ipad.service.memberUploadState else {
            return XCTFail("iPad 狀態卡：已送出，等建立家庭的手機合併（實際：\(p.ipad.service.memberUploadState)）")
        }

        // ② 媽媽手機合併 → 本機是 submitted、待審核清單有它（ApprovalQueueView 的條件）。
        _ = await sync(p.creator, "1-2 媽媽手機合併成員記錄")
        let creatorTask = try XCTUnwrap(p.creator.instance(s.instance1))
        XCTAssertEqual(creatorTask.status, .submitted)
        let queue = await approvalQueue(on: p.creator)
        XCTAssertTrue(queue.contains { $0.id == s.instance1 }, "媽媽手機的待審核要出現這一筆")
        let assignmentId = creatorTask.assignment?.id
        let sameAssignmentToday = ((try? p.creator.world.context.fetch(FetchDescriptor<TaskInstance>())) ?? [])
            .filter { $0.assignment?.id == assignmentId && Calendar.current.isDate($0.date, inSameDayAs: creatorTask.date) }
        XCTAssertEqual(sameAssignmentToday.count, 1, "同一天同一指派只留一張（媽媽手機自己排程的那張被去重）")

        // ③ 媽媽核准（ApprovalQueueView.approveTask 的資料面）：記一筆 asg: 事件。
        let events = try await approve(creatorTask, on: p.creator)
        XCTAssertEqual(events.count, 1, "核准只記一筆事件（沒有全勤、沒有連續加成）")
        XCTAssertTrue(events.allSatisfy { $0.src.hasPrefix("asg:") && $0.src.hasSuffix(":award") })
        let dCur = events.reduce(0) { $0 + $1.dCur }
        let dTot = events.reduce(0) { $0 + $1.dTot }
        XCTAssertGreaterThan(dCur, 0)

        // ④ 媽媽手機發布：canonical 星星＝B＋δ、A 含事件、實例 approved、outbox 清空。
        _ = await sync(p.creator, "1-3 媽媽手機發布")
        let published = try await serverKid(s.kidId)
        XCTAssertEqual(published.currentStars, base.currentStars + dCur, "canonical 星星＝B＋δ")
        XCTAssertEqual(published.totalStarsEarned, base.totalStarsEarned + dTot)
        let applied = await serverApplied()
        for event in events { XCTAssertTrue(applied.contains(event.id), "A 含 \(event.src)") }
        let serverTask = try await serverInstance(s.instance1)
        XCTAssertEqual(serverTask?.status, TaskStatus.approved.rawValue)
        XCTAssertTrue(p.creator.outbox.committedEvents(code: code).isEmpty, "媽媽手機的 outbox：進了 A 就清掉")

        // ⑤ iPad 下一輪：本機 approved、星星＝canonical。
        _ = await sync(p.ipad, "1-4 iPad 拿到核准")
        XCTAssertEqual(p.ipad.instance(s.instance1)?.status, .approved, "小孩「今天」看到已通過")
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + dCur, "星星回到 iPad")
        XCTAssertEqual(p.ipad.kid(s.kidId)?.totalStarsEarned, base.totalStarsEarned + dTot)
        XCTAssertTrue(p.ipad.outbox.committedEvents(code: code).isEmpty, "iPad 沒有殘留事件")

        // ⑥ 再各跑一輪：不漂移、不重複。
        _ = await sync(p.creator, "1-5 媽媽手機再一輪")
        _ = await sync(p.ipad, "1-6 iPad 再一輪")
        let again = try await serverKid(s.kidId)
        XCTAssertEqual(again.currentStars, base.currentStars + dCur)
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + dCur)
        XCTAssertEqual(p.creator.kid(s.kidId)?.currentStars, base.currentStars + dCur)
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .approved)
        XCTAssertEqual(p.ipad.instance(s.instance1)?.status, .approved)
    }

    // MARK: - 2. 反方向：媽媽退回（時鐘正常）

    func testFriendScenario_rejectOnCreatorShowsRejectedOnMember() async throws {
        let p = try await bringUp()
        let s = p.seed
        let base = try await serverKid(s.kidId)
        // 第一次提交在兩分鐘前：之後的重交晚一秒以上，和真實的「退回之後重交」一樣。
        let firstSubmit = Date().addingTimeInterval(-120)

        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad, clock: firstSubmit)
        _ = await sync(p.ipad, "2-1 iPad 送出提交")
        _ = await sync(p.creator, "2-2 媽媽手機合併")
        let creatorTask = try XCTUnwrap(p.creator.instance(s.instance1))
        XCTAssertEqual(creatorTask.status, .submitted, "前置：媽媽手機看到待審核")

        try await reject(creatorTask, on: p.creator, reason: "再試一次")
        _ = await sync(p.creator, "2-3 媽媽手機發布退回")
        let serverTask = try await serverInstance(s.instance1)
        XCTAssertEqual(serverTask?.status, TaskStatus.rejected.rawValue)

        // iPad 下一輪：本機是 rejected、原因跟著過來（不被自己的 submitted 蓋回）。
        _ = await sync(p.ipad, "2-4 iPad 拿到退回")
        XCTAssertEqual(p.ipad.instance(s.instance1)?.status, .rejected, "iPad 要顯示退回")
        // WP-G 負向：時鐘正常（伺服器時間＝本機時間）時，成員路線上也不出現時鐘偏快提示。
        XCTAssertEqual(p.ipad.service.twoWaySyncRoute, .member, "前置：iPad 走成員路線")
        XCTAssertNil(p.ipad.service.memberClockAheadBy, "WP-G：時鐘正常不提示")
        XCTAssertNil(TwoWaySyncNoticesView.clockAheadMinutes(p.ipad.service))
        XCTAssertEqual(p.ipad.instance(s.instance1)?.rejectionReason, "再試一次")

        // 逼成員記錄重寫一次（小孩交另一個任務）：媽媽手機再合併也不會把退回翻回 submitted。
        try await submit(XCTUnwrap(p.ipad.instance(s.instance2)), on: p.ipad)
        let savesBefore = await gateway.memberSaves.count
        _ = await sync(p.ipad, "2-5 iPad 交第二個任務（成員記錄重寫）")
        let savesAfter = await gateway.memberSaves.count
        XCTAssertGreaterThan(savesAfter, savesBefore, "前置：成員記錄有重寫")
        let rewritten = try await memberRecordInstance(s.instance1)
        XCTAssertEqual(rewritten?.status, TaskStatus.rejected.rawValue, "重寫的成員記錄帶的是退回")
        _ = await sync(p.creator, "2-6 媽媽手機再合併")
        _ = await sync(p.creator, "2-7 媽媽手機再一輪")
        _ = await sync(p.ipad, "2-8 iPad 再一輪")
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .rejected, "媽媽手機不會被翻回 submitted")
        let queue = await approvalQueue(on: p.creator)
        XCTAssertFalse(queue.contains { $0.id == s.instance1 }, "退回的那一筆不再出現在待審核")
        XCTAssertTrue(queue.contains { $0.id == s.instance2 }, "第二個任務照常進待審核")
        let finalCanonical = try await serverInstance(s.instance1)
        XCTAssertEqual(finalCanonical?.status, TaskStatus.rejected.rawValue)
        XCTAssertEqual(p.ipad.instance(s.instance1)?.status, .rejected)
        let finalKid = try await serverKid(s.kidId)
        XCTAssertEqual(finalKid.currentStars, base.currentStars, "退回不動星星")

        // 小孩在 iPad 重交（TodayView 允許從 rejected 再交）：重新提交不被擋，媽媽手機再出現待審核。
        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "2-9 iPad 重交任務 1")
        _ = await sync(p.creator, "2-10 媽媽手機合併重交")
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .submitted, "重交贏過舊的退回")
        let requeued = await approvalQueue(on: p.creator)
        XCTAssertTrue(requeued.contains { $0.id == s.instance1 }, "重交的任務回到待審核")
        XCTAssertNil(p.creator.instance(s.instance1)?.rejectionReason, "重交清掉退回原因")
    }

    // MARK: - 3. 反方向：家長在 iPad 上核准 → 事件傳回媽媽手機、只套用一次

    func testFriendScenario_approveOnMemberIsAppliedOnceByCreator() async throws {
        let p = try await bringUp()
        let s = p.seed
        let base = try await serverKid(s.kidId)

        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        try await submit(XCTUnwrap(p.ipad.instance(s.instance2)), on: p.ipad)
        _ = await sync(p.ipad, "3-1 iPad 送出兩個提交")
        _ = await sync(p.creator, "3-2 媽媽手機合併（兩個都待審核）")
        XCTAssertEqual(p.creator.instance(s.instance2)?.status, .submitted, "前置")

        // ① 家長在 iPad 上核准任務 1：成員記錄器啟用中，事件進 iPad 的 outbox。
        await switchTo(p.ipad)
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "成員記錄器啟用中")
        XCTAssertEqual(StarEventRecorder.shared.session?.by, memberId)
        let ipadEvents = try await approve(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        XCTAssertFalse(ipadEvents.isEmpty)
        XCTAssertTrue(ipadEvents.allSatisfy { $0.by == memberId })
        let d1 = ipadEvents.reduce(0) { $0 + $1.dCur }
        let d1t = ipadEvents.reduce(0) { $0 + $1.dTot }

        // ② 同一段時間，媽媽在手機上核准任務 2 並先發布。
        let creatorEvents = try await approve(XCTUnwrap(p.creator.instance(s.instance2)), on: p.creator)
        let d2 = creatorEvents.reduce(0) { $0 + $1.dCur }
        let d2t = creatorEvents.reduce(0) { $0 + $1.dTot }
        _ = await sync(p.creator, "3-3 媽媽手機核准任務 2 並發布")
        let mid = try await serverKid(s.kidId)
        XCTAssertEqual(mid.currentStars, base.currentStars + d2)

        // ③ iPad 一輪：顯示＝canonical＋自己待套用的 δ1；事件寫進成員記錄。
        _ = await sync(p.ipad, "3-4 iPad 合併 canonical、送出核准事件")
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + d1 + d2,
                       "§4.3：iPad 顯示＝canonical＋自己還沒被套用的事件")
        let onRecord = await memberRecordEventIds()
        XCTAssertTrue(Set(ipadEvents.map(\.id)).isSubset(of: onRecord), "事件進成員記錄")

        // ④ 媽媽手機套用：canonical＝B＋δ1＋δ2，A 含兩邊的事件。
        _ = await sync(p.creator, "3-5 媽媽手機套用 iPad 的核准事件")
        let after = try await serverKid(s.kidId)
        XCTAssertEqual(after.currentStars, base.currentStars + d1 + d2, "canonical 星星＝B＋δ1＋δ2")
        XCTAssertEqual(after.totalStarsEarned, base.totalStarsEarned + d1t + d2t)
        let applied = await serverApplied()
        for event in ipadEvents + creatorEvents { XCTAssertTrue(applied.contains(event.id), "A 含 \(event.src)") }
        XCTAssertEqual(p.creator.kid(s.kidId)?.currentStars, base.currentStars + d1 + d2)
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .approved, "iPad 上的核准也傳回媽媽手機")

        // ⑤ iPad 下一輪：outbox 清掉、星星不重複。
        _ = await sync(p.ipad, "3-6 iPad 清 outbox")
        XCTAssertTrue(p.ipad.outbox.committedEvents(code: code).isEmpty, "進了 A 的事件從 iPad 的 outbox 移除")
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + d1 + d2, "不重複加")

        // ⑥ 媽媽手機再兩輪、iPad 再一輪：同一筆事件不會再套用（I3）。
        _ = await sync(p.creator, "3-7 媽媽手機再一輪")
        _ = await sync(p.creator, "3-8 媽媽手機再一輪")
        _ = await sync(p.ipad, "3-9 iPad 再一輪")
        let final = try await serverKid(s.kidId)
        XCTAssertEqual(final.currentStars, base.currentStars + d1 + d2)
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + d1 + d2)
        XCTAssertEqual(p.creator.kid(s.kidId)?.currentStars, base.currentStars + d1 + d2)
        let finalOnRecord = await memberRecordEventIds()
        XCTAssertTrue(finalOnRecord.isDisjoint(with: Set(ipadEvents.map(\.id))), "成員記錄不再帶已套用的事件")
    }

    /// 只有 iPad 上的家長核准（媽媽手機這段期間沒動作）：iPad 本機值本來就＝canonical＋δ，這一輪不必改寫，
    /// 星星時鐘仍是 iPad 核准那一刻（比 canonical 新）。成員記錄帶著這個星星值，建立者合併時要把它中和掉
    /// （§3.2 (g)，星星只走事件）——否則媽媽手機會把它當成「無法解釋的本機星星差異」記下來、之後出卡。
    func testFriendScenario_memberOnlyApproval_creatorTakesTheEventNotTheMembersStarValue() async throws {
        let p = try await bringUp()
        let s = p.seed
        let base = try await serverKid(s.kidId)

        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "3b-1 iPad 送出提交")
        _ = await sync(p.creator, "3b-2 媽媽手機合併")
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .submitted, "前置")

        let ipadEvents = try await approve(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        let delta = ipadEvents.reduce(0) { $0 + $1.dCur }
        let deltaTot = ipadEvents.reduce(0) { $0 + $1.dTot }
        let approvedAt = try XCTUnwrap(p.ipad.kid(s.kidId)?.starsUpdatedAt)
        _ = await sync(p.ipad, "3b-3 iPad 送出核准事件")
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + delta)
        XCTAssertEqual(p.ipad.kid(s.kidId)?.starsUpdatedAt, approvedAt,
                       "前置：本機值本來就＝canonical＋δ，這一輪不改寫，時鐘仍比 canonical 新")
        let record = await gateway.memberRecords[memberRecordName]
        let recordData = try XCTUnwrap(record?.dataJSON)
        let recordKid = try MemberRecordCoder.decoder.decode(FamilySnapshotData.self, from: recordData)
            .children.first { $0.id == s.kidId }
        XCTAssertEqual(recordKid?.currentStars, base.currentStars + delta, "前置：成員記錄帶著 iPad 的星星值")

        _ = await sync(p.creator, "3b-4 媽媽手機套用 iPad 的核准事件")
        let published = try await serverKid(s.kidId)
        XCTAssertEqual(published.currentStars, base.currentStars + delta, "canonical＝B＋δ（只算一次）")
        XCTAssertEqual(published.totalStarsEarned, base.totalStarsEarned + deltaTot)
        let applied = await serverApplied()
        for event in ipadEvents { XCTAssertTrue(applied.contains(event.id), "A 含 \(event.src)") }
        XCTAssertEqual(p.creator.kid(s.kidId)?.currentStars, base.currentStars + delta)
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .approved)
        await switchTo(p.creator)
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty,
                      "(g)：成員記錄上的星星值一格都進不來，媽媽手機沒有「無法解釋的差異」")

        _ = await sync(p.ipad, "3b-5 iPad 清 outbox")
        _ = await sync(p.creator, "3b-6 媽媽手機再一輪")
        XCTAssertTrue(p.ipad.outbox.committedEvents(code: code).isEmpty)
        let again = try await serverKid(s.kidId)
        XCTAssertEqual(again.currentStars, base.currentStars + delta)
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + delta)
        await switchTo(p.creator)
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty)
    }

    /// 兩位家長各在自己的裝置核准**同一個**任務（都還沒同步）：事件 id 由（指派, 日期）決定，兩台記的是同一筆，
    /// 媽媽手機先發布之後，iPad 送來的那一筆已經在 A，不會再加一次。
    func testFriendScenario_bothParentsApproveTheSameTask_awardedOnce() async throws {
        let p = try await bringUp()
        let s = p.seed
        let base = try await serverKid(s.kidId)

        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "3c-1 iPad 送出提交")
        _ = await sync(p.creator, "3c-2 媽媽手機合併")
        let ipadEvents = try await approve(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        let creatorEvents = try await approve(XCTUnwrap(p.creator.instance(s.instance1)), on: p.creator)
        XCTAssertEqual(Set(ipadEvents.map(\.id)), Set(creatorEvents.map(\.id)), "同一個任務、同一天：同一個事件 id")
        let delta = creatorEvents.reduce(0) { $0 + $1.dCur }

        _ = await sync(p.creator, "3c-3 媽媽手機先發布")
        _ = await sync(p.ipad, "3c-4 iPad 送出同一筆")
        _ = await sync(p.creator, "3c-5 媽媽手機再合併（已在 A）")
        _ = await sync(p.ipad, "3c-6 iPad 再一輪")
        let final = try await serverKid(s.kidId)
        XCTAssertEqual(final.currentStars, base.currentStars + delta, "兩位家長都核准也只加一次")
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + delta)
        XCTAssertEqual(p.creator.kid(s.kidId)?.currentStars, base.currentStars + delta)
        XCTAssertTrue(p.ipad.outbox.committedEvents(code: code).isEmpty)
        XCTAssertTrue(p.creator.outbox.committedEvents(code: code).isEmpty)
    }

    // MARK: - 4. iPad 自己改過星星（時鐘比家庭資料新）也照樣採用 canonical＋自己的事件

    /// 媽媽先核准並發布（canonical 的星星時鐘＝核准那一刻），之後 iPad 上的小孩兌換獎勵（本機星星時鐘更新）。
    /// iPad 下一輪看到「本機時鐘比 canonical 新、值又對不起來」——§4.8 的出處判定認得這是自己寫的，
    /// 採用「canonical＋自己還沒被套用的事件」，不出無法解釋的卡片。
    func testFriendScenario_memberWithStarChangeStillAdoptsCanonical() async throws {
        let p = try await bringUp()
        let s = p.seed
        let base = try await serverKid(s.kidId)

        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "4-1 iPad 送出提交")
        _ = await sync(p.creator, "4-2 媽媽手機合併")
        let approved = try await approve(XCTUnwrap(p.creator.instance(s.instance1)), on: p.creator)
        let delta = approved.reduce(0) { $0 + $1.dCur }
        let deltaTot = approved.reduce(0) { $0 + $1.dTot }
        _ = await sync(p.creator, "4-3 媽媽手機核准並發布")
        let afterApproval = try await serverKid(s.kidId)
        XCTAssertEqual(afterApproval.currentStars, base.currentStars + delta)

        // iPad 還沒同步到核准，小孩先兌換（RewardShopView.redeemSelected 的資料面）。
        let cost = try XCTUnwrap(p.ipad.reward(s.rewardId)).cost
        let spend = try await redeem(s.rewardId, child: s.kidId, on: p.ipad)
        XCTAssertTrue(spend.src.hasPrefix("rdm:") && spend.src.hasSuffix(":spend"))
        let ipadKid = try XCTUnwrap(p.ipad.kid(s.kidId))
        XCTAssertEqual(ipadKid.currentStars, base.currentStars - cost, "前置：iPad 本機先扣")
        XCTAssertGreaterThan(try XCTUnwrap(ipadKid.starsUpdatedAt), try XCTUnwrap(afterApproval.starsUpdatedAt),
                             "前置：iPad 的星星時鐘比 canonical 新")

        _ = await sync(p.ipad, "4-4 iPad 拿到核准（本機時鐘較新）")
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + delta - cost,
                       "iPad＝canonical（B＋δ）＋自己還沒被套用的兌換（−cost）")
        XCTAssertEqual(p.ipad.kid(s.kidId)?.totalStarsEarned, base.totalStarsEarned + deltaTot)
        await switchTo(p.ipad)
        XCTAssertTrue(UnexplainedStarStore.load(code: code).isEmpty, "自己寫的差異：不出無法解釋的卡片")

        _ = await sync(p.creator, "4-5 媽媽手機套用兌換")
        let applied = await serverApplied()
        XCTAssertTrue(applied.contains(spend.id), "兌換事件進 A")
        let afterSpend = try await serverKid(s.kidId)
        XCTAssertEqual(afterSpend.currentStars, base.currentStars + delta - cost)
        XCTAssertEqual(p.creator.kid(s.kidId)?.currentStars, base.currentStars + delta - cost)

        _ = await sync(p.ipad, "4-6 iPad 再一輪")
        XCTAssertTrue(p.ipad.outbox.committedEvents(code: code).isEmpty)
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + delta - cost, "不重複扣")
    }

    // MARK: - 5. 第一次啟用（§6）

    /// 開關開了、建立者路線跑起來了，但 iPad 還沒在家長區做 §6 檢視：iPad 不寫成員記錄、不記事件，
    /// 媽媽手機看不到提交。
    func testFriendScenario_unactivatedMemberWritesNothing() async throws {
        let p = try await stageA()
        let s = p.seed
        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        let callsBefore = await gateway.calls.count
        let uploaded = await sync(p.ipad, "5-1 iPad 提交（還沒做 §6）")
        let calls = Array(await gateway.calls.dropFirst(callsBefore))

        XCTAssertFalse(uploaded)
        XCTAssertEqual(p.ipad.service.twoWaySyncRoute, .member)
        XCTAssertTrue(p.ipad.service.memberNeedsActivationReview, "家長區會自動跳出 §6 檢視")
        XCTAssertEqual(p.ipad.service.memberUploadState, .waitingForReview)
        XCTAssertFalse(calls.contains("saveMemberRecord"), "§6 完成前不寫成員記錄")
        XCTAssertFalse(calls.contains("saveFamilyRecord"), "成員路線絕不寫 family-<code>")
        await switchTo(p.ipad)
        XCTAssertFalse(StarEventRecorder.shared.isRecording, "§6 完成前不記事件")
        let memberRecords = await gateway.memberRecords
        XCTAssertTrue(memberRecords.isEmpty)

        p.creator.service.requestMemberDiscovery(.manualSync)
        _ = await sync(p.creator, "5-2 媽媽手機發現查詢")
        let roster = try await serverRoster()
        XCTAssertNil(roster.status(memberId: memberId), "沒有記錄可以發現")
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .pending, "媽媽手機看不到提交")
    }

    /// §6 第一次啟用：啟用之前（單向期間）交的任務列在「這台改得比較新」，啟用時照 canonical 退回 pending
    /// （規格 §6.2：捨棄、不補送；今天已經交的要重交）。啟用、被允許之後重交，照常到媽媽手機。
    func testFriendScenario_firstActivationResetsSubmissionsMadeBeforeIt() async throws {
        let p = try await stageA()
        let s = p.seed
        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "6-1 iPad 第一輪（停在 §6）")
        XCTAssertTrue(p.ipad.service.memberNeedsActivationReview)

        let coordinator = try await activationCoordinator(for: p.ipad)
        await coordinator.prepare(family: p.ipad.world.family, profiles: p.ipad.profiles, context: p.ipad.world.context)
        XCTAssertEqual(coordinator.phase, .locked, "有東西要捨棄：先要家長 PIN")
        XCTAssertEqual(coordinator.mode, .firstTime)
        XCTAssertTrue(coordinator.report.locallyEdited.contains { $0.id == s.instance1 },
                      "單向期間交的任務列在「這台改得比較新」")
        coordinator.unlock()
        await coordinator.activate(family: p.ipad.world.family, profiles: p.ipad.profiles, context: p.ipad.world.context)
        XCTAssertEqual(coordinator.phase, .activated)
        XCTAssertNotNil(coordinator.backupURL, "動手前自動備份")
        XCTAssertEqual(p.ipad.instance(s.instance1)?.status, .pending, "canonical 全勝：啟用前交的要重交")

        _ = await sync(p.ipad, "6-2 iPad 啟用後第一輪（寫成員記錄）")
        XCTAssertFalse(p.ipad.service.memberNeedsActivationReview)
        let record = await gateway.memberRecords[memberRecordName]
        XCTAssertNotNil(record?.activation, "記錄上有啟用狀態")
        try await approveMember(p)

        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "6-3 iPad 重交")
        _ = await sync(p.creator, "6-4 媽媽手機合併")
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .submitted, "啟用之後的提交照常到媽媽手機")
    }

    // MARK: - 6. 開關關閉後再開啟（§6.5）

    /// kill switch → 雙向暫停（iPad 顯示暫停中、關閉期間的提交送不過去）→ generation 加 1 再開 → iPad 簡短檢視一次
    /// （關閉期間交的照 canonical 退回）→ 不必重新允許，重交照常到媽媽手機，核准的星星照常回到 iPad。
    func testFriendScenario_killSwitchThenReopen_memberReviewsAgainWithoutReapproval() async throws {
        let p = try await bringUp()
        let s = p.seed
        let base = try await serverKid(s.kidId)
        let firstEpoch = try await serverEpoch()

        // kill switch：兩台讀到新鮮可信的 0。
        setConfig(on: false, generation: 1)
        _ = await sync(p.creator, "7-1 媽媽手機寫出「關」")
        let offState = try await serverSyncState()
        XCTAssertFalse(offState.on)
        _ = await sync(p.ipad, "7-2 iPad 暫停")
        XCTAssertNil(p.ipad.service.twoWaySyncRoute)
        XCTAssertEqual(p.ipad.service.memberPausedStarEvents, 0, "iPad 狀態卡：雙向同步暫停中")
        XCTAssertFalse(p.ipad.service.memberWaitingForCreatorUpgrade, "暫停不是「等建立家庭的手機更新」")

        // 關閉期間 iPad 交的任務：照 1.16 寫回被拒，媽媽手機看不到。
        let savesBefore = await gateway.memberSaves.count
        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "7-3 iPad 關閉期間提交")
        XCTAssertTrue(p.ipad.service.memberUploadNotAllowed)
        let savesDuringPause = await gateway.memberSaves.count
        XCTAssertEqual(savesDuringPause, savesBefore, "關閉期間不寫成員記錄")
        _ = await sync(p.creator, "7-4 媽媽手機關閉期間一輪")
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .pending)

        // generation 加 1 再開。
        setConfig(on: true, generation: 2)
        _ = await sync(p.creator, "7-5 媽媽手機寫出「開」（換世代）")
        _ = await sync(p.creator, "7-6 媽媽手機建立者路線")
        XCTAssertEqual(p.creator.service.twoWaySyncRoute, .creator)
        let secondEpoch = try await serverEpoch()
        XCTAssertNotEqual(secondEpoch, firstEpoch, "換世代")
        let rosterAfterReopen = try await serverRoster()
        XCTAssertEqual(rosterAfterReopen.status(memberId: memberId), MemberRosterStatus.active,
                       "名單不重置：iPad 不必重新允許")

        _ = await sync(p.ipad, "7-7 iPad 看到新世代")
        XCTAssertEqual(p.ipad.service.twoWaySyncRoute, .member)
        XCTAssertTrue(p.ipad.service.memberNeedsActivationReview, "§6.5：換世代要簡短檢視一次")
        let coordinator = try await activationCoordinator(for: p.ipad)
        await coordinator.prepare(family: p.ipad.world.family, profiles: p.ipad.profiles, context: p.ipad.world.context)
        XCTAssertEqual(coordinator.mode, .generationChanged)
        XCTAssertTrue(coordinator.report.locallyEdited.contains { $0.id == s.instance1 },
                      "關閉期間交的任務列出來")
        if coordinator.phase == .locked {
            coordinator.unlock()
            await coordinator.activate(family: p.ipad.world.family, profiles: p.ipad.profiles, context: p.ipad.world.context)
        }
        XCTAssertEqual(coordinator.phase, .activated)
        XCTAssertEqual(p.ipad.instance(s.instance1)?.status, .pending, "關閉期間交的照 canonical 退回")

        _ = await sync(p.ipad, "7-8 iPad 重新啟用後第一輪")
        XCTAssertFalse(p.ipad.service.memberNeedsActivationReview)
        let rewritten = await gateway.memberRecords[memberRecordName]
        XCTAssertEqual(rewritten?.epoch, secondEpoch, "成員記錄換成新世代")

        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "7-9 iPad 重交")
        _ = await sync(p.creator, "7-10 媽媽手機合併")
        let creatorTask = try XCTUnwrap(p.creator.instance(s.instance1))
        XCTAssertEqual(creatorTask.status, .submitted, "不必重新允許，提交照常到媽媽手機")
        let events = try await approve(creatorTask, on: p.creator)
        let delta = events.reduce(0) { $0 + $1.dCur }
        _ = await sync(p.creator, "7-11 媽媽手機核准並發布")
        _ = await sync(p.ipad, "7-12 iPad 拿到核准")
        let final = try await serverKid(s.kidId)
        XCTAssertEqual(final.currentStars, base.currentStars + delta)
        XCTAssertEqual(p.ipad.instance(s.instance1)?.status, .approved)
        XCTAssertEqual(p.ipad.kid(s.kidId)?.currentStars, base.currentStars + delta, "星星回到 iPad")
    }

    // MARK: - 7. 負向情境：應該「不會」同步回去的

    /// 開關關閉（AppConfig＝0、記錄上沒有 extSyncState）＝1.16 的現況：iPad 照 1.16 寫 family-<code> 被拒、
    /// 不寫成員記錄；媽媽手機看不到提交；兩台的呼叫序列都和 1.16 逐字相同。
    func testFriendScenario_switchOffKeepsItOneWay() async throws {
        setConfig(on: false, generation: 0)
        let creatorWorld = try makeWorld()
        let seed = try seedCreatorWorld(creatorWorld)
        let creator = try makeDevice("creator", me: creatorId, world: creatorWorld, role: .creator)
        try await seedLegacyFamilyRecord(from: creatorWorld)
        var callsBefore = await gateway.calls.count
        let creatorFirst = await sync(creator, "8-1 媽媽手機（開關關閉）")
        var calls = Array(await gateway.calls.dropFirst(callsBefore))
        XCTAssertTrue(creatorFirst)
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "saveFamilyRecord"], "1.16 的序列")
        let keys = Set(await gateway.fields(of: familyName).keys)
        XCTAssertEqual(keys, ["familyCode", "dataJSON", "updatedAt", "deviceName"], "記錄上只有 1.16 的四個 key")

        let ipad = try await joinIPad(seed: seed)
        try await submit(XCTUnwrap(ipad.instance(seed.instance1)), on: ipad)
        callsBefore = await gateway.calls.count
        // WP-G 負向：開關關閉時即使留著量到的偏快值，也不提示（1.16 路線一律收掉）。
        ipad.service.memberClockAheadBy = 600
        let ipadUploaded = await sync(ipad, "8-2 iPad 提交（1.16 路線）")
        XCTAssertNil(ipad.service.memberClockAheadBy, "WP-G：1.16 路線收掉時鐘偏快值")
        XCTAssertNil(TwoWaySyncNoticesView.clockAheadMinutes(ipad.service), "WP-G：開關關閉不提示")
        calls = Array(await gateway.calls.dropFirst(callsBefore))
        XCTAssertFalse(ipadUploaded)
        XCTAssertEqual(calls, ["fetchFamilyRecord", "fetchFamilyRecord", "saveFamilyRecord", "currentUserRecordName"],
                       "1.16 的序列（最後一個是判斷寫回被拒）")
        XCTAssertTrue(ipad.service.memberUploadNotAllowed, "1.16：成員寫回被拒（中性說明）")
        XCTAssertFalse(ipad.service.memberWaitingForCreatorUpgrade, "開關是關：不講「等建立家庭的手機更新」")
        XCTAssertNil(ipad.service.twoWaySyncRoute)
        let memberSaves = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberSaves, 0, "不寫成員記錄")
        let memberQueries = await gateway.callCount("queryMemberRecords")
        XCTAssertEqual(memberQueries, 0)

        let creatorSecond = await sync(creator, "8-3 媽媽手機再一輪")
        XCTAssertTrue(creatorSecond)
        XCTAssertEqual(creator.instance(seed.instance1)?.status, .pending, "提交到不了媽媽手機（1.16 回報的現象）")
        let queue = await approvalQueue(on: creator)
        XCTAssertTrue(queue.isEmpty)
        let memberFetches = await gateway.callCount("fetchMemberRecords")
        XCTAssertEqual(memberFetches, 0)
    }

    /// 做完 §6 但媽媽還沒按允許（名單 pending）：內容不合併、事件不套用，名單只記 lastSeenAt；
    /// 允許之後同一次同步就合併（G5：允許寫進名單之後補跑一輪）。
    ///
    /// 負向對照：拿掉 G5「允許寫進名單之後補跑一輪」（`stateChangeFollowUp`）→ 9-5 那一次同步還看不到 iPad 的提交，這一支必紅。
    func testFriendScenario_pendingMemberIsNotMerged() async throws {
        let p = try await stageA()
        try await stageB(p)
        let s = p.seed
        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "9-1 iPad 送出提交（名單上還沒有自己）")
        let recorded = try await memberRecordInstance(s.instance1)
        XCTAssertEqual(recorded?.status, TaskStatus.submitted.rawValue, "前置：成員記錄上有 submitted")

        p.creator.service.requestMemberDiscovery(.manualSync)
        _ = await sync(p.creator, "9-2 媽媽手機發現查詢")
        let discovered = try await serverRoster()
        XCTAssertEqual(discovered.status(memberId: memberId), MemberRosterStatus.pending)
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .pending, "pending：內容不合併")

        _ = await sync(p.creator, "9-3 媽媽手機再一輪（pending 在批次讀清單裡）")
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .pending, "pending 第二輪仍不合併")
        let seen = try await serverRoster()
        XCTAssertNotNil(seen.member(memberId: memberId)?.lastSeenAt, "只記 lastSeenAt")
        let queue = await approvalQueue(on: p.creator)
        XCTAssertTrue(queue.isEmpty)
        _ = await sync(p.ipad, "9-4 iPad 看到自己是 pending")
        XCTAssertEqual(p.ipad.service.memberRosterStatus, MemberRosterStatus.pending, "iPad 狀態卡：等家長允許")

        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: p.creator.world.family))
        p.creator.service.enqueueRosterDecision(.allow, memberId: memberId, proof: proof)
        _ = await sync(p.creator, "9-5 媽媽手機送出允許（同一次同步補跑一輪）")
        let allowed = try await serverRoster()
        XCTAssertEqual(allowed.status(memberId: memberId), MemberRosterStatus.active)
        // 允許的那一輪本身用的是這一輪開始時讀到的名單（pending）；G5：允許寫進名單之後同一次同步補跑一輪，
        // 那一輪就合併 iPad 的提交（以前要等下一次回前景或下一個修改）。
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .submitted, "G5：允許的那一次同步就合併 iPad 的提交")
        _ = await sync(p.creator, "9-6 媽媽手機再一輪")
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .submitted, "之後照常是 submitted")
    }

    /// 只有 iPad 低於 minBuild（Austin 用 minBuild 擋掉有問題的 build）：iPad 維持 1.16（不寫成員記錄、
    /// 寫回被拒、不講「等建立家庭的手機更新」——要更新的是這台），媽媽手機照常走建立者路線。
    func testFriendScenario_belowMinBuildMemberStaysLegacy() async throws {
        let p = try await stageA()
        let s = p.seed
        setConfig(on: true, generation: 1, minBuild: 999_999, devices: [p.ipad])

        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad)
        _ = await sync(p.ipad, "10-1 iPad（低於 minBuild）提交")
        XCTAssertNil(p.ipad.service.twoWaySyncRoute, "iPad 走 1.16 路線")
        XCTAssertFalse(p.ipad.service.memberNeedsActivationReview, "不做 §6")
        XCTAssertTrue(p.ipad.service.memberUploadNotAllowed, "寫回照 1.16 被拒")
        XCTAssertFalse(p.ipad.service.memberWaitingForCreatorUpgrade, "要更新的是這台，不是建立家庭的那支手機")
        let memberSaves = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberSaves, 0, "不寫成員記錄")
        await switchTo(p.ipad)
        XCTAssertFalse(StarEventRecorder.shared.isRecording)

        p.creator.service.requestMemberDiscovery(.manualSync)
        _ = await sync(p.creator, "10-2 媽媽手機照常")
        XCTAssertEqual(p.creator.service.twoWaySyncRoute, .creator, "媽媽手機照常是建立者路線")
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .pending, "iPad 的提交送不過來")
    }

    // MARK: - 8. 開關已開、媽媽手機還沒寫出開關：iPad 看得出要去更新媽媽的手機

    /// AppConfig＝1、家庭記錄上沒有 extSyncState（媽媽手機還是 1.16，或更新後還沒打開）。iPad 照 1.16 路線同步、
    /// 寫回被拒，而且狀態卡講「建立家庭的那支手機更新到最新版後…」；跑完一整輪（含 1.16 路線的收尾）仍在。
    /// 媽媽手機更新並同步之後，iPad 改走成員路線，換成 §6 檢視。
    func testFriendScenario_memberSeesWaitingTextWhileCreatorHasNotTurnedOn() async throws {
        setConfig(on: true, generation: 1)
        let creatorWorld = try makeWorld()
        let seed = try seedCreatorWorld(creatorWorld)
        let creator = try makeDevice("creator", me: creatorId, world: creatorWorld, role: .creator)
        try await seedLegacyFamilyRecord(from: creatorWorld)   // 媽媽手機還沒用 1.17 同步過
        let ipad = try await joinIPad(seed: seed)

        try await submit(XCTUnwrap(ipad.instance(seed.instance1)), on: ipad)
        _ = await sync(ipad, "11-1 iPad（媽媽手機還沒寫出開關）")
        XCTAssertNil(ipad.service.twoWaySyncRoute, "成員不因自己讀到 1 就開")
        XCTAssertTrue(ipad.service.memberWaitingForCreatorUpgrade, "狀態卡：建立家庭的那支手機更新到最新版後…")
        XCTAssertTrue(ipad.service.memberUploadNotAllowed)
        let memberSaves = await gateway.callCount("saveMemberRecord")
        XCTAssertEqual(memberSaves, 0)
        let fields = await gateway.fields(of: familyName)
        XCTAssertNil(fields[FamilyRecordExtras.Key.syncState], "成員不替建立者寫開關")

        _ = await sync(ipad, "11-2 iPad 再一輪")
        XCTAssertTrue(ipad.service.memberWaitingForCreatorUpgrade, "跑完一整輪仍在")

        _ = await sync(creator, "11-3 媽媽手機更新並打開（state-only 寫出開關）")
        let state = try await serverSyncState()
        XCTAssertTrue(state.on)
        _ = await sync(ipad, "11-4 iPad 看到開關")
        XCTAssertEqual(ipad.service.twoWaySyncRoute, .member)
        XCTAssertFalse(ipad.service.memberWaitingForCreatorUpgrade, "等待說明收掉")
        XCTAssertTrue(ipad.service.memberNeedsActivationReview, "換成 §6 檢視")
    }

    // MARK: - 9. 已知限制：iPad 時鐘快超過 5 分鐘時，退回會彈回（釘住現況）

    /// 純函式：一次完整的「iPad 提交 → 成員匯出 → 建立者 (e) 夾限 → 建立者退回 → iPad 合併」。
    /// 建立者把成員快照所有時間戳夾到 `modificationDate＋300`（含 `submittedAt`，§9 F6 的緩解），退回後 canonical 的
    /// `submittedAt` 是夾過的值，iPad 本機仍是沒夾的——差一秒以上就被「提交對上裁決」的規則判成重新提交。
    /// 門檻：寫入延遲 2 秒時，快 302 秒以內退回站得住、快 303 秒起彈回。
    ///
    /// **這是已知限制的現況，不是想要的行為**：修正（兩邊用同一把尺重現建立者的夾限）排在之後的版本，
    /// 修好時把「彈回」的斷言翻過來。
    func testFriendScenario_fastMemberClock_mergeRulesBounceTheRejectionBeyondTheAllowance() throws {
        let server = Date(timeIntervalSince1970: 1_790_000_000)
        let day = Calendar.current.startOfDay(for: server)
        let id = UUID()
        let asg = UUID()
        func inst(_ status: TaskStatus, submittedAt: Date?, reviewedAt: Date? = nil,
                  updatedAt: Date?, reason: String? = nil) -> FamilySnapshotData.InstanceSnap {
            FamilySnapshotData.InstanceSnap(id: id, assignmentId: asg, date: day, status: status.rawValue,
                                            pointsAwarded: 0, submittedAt: submittedAt, reviewedAt: reviewedAt,
                                            updatedAt: updatedAt, rejectionReason: reason)
        }
        let allowance = MemberMergeGate.clockSkewAllowance

        /// skew：iPad 時鐘比伺服器快多少；write：提交後多久成員記錄寫上伺服器（modificationDate）。
        func roundTrip(skew: TimeInterval, write: TimeInterval = 2)
            throws -> (S: Date, J: Date, onIPad: String, creatorAfterMerge: String) {
            let S = server.addingTimeInterval(skew + 0.37)                 // TodayView 的 Date()（iPad 時鐘）
            let ipadLocal = inst(.submitted, submittedAt: S, updatedAt: S)
            // 成員匯出：夾到 iPad 自己的 now＋300（iPad 的 now ≥ S，夾不到 S）。
            let exported = try wire(MemberSnapshotCodec.clampingTimestamps(
                miniSnapshot([ipadLocal], exportedAt: S), to: S.addingTimeInterval(300)))
            // 建立者 (e)：夾到 modificationDate＋300。
            let mod1 = server.addingTimeInterval(write)
            let gated = MemberSnapshotCodec.clampingTimestamps(exported, to: mod1.addingTimeInterval(allowance))
            let gatedInst = try XCTUnwrap(gated.instances?.first)
            let J = try XCTUnwrap(gatedInst.submittedAt)
            let creatorPending = inst(.pending, submittedAt: nil, updatedAt: server.addingTimeInterval(-600))
            let merged = SnapshotMergeService.instanceWinner(local: creatorPending, remote: gatedInst)
            // 建立者退回（submittedAt 不動）→ canonical → iPad 合併。
            let R = server.addingTimeInterval(write + 30)
            let rejected = inst(.rejected, submittedAt: merged.submittedAt, reviewedAt: R, updatedAt: R,
                                reason: "再試一次")
            let canonical = try wire(miniSnapshot([rejected], exportedAt: R))
            let onIPad = SnapshotMergeService.instanceWinner(local: ipadLocal,
                                                             remote: try XCTUnwrap(canonical.instances?.first))
            return (S, J, onIPad.status, merged.status)
        }

        // 時鐘正常：退回站得住（快到 302 秒以內都是）。
        for skew in [0.0, 290, 302] {
            XCTAssertEqual(try roundTrip(skew: skew).onIPad, TaskStatus.rejected.rawValue, "快 \(Int(skew)) 秒")
        }
        // 已知限制：快 303 秒起，iPad 把退回判成「重新提交」，小孩仍看到等待審核。
        for skew in [303.0, 600, 3600, 86_400] {
            XCTAssertEqual(try roundTrip(skew: skew).onIPad, TaskStatus.submitted.rawValue, "快 \(Int(skew)) 秒")
        }
        let fast = try roundTrip(skew: 3600)
        XCTAssertEqual(fast.creatorAfterMerge, TaskStatus.submitted.rawValue, "建立者照常看到提交")
        XCTAssertEqual(fast.J, server.addingTimeInterval(2 + allowance), "J＝modificationDate＋300（S 被夾掉）")

        // iPad 之後任何一次重寫成員記錄：建立者夾出 T2 > J，建立者的退回也翻回 submitted。
        let later = try wire(MemberSnapshotCodec.clampingTimestamps(
            miniSnapshot([inst(.submitted, submittedAt: fast.S, updatedAt: fast.S)], exportedAt: fast.S),
            to: fast.S.addingTimeInterval(300)))
        let gated2 = MemberSnapshotCodec.clampingTimestamps(later, to: server.addingTimeInterval(120 + allowance))
        let creatorRejected = inst(.rejected, submittedAt: fast.J, reviewedAt: server.addingTimeInterval(32),
                                   updatedAt: server.addingTimeInterval(32), reason: "再試一次")
        let flipped = SnapshotMergeService.instanceWinner(local: creatorRejected,
                                                          remote: try XCTUnwrap(gated2.instances?.first))
        XCTAssertEqual(flipped.status, TaskStatus.submitted.rawValue, "已知限制：建立者的退回被翻回待審核")

        // 核准不受影響：approved 永遠贏 submitted；真正的重交照樣贏退回。
        let ipadLocal = inst(.submitted, submittedAt: fast.S, updatedAt: fast.S)
        let approvedCanon = inst(.approved, submittedAt: fast.J, reviewedAt: server.addingTimeInterval(32),
                                 updatedAt: server.addingTimeInterval(32))
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: ipadLocal, remote: approvedCanon).status,
                       TaskStatus.approved.rawValue, "核准不會彈回")
        let normal = try roundTrip(skew: 0)
        let reSubmitted = inst(.submitted, submittedAt: normal.J.addingTimeInterval(100),
                               updatedAt: normal.J.addingTimeInterval(100))
        let rejectedNormal = inst(.rejected, submittedAt: normal.J, reviewedAt: server.addingTimeInterval(32),
                                  updatedAt: server.addingTimeInterval(32))
        XCTAssertEqual(SnapshotMergeService.instanceWinner(local: reSubmitted, remote: rejectedNormal).status,
                       TaskStatus.submitted.rawValue, "真正的重交要贏")
    }

    /// 端到端的同一個已知限制。同一個測試行程兩台共用真實時鐘，沒辦法讓 iPad 單獨快錶；等價做法：
    /// iPad 提交時 `submittedAt＝now＋200`（成員匯出夾到 now＋300，夾不到——和實機一樣，實機是用 iPad 自己的快錶夾），
    /// 成員記錄寫上之後把它的 `modificationDate` 改成 `now－3600`（保留 recordChangeTag），等於伺服器時間比 iPad 慢
    /// 一小時以上。媽媽退回之後 iPad 仍是待審核；iPad 下一次重寫成員記錄，媽媽手機的退回也翻回待審核。星星不受影響。
    ///
    /// **這是已知限制的現況，不是想要的行為**；修好時把「彈回」的斷言翻過來。
    func testFriendScenario_fastMemberClock_rejectionBouncesBackEndToEnd() async throws {
        let p = try await bringUp()
        let s = p.seed
        let base = try await serverKid(s.kidId)
        let t0 = Date()
        let fastClock = t0.addingTimeInterval(200)

        try await submit(XCTUnwrap(p.ipad.instance(s.instance1)), on: p.ipad, clock: fastClock)
        _ = await sync(p.ipad, "12-1 iPad（快錶）送出提交")
        let mod1 = t0.addingTimeInterval(-3600)
        try await setMemberRecordModificationDate(mod1)

        _ = await sync(p.creator, "12-2 媽媽手機合併")
        let creatorTask = try XCTUnwrap(p.creator.instance(s.instance1))
        XCTAssertEqual(creatorTask.status, .submitted)
        let J = try XCTUnwrap(creatorTask.submittedAt)
        XCTAssertEqual(J.timeIntervalSince(mod1.addingTimeInterval(MemberMergeGate.clockSkewAllowance)), 0,
                       accuracy: 1, "(e) 把 submittedAt 夾成 modificationDate＋300")

        try await reject(creatorTask, on: p.creator, reason: "再試一次")
        _ = await sync(p.creator, "12-3 媽媽手機發布退回")
        let canonicalTask = try await serverInstance(s.instance1)
        XCTAssertEqual(canonicalTask?.status, TaskStatus.rejected.rawValue)

        _ = await sync(p.ipad, "12-4 iPad 合併退回")
        XCTAssertEqual(p.ipad.instance(s.instance1)?.status, .submitted,
                       "已知限制：退回在 iPad 被判成重新提交，小孩仍看到等待審核")
        // WP-G（F31）：iPad 讀回自己那一版成員記錄，用伺服器的 modificationDate 量出快了約一小時 → 設定頁提示。
        // 負向對照：`MemberClockSkew.aheadBy` 一律回 nil（拿掉偵測）→ 這三行必紅。
        let ahead = try XCTUnwrap(p.ipad.service.memberClockAheadBy, "WP-G：iPad 量到時鐘偏快")
        XCTAssertEqual(ahead, 3600, accuracy: 120)
        XCTAssertEqual(TwoWaySyncNoticesView.clockAheadMinutes(p.ipad.service), 60)
        XCTAssertTrue(TwoWaySyncNoticesView.hasAny(p.ipad.service), "設定頁同步卡要放提示這一塊")
        XCTAssertNil(TwoWaySyncNoticesView.clockAheadMinutes(p.creator.service), "建立者不提示")

        try await submit(XCTUnwrap(p.ipad.instance(s.instance2)), on: p.ipad, clock: fastClock.addingTimeInterval(30))
        _ = await sync(p.ipad, "12-5 iPad 交第二個任務（成員記錄重寫）")
        try await setMemberRecordModificationDate(mod1.addingTimeInterval(10))
        _ = await sync(p.creator, "12-6 媽媽手機再合併")
        XCTAssertEqual(p.creator.instance(s.instance1)?.status, .submitted, "已知限制：媽媽手機的退回被翻回")
        let queue = await approvalQueue(on: p.creator)
        XCTAssertTrue(queue.contains { $0.id == s.instance1 }, "已知限制：退回過的任務重新出現在待審核")
        let finalKid = try await serverKid(s.kidId)
        XCTAssertEqual(finalKid.currentStars, base.currentStars, "星星不受影響")
    }

    /// WP-G（F31）：門檻＝建立者夾限 300 秒（剛好 300 不提示、301 提示）；伺服器沒給時間不提示；
    /// 只有這一輪走成員路線才顯示（建立者路線、1.16 路線即使有值也不顯示）。
    func testClockAheadNotice_thresholdAndRouteGate() {
        let server = Date(timeIntervalSinceReferenceDate: 800_000_000)
        XCTAssertNil(MemberClockSkew.aheadBy(localWriteStartedAt: server.addingTimeInterval(300), serverModifiedAt: server))
        XCTAssertNil(MemberClockSkew.aheadBy(localWriteStartedAt: server.addingTimeInterval(-900), serverModifiedAt: server),
                     "本機比伺服器慢：不是這個缺口")
        XCTAssertNil(MemberClockSkew.aheadBy(localWriteStartedAt: server.addingTimeInterval(3600), serverModifiedAt: nil))
        XCTAssertEqual(MemberClockSkew.aheadBy(localWriteStartedAt: server.addingTimeInterval(301), serverModifiedAt: server), 301)
        XCTAssertEqual(MemberClockSkew.minutes(301), 5)
        XCTAssertEqual(MemberClockSkew.minutes(10), 1, "至少 1 分鐘")

        let service = CloudKitSyncService(gateway: gateway)   // 不同步，只看設定頁的守門
        service.memberClockAheadBy = 600
        service.twoWaySyncRoute = nil
        XCTAssertNil(TwoWaySyncNoticesView.clockAheadMinutes(service), "1.16 路線不顯示")
        service.twoWaySyncRoute = .creator
        XCTAssertNil(TwoWaySyncNoticesView.clockAheadMinutes(service), "建立者路線不顯示")
        service.twoWaySyncRoute = .member
        XCTAssertEqual(TwoWaySyncNoticesView.clockAheadMinutes(service), 10)
        service.memberClockAheadBy = nil
        XCTAssertNil(TwoWaySyncNoticesView.clockAheadMinutes(service), "時鐘正常不顯示")
    }

    // MARK: - 10. F30：「拒絕」反灰的持久清單是每台自己的

    /// iPad 上小孩兌換、媽媽手機還沒合併時 Austin 在 Console 加了 generation（開著換世代）：iPad 的扣星變成舊世代，
    /// 在媽媽手機上卡（預設略過）。媽媽手機「拒絕」這筆兌換要反灰，持久清單（`RedemptionDenyHold`，F30）記在媽媽手機；
    /// iPad 是成員裝置，沒有舊世代卡、從來不寫這份清單，iPad 的「拒絕」不受媽媽手機的清單影響。
    ///
    /// 負向對照：`perDeviceKeys` 拿掉 `RedemptionDenyHold.key` → 兩台共用同一份清單，iPad 讀到媽媽手機的扣星，這一支必紅。
    func testFriendScenario_redemptionDenyHoldStaysOnTheCreatorPhone() async throws {
        let p = try await bringUp()
        let s = p.seed
        let firstEpoch = try await serverEpoch()

        let spend = try await redeem(s.rewardId, child: s.kidId, on: p.ipad)
        let parts = spend.src.split(separator: ":")
        let redemptionId = try XCTUnwrap(parts.count == 3 ? UUID(uuidString: String(parts[1])) : nil,
                                         "前置：扣星的來源是 rdm:<兌換 id>:spend")
        _ = await sync(p.ipad, "13-1 iPad 送出兌換")
        let onRecord = await memberRecordEventIds()
        XCTAssertTrue(onRecord.contains(spend.id), "前置：扣星在成員記錄上")

        // 媽媽手機合併之前開著換世代：iPad 的扣星變成舊世代、上卡。
        setConfig(on: true, generation: 2)
        _ = await sync(p.creator, "13-2 媽媽手機換世代")
        XCTAssertEqual(p.creator.service.twoWaySyncRoute, .creator)
        let secondEpoch = try await serverEpoch()
        XCTAssertNotEqual(secondEpoch, firstEpoch, "前置：換世代")
        XCTAssertTrue(p.creator.service.creatorPendingConfirmations.contains { $0.id == spend.id },
                      "前置：iPad 的舊世代扣星在媽媽手機上卡")
        await switchTo(p.creator)
        XCTAssertEqual(RedemptionDenyHold.load(code: code), [spend.id], "持久清單記在媽媽手機")
        XCTAssertEqual(p.creator.service.redemptionDenyBlock(redemptionId: redemptionId), .onCard, "媽媽手機的拒絕反灰")

        await switchTo(p.ipad)
        XCTAssertTrue(RedemptionDenyHold.load(code: code).isEmpty, "iPad 沒有媽媽手機的清單")
        XCTAssertNil(p.ipad.service.redemptionDenyBlock(redemptionId: redemptionId),
                     "iPad 沒有舊世代卡，拒絕不受媽媽手機的清單影響")
        _ = await sync(p.ipad, "13-3 iPad 看到新世代")
        XCTAssertEqual(p.ipad.service.twoWaySyncRoute, .member)
        XCTAssertTrue(RedemptionDenyHold.load(code: code).isEmpty, "成員路線從來不寫這份清單")

        await switchTo(p.creator)
        XCTAssertEqual(RedemptionDenyHold.load(code: code), [spend.id], "切回媽媽手機：清單還在")
    }

    // MARK: - 兩台裝置的搭建（開關打開之後的一次性步驟）

    /// 媽媽手機（1.16 建的家庭）讀到開關 → state-only 寫出開關＋epoch＋空名單 → 同一次同步補跑一輪建立者路線（G5）；
    /// iPad 以代碼加入。
    private func stageA() async throws -> Pair {
        setConfig(on: true, generation: 1)
        let creatorWorld = try makeWorld()
        let seed = try seedCreatorWorld(creatorWorld)
        let creator = try makeDevice("creator", me: creatorId, world: creatorWorld, role: .creator)
        try await seedLegacyFamilyRecord(from: creatorWorld)

        let first = await sync(creator, "A1 媽媽手機 state-only（寫開關＋epoch）＋補跑建立者路線")
        XCTAssertTrue(first)
        let state = try await serverSyncState()
        XCTAssertTrue(state.on, "前置：extSyncState.on")
        // G5：寫開的那一次同步就補跑一輪建立者路線，媽媽手機不必再回前景一次。
        XCTAssertEqual(creator.service.twoWaySyncRoute, .creator, "G5：寫開的那一次同步就走到建立者路線")
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "G5：寫開的那一次同步就啟用建立者記錄器")
        let second = await sync(creator, "A2 媽媽手機再一輪（一般的建立者路線）")
        XCTAssertTrue(second)
        XCTAssertEqual(creator.service.twoWaySyncRoute, .creator, "前置：建立者路線")
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "前置：建立者記錄器啟用")

        let ipad = try await joinIPad(seed: seed)
        return Pair(creator: creator, ipad: ipad, seed: seed)
    }

    /// iPad 第一輪（停在 §6）→ 家長在 iPad 做 §6 檢視（報告空＝直接啟用）→ iPad 一輪寫成員記錄。
    private func stageB(_ p: Pair) async throws {
        let first = await sync(p.ipad, "B1 iPad 第一輪（停在 §6 檢視）")
        XCTAssertFalse(first)
        XCTAssertEqual(p.ipad.service.twoWaySyncRoute, .member, "前置：成員路線")
        XCTAssertTrue(p.ipad.service.memberNeedsActivationReview, "前置：等 §6 檢視")
        let noRecord = await gateway.memberRecords[memberRecordName]
        XCTAssertNil(noRecord)

        let coordinator = try await activationCoordinator(for: p.ipad)
        await coordinator.prepare(family: p.ipad.world.family, profiles: p.ipad.profiles, context: p.ipad.world.context)
        if coordinator.phase == .locked {
            coordinator.unlock()
            await coordinator.activate(family: p.ipad.world.family, profiles: p.ipad.profiles, context: p.ipad.world.context)
        }
        XCTAssertEqual(coordinator.phase, .activated, "前置：§6 啟用完成（\(coordinator.diagnostic ?? "-")）")
        XCTAssertTrue(StarEventRecorder.shared.isRecording, "前置：成員記錄器啟用")

        let second = await sync(p.ipad, "B2 iPad 啟用後第一輪（寫成員記錄）")
        XCTAssertFalse(second)
        let record = await gateway.memberRecords[memberRecordName]
        XCTAssertNotNil(record?.dataJSON, "前置：成員記錄帶內容")
    }

    /// 媽媽手機發現 iPad（pending）→ 家長允許（PIN 憑證）→ 名單 active → 合併一輪 → iPad 看到 active。
    private func approveMember(_ p: Pair) async throws {
        p.creator.service.requestMemberDiscovery(.manualSync)
        _ = await sync(p.creator, "C1 媽媽手機發現查詢")
        let pending = try await serverRoster()
        XCTAssertEqual(pending.status(memberId: memberId), MemberRosterStatus.pending, "前置：pending")
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: p.creator.world.family))
        p.creator.service.enqueueRosterDecision(.allow, memberId: memberId, proof: proof)
        _ = await sync(p.creator, "C2 媽媽手機送出允許")
        let active = try await serverRoster()
        XCTAssertEqual(active.status(memberId: memberId), MemberRosterStatus.active, "前置：active")
        _ = await sync(p.creator, "C3 媽媽手機合併 active 成員")
        _ = await sync(p.ipad, "C4 iPad 看到 active")
        XCTAssertEqual(p.ipad.service.memberRosterStatus, MemberRosterStatus.active, "前置：iPad 看到 active")
    }

    private func bringUp() async throws -> Pair {
        let p = try await stageA()
        try await stageB(p)
        try await approveMember(p)
        return p
    }

    /// iPad 以家庭代碼加入：把 canonical 合併進一個空的本機 store（小孩、任務、實例、獎勵同 id）。
    private func joinIPad(seed: Seed) async throws -> Device {
        let ipad = try makeDevice("ipad", me: memberId, world: try makeWorld(), role: .member)
        await switchTo(ipad)
        let canonical = try await serverSnapshot()
        try SnapshotMergeService.mergeRemote(canonical, into: ipad.world.family, context: ipad.world.context)
        XCTAssertNotNil(ipad.kid(seed.kidId), "前置：加入後 iPad 有小孩")
        XCTAssertNotNil(ipad.instance(seed.instance1), "前置：加入後 iPad 有今天的任務")
        XCTAssertNotNil(ipad.reward(seed.rewardId), "前置：加入後 iPad 有獎勵")
        return ipad
    }

    private func activationCoordinator(for device: Device) async throws -> MemberActivationCoordinator {
        await switchTo(device)
        let backup = device.directory.appendingPathComponent("backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        return MemberActivationCoordinator(code: code, gateway: gateway,
                                           deviceTag: device.service.memberDeviceTag,
                                           outbox: device.outbox, defaults: .standard,
                                           backupDirectory: backup, appVersion: "1.17")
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
        try context.save()
        return World(container: container, context: context, family: family)
    }

    private func makeDevice(_ label: String, me: String, world: World, role: FamilyRole) throws -> Device {
        let directory = root.appendingPathComponent(label, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let outbox = StarEventOutbox(directory: directory)
        let store = CreatorSyncStore(directory: directory)
        let service = CloudKitSyncService(gateway: gateway, outbox: outbox, creatorStore: store)
        let device = Device(label: label, me: me, world: world, directory: directory,
                            outbox: outbox, store: store, service: service)
        device.defaults[FamilyRoleStore.key] = role.rawValue
        if let config = configForNewDevices, let data = try? JSONEncoder().encode(config) {
            device.defaults[AppConfigCache.defaultsKey] = data
        }
        devices.append(device)
        return device
    }

    /// 媽媽手機的家庭：小倢（10／10）、兩個每天的任務（刷牙 easy、整理書包 medium）、今天的兩個實例（pending）、
    /// 一個 3 顆星的獎勵。
    private func seedCreatorWorld(_ world: World) throws -> Seed {
        let family = world.family
        let kid = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        world.context.insert(kid)
        kid.currentStars = 10
        kid.totalStarsEarned = 10
        kid.starsUpdatedAt = Date().addingTimeInterval(-86_400)
        let t1 = TaskTemplate(family: family, title: "刷牙", iconName: "star.fill", category: .hygiene, difficulty: .easy)
        let t2 = TaskTemplate(family: family, title: "整理書包", iconName: "star.fill", category: .chores, difficulty: .medium)
        world.context.insert(t1)
        world.context.insert(t2)
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-86_400 * 3)
        let a1 = TaskAssignment(template: t1, assignedTo: kid, recurrenceRule: .daily, startDate: start)
        let a2 = TaskAssignment(template: t2, assignedTo: kid, recurrenceRule: .daily, startDate: start)
        world.context.insert(a1)
        world.context.insert(a2)
        let today = Calendar.current.startOfDay(for: Date())
        let i1 = TaskInstance(assignment: a1, date: today)
        let i2 = TaskInstance(assignment: a2, date: today)
        world.context.insert(i1)
        world.context.insert(i2)
        let reward = Reward(family: family, title: "看卡通", iconName: "tv", cost: 3, tier: .small)
        world.context.insert(reward)
        try world.context.save()
        return Seed(kidId: kid.id, instance1: i1.id, instance2: i2.id, rewardId: reward.id)
    }

    /// 1.16 建立的家庭記錄（只有四個 key），建立者＝媽媽。
    private func seedLegacyFamilyRecord(from world: World) async throws {
        let snapshot = FamilySnapshotData(from: world.family, profiles: world.family.profiles ?? [], hiddenChildIds: [])
        await gateway.seedFamilyRecord(name: familyName, fields: [
            "familyCode": .string(code),
            "dataJSON": .data(try JSONEncoder.snapshotEncoder.encode(snapshot)),
            "updatedAt": .date(Date()),
            "deviceName": .string("_creator_device_116")
        ], creator: creatorId)
    }

    /// 每台各自讀 AppConfig：把一份新鮮、驗證通過的快取放進指定的裝置（沒指定＝目前所有裝置＋之後新建的）。
    private func setConfig(on: Bool, generation: Int64, minBuild: Int64 = 0, devices targets: [Device]? = nil) {
        let cache = AppConfigCache(
            config: AppConfigDTO(memberSyncEnabled: on, generation: generation, minBuild: minBuild,
                                 heldChildDeletionHours: 24, note: nil, updatedAt: Date(),
                                 creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                                 lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName),
            verdict: AppConfigSwitch.Verdict.trusted.storageValue, fetchedAt: Date(),
            lastKnownMinBuild: minBuild, lastKnownGeneration: generation
        )
        if targets == nil { configForNewDevices = cache }
        for device in targets ?? devices {
            if device === current {
                cache.save(to: .standard)
            } else if let data = try? JSONEncoder().encode(cache) {
                device.defaults[AppConfigCache.defaultsKey] = data
            }
        }
    }

    // MARK: - 裝置切換與同步

    /// 切到某一台：存下目前那台的 per-device key、放回目標那台的；記錄器指到那台的 outbox 並以那台的
    /// MemberSyncState `prime`（＝那台冷啟動時的狀態）；閘道身分切成那台的 Apple ID。
    private func switchTo(_ device: Device) async {
        let defaults = UserDefaults.standard
        if current !== device {
            if let current {
                var stored: [String: Any] = [:]
                for key in perDeviceKeys {
                    if let value = defaults.object(forKey: key) { stored[key] = value }
                }
                current.defaults = stored
            }
            for key in perDeviceKeys { defaults.removeObject(forKey: key) }
            for (key, value) in device.defaults { defaults.set(value, forKey: key) }
        }
        StarEventRecorder.shared.configure(outbox: device.outbox, defaults: .standard)
        StarEventRecorder.shared.prime(code: code)
        await gateway.setMe(device.me)
        current = device
    }

    /// 一輪同步。成員路線的每一輪都檢查 F12：絕不寫 family-<code>、一律回 false。
    @discardableResult
    private func sync(_ device: Device, _ label: String) async -> Bool {
        await switchTo(device)
        let callsBefore = await gateway.calls.count
        let result = await device.service.syncAndWait(family: device.world.family, profiles: device.profiles,
                                                      context: device.world.context)
        let during = Array(await gateway.calls.dropFirst(callsBefore))
        let service = device.service
        if service.twoWaySyncRoute == .member {
            XCTAssertFalse(during.contains("saveFamilyRecord") || during.contains("saveOverwritingFamilyRecord"),
                           "\(label)：成員路線絕不寫 family-<code>（F12）")
            XCTAssertFalse(result, "\(label)：成員路線一律回 false（F12）")
        }
        print("[FRIEND-2WAY] \(label)：\(device.label) 回傳＝\(result) route＝\(service.twoWaySyncRoute?.diagnosticName ?? "nil") "
              + "syncError＝\(service.syncError ?? "-") creatorDiag＝\(service.creatorRoundDiagnostic ?? "-") "
              + "memberDiag＝\(service.memberRecordDiagnostic ?? "-") upload＝\(service.memberUploadState)")
        return result
    }

    // MARK: - 產品碼 UI 動作的資料面（逐行照抄）

    /// TodayView 的提交（pending 或 rejected → submitted）。`clock`＝那台裝置的 `Date()`。
    private func submit(_ task: TaskInstance, on device: Device, clock: Date = Date()) async throws {
        await switchTo(device)
        guard task.status == .pending || task.status == .rejected else {
            return XCTFail("submit 前置：\(task.status)")
        }
        if task.status == .rejected { task.rejectionReason = nil }
        task.status = .submitted
        task.submittedAt = clock
        task.updatedAt = clock
        try device.world.context.save()
    }

    /// ApprovalQueueView.approveTask 的資料面。回傳這次交易 commit 的事件。
    @discardableResult
    private func approve(_ task: TaskInstance, on device: Device) async throws -> [StarEvent] {
        await switchTo(device)
        guard task.status == .submitted || task.status == .rejected else {
            XCTFail("approve 前置：\(task.status)")
            return []
        }
        let before = Set(device.outbox.committedEvents(code: code).map(\.id))
        let previousStatus = task.status
        task.status = .approved
        task.rejectionReason = nil
        task.reviewedAt = Date()
        task.updatedAt = Date()
        if let child = task.assignment?.assignedTo {
            guard PointsService.awardPoints(for: task, child: child) else {
                StarEventRecorder.shared.discard()
                device.world.context.rollback()
                task.status = previousStatus
                XCTFail("awardPoints 寫 outbox 失敗")
                return []
            }
            if TaskSchedulerService.allTasksCompletedToday(for: child) {
                PointsService.updateStreak(for: child)
                _ = PointsService.checkDailyBonus(for: child, family: device.world.family)
            }
        }
        guard !StarEventRecorder.shared.transactionFailed else {
            XCTFail("transactionFailed")
            return []
        }
        if let child = task.assignment?.assignedTo {
            AchievementService.checkAchievements(for: child, in: device.world.context)
        }
        try device.world.context.save()
        StarEventRecorder.shared.commit()
        return device.outbox.committedEvents(code: code).filter { !before.contains($0.id) }
    }

    /// ApprovalQueueView.rejectTask 的資料面（submittedAt 不動）。
    private func reject(_ task: TaskInstance, on device: Device, reason: String) async throws {
        await switchTo(device)
        guard task.status == .submitted else { return XCTFail("reject 前置：\(task.status)") }
        task.status = .rejected
        task.rejectionReason = reason.isEmpty ? nil : reason
        task.reviewedAt = Date()
        task.updatedAt = Date()
        try device.world.context.save()
    }

    /// RewardShopView.redeemSelected 的資料面。回傳這次交易 commit 的扣星事件。
    private func redeem(_ rewardId: UUID, child childId: UUID, on device: Device) async throws -> StarEvent {
        await switchTo(device)
        let reward = try XCTUnwrap(device.reward(rewardId))
        let child = try XCTUnwrap(device.kid(childId))
        let before = Set(device.outbox.committedEvents(code: code).map(\.id))
        _ = try XCTUnwrap(PointsService.redeemReward(reward, for: child, in: device.world.context), "兌換要成功")
        try device.world.context.save()
        StarEventRecorder.shared.commit()
        let events = device.outbox.committedEvents(code: code).filter { !before.contains($0.id) }
        XCTAssertEqual(events.count, 1, "兌換記一筆扣星事件")
        return try XCTUnwrap(events.first)
    }

    /// ApprovalQueueView 的待審核條件（status == .submitted 且小孩不在 PendingChildDeletions）。
    private func approvalQueue(on device: Device) async -> [TaskInstance] {
        await switchTo(device)
        let hidden = PendingChildDeletions.ids()
        let all = (try? device.world.context.fetch(FetchDescriptor<TaskInstance>())) ?? []
        return all.filter { task in
            guard task.status == .submitted else { return false }
            guard let owner = task.owningChild else { return true }
            return !hidden.contains(owner.id)
        }
    }

    // MARK: - 讀伺服器

    private func serverSnapshot() async throws -> FamilySnapshotData {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        return try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
    }

    private func serverKid(_ id: UUID) async throws -> FamilySnapshotData.ChildSnap {
        let snapshot = try await serverSnapshot()
        return try XCTUnwrap(snapshot.children.first { $0.id == id })
    }

    private func serverInstance(_ id: UUID) async throws -> FamilySnapshotData.InstanceSnap? {
        try await serverSnapshot().instances?.first { $0.id == id }
    }

    private func serverRoster() async throws -> FamilyRoster {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields[FamilyRecordExtras.Key.roster]?.dataValue)
        return FamilyRoster(try JSONDecoder.snapshotDecoder.decode(FamilyRosterPayload.self, from: data))
    }

    private func serverApplied() async -> AppliedStarEventSet {
        let fields = await gateway.fields(of: familyName)
        return AppliedStarEventSet.unpack(fields[FamilyRecordExtras.Key.appliedStarEvents]?.dataValue)
    }

    private func serverSyncState() async throws -> ExtSyncState {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields[FamilyRecordExtras.Key.syncState]?.dataValue)
        return try JSONDecoder.snapshotDecoder.decode(ExtSyncState.self, from: data)
    }

    private func serverEpoch() async throws -> String {
        let fields = await gateway.fields(of: familyName)
        return try XCTUnwrap(fields[FamilyRecordExtras.Key.epoch]?.stringValue)
    }

    private func memberRecordInstance(_ id: UUID) async throws -> FamilySnapshotData.InstanceSnap? {
        let record = await gateway.memberRecords[memberRecordName]
        guard let data = record?.dataJSON else { return nil }
        let snapshot = try MemberRecordCoder.decoder.decode(FamilySnapshotData.self, from: data)
        return snapshot.instances?.first { $0.id == id }
    }

    private func memberRecordEventIds() async -> Set<UUID> {
        let record = await gateway.memberRecords[memberRecordName]
        return Set(StarEvent.decodeList(record?.starEventsJSON).events.map(\.id))
    }

    /// 伺服器時鐘落後的等價模擬：只改 modificationDate，recordChangeTag 原樣保留（建立者照樣當成新的一版）。
    private func setMemberRecordModificationDate(_ date: Date) async throws {
        let stored = await gateway.memberRecords[memberRecordName]
        var dto = try XCTUnwrap(stored)
        dto.modificationDate = date
        await gateway.setMemberRecord(dto)
    }

    // MARK: - 純函式那一支的小工具

    private func miniSnapshot(_ instances: [FamilySnapshotData.InstanceSnap], exportedAt: Date) -> FamilySnapshotData {
        FamilySnapshotData(version: FamilySnapshotData.currentVersion, exportedAt: exportedAt, familyName: "兩個 Apple ID",
                           levelDefinitions: [], taskTemplates: [], rewards: [], children: [],
                           tombstones: nil, instances: instances, redemptions: nil, achievements: nil,
                           penalties: nil, penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
                           travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil,
                           travelOwnerRecordName: nil)
    }

    /// 線上格式來回一次（ISO8601、整秒）。
    private func wire(_ snapshot: FamilySnapshotData) throws -> FamilySnapshotData {
        try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self,
                                               from: JSONEncoder.snapshotEncoder.encode(snapshot))
    }
}
