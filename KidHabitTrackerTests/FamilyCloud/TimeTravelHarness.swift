import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

// MARK: - 「時間流逝」同步情境的劇本骨架（1.17.1 第二輪，agent S3）
//
// `TwoAppleIDFriendScenarioTests` 的搭法（兩個 Apple ID 共用一個假公開庫、每台自己的 store／outbox／UserDefaults）
// 再加上「時間會走」：
//
//   第 0 天 bringUp ──► 第 1 天手機動作 ──► advance(7) ──► 第 8 天建立者才開
//
// **產品碼裡的「現在」一律是 `Date()`，沒有注入點**，所以時間不是把時鐘往前撥，而是把「已經存下來、會拿來算年齡的時間」
// 往回推（`advance(days:)`）：
//   * 每台 outbox 裡事件的 `at`（成員端顯示值與 90 天過期都用它計齡）
//   * 伺服器上每筆記錄的 `modificationDate`（建立者用成員記錄的伺服器時間計齡；60 天內容時效）
//   * 成員記錄的 `updatedAt`／`baseCanonicalAt`、記錄上事件的 `at`
//   * 全勤事件 src 裡的日期 `bonusset:<child>:<yyyyMMdd>`（暫存器 7 天窗口看的是它）
// **刻意不推**的：快照與本機 store 裡的星星時鐘（`starsUpdatedAt`）與 `SelfWrittenStars` 出處——它們只拿來彼此比大小
// （最後寫入者勝、出處三元組全等），一起不動就保住先後關係；只推其中一邊反而會造出假的 §4.8 差異。
// AppConfig 快取也不推（等於每台每一輪都重新讀到新鮮的開關）。
//
// **已知限制（內容仲裁）**：建立者合併成員記錄的內容時，(e) 把成員快照的時鐘夾到「成員記錄的伺服器時間＋5 分鐘」。
// `advance` 推回了伺服器時間、沒推快照與本機 store 的時鐘，所以「成員寫完記錄 → advance → 建立者合併」這個順序裡，
// 成員快照的時鐘會被夾到過去、輸給建立者本機沒推的時鐘（例如刪除標記）。星星不受影響（(g) 中和，星星只走事件）；
// 劇本若要斷言**內容**（小孩復活、任務狀態），讓成員在建立者合併的同一天重寫記錄（天天用的那台本來就會）。
//
// 劇本一行一個動作：
//   try await memberRound(p, at: 1, "第 1 天手機")
//   try await creatorRound(p, at: 8, "第 8 天建立者才開")
// 矩陣擴充（拓撲 × 缺席天數 × 動作 × 中途事件）只要加一支照這個節奏寫的測試。
//
// **內部 API 集中在檔尾的 `TimeTravelAdapter`**（§6 協調器、outbox 檔案格式、刪除卡片的決定、§4.8 旗標、事件分類）：
// S1／S2 改了這些型別的簽名，只要修 adapter 一處，劇本不動。劇本本身只走 `TwoAppleIDFriendScenarioTests` 同一層的入口
// （`syncAndWait`、`PointsService` 的資料面、伺服器上的記錄）。

/// 一台裝置：自己的 store、outbox 目錄、`CloudKitSyncService`、per-device UserDefaults。
@MainActor
final class TimeTravelDevice {
    let label: String
    let me: String
    let container: ModelContainer
    let context: ModelContext
    let family: Family
    let directory: URL
    let outbox: StarEventOutbox
    let service: CloudKitSyncService
    /// 不在前景時，這台的 per-device UserDefaults。
    var defaults: [String: Any] = [:]
    /// 1.17.2（G6）：這台的裝置識別碼（`CloudKitSyncService.deviceIdentifierOverride`，`switchTo` 時設定或清空）。
    /// nil＝沿用測試行程共用的那一個（既有情境全部是 nil，行為不變：同一個 Apple ID 的成員兄弟裝置靠共用的
    /// 識別碼才算檢視過）。只有「同一個 Apple ID 的兩台建立者」要分出 vault 在哪一台時才給（6b、L4）。
    /// 改這一欄用 `assignDeviceId(_:to:)`（`+CreatorSibling.swift`），測試結束時覆寫一定會清掉。
    var deviceId: String?

    init(label: String, me: String, container: ModelContainer, context: ModelContext, family: Family,
         directory: URL, outbox: StarEventOutbox, service: CloudKitSyncService, deviceId: String? = nil) {
        self.label = label
        self.me = me
        self.container = container
        self.context = context
        self.family = family
        self.directory = directory
        self.outbox = outbox
        self.service = service
        self.deviceId = deviceId
    }

    var profiles: [UserProfile] { family.profiles ?? [] }
    func kid(_ id: UUID) -> UserProfile? { profiles.first { $0.id == id } }
    func stars(_ id: UUID) -> Int? { kid(id)?.currentStars }
    func instance(_ id: UUID) -> TaskInstance? {
        ((try? context.fetch(FetchDescriptor<TaskInstance>())) ?? []).first { $0.id == id }
    }
}

struct TimeTravelSeed {
    let kidId: UUID
    let instance1: UUID
    let instance2: UUID
    /// 1.17.2（G8）：`seedCreatorWorld` 建的兩個範本（「刷牙」→ instance1、「整理書包」→ instance2）。
    let template1: UUID
    let template2: UUID
}

/// 拓撲（審查第一路 §2）：T1＝建立者（iPad）幾乎不開、成員（手機）天天用；T2＝建立者（手機）天天開、成員（iPad）久久開一次。
/// 兩台的角色一樣，差別只在劇本裡誰隔幾天才跑一輪。
enum TimeTravelTopology: String {
    case t1CreatorRarelyOpens = "T1"
    case t2MemberRarelyOpens = "T2"
}

@MainActor
struct TimeTravelPair {
    let creator: TimeTravelDevice
    let member: TimeTravelDevice
    let seed: TimeTravelSeed
}

/// §6 檢視的結果（adapter 從協調器抄出來的值，不把協調器本身交給劇本）。
struct TimeTravelActivation {
    enum Phase: Equatable {
        case activated
        case failed(String)
        case other(String)
    }
    /// nil ＝ 這台不必檢視（記錄上已有 activation、這台也檢視過）。
    var mode: MemberActivationMode?
    var phase: Phase
    /// 掃描報告裡有星星差異的小孩 → 「保留」會補送的目前星星差額（畫面上的「這台 X、家庭 Y」）。
    var starDiffKeepDelta: [UUID: Int]
    var offeredKeep: Bool
    var diagnostic: String?
}

@MainActor
class TimeTravelSyncHarness: XCTestCase {

    let code = "TIMETRAV01"
    let creatorId = "_creator_tt"
    let memberId = "_member_tt"
    var familyName: String { "family-\(code)" }
    var memberRecordName: String { "family-\(code)-m-\(memberId)" }

    private(set) var root: URL!
    /// 假公開庫本體（讀伺服器、注入錯誤用）。
    private(set) var gateway: FakeFamilyCloudGateway!
    /// 每台的 `CloudKitSyncService` 與 §6 協調器實際拿到的閘道：原樣轉給 `gateway`，可以在成員讀自己記錄時插一個觀察點（F4）。
    private(set) var hooked: HookedFamilyCloudGateway!
    private var savedDefaults: [String: Any?] = [:]
    private(set) var current: TimeTravelDevice?
    private(set) var devices: [TimeTravelDevice] = []
    private var configForNewDevices: AppConfigCache?
    /// 劇本的虛擬日（bringUp＝第 0 天）。
    private(set) var day: Double = 0
    /// F4：伺服器（與成員）時鐘比建立者慢幾秒。0＝沒有偏差。
    private(set) var serverLag: TimeInterval = 0

    var sharedKeys: [String] {
        ["familyCode", FamilyCreatorPin.key(for: code), TravelShareSettings.iCloudSyncKey,
         DebugSwitchOverride.defaultsKey]
    }

    var perDeviceKeys: [String] {
        [AppConfigCache.defaultsKey, FamilyRoleStore.key,
         PendingChildDeletions.key, PendingMemberRecordCleanup.key,
         MemberSyncState.key(code: code), UnexplainedStarStore.key(code: code),
         SelfWrittenStars.key(code: code), StarSiblingWriters.key(code: code),
         SkippedStarEventsNotice.key(code: code), SeenExpiredStarEvents.key(code: code),
         MemberDiscoveryThrottle.key(code: code), MemberRecordLabel.key(for: code),
         LegacyOverwriteStore.key(code: code), SeenExtrasRebuilt.key(code: code),
         CreatorDeviceLabel.key(for: code), RemovedNoticeAcknowledged.key(code: code),
         FamilyDeletedNotice.key, RedemptionDenyHold.key(code: code)]
    }

    // MARK: - setUp／tearDown

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        let keys = sharedKeys + perDeviceKeys
        savedDefaults = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        for key in keys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        _ = FamilyCreatorPin.pinIfAbsent(creatorId, code: code)
        ICloudSignInTestOverride.forced = true
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TimeTravelSync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        gateway = FakeFamilyCloudGateway()
        await gateway.setEnforceCreatorWrite(true)
        hooked = HookedFamilyCloudGateway(base: gateway)
        current = nil
        devices = []
        configForNewDevices = nil
        day = 0
        serverLag = 0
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

    // MARK: - 搭建

    /// 建立者（1.16 建的家庭）讀到開關 → 寫出開關＋epoch → 成員以代碼加入。小孩 `kidStars` 顆（目前＝累積）。
    func stageA(kidStars: Int = 10) async throws -> TimeTravelPair {
        setConfig(on: true, generation: 1)
        let creator = try makeDevice("creator", me: creatorId, role: .creator)
        let seed = try seedCreatorWorld(creator, kidStars: kidStars)
        try await seedLegacyFamilyRecord(from: creator)
        try await round(creator, "A1 建立者寫開關（G5 同一次補跑建立者路線）")
        XCTAssertEqual(creator.service.twoWaySyncRoute, .creator, "前置：建立者路線")
        try await round(creator, "A2 建立者再一輪")
        let member = try await joinMember(seed: seed)
        return TimeTravelPair(creator: creator, member: member, seed: seed)
    }

    /// 成員第一輪（停在 §6）→ §6 檢視（有差異就解鎖並照 `keep` 選）→ 啟用後第一輪（寫成員記錄）。
    @discardableResult
    func activateMember(_ p: TimeTravelPair, keep: Bool = true) async throws -> TimeTravelActivation {
        try await round(p.member, "§6 前第一輪（停在檢視）")
        XCTAssertTrue(p.member.service.memberNeedsActivationReview, "前置：成員等 §6 檢視")
        let outcome = try await memberActivation(on: p.member, expecting: .firstTime, keep: keep)
        XCTAssertEqual(outcome.phase, .activated, "前置：§6 啟用完成（\(outcome.diagnostic ?? "-")）")
        try await round(p.member, "§6 啟用後第一輪（寫成員記錄）")
        return outcome
    }

    /// 建立者發現成員（pending）→ 家長允許（PIN 憑證）→ 名單 active → 合併 → 成員看到 active。
    func approveMember(_ p: TimeTravelPair, at day: Double? = nil) async throws {
        if let day { try await advanceTo(day: day) }
        p.creator.service.requestMemberDiscovery(.manualSync)
        try await round(p.creator, "C1 建立者發現查詢")
        let pending = try await serverRoster()
        XCTAssertEqual(pending.status(memberId: memberId), MemberRosterStatus.pending, "前置：名單 pending")
        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: p.creator.family))
        p.creator.service.enqueueRosterDecision(.allow, memberId: memberId, proof: proof)
        try await round(p.creator, "C2 建立者送出允許")
        let active = try await serverRoster()
        XCTAssertEqual(active.status(memberId: memberId), MemberRosterStatus.active, "前置：名單 active")
        try await round(p.creator, "C3 建立者合併 active 成員")
        try await round(p.member, "C4 成員看到 active")
    }

    /// stageA ＋ 成員啟用（沒有差異＝直接啟用）＋ 允許。
    func bringUp(kidStars: Int = 10) async throws -> TimeTravelPair {
        let p = try await stageA(kidStars: kidStars)
        try await activateMember(p)
        try await approveMember(p)
        return p
    }

    /// 成員以家庭代碼加入：canonical 合併進一個空的本機 store。
    func joinMember(seed: TimeTravelSeed, label: String = "member") async throws -> TimeTravelDevice {
        let member = try makeDevice(label, me: memberId, role: .member)
        await switchTo(member)
        let canonical = try await serverSnapshot()
        try SnapshotMergeService.mergeRemote(canonical, into: member.family, context: member.context)
        XCTAssertNotNil(member.kid(seed.kidId), "前置：加入後成員有小孩")
        return member
    }

    /// 同一個 Apple ID 的另一台：私有庫把 `mirrorOf` 的小孩星星（含時鐘）鏡射過來。
    func joinSiblingOfMember(mirrorOf source: TimeTravelDevice, seed: TimeTravelSeed) async throws -> TimeTravelDevice {
        let sibling = try await joinMember(seed: seed, label: "member-sibling")
        let from = try XCTUnwrap(source.kid(seed.kidId))
        let to = try XCTUnwrap(sibling.kid(seed.kidId))
        to.currentStars = from.currentStars
        to.totalStarsEarned = from.totalStarsEarned
        to.starsUpdatedAt = from.starsUpdatedAt
        to.updatedAt = from.updatedAt
        try sibling.context.save()
        return sibling
    }

    /// §6 檢視（`MemberActivationView` 背後那一支）：掃描 → 有東西要捨棄就解 PIN、照 `keep` 選 → 開始。
    /// `deviceTag` nil ＝ 這台服務自己的代號（同一個行程裡所有服務共用；同 Apple ID 第二台要另外給一個）。
    func memberActivation(on device: TimeTravelDevice, expecting mode: MemberActivationMode?, keep: Bool,
                          deviceTag: String? = nil) async throws -> TimeTravelActivation {
        await switchTo(device)
        let backup = device.directory.appendingPathComponent("backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        let outcome = await TimeTravelAdapter.runActivation(
            code: code, gateway: hooked, deviceTag: deviceTag ?? device.service.memberDeviceTag,
            outbox: device.outbox, backupDirectory: backup, keep: keep,
            family: device.family, profiles: device.profiles, context: device.context)
        if let mode {
            XCTAssertEqual(outcome.mode, mode, "§6 檢視模式")
        }
        print("[TIME-TRAVEL] §6 \(device.label)：mode=\(outcome.mode.map { "\($0)" } ?? "nil") phase=\(outcome.phase) "
              + "diffs=\(outcome.starDiffKeepDelta) keepOffered=\(outcome.offeredKeep) diag=\(outcome.diagnostic ?? "-")")
        return outcome
    }

    // MARK: - 時間

    /// 時間往前走（＝把會拿來算年齡的已存時間往回推；見檔頭）。
    func advance(days: Double) async throws { try await advance(seconds: days * 86_400) }
    func advance(minutes: Double) async throws { try await advance(seconds: minutes * 60) }

    func advanceTo(day target: Double) async throws {
        XCTAssertGreaterThanOrEqual(target, day, "劇本的日子只能往前走")
        guard target > day else { return }
        try await advance(days: target - day)
    }

    private func advance(seconds: TimeInterval) async throws {
        guard seconds > 0 else { return }
        // 1.17.2 G1／G2：以「天」存的時間（A／已決定的天數、建立者鏡像）要知道這一段之前已經走了多久，
        // 跨過幾個整天才推幾天（分次走的小數天累計起來才對）。
        let elapsed = day * 86_400
        for device in devices {
            try TimeTravelAdapter.ageOutbox(device.outbox, code: code, by: seconds)
            TimeTravelAdapter.ageMirror(CreatorSyncStore(directory: device.directory), code: code,
                                        by: seconds, elapsed: elapsed)
        }
        await TimeTravelAdapter.ageServer(gateway, by: seconds, elapsed: elapsed)
        day += seconds / 86_400
    }

    /// F4：伺服器時鐘（以及和它同步的成員）比建立者慢 `seconds`。已經在伺服器上的記錄一次往回推，
    /// 之後每一輪寫出去的記錄在那一輪收尾時照推（`round`）。
    func setServerLag(_ seconds: TimeInterval) async {
        let delta = seconds - serverLag
        if delta != 0 {
            await TimeTravelAdapter.shiftServerModificationDates(gateway, writtenSince: .distantPast, by: delta)
        }
        serverLag = seconds
        // 1.17.1 第二輪（S1 補）：寫入的**當下**就回伺服器時間（真的 CloudKit 在 save 的回應裡就是伺服器時鐘）。以前只在
        // 這一輪收尾才把時間往回推，產品在同一輪拿 save 回來的 modificationDate 量時鐘偏差時看到的是建立者的時鐘，量不到。
        await hooked.setServerLag(seconds)
    }

    // MARK: - 一輪同步

    @discardableResult
    func creatorRound(_ p: TimeTravelPair, at day: Double? = nil, _ label: String) async throws -> Bool {
        if let day { try await advanceTo(day: day) }
        return try await round(p.creator, label)
    }

    @discardableResult
    func memberRound(_ p: TimeTravelPair, at day: Double? = nil, _ label: String) async throws -> Bool {
        if let day { try await advanceTo(day: day) }
        return try await round(p.member, label)
    }

    /// 一輪 `syncAndWait`。成員路線每一輪都檢查 F12（絕不寫 family-<code>、一律回 false）。
    @discardableResult
    func round(_ device: TimeTravelDevice, _ label: String) async throws -> Bool {
        await switchTo(device)
        let callsBefore = await gateway.calls.count
        let startedAt = Date()
        let result = await device.service.syncAndWait(family: device.family, profiles: device.profiles,
                                                      context: device.context)
        if serverLag != 0 {
            await TimeTravelAdapter.shiftServerModificationDates(gateway, writtenSince: startedAt, by: serverLag)
        }
        let during = Array(await gateway.calls.dropFirst(callsBefore))
        let service = device.service
        if service.twoWaySyncRoute == .member {
            XCTAssertFalse(during.contains("saveFamilyRecord") || during.contains("saveOverwritingFamilyRecord"),
                           "\(label)：成員路線絕不寫 family-<code>（F12）")
            XCTAssertFalse(result, "\(label)：成員路線一律回 false（F12）")
        }
        print("[TIME-TRAVEL] 第 \(String(format: "%.1f", day)) 天 \(label)：\(device.label) 回傳＝\(result) "
              + "route＝\(service.twoWaySyncRoute?.diagnosticName ?? "nil") syncError＝\(service.syncError ?? "-") "
              + "creatorDiag＝\(service.creatorRoundDiagnostic ?? "-") memberDiag＝\(service.memberRecordDiagnostic ?? "-") "
              + "upload＝\(service.memberUploadState)")
        return result
    }

    /// 切到某一台：per-device key 整組換掉、記錄器指到那台的 outbox 並以那台的狀態 prime、閘道身分切成那台的 Apple ID。
    func switchTo(_ device: TimeTravelDevice) async {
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
        // 1.17.2（G6）：這台的裝置識別碼（nil＝清掉覆寫，回到行程共用的那一個）。
        CloudKitSyncService.deviceIdentifierOverride = device.deviceId
        current = device
    }

    /// 每台各自讀 AppConfig：把一份新鮮、驗證通過的快取放進指定的裝置（沒指定＝目前所有裝置＋之後新建的）。
    func setConfig(on: Bool, generation: Int64, devices targets: [TimeTravelDevice]? = nil) {
        let cache = AppConfigCache(
            config: AppConfigDTO(memberSyncEnabled: on, generation: generation, minBuild: 0,
                                 heldChildDeletionHours: 24, note: nil, updatedAt: Date(),
                                 creatorUserRecordName: AppConfigSwitch.trustedOwnerRecordName,
                                 lastModifiedUserRecordName: AppConfigSwitch.trustedOwnerRecordName),
            verdict: AppConfigSwitch.Verdict.trusted.storageValue, fetchedAt: Date(),
            lastKnownMinBuild: 0, lastKnownGeneration: generation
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

    // MARK: - 產品碼 UI 動作的資料面（同 `TwoAppleIDFriendScenarioTests`，逐行照抄）

    /// TodayView 的提交（pending 或 rejected → submitted）。
    func submit(_ instanceId: UUID, on device: TimeTravelDevice) async throws {
        await switchTo(device)
        let task = try XCTUnwrap(device.instance(instanceId), "\(device.label) 有這個實例")
        guard task.status == .pending || task.status == .rejected else {
            return XCTFail("submit 前置：\(task.status)")
        }
        if task.status == .rejected { task.rejectionReason = nil }
        task.status = .submitted
        task.submittedAt = Date()
        task.updatedAt = Date()
        try device.context.save()
    }

    /// ApprovalQueueView.approveTask 的資料面（含全勤）。回傳這次交易 commit 的事件（記錄器沒在記時是空的）。
    @discardableResult
    func approve(_ instanceId: UUID, on device: TimeTravelDevice) async throws -> [StarEvent] {
        await switchTo(device)
        let task = try XCTUnwrap(device.instance(instanceId), "\(device.label) 有這個實例")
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
                device.context.rollback()
                task.status = previousStatus
                XCTFail("awardPoints 寫 outbox 失敗")
                return []
            }
            if TaskSchedulerService.allTasksCompletedToday(for: child) {
                PointsService.updateStreak(for: child)
                _ = PointsService.checkDailyBonus(for: child, family: device.family)
            }
        }
        guard !StarEventRecorder.shared.transactionFailed else {
            XCTFail("transactionFailed")
            return []
        }
        if let child = task.assignment?.assignedTo {
            AchievementService.checkAchievements(for: child, in: device.context)
        }
        try device.context.save()
        StarEventRecorder.shared.commit()
        return device.outbox.committedEvents(code: code).filter { !before.contains($0.id) }
    }

    /// 提交＋核准（同一台上家長直接審）。回傳這次的星星差額（看本機值，記錄器沒在記時也算得到）與事件。
    @discardableResult
    func completeTask(_ instanceId: UUID, kid kidId: UUID,
                      on device: TimeTravelDevice) async throws -> (delta: Int, events: [StarEvent]) {
        try await submit(instanceId, on: device)
        let before = try XCTUnwrap(device.stars(kidId))
        let events = try await approve(instanceId, on: device)
        let after = try XCTUnwrap(device.stars(kidId))
        return (after - before, events)
    }

    /// StarCorrectionSheet.apply 的資料面（家長校正星星）。
    @discardableResult
    func adjust(_ delta: Int, kid kidId: UUID, on device: TimeTravelDevice) async throws -> [StarEvent] {
        await switchTo(device)
        let child = try XCTUnwrap(device.kid(kidId))
        let before = Set(device.outbox.committedEvents(code: code).map(\.id))
        guard PointsService.adjustStars(child: child, dCur: delta, dTot: max(0, delta)) else {
            StarEventRecorder.shared.discard()
            device.context.rollback()
            XCTFail("adjustStars 寫 outbox 失敗")
            return []
        }
        try device.context.save()
        StarEventRecorder.shared.commit()
        return device.outbox.committedEvents(code: code).filter { !before.contains($0.id) }
    }

    /// 沒有事件的星星變動：1.16 單向期間這台加的（寫回被拒、只在本機），或同一個 Apple ID 的 1.16 兄弟裝置經私有庫鏡射進來的。
    func starsWithoutEvent(_ delta: Int, kid kidId: UUID, on device: TimeTravelDevice,
                           clock: Date = Date()) async throws {
        await switchTo(device)
        let child = try XCTUnwrap(device.kid(kidId))
        child.currentStars += delta
        child.totalStarsEarned += max(0, delta)
        child.starsUpdatedAt = clock
        child.updatedAt = clock
        try device.context.save()
    }

    /// 把這台本機小孩的星星時鐘往回推（F4：成員時鐘＝伺服器時鐘，比建立者慢）。outbox 事件的 `at` 一起推。
    func shiftLocalClock(of device: TimeTravelDevice, kid kidId: UUID, by seconds: TimeInterval) async throws {
        await switchTo(device)
        let child = try XCTUnwrap(device.kid(kidId))
        let before = child.starsUpdatedAt
        child.starsUpdatedAt = child.starsUpdatedAt?.addingTimeInterval(seconds)
        try device.context.save()
        try TimeTravelAdapter.ageOutbox(device.outbox, code: code, by: -seconds)
        // 1.17.1 第二輪（S1 補）：§4.8 出處裡這個小孩的時鐘是同一個時鐘寫的（PointsService 記事件時累加），一起推——
        // 只推星星時鐘會造出「本機≠出處」的假 §4.8 差異（檔頭「刻意不推」那一條的同一個理由）。
        TimeTravelAdapter.shiftSelfWrittenClock(code: code, kid: kidId, from: before, by: seconds)
    }

    /// 家庭設定「每日完成獎勵」開、`stars` 顆（家庭層的本機設定，不進快照），並給小孩一筆連續紀錄。
    func enableDailyBonus(on device: TimeTravelDevice, stars: Int, kid kidId: UUID) async throws {
        await switchTo(device)
        device.family.dailyCompletionBonusEnabled = true
        device.family.dailyCompletionBonusStars = stars
        let child = try XCTUnwrap(device.kid(kidId))
        if child.streakRecord == nil {
            let streak = StreakRecord(child: child)
            device.context.insert(streak)
            child.streakRecord = streak
        }
        try device.context.save()
    }

    /// SettingsView.deleteChild 的資料面（建立者在自己裝置刪小孩）。
    ///
    /// 1.17.1 第二輪（I）起產品碼改走兩段式卡片［刪除］同一條路（`PendingChildDeletionDecision.confirmDelete`：
    /// 建立者路線上 cascade 前切 vault、存檔後記 journal decision＝deleted，再寫標記刪列）。以前這裡逐行照抄的是
    /// 舊的「先寫標記再刪列」，繞過了 vault／journal，H2 就量不到修法（vault 內 30 天才算 parked、基準才續帶）。
    func deleteChildOnCreator(_ kidId: UUID, on device: TimeTravelDevice) async throws {
        await switchTo(device)
        let child = try XCTUnwrap(device.kid(kidId))
        try TimeTravelAdapter.deleteChildFromSettings(child, family: device.family, context: device.context,
                                                      deviceDirectory: device.directory)
    }

    /// 家長總覽「另一台裝置刪除了『X』」卡的［保留］。
    func keepRemotelyDeletedChild(_ kidId: UUID, on device: TimeTravelDevice) async throws {
        await switchTo(device)
        let child = try XCTUnwrap(device.kid(kidId))
        try TimeTravelAdapter.keepRemotelyDeletedChild(child, family: device.family, context: device.context,
                                                       deviceDirectory: device.directory)
    }

    // MARK: - 讀伺服器

    func serverSnapshot() async throws -> FamilySnapshotData {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields["dataJSON"]?.dataValue)
        return try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
    }

    /// canonical 裡的小孩（不在＝nil）。
    func serverKid(_ id: UUID) async throws -> FamilySnapshotData.ChildSnap? {
        try await serverSnapshot().children.first { $0.id == id }
    }

    /// canonical 裡一定要有的小孩。
    func requireServerKid(_ id: UUID) async throws -> FamilySnapshotData.ChildSnap {
        let child = try await serverKid(id)
        return try XCTUnwrap(child, "canonical 裡有這個小孩")
    }

    func serverRoster() async throws -> FamilyRoster {
        let fields = await gateway.fields(of: familyName)
        let data = try XCTUnwrap(fields[FamilyRecordExtras.Key.roster]?.dataValue)
        return FamilyRoster(try JSONDecoder.snapshotDecoder.decode(FamilyRosterPayload.self, from: data))
    }

    func serverEpoch() async throws -> String {
        let fields = await gateway.fields(of: familyName)
        return try XCTUnwrap(fields[FamilyRecordExtras.Key.epoch]?.stringValue)
    }

    /// 成員記錄上目前的事件（沒有記錄或沒有事件＝空）。
    func memberRecordEvents() async -> [StarEvent] {
        let record = await gateway.memberRecords[memberRecordName]
        return StarEvent.decodeList(record?.starEventsJSON).events
    }

    // MARK: - 內部

    /// 1.17.2（G5、G6）：不再是 private——`+CreatorSibling.swift` 的 `joinSiblingOfCreator` 用它建第二台建立者。
    /// `deviceId` 見 `TimeTravelDevice.deviceId`；給了就登記測試結束時清掉覆寫。
    func makeDevice(_ label: String, me: String, role: FamilyRole, deviceId: String? = nil) throws -> TimeTravelDevice {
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
        let directory = root.appendingPathComponent(label, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let outbox = StarEventOutbox(directory: directory)
        let store = CreatorSyncStore(directory: directory)
        let service = CloudKitSyncService(gateway: hooked, outbox: outbox, creatorStore: store)
        let device = TimeTravelDevice(label: label, me: me, container: container, context: context, family: family,
                                      directory: directory, outbox: outbox, service: service, deviceId: deviceId)
        if deviceId != nil { clearDeviceIdentifierOverrideOnTeardown() }
        device.defaults[FamilyRoleStore.key] = role.rawValue
        if let config = configForNewDevices, let data = try? JSONEncoder().encode(config) {
            device.defaults[AppConfigCache.defaultsKey] = data
        }
        devices.append(device)
        return device
    }

    /// 建立者的家庭：一個小孩、兩個每天的任務、今天的兩個實例（pending）。
    private func seedCreatorWorld(_ device: TimeTravelDevice, kidStars: Int) throws -> TimeTravelSeed {
        let family = device.family
        let context = device.context
        let kid = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        context.insert(kid)
        kid.currentStars = kidStars
        kid.totalStarsEarned = kidStars
        kid.starsUpdatedAt = Date().addingTimeInterval(-86_400)
        let t1 = TaskTemplate(family: family, title: "刷牙", iconName: "star.fill", category: .hygiene, difficulty: .easy)
        let t2 = TaskTemplate(family: family, title: "整理書包", iconName: "star.fill", category: .chores, difficulty: .medium)
        context.insert(t1)
        context.insert(t2)
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-86_400 * 3)
        let a1 = TaskAssignment(template: t1, assignedTo: kid, recurrenceRule: .daily, startDate: start)
        let a2 = TaskAssignment(template: t2, assignedTo: kid, recurrenceRule: .daily, startDate: start)
        context.insert(a1)
        context.insert(a2)
        let today = Calendar.current.startOfDay(for: Date())
        let i1 = TaskInstance(assignment: a1, date: today)
        let i2 = TaskInstance(assignment: a2, date: today)
        context.insert(i1)
        context.insert(i2)
        try context.save()
        return TimeTravelSeed(kidId: kid.id, instance1: i1.id, instance2: i2.id, template1: t1.id, template2: t2.id)
    }

    /// 1.16 建立的家庭記錄（只有四個 key），建立者＝creatorId。
    private func seedLegacyFamilyRecord(from device: TimeTravelDevice) async throws {
        let snapshot = FamilySnapshotData(from: device.family, profiles: device.profiles, hiddenChildIds: [])
        await gateway.seedFamilyRecord(name: familyName, fields: [
            "familyCode": .string(code),
            "dataJSON": .data(try JSONEncoder.snapshotEncoder.encode(snapshot)),
            "updatedAt": .date(Date()),
            "deviceName": .string("_creator_device_116")
        ], creator: creatorId)
    }
}

// MARK: - 閘道：原樣轉給假公開庫，成員讀自己記錄時可以插一個觀察點

/// `CloudKitSyncService` 成員路線 ③ 合併 canonical 之後、⑥a 重算之前有一個 await（`locateMine` 讀自己的成員記錄）。
/// F4 要看的「③ 有沒有把本機剛加的星蓋回去」只存在這段空檔裡，所以在 `fetchMemberRecords` 插一個 @MainActor 觀察點。
/// 其餘一律原樣轉給 `FakeFamilyCloudGateway`（呼叫紀錄、錯誤注入都還在它身上）。
actor HookedFamilyCloudGateway: FamilyCloudGateway {

    let base: FakeFamilyCloudGateway
    private var memberFetchHook: (@MainActor @Sendable ([String]) async -> Void)?
    /// F4：伺服器時鐘比建立者（＝測試行程的 `Date()`）慢幾秒。寫入的當下就把伺服器時間往回推，回應裡帶的也是它。
    private var serverLag: TimeInterval = 0

    init(base: FakeFamilyCloudGateway) { self.base = base }

    func setMemberFetchHook(_ hook: (@MainActor @Sendable ([String]) async -> Void)?) { memberFetchHook = hook }
    func setServerLag(_ seconds: TimeInterval) { serverLag = seconds }

    private func lagStoredFamilyRecord(_ name: String) async -> Date? {
        guard serverLag != 0, var record = await base.records[name] else { return nil }
        record.modificationDate = record.modificationDate.addingTimeInterval(-serverLag)
        await base.setRecord(name, record)
        return record.modificationDate
    }

    func currentUserRecordName() async -> String? { await base.currentUserRecordName() }
    func invalidateIdentityCache() async { await base.invalidateIdentityCache() }
    func fetchFamilyRecord(name: String) async throws -> FamilyRecordDTO { try await base.fetchFamilyRecord(name: name) }

    @discardableResult
    func saveFamilyRecord(base record: FamilyRecordDTO?, name: String,
                          fields: [String: FamilyFieldValue]) async throws -> FamilyRecordDTO {
        var saved = try await base.saveFamilyRecord(base: record, name: name, fields: fields)
        if let lagged = await lagStoredFamilyRecord(name) { saved.modificationDate = lagged }
        return saved
    }

    func saveOverwritingFamilyRecord(name: String, fields: [String: FamilyFieldValue]) async throws {
        try await base.saveOverwritingFamilyRecord(name: name, fields: fields)
        _ = await lagStoredFamilyRecord(name)
    }

    func deleteRecord(name: String) async throws { try await base.deleteRecord(name: name) }
    func fetchAppConfig(name: String) async throws -> AppConfigDTO { try await base.fetchAppConfig(name: name) }

    func fetchMemberRecords(names: [String]) async throws -> [MemberRecordFetch] {
        if let hook = memberFetchHook { await hook(names) }
        return try await base.fetchMemberRecords(names: names)
    }

    func queryMemberRecords(familyCode: String, limit: Int) async throws -> [MemberRecordDTO] {
        try await base.queryMemberRecords(familyCode: familyCode, limit: limit)
    }

    @discardableResult
    func saveMemberRecord(base record: MemberRecordDTO?, dto: MemberRecordDTO) async throws -> MemberRecordDTO {
        var saved = try await base.saveMemberRecord(base: record, dto: dto)
        if serverLag != 0, var stored = await base.memberRecords[dto.recordName], let modified = stored.modificationDate {
            stored.modificationDate = modified.addingTimeInterval(-serverLag)
            await base.setMemberRecord(stored)
            saved.modificationDate = stored.modificationDate
        }
        return saved
    }

    func deletePrivateMirrorZone() async throws { try await base.deletePrivateMirrorZone() }
}

// MARK: - Adapter：劇本碰到的內部 API 全部在這裡（S1／S2 改簽名時只修這一處）

@MainActor
enum TimeTravelAdapter {

    // MARK: §6 協調器（`MemberActivationCoordinator`）

    /// 掃描 → 有東西要捨棄就解 PIN（`.locked` → `unlock`）、照 `keep` 設「保留這台多出的星星」→ 開始。
    static func runActivation(code: String, gateway: FamilyCloudGateway, deviceTag: String,
                              outbox: StarEventOutbox, backupDirectory: URL, keep: Bool,
                              family: Family, profiles: [UserProfile],
                              context: ModelContext) async -> TimeTravelActivation {
        let coordinator = MemberActivationCoordinator(code: code, gateway: gateway, deviceTag: deviceTag,
                                                      outbox: outbox, defaults: .standard,
                                                      backupDirectory: backupDirectory, appVersion: "1.17.1")
        await coordinator.prepare(family: family, profiles: profiles, context: context)
        // prepare 回到 `.activated` 而且報告是空的：可能是「不必檢視」（mode 不變），也可能是報告空＝直接啟用。
        let reviewed = coordinator.phase != .activated || !coordinator.report.isEmpty
            || coordinator.diagnostic != nil || coordinator.backupURL != nil
        let report = coordinator.report
        let offered = coordinator.offersKeepLocalStars
        if coordinator.phase == .locked {
            coordinator.unlock()
            coordinator.keepLocalStars = keep
            await coordinator.activate(family: family, profiles: profiles, context: context)
        }
        var deltas: [UUID: Int] = [:]
        for diff in report.starDiffs { deltas[diff.id] = diff.keepCurrentDelta }
        let phase: TimeTravelActivation.Phase
        switch coordinator.phase {
        case .activated: phase = .activated
        case .failed(let message): phase = .failed(message)
        default: phase = .other("\(coordinator.phase)")
        }
        return TimeTravelActivation(mode: reviewed ? coordinator.mode : nil, phase: phase,
                                    starDiffKeepDelta: deltas, offeredKeep: offered,
                                    diagnostic: coordinator.diagnostic)
    }

    // MARK: 刪除卡片（`PendingChildDeletionDecision`）

    static func keepRemotelyDeletedChild(_ child: UserProfile, family: Family, context: ModelContext,
                                         deviceDirectory: URL) throws {
        try PendingChildDeletionDecision.keep(child, family: family, context: context, defaults: .standard,
                                              deletionStore: CreatorDeletionStore(directory: deviceDirectory))
    }

    /// 設定頁刪小孩（`SettingsView.deleteChild`）：和卡片［刪除］同一支，deletions.json／vault 在這台的目錄。
    static func deleteChildFromSettings(_ child: UserProfile, family: Family, context: ModelContext,
                                        deviceDirectory: URL) throws {
        try PendingChildDeletionDecision.confirmDelete(child, family: family, context: context, defaults: .standard,
                                                       deletionStore: CreatorDeletionStore(directory: deviceDirectory))
    }

    static func pendingRemoteChildDeletions() -> Set<UUID> { PendingChildDeletions.ids() }

    // MARK: §4.8 旗標（`UnexplainedStarStore`）

    static func unexplainedChildIds(code: String) -> Set<UUID> {
        Set(UnexplainedStarStore.load(code: code).keys)
    }

    // MARK: §4.8 出處（`SelfWrittenStars`）

    /// 出處裡這個小孩的時鐘若正是 `from`（同一個時鐘寫的），一起往前／後推 `seconds`。
    static func shiftSelfWrittenClock(code: String, kid: UUID, from clock: Date?, by seconds: TimeInterval) {
        guard let clock, var anchor = SelfWrittenStars.load(code: code)[kid], anchor.starsUpdatedAt == clock else { return }
        anchor.starsUpdatedAt = clock.addingTimeInterval(seconds)
        SelfWrittenStars.record([kid: anchor], code: code)
    }

    // MARK: 成員狀態卡的「沒能傳回」（outbox 的 expired 桶）

    static func expiredOutboxEventIds(_ outbox: StarEventOutbox, code: String) -> Set<UUID> {
        Set(outbox.expiredEvents(code: code).map(\.id))
    }

    // MARK: 事件分類（src 格式）

    static func isDailyBonus(_ event: StarEvent) -> Bool { event.kind == .bonusSet }
    static func isAdjustment(_ event: StarEvent) -> Bool { event.src.hasPrefix("adj:") }
    static func isTaskAward(_ event: StarEvent) -> Bool { event.src.hasPrefix("asg:") }

    // MARK: 時間往回推（outbox 檔案格式、成員記錄、全勤 src 日期）

    /// 事件的 `at` 往回推；全勤事件的 src 日期一起推（id 是隨機的，改 src 不影響 id）。
    /// 一般事件的 src（例如 `asg:<指派>:<日期>:award`）不動：id 由它決定，改了就是另一筆事件。
    static func aged(_ event: StarEvent, by seconds: TimeInterval) -> StarEvent {
        var copy = event
        copy.at = event.at.addingTimeInterval(-seconds)
        if event.kind == .bonusSet, let parsed = StarEventSource.parseDailyBonus(event.src),
           let dayStart = dayDate(fromKey: parsed.day) {
            let shifted = dayStart.addingTimeInterval(12 * 3600 - seconds)
            copy.src = StarEventSource.dailyBonusSet(childId: parsed.child, day: StarEventLedger.dayKey(shifted))
        }
        return copy
    }

    /// 1.17.2 G2：H4-2 之後 outbox 是兩個檔（熱檔＋封存檔），**各自**原樣推（不能讀合併的那一份寫回熱檔，
    /// 那會把封存檔的事件複製一份進熱檔）。
    static func ageOutbox(_ outbox: StarEventOutbox, code: String, by seconds: TimeInterval) throws {
        for (url, loaded) in [(outbox.fileURL(code: code), outbox.loadHot(code: code)),
                              (outbox.archiveURL(code: code), outbox.loadArchive(code: code))] {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            var file = loaded.file
            // 1.17.2 G2：第一次上傳的時間（`upAt`，X1 C2）一起推，不然永遠到不了 90 天。
            file.events = file.events.map {
                StoredStarEvent(event: aged($0.event, by: seconds), st: $0.st,
                                upAt: $0.upAt?.addingTimeInterval(-seconds))
            }
            file.expired = file.expired.map { aged($0, by: seconds) }
            let data = try StarEventOutbox.encoder.encode(file)
            try StarEventOutbox.writeAtomicallyWithFsync(data, to: url)
        }
    }

    /// 伺服器上每一筆記錄的伺服器時間、成員記錄的 updatedAt／baseCanonicalAt 與記錄上事件的 `at`。
    /// 1.17.2 G1：family-<code> ext 欄位裡以「天」存的兩種時間（A 的 firstSeenDay、已決定集合的決定日）一起推——
    /// 不推的話 A 永遠是「今天才看到」，120 天修剪永遠不會發生，X1 的情境會假綠。
    /// 其餘 ext 時間（刪除紀錄、延遲清單、名單、全勤暫存器、extSyncState）刻意不推：既有劇本的延遲刪除與名單時效
    /// 都靠它們「停在當下」，推了會改變那些劇本的行為；X1／H4 也用不到。
    static func ageServer(_ gateway: FakeFamilyCloudGateway, by seconds: TimeInterval,
                          elapsed: TimeInterval = 0) async {
        let days = extDayShift(by: seconds, elapsed: elapsed)
        for (name, var record) in await gateway.records {
            record.modificationDate = record.modificationDate.addingTimeInterval(-seconds)
            agedExtDays(&record.fields, byDays: days)
            await gateway.setRecord(name, record)
        }
        for (_, var dto) in await gateway.memberRecords {
            dto.modificationDate = dto.modificationDate?.addingTimeInterval(-seconds)
            dto.updatedAt = dto.updatedAt?.addingTimeInterval(-seconds)
            dto.baseCanonicalAt = dto.baseCanonicalAt?.addingTimeInterval(-seconds)
            if dto.starEventsJSON != nil {
                let events = StarEvent.decodeList(dto.starEventsJSON).events.map { aged($0, by: seconds) }
                dto.starEventsJSON = StarEvent.encodeList(events, encoder: MemberRecordCoder.encoder)
            }
            await gateway.setMemberRecord(dto)
        }
    }

    /// G1：走了 `elapsed` 之後再走 `seconds`，ExtDay 跨過幾個整天（＝以天存的時間要往回推幾天）。
    /// 以「真實的現在」為錨：整天的 advance 剛好推那麼多天；分次走的小數天累計之後也對得上。
    static func extDayShift(by seconds: TimeInterval, elapsed: TimeInterval = 0, now: Date = Date()) -> UInt32 {
        guard seconds > 0 else { return 0 }
        let before = ExtDay.day(for: now.addingTimeInterval(-max(0, elapsed)))
        let after = ExtDay.day(for: now.addingTimeInterval(-max(0, elapsed) - seconds))
        return before > after ? before - after : 0
    }

    /// A／已決定集合裡每一筆的天數往回推 `days` 天（夾到 0）。
    static func agedApplied(_ set: AppliedStarEventSet, byDays days: UInt32) -> AppliedStarEventSet {
        AppliedStarEventSet(entries: set.entries.mapValues { $0 > days ? $0 - days : 0 })
    }

    static func agedDecided(_ set: DecidedStarEventSet, byDays days: UInt32) -> DecidedStarEventSet {
        DecidedStarEventSet(entries: set.entries.mapValues {
            DecidedStarEventSet.Entry(decision: $0.decision, day: $0.day > days ? $0.day - days : 0)
        })
    }

    /// family-<code> 的 `extAppliedStarEvents`／`extDecidedStarEvents`（二進位打包）原地往回推。
    static func agedExtDays(_ fields: inout [String: FamilyFieldValue], byDays days: UInt32) {
        guard days > 0 else { return }
        if let data = fields[FamilyRecordExtras.Key.appliedStarEvents]?.dataValue {
            fields[FamilyRecordExtras.Key.appliedStarEvents] =
                .data(agedApplied(AppliedStarEventSet.unpack(data), byDays: days).packed())
        }
        if let data = fields[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue {
            fields[FamilyRecordExtras.Key.decidedStarEvents] =
                .data(agedDecided(DecidedStarEventSet.unpack(data), byDays: days).packed())
        }
    }

    /// G2：建立者本機的 `AppliedMirror`（A／已決定的天數與 savedAt）。C3 用鏡像補回 id 時沿用鏡像裡的天數，
    /// 不推的話補回來的會是「今天」，等於把保留期往後延。
    /// 1.17.3 G16：同一個檔的 `PinState`（輪流讀的上次嘗試時間、記憶的讀取時間、從沒讀到的起算時間）一起推——
    /// 不推的話 `firstMissedAt` 永遠是「剛剛」，30 天的 lapsed 永遠到不了；三種時間一起推，輪流的先後關係不變。
    static func ageMirror(_ store: CreatorSyncStore, code: String, by seconds: TimeInterval,
                          elapsed: TimeInterval = 0) {
        guard seconds > 0 else { return }
        if var mirror = store.loadMirror(code: code) {
            let days = extDayShift(by: seconds, elapsed: elapsed)
            mirror.applied = agedApplied(mirror.applied, byDays: days)
            mirror.decided = agedDecided(mirror.decided, byDays: days)
            mirror.savedAt = mirror.savedAt.addingTimeInterval(-seconds)
            store.saveMirror(mirror, code: code)
        }
        var pins = store.loadPins(code: code)
        guard !pins.isEmpty else { return }
        pins.lastAttemptedAt = pins.lastAttemptedAt.mapValues { $0.addingTimeInterval(-seconds) }
        pins.memory = pins.memory.mapValues { PinState.Memory(ids: $0.ids, readAt: $0.readAt.addingTimeInterval(-seconds)) }
        pins.firstMissedAt = pins.firstMissedAt.mapValues { $0.addingTimeInterval(-seconds) }
        store.savePins(pins, code: code)
    }

    /// 只推伺服器時間（F4 的伺服器時鐘偏差）：`writtenSince` 之後寫的記錄往回推 `seconds`。
    static func shiftServerModificationDates(_ gateway: FakeFamilyCloudGateway, writtenSince: Date,
                                             by seconds: TimeInterval) async {
        for (name, var record) in await gateway.records where record.modificationDate >= writtenSince {
            record.modificationDate = record.modificationDate.addingTimeInterval(-seconds)
            await gateway.setRecord(name, record)
        }
        for (_, var dto) in await gateway.memberRecords {
            guard let modified = dto.modificationDate, modified >= writtenSince else { continue }
            dto.modificationDate = modified.addingTimeInterval(-seconds)
            await gateway.setMemberRecord(dto)
        }
    }

    private static func dayDate(fromKey key: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd"
        return formatter.date(from: key)
    }
}
