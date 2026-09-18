import Foundation
import SwiftData

// MARK: - 旅行回憶家庭共享：同步引擎（1.16 PR2，actor）
//
// 狀態機
//   disabled ──(主開關＋子開關＋說明卡已確認＋登入＋有代碼)──► idle ──syncNow──► syncing ──► idle
//                                          │                  │
//                                          │                  ├─► waitingForOwner（participant 還進不去）
//                                          │                  └─► error(TravelShareError)
//                                          └── setEnabled(false) ──► disabled
//
// 守門（performCycle 開頭，任何 reason 都適用）：
//   * 「啟用 iCloud 同步」主開關（TravelShareSettings.iCloudSyncKey）關 → disabled。
//   * 家庭停在「這個家庭已被刪除」頁（FamilyDeletedNotice，WP1）→ disabled。
//   * 旅行共享子開關關 → disabled。
//   * 首次說明卡（TravelShareSettings.introShownKey）尚未確認 → disabled、不碰 gateway
//     （決策 (a)：使用者沒按「開始共享」前，不建 zone、不寫 Family、不上傳照片）。
//   * 建置沒開 TRAVEL_SHARE_CONTAINER_READY（TravelShareEnvironment.isContainerProvisioned）→ 不建 gateway → disabled。
//
// 每輪（performCycle）：
//   1. 帳號：accountStatus；userRecordName 每輪重讀，換了 iCloud 帳號 → state 作廢。
//   2. 角色：state 沒有角色 → 讀 Family 四欄：沒 URL → 先做一次家庭快照同步（別台
//      可能已經建好）再讀；還是沒有 → 我當 owner 候選（建 zone＋share → 寫 Family →
//      CloudKitSyncService.syncAndWait 走 conditional save；**上傳沒成功就不宣告 owner**、
//      還原 Family → 再讀 Family：URL 還是我的＝owner；不是＝落選，刪自己的 zone 改走
//      participant）；有 URL → owner 是我就重開 zone，不是我就 shareMetadata→accept→
//      databaseChanges 確認 zone 已出現才算加入。已有角色 → 對照 Family。
//   3. pull：databaseChanges（zone 被刪→handleZoneGone）→ zoneChanges（排除 asset）→
//      nil token 全量抓完時補算「stamps 有、清單沒有」的遠端刪除 → pullPlan →
//      ModelActor.apply → token／stamps／change tag 更新。
//   4. push：本機快照 vs pushedStamps → 先 delete 再 upsert（分批、新照片帶 asset、
//      已在雲端的照片不重傳 asset）；記錄帶上次的 change tag，衝突以 updatedAt 仲裁；
//      照片批次走行動網路政策，被擋＝等待 Wi-Fi、不算失敗；quotaExceeded 停止自動重試。
//   5. asset：pendingAssetDownloads 分批抓；失敗不算錯誤、留到下輪。
// zone 不見了：owner → state 歸零、下一輪立刻重建；participant → 先看 share 本身還在
//   不在：在（含 .removed）＝owner 把我移除或 zone 還在建 → 不接手；連續兩輪 unknownItem
//   才接手（generation+1）。
// 節流：同 reason 60 秒內不重跑；localChange 5 秒 debounce（計時器與執行分開，第二次
//   localChange 只重置計時器、不取消正在跑的那一輪）；manual／settingsChanged 不節流。
//   同時只有一輪在跑，期間再來的要求掛 followUp。
// epoch：resetState／wipeSharedZoneIfOwner 讓 epoch+1；正在跑的那一輪在每個寫入點
//   （gateway.modify／deleteZone／ModelActor.apply／state 落盤）檢查 epoch 與家庭代碼，
//   變了就放棄、不落盤——刪除所有資料途中不會把「本機空了」推成雲端整批刪除。

/// 家庭快照同步（owner 選舉靠它裁決）——協定化讓測試注入假的。
/// 回傳 true = 這一輪真的把 merged 快照上傳成功（conditional save 過了）。
protocol TravelShareFamilySyncing: Sendable {
    @MainActor func syncFamilyAndWait(container: ModelContainer) async -> Bool
}

/// 正式：走 CloudKitSyncService 的 read-merge-write 並等它做完。
struct CloudKitTravelShareFamilySync: TravelShareFamilySyncing {
    @MainActor func syncFamilyAndWait(container: ModelContainer) async -> Bool {
        let context = container.mainContext
        guard let family = try? context.fetch(FetchDescriptor<Family>()).first else { return false }
        let profiles = (try? context.fetch(FetchDescriptor<UserProfile>())) ?? []
        return await CloudKitSyncService.shared.syncAndWait(family: family, profiles: profiles, context: context)
    }
}

/// Family 上的共享四欄（值型別拷貝）。
struct TravelShareFamilyClaim: Sendable, Equatable {
    var url: String?
    var updatedAt: Date?
    var generation: Int?
    var ownerRecordName: String?
}

actor TravelShareEngine {

    static let shared = TravelShareEngine()

    /// 依賴注入（測試用假 gateway／假家庭同步／獨立 status／暫存目錄／零節流）。
    struct Configuration: Sendable {
        /// nil → 第一次需要時用 CloudKitTravelShareGateway.makeIfAvailable 建（可能仍 nil）。
        var gateway: (any TravelShareGateway)?
        var familySync: any TravelShareFamilySyncing
        var stateStore: TravelShareStateStore
        /// nil → TravelShareStatus.shared（在 MainActor 上解析）。
        var status: TravelShareStatus?
        var isAvailable: @Sendable () -> Bool
        var familyCode: @Sendable () -> String
        var throttleInterval: TimeInterval
        var localChangeDebounce: TimeInterval

        static func production() -> Configuration {
            Configuration(
                gateway: nil,
                familySync: CloudKitTravelShareFamilySync(),
                stateStore: .default(),
                status: nil,
                isAvailable: { TravelShareEnvironment.canUseCloudKit },
                familyCode: { UserDefaults.standard.string(forKey: "familyCode") ?? "" },
                throttleInterval: 60,
                localChangeDebounce: 5
            )
        }
    }

    /// ensureRole／join／elect／handleZoneGone 的結果。
    private enum RoleOutcome {
        /// state.zoneID 可用，這輪繼續 pull／push。
        case ready
        /// 等下輪（waitingForOwner）。
        case waiting
        /// owner 把我移出共享：不再自動加入（error(.removedByOwner)）。
        case removed
        /// owner 自己的 zone 不見了：state 已歸零，同一次呼叫立刻再跑一輪重建
        /// （每次呼叫最多一次，避免 zone 一直建不起來時空轉打 CloudKit）。
        case rebuild
    }

    /// resetState／wipe 期間那一輪的中止訊號（不落盤、不改狀態）。
    private struct CycleAborted: Error {}

    private struct PushOutcome {
        var sawNewerSchema = false
        var waitingForWiFi = false
        var remainingPhotos = 0
    }

    private let config: Configuration
    private var container: ModelContainer?
    private var modelActor: TravelShareModelActor?
    private var resolvedGateway: (any TravelShareGateway)?
    private var cachedUserRecordName: String?

    private var inFlight = false
    private var followUp = false
    private var lastRun: [TravelShareSyncReason: Date] = [:]
    /// 這次 runCycle 已經因 owner zone 不見而立刻重跑過幾次（上限 1）。
    private var rebuildFollowUps = 0
    /// localChange 的計時器（只負責 sleep；時間到才另開 Task 跑一輪）。
    private var debounceTask: Task<Void, Never>?
    /// resetState／wipe 時 +1；in-flight 那輪對照它決定要不要放棄。
    private var epoch = 0

    init(configuration: Configuration = .production()) {
        self.config = configuration
    }

    // MARK: - 接線

    /// App 啟動（ContentView.onAppear）時給容器；冪等。
    func configure(container: ModelContainer) {
        if self.container !== container {
            self.container = container
            self.modelActor = TravelShareModelActor(modelContainer: container)
        }
    }

    /// UI／服務層接線用：主開關開＋子開關開＋說明卡已確認＋已登入 iCloud 才叫引擎，
    /// 不阻塞呼叫端。單元測試與模擬器（沒有 iCloud 帳號）在這裡就被擋掉。
    nonisolated static func poke(_ reason: TravelShareSyncReason) {
        guard CloudKitSyncService.isICloudSignedIn, TravelShareSettings.isICloudSyncEnabled else { return }
        // 遠端刪除時沒刪成的 owner zone：回前景各試一次。這是清理已承諾的刪除，不是新的
        // 雲端動作，所以只看主開關與登入，不看子開關／說明卡（tombstone 時已被重置）。
        if reason == .appForeground, !TravelShareSettings.pendingZoneWipes.isEmpty {
            Task { await TravelShareEngine.shared.retryPendingZoneWipes() }
        }
        guard TravelShareSettings.isFeatureArmed else { return }
        // WP1：這個家庭停在「這個家庭已被刪除」頁時，旅行引擎一律停手（performCycle 也守）。
        guard !FamilyDeletedNotice.isBlocking(code: UserDefaults.standard.string(forKey: "familyCode") ?? "") else { return }
        Task { await TravelShareEngine.shared.syncNow(reason: reason) }
    }

    // MARK: - 契約 API

    func syncNow(reason: TravelShareSyncReason) async {
        switch reason {
        case .localChange:
            // debounce：5 秒內的連續存檔只跑一輪。計時器與執行分開——第二次 localChange
            // 只取消計時器，正在跑的那一輪（CloudKit async API 遇到 task cancellation
            // 會直接丟錯）不受影響。
            debounceTask?.cancel()
            let delay = config.localChangeDebounce
            if delay <= 0 {
                // 測試用零 debounce：直接跑完再回來。
                await runCycle(reason: .localChange)
                return
            }
            debounceTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                // 不被持有的 Task：之後的 cancel 只會砍到新的計時器。
                Task { await self.runCycle(reason: .localChange) }
            }
        case .manual, .settingsChanged:
            await runCycle(reason: reason)
        case .appForeground, .travelPageOpened:
            if let last = lastRun[reason], Date().timeIntervalSince(last) < config.throttleInterval {
                return
            }
            await runCycle(reason: reason)
        }
    }

    /// 開關：開 → 立刻跑一輪（settingsChanged）；關 → 只取消計時器、撥到 disabled
    ///（zone 與 share 保留，另一位家長不受影響；已下載的照片留在本機）。
    func setEnabled(_ enabled: Bool) async {
        TravelShareSettings.isEnabled = enabled
        if enabled {
            await syncNow(reason: .settingsChanged)
        } else {
            debounceTask?.cancel()
            debounceTask = nil
            await setStatus { $0.phase = .disabled }
        }
    }

    func participants() async -> [TravelShareParticipant] {
        let code = config.familyCode()
        let state = config.stateStore.load(familyCode: code)
        guard !code.isEmpty, let zoneID = state.zoneID, let gateway = resolveGateway() else { return [] }
        let list = (try? await gateway.participants(zoneID: zoneID)) ?? []
        await setStatus { $0.participantCount = list.count }
        return list
    }

    func removeParticipant(id: String) async throws {
        let code = config.familyCode()
        let state = config.stateStore.load(familyCode: code)
        guard state.role == .owner, let zoneID = state.zoneID else { throw TravelShareError.permissionDenied }
        guard let gateway = resolveGateway() else { throw TravelShareError.notSignedIn }
        do {
            try await gateway.removeParticipant(zoneID: zoneID, id: id)
        } catch let gatewayError as TravelShareGatewayError {
            throw Self.map(gatewayError, role: state.role)
        }
    }

    /// 「刪除所有資料」：owner 刪 zone（zoneNotFound 視為成功；其他錯誤丟出、
    /// 呼叫端阻止本機刪除並提示，**state 檔保留**給重試）；participant 只清 state。
    /// `familyCode` 由呼叫端傳（SettingsView 在這之前已經把 UserDefaults 的代碼清掉，
    /// 用 config.familyCode() 會讀到空字串、載到全新 state、跳過刪 zone）。
    /// `deferOnFailure`：遠端刪除（tombstone）路徑用——本機資料已經清了、呼叫端接著會
    /// resetState，沒有「阻止並重試」可言，所以失敗時把 zoneID 記進待清單
    ///（TravelShareSettings.pendingZoneWipes）由 retryPendingZoneWipes 在回前景時重試。
    /// SettingsView 路徑傳 false：失敗會阻止本機刪除，家庭可能還在用，不能之後偷偷刪 zone。
    func wipeSharedZoneIfOwner(familyCode code: String, deferOnFailure: Bool = false) async throws {
        epoch += 1
        debounceTask?.cancel()
        debounceTask = nil
        let state = config.stateStore.load(familyCode: code)
        if state.role == .owner, let zoneID = state.zoneID {
            do {
                try await deleteOwnedZone(zoneID)
            } catch {
                if deferOnFailure {
                    TravelShareSettings.enqueuePendingZoneWipe(.init(familyCode: code, zoneID: zoneID))
                }
                throw error
            }
        }
        TravelShareSettings.removePendingZoneWipe(familyCode: code)
        await resetState()
    }

    /// 待清單重試：每筆各試一次，成功（含 zone 已不在）才移除；gateway 不可用（模擬器／
    /// 容器不可用／未登入）或還是失敗就留著下次。不碰 state 檔，與同步輪互不影響。
    func retryPendingZoneWipes() async {
        let pending = TravelShareSettings.pendingZoneWipes
        guard !pending.isEmpty, resolveGateway() != nil else { return }
        for entry in pending {
            do {
                try await deleteOwnedZone(entry.zoneID)
                TravelShareSettings.removePendingZoneWipe(familyCode: entry.familyCode)
            } catch {
                // 留著下次回前景再試
            }
        }
    }

    /// owner 刪自己私有庫的 zone；zoneNotFound 視為已刪。
    private func deleteOwnedZone(_ zoneID: TravelShareZoneID) async throws {
        guard let gateway = resolveGateway() else { throw TravelShareError.notSignedIn }
        do {
            try await gateway.deleteZone(scope: .privateDB, zoneID: zoneID)
        } catch TravelShareGatewayError.zoneNotFound {
            // 已經不在了
        } catch let gatewayError as TravelShareGatewayError {
            throw Self.map(gatewayError, role: .owner)
        }
    }

    /// 換家庭代碼／刪除所有資料：state 作廢，本機旅行下次以新增推進新家庭的 zone。
    /// in-flight 那輪在下一個寫入點放棄（epoch）。
    func resetState() async {
        epoch += 1
        debounceTask?.cancel()
        debounceTask = nil
        lastRun = [:]
        cachedUserRecordName = nil
        config.stateStore.removeAll()
        await setStatus {
            $0.role = .none
            $0.phase = TravelShareSettings.isEnabled ? .idle : .disabled
            $0.participantCount = 0
            $0.pendingUploadCount = 0
            $0.pendingDownloadCount = 0
            $0.isWaitingForWiFi = false
            $0.lastSyncAt = nil
        }
    }

    #if DEBUG
    /// `-seedTravelShareSchema`：Development 環境寫齊三種 record type 的全部欄位再刪 zone
    ///（協調者在實機 Debug build 跑一次，再到 Console 把 travel 容器 Deploy to Production；
    /// Production 部署後仍保留，之後每次加欄位都重跑再部署）。回傳寫入筆數；gateway
    /// 不可用（模擬器／未登入／容器不可用）→ 0。
    func seedDevelopmentSchema() async throws -> Int {
        guard let gateway = resolveGateway() as? CloudKitTravelShareGateway else { return 0 }
        return try await gateway.seedDevelopmentSchema()
    }
    #endif

    // MARK: - 一輪

    private func runCycle(reason: TravelShareSyncReason) async {
        if inFlight {
            followUp = true
            return
        }
        inFlight = true
        rebuildFollowUps = 0
        defer { inFlight = false }
        repeat {
            followUp = false
            // 真的跑了才記時間：configure 還沒到／開關關掉時被擋下的 poke 不該把之後
            // 60 秒內的回前景一起節流掉。
            if await performCycle(reason: reason) {
                lastRun[reason] = Date()
            }
        } while followUp
    }

    /// 回傳 false = 在守門就被擋下（沒碰 gateway）。
    @discardableResult
    private func performCycle(reason: TravelShareSyncReason) async -> Bool {
        guard let container, let modelActor else { return false }
        let code = config.familyCode()
        guard TravelShareSettings.isICloudSyncEnabled, TravelShareSettings.isEnabled, !code.isEmpty, config.isAvailable() else {
            await setStatus { $0.phase = .disabled }
            return false
        }
        // WP1：家庭停在「這個家庭已被刪除」頁（使用者還沒選保留或清除）→ 不碰雲端、不動本機旅行。
        guard !FamilyDeletedNotice.isBlocking(code: code) else {
            await setStatus { $0.phase = .disabled }
            return false
        }
        // 決策 (a)：說明卡「開始共享」之前，任何 reason（含 manual／settingsChanged）都
        // 不得碰雲端——設定頁的「重新同步」與行動網路開關也可能在說明卡前被按到。
        guard TravelShareSettings.hasConfirmedIntro else {
            await setStatus { $0.phase = .disabled }
            return false
        }
        guard let gateway = resolveGateway() else {
            await setStatus { $0.phase = .disabled }
            return false
        }
        let myEpoch = epoch
        try? config.stateStore.prepareAssetsDirectory()
        config.stateStore.removeStaleUploadStaging()
        var state = config.stateStore.load(familyCode: code)
        if state.haltedByQuota && reason != .manual && reason != .settingsChanged {
            // 配額不足：不自動重試，等使用者清理後手動／切開關。
            return true
        }
        state.haltedByQuota = false
        state.lastRunAt = Date()
        await setStatus { [role = state.role] in
            $0.role = role
            $0.phase = .syncing(progress: nil)
        }

        var sawNewerSchema = false
        do {
            guard try await gateway.accountAvailable() else { throw TravelShareGatewayError.notSignedIn }

            // 0. 帳號：換了 iCloud 帳號 → 舊 state（角色／zone／stamps）全部作廢。
            let me = try await gateway.userRecordName()
            if let cached = cachedUserRecordName, cached != me {
                config.stateStore.removeAll()
                state = TravelShareState()
                state.lastRunAt = Date()
            }
            cachedUserRecordName = me

            // 1. 角色
            let outcome = try await ensureRole(code: code, state: &state, gateway: gateway, me: me, container: container, epoch: myEpoch)
            try saveState(state, code: code, epoch: myEpoch)
            switch outcome {
            case .ready:
                break
            case .waiting, .rebuild:
                await setStatus { [role = state.role] in
                    $0.role = role
                    $0.phase = .waitingForOwner
                }
                return true
            case .removed:
                await setStatus { [role = state.role] in
                    $0.role = role
                    $0.phase = .error(.removedByOwner)
                }
                return true
            }
            guard let zoneID = state.zoneID else { throw CycleAborted() }
            let scope: TravelShareScope = state.role == .owner ? .privateDB : .sharedDB
            await setStatus { [role = state.role] in $0.role = role }

            // 2. pull（zone 不見了 → 接手／重建／被移除，這輪先結束）
            do {
                sawNewerSchema = try await pull(
                    code: code, state: &state, gateway: gateway, scope: scope, zoneID: zoneID,
                    modelActor: modelActor, epoch: myEpoch
                ) || sawNewerSchema
            } catch TravelShareGatewayError.zoneNotFound {
                try saveState(state, code: code, epoch: myEpoch)
                let recovered = try await handleZoneGone(code: code, state: &state, gateway: gateway, me: me, container: container, epoch: myEpoch)
                try saveState(state, code: code, epoch: myEpoch)
                switch recovered {
                case .ready:
                    // 角色已重建（participant 接手）：立刻再跑一輪 pull／push。
                    await setStatus { [role = state.role] in
                        $0.role = role
                        $0.phase = .idle
                    }
                    followUp = true
                case .rebuild:
                    // owner 的 zone 不見：state 已歸零，同一次呼叫再跑一輪由 ensureRole 重建
                    // （不停在「等待另一位家長」60 秒；每次呼叫最多重跑一次）。
                    if rebuildFollowUps < 1 {
                        rebuildFollowUps += 1
                        followUp = true
                    }
                    await setStatus { [role = state.role] in
                        $0.role = role
                        $0.phase = .waitingForOwner
                    }
                case .waiting:
                    // participant：share 還在但 zone 還沒好（下輪重走 join）。
                    await setStatus { [role = state.role] in
                        $0.role = role
                        $0.phase = .waitingForOwner
                    }
                case .removed:
                    await setStatus { [role = state.role] in
                        $0.role = role
                        $0.phase = .error(.removedByOwner)
                    }
                }
                return true
            }
            try saveState(state, code: code, epoch: myEpoch)

            // 3. push
            let pushOutcome = try await push(
                code: code, state: &state, gateway: gateway, scope: scope, zoneID: zoneID,
                modelActor: modelActor, epoch: myEpoch
            )
            sawNewerSchema = sawNewerSchema || pushOutcome.sawNewerSchema
            try saveState(state, code: code, epoch: myEpoch)

            // 4. asset（不算失敗）
            let downloadWaitingForWiFi = await downloadAssets(
                code: code, state: &state, gateway: gateway, scope: scope, zoneID: zoneID,
                modelActor: modelActor, epoch: myEpoch
            )
            try saveState(state, code: code, epoch: myEpoch)

            let downloads = state.pendingAssetDownloads.count
            let waitingForWiFi = pushOutcome.waitingForWiFi || downloadWaitingForWiFi
            let remainingPhotos = pushOutcome.remainingPhotos
            await setStatus { [role = state.role] in
                $0.role = role
                $0.phase = sawNewerSchema ? .error(.schemaNewer) : .idle
                $0.lastSyncAt = Date()
                $0.pendingUploadCount = remainingPhotos
                $0.pendingDownloadCount = downloads
                $0.isWaitingForWiFi = waitingForWiFi
            }
        } catch is CycleAborted {
            // resetState／wipe 途中：什麼都不寫、狀態交給 resetState。
            return true
        } catch TravelShareGatewayError.containerUnavailable {
            // 這個建置拿不到 travel 容器（profile 未帶新容器／Portal 未掛 App ID）：
            // 功能不可用，不是錯誤。
            try? saveState(state, code: code, epoch: myEpoch)
            await setStatus { $0.phase = .disabled }
        } catch let gatewayError as TravelShareGatewayError {
            if case .quotaExceeded = gatewayError { state.haltedByQuota = true }
            try? saveState(state, code: code, epoch: myEpoch)
            let error = Self.map(gatewayError, role: state.role)
            await setStatus { [role = state.role] in
                $0.role = role
                $0.phase = .error(error)
            }
        } catch {
            try? saveState(state, code: code, epoch: myEpoch)
            let message = error.localizedDescription
            await setStatus { [role = state.role] in
                $0.role = role
                $0.phase = .error(.unknown(message))
            }
        }
        return true
    }

    // MARK: - 角色

    private func ensureRole(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway,
        me: String, container: ModelContainer, epoch: Int
    ) async throws -> RoleOutcome {
        var claim = await Self.readClaim(container: container)

        switch state.role {
        case .owner:
            if let url = claim.url, url == state.shareURL, claim.ownerRecordName == me, state.zoneID != nil {
                return .ready
            }
            // 被別台贏了／Family 的共享換人：刪自己的 zone，重建角色。
            if let zoneID = state.zoneID {
                try checkCurrent(epoch, code: code)
                try? await gateway.deleteZone(scope: .privateDB, zoneID: zoneID)
            }
            state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
        case .participant:
            if state.removedByOwner {
                // 被 owner 移出：同一個 share 不再自動加入；Family 的 URL 換了（owner 重建、
                // 或使用者重新輸入家庭代碼後 resetState）才重走 join。
                if claim.url == state.shareURL { return .removed }
                state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
            } else if let url = claim.url, url == state.shareURL, state.zoneID != nil {
                return .ready
            } else {
                state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
            }
        case .none:
            break
        }

        if claim.url == nil || claim.url?.isEmpty == true {
            // 沒看到任何共享：先把家庭快照同步一輪（冷啟動時 sync() 是 fire-and-forget，
            // 另一台的 claim 可能還沒 merge 進來），再讀一次；還是沒有才選舉。
            _ = await config.familySync.syncFamilyAndWait(container: container)
            try checkCurrent(epoch, code: code)
            claim = await Self.readClaim(container: container)
        }
        guard let url = claim.url, !url.isEmpty else {
            return try await elect(generation: 0, code: code, state: &state, gateway: gateway, me: me, container: container, epoch: epoch)
        }
        if claim.ownerRecordName == me {
            // 我就是 owner（同 Apple ID 的另一台、重裝、或 zone 曾被清掉）：重開 zone。
            try checkCurrent(epoch, code: code)
            let (zoneID, shareURL) = try await gateway.ensureZoneAndShare(zoneName: TravelShareContainer.zoneName(familyCode: code))
            if shareURL != url {
                // zone 重建過、URL 變了：generation+1 讓 participant 重新加入。
                try checkCurrent(epoch, code: code)
                try await Self.writeClaim(
                    container: container,
                    TravelShareFamilyClaim(url: shareURL, updatedAt: Date(), generation: (claim.generation ?? 0) + 1, ownerRecordName: me)
                )
                _ = await config.familySync.syncFamilyAndWait(container: container)
            }
            state.resetForNewZone(role: .owner, zoneID: zoneID, shareURL: shareURL)
            return .ready
        }
        return try await join(url: url, code: code, state: &state, gateway: gateway, me: me, container: container, epoch: epoch)
    }

    /// owner 選舉：建 zone＋share → 寫 Family → 家庭快照 conditional save → 再讀。
    /// 上傳沒成功（離線、schema 未部署…）就還原 Family、不宣告 owner——否則下一輪會
    /// 憑本機 Family 的「owner 是我」直接當 owner，繞過選舉，兩台各自建 zone。
    private func elect(
        generation: Int, code: String, state: inout TravelShareState,
        gateway: any TravelShareGateway, me: String, container: ModelContainer, epoch: Int
    ) async throws -> RoleOutcome {
        let zoneName = TravelShareContainer.zoneName(familyCode: code)
        let before = await Self.readClaim(container: container)
        try checkCurrent(epoch, code: code)
        let (zoneID, url) = try await gateway.ensureZoneAndShare(zoneName: zoneName)
        try checkCurrent(epoch, code: code)
        try await Self.writeClaim(
            container: container,
            TravelShareFamilyClaim(url: url, updatedAt: Date(), generation: generation, ownerRecordName: me)
        )
        let uploaded = await config.familySync.syncFamilyAndWait(container: container)
        try checkCurrent(epoch, code: code)
        guard uploaded else {
            try? await Self.writeClaim(container: container, before)
            return .waiting   // zone 留著（ensureZoneAndShare 冪等），下輪再選
        }
        let after = await Self.readClaim(container: container)
        if after.url == url, after.ownerRecordName == me {
            state.resetForNewZone(role: .owner, zoneID: zoneID, shareURL: url)
            return .ready
        }
        guard let winnerURL = after.url, !winnerURL.isEmpty else { return .waiting }
        if after.ownerRecordName == me {
            // 同 Apple ID 的另一台先建好了：同一個私有庫、同一個 zone——直接沿用，不刪。
            state.resetForNewZone(role: .owner, zoneID: zoneID, shareURL: winnerURL)
            return .ready
        }
        // 落選：刪自己剛建的 zone、改走 participant（贏家的 URL）。
        try checkCurrent(epoch, code: code)
        try? await gateway.deleteZone(scope: .privateDB, zoneID: zoneID)
        return try await join(url: winnerURL, code: code, state: &state, gateway: gateway, me: me, container: container, epoch: epoch)
    }

    /// participant 加入：shareMetadata → pending 則 accept → databaseChanges 確認 zone 已
    /// 出現在共享庫（accept 完成後伺服器可能還在建 zone）→ zoneID 存 state。
    private func join(
        url: String, code: String, state: inout TravelShareState,
        gateway: any TravelShareGateway, me: String, container: ModelContainer, epoch: Int
    ) async throws -> RoleOutcome {
        do {
            let (status, zoneID) = try await gateway.fetchShareMetadata(url: url)
            switch status {
            case .pending:
                try checkCurrent(epoch, code: code)
                try await gateway.acceptShare(url: url)
            case .accepted:
                break
            case .removed:
                state.role = .participant
                state.zoneID = nil
                state.shareURL = url
                state.removedByOwner = true
                return .removed
            case .unknown:
                return .waiting   // 狀態不明 → 等下輪
            }
            let changes = try await gateway.databaseChanges(scope: .sharedDB, since: nil)
            guard changes.changedZones.contains(zoneID) else {
                return .waiting   // zone 還沒建好：下輪重走 join
            }
            state.resetForNewZone(role: .participant, zoneID: zoneID, shareURL: url)
            return .ready
        } catch TravelShareGatewayError.participantMayNeedVerification, TravelShareGatewayError.permissionFailure {
            return .waiting   // 等 owner／系統驗證
        } catch TravelShareGatewayError.unknownItem {
            // share 本身不存在 → owner 可能消失。連續兩輪都確認不在才接手（generation+1）。
            return try await takeOverIfOwnerMissing(code: code, state: &state, gateway: gateway, me: me, container: container, epoch: epoch)
        }
    }

    /// pull 發現 zone 不見了：owner → state 歸零（下輪依 Family 重開 zone、全部重推）；
    /// participant → 看 share 記錄本身：還在（含 .removed）＝owner 沒消失，是把我移除
    /// 或 zone 還在建，**不接手**；連續兩輪 unknownItem 才接手。
    private func handleZoneGone(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway,
        me: String, container: ModelContainer, epoch: Int
    ) async throws -> RoleOutcome {
        switch state.role {
        case .owner, .none:
            state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
            return .rebuild
        case .participant:
            let url = state.shareURL
            let hadSyncedZone = state.zoneChangeToken != nil
            state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
            guard let url, !url.isEmpty else { return .waiting }
            do {
                let (status, _) = try await gateway.fetchShareMetadata(url: url)
                state.ownerMissingStrikes = 0
                if status == .removed || hadSyncedZone {
                    // share 還在、zone 卻從我的共享庫消失：owner 用 removeParticipant 把我移出。
                    state.role = .participant
                    state.shareURL = url
                    state.removedByOwner = true
                    return .removed
                }
                return .waiting   // 剛 accept、zone 還沒建好：下輪重走 join
            } catch TravelShareGatewayError.unknownItem {
                return try await takeOverIfOwnerMissing(code: code, state: &state, gateway: gateway, me: me, container: container, epoch: epoch)
            } catch TravelShareGatewayError.participantMayNeedVerification, TravelShareGatewayError.permissionFailure {
                return .waiting
            }
        }
    }

    /// share 記錄不存在的第 n 輪：第 2 輪起才以 generation+1 接手。
    private func takeOverIfOwnerMissing(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway,
        me: String, container: ModelContainer, epoch: Int
    ) async throws -> RoleOutcome {
        state.ownerMissingStrikes += 1
        guard state.ownerMissingStrikes >= 2 else { return .waiting }
        state.ownerMissingStrikes = 0
        let claim = await Self.readClaim(container: container)
        return try await elect(
            generation: (claim.generation ?? 0) + 1, code: code, state: &state,
            gateway: gateway, me: me, container: container, epoch: epoch
        )
    }

    // MARK: - pull

    /// 回傳「有沒有看到更新版 schema 的記錄」。
    private func pull(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway,
        scope: TravelShareScope, zoneID: TravelShareZoneID, modelActor: TravelShareModelActor, epoch: Int
    ) async throws -> Bool {
        var dbChanges: TravelShareDatabaseChanges
        do {
            dbChanges = try await gateway.databaseChanges(scope: scope, since: state.dbChangeToken)
        } catch TravelShareGatewayError.changeTokenExpired {
            state.dbChangeToken = nil
            dbChanges = try await gateway.databaseChanges(scope: scope, since: nil)
        }
        if dbChanges.deletedZones.contains(zoneID) {
            throw TravelShareGatewayError.zoneNotFound
        }
        let needsZoneFetch = state.zoneChangeToken == nil || dbChanges.changedZones.contains(zoneID)
        guard needsZoneFetch else {
            state.dbChangeToken = dbChanges.token
            return false
        }

        var fullFetch = state.zoneChangeToken == nil
        var changes: TravelShareZoneChanges
        do {
            changes = try await gateway.zoneChanges(
                scope: scope, zoneID: zoneID, since: state.zoneChangeToken,
                desiredKeys: TravelShareCodec.desiredKeysWithoutAsset
            )
        } catch TravelShareGatewayError.changeTokenExpired {
            state.zoneChangeToken = nil
            fullFetch = true
            changes = try await gateway.zoneChanges(
                scope: scope, zoneID: zoneID, since: nil,
                desiredKeys: TravelShareCodec.desiredKeysWithoutAsset
            )
        }
        var deletions = changes.deletions
        if fullFetch {
            // 伺服器不會回放 token 失效前的刪除：stamps 記得推過、完整清單裡卻沒有 → 遠端刪了。
            deletions += TravelShareDiff.fullFetchDeletions(state: state, remote: changes.records)
        }
        let local = try await modelActor.snapshot(familyCode: code)
        let plan = TravelShareDiff.pullPlan(local: local, remote: changes.records, deletions: deletions)
        try checkCurrent(epoch, code: code)
        let result = try await modelActor.apply(plan)
        for id in result.deletedIDs { state.markDeleted(id: id) }
        if !result.deletedUUIDs.isEmpty {
            let deleted = Set(result.deletedUUIDs)
            await setStatus { $0.remoteDeletedIDs.formUnion(deleted) }
        }
        let applied = Set(result.upsertedIDs)
        for record in plan.upserts where applied.contains(record.id) {
            // 套用進本機的遠端記錄：stamp 對齊，之後本機沒改就不會回推。
            state.markPushed(id: record.id, type: record.recordType, updatedAt: record.updatedAt)
        }
        for record in plan.inSync {
            // 兩邊相等（重裝／換 zone／state 檔損毀後）：也算已推，不重傳。
            state.markPushed(id: record.id, type: record.recordType, updatedAt: record.updatedAt)
        }
        // change tag 全部存下（本機較新的那些下輪帶 tag 推，沒人動過就不會衝突）。
        state.setSystemFields(changes.systemFields)
        state.enqueueAssetDownloads(result.assetDownloads)
        TravelPhotoRemoval.evictThumbnails(result.evictedThumbnailKeys)
        state.zoneChangeToken = changes.token
        state.dbChangeToken = dbChanges.token
        return !plan.ignoredNewerSchema.isEmpty
    }

    // MARK: - push

    private func push(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway,
        scope: TravelShareScope, zoneID: TravelShareZoneID, modelActor: TravelShareModelActor, epoch: Int
    ) async throws -> PushOutcome {
        var outcome = PushOutcome()
        let local = try await modelActor.snapshot(familyCode: code)
        let plan = TravelShareDiff.pushPlan(local: local, state: state)
        for deletion in plan.deletes {
            state.pendingDeletes[deletion.id] = deletion.recordType
        }
        let totalPhotos = TravelShareDiff.photoCount(plan.upserts)
        var photosDone = 0
        outcome.remainingPhotos = totalPhotos
        await setStatus { $0.pendingUploadCount = totalPhotos }
        let allowsCellular = TravelShareSettings.allowsCellular

        if !plan.deletes.isEmpty {
            try checkCurrent(epoch, code: code)
            let result = try await gateway.modify(
                scope: scope, zoneID: zoneID, saves: [], deletes: plan.deletes.map(\.id),
                overwrite: false, systemFields: state.systemFields, allowsCellular: true
            )
            for id in result.deleted { state.markDeleted(id: id) }
            try Self.raiseFatal(result.failures)
            try saveState(state, code: code, epoch: epoch)
        }

        let staging = config.stateStore.assetsDirectory
        for batch in TravelShareDiff.batches(plan.upserts) {
            var dtos: [TravelShareRecordDTO] = []
            var staged: [URL] = []
            var isPhotoBatch = false
            for record in batch {
                if case .photo(var photo) = record {
                    isPhotoBatch = true
                    if photo.hasImage, state.pushedStamps[photo.id] == nil {
                        // 第一次推：帶 asset。
                        if let url = try await modelActor.stageAsset(photoID: photo.id, directory: staging) {
                            photo.assetFileURL = url
                            staged.append(url)
                        } else {
                            photo.hasImage = false   // 本機其實沒有 bytes：只推 metadata
                        }
                    }
                    // 已在雲端的照片（有 stamp）：照片本身不可變，只推 metadata、不帶 image
                    // 欄位，伺服器保留 asset。
                    dtos.append(.photo(photo))
                } else {
                    dtos.append(record)
                }
            }
            let result: TravelShareModifyResult
            do {
                try checkCurrent(epoch, code: code)
                result = try await gateway.modify(
                    scope: scope, zoneID: zoneID, saves: dtos, deletes: [],
                    overwrite: false, systemFields: state.systemFields,
                    allowsCellular: isPhotoBatch ? allowsCellular : true
                )
            } catch TravelShareGatewayError.network where isPhotoBatch && !allowsCellular {
                // 行動網路政策擋下照片上傳：不算失敗，留到有 Wi-Fi 的那輪。
                for url in staged { try? FileManager.default.removeItem(at: url) }
                outcome.waitingForWiFi = true
                outcome.remainingPhotos = max(0, totalPhotos - photosDone)
                return outcome
            } catch {
                for url in staged { try? FileManager.default.removeItem(at: url) }
                throw error
            }
            for url in staged { try? FileManager.default.removeItem(at: url) }

            let byID = Dictionary(dtos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            state.setSystemFields(result.systemFields)
            for id in result.saved {
                if let dto = byID[id] {
                    state.markPushed(id: id, type: dto.recordType, updatedAt: dto.updatedAt)
                }
            }
            for (id, server) in result.conflicts {
                guard let localDTO = byID[id] else { continue }
                switch TravelShareDiff.arbitrate(local: localDTO, server: server) {
                case .applyServer:
                    let localSnapshot = Self.snapshot(of: localDTO)
                    let serverPlan = TravelShareDiff.pullPlan(local: localSnapshot, remote: [server], deletions: [])
                    try checkCurrent(epoch, code: code)
                    let applied = try await modelActor.apply(serverPlan)
                    TravelPhotoRemoval.evictThumbnails(applied.evictedThumbnailKeys)
                    state.enqueueAssetDownloads(applied.assetDownloads)
                    state.markPushed(id: id, type: server.recordType, updatedAt: server.updatedAt)
                case .alreadyInSync:
                    // 沒有 change tag 的重推撞到自己的舊版：對齊 stamp 就好，不覆寫、不重傳 asset。
                    state.markPushed(id: id, type: localDTO.recordType, updatedAt: localDTO.updatedAt)
                case .overwriteServer:
                    var overwrite = localDTO
                    var stagedAgain: URL?
                    if case .photo(var photo) = localDTO, photo.hasImage {
                        var serverHasImage = false
                        if case .photo(let serverPhoto) = server { serverHasImage = serverPhoto.hasImage }
                        if !serverHasImage {
                            // 雲端沒有 asset 才重傳；有就只覆寫 metadata（不帶 image 欄位）。
                            if let url = try await modelActor.stageAsset(photoID: photo.id, directory: staging) {
                                photo.assetFileURL = url
                                stagedAgain = url
                            } else {
                                photo.hasImage = false
                            }
                        }
                        overwrite = .photo(photo)
                    }
                    let retry: TravelShareModifyResult
                    do {
                        try checkCurrent(epoch, code: code)
                        retry = try await gateway.modify(
                            scope: scope, zoneID: zoneID, saves: [overwrite], deletes: [],
                            overwrite: true, systemFields: state.systemFields,
                            allowsCellular: stagedAgain == nil ? true : allowsCellular
                        )
                    } catch TravelShareGatewayError.network where stagedAgain != nil && !allowsCellular {
                        if let stagedAgain { try? FileManager.default.removeItem(at: stagedAgain) }
                        outcome.waitingForWiFi = true
                        continue
                    } catch {
                        if let stagedAgain { try? FileManager.default.removeItem(at: stagedAgain) }
                        throw error
                    }
                    if let stagedAgain { try? FileManager.default.removeItem(at: stagedAgain) }
                    state.setSystemFields(retry.systemFields)
                    if retry.saved.contains(id) {
                        state.markPushed(id: id, type: overwrite.recordType, updatedAt: overwrite.updatedAt)
                    }
                    try Self.raiseFatal(retry.failures)
                case .ignoreNewerSchema:
                    outcome.sawNewerSchema = true
                }
            }
            try Self.raiseFatal(result.failures)

            photosDone += TravelShareDiff.photoCount(batch)
            let remaining = max(0, totalPhotos - photosDone)
            outcome.remainingPhotos = remaining
            let progress = totalPhotos > 0 ? Double(photosDone) / Double(totalPhotos) : nil
            await setStatus {
                $0.phase = .syncing(progress: progress)
                $0.pendingUploadCount = remaining
            }
            try saveState(state, code: code, epoch: epoch)
        }
        return outcome
    }

    // MARK: - asset 下載

    /// 回傳「是不是因為行動網路政策被擋（等待 Wi-Fi）」。
    private func downloadAssets(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway,
        scope: TravelShareScope, zoneID: TravelShareZoneID, modelActor: TravelShareModelActor, epoch: Int
    ) async -> Bool {
        guard !state.pendingAssetDownloads.isEmpty else { return false }
        let allowsCellular = TravelShareSettings.allowsCellular
        let ids = state.pendingAssetDownloads
        let batchSize = 10
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[start..<min(start + batchSize, ids.count)])
            do {
                try checkCurrent(epoch, code: code)
                let urls = try await gateway.downloadAssets(scope: scope, zoneID: zoneID, ids: batch, allowsCellular: allowsCellular)
                try checkCurrent(epoch, code: code)
                for (id, url) in urls {
                    if let key = try? await modelActor.applyDownloadedAsset(photoID: id, fileURL: url) {
                        TravelPhotoRemoval.evictThumbnails([key])
                    }
                    state.pendingAssetDownloads.removeAll { $0 == id }
                }
                let remaining = state.pendingAssetDownloads.count
                await setStatus { $0.pendingDownloadCount = remaining }
                try saveState(state, code: code, epoch: epoch)
            } catch TravelShareGatewayError.network where !allowsCellular {
                return true   // 只限 Wi-Fi：留到下輪，狀態列提示等待 Wi-Fi
            } catch {
                // 離線／暫時性錯誤／中止：留到下輪，不算同步失敗。
                return false
            }
        }
        return false
    }

    // MARK: - helper

    private func resolveGateway() -> (any TravelShareGateway)? {
        if let resolvedGateway { return resolvedGateway }
        if let injected = config.gateway {
            resolvedGateway = injected
            return injected
        }
        let made = CloudKitTravelShareGateway.makeIfAvailable(assetDirectory: config.stateStore.assetsDirectory)
        resolvedGateway = made
        return made
    }

    /// epoch 或家庭代碼變了（resetState／wipe／換代碼／刪除所有資料）→ 這輪放棄。
    private func checkCurrent(_ epoch: Int, code: String) throws {
        guard epoch == self.epoch, config.familyCode() == code else { throw CycleAborted() }
    }

    /// 只在這輪仍然有效時落盤（作廢的 state 不能把剛 removeAll 的檔案寫回來）。
    private func saveState(_ state: TravelShareState, code: String, epoch: Int) throws {
        try checkCurrent(epoch, code: code)
        try? config.stateStore.save(state, familyCode: code)
    }

    private static func snapshot(of dto: TravelShareRecordDTO) -> TravelShareLocalSnapshot {
        switch dto {
        case .trip(let t): return TravelShareLocalSnapshot(trips: [t])
        case .place(let p): return TravelShareLocalSnapshot(places: [p])
        case .photo(let p): return TravelShareLocalSnapshot(photos: [p])
        }
    }

    /// 單筆失敗裡「整輪該停」的：配額、權限、未登入、網路、schema 未部署、容器、zone 不見。
    /// 其餘（單筆 unknownItem 等）略過，下輪再試。
    private static func raiseFatal(_ failures: [String: TravelShareGatewayError]) throws {
        for failure in failures.values.sorted(by: { CloudKitTravelShareGateway.severity($0) < CloudKitTravelShareGateway.severity($1) }) {
            switch failure {
            case .quotaExceeded, .permissionFailure, .notSignedIn, .network, .serverRejected, .zoneNotFound, .containerUnavailable:
                throw failure
            case .unknownItem, .changeTokenExpired, .participantMayNeedVerification, .other:
                continue
            }
        }
    }

    static func map(_ error: TravelShareGatewayError, role: TravelShareRole) -> TravelShareError {
        switch error {
        case .notSignedIn: return .notSignedIn
        case .network: return .network
        case .quotaExceeded: return role == .owner ? .myQuotaExceeded : .ownerQuotaExceeded
        case .permissionFailure, .participantMayNeedVerification: return .permissionDenied
        case .zoneNotFound, .unknownItem: return .zoneMissing
        case .changeTokenExpired: return .unknown("change token expired")
        case .serverRejected(let detail): return .unknown(detail)
        case .containerUnavailable: return .unknown("travel container unavailable")
        case .other(let detail): return .unknown(detail)
        }
    }

    private func setStatus(_ update: @MainActor @Sendable (TravelShareStatus) -> Void) async {
        let injected = config.status
        await MainActor.run {
            update(injected ?? TravelShareStatus.shared)
        }
    }

    // MARK: - Family 四欄（MainActor）

    @MainActor
    private static func readClaim(container: ModelContainer) -> TravelShareFamilyClaim {
        let context = container.mainContext
        guard let family = try? context.fetch(FetchDescriptor<Family>()).first else {
            return TravelShareFamilyClaim()
        }
        return TravelShareFamilyClaim(
            url: family.travelShareURL,
            updatedAt: family.travelShareUpdatedAt,
            generation: family.travelShareGeneration,
            ownerRecordName: family.travelOwnerRecordName
        )
    }

    @MainActor
    private static func writeClaim(container: ModelContainer, _ claim: TravelShareFamilyClaim) throws {
        let context = container.mainContext
        guard let family = try context.fetch(FetchDescriptor<Family>()).first else { return }
        family.travelShareURL = claim.url
        family.travelShareUpdatedAt = claim.updatedAt
        family.travelShareGeneration = claim.generation
        family.travelOwnerRecordName = claim.ownerRecordName
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}
