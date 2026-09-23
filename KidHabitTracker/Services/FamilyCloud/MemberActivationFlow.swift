import Foundation
import SwiftData

// MARK: - §6 啟用雙向同步：備份、捨棄、對齊、寫記錄
//
// 規格 SYNC_1.17_SPEC.md §6.2／§6.3／§6.4／§6.5，設計 SYNC_PR5_DESIGN.md §4.2。
//
// 四件事的順序是**刻意**的，而且每一段失敗都要安全：
//
//   ①【備份】完整本機快照寫檔（同步寫入＋fsync）。**寫不成功就整個中止，本機一個位元都不動。**
//   ②【建清單】DiscardList ← 只收 localOnly ＋ localOnlyChildren（§6.2 第 2 步）。
//   ③【對齊】SnapshotMergeService.applyCanonicalWins → 本機退回 canonical。
//   ④【寫記錄】discardedJSON（與記錄上既有的聯集）、activation、epoch。
//              成功之後才：StarEventRecorder.activate（清空 outbox、標記 MemberSyncState）。
//
// 中途失敗的兩個方向都安全：
//   * ③ 失敗 → ② 的清單還在記憶體裡沒寫出去，本機還是舊的，下一輪重跑 `scan` 會算出
//     同樣的差異，不會半套；
//   * ④ 失敗 → 本機已對齊 canonical，但記錄上沒有 activation。下一輪 `scan` 會算出
//     空報告，畫面不打擾家長，直接重寫一次記錄就補上。
//
// 安全網（規格明寫）：就算 ③ 沒有完全對齊，捨棄清單也保證被捨棄的那一版不會出現在
// 成員記錄裡（`MemberSnapshotCodec.filtered` 在匯出時過濾）。

// MARK: - 備份檔（§2.6 的 `PreActivationBackup/`）

enum PreActivationBackup {

    /// `Application Support/PreActivationBackup/`。
    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PreActivationBackup", isDirectory: true)
    }

    /// `<code>-<yyyyMMdd-HHmmss>.json`。
    static func fileName(code: String, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(code)-\(formatter.string(from: now)).json"
    }

    /// **同步寫入＋fsync**，沿用 `StarEventOutbox` 已經驗過的三段落地
    /// （內容 fsync → rename → 目錄 fsync）。`Data.write(options: .atomic)` 只保證
    /// 「不會讀到半個檔」，不呼叫 fsync——備份是 §6 唯一的還原手段，不能靠運氣。
    @discardableResult
    static func write(_ data: Data, code: String, now: Date = .now,
                      in directory: URL? = nil) throws -> URL {
        let directory = directory ?? defaultDirectory()
        try ensureDirectory(directory)
        let url = directory.appendingPathComponent(fileName(code: code, now: now))
        try StarEventOutbox.writeAtomicallyWithFsync(data, to: url)
        return url
    }

    /// 設定頁「資料管理 → 雙向同步前的備份」（`PreActivationBackupsView`）列出並分享這些檔案
    /// （PR7 驗收必修 4）。新的排前面。
    static func files(in directory: URL? = nil) -> [URL] {
        let directory = directory ?? defaultDirectory()
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.filter { $0.pathExtension == "json" }.sorted {
            modified($0) > modified($1)
        }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private static func ensureDirectory(_ directory: URL) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw MemberActivationError.backupFailed("directory-unavailable")
            }
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // 和 outbox 同一個保護等級：`.complete` 會讓鎖定狀態下的寫入失敗。
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: directory.path)
    }
}

// MARK: - 錯誤

enum MemberActivationError: Error, Sendable, Equatable, LocalizedError {
    /// ① 備份寫檔失敗——**本機完全沒有被動過**。
    case backupFailed(String)
    /// ③ canonicalWins 套用失敗。
    case alignFailed(String)
    /// ④ 成員記錄寫入失敗（本機已對齊，下一輪會補寫）。
    case recordWriteFailed(String)
    /// 還不能啟用：建立者不是 1.17、讀不到 canonical、拿不到身分…
    case notReady(String)

    var errorDescription: String? {
        switch self {
        case .backupFailed:
            return String(localized: "備份沒有存成功，這台的資料一個位元都沒有變動。請確認儲存空間後再試一次。")
        case .alignFailed:
            return String(localized: "對齊家庭資料時失敗了，請再試一次。備份檔已經存好。")
        case .recordWriteFailed:
            return String(localized: "這台已經和家庭資料一致了，但還沒把狀態傳回雲端。下次開啟 App 會自動補上。")
        case .notReady:
            return String(localized: "現在還不能開始雙向同步，請稍後再試。")
        }
    }

    /// 診斷代號：**不含家庭代碼、不含 Apple ID**（PR3 的 log 規則）。
    var diagnostic: String {
        switch self {
        case .backupFailed(let reason): return "backup-\(reason)"
        case .alignFailed(let reason): return "align-\(reason)"
        case .recordWriteFailed(let reason): return "record-\(reason)"
        case .notReady(let reason): return "not-ready-\(reason)"
        }
    }
}

// MARK: - 三種入口（§6.2／§6.4／§6.5）

enum MemberActivationMode: Sendable, Equatable {
    /// 第一次啟用（記錄上沒有 activation）。
    case firstTime
    /// 同一個 Apple ID 的第二台：記錄上有 activation、generation 相符，但
    /// `reviewedByDevice` 不含這台（§6.4）。只列「記錄上的捨棄清單沒涵蓋的新差異」。
    case secondDevice
    /// 換世代：記錄上的 `activation.generation` 比目前舊（§6.5）。
    case generationChanged
}

// MARK: - 純函式決策

enum MemberActivationPlanner {

    /// 這台現在要不要做 §6 檢視。nil ＝ 已經啟用過、這台也檢視過，直接走 §3.1 步驟 6。
    ///
    /// 判定和 `CloudKitSyncService.performMemberSync` 的那一段**必須完全一致**，
    /// 否則會出現「同步說要檢視、畫面說不用」的死結，所以兩邊都走這一個函式。
    static func mode(activation: MemberActivation?,
                     generation: Int64,
                     deviceTag: String) -> MemberActivationMode? {
        guard let activation else { return .firstTime }
        if activation.generation != generation { return .generationChanged }
        return activation.hasReviewed(deviceTag: deviceTag) ? nil : .secondDevice
    }

    /// 這一次檢視完成之後要寫進記錄的 activation。
    ///
    /// * `.firstTime`：新的一筆，只有這台檢視過。
    /// * `.secondDevice`：沿用原本的 `activatedAt`，把這台的代號**聯集**進去。
    /// * `.generationChanged`：換世代＝所有裝置都要重跑，`reviewedByDevice` **只留自己**
    ///   （§2.8：generation 變大時清空）。
    static func activation(existing: MemberActivation?,
                           mode: MemberActivationMode,
                           deviceTag: String,
                           generation: Int64,
                           now: Date) -> MemberActivation {
        switch mode {
        case .firstTime:
            return MemberActivation(activatedAt: now, generation: generation,
                                    reviewedByDevice: [deviceTag])
        case .secondDevice:
            guard let existing else {
                return MemberActivation(activatedAt: now, generation: generation,
                                        reviewedByDevice: [deviceTag])
            }
            return existing.reviewed(adding: deviceTag)
        case .generationChanged:
            return MemberActivation(activatedAt: now, generation: generation,
                                    reviewedByDevice: [deviceTag])
        }
    }

    /// 記錄上既有的清單 ∪ 這一次新捨棄的（§6.2 第 4 步、§6.4）。
    static func discardList(existing: DiscardList, report: LegacyChangeReport) -> DiscardList {
        existing.merged(with: LegacyChangeScanner.discardList(from: report))
    }

    /// ④ 的寫入內容。內容欄位一律**不帶**（`snapshot: nil`）：
    /// 第 3 步之後本機已經等於 canonical，這一次寫入只是把 activation／捨棄清單／epoch
    /// 放上去；下一輪 `performSync` 才決定要不要帶內容。`snapshot == nil` 時
    /// `MemberRecordPlanner` 會把伺服器上的 `dataJSON`／`contentHash` 真的清掉（F14）。
    static func writeInputs(recordName: String,
                            code: String,
                            me: String,
                            existing: MemberRecordDTO?,
                            rosterStatus: String?,
                            discarded: DiscardList,
                            activation: MemberActivation,
                            epoch: String,
                            baseCanonicalAt: Date?,
                            label: String?,
                            appVersion: String?,
                            now: Date) -> MemberWriteInputs {
        MemberWriteInputs(
            recordName: recordName, code: code, me: me, existing: existing,
            rosterStatus: rosterStatus, snapshot: nil,
            // 星星事件：第 3 步已經把本機星星退回 canonical，舊事件一律不送（§6.2 第 3 步、F17）。
            events: [],
            discarded: discarded, activation: activation, epoch: epoch,
            baseCanonicalAt: baseCanonicalAt, label: label, appVersion: appVersion,
            hasLocalOnlyContent: false, differsFromCanonical: false,
            absorbedTagMatches: false, now: now
        )
    }
}

// MARK: - 流程本體

/// §6 的畫面背後那一支。`@Observable` 讓 `MemberActivationView` 直接綁 `phase`。
///
/// **這個型別不碰 `family-<code>` 的寫入**（F12）：它只讀 canonical、讀寫自己的成員記錄。
@MainActor
@Observable
final class MemberActivationCoordinator {

    enum Phase: Equatable {
        /// 還沒開始。
        case idle
        /// 正在比對這台和家庭的資料（通常 < 1 秒）。
        case scanning
        /// 有東西要捨棄：全螢幕，先輸入家長 PIN（§6.2、F16）。
        case locked
        /// PIN 過了，列出四區 ＋ 小孩區。
        case review
        /// 「暫時不要，維持單向」——這台不寫記錄、不記事件，行為＝1.16。
        case declined
        /// 備份 → 建清單 → canonicalWins → 寫記錄。
        case activating
        case activated
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var report = LegacyChangeReport()
    private(set) var mode: MemberActivationMode = .firstTime
    /// §6.5：舊世代 outbox 裡還沒套用的事件筆數（「這台有 N 筆星星變動還沒傳回去」）。
    /// 實測前必修 D：只算**真的還沒有結局**的——已經在 A（建立者套用了）或已決定清單裡的不算
    /// （`MemberOutboxResolution.unresolved`，和離開前盤點、開關關閉時的「暫停傳回」同一個判定）。
    private(set) var pendingStarEventCount = 0
    /// ① 寫出去的備份檔（畫面上要能分享）。
    private(set) var backupURL: URL?
    /// 診斷代號，**不含家庭代碼與 Apple ID**。
    private(set) var diagnostic: String?

    let code: String
    private let gateway: FamilyCloudGateway
    private let outbox: StarEventOutbox
    private let defaults: UserDefaults
    private let backupDirectory: URL?
    private let deviceTag: String
    private let appVersion: String?
    private let nowProvider: @MainActor () -> Date

    // 掃描階段拿到、啟用階段要用的東西。
    private var me: String?
    private var epoch: String?
    private var generation: Int64 = 0
    private var canonical: FamilySnapshotData?
    private var existingRecord: MemberRecordDTO?
    private var existingDiscarded = DiscardList()
    private var recordName: String?
    private var rosterStatus: String?
    private var baseCanonicalAt: Date?
    /// 掃描時讀到的 A 與已決定清單（實測前必修 D：「還沒傳回」的筆數扣掉已經有結局的）。
    private var resolvedApplied = AppliedStarEventSet()
    private var resolvedDecided = DecidedStarEventSet()

    init(code: String,
         gateway: FamilyCloudGateway,
         deviceTag: String,
         outbox: StarEventOutbox = .default(),
         defaults: UserDefaults = .standard,
         backupDirectory: URL? = nil,
         appVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.code = code
        self.gateway = gateway
        self.deviceTag = deviceTag
        self.outbox = outbox
        self.defaults = defaults
        self.backupDirectory = backupDirectory
        self.appVersion = appVersion
        self.nowProvider = now
    }

    // MARK: 掃描

    /// 讀 canonical ＋ 自己的成員記錄，算出這台要不要檢視、要列出哪些東西。
    ///
    /// 報告是空的時候**不顯示畫面、不要 PIN**（沒有東西要捨棄），直接啟用；
    /// 非空才停在 `.locked` 等家長 PIN。
    func prepare(family: Family, profiles: [UserProfile], context: ModelContext) async {
        phase = .scanning
        diagnostic = nil
        do {
            guard let mode = try await loadContext() else {
                // 記錄上已經有 activation、這台也檢視過了：沒有畫面要顯示。
                phase = .activated
                return
            }
            self.mode = mode
            guard let canonical else { throw MemberActivationError.notReady("no-canonical") }
            let hidden = PendingChildDeletions.ids(in: defaults)
            let local = FamilySnapshotData(from: family, profiles: family.profiles ?? profiles,
                                           hiddenChildIds: hidden)
            let scanned = LegacyChangeScanner.scan(
                local: local, canonical: canonical,
                pendingSchedulerInstanceIds: LegacyChangeScanner.schedulerGeneratedInstanceIds(in: local),
                now: nowProvider()
            )
            // §6.4：第二台先用記錄上的捨棄清單過濾，第一台已經捨棄過的不再問一次。
            report = LegacyChangeScanner.filtered(scanned, with: existingDiscarded)
            pendingStarEventCount = MemberOutboxResolution.unresolved(outbox.committedEvents(code: code),
                                                                      applied: resolvedApplied,
                                                                      decided: resolvedDecided).count
            if report.isEmpty && !(mode == .generationChanged && pendingStarEventCount > 0) {
                await activate(family: family, profiles: profiles, context: context)
            } else {
                phase = .locked
            }
        } catch let error as MemberActivationError {
            diagnostic = error.diagnostic
            phase = .failed(error.localizedDescription)
        } catch {
            diagnostic = "prepare-failed"
            phase = .failed(MemberActivationError.notReady("unknown").localizedDescription)
        }
    }

    /// 家長 PIN 通過。
    func unlock() {
        guard phase == .locked else { return }
        phase = .review
    }

    /// 「暫時不要，維持單向」：這台不寫記錄、不記事件，行為和 1.16 完全相同。
    /// 設定頁之後可以再進來一次（F20：捨棄清單不是永久黑名單，這個決定也不是）。
    func decline() {
        StarEventRecorder.shared.deactivate(code: code)
        phase = .declined
    }

    // MARK: 啟用（§6.2 的四件事）

    func activate(family: Family, profiles: [UserProfile], context: ModelContext) async {
        phase = .activating
        diagnostic = nil
        let now = nowProvider()
        do {
            guard let me, let epoch, let canonical, let recordName else {
                throw MemberActivationError.notReady("context-missing")
            }

            // ① 備份——**沒寫成功就整個中止**，本機一個位元都不動。
            backupURL = try writeBackup(family: family, profiles: profiles, now: now)

            // ② 捨棄清單（只收 localOnly ＋ localOnlyChildren）。
            let discarded = MemberActivationPlanner.discardList(existing: existingDiscarded, report: report)

            // ③ 對齊：canonical 全勝。
            do {
                try SnapshotMergeService.applyCanonicalWins(canonical, to: family, context: context,
                                                            pendingDefaults: defaults)
            } catch {
                throw MemberActivationError.alignFailed("apply")
            }

            // ④ 寫記錄。
            let activation = MemberActivationPlanner.activation(
                existing: MemberActivation.decode(existingRecord?.activation),
                mode: mode, deviceTag: deviceTag, generation: generation, now: now
            )
            let inputs = MemberActivationPlanner.writeInputs(
                recordName: recordName, code: code, me: me, existing: existingRecord,
                rosterStatus: rosterStatus, discarded: discarded, activation: activation,
                epoch: epoch, baseCanonicalAt: baseCanonicalAt,
                label: MemberRecordLabel.stored(code: code, in: defaults),
                appVersion: appVersion, now: now
            )
            let store = MemberRecordStore(gateway: gateway)
            let plan = MemberRecordPlanner.plan(inputs)
            do {
                let saved = try await store.save(plan: plan, code: code, me: me) { fresher in
                    var next = inputs
                    next.existing = fresher
                    next.recordName = fresher?.recordName ?? recordName
                    next.discarded = DiscardList.decode(fresher?.discardedJSON).merged(with: discarded)
                    return MemberRecordPlanner.plan(next)
                }
                if let saved { existingRecord = saved }
            } catch let error as FamilyCloudError {
                throw MemberActivationError.recordWriteFailed(MemberRecordStore.diagnostic(error))
            }

            // ⑤ 成功之後才動記錄器：清空 outbox（舊世代／被捨棄的事件一律不送，F17），
            //    並把 §6.3 只在這台的小孩排除在事件之外（他不同步，事件送出去沒有意義）。
            //
            //    outbox 清兩次是刻意的：正式路徑上這兩個 `StarEventOutbox` 指向同一個檔案
            //    （都是 `.default()`），清第二次是 no-op；測試可以各自注入，清自己那一份
            //    才不會有「協調器說清空了、記錄器其實沒清」的空隙。
            try? outbox.clear(code: code)
            StarEventRecorder.shared.activate(
                StarEventRecorder.Session(code: code, epoch: epoch, by: me,
                                          excludedChildIds: discarded.profileIds),
                generation: Int(generation),
                role: FamilySyncRoute.member.diagnosticName,
                clearingOutbox: true
            )
            existingDiscarded = discarded
            phase = .activated
        } catch let error as MemberActivationError {
            diagnostic = error.diagnostic
            phase = .failed(error.localizedDescription)
        } catch {
            diagnostic = "activate-failed"
            phase = .failed(MemberActivationError.notReady("unknown").localizedDescription)
        }
    }

    /// 「先匯出備份」按鈕：和 ① 同一份資料，讓家長自己收一份。
    func exportableBackupData(family: Family, profiles: [UserProfile]) -> Data? {
        SettingsView.familyExportData(family: family, profiles: profiles)
    }

    // MARK: 內部

    private func writeBackup(family: Family, profiles: [UserProfile], now: Date) throws -> URL {
        // 備份是「本機完整快照」：**不剝任何東西、不濾捨棄清單**，連等家長決定刪除的
        // 小孩也要帶走（`familyExportData` 的 `hiddenChildIds: []`）。
        guard let data = SettingsView.familyExportData(family: family, profiles: profiles) else {
            throw MemberActivationError.backupFailed("encode")
        }
        do {
            return try PreActivationBackup.write(data, code: code, now: now, in: backupDirectory)
        } catch let error as MemberActivationError {
            throw error
        } catch {
            throw MemberActivationError.backupFailed("write")
        }
    }

    /// 讀 canonical、extras 與自己的成員記錄，把 `mode` 決定出來。
    /// 回 nil ＝ 這台已經檢視過了，沒有畫面要顯示。
    private func loadContext() async throws -> MemberActivationMode? {
        guard let me = await gateway.currentUserRecordName(), !me.isEmpty else {
            throw MemberActivationError.notReady("identity")
        }
        self.me = me

        let record: FamilyRecordDTO
        do {
            record = try await gateway.fetchFamilyRecord(name: "family-\(code)")
        } catch let error as FamilyCloudError {
            throw MemberActivationError.notReady(MemberRecordStore.diagnostic(error))
        }
        let (extras, _) = FamilyRecordExtras.decode(from: record)
        resolvedApplied = extras.applied
        resolvedDecided = extras.decided
        guard let epoch = extras.epoch, !epoch.isEmpty, let roster = extras.roster else {
            // 建立者還不是 1.17：不寫記錄、不記事件（§3.1 步驟 2）。
            throw MemberActivationError.notReady("creator-not-117")
        }
        self.epoch = epoch
        generation = extras.syncState?.generation ?? 0
        baseCanonicalAt = record.modificationDate
        rosterStatus = roster.members.first { $0.memberId == me }?.status ?? MemberRosterStatus.pending
        guard rosterStatus != MemberRosterStatus.removed else {
            throw MemberActivationError.notReady("removed")
        }
        guard let data = record.dataJSON,
              !SnapshotVersionProbe.isFromNewerApp(data),
              let decoded = try? JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data) else {
            throw MemberActivationError.notReady("canonical-unreadable")
        }
        canonical = decoded

        switch await MemberRecordStore(gateway: gateway).locateMine(code: code, me: me) {
        case .mine(let dto):
            existingRecord = dto
            recordName = dto.recordName
            existingDiscarded = DiscardList.decode(dto.discardedJSON)
        case .absent(let preferred):
            existingRecord = nil
            recordName = preferred
            existingDiscarded = DiscardList()
        case .undecided(let reason):
            // 離線或查詢失敗：**絕不**用亂數後綴建新記錄，也不要在不知道記錄上有沒有
            // 捨棄清單的情況下重問一次（會重複捨棄）。
            throw MemberActivationError.notReady(reason)
        }

        return MemberActivationPlanner.mode(
            activation: MemberActivation.decode(existingRecord?.activation),
            generation: generation, deviceTag: deviceTag
        )
    }

    #if DEBUG
    /// 截圖驗證用（`-screenshotMemberActivation`）：直接把一份報告放進 `.review`，
    /// 不碰 CloudKit。正式流程永遠不呼叫。
    func previewReview(_ report: LegacyChangeReport,
                       mode: MemberActivationMode = .firstTime,
                       pendingStarEventCount: Int = 0) {
        self.report = report
        self.mode = mode
        self.pendingStarEventCount = pendingStarEventCount
        phase = .review
    }

    /// 截圖用的假資料（規格 §6.2 畫面草圖上的那幾筆）。
    static var sampleReport: LegacyChangeReport {
        LegacyChangeReport(
            localOnly: [
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.template, title: "收玩具"),
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.reward, title: "公園"),
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.reward, title: "貼紙一張"),
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.growth, title: "成長紀錄 20260915"),
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.penalty, title: "睡前不收玩具"),
            ],
            locallyEdited: [
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.template, title: "刷牙",
                                 detail: "點數 2 → 3"),
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.reward, title: "看卡通 30 分鐘",
                                 detail: "點數 20 → 15"),
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.instance, title: "任務 20260920",
                                 detail: "待完成 → 已通過"),
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.profile, title: "小倢",
                                 detail: "名字 小捷 → 小倢"),
            ],
            locallyDeleted: [
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.reward, title: "冰淇淋"),
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.template, title: "餵魚"),
            ],
            starDiffs: [
                StarDiffItem(id: UUID(), childName: "小倢", localStars: 42, canonicalStars: 37,
                             localTotal: 210, canonicalTotal: 205),
            ],
            localOnlyChildren: [
                LegacyChangeItem(id: UUID(), kind: DiscardedEntry.Kind.profile, title: "小寶"),
            ]
        )
    }
    #endif
}
