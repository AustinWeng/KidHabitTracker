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
//
// WP3（同步安全稽核 travel A1–A14、mirror A1／A5／A10；FAMILY_DELETE_1.16_SPEC 第十六節）：
//   * Travel.store 退到記憶體模式（容器工廠 Fallback）→ 整個停手：不拉、不推、不刪 zone、
//     不重試待清單，狀態顯示 error(.travelStoreUnavailable)。
//   * 只推明確的刪除（本機刪除清單 TravelShareSettings.localDeletions＋pendingDeletes）；
//     「stamps 有、本機沒有」但不是使用者刪的 → 不推，stamp 拿掉、下輪全量重抓拉回。
//   * claim（Family 四欄，經鏡射與家庭快照 merge 而來）要先確認指的是「這個家庭代碼」的
//     共享區域才跟：別的代碼的 zone 不加入、不因它刪自己的 zone；同一個 Apple ID 的 claim
//     絕不刪 zone（同一個私有庫）。只有這個家庭的 zone 由另一個 Apple ID 擁有、share 也在，
//     才算選舉落選。
//   * 只有建立家庭的 Apple ID 能建共享區域（elect／接手），公開庫 _icloud 是 Write 或
//     Create 都一樣：照片固定存在建立者的 iCloud。
//   * 使用者在「設定」App 刪了 zone（userDeletedZone／purged）→ 不自動重建，等使用者按
//     「重新同步」或重新打開共享開關。
//   * state 記著寫它的帳號；換了 Apple ID 整份作廢後才可能刪 zone。
//   * 待清單（pendingZoneWipes）重試前確認代碼不是目前在用的、share URL 與帳號仍相同。
//   * 本機沒有 bytes 的照片不推；雲端缺照片、本機有 → 補傳 asset。
//   * 只推目前家庭的旅行（familyId 屬於這台的 Family；別的家庭的旅行留在本機不上傳）。

/// 家庭快照同步（owner 選舉靠它裁決）——協定化讓測試注入假的。
/// 回傳 true = 這一輪真的把 merged 快照上傳成功（conditional save 過了）。
protocol TravelShareFamilySyncing: Sendable {
    @MainActor func syncFamilyAndWait(container: ModelContainer) async -> Bool
}

/// 正式：走 CloudKitSyncService 的 read-merge-write 並等它做完。
struct CloudKitTravelShareFamilySync: TravelShareFamilySyncing {
    @MainActor func syncFamilyAndWait(container: ModelContainer) async -> Bool {
        let context = container.mainContext
        guard let family = try? context.fetch(FetchDescriptor<Family>()).primary else { return false }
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

/// WP3（稽核 travel A6）：這台的 Apple ID 能不能建共享區域（當 owner）。
/// 以前任何 Apple ID 都能當選：公開庫 _icloud＝Create 時非建立者的家庭快照上傳一定失敗，
/// 實際上只有建立者當得上；改成 Write 後成員也能當選，全家的照片改存在成員的 iCloud，
/// 成員離開或建立者刪除整個家庭時都刪不到。現在明文規定：只有建立家庭的 Apple ID
///（WP1 釘住的建立者，同一個 Apple ID 的每台裝置都算）能建 zone 或接手，兩種權限下一樣。
enum TravelShareOwnerEligibility: Sendable, Equatable {
    case eligible
    /// 釘住的建立者是別的 Apple ID：只能加入，不建 zone。
    case notCreator
    /// 還確認不了（離線、未登入、還沒釘）：這輪先不建，下輪再看。
    case unknown

    init(_ relation: AppleIDRelation) {
        switch relation {
        case .sameAsCreator: self = .eligible
        case .differentFromCreator: self = .notCreator
        case .unknown: self = .unknown
        }
    }
}

/// WP3（稽核 travel A1／mirror A1／A10）：容器裡的 Travel store 是不是磁碟上的檔。
enum TravelStoreHealth: Sendable, Equatable {
    case persistent
    /// 容器工廠 Fallback：Travel.store 開不起來、改用記憶體（本次啟動看起來全空）。
    case inMemory
    /// 容器裡找不到名為 Travel 的 configuration（版圖不對）。
    case missing

    static func of(_ container: ModelContainer) -> TravelStoreHealth {
        guard let travel = LegacyTravelMigration.travelConfiguration(in: container) else { return .missing }
        return travel.isStoredInMemoryOnly ? .inMemory : .persistent
    }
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
        /// WP3（稽核 A6）：這個家庭代碼下，這台的 Apple ID 能不能建共享區域。測試預設可以；
        /// 正式版比對 WP1 釘住的建立者（CloudKitSyncService.creatorRelation）。
        var ownerEligibility: @Sendable (_ familyCode: String) async -> TravelShareOwnerEligibility = { _ in .eligible }
        /// WP3（稽核 A1）：Travel store 必須是磁碟上的檔才跑。只有用單一 in-memory
        /// configuration 當假容器的單元測試關掉它。
        var requiresPersistentTravelStore: Bool = true

        static func production() -> Configuration {
            Configuration(
                gateway: nil,
                familySync: CloudKitTravelShareFamilySync(),
                stateStore: .default(),
                status: nil,
                isAvailable: { TravelShareEnvironment.canUseCloudKit },
                familyCode: { UserDefaults.standard.string(forKey: "familyCode") ?? "" },
                throttleInterval: 60,
                localChangeDebounce: 5,
                ownerEligibility: { code in await TravelShareEngine.creatorEligibility(code: code) },
                requiresPersistentTravelStore: true
            )
        }
    }

    /// 正式版的 owner 資格：比對釘住的建立者（主容器的 user record，與 travel 容器的
    /// record name 不同，不能拿 travel 的 `me` 直接比）。
    @MainActor
    static func creatorEligibility(code: String) async -> TravelShareOwnerEligibility {
        TravelShareOwnerEligibility(await CloudKitSyncService.shared.creatorRelation(code: code))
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

    /// Family 上的 claim 指到哪裡（WP3）。
    private enum ClaimTarget: Equatable {
        /// 這個家庭代碼的共享區域（zone 名稱＝TravelShare-<目前代碼>）。
        case thisFamily
        /// 別的家庭代碼的共享區域：不加入、不因它刪自己的 zone。
        case otherFamily
        /// share 已不存在（unknownItem）。
        case shareMissing
        /// 查不到（離線等）：這輪不做任何會刪或換 zone 的決定。
        case undetermined
    }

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
    /// WP3：configure 時算一次（容器版圖不會變）。
    private var travelStoreHealth: TravelStoreHealth = .missing
    /// share URL → 它的 zone 名稱（URL 對應的 zone 不會變，快取安全）。
    private var shareZoneNames: [String: String] = [:]
    /// 使用者明確要求（重新打開共享開關）：可以重建被他在「設定」App 刪掉的 zone。
    private var userConsentedRecreate = false
    /// 這一輪 ensureZoneAndShare 可不可以重建 userDeletedZone（manual／使用者同意）。
    private var recreateUserDeletedZoneThisCycle = false

    init(configuration: Configuration = .production()) {
        self.config = configuration
    }

    // MARK: - 接線

    /// App 啟動（ContentView.onAppear）時給容器；冪等。
    func configure(container: ModelContainer) {
        if self.container !== container {
            self.container = container
            self.modelActor = TravelShareModelActor(modelContainer: container)
            self.travelStoreHealth = TravelStoreHealth.of(container)
        }
    }

    /// WP3（稽核 A1）：Travel.store 不是磁碟上的檔（Fallback 記憶體模式／版圖不對）→ 引擎停手。
    private var travelStoreBlocked: Bool {
        config.requiresPersistentTravelStore && travelStoreHealth != .persistent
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
            // 使用者親手打開：被他在「設定」App 刪掉的 zone 可以重建（WP3，稽核 A9）。
            userConsentedRecreate = true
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
            // WP3（稽核 A12）：state 是另一個 Apple ID 寫的（兩次啟動之間換了帳號）→ 那個 zone 在
            // 原帳號的私有庫，這個帳號名下同名的 zone 不是它，不刪。查不到帳號（離線）就照常嘗試，
            // 刪 zone 本身也會失敗、交給呼叫端重試。
            var accountChanged = false
            if let owner = state.userRecordName, let gateway = resolveGateway(),
               let me = try? await gateway.userRecordName(), me != owner {
                accountChanged = true
            }
            if !accountChanged {
                do {
                    try await deleteOwnedZone(zoneID)
                } catch {
                    if deferOnFailure {
                        TravelShareSettings.enqueuePendingZoneWipe(.init(
                            familyCode: code, zoneID: zoneID,
                            shareURL: state.shareURL, userRecordName: state.userRecordName
                        ))
                    }
                    throw error
                }
            }
        }
        TravelShareSettings.removePendingZoneWipe(familyCode: code)
        await resetState()
    }

    /// 待清單重試：每筆各試一次，成功（含 zone 已不在）才移除；gateway 不可用（模擬器／
    /// 容器不可用／未登入）或還是失敗就留著下次。不碰 state 檔，與同步輪互不影響。
    ///
    /// WP3（稽核 travel A2／mirror A5）：zoneID 由代碼決定，同一個 Apple ID 重新加入同一個代碼
    /// 後建出來的 zone 與當初那個 zoneID 一模一樣——只憑 zoneID 會刪掉正在用的 zone。
    ///   1. 項目的代碼就是這台現在用的代碼（重新加入了）→ 刪除承諾已過時，移出、不刪。
    ///   2. 記了 Apple ID、目前帳號不同 → 同名 zone 是別的帳號的，不刪（留著等切回原帳號）。
    ///   3. 記了 share URL → 先讀這個 zone 目前的 share：不在或 URL 不同（已是重建後的新 zone）
    ///      → 移出、不刪；相同才刪。
    /// Travel.store 退到記憶體模式（或還沒接上容器）的這次啟動不重試（稽核 travel A1 修法 (1)）。
    func retryPendingZoneWipes() async {
        let pending = TravelShareSettings.pendingZoneWipes
        guard !pending.isEmpty, container != nil, !travelStoreBlocked else { return }
        guard let gateway = resolveGateway() else { return }
        let currentCode = config.familyCode()
        var me: String?
        for entry in pending {
            if !currentCode.isEmpty, entry.familyCode == currentCode {
                TravelShareSettings.removePendingZoneWipe(familyCode: entry.familyCode)
                continue
            }
            do {
                if let expectedOwner = entry.userRecordName {
                    if me == nil { me = try await gateway.userRecordName() }
                    guard me == expectedOwner else { continue }
                }
                if let expectedURL = entry.shareURL {
                    let current = try await gateway.currentShareURL(zoneName: entry.zoneID.zoneName)
                    guard current == expectedURL else {
                        TravelShareSettings.removePendingZoneWipe(familyCode: entry.familyCode)
                        continue
                    }
                }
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

    /// 換家庭代碼／刪除所有資料：state 作廢，本機旅行下次以新增推進新家庭的 zone
    ///（只推屬於目前家庭的旅行，見 TravelShareModelActor.snapshot 的 foreignIDs）。
    /// in-flight 那輪在下一個寫入點放棄（epoch）。本機刪除清單屬於舊家庭，一起清。
    func resetState() async {
        epoch += 1
        debounceTask?.cancel()
        debounceTask = nil
        lastRun = [:]
        cachedUserRecordName = nil
        shareZoneNames = [:]
        userConsentedRecreate = false
        config.stateStore.removeAll()
        TravelShareSettings.clearLocalDeletions()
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
        // WP3（稽核 travel A1／mirror A1）：Travel.store 退到記憶體模式——本機旅行看起來全空，
        // 以前這裡照跑，push 把「stamps 有、本機沒有」全部推成刪除，全家的共享區域被刪光。
        // 現在連 gateway 都不建：不拉、不推、不刪 zone。
        guard !travelStoreBlocked else {
            await setStatus { $0.phase = .error(.travelStoreUnavailable) }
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
        recreateUserDeletedZoneThisCycle = false
        defer { recreateUserDeletedZoneThisCycle = false }
        do {
            guard try await gateway.accountAvailable() else { throw TravelShareGatewayError.notSignedIn }

            // 0. 帳號：換了 iCloud 帳號 → 舊 state（角色／zone／stamps）全部作廢。
            // WP3（稽核 A12）：寫這份 state 的帳號記在檔裡（以前只記在記憶體，兩次啟動之間換帳號
            // 偵測不到，舊的 owner state 會對新帳號同名的 zone 下 deleteZone）。
            let me = try await gateway.userRecordName()
            let stateOwner = state.userRecordName
            if (stateOwner != nil && stateOwner != me) || (cachedUserRecordName != nil && cachedUserRecordName != me) {
                config.stateStore.removeAll()
                state = TravelShareState()
                state.lastRunAt = Date()
            }
            cachedUserRecordName = me
            state.userRecordName = me

            // WP3（稽核 A9）：zone 被使用者在「設定」App 刪掉——使用者按「重新同步」或重新打開
            // 共享開關才重建；其他觸發（回前景、開旅行頁、存檔）一律停在說明。
            if state.userDeletedZone {
                guard reason == .manual || userConsentedRecreate else {
                    await setStatus {
                        $0.role = .none
                        $0.phase = .error(.zoneDeletedByUser)
                    }
                    return true
                }
                state.userDeletedZone = false
                recreateUserDeletedZoneThisCycle = true
            }
            // 還沒偵測到就按「重新同步」也不算同意：先撞到 userDeletedZone、顯示說明，使用者
            // 看過說明再按一次才重建（Apple 對 userDeletedZone 的指引：先問使用者）。
            userConsentedRecreate = false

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
            } catch TravelShareGatewayError.userDeletedZone where state.role == .owner {
                // WP3（稽核 A9）：使用者刪了自己名下的 zone——不重建、不重傳，等使用者決定。
                Self.markUserDeletedZone(&state)
                try saveState(state, code: code, epoch: myEpoch)
                await setStatus {
                    $0.role = .none
                    $0.phase = .error(.zoneDeletedByUser)
                }
                return true
            } catch let gone as TravelShareGatewayError where gone == .zoneNotFound || gone == .userDeletedZone {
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
        } catch TravelShareGatewayError.userDeletedZone where state.role != .participant {
            // WP3（稽核 A9）：重開 zone 時才發現被使用者刪了（ensureZoneAndShare 沒有同意不重建）。
            Self.markUserDeletedZone(&state)
            try? saveState(state, code: code, epoch: myEpoch)
            await setStatus {
                $0.role = .none
                $0.phase = .error(.zoneDeletedByUser)
            }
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
            // Family 的 claim 和我記得的不一樣。以前一律「刪自己的 zone、重建角色」——claim 放在
            // 鏡射的 Family 上，同一個 Apple ID 另一台（別的家庭代碼）寫的、或 merge 進來別的家庭
            // 的 claim 都會觸發，刪掉的是全家正在用的 zone，兩台還會互刪（稽核 travel A3／A4）。
            // WP3：先確認 claim 指的是不是這個家庭的共享區域，只有真的落選才刪。
            guard let zoneID = state.zoneID else {
                state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
                break
            }
            guard let url = claim.url, !url.isEmpty else {
                // 沒有 claim（被別台清掉；家庭快照 merge 會從公開記錄補回）：照常當 owner。
                return .ready
            }
            if claim.ownerRecordName == me {
                // 同一個 Apple ID：同一個私有庫——絕不刪 zone。
                if (try? await gateway.currentShareURL(zoneName: zoneID.zoneName)) == url {
                    // 同一個 zone 的 share 被另一台重建過、URL 換成它的：zone 可能整個重建過，
                    // 舊 stamps 不可信（全量重抓會把「stamps 有、雲端沒有」當遠端刪除）→ 當新 zone 對齊。
                    state.resetForNewZone(role: .owner, zoneID: zoneID, shareURL: url)
                    return .ready
                }
                switch await claimTarget(url: url, code: code, gateway: gateway) {
                case .thisFamily:
                    // 這個家庭的 zone、URL 卻不是現在的 share：走下面「owner 是我」重開並對齊。
                    state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
                case .otherFamily, .undetermined:
                    return .ready
                case .shareMissing:
                    return try await redeclare(state: state, claim: claim, code: code, me: me, container: container, epoch: epoch)
                }
            } else {
                switch await claimTarget(url: url, code: code, gateway: gateway) {
                case .thisFamily:
                    // 這個家庭的 zone 由另一個 Apple ID 擁有、share 也在：選舉真的落選了。
                    try checkCurrent(epoch, code: code)
                    try? await gateway.deleteZone(scope: .privateDB, zoneID: zoneID)
                    state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
                case .otherFamily, .undetermined:
                    // 別的家庭代碼的 zone（或查不到）：不跟、不刪。
                    return .ready
                case .shareMissing:
                    // claim 指到已經不存在的共享：我的才是活的，重新宣告讓全家找得到。
                    return try await redeclare(state: state, claim: claim, code: code, me: me, container: container, epoch: epoch)
                }
            }
        case .participant:
            if state.removedByOwner {
                // 被 owner 移出：同一個 share 不再自動加入；Family 的 URL 換了（owner 重建、
                // 或使用者重新輸入家庭代碼後 resetState）才重走 join——WP3：新 URL 要是這個家庭的。
                if claim.url == state.shareURL { return .removed }
                if let url = claim.url, !url.isEmpty,
                   await claimTarget(url: url, code: code, gateway: gateway) != .thisFamily {
                    return .removed
                }
                state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
            } else if let url = claim.url, url == state.shareURL, state.zoneID != nil {
                return .ready
            } else if state.zoneID != nil {
                // WP3：claim 不見了、指到別的家庭或已不存在的共享 → 留在目前的共享區域
                //（以前一律重設、stamps 清空、全部重傳；指到別的家庭時還會加入過去）。
                guard let url = claim.url, !url.isEmpty else { return .ready }
                guard await claimTarget(url: url, code: code, gateway: gateway) == .thisFamily else { return .ready }
                state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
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
            // WP3（稽核 A3）：claim 是我這個 Apple ID 的，但要確認是這個家庭代碼的 zone——同一個
            // Apple ID 的另一台在別的代碼當 owner 時，這個 Family（鏡射共用）上就是它的 claim。
            let myZone = TravelShareContainer.zoneName(familyCode: code)
            if (try? await gateway.currentShareURL(zoneName: myZone)) != url {
                switch await claimTarget(url: url, code: code, gateway: gateway) {
                case .thisFamily:
                    break
                case .otherFamily, .undetermined:
                    // 別的代碼的 claim：不搶、不建（兩台互相改寫 claim 會讓全家一直換 zone）。
                    return .waiting
                case .shareMissing:
                    // 我名下的共享已不在（zone 被刪過）：走選舉重建（generation+1、上傳成功才算數）。
                    return try await elect(
                        generation: (claim.generation ?? 0) + 1, code: code, state: &state,
                        gateway: gateway, me: me, container: container, epoch: epoch
                    )
                }
            }
            // 我就是 owner（同 Apple ID 的另一台、重裝、或 zone 曾被清掉）：重開 zone。
            // 待清單裡同代碼的舊項目作廢——否則回前景的重試會把這個 zone 刪掉（稽核 A2）。
            TravelShareSettings.removePendingZoneWipe(familyCode: code)
            try checkCurrent(epoch, code: code)
            let (zoneID, shareURL) = try await ensureZone(code: code, gateway: gateway)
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
        // WP3（稽核 A6）：只有建立家庭的 Apple ID 能建共享區域；其他人等建立者開啟共享後加入。
        guard await config.ownerEligibility(code) == .eligible else { return .waiting }
        try checkCurrent(epoch, code: code)
        let before = await Self.readClaim(container: container)
        // 待清單裡同代碼的舊項目作廢（同名 zone 就要重建了，稽核 A2）。
        TravelShareSettings.removePendingZoneWipe(familyCode: code)
        try checkCurrent(epoch, code: code)
        let (zoneID, url) = try await ensureZone(code: code, gateway: gateway)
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
        // WP3（稽核 A4）：贏家的 claim 要是這個家庭代碼的 zone（merge 進來的別家 claim 不算數）。
        guard await claimTarget(url: winnerURL, code: code, gateway: gateway) == .thisFamily else { return .waiting }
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
            shareZoneNames[url] = zoneID.zoneName
            // WP3（稽核 A4）：claim 指到別的家庭代碼的共享區域（加入別的家庭時 merge 進來的舊 claim、
            // 同 Apple ID 另一台寫的）→ 不 accept、不加入、不把這個家庭的旅行推過去。
            guard zoneID.zoneName == TravelShareContainer.zoneName(familyCode: code) else { return .waiting }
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
        if scope == .privateDB, dbChanges.purgedZones.contains(zoneID) {
            // WP3（稽核 A9）：使用者在「設定」App 清掉了這個 App 的 iCloud 資料。
            throw TravelShareGatewayError.userDeletedZone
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
            // WP3（稽核 A14）：解不開／這輪沒抓成的記錄還在伺服器上，不算刪除。
            deletions += TravelShareDiff.fullFetchDeletions(
                state: state, remote: changes.records,
                stillPresent: Set(changes.undecodableIDs + changes.unavailableIDs)
            )
        }
        let local = try await modelActor.snapshot(familyCode: code)
        let plan = TravelShareDiff.pullPlan(
            local: local, remote: changes.records, deletions: deletions,
            pendingLocalDeletions: Set(TravelShareSettings.localDeletions.keys)
        )
        try checkCurrent(epoch, code: code)
        let result = try await modelActor.apply(plan)
        for id in result.deletedIDs { state.markDeleted(id: id) }
        // WP3：遠端刪旅程時本機 cascade 掉的地點／照片也對齊（雲端的 deleteSelf 參照已經刪了
        // 它們）。以前 stamp 留著，下一步 push 會把它們推論成「本機刪了」再送一次刪除。
        for uuid in result.deletedUUIDs { state.markDeleted(id: uuid.uuidString) }
        // 遠端已經刪掉的，本機刪除清單不用再推。
        TravelShareSettings.removeLocalDeletions(ids: plan.deletes.map(\.id))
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
        for id in plan.assetReuploads {
            // WP3（稽核 A7）：雲端這張沒有照片、這台有 → 拿掉 stamp，push 以第一次推帶 asset 補上。
            state.pushedStamps.removeValue(forKey: id)
        }
        // change tag 全部存下（本機較新的那些下輪帶 tag 推，沒人動過就不會衝突）。
        state.setSystemFields(changes.systemFields)
        state.enqueueAssetDownloads(result.assetDownloads)
        TravelPhotoRemoval.evictThumbnails(result.evictedThumbnailKeys)
        // WP3（稽核 A14）：有記錄這輪沒抓成 → 兩個 token 都不前進，下輪重抓同一段變更
        //（連續 3 輪都有才照樣前進：永久失敗的單筆不該讓之後每一輪都重抓整段）。
        if changes.unavailableIDs.isEmpty || state.tokenHoldRounds >= Self.maxTokenHoldRounds {
            state.zoneChangeToken = changes.token
            state.dbChangeToken = dbChanges.token
            state.tokenHoldRounds = 0
        } else {
            state.tokenHoldRounds += 1
        }
        return !plan.ignoredNewerSchema.isEmpty
    }

    // MARK: - push

    private func push(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway,
        scope: TravelShareScope, zoneID: TravelShareZoneID, modelActor: TravelShareModelActor, epoch: Int
    ) async throws -> PushOutcome {
        var outcome = PushOutcome()
        let local = try await modelActor.snapshot(familyCode: code)
        let plan = TravelShareDiff.pushPlan(
            local: local, state: state,
            localDeletions: TravelShareSettings.localDeletions.mapValues(\.recordType)
        )
        TravelShareSettings.removeLocalDeletions(ids: plan.staleLocalDeletions)
        if !plan.unexplainedMissing.isEmpty {
            // WP3（稽核 travel A1）：本機少了東西、卻不是使用者刪的（Travel.store 被換成空檔、
            // 孤兒地點／照片…）。不推刪除——stamp 拿掉、下一輪全量重抓，把雲端版本拉回本機。
            try checkCurrent(epoch, code: code)
            for id in plan.unexplainedMissing { state.markDeleted(id: id) }
            state.zoneChangeToken = nil
            print("[TravelShare] \(plan.unexplainedMissing.count) records missing locally without a delete intent — refetching instead of deleting")
        }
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
            TravelShareSettings.removeLocalDeletions(ids: result.deleted)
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
                    if TravelShareDiff.needsAssetReupload(local: localDTO, remote: server) {
                        // WP3（稽核 A7）：採用雲端較新的 metadata，但雲端缺照片 → 下輪帶 asset 補上。
                        state.pushedStamps.removeValue(forKey: id)
                    }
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

    /// 有記錄沒抓成時最多連續幾輪不前進 token（稽核 A14）。
    static let maxTokenHoldRounds = 3

    /// ensureZoneAndShare（這輪是否可重建被使用者刪掉的 zone，見 recreateUserDeletedZoneThisCycle）。
    private func ensureZone(code: String, gateway: any TravelShareGateway) async throws -> (zoneID: TravelShareZoneID, shareURL: String) {
        try await gateway.ensureZoneAndShare(
            zoneName: TravelShareContainer.zoneName(familyCode: code),
            recreateIfUserDeleted: recreateUserDeletedZoneThisCycle
        )
    }

    /// WP3：claim 的 share URL 指到哪個家庭代碼的 zone（fetchShareMetadata 的 zoneName）。
    private func claimTarget(url: String, code: String, gateway: any TravelShareGateway) async -> ClaimTarget {
        let expected = TravelShareContainer.zoneName(familyCode: code)
        if let known = shareZoneNames[url] {
            return known == expected ? .thisFamily : .otherFamily
        }
        do {
            let (_, zoneID) = try await gateway.fetchShareMetadata(url: url)
            shareZoneNames[url] = zoneID.zoneName
            return zoneID.zoneName == expected ? .thisFamily : .otherFamily
        } catch TravelShareGatewayError.unknownItem {
            return .shareMissing
        } catch {
            return .undetermined
        }
    }

    /// 我是 owner、Family 上卻是一個已經不存在的共享：以 generation+1 重新宣告自己的 URL。
    private func redeclare(
        state: TravelShareState, claim: TravelShareFamilyClaim, code: String, me: String,
        container: ModelContainer, epoch: Int
    ) async throws -> RoleOutcome {
        try checkCurrent(epoch, code: code)
        try await Self.writeClaim(
            container: container,
            TravelShareFamilyClaim(
                url: state.shareURL, updatedAt: Date(), generation: (claim.generation ?? 0) + 1, ownerRecordName: me
            )
        )
        _ = await config.familySync.syncFamilyAndWait(container: container)
        try checkCurrent(epoch, code: code)
        return .ready
    }

    /// zone 被使用者在「設定」App 刪掉：角色歸零、記下旗標（等使用者按「重新同步」）。
    private static func markUserDeletedZone(_ state: inout TravelShareState) {
        state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
        state.userDeletedZone = true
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
            case .quotaExceeded, .permissionFailure, .notSignedIn, .network, .serverRejected, .zoneNotFound,
                 .userDeletedZone, .containerUnavailable:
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
        case .userDeletedZone: return role == .owner ? .zoneDeletedByUser : .zoneMissing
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
        guard let family = try? context.fetch(FetchDescriptor<Family>()).primary else {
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
        guard let family = try context.fetch(FetchDescriptor<Family>()).primary else { return }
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
