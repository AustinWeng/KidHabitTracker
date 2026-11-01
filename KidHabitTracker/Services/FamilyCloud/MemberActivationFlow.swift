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
//      1.17.1：家長選「保留這台多出的星星」時，把每個小孩多出的淨差額記成一筆 `adj:` 事件（id 可重現），
//      和其他啟用事件一起在 ④ 寫進成員記錄，建立者照一般事件套用。
//      1.17.1 第二輪（C）：保留事件在 ③ **之前**寫進 outbox（寫不進去＝中止，本機沒動）；③ 成功後、④ 之前
//      立刻啟用記錄器並把本機重算成 canonical ＋ 留著的事件——④ 失敗到重試之間新賺的星星都是事件。
//   ④【寫記錄】discardedJSON（與記錄上既有的聯集）、activation、epoch。
//   ⑤ 成功之後：outbox 只移除這一次沒有帶上記錄的事件（第二輪 C 起不再整檔清空）。
//
// 中途失敗的兩個方向都安全：
//   * ③ 失敗 → ② 的清單還在記憶體裡沒寫出去，本機還是舊的，下一輪重跑 `scan` 會算出
//     同樣的差異，不會半套；
//   * ④ 失敗 → 本機已對齊 canonical（＋ 留著的事件），記錄上沒有 activation。記錄器照樣在記（第二輪 C），
//     下一輪 `scan` 的淨差額是 0（新賺的星星都是事件），畫面不打擾家長，直接重寫一次記錄就補上。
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
        // 1.17.4 審查補修（P3-3）：重複資料合併的備份（`merge-*.json`）放在同一個目錄，但格式不同、不能拿來還原
        // 星星，清單不列它。
        return urls.filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(DuplicateMergeBackup.filePrefix) }
            .sorted {
            modified($0) > modified($1)
        }
    }

    /// 1.17.1 第二輪（M13）：刪掉這個代碼的備份（`<code>-*.json`）。「只清除這台」、離開、刪除整個家庭
    /// 走的 `MemberDeparture.clearLocalSyncState` 呼叫它——備份是明文的完整家庭資料，清除之後不該留著，
    /// 也不該在加入新家庭後的「雙向同步前的備份」裡被列出來。回傳刪掉的檔數。
    @discardableResult
    static func clear(code: String, in directory: URL? = nil) -> Int {
        var removed = 0
        // 1.17.4 審查補修（P3-3）：重複資料合併的備份（含日記全文的明文）不分代碼一律清掉——代碼為空時也一樣。
        let dir = directory ?? defaultDirectory()
        let all = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for url in all where url.lastPathComponent.hasPrefix(DuplicateMergeBackup.filePrefix) {
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        guard !code.isEmpty else { return removed }
        for url in files(in: directory) where url.lastPathComponent.hasPrefix("\(code)-") {
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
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
    /// 1.17.1 第二輪（C）：③ 之前把保留事件寫進 outbox 失敗——**本機完全沒有被動過**，下一次檢視照樣提供保留。
    case keepStarsFailed(String)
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
        case .keepStarsFailed:
            return String(localized: "保留星星的紀錄沒有存成功，這台的資料沒有變動。請確認儲存空間後再試一次。")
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
        case .keepStarsFailed(let reason): return "keep-\(reason)"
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

    /// 1.17.1 第二輪（C）：成員路線判定「還要檢視」時，記錄器要不要繼續記。只有這台已經走過 ③ 對齊、以**目前**世代啟用了
    /// 記錄器（`MemberSyncState`：activated、role＝member、epoch 與 generation 都是現在的），只差 ④ 寫記錄的時候——
    /// 這段期間新賺的星星要是事件，重試時才不會被對齊掉、也不會被淨差額重複算。其他情況（第一次還沒對齊、第二台、
    /// 換世代之前的舊記錄器）照舊停用，維持 1.16 的單向行為。
    static func keepsRecordingWhileAwaitingRecord(_ state: MemberSyncState?, epoch: String, generation: Int64) -> Bool {
        guard let state, state.activated else { return false }
        return state.role == FamilySyncRoute.member.diagnosticName
            && state.epoch == epoch && state.generation == Int(generation)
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

    /// 1.17.3（審查 P2-A）：§6 寫入遇到 `serverRecordChanged`、重讀之後的 activation。以**重讀到的那一版**為底：
    /// 同一代就把這台的代號聯集進去（同一個 Apple ID 的另一台在畫面開著的期間剛加進來或剛離開的代號都照那一版）；
    /// 沒有 activation 或不是這一代，就是這一代只有這台檢視過（同 `.firstTime`／`.generationChanged`）。
    /// 以前沿用掃描時算好的那一份：B2「只清除這台」剛摘掉的代號會被寫回去（之後最後一台離開只摘自己的代號、留下孤兒記錄），
    /// 剛完成 §6.4 的兄弟代號會被拿掉（它下一輪被迫重檢視）。
    static func activationForConflictRetry(fresher: MemberActivation?, deviceTag: String,
                                           generation: Int64, now: Date) -> MemberActivation {
        if let fresher, fresher.generation == generation { return fresher.reviewed(adding: deviceTag) }
        return MemberActivation(activatedAt: now, generation: generation, reviewedByDevice: [deviceTag])
    }

    /// 1.17.3（審查 P2-A）：成員路線 ⑦ 寫入遇到 `serverRecordChanged`、重讀之後的 activation。重讀到的那一版仍是這一代、
    /// 仍有這台的代號（`mode` 判定為 nil，和同步閘門同一個判定）才用它——同一個 Apple ID 其他台剛加進來或剛摘掉的代號照那一版；
    /// 不是的話回 nil：這一輪不寫（`plan` 回 `.notActivated`），下一輪照記錄重判 §6，絕不把讀到之前的舊代號清單寫回去。
    static func memberRouteActivationForConflictRetry(fresher: MemberActivation?, generation: Int64,
                                                      deviceTag: String) -> MemberActivation? {
        guard let fresher, mode(activation: fresher, generation: generation, deviceTag: deviceTag) == nil else { return nil }
        return fresher
    }

    /// 記錄上既有的清單 ∪ 這一次新捨棄的（§6.2 第 4 步、§6.4）。
    static func discardList(existing: DiscardList, report: LegacyChangeReport) -> DiscardList {
        existing.merged(with: LegacyChangeScanner.discardList(from: report))
    }

    /// ④ 要一起寫進成員記錄的星星事件（實測前必修 C 第二輪，殘留二）。
    ///
    /// 以前這一步把舊世代事件**全部丟掉**（`events: []`）。兌換的扣星被丟掉、兌換內容卻已經合併進家庭
    /// 資料時，之後按「拒絕」記的退回在建立者那邊找不到配對扣星，就照「開關關閉時代的舊兌換」照常退——
    /// 淨多星。所以捨棄時把配對資訊留下來：
    ///
    /// | 事件（記錄上的 ∪ 這台 outbox 的，扣掉已在 A／已決定的） | 寫進記錄 |
    /// |---|---|
    /// | `ep` ＝ 目前世代（同一個 Apple ID 另一台已經送出的） | 原樣（不是這一次要捨棄的東西） |
    /// | 舊世代的扣星（`rdm:<id>:spend`、`pen:<id>:apply`） | 加上 `discarded` 標記：建立者以「略過」記進已決定清單，配對退回跟著略過 |
    /// | 舊世代的退回（`rdm:<id>:refund`、`pen:<id>:revoke／makeup`） | 原樣：成員的退回跟著扣星走（扣星扣過或找不到→照常退；扣星被略過→略過） |
    /// | 其他舊世代事件 | 照舊丟掉（§6.5「預設捨棄」；家長在畫面上看得到筆數） |
    ///
    /// 其他舊世代事件不留：任務核准的 id 由（指派, 日期）決定，對齊之後家長可能重新核准同一個實例，
    /// 留下一筆「略過」會把新的那一次也擋掉。扣星的 id 綁著那一筆兌換／約定，不會重做，所以留得住。
    /// 退回留原樣而不是也標記：成員的退回不可能照 1.16 上傳過（成員寫不進 family-<code>），跟著扣星
    /// 走就是淨額 0；標記成略過的話，扣星已經扣過的那一種會變成淨少星。
    ///
    /// - Parameter excludedChildIds: §6.3 只在這台的小孩（捨棄清單裡 `kind = profile` 的）：他不同步，
    ///   指到他的事件一筆都不送（送出去建立者那邊沒有這個小孩，只會一直保留在記錄上）。
    static func activationEvents(recorded: [StarEvent],
                                 outbox: [StarEvent],
                                 applied: AppliedStarEventSet,
                                 decided: DecidedStarEventSet,
                                 epoch: String,
                                 excludedChildIds: Set<UUID> = []) -> [StarEvent] {
        var seen: Set<UUID> = []
        var kept: [StarEvent] = []
        for event in recorded + outbox {
            guard seen.insert(event.id).inserted else { continue }
            guard !applied.contains(event.id), decided.decision(for: event.id) == nil else { continue }
            guard !excludedChildIds.contains(event.child) else { continue }
            if event.ep == epoch || StarEventLedger.pairedDebitId(of: event) != nil {
                kept.append(event)
            } else if !StarEventLedger.pairedCreditIds(of: event).isEmpty {
                kept.append(event.markedDiscarded())
            }
        }
        return kept.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    // MARK: 1.17.1 第二輪（A／B）：啟用後仍會留在記錄上的自己事件

    /// 這台自己（`by == me`）、**啟用之後仍會留在成員記錄上**的事件：成員記錄上的 ∪ outbox 的，扣掉已在 A／已決定的，
    /// 再照 `activationEvents` 的規則過濾（目前世代、配對的扣星／退回留下；其他舊世代事件丟掉）。
    ///
    /// 保留星星的淨差額（`StarDiffItem.keepCurrentDelta`）只扣**這些**事件：§6.4 第二台鏡射來的保留事件、④ 失敗後
    /// 重試時已經在 outbox 的保留事件都在這裡（扣掉＝不重複加星）；§6.5 會被丟掉的舊世代事件（含舊的保留事件、名單
    /// pending 期間累積的一般事件）**不在**這裡，它們的效果仍在本機值裡，會被折進新的那一筆保留事件。
    static func retainedOwnEvents(recorded: [StarEvent],
                                  outbox: [StarEvent],
                                  me: String,
                                  applied: AppliedStarEventSet,
                                  decided: DecidedStarEventSet,
                                  epoch: String,
                                  excludedChildIds: Set<UUID> = []) -> [StarEvent] {
        activationEvents(recorded: recorded.filter { $0.by == me },
                         outbox: outbox.filter { $0.by == me },
                         applied: applied, decided: decided, epoch: epoch,
                         excludedChildIds: excludedChildIds)
    }

    /// 開始雙向同步之後、**不含新的保留事件**時這台會顯示的星星：canonical（伺服器基準）＋ `retained` 的效果。
    /// 和成員同步 ⑥a（`recalculateLocalStars`）同一個純函式（`StarEventLedger.displayValues`），所以全勤暫存器、
    /// 配對扣退、捨棄標記、夾到 0 都和之後每一輪的顯示值一致——只加 dCur 的話，全勤事件（`amount`）與捨棄的扣星會算錯。
    static func valuesAfterActivation(baseline: ServerBaseline,
                                      retained: [StarEvent],
                                      applied: AppliedStarEventSet,
                                      decided: DecidedStarEventSet,
                                      register: DailyBonusRegister,
                                      epoch: String,
                                      now: Date,
                                      knownChildIds: Set<UUID>) -> [UUID: StarsValue] {
        StarEventLedger.displayValues(
            StarApplyInput(base: baseline,
                           candidates: retained.map { DatedStarEvent(event: $0, serverSeenAt: min($0.at, now)) },
                           applied: applied, decided: decided, register: register, epoch: epoch,
                           now: now, knownChildIds: knownChildIds, clockPolicy: .keepCanonical,
                           ignoresAcceptanceWindow: true)
        )
    }

    // MARK: 1.17.1「保留這台多出的星星」

    /// 保留事件的 src：`adj:<UUIDv5>`，token 由（家庭代碼、成員 Apple ID、小孩、世代、序號 n）決定，所以
    /// **同一次啟用重跑**（④ 寫記錄失敗後重試、同一個協調器再按一次開始）一定得到同一個事件 id——
    /// `activationEvents` 依 id 去重、建立者依 A 只套用一次，不會重複加星。
    ///
    /// * 帶成員 Apple ID：兩位不同 Apple ID 的成員各自在單向期間多出來的星星是兩筆不同的事件，
    ///   不能共用 id（共用的話建立者只會套用先到的那一筆）。
    /// * 帶 epoch＋generation：換世代之後是新的一次檢視，舊世代那一筆不在這一輪的記錄上。
    /// * 1.17.1 第二輪（B）帶序號 n（`nextKeepIndex`）：同一個世代裡可以有第二筆（④ 失敗之後、重試之前這台又多出的
    ///   星星，F3）。重跑時淨差額已經扣掉第一筆，算出來是 0，不會多一筆；n＝0 沿用 1.17.1 (12) 的名字
    ///   （不帶 `:0`），已經寫出去的第一筆保留事件 id 不變。
    /// * 雜湊之後才進 src：成員記錄上只看得到 UUID，看不到家庭代碼或 Apple ID。
    static func keepLocalStarsSource(code: String, me: String, childId: UUID,
                                     epoch: String, generation: Int64, index: Int = 0) -> String {
        let suffix = index == 0 ? "" : ":\(index)"
        let token = StarEventLedger.uuidV5(
            namespace: StarEventLedger.namespace,
            name: "keep-local-stars:\(code):\(me):\(childId.uuidString):\(epoch):\(generation)\(suffix)")
        return StarEventSource.adjustment(token)
    }

    static func keepLocalStarsEventId(code: String, me: String, childId: UUID,
                                      epoch: String, generation: Int64, index: Int = 0) -> UUID {
        StarEventLedger.eventId(src: keepLocalStarsSource(code: code, me: me, childId: childId,
                                                          epoch: epoch, generation: generation, index: index))
    }

    /// 這個小孩這一世代下一筆保留事件的序號：第一個**還沒被用過**的 n（＝啟用後仍留著的保留事件數）。
    /// 已經被建立者套用（在 A）或決定過的 id 也算用過——重用它，建立者會當成重放直接略過，星星就不見了。
    static func nextKeepIndex(code: String, me: String, childId: UUID, epoch: String, generation: Int64,
                              isTaken: (UUID) -> Bool) -> Int {
        var index = 0
        while index < 10_000,
              isTaken(keepLocalStarsEventId(code: code, me: me, childId: childId, epoch: epoch,
                                            generation: generation, index: index)) {
            index += 1
        }
        return index
    }

    /// 家長選「保留這台多出的星星」時要補送的事件：畫面上「可以保留」的小孩（`StarDiffItem.canKeepLocalStars`）各一筆，
    /// ep ＝ 目前世代。比開始後的值少或一樣的小孩**沒有事件**（只補、絕不扣）。
    ///
    /// 1.17.1 第二輪（B）：差額是**淨差額**——本機值 − 開始之後（不含這一筆）會顯示的值（canonical ＋ 啟用後仍留在記錄上的
    /// 這台自己的事件，`valuesAfterActivation`）。§6.4 第二台與同一世代的重試，記錄上／outbox 裡已經有的保留事件扣掉、
    /// 不重複加星；§6.5 會被丟掉的舊世代事件不扣，它們的效果折進這一筆。
    ///
    /// - Parameters:
    ///   - currentLocal／afterActivation: 啟用**當下**的本機值與開始後的值（`activate` 在 ③ 對齊之前重算一次）：畫面開著的
    ///     期間小孩又賺了星、或上一次重試已經寫下一筆保留事件，都以這一刻為準。沒給的小孩用報告上的淨差額。
    ///   - alreadyRecorded／applied／decided: 用過的事件 id（outbox、成員記錄、A、已決定清單）。序號 n 取第一個沒用過的
    ///     （`nextKeepIndex`）——Codex 審查修正的「同 id 重寫會蓋掉第一次家長同意的 +5」改由序號避開：既有那一筆原樣留著
    ///     （而且已經從淨差額扣掉），新多出來的另成一筆。
    static func keepLocalStarEvents(report: LegacyChangeReport,
                                    code: String,
                                    me: String,
                                    epoch: String,
                                    generation: Int64,
                                    now: Date,
                                    excludedChildIds: Set<UUID> = [],
                                    alreadyRecorded: Set<UUID> = [],
                                    applied: AppliedStarEventSet = AppliedStarEventSet(),
                                    decided: DecidedStarEventSet = DecidedStarEventSet(),
                                    currentLocal: [UUID: StarsValue] = [:],
                                    afterActivation: [UUID: StarsValue] = [:]) -> [StarEvent] {
        func taken(_ id: UUID) -> Bool {
            alreadyRecorded.contains(id) || applied.contains(id) || decided.decision(for: id) != nil
        }
        return report.starDiffs
            .filter { $0.canKeepLocalStars && !excludedChildIds.contains($0.id) }
            .compactMap { diff -> StarEvent? in
                let dCur: Int
                let dTot: Int
                if let local = currentLocal[diff.id] {
                    let after = afterActivation[diff.id]
                        ?? StarsValue(currentStars: diff.canonicalStars, totalStarsEarned: diff.canonicalTotal)
                    dCur = local.currentStars - after.currentStars
                    dTot = max(0, local.totalStarsEarned - after.totalStarsEarned)
                } else {
                    dCur = diff.keepCurrentDelta
                    dTot = diff.keepTotalDelta
                }
                guard dCur > 0 else { return nil }
                let index = nextKeepIndex(code: code, me: me, childId: diff.id, epoch: epoch,
                                          generation: generation, isTaken: taken)
                return StarEvent.general(src: keepLocalStarsSource(code: code, me: me, childId: diff.id,
                                                                   epoch: epoch, generation: generation,
                                                                   index: index),
                                         child: diff.id, dCur: dCur, dTot: dTot,
                                         ep: epoch, by: me, at: now, now: now)
            }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }

    /// §6.5 畫面上「這台有 N 筆星星變動還沒傳回去，這些也不會補送」的 N：這台 outbox 裡**真的會被捨棄**
    /// 的筆數（實測前必修 D 的「還沒有結局」再扣掉會照常送出的）。
    ///
    /// 會照常送出、不算進 N 的：目前世代的事件；配對扣星已經扣過（在 A 或家長按過［套用］）的退回；
    /// 配對退回已經套用過的扣星（建立者會讓扣星跟著套用，淨額 0）。配對扣星不在這台、也還沒有結局的
    /// 退回同樣會送出（建立者那邊找得到扣星就跟著它、找不到就照常退），不算進 N。
    /// §6.3 只在這台的小孩的事件一筆都不送（`excludedChildIds`），還沒有結局的都算進 N。
    static func discardedEventCount(outbox: [StarEvent],
                                    recorded: [StarEvent],
                                    applied: AppliedStarEventSet,
                                    decided: DecidedStarEventSet,
                                    epoch: String,
                                    excludedChildIds: Set<UUID> = []) -> Int {
        let unresolved = MemberOutboxResolution.unresolved(outbox, applied: applied, decided: decided)
        let kept = activationEvents(recorded: recorded, outbox: outbox, applied: applied,
                                    decided: decided, epoch: epoch, excludedChildIds: excludedChildIds)
        let discardedDebits = Set(kept.filter(\.discarded).map(\.id))
        func creditSettled(_ id: UUID) -> Bool {
            applied.contains(id) || decided.decision(for: id) == .applied
        }
        return unresolved.filter { event in
            if excludedChildIds.contains(event.child) { return true }
            if event.ep == epoch { return false }
            if let debitId = StarEventLedger.pairedDebitId(of: event) {
                // 退回：只有配對扣星也在這一次被捨棄（或早就被略過）時才會跟著被略過。
                return discardedDebits.contains(debitId) || decided.decision(for: debitId) == .skipped
            }
            let creditIds = StarEventLedger.pairedCreditIds(of: event)
            if !creditIds.isEmpty { return !creditIds.contains(where: creditSettled) }
            return true
        }.count
    }

    /// ④ 的寫入內容。內容欄位一律**不帶**（`snapshot: nil`）：
    /// 第 3 步之後本機已經等於 canonical，這一次寫入只是把 activation／捨棄清單／epoch
    /// 放上去；下一輪 `performSync` 才決定要不要帶內容。`snapshot == nil` 時
    /// `MemberRecordPlanner` 會把伺服器上的 `dataJSON`／`contentHash` 真的清掉（F14）。
    ///
    /// - Parameter events: `activationEvents(…)` 的結果（實測前必修 C 第二輪）：舊世代的扣星帶著捨棄標記、
    ///   舊世代的退回與同一個 Apple ID 另一台已送出的目前世代事件原樣留著；其餘舊世代事件照舊不送
    ///   （§6.2 第 3 步、F17）。
    /// - Parameters:
    ///   - appliesUploadWindow: 1.17.3（審查 P3-1）：`performActivation` 傳 true——積壓超過一窗時只寫一窗，其餘留在
    ///     outbox，之後由成員路線分輪送出（以前整批寫，超過 1 MB 就 `record-too-large`、每次重試都一樣）。
    ///   - forcedEventIds: 一律帶上的事件（`performActivation` 傳帶捨棄標記的舊世代扣星，配對退回跟著同進）。
    static func writeInputs(recordName: String,
                            code: String,
                            me: String,
                            existing: MemberRecordDTO?,
                            rosterStatus: String?,
                            discarded: DiscardList,
                            activation: MemberActivation,
                            epoch: String,
                            events: [StarEvent] = [],
                            baseCanonicalAt: Date?,
                            label: String?,
                            appVersion: String?,
                            now: Date,
                            appliesUploadWindow: Bool = false,
                            forcedEventIds: Set<UUID> = []) -> MemberWriteInputs {
        MemberWriteInputs(
            recordName: recordName, code: code, me: me, existing: existing,
            rosterStatus: rosterStatus, snapshot: nil,
            events: events,
            discarded: discarded, activation: activation, epoch: epoch,
            baseCanonicalAt: baseCanonicalAt, label: label, appVersion: appVersion,
            hasLocalOnlyContent: false, differsFromCanonical: false,
            absorbedTagMatches: false, now: now,
            appliesUploadWindow: appliesUploadWindow, forcedEventIds: forcedEventIds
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
    /// §6.5：舊世代 outbox 裡還沒套用的事件筆數（「這台有 N 筆星星變動還沒傳回去，這些也不會補送」）。
    /// 實測前必修 D：只算**真的還沒有結局**的——已經在 A（建立者套用了）或已決定清單裡的不算
    /// （`MemberOutboxResolution.unresolved`，和離開前盤點、開關關閉時的「暫停傳回」同一個判定）。
    /// 實測前必修 C 第二輪：再扣掉會照常送出的配對事件（`MemberActivationPlanner.discardedEventCount`）。
    private(set) var pendingStarEventCount = 0
    /// ① 寫出去的備份檔（畫面上要能分享）。
    private(set) var backupURL: URL?
    /// 診斷代號，**不含家庭代碼與 Apple ID**。
    private(set) var diagnostic: String?
    /// 1.17.1：畫面上的「保留這台多出的星星（建議）」，預設開。只在 `offersKeepLocalStars` 時有作用。
    var keepLocalStars = true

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
    /// 1.17.1：保留星星之後立刻重算顯示值用——基準只能是伺服器記錄（`ServerBaseline`），全勤暫存器同一份記錄。
    private var serverBaseline: ServerBaseline?
    /// 1.17.1 第二輪審查（P2-1）：掃描時讀到的家庭記錄版本；按下開始時和最新的一比，不同就重新掃描。
    private var scannedRecordTag: String?
    private var dailyBonusRegister = DailyBonusRegister()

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

    /// 1.17.1：畫面要不要給「保留這台多出的星星」：至少一個小孩這台的星星比開始之後會顯示的值多。
    ///
    /// 1.17.1 第二輪（B）：三種檢視（第一次、§6.4 第二台、§6.5 換世代）都給。以前只在第一次給，因為「本機 − canonical」
    /// 會把記錄上已經帶著的事件再算一次；現在報告上的差額是淨差額（扣掉啟用後仍留在記錄上的自己事件，A 節），
    /// 第二台鏡射來的保留事件不會再加一次；換世代時會被丟掉的舊世代事件（舊的保留事件、名單 pending 期間累積的事件）
    /// 不扣，效果折進一筆新的保留事件——以前那些星星在 §6.5 就這樣消失了（F1、H1）。
    var offersKeepLocalStars: Bool { report.hasKeepableStars }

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
            try scanReport(family: family, profiles: profiles)
            if report.isEmpty && !(mode == .generationChanged && pendingStarEventCount > 0) {
                // 剛讀過家庭記錄：不必再重讀一次（`activate` 的 P2-1 檢查）。
                await performActivation(family: family, profiles: profiles, context: context)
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

    /// 掃描：本機 vs 剛讀到的 canonical，算出報告與 §6.5「不會補送」的筆數。`prepare` 與 `activate` 的重新掃描共用。
    private func scanReport(family: Family, profiles: [UserProfile]) throws {
        guard let canonical else { throw MemberActivationError.notReady("no-canonical") }
        let hidden = PendingChildDeletions.ids(in: defaults)
        let local = FamilySnapshotData(from: family, profiles: family.profiles ?? profiles,
                                       hiddenChildIds: hidden)
        // 1.17.1 第二輪（A）：星星差異比的是「開始之後會顯示的值」（canonical ＋ 啟用後仍留著的自己事件）。
        let scanned = LegacyChangeScanner.scan(
            local: local, canonical: canonical,
            pendingSchedulerInstanceIds: LegacyChangeScanner.schedulerGeneratedInstanceIds(in: local),
            valuesAfterActivation: valuesAfterActivation(knownChildIds: Set(local.children.compactMap(\.id))),
            now: nowProvider()
        )
        // §6.4：第二台先用記錄上的捨棄清單過濾，第一台已經捨棄過的不再問一次。
        report = LegacyChangeScanner.filtered(scanned, with: existingDiscarded)
        // 實測前必修 D ＋ C 第二輪：只算真的會被捨棄的（還沒有結局、而且不是會照常送出的配對事件）。
        // §6.3 只在這台的小孩（這一次檢視之後的捨棄清單）的事件不送，照樣算進去。
        pendingStarEventCount = MemberActivationPlanner.discardedEventCount(
            outbox: outbox.committedEvents(code: code),
            recorded: StarEvent.decodeList(existingRecord?.starEventsJSON).events,
            applied: resolvedApplied, decided: resolvedDecided, epoch: epoch ?? "",
            excludedChildIds: MemberActivationPlanner.discardList(existing: existingDiscarded,
                                                                  report: report).profileIds)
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

    /// 家長按「開始」。
    ///
    /// 1.17.1 第二輪審查（P2-1）：掃描到按下開始之間可能隔了很久（PIN、看清單），這段期間建立者可能已經發布過——例如在
    /// 舊世代卡上對這台的舊世代保留事件 K 按了［套用］，K 進了 A、canonical 已經含它。沿用掃描時的基準算淨差額，K 的
    /// 效果會被折進新的保留事件 K′ 再加一次。所以開始之前先重讀家庭記錄：版本（recordChangeTag）變了就重新掃描（重算
    /// 淨差額與保留事件）。要捨棄的東西（只有這台有、只在這台的小孩）跟著變了就回到清單讓家長再看一次；只有星星數字變了
    /// 就照新的數字直接開始（家長同意的是「保留這台多出的星星」，不是某個數字）。
    func activate(family: Family, profiles: [UserProfile], context: ModelContext) async {
        phase = .activating
        diagnostic = nil
        do {
            switch try await recheckFamilyRecord(family: family, profiles: profiles) {
            case .unchanged, .rescanned:
                break
            case .discardsChanged:
                phase = .review
                return
            case .alreadyActivated:
                phase = .activated
                return
            }
        } catch let error as MemberActivationError {
            diagnostic = error.diagnostic
            phase = .failed(error.localizedDescription)
            return
        } catch {
            diagnostic = "recheck-failed"
            phase = .failed(MemberActivationError.notReady("unknown").localizedDescription)
            return
        }
        await performActivation(family: family, profiles: profiles, context: context)
    }

    private enum RecheckOutcome { case unchanged, rescanned, discardsChanged, alreadyActivated }

    /// P2-1：重讀家庭記錄；和掃描時同一版就什麼都不做，不同就重新讀一次脈絡、重新掃描。
    private func recheckFamilyRecord(family: Family, profiles: [UserProfile]) async throws -> RecheckOutcome {
        guard let scanned = scannedRecordTag else { return .unchanged }
        let latest: FamilyRecordDTO
        do {
            latest = try await gateway.fetchFamilyRecord(name: "family-\(code)")
        } catch let error as FamilyCloudError {
            throw MemberActivationError.notReady(MemberRecordStore.diagnostic(error))
        }
        guard latest.recordChangeTag != scanned else { return .unchanged }
        let before = report
        guard let mode = try await loadContext() else { return .alreadyActivated }
        self.mode = mode
        try scanReport(family: family, profiles: profiles)
        let discardsBefore = Set((before.localOnly + before.localOnlyChildren).map(\.id))
        let discardsAfter = Set((report.localOnly + report.localOnlyChildren).map(\.id))
        return discardsBefore == discardsAfter ? .rescanned : .discardsChanged
    }

    private func performActivation(family: Family, profiles: [UserProfile], context: ModelContext) async {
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

            // 1.17.1 第二輪（B）：③ 對齊之前的本機星星——保留的淨差額在啟用這一刻重算（畫面開著的期間又賺的星、
            // 上一次重試已經寫下的保留事件都算進去）。
            let localBefore = starValues(family: family, profiles: profiles)

            // ③a 1.17.1：保留這台多出的星星——差額記成 `adj:` 事件（canonicalWins 本身不改），寫進 outbox（committed）。
            //     第二輪（B）：差額是淨差額（本機 − canonical − 啟用後仍留在記錄上的自己事件）；outbox 或記錄上已經有的
            //     保留事件原樣留著（第一次家長同意的數字不覆寫），新多出來的另成一筆（序號 n，`nextKeepIndex`）。
            //     第二輪（C）：**在 ③ 對齊之前**寫，寫不進去就中止、回報錯誤（F11）——本機一個位元都沒動，下一次檢視
            //     重新掃描，差額還在、照樣提供保留。以前在 ③ 之後寫、失敗只記 log：④ 再失敗時本機已經是 canonical、
            //     保留事件兩處都沒有，下一次掃描算不出差額，星星就沒了。
            let keepEvents: [StarEvent]
            if offersKeepLocalStars && keepLocalStars {
                let usedIds = Set(outbox.allEvents(code: code).map(\.event.id))
                    .union(outbox.expiredEvents(code: code).map(\.id))
                    .union(StarEvent.decodeList(existingRecord?.starEventsJSON).events.map(\.id))
                keepEvents = MemberActivationPlanner.keepLocalStarEvents(
                    report: report, code: code, me: me, epoch: epoch, generation: generation, now: now,
                    excludedChildIds: discarded.profileIds, alreadyRecorded: usedIds,
                    applied: resolvedApplied, decided: resolvedDecided,
                    currentLocal: localBefore,
                    afterActivation: valuesAfterActivation(knownChildIds: Set(localBefore.keys),
                                                           excludedChildIds: discarded.profileIds))
            } else {
                keepEvents = []
            }
            do {
                try persistKeepEvents(keepEvents, epoch: epoch)
            } catch {
                throw MemberActivationError.keepStarsFailed("outbox")
            }

            // ③ 對齊：canonical 全勝。
            do {
                try SnapshotMergeService.applyCanonicalWins(canonical, to: family, context: context,
                                                            pendingDefaults: defaults)
            } catch {
                // 本機沒對齊：剛寫進 outbox 的保留事件拿掉，重來時照家長當下的選擇重新算。拿不掉就留著——它們會從
                // 下一次的淨差額扣掉、跟著下一次啟用送出，方向是「星星還在」。
                try? outbox.remove(ids: Set(keepEvents.map(\.id)), code: code)
                throw MemberActivationError.alignFailed("apply")
            }

            // ③b 1.17.1 第二輪（C）：對齊成功就啟用記錄器（④ 之前），並立刻把本機重算成「canonical ＋ 會帶上記錄的事件
            //     （含保留事件）」。④ 寫記錄失敗到重試之間新賺的星星因此都是事件（不再是直接改值，F3），重試時淨差額
            //     扣掉它們、不會重複加星，也不會被對齊掉；成員路線在這段期間也不停用記錄器
            //     （`MemberActivationPlanner.keepsRecordingWhileAwaitingRecord`）。§4.8 的出處從這裡重新建立。
            let session = StarEventRecorder.Session(code: code, epoch: epoch, by: me,
                                                    excludedChildIds: discarded.profileIds)
            activateRecorder(session)
            SelfWrittenStars.clear(code: code, in: defaults)

            // ④ 寫記錄。
            let activation = MemberActivationPlanner.activation(
                existing: MemberActivation.decode(existingRecord?.activation),
                mode: mode, deviceTag: deviceTag, generation: generation, now: now
            )
            // 實測前必修 C 第二輪（殘留二）：舊世代的扣星不再丟掉，帶著捨棄標記留在記錄上（建立者記成略過，
            // 配對退回跟著略過）；舊世代的退回原樣留著（跟著扣星走）。記錄上同一個 Apple ID 另一台已經送出的
            // 事件也要留著——以前的 `events: []` 會把它們一起清掉。
            let applied = resolvedApplied
            let decided = resolvedDecided
            // 1.17.1：保留事件已經在 outbox 裡（`activationEvents` 依 id 去重）。第二輪（D）：移進 `expired` 的目前世代
            // 事件照樣帶上。
            let ownEvents = ownOutboxEvents(epoch: epoch) + keepEvents
            let localOnlyChildren = discarded.profileIds
            let events = MemberActivationPlanner.activationEvents(
                recorded: StarEvent.decodeList(existingRecord?.starEventsJSON).events,
                outbox: ownEvents, applied: applied, decided: decided, epoch: epoch,
                excludedChildIds: localOnlyChildren)
            // ③b（續）本機＝canonical ＋ 這一批事件，和 ④ 之後每一輪 ⑥a 算出來的一樣。
            refreshKeptStars(family: family, profiles: profiles, context: context,
                             events: events, epoch: epoch, excludedChildIds: localOnlyChildren, now: now)
            let inputs = MemberActivationPlanner.writeInputs(
                recordName: recordName, code: code, me: me, existing: existingRecord,
                rosterStatus: rosterStatus, discarded: discarded, activation: activation,
                epoch: epoch, events: events, baseCanonicalAt: baseCanonicalAt,
                label: MemberRecordLabel.stored(code: code, in: defaults),
                appVersion: appVersion, now: now,
                // 1.17.3（審查 P3-1）：§6 也套上傳視窗——積壓超過一窗時寫一窗，其餘留在 outbox 由成員路線分輪送出。
                // 帶捨棄標記的舊世代扣星一律帶上（配對退回同進）：outbox 裡那一份沒有標記，延後的話之後會以沒標記的
                // 舊世代扣星送出，建立者改成上卡等確認。
                appliesUploadWindow: true,
                forcedEventIds: Set(events.filter(\.discarded).map(\.id))
            )
            let store = MemberRecordStore(gateway: gateway)
            let plan = MemberRecordPlanner.plan(inputs)
            let retryDeviceTag = deviceTag
            let retryGeneration = generation
            let saved: MemberRecordDTO?
            do {
                saved = try await store.save(plan: plan, code: code, me: me) { fresher in
                    var next = inputs
                    next.existing = fresher
                    next.recordName = fresher?.recordName ?? recordName
                    next.discarded = DiscardList.decode(fresher?.discardedJSON).merged(with: discarded)
                    // 衝突重試：和較新的那一版記錄上的事件重算（同一個 Apple ID 的另一台可能剛寫過）。
                    next.events = MemberActivationPlanner.activationEvents(
                        recorded: StarEvent.decodeList(fresher?.starEventsJSON).events,
                        outbox: ownEvents, applied: applied, decided: decided, epoch: epoch,
                        excludedChildIds: localOnlyChildren)
                    next.forcedEventIds = Set(next.events.filter(\.discarded).map(\.id))
                    // 1.17.3（審查 P2-A）：activation 也以重讀到的那一版為底重算（不沿用掃描時的代號清單）。
                    next.activation = MemberActivationPlanner.activationForConflictRetry(
                        fresher: MemberActivation.decode(fresher?.activation), deviceTag: retryDeviceTag,
                        generation: retryGeneration, now: now)
                    return MemberRecordPlanner.plan(next)
                }
            } catch let error as FamilyCloudError {
                throw MemberActivationError.recordWriteFailed(MemberRecordStore.diagnostic(error))
            }
            if let saved { existingRecord = saved }

            // ⑤ 1.17.1 第二輪（C）：**不再整檔清 outbox**。這一次考慮過、卻被規則丟掉的事件（§6.5 捨棄的舊世代事件、
            //    §6.3 只在這台的小孩的事件、已經有結局的）才移除——留著的話下一輪會被當成待送事件再送一次。帶上記錄的
            //    留著（記錄與 outbox 是同一批，建立者套用／決定之後照常移除，I5）；③b 之後才記的事件（④ 等網路的那段
            //    期間）不在這一批裡，原樣留著，下一輪 ⑥ 送出——整檔清空會把它們丟掉，星星改了、事件卻沒了（F2）。
            //    1.17.3（審查 P3-1，E3）：「規則要留的」用完整集合算——寫上去的（含同一個 Apple ID 另一台的；沒寫＝記錄上
            //    目前那一版）∪ 這台 outbox，照 `activationEvents` 逐筆過濾，和視窗無關。被視窗延後的一定在裡面，不會被當成
            //    捨棄刪掉（以前用「寫上去的」反推，開了視窗就是 F2）。
            let onRecord = StarEvent.decodeList(existingRecord?.starEventsJSON).events
            let fullAfter = MemberActivationPlanner.activationEvents(
                recorded: onRecord, outbox: ownEvents, applied: applied, decided: decided,
                epoch: epoch, excludedChildIds: localOnlyChildren)
            let dropped = Set(ownEvents.map(\.id)).subtracting(fullAfter.map(\.id))
            try? outbox.remove(ids: dropped, code: code)
            activateRecorder(session)
            existingDiscarded = discarded
            // ⑥ 衝突重試時記錄上可能多了同一個 Apple ID 另一台剛寫的事件：照完整集合再重算一次（被視窗延後的照樣算進去，
            //    和 ④ 之後每一輪 ⑥a 的顯示值一致）。§6 不記 upAt：upAt 只由成員路線對**記錄上的**事件補記（1.17.2 X1）。
            if Set(fullAfter.map(\.id)) != Set(events.map(\.id)) {
                refreshKeptStars(family: family, profiles: profiles, context: context,
                                 events: fullAfter, epoch: epoch, excludedChildIds: discarded.profileIds, now: now)
            }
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

    /// 1.17.1 第二輪（A）：這台自己、啟用後仍會留在記錄上的事件（outbox committed ∪ 成員記錄上 `by == me` 的）。
    private func retainedOwnEvents(me: String, epoch: String, excludedChildIds: Set<UUID>) -> [StarEvent] {
        MemberActivationPlanner.retainedOwnEvents(
            recorded: StarEvent.decodeList(existingRecord?.starEventsJSON).events,
            outbox: ownOutboxEvents(epoch: epoch),
            me: me, applied: resolvedApplied, decided: resolvedDecided, epoch: epoch,
            excludedChildIds: excludedChildIds)
    }

    /// 1.17.1 第二輪（D）：這台 outbox 裡會被帶上記錄的事件——committed，加上 90 天移進 `expired`、但仍是目前世代的
    /// （`expired` 只影響提示，不影響上傳與顯示）。
    private func ownOutboxEvents(epoch: String) -> [StarEvent] {
        outbox.committedEvents(code: code) + outbox.expiredEvents(code: code).filter { $0.ep == epoch }
    }

    /// 1.17.1 第二輪（A）：開始之後（不含新的保留事件）每個小孩會顯示的星星。基準只能是伺服器記錄（`ServerBaseline`），
    /// 讀不到就回空（掃描退回「和 canonical 比」的舊行為）。
    private func valuesAfterActivation(knownChildIds: Set<UUID>,
                                       excludedChildIds: Set<UUID>? = nil) -> [UUID: StarsValue] {
        guard let me, let epoch, let baseline = serverBaseline else { return [:] }
        let retained = retainedOwnEvents(me: me, epoch: epoch,
                                         excludedChildIds: excludedChildIds ?? existingDiscarded.profileIds)
        guard !retained.isEmpty else { return [:] }
        return MemberActivationPlanner.valuesAfterActivation(
            baseline: baseline, retained: retained, applied: resolvedApplied, decided: resolvedDecided,
            register: dailyBonusRegister, epoch: epoch, now: nowProvider(), knownChildIds: knownChildIds)
    }

    /// ③a：保留事件寫進 outbox 並立刻 commit（只有 committed 的事件會被帶上記錄）。
    /// 1.17.1 第二輪（C）：寫不進去就丟錯（呼叫端中止啟用）；已經寫進去的那幾筆盡量拿掉，不留半套。
    private func persistKeepEvents(_ events: [StarEvent], epoch: String) throws {
        guard !events.isEmpty else { return }
        do {
            for event in events { try outbox.appendPending(event, code: code, epoch: epoch) }
            try outbox.commit(ids: Set(events.map(\.id)), code: code)
        } catch {
            try? outbox.remove(ids: Set(events.map(\.id)), code: code)
            print("[MemberActivation] 保留星星事件寫入 outbox 失敗：\(error)")
            throw error
        }
    }

    /// 1.17.1 第二輪（C）：啟用成員記錄器（不清 outbox）。已經是同一個 session 就不重複 activate——`activate` 會重設
    /// 進行中的交易，③b 之後、⑤ 之前家長剛加的星若還沒 commit 就會被丟掉（建立者路線 `activateCreatorRecorder` 同一個理由）。
    private func activateRecorder(_ session: StarEventRecorder.Session) {
        guard StarEventRecorder.shared.session != session else { return }
        StarEventRecorder.shared.activate(session, generation: Int(generation),
                                          role: FamilySyncRoute.member.diagnosticName)
    }

    /// ⑥ 1.17.1：用和成員同步 ⑥a（`recalculateLocalStars`）同一個純函式（`StarEventLedger.displayValues`，
    /// 基準＝伺服器記錄、時鐘照 canonical）把本機星星重算成「canonical ＋ 記錄上的待套用事件」。
    ///
    /// 1.17.1 第二輪（B）：**每個比得到的小孩**都重算（以前只動有保留事件的小孩）。保留事件可以有第二筆（序號 n），
    /// §6.4／§6.5 記錄上也可能帶著留下來的目前世代事件與配對退回；③ 對齊之後本機是 canonical，這些都要立刻加回來，
    /// 不然下一次掃描會把它們算成「這台比較少」。只在這台的小孩（`excludedChildIds`）、等家長決定刪除的小孩、
    /// canonical 沒有的小孩一律不碰（和 ⑥a 同一條規則）。
    ///
    /// 寫完記下 §4.8 的出處（`SelfWrittenStars` 寫入點 (a) 的同一條規則：這些值完全交代得出來）。不記的話，保留事件在
    /// 下一輪 ⑥a 之前就被建立者略過時，本機值和預期對不上、又沒有出處，會被誤判成別台鏡射來的差異。
    /// 存檔失敗就回捲：本機維持 canonical，出處也不記；下一輪同步照樣算出同一個值。
    private func refreshKeptStars(family: Family, profiles: [UserProfile], context: ModelContext,
                                  events: [StarEvent], epoch: String, excludedChildIds: Set<UUID>, now: Date) {
        guard let baseline = serverBaseline else { return }
        let hidden = PendingChildDeletions.ids(in: defaults)
        let children = (family.profiles ?? profiles).filter {
            $0.role == .child && !hidden.contains($0.id) && !excludedChildIds.contains($0.id)
                && baseline.values[$0.id] != nil
        }
        guard !children.isEmpty else { return }
        let expected = StarEventLedger.displayValues(
            StarApplyInput(base: baseline,
                           candidates: events.map { DatedStarEvent(event: $0, serverSeenAt: min($0.at, now)) },
                           applied: resolvedApplied, decided: resolvedDecided,
                           register: dailyBonusRegister, epoch: epoch,
                           now: now, knownChildIds: Set(children.map(\.id)), clockPolicy: .keepCanonical,
                           ignoresAcceptanceWindow: true)
        )
        var changed = false
        var written: [UUID: StarsValue] = [:]
        for child in children {
            guard let value = expected[child.id] else { continue }
            if child.currentStars != value.currentStars || child.totalStarsEarned != value.totalStarsEarned {
                child.currentStars = value.currentStars
                child.totalStarsEarned = value.totalStarsEarned
                // 時鐘照 canonical（§4.3）：憑空做出比 canonical 新的時鐘，下一輪會被判成 §4.8 的無法解釋差異。
                child.starsUpdatedAt = value.starsUpdatedAt
                changed = true
            }
            written[child.id] = StarsValue(of: child)
        }
        if changed {
            do {
                try context.save()
            } catch {
                context.rollback()
                print("[MemberActivation] 保留星星重算存檔失敗，等下一輪同步")
                return
            }
        }
        SelfWrittenStars.record(written, code: code, in: defaults)
    }

    /// ③ 對齊之前的本機星星（等家長決定刪除的小孩不算）。
    private func starValues(family: Family, profiles: [UserProfile]) -> [UUID: StarsValue] {
        let hidden = PendingChildDeletions.ids(in: defaults)
        var values: [UUID: StarsValue] = [:]
        for child in (family.profiles ?? profiles) where child.role == .child && !hidden.contains(child.id) {
            values[child.id] = StarsValue(of: child)
        }
        return values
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
        dailyBonusRegister = extras.dailyBonus
        serverBaseline = ServerBaseline(serverRecord: record)
        guard let epoch = extras.epoch, !epoch.isEmpty, let roster = extras.roster else {
            // 建立者還不是 1.17：不寫記錄、不記事件（§3.1 步驟 2）。
            throw MemberActivationError.notReady("creator-not-117")
        }
        self.epoch = epoch
        generation = extras.syncState?.generation ?? 0
        baseCanonicalAt = record.modificationDate
        scannedRecordTag = record.recordChangeTag
        rosterStatus = roster.members.first { $0.memberId == me }?.status ?? MemberRosterStatus.pending
        guard rosterStatus != MemberRosterStatus.removed else {
            throw MemberActivationError.notReady("removed")
        }
        guard let data = record.dataJSON,
              !SnapshotVersionProbe.isFromNewerApp(data),
              let decoded = try? JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data) else {
            throw MemberActivationError.notReady("canonical-unreadable")
        }
        // 1.17.4 審查補修（P3-4）：同一個小孩 id 只取一筆（和 canonicalWins 的套用同一條規則，檢視畫面的報告才會
        // 和實際套用的結果對得上）。
        canonical = decoded.collapsingDuplicateChildren()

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
