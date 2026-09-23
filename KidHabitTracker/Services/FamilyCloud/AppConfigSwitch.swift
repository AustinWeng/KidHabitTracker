import CloudKit
import Foundation
import StoreKit

// MARK: - 遠端開關（SYNC_1.17_SPEC.md §7）
//
// 三段式：
//
//   AppConfig（Austin 用 CloudKit Console 開發者模式設定）
//       │ 讀取 ＋ 三層驗證（§7.2）＋ 快取 1 小時
//       ▼
//   family-<code>.extSyncState = {on, generation}   ← 只有建立者寫，全家共同依據
//       │
//       ▼
//   effectiveOn（每台，純函式）
//
// 純邏輯（`verify`／`effectiveOn`）和讀取快取（`AppConfigReader`）分開：
// 前者好測、沒有副作用；後者是唯一碰 gateway 與 UserDefaults 的地方。
//
// **鐵則：開關關閉時行為和 1.16 完全相同。**
// 所以 `AppConfigReader` 刻意**沒有**被接到 `performSync` 上——同步路徑一次
// CloudKit 讀取都不會多，呼叫序列仍然是「讀標記 → 讀家庭 → 條件寫入」。
// 讀取時機（§7.3 的表格第 1 列）在第 6a 個 PR 接上：`KidHabitTrackerApp.init`（冷啟動）與
// 回前景（`scenePhase == .active`）呼叫 `CloudKitSyncService.refreshAppConfigIfStale()`，
// 快取 ≤ 1 小時就不讀。`effectiveOn` 只吃本機快取（不讀網路）。
//
// 建立者把 AppConfig 的值寫進 `extSyncState` 的判定是下面的 `creatorStateWrite`
// （同樣只吃快取，同步函式）；接線在 `CloudKitSyncService.noteFamilySyncGate`。

enum AppConfigSwitch {

    /// App 內寫死的 Austin userRecordName（§7.2 第 2 層）。
    /// 同一個 Apple ID 在 Development 與 Production 相同（規格附錄 B 第 6 件）。
    static let trustedOwnerRecordName = "_1095e3d78c9d7b880c11aa725ed5f173"

    /// §2.5：公開庫 AppConfig 型別的 recordName。搶名風險與退路見 §7.2 第 1 層。
    static let recordName = "appconfig-v1"

    /// §7.3：快取 ≤ 1 小時才算「新鮮」。
    static let freshness: TimeInterval = 3_600

    /// 這個 build（CFBundleVersion）。解析不出來 → 0 → 只要 minBuild > 0 就關閉（fail-closed）。
    static var currentBuild: Int64 {
        build(from: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }

    static func build(from raw: String?) -> Int64 {
        guard let raw, let value = Int64(raw.trimmingCharacters(in: .whitespaces)) else { return 0 }
        return value
    }

    // MARK: - 第 2、3 層驗證（純函式，§7.2）

    enum Verdict: Sendable, Equatable {
        /// 驗證通過：可以用來開，也可以用來關（kill switch）。
        case trusted
        /// creator／lastModifier 不是 Austin → **當作這筆記錄不存在**
        /// （不能拿來開，也不能拿來關），記診斷。
        case impostor(reason: String)
        /// creator 是 `__defaultOwner__` 但拿不到這台的 userRecordName，
        /// 或最後修改者欄位缺 → fail-closed，當作沒有可信的開關。
        case unverifiable

        var storageValue: String {
            switch self {
            case .trusted: return "trusted"
            case .impostor: return "impostor"
            case .unverifiable: return "unverifiable"
            }
        }

        var isTrusted: Bool { self == .trusted }
    }

    /// `creator` / `lastModifier` 傳**未解析**的值；`__defaultOwner__` 在這裡用
    /// `AppleIDRelation.resolvedName(_:currentUserName:)` 解析（和 `pinCreator` 同一套）。
    ///
    /// Austin 自己的裝置讀自己建的記錄時，伺服器回的就是 `__defaultOwner__`
    /// （規格 §7.2 第 2 層），所以這一步不能省。
    static func verify(
        creator: String?,
        lastModifier: String?,
        currentUserRecordName: String?,
        trustedOwner: String = trustedOwnerRecordName
    ) -> Verdict {
        guard let rawCreator = creator, !rawCreator.isEmpty else {
            return .impostor(reason: "AppConfig 沒有建立者欄位")
        }
        guard let resolvedCreator = AppleIDRelation.resolvedName(rawCreator, currentUserName: currentUserRecordName) else {
            // `__defaultOwner__` ＋ 拿不到自己的名字：無法判斷，fail-closed。
            return .unverifiable
        }
        guard resolvedCreator == trustedOwner else {
            return .impostor(reason: "建立者是 \(redacted(resolvedCreator))，不是寫死的擁有者")
        }
        guard let rawModifier = lastModifier, !rawModifier.isEmpty else {
            return .unverifiable
        }
        guard let resolvedModifier = AppleIDRelation.resolvedName(rawModifier, currentUserName: currentUserRecordName) else {
            return .unverifiable
        }
        guard resolvedModifier == trustedOwner else {
            return .impostor(reason: "最後修改者是 \(redacted(resolvedModifier))，不是寫死的擁有者")
        }
        return .trusted
    }

    /// 診斷字串不印完整的 userRecordName。
    static func redacted(_ name: String) -> String {
        name.count <= 10 ? name : String(name.prefix(10)) + "…"
    }

    // MARK: - effectiveOn（純函式，§7.3）

    /// 判斷順序（逐條對應規格 §7.3）：
    ///
    /// 1. `debugOverride` 有值 → 直接回它（限 `DebugSwitchOverride.isAvailable` 通過）
    /// 2. 驗證通過而且新鮮的 `memberSyncEnabled == 0` → false（kill switch，
    ///    任何一台讀到就立刻關，不等建立者）
    /// 3. `extSyncState?.on != true` → false（成員不因自己讀到 AppConfig=1 就自行開啟）
    /// 4. `thisBuild < minBuild` → false
    /// 5. 其餘 → true
    ///
    /// - Parameters:
    ///   - extSyncState: family-<code> 上的值，**全家共同依據**。
    ///   - verifiedConfig: **驗證通過**的 AppConfig；impostor 與 unverifiable 一律傳 nil。
    ///   - isFresh: 快取在 1 小時內。
    ///   - lastKnownMinBuild: 上一次驗證通過的 minBuild（可以過期）。從沒讀成功過 → nil。
    ///   - debugOverride: 本機除錯覆寫（§7.3 最後一列），只在閘門通過時才有值。
    ///
    /// 第 4 條的 `?? 0`（從沒讀成功過 AppConfig 時不檢查 minBuild）是一個**判讀**：
    /// `extSyncState.on == true` 只可能由一台「AppConfig 讀取新鮮且驗證通過」的建立者
    /// 寫出來，所以此時開啟至少經過一次完整驗證；加上 kill switch 的即時性，這個放寬
    /// 不會讓有 bug 的 build 失控。**要在 PR 說明裡標出來讓 Austin 確認。**
    static func effectiveOn(
        extSyncState: ExtSyncState?,
        verifiedConfig: AppConfigDTO?,
        isFresh: Bool,
        lastKnownMinBuild: Int64?,
        thisBuild: Int64,
        debugOverride: Bool?
    ) -> Bool {
        if let debugOverride { return debugOverride }
        if let verifiedConfig, verifiedConfig.memberSyncEnabled == false, isFresh { return false }
        guard extSyncState?.on == true else { return false }
        let minBuild = verifiedConfig?.minBuild ?? lastKnownMinBuild ?? 0
        if thisBuild < minBuild { return false }
        return true
    }

    // MARK: - §5.4 刪小孩的延遲時數（純函式；SYNC_PR6B_DESIGN.md §6.1、P5）

    /// 這一輪要用的 `heldChildDeletionHours`：
    ///
    ///     驗證通過的設定值（過期也可用——它不是開關）
    ///     ?? 最後一次驗證通過的值
    ///     ?? 24（規格 §2.5／§5.4 的預設）
    ///
    /// 記錄上**沒有這個欄位**的家庭走預設 24；明確設 0 才是立即發布；負值當 0。
    /// 同一輪固定；到期時間寫在 `HeldTombstone.heldUntil`，之後改時數不影響已經在延遲中的那幾筆。
    static func heldChildDeletionHours(cache: AppConfigCache?) -> Int64 {
        let configured = cache?.verifiedConfig?.heldChildDeletionHours
            ?? cache?.lastKnownHeldHours
            ?? HeldDeletionPolicy.defaultHours
        return max(configured, 0)
    }

    // MARK: - 建立者要不要改 extSyncState（純函式，§7.3；SYNC_PR6A_DESIGN.md §7.1 B）

    /// 建立者這一輪要寫進 `family-<code>.extSyncState` 的值。**nil ＝ 不必改**，沿用記錄上的值。
    ///
    /// 逐條對應規格 §7.3「建立者什麼時候改 extSyncState」：
    /// 1. 只有「快取新鮮**而且**驗證通過」的 AppConfig 才算數；讀取失敗或過期 → nil。
    /// 2. `thisBuild < minBuild`：這個 build 被擋掉了，不替全家開或關開關 → nil。
    /// 3. **記錄上還沒有 extSyncState、而 AppConfig 是關閉 → nil。** 這一條是鐵則的機器可驗證
    ///    形式：開關從沒開過的家庭，就算 Austin 的 AppConfig 記錄存在（預設 `memberSyncEnabled = 0`），
    ///    1.16 的寫入序列也一個位元都不多——`CloudKitSyncServiceBehaviourTests` 的四個 key 斷言靠它。
    /// 4. 其餘：`on` 或 `generation` 任一不同就寫。**關閉方向也要寫**——Austin 把開關關掉時
    ///    `effectiveOn` 已經是 false（kill switch），建立者走不到建立者路線，沒有這一條就再也
    ///    寫不出 `on = false`，成員也就不會照 extSyncState 停下來（§7.3「開啟變成關閉」）。
    ///
    /// 「換世代」在型別上綁在這個值上：`CreatorPublishContext.configGeneration` 只能從
    /// `syncStateToWrite?.generation` 推出，所以 rotate 一定伴隨新 generation 落地（F17）。
    static func creatorStateWrite(
        verifiedConfig: AppConfigDTO?,
        isFresh: Bool,
        current: ExtSyncState?,
        thisBuild: Int64,
        now: Date = .now
    ) -> ExtSyncState? {
        guard isFresh, let config = verifiedConfig else { return nil }
        guard thisBuild >= config.minBuild else { return nil }
        let desired = ExtSyncState(on: config.memberSyncEnabled, generation: config.generation, decidedAt: now)
        guard let current else {
            return desired.on ? desired : nil
        }
        guard current.on != desired.on || current.generation != desired.generation else { return nil }
        return desired
    }
}

// MARK: - 快取（§2.6 `AppConfigCache`，UserDefaults）

struct AppConfigCache: Codable, Sendable, Equatable {

    static let defaultsKey = "AppConfigCache"

    /// 快取格式版本。**2 ＝ 6b 之後**：`heldChildDeletionHours` 用 optional 區分「缺欄位」與「明確 0」。
    /// 舊檔（6a 開發版）沒有這個欄位（解回 nil），而且當時 DTO 的時數是非 optional、缺欄位被編成 0
    /// ——那個 0 一定是「缺欄位」（6b 之前 CloudKit 記錄根本沒有這個欄位），`load` 一次性把它修回 nil，
    /// 不然升級後第一小時（快取重讀前）延遲功能等於被關閉（P5，6b 驗收 B4）。
    static let currentVersion = 2
    var v: Int?

    /// **只有驗證通過時才放值**；impostor 與 unverifiable 都是 nil。
    var config: AppConfigDTO?
    /// trusted / impostor / unverifiable
    var verdict: String
    var fetchedAt: Date
    /// 最後一次驗證通過的 minBuild／generation，**過期也留著**（`effectiveOn` 第 4 條用）。
    var lastKnownMinBuild: Int64?
    var lastKnownGeneration: Int64?
    /// 最後一次驗證通過、而且記錄上真的有這個欄位的 `heldChildDeletionHours`（6b 設計 §6.1）。
    var lastKnownHeldHours: Int64?

    init(config: AppConfigDTO?, verdict: String, fetchedAt: Date,
         lastKnownMinBuild: Int64? = nil, lastKnownGeneration: Int64? = nil,
         lastKnownHeldHours: Int64? = nil) {
        self.v = Self.currentVersion
        self.config = config
        self.verdict = verdict
        self.fetchedAt = fetchedAt
        self.lastKnownMinBuild = lastKnownMinBuild
        self.lastKnownGeneration = lastKnownGeneration
        self.lastKnownHeldHours = lastKnownHeldHours
    }

    func isFresh(now: Date = .now, freshness: TimeInterval = AppConfigSwitch.freshness) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        return age >= 0 && age <= freshness
    }

    /// 驗證通過才拿得到設定值（`effectiveOn` 的 `verifiedConfig` 參數）。
    var verifiedConfig: AppConfigDTO? {
        verdict == AppConfigSwitch.Verdict.trusted.storageValue ? config : nil
    }

    /// 這是**純本機**的快取，不跨裝置、不上雲，所以用預設的日期策略
    /// （`timeIntervalSinceReferenceDate`，原樣還原），不是快照用的 ISO8601——
    /// ISO8601 會把時間截到秒，存回來的 `fetchedAt` 就不等於當初那一個 Date。
    ///
    /// 舊檔（`v == nil`，6a 開發版）的一次性修正見 `currentVersion` 的說明：當時的 0 一定是
    /// 「缺欄位」，改回 nil（有效值退回 24），下一次 `save` 就帶新版本、之後的 0 是真 0。
    static func load(from defaults: UserDefaults = .standard) -> AppConfigCache? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        guard var cache = try? JSONDecoder().decode(AppConfigCache.self, from: data) else { return nil }
        if cache.v == nil {
            if cache.config?.heldChildDeletionHours == 0 { cache.config?.heldChildDeletionHours = nil }
            if cache.lastKnownHeldHours == 0 { cache.lastKnownHeldHours = nil }
            cache.v = currentVersion
        }
        return cache
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}

// MARK: - 讀取（唯一碰 gateway 的地方）

/// §7.3 的讀取時機：冷啟動；回前景時快取超過 1 小時。
/// 呼叫端只有一個：`CloudKitSyncService.refreshAppConfigIfStale()`（App 冷啟動與回前景），
/// **同步路徑（`performSync`）不碰它**（見檔頭）。
@MainActor
final class AppConfigReader {

    private let gateway: FamilyCloudGateway
    private let defaults: UserDefaults

    private(set) var cached: AppConfigCache?

    init(gateway: FamilyCloudGateway, defaults: UserDefaults = .standard) {
        self.gateway = gateway
        self.defaults = defaults
        self.cached = AppConfigCache.load(from: defaults)
    }

    func refreshIfStale(now: Date = .now) async {
        if let cached, cached.isFresh(now: now) { return }
        await refresh(now: now)
    }

    /// 讀取失敗（離線）→ **不動快取**，沿用目前的值（可能已過期）。
    /// `unknownItem`（記錄不存在）與 `serverRejectedRequest`（Production schema 還沒部署）
    /// → 視為「沒有可信的開關」，快取成 unverifiable。**不當成關閉的證據**：
    /// 不能拿來關（kill switch 要 trusted 才算），也不能拿來開。
    func refresh(now: Date = .now) async {
        // 沒登入 iCloud 的裝置一律不碰 CloudKit（和所有同步入口同一道守門）。
        guard CloudKitSyncService.isICloudSignedIn else { return }
        do {
            let config = try await gateway.fetchAppConfig(name: AppConfigSwitch.recordName)
            let me = await gateway.currentUserRecordName()
            let verdict = AppConfigSwitch.verify(
                creator: config.creatorUserRecordName,
                lastModifier: config.lastModifiedUserRecordName,
                currentUserRecordName: me
            )
            if case .impostor(let reason) = verdict {
                print("[AppConfig] 驗證不通過，當作這筆記錄不存在：\(reason)")
            }
            store(config: verdict.isTrusted ? config : nil, verdict: verdict, now: now)
        } catch let error as FamilyCloudError {
            switch error.effectiveCode {
            case .some(.unknownItem), .some(.serverRejectedRequest):
                store(config: nil, verdict: .unverifiable, now: now)
            default:
                return   // 離線等暫時性失敗：不動快取
            }
        } catch {
            return
        }
    }

    private func store(config: AppConfigDTO?, verdict: AppConfigSwitch.Verdict, now: Date) {
        var next = AppConfigCache(
            config: config,
            verdict: verdict.storageValue,
            fetchedAt: now,
            lastKnownMinBuild: cached?.lastKnownMinBuild,
            lastKnownGeneration: cached?.lastKnownGeneration,
            lastKnownHeldHours: cached?.lastKnownHeldHours
        )
        if let config, verdict.isTrusted {
            next.lastKnownMinBuild = config.minBuild
            next.lastKnownGeneration = config.generation
            if let hours = config.heldChildDeletionHours { next.lastKnownHeldHours = hours }
        }
        cached = next
        next.save(to: defaults)
    }
}

// MARK: - 本機除錯覆寫的閘門（§7.3 最後一列）

/// 放在設定頁的隱藏選單，要家長 PIN。**執行期判斷**：TestFlight 與 App Store 共用
/// 同一個 Release 執行檔，所以不能用 `#if DEBUG`。
enum DebugSwitchOverride {

    /// 允許名單：Austin 與階段 0 的第二個測試帳號（規格附錄 B）。
    static let allowedRecordNames: Set<String> = [
        AppConfigSwitch.trustedOwnerRecordName,
        "_0544601fc739392b1e7796165fef0e3f"
    ]

    static let defaultsKey = "MemberSyncDebugOverride"

    /// 環境與帳號都要過。任何一項拿不到＝不可用（fail-closed）。
    static func isAvailable(environment: AppStore.Environment?, userRecordName: String?) -> Bool {
        guard isEligibleEnvironment(environment) else { return false }
        guard let userRecordName, allowedRecordNames.contains(userRecordName) else { return false }
        return true
    }

    /// 第一道：只有 TestFlight（sandbox）與 Xcode 直接跑的 build。App Store（production）或拿不到
    /// 環境一律 false——呼叫端可以先問這一道，不過就連 Apple ID 都不必去問（PR7 驗收建議 10）。
    static func isEligibleEnvironment(_ environment: AppStore.Environment?) -> Bool {
        guard let environment else { return false }
        return environment == .sandbox || environment == .xcode
    }

    /// `AppTransaction.shared` 的 environment。
    ///
    /// **只在使用者要打開設定頁隱藏選單的那一刻才呼叫**，絕對不在同步路徑上：
    /// 沒有 App Store 交易紀錄的裝置會丟錯，Xcode 直接跑又沒設 StoreKit configuration
    /// 時也可能丟錯或跳登入框。失敗 → nil → 選單不顯示 → 沒有覆寫 → 走遠端開關。
    static func currentEnvironment() async -> AppStore.Environment? {
        do {
            let result = try await AppTransaction.shared
            guard case .verified(let transaction) = result else { return nil }
            return transaction.environment
        } catch {
            return nil
        }
    }

    /// 這台存下來的覆寫值。**環境與帳號都要過**，兩道檢查都收在這裡。
    ///
    /// 只檢查允許名單是不夠的：TestFlight 與 App Store 共用同一個 Release 執行檔，
    /// `environment` 是唯一能區分兩者的東西。把它留給呼叫端，等於哪天有人忘了問
    /// `isAvailable`，Austin 的帳號在 App Store 版上就有一個能直接開啟成員同步的後門。
    /// `environment` 傳 `DebugSwitchOverride.currentEnvironment()` 的結果，拿不到＝nil＝不可用。
    static func stored(
        environment: AppStore.Environment?,
        userRecordName: String?,
        in defaults: UserDefaults = .standard
    ) -> Bool? {
        guard isAvailable(environment: environment, userRecordName: userRecordName) else { return nil }
        guard let value = defaults.object(forKey: defaultsKey) as? Bool else { return nil }
        return value
    }

    static func setStored(_ value: Bool?, in defaults: UserDefaults = .standard) {
        if let value {
            defaults.set(value, forKey: defaultsKey)
        } else {
            defaults.removeObject(forKey: defaultsKey)
        }
    }
}
