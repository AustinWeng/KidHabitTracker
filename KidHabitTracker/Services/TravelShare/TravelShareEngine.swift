import Foundation
import SwiftData

// MARK: - 旅行回憶家庭共享：同步引擎（1.16 PR2，actor）
//
// 狀態機
//   disabled ──(開關開＋登入＋有代碼)──► idle ──syncNow──► syncing ──► idle
//                                          │                  │
//                                          │                  ├─► waitingForOwner（participant 還進不去）
//                                          │                  └─► error(TravelShareError)
//                                          └── setEnabled(false) ──► disabled
//
// 每輪（performCycle）：
//   1. 角色：state 沒有角色 → 讀 Family 四欄：沒 URL → 我當 owner 候選
//      （建 zone＋share → 寫 Family → CloudKitSyncService.syncAndWait 走 conditional
//      save → 再讀 Family：URL 還是我的＝owner；不是＝落選，刪自己的 zone 改走
//      participant）；有 URL → owner 是我就重開 zone，不是我就 shareMetadata→accept。
//      已有角色 → 對照 Family（被別台贏／owner 換人 → 重建角色）。
//   2. pull：databaseChanges（zone 被刪→接手／重建）→ zoneChanges（排除 asset）→
//      TravelShareDiff.pullPlan → ModelActor.apply → token／stamps 更新。
//   3. push：本機快照 vs pushedStamps → 先 delete 再 upsert（分批、照片帶 asset）；
//      serverRecordChanged 以 updatedAt 仲裁；quotaExceeded 停止自動重試。
//   4. asset：pendingAssetDownloads 分批抓（Wi-Fi 政策交給 CKOperation
//      allowsCellularAccess）；失敗不算錯誤、留到下輪。
// 節流：同 reason 60 秒內不重跑；localChange 改為 5 秒 debounce；manual／
// settingsChanged 不節流。同時只有一輪在跑，期間再來的要求掛 followUp。

/// 家庭快照同步（owner 選舉靠它裁決）——協定化讓測試注入假的。
protocol TravelShareFamilySyncing: Sendable {
    @MainActor func syncFamilyAndWait(container: ModelContainer) async
}

/// 正式：走 CloudKitSyncService 的 read-merge-write 並等它做完。
struct CloudKitTravelShareFamilySync: TravelShareFamilySyncing {
    @MainActor func syncFamilyAndWait(container: ModelContainer) async {
        let context = container.mainContext
        guard let family = try? context.fetch(FetchDescriptor<Family>()).first else { return }
        let profiles = (try? context.fetch(FetchDescriptor<UserProfile>())) ?? []
        await CloudKitSyncService.shared.syncAndWait(family: family, profiles: profiles, context: context)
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

    private let config: Configuration
    private var container: ModelContainer?
    private var modelActor: TravelShareModelActor?
    private var resolvedGateway: (any TravelShareGateway)?
    private var cachedUserRecordName: String?

    private var inFlight = false
    private var followUp = false
    private var lastRun: [TravelShareSyncReason: Date] = [:]
    private var debounceTask: Task<Void, Never>?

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

    /// UI／服務層接線用：開關開＋已登入 iCloud 才叫引擎，不阻塞呼叫端。
    /// 單元測試與模擬器（沒有 iCloud 帳號）在這裡就被擋掉。
    nonisolated static func poke(_ reason: TravelShareSyncReason) {
        guard TravelShareSettings.isEnabled, CloudKitSyncService.isICloudSignedIn else { return }
        Task { await TravelShareEngine.shared.syncNow(reason: reason) }
    }

    // MARK: - 契約 API

    func syncNow(reason: TravelShareSyncReason) async {
        switch reason {
        case .localChange:
            // debounce：5 秒內的連續存檔只跑一輪。
            debounceTask?.cancel()
            let delay = config.localChangeDebounce
            debounceTask = Task { [weak self] in
                if delay > 0 {
                    try? await Task.sleep(for: .seconds(delay))
                }
                guard !Task.isCancelled else { return }
                await self?.runCycle(reason: .localChange)
            }
            if delay <= 0 {
                // 測試用零 debounce：等這一輪跑完再回來。
                await debounceTask?.value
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
    /// 呼叫端阻止本機刪除並提示）；participant 只清 state。成功後 state 歸零。
    func wipeSharedZoneIfOwner() async throws {
        debounceTask?.cancel()
        debounceTask = nil
        let code = config.familyCode()
        let state = config.stateStore.load(familyCode: code)
        if state.role == .owner, let zoneID = state.zoneID {
            guard let gateway = resolveGateway() else { throw TravelShareError.notSignedIn }
            do {
                try await gateway.deleteZone(scope: .privateDB, zoneID: zoneID)
            } catch let gatewayError as TravelShareGatewayError {
                throw Self.map(gatewayError, role: .owner)
            }
        }
        await resetState()
    }

    /// 換家庭代碼／刪除所有資料：state 作廢，本機旅行下次以新增推進新家庭的 zone。
    func resetState() async {
        debounceTask?.cancel()
        debounceTask = nil
        lastRun = [:]
        config.stateStore.removeAll()
        await setStatus {
            $0.role = .none
            $0.phase = TravelShareSettings.isEnabled ? .idle : .disabled
            $0.participantCount = 0
            $0.pendingUploadCount = 0
            $0.pendingDownloadCount = 0
            $0.lastSyncAt = nil
        }
    }

    // MARK: - 一輪

    private func runCycle(reason: TravelShareSyncReason) async {
        if inFlight {
            followUp = true
            return
        }
        inFlight = true
        defer { inFlight = false }
        repeat {
            followUp = false
            lastRun[reason] = Date()
            await performCycle(reason: reason)
        } while followUp
    }

    private func performCycle(reason: TravelShareSyncReason) async {
        guard let container, let modelActor else { return }
        let code = config.familyCode()
        guard TravelShareSettings.isEnabled, !code.isEmpty, config.isAvailable() else {
            await setStatus { $0.phase = .disabled }
            return
        }
        guard let gateway = resolveGateway() else {
            await setStatus { $0.phase = .disabled }
            return
        }
        var state = config.stateStore.load(familyCode: code)
        if state.haltedByQuota && reason != .manual && reason != .settingsChanged {
            // 配額不足：不自動重試，等使用者清理後手動／切開關。
            return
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

            // 1. 角色
            let established = try await ensureRole(code: code, state: &state, gateway: gateway, container: container)
            try? config.stateStore.save(state, familyCode: code)
            guard established, let zoneID = state.zoneID else {
                await setStatus { [role = state.role] in
                    $0.role = role
                    $0.phase = .waitingForOwner
                }
                return
            }
            let scope: TravelShareScope = state.role == .owner ? .privateDB : .sharedDB
            await setStatus { [role = state.role] in $0.role = role }

            // 2. pull（zone 不見了 → 接手／重建，這輪先結束）
            do {
                sawNewerSchema = try await pull(
                    code: code, state: &state, gateway: gateway, scope: scope, zoneID: zoneID, modelActor: modelActor
                ) || sawNewerSchema
            } catch TravelShareGatewayError.zoneNotFound {
                try? config.stateStore.save(state, familyCode: code)
                let recovered = try await handleZoneGone(code: code, state: &state, gateway: gateway, container: container)
                try? config.stateStore.save(state, familyCode: code)
                await setStatus { [role = state.role] in
                    $0.role = role
                    $0.phase = recovered ? .idle : .waitingForOwner
                }
                if recovered { followUp = true }
                return
            }
            try? config.stateStore.save(state, familyCode: code)

            // 3. push
            sawNewerSchema = try await push(
                code: code, state: &state, gateway: gateway, scope: scope, zoneID: zoneID, modelActor: modelActor
            ) || sawNewerSchema
            try? config.stateStore.save(state, familyCode: code)

            // 4. asset（不算失敗）
            await downloadAssets(code: code, state: &state, gateway: gateway, scope: scope, zoneID: zoneID, modelActor: modelActor)
            try? config.stateStore.save(state, familyCode: code)

            let downloads = state.pendingAssetDownloads.count
            await setStatus { [role = state.role] in
                $0.role = role
                $0.phase = sawNewerSchema ? .error(.schemaNewer) : .idle
                $0.lastSyncAt = Date()
                $0.pendingUploadCount = 0
                $0.pendingDownloadCount = downloads
            }
        } catch let gatewayError as TravelShareGatewayError {
            if case .quotaExceeded = gatewayError { state.haltedByQuota = true }
            try? config.stateStore.save(state, familyCode: code)
            let error = Self.map(gatewayError, role: state.role)
            await setStatus { [role = state.role] in
                $0.role = role
                $0.phase = .error(error)
            }
        } catch {
            try? config.stateStore.save(state, familyCode: code)
            let message = error.localizedDescription
            await setStatus { [role = state.role] in
                $0.role = role
                $0.phase = .error(.unknown(message))
            }
        }
    }

    // MARK: - 角色

    /// 回傳 true = 角色就緒（state.zoneID 可用）；false = 等下輪（waitingForOwner）。
    private func ensureRole(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway, container: ModelContainer
    ) async throws -> Bool {
        let me = try await userRecordName(gateway)
        let claim = await Self.readClaim(container: container)

        switch state.role {
        case .owner:
            if let url = claim.url, url == state.shareURL, claim.ownerRecordName == me, state.zoneID != nil {
                return true
            }
            // 被別台贏了／Family 的共享換人：刪自己的 zone，重建角色。
            if let zoneID = state.zoneID {
                try? await gateway.deleteZone(scope: .privateDB, zoneID: zoneID)
            }
            state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
        case .participant:
            if let url = claim.url, url == state.shareURL, state.zoneID != nil {
                return true
            }
            state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
        case .none:
            break
        }

        guard let url = claim.url, !url.isEmpty else {
            // 沒有任何裝置建過共享 → 我當候選 owner（generation 0）。
            return try await elect(generation: 0, code: code, state: &state, gateway: gateway, me: me, container: container)
        }
        if claim.ownerRecordName == me {
            // 我就是 owner（同 Apple ID 的另一台、重裝、或 zone 曾被清掉）：重開 zone。
            let (zoneID, shareURL) = try await gateway.ensureZoneAndShare(zoneName: TravelShareContainer.zoneName(familyCode: code))
            if shareURL != url {
                // zone 重建過、URL 變了：generation+1 讓 participant 重新加入。
                try await Self.writeClaim(
                    container: container,
                    TravelShareFamilyClaim(url: shareURL, updatedAt: Date(), generation: (claim.generation ?? 0) + 1, ownerRecordName: me)
                )
                await config.familySync.syncFamilyAndWait(container: container)
            }
            state.resetForNewZone(role: .owner, zoneID: zoneID, shareURL: shareURL)
            return true
        }
        return try await join(url: url, code: code, state: &state, gateway: gateway, me: me, container: container)
    }

    /// owner 選舉：建 zone＋share → 寫 Family → 家庭快照 conditional save → 再讀。
    private func elect(
        generation: Int, code: String, state: inout TravelShareState,
        gateway: any TravelShareGateway, me: String, container: ModelContainer
    ) async throws -> Bool {
        let zoneName = TravelShareContainer.zoneName(familyCode: code)
        let (zoneID, url) = try await gateway.ensureZoneAndShare(zoneName: zoneName)
        try await Self.writeClaim(
            container: container,
            TravelShareFamilyClaim(url: url, updatedAt: Date(), generation: generation, ownerRecordName: me)
        )
        await config.familySync.syncFamilyAndWait(container: container)
        let after = await Self.readClaim(container: container)
        if after.url == url, after.ownerRecordName == me {
            state.resetForNewZone(role: .owner, zoneID: zoneID, shareURL: url)
            return true
        }
        // 落選：刪自己的 zone、改走 participant（贏家的 URL）。
        try? await gateway.deleteZone(scope: .privateDB, zoneID: zoneID)
        guard let winnerURL = after.url, !winnerURL.isEmpty else { return false }
        if after.ownerRecordName == me {
            // 同 Apple ID 的另一台先建好了：用它的 zone。
            let (existingZone, existingURL) = try await gateway.ensureZoneAndShare(zoneName: zoneName)
            state.resetForNewZone(role: .owner, zoneID: existingZone, shareURL: existingURL)
            return true
        }
        return try await join(url: winnerURL, code: code, state: &state, gateway: gateway, me: me, container: container)
    }

    /// participant 加入：shareMetadata → pending 則 accept → zoneID 存 state。
    private func join(
        url: String, code: String, state: inout TravelShareState,
        gateway: any TravelShareGateway, me: String, container: ModelContainer
    ) async throws -> Bool {
        do {
            let (status, zoneID) = try await gateway.fetchShareMetadata(url: url)
            switch status {
            case .pending:
                try await gateway.acceptShare(url: url)
            case .accepted:
                break
            case .removed, .unknown:
                return false   // owner 移除了我／狀態不明 → 等下輪
            }
            state.resetForNewZone(role: .participant, zoneID: zoneID, shareURL: url)
            return true
        } catch TravelShareGatewayError.participantMayNeedVerification, TravelShareGatewayError.permissionFailure {
            return false   // 等 owner／系統驗證
        } catch TravelShareGatewayError.unknownItem {
            // share 不存在 → owner 消失 → 接手（generation+1）。
            let claim = await Self.readClaim(container: container)
            return try await elect(
                generation: (claim.generation ?? 0) + 1, code: code, state: &state,
                gateway: gateway, me: me, container: container
            )
        }
    }

    /// pull 發現 zone 不見了：owner → state 歸零（下輪依 Family 重開 zone、全部重推）；
    /// participant → 接手選舉。回傳 true = 已重建角色。
    private func handleZoneGone(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway, container: ModelContainer
    ) async throws -> Bool {
        let me = try await userRecordName(gateway)
        switch state.role {
        case .owner, .none:
            state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
            return false
        case .participant:
            state.resetForNewZone(role: .none, zoneID: nil, shareURL: nil)
            let claim = await Self.readClaim(container: container)
            return try await elect(
                generation: (claim.generation ?? 0) + 1, code: code, state: &state,
                gateway: gateway, me: me, container: container
            )
        }
    }

    // MARK: - pull

    /// 回傳「有沒有看到更新版 schema 的記錄」。
    private func pull(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway,
        scope: TravelShareScope, zoneID: TravelShareZoneID, modelActor: TravelShareModelActor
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

        var changes: TravelShareZoneChanges
        do {
            changes = try await gateway.zoneChanges(
                scope: scope, zoneID: zoneID, since: state.zoneChangeToken,
                desiredKeys: TravelShareCodec.desiredKeysWithoutAsset
            )
        } catch TravelShareGatewayError.changeTokenExpired {
            state.zoneChangeToken = nil
            changes = try await gateway.zoneChanges(
                scope: scope, zoneID: zoneID, since: nil,
                desiredKeys: TravelShareCodec.desiredKeysWithoutAsset
            )
        }
        let local = try await modelActor.snapshot(familyCode: code)
        let plan = TravelShareDiff.pullPlan(local: local, remote: changes.records, deletions: changes.deletions)
        let result = try await modelActor.apply(plan)
        for id in result.deletedIDs { state.markDeleted(id: id) }
        let applied = Set(result.upsertedIDs)
        for record in plan.upserts where applied.contains(record.id) {
            // 套用進本機的遠端記錄：stamp 對齊，之後本機沒改就不會回推。
            state.markPushed(id: record.id, type: record.recordType, updatedAt: record.updatedAt)
        }
        state.enqueueAssetDownloads(result.assetDownloads)
        TravelPhotoRemoval.evictThumbnails(result.evictedThumbnailKeys)
        state.zoneChangeToken = changes.token
        state.dbChangeToken = dbChanges.token
        return !plan.ignoredNewerSchema.isEmpty
    }

    // MARK: - push

    /// 回傳「有沒有遇到更新版 schema 的 server 記錄」。
    private func push(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway,
        scope: TravelShareScope, zoneID: TravelShareZoneID, modelActor: TravelShareModelActor
    ) async throws -> Bool {
        let local = try await modelActor.snapshot(familyCode: code)
        let plan = TravelShareDiff.pushPlan(local: local, state: state)
        for deletion in plan.deletes {
            state.pendingDeletes[deletion.id] = deletion.recordType
        }
        let total = plan.upserts.count
        await setStatus { $0.pendingUploadCount = total }
        var sawNewerSchema = false

        if !plan.deletes.isEmpty {
            let result = try await gateway.modify(
                scope: scope, zoneID: zoneID, saves: [], deletes: plan.deletes.map(\.id), overwrite: false
            )
            for id in result.deleted { state.markDeleted(id: id) }
            try Self.raiseFatal(result.failures)
            try? config.stateStore.save(state, familyCode: code)
        }

        var done = 0
        let staging = config.stateStore.assetsDirectory
        for batch in TravelShareDiff.batches(plan.upserts) {
            var dtos: [TravelShareRecordDTO] = []
            var staged: [URL] = []
            for record in batch {
                if case .photo(var photo) = record, photo.hasImage {
                    if let url = try await modelActor.stageAsset(photoID: photo.id, directory: staging) {
                        photo.assetFileURL = url
                        staged.append(url)
                    } else {
                        photo.hasImage = false   // 本機其實沒有 bytes：只推 metadata
                    }
                    dtos.append(.photo(photo))
                } else {
                    dtos.append(record)
                }
            }
            let result: TravelShareModifyResult
            do {
                result = try await gateway.modify(scope: scope, zoneID: zoneID, saves: dtos, deletes: [], overwrite: false)
            } catch {
                for url in staged { try? FileManager.default.removeItem(at: url) }
                throw error
            }
            for url in staged { try? FileManager.default.removeItem(at: url) }

            let byID = Dictionary(dtos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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
                    let applied = try await modelActor.apply(serverPlan)
                    TravelPhotoRemoval.evictThumbnails(applied.evictedThumbnailKeys)
                    state.enqueueAssetDownloads(applied.assetDownloads)
                    state.markPushed(id: id, type: server.recordType, updatedAt: server.updatedAt)
                case .overwriteServer:
                    var overwrite = localDTO
                    var stagedAgain: URL?
                    if case .photo(var photo) = localDTO, photo.hasImage {
                        if let url = try await modelActor.stageAsset(photoID: photo.id, directory: staging) {
                            photo.assetFileURL = url
                            stagedAgain = url
                        } else {
                            photo.hasImage = false
                        }
                        overwrite = .photo(photo)
                    }
                    let retry: TravelShareModifyResult
                    do {
                        retry = try await gateway.modify(scope: scope, zoneID: zoneID, saves: [overwrite], deletes: [], overwrite: true)
                    } catch {
                        if let stagedAgain { try? FileManager.default.removeItem(at: stagedAgain) }
                        throw error
                    }
                    if let stagedAgain { try? FileManager.default.removeItem(at: stagedAgain) }
                    if retry.saved.contains(id) {
                        state.markPushed(id: id, type: overwrite.recordType, updatedAt: overwrite.updatedAt)
                    }
                    try Self.raiseFatal(retry.failures)
                case .ignoreNewerSchema:
                    sawNewerSchema = true
                }
            }
            try Self.raiseFatal(result.failures)

            done += batch.count
            let progress = total > 0 ? Double(done) / Double(total) : nil
            let remaining = max(0, total - done)
            await setStatus {
                $0.phase = .syncing(progress: progress)
                $0.pendingUploadCount = remaining
            }
            try? config.stateStore.save(state, familyCode: code)
        }
        return sawNewerSchema
    }

    // MARK: - asset 下載

    private func downloadAssets(
        code: String, state: inout TravelShareState, gateway: any TravelShareGateway,
        scope: TravelShareScope, zoneID: TravelShareZoneID, modelActor: TravelShareModelActor
    ) async {
        guard !state.pendingAssetDownloads.isEmpty else { return }
        let allowsCellular = TravelShareSettings.allowsCellular
        let ids = state.pendingAssetDownloads
        let batchSize = 10
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[start..<min(start + batchSize, ids.count)])
            do {
                let urls = try await gateway.downloadAssets(scope: scope, zoneID: zoneID, ids: batch, allowsCellular: allowsCellular)
                for (id, url) in urls {
                    if let key = try? await modelActor.applyDownloadedAsset(photoID: id, fileURL: url) {
                        TravelPhotoRemoval.evictThumbnails([key])
                    }
                    state.pendingAssetDownloads.removeAll { $0 == id }
                }
                let remaining = state.pendingAssetDownloads.count
                await setStatus { $0.pendingDownloadCount = remaining }
                try? config.stateStore.save(state, familyCode: code)
            } catch {
                // 網路／只限 Wi-Fi／暫時性錯誤：留到下輪，不算同步失敗。
                break
            }
        }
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

    private func userRecordName(_ gateway: any TravelShareGateway) async throws -> String {
        if let cachedUserRecordName { return cachedUserRecordName }
        let name = try await gateway.userRecordName()
        cachedUserRecordName = name
        return name
    }

    private static func snapshot(of dto: TravelShareRecordDTO) -> TravelShareLocalSnapshot {
        switch dto {
        case .trip(let t): return TravelShareLocalSnapshot(trips: [t])
        case .place(let p): return TravelShareLocalSnapshot(places: [p])
        case .photo(let p): return TravelShareLocalSnapshot(photos: [p])
        }
    }

    /// 單筆失敗裡「整輪該停」的：配額、權限、未登入、網路、schema 未部署、zone 不見。
    /// 其餘（單筆 unknownItem 等）略過，下輪再試。
    private static func raiseFatal(_ failures: [String: TravelShareGatewayError]) throws {
        for failure in failures.values {
            switch failure {
            case .quotaExceeded, .permissionFailure, .notSignedIn, .network, .serverRejected, .zoneNotFound:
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
