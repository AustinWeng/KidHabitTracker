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
    /// 第 4 條的 `?? 0`（讀過 AppConfig、但從沒拿到驗證通過的值時不檢查 minBuild）是一個**判讀**：
    /// `extSyncState.on == true` 只可能由一台「AppConfig 讀取新鮮且驗證通過」的建立者
    /// 寫出來，所以此時開啟至少經過一次完整驗證；加上 kill switch 的即時性，這個放寬
    /// 不會讓有 bug 的 build 失控。**要在 PR 說明裡標出來讓 Austin 確認。**
    ///
    /// 1.17.1 第二輪 F14：**這台連一次都沒讀完過 AppConfig**（`appConfigEverRead == false`：重裝、快取被清，
    /// 冷啟動的讀取還沒回來或離線）→ 不放寬，當關閉（第 3½ 條）。不然低於 minBuild 的 build 第一輪會以雙向
    /// 路線跑。`performSync` 在記錄上開關是開、這台沒有快取時先讀一次（`needsAppConfigReadBeforeRouting`），
    /// 讀不到才走到這一條。讀完但驗證不通過（冒名、unverifiable）仍沿用上面的判讀——冒名的記錄不能拿來關。
    static func effectiveOn(
        extSyncState: ExtSyncState?,
        verifiedConfig: AppConfigDTO?,
        isFresh: Bool,
        lastKnownMinBuild: Int64?,
        thisBuild: Int64,
        debugOverride: Bool?,
        appConfigEverRead: Bool = true
    ) -> Bool {
        if let debugOverride { return debugOverride }
        if let verifiedConfig, verifiedConfig.memberSyncEnabled == false, isFresh { return false }
        guard extSyncState?.on == true else { return false }
        guard appConfigEverRead else { return false }
        let minBuild = verifiedConfig?.minBuild ?? lastKnownMinBuild ?? 0
        if thisBuild < minBuild { return false }
        return true
    }

    /// 1.17.1 第二輪 F14：這一輪進閘門之前要不要先讀一次 AppConfig（`performSync` 在閘門函式之外 await）。
    ///
    /// 只在「記錄上開關是開、這台沒有覆寫、而且本機一次都沒讀完過 AppConfig（快取是 nil）」時為真。
    /// 開關從沒開過的家庭（記錄上沒有 extSyncState）與關閉中的家庭永遠是假——呼叫序列和 1.16 逐字相同。
    static func needsAppConfigReadBeforeRouting(extSyncState: ExtSyncState?,
                                                cache: AppConfigCache?,
                                                hasDebugOverride: Bool) -> Bool {
        guard !hasDebugOverride, extSyncState?.on == true else { return false }
        return cache == nil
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
    ///
    /// **本機除錯覆寫（§7.3 最後一列；實測前必修 A）**：`debugOverride` 有值時，要寫的開關由覆寫決定，
    /// 不看快取新不新鮮、也不看 minBuild（覆寫本來就蓋過它們，同 `effectiveOn` 第 1 條）：
    /// * 開：`{on: true, generation}`；generation 依序取驗證過的 AppConfig → 最後一次驗證過的值 →
    ///   記錄上的值 → 0（實測腳本 §0.1 第 1 項第 2 點）。記錄上還沒有 extSyncState 也要寫——
    ///   Austin 的家庭第一次打開就靠這一條。
    /// * 關：`{on: false, generation}`；**記錄上本來沒有 extSyncState 就不寫**（必修 A (b)：開關從沒開過的
    ///   家庭，覆寫＝關也一個位元都不多）。
    ///
    /// **generation 只往上走（必修 A (c)）**：不論有沒有覆寫，寫出去的 generation 一律不小於記錄上的。
    /// 寫出較小的值，之後 AppConfig 再加回原來的數字時會被判成「又換了一次世代」而多換一個 epoch；
    /// 反過來把大的值留著，換世代的判定（`decideEpoch` 的「大於記錄上的」）仍然只看真的變大的那一次。
    ///
    /// **由關轉開一定要換過世代（實測前必修第二輪建議一）**：記錄上是關、這一次要寫開時，如果關閉之後記錄上的
    /// extEpoch 沒換過（`ExtSyncState.offEpoch` 等於現在的 epoch）、這一次也沒有把 generation 加大，就**不寫**
    /// （開關維持關閉，`reopenNeedsNewGeneration`）。關閉那一輪建立者照 1.16 上傳的星星已經含 outbox 裡還沒
    /// 發布的事件；沒換世代就重開，那些事件仍是目前世代、會再被套用一次（重複加星）。覆寫與 AppConfig 兩條路
    /// 同一條規則：Austin 要在 Console 把 generation 加 1（規格 §7.3、§7.4 本來就要求），加了之後這一次寫入
    /// 就換世代。也順帶擋住另一種重開：建立者 Apple ID 的另一台裝置手上的 AppConfig 快取還在一小時內、內容卻是
    /// Austin 改成 0 之前的「開」，它會把剛被 kill switch 關掉的開關寫回開（generation 沒變，這一條不讓它寫）。
    ///
    /// - Parameter currentEpoch: 記錄上現在的 extEpoch（由開轉關時記進 `offEpoch`；由關轉開時比對）。
    static func creatorStateWrite(
        verifiedConfig: AppConfigDTO?,
        isFresh: Bool,
        current: ExtSyncState?,
        thisBuild: Int64,
        debugOverride: Bool? = nil,
        lastKnownGeneration: Int64? = nil,
        currentEpoch: String? = nil,
        now: Date = .now
    ) -> ExtSyncState? {
        creatorStateDecision(verifiedConfig: verifiedConfig, isFresh: isFresh, current: current,
                             thisBuild: thisBuild, debugOverride: debugOverride,
                             lastKnownGeneration: lastKnownGeneration, currentEpoch: currentEpoch,
                             now: now).write
    }

    /// `creatorStateWrite` 的完整結果：要寫的值，以及「想由關轉開、但關閉之後還沒換過世代，所以這一次不開」。
    struct CreatorStateDecision: Sendable, Equatable {
        /// nil ＝ 不必改（或被擋下）。
        var write: ExtSyncState?
        /// 想由關轉開卻被擋下（同步實驗室與設定頁的診斷；覆寫＝開時 `effectiveOn` 也要跟著當成關閉）。
        var reopenBlocked = false
    }

    static func creatorStateDecision(
        verifiedConfig: AppConfigDTO?,
        isFresh: Bool,
        current: ExtSyncState?,
        thisBuild: Int64,
        debugOverride: Bool? = nil,
        lastKnownGeneration: Int64? = nil,
        currentEpoch: String? = nil,
        now: Date = .now
    ) -> CreatorStateDecision {
        let desired: ExtSyncState
        if let debugOverride {
            guard current != nil || debugOverride else { return CreatorStateDecision() }
            let target = verifiedConfig?.generation ?? lastKnownGeneration ?? current?.generation ?? 0
            desired = ExtSyncState(on: debugOverride,
                                   generation: max(target, current?.generation ?? 0),
                                   decidedAt: now)
        } else {
            guard isFresh, let config = verifiedConfig else { return CreatorStateDecision() }
            guard thisBuild >= config.minBuild else { return CreatorStateDecision() }
            guard current != nil else {
                return CreatorStateDecision(write: config.memberSyncEnabled
                                            ? ExtSyncState(on: true, generation: config.generation, decidedAt: now)
                                            : nil)
            }
            desired = ExtSyncState(on: config.memberSyncEnabled,
                                   generation: max(config.generation, current?.generation ?? 0),
                                   decidedAt: now)
        }
        guard let current else { return CreatorStateDecision(write: desired) }
        guard current.on != desired.on || current.generation != desired.generation else {
            return CreatorStateDecision()
        }
        if desired.on, reopenNeedsNewGeneration(current: current, currentEpoch: currentEpoch,
                                                desiredGeneration: desired.generation) {
            return CreatorStateDecision(write: nil, reopenBlocked: true)
        }
        var write = desired
        write.offEpoch = offEpochToWrite(current: current, desiredOn: desired.on, currentEpoch: currentEpoch)
        return CreatorStateDecision(write: write)
    }

    /// 由關轉開之前的檢查（實測前必修第二輪建議一）：回 true ＝ 這一次不能開，要先把 generation 加 1。
    ///
    /// 不擋的情況：記錄上沒有開關（第一次打開，會建立 epoch）、記錄上本來就是開、這一次寫入就把 generation
    /// 加大（同一次寫入換世代）、記錄上沒有 epoch（這一次寫入會建新的 epoch），以及關閉之後已經換過世代
    /// （`offEpoch` 和現在的 epoch 不同，例如實測腳本 10-5 先在關閉期間把 generation 加 1、10-6 才重開）。
    /// 記錄上的關閉狀態沒有 `offEpoch`（舊資料）→ 不知道關閉之後換過沒有，保守地擋下。
    static func reopenNeedsNewGeneration(current: ExtSyncState?,
                                         currentEpoch: String?,
                                         desiredGeneration: Int64) -> Bool {
        guard let current, !current.on else { return false }
        if desiredGeneration > current.generation { return false }
        guard let currentEpoch, !currentEpoch.isEmpty else { return false }
        guard let offEpoch = current.offEpoch else { return true }
        return offEpoch == currentEpoch
    }

    /// 要寫出去的 `offEpoch`：由開轉關記下這一刻的 epoch；關閉期間的寫入沿用；開啟時不帶。
    static func offEpochToWrite(current: ExtSyncState?, desiredOn: Bool, currentEpoch: String?) -> String? {
        guard !desiredOn else { return nil }
        guard let current else { return currentEpoch }
        return current.on ? currentEpoch : current.offEpoch
    }

    /// 覆寫＝開、而記錄上的開關還不能重新打開（關閉之後沒換過世代）：這一台的 `effectiveOn` 要跟著當成關閉。
    /// 不然覆寫會讓這台照樣走建立者路線，用沒換過的 epoch 把 outbox 裡的舊事件再套一次——建議一的情境。
    ///
    /// **只擋建立者裝置**（實測前必修第三輪，必修一）：`isCreatorDevice`＝釘住的建立者＝這台、而且記錄的建立者＝這台
    /// （會走建立者路線的那一種）。要擋的「重複套用」只可能發生在建立者身上：關閉那一輪照 1.16 上傳的是建立者的本機
    /// 星星，重開之後也只有建立者路線會用沒換過的 epoch 再套一次。成員的事件只會經過帳本進家庭資料，成員選強制開啟
    /// 不論家庭記錄是不是關、有沒有換世代，都照原本的成員路線走（記錄器開著、照常寫成員記錄）。上一輪連成員也擋，
    /// 實測腳本段 10 的 B 從 10-1 起就回到 1.16，10-2 的兌換也記不到事件。
    static func overrideReopenBlocked(debugOverride: Bool?,
                                      current: ExtSyncState?,
                                      currentEpoch: String?,
                                      verifiedConfig: AppConfigDTO?,
                                      lastKnownGeneration: Int64?,
                                      isCreatorDevice: Bool) -> Bool {
        guard isCreatorDevice, debugOverride == true, let current, !current.on else { return false }
        let target = verifiedConfig?.generation ?? lastKnownGeneration ?? current.generation
        return reopenNeedsNewGeneration(current: current, currentEpoch: currentEpoch,
                                        desiredGeneration: max(target, current.generation))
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

// MARK: - 雙向開啟 G5：AppConfig 讀回來之後要不要補一輪同步

/// 同步閘門判斷開關時用到的 AppConfig 快取內容（`effectiveOn`／`creatorStateDecision` 的快取那一半）。
/// 閘門每一輪記下一份；App 冷啟動與回前景讀回 AppConfig 之後拿新的一份來比——不同就表示上一輪是用舊的值判斷的，
/// 補一輪同步讓新值馬上生效（以前要等下一次回前景或下一個修改，開關剛打開時建立者要多開關幾次 App）。
struct AppConfigGateInputs: Sendable, Equatable {
    var verified: Bool
    var fresh: Bool
    var memberSyncEnabled: Bool?
    var generation: Int64?
    var minBuild: Int64?

    init(cache: AppConfigCache?, now: Date = .now) {
        let config = cache?.verifiedConfig
        verified = config != nil
        fresh = cache?.isFresh(now: now) ?? false
        memberSyncEnabled = config?.memberSyncEnabled
        generation = config?.generation
        minBuild = config?.minBuild ?? cache?.lastKnownMinBuild
    }

    /// 讀回來的快取（`now`）和上一輪閘門用的（`usedByLastGate`）不同、而且可能改變這個家庭的開關判斷時才補一輪。
    ///
    /// **開關從沒開過的家庭**（上一輪讀到的記錄上沒有 ext 欄位）而 AppConfig 也不是開：閘門的判斷一定不變
    /// （記錄上沒有 extSyncState 而 AppConfig 是關 → 什麼都不寫、`effectiveOn` 是假），**不多跑一輪**——
    /// 逐行等於 1.16（1.16 根本不讀 AppConfig）。
    static func needsFollowUpSync(usedByLastGate: AppConfigGateInputs?, now: AppConfigGateInputs,
                                  familyEverOpened: Bool) -> Bool {
        // 這次開 App 還沒跑過閘門：接下來那一輪自然用新的快取。
        guard let usedByLastGate, usedByLastGate != now else { return false }
        return familyEverOpened || now.memberSyncEnabled == true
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
    /// 呼叫點（實測前必修 A 之後）：設定頁隱藏選單打開的那一刻（`syncLabAvailable`），以及
    /// **這台存過覆寫值時**讀 `DebugOverrideContext`（冷啟動、回前景、同步那一輪發現還沒讀到時）。
    /// 沒存過覆寫值的裝置（App Store 使用者一定是）永遠不會呼叫它。沒有 App Store 交易紀錄的裝置會丟錯，
    /// Xcode 直接跑又沒設 StoreKit configuration 時也可能丟錯或跳登入框。失敗 → nil → 選單不顯示；
    /// 同步閘門那一側把 nil 當成「還沒讀到」（`DebugOverrideReading.notReady`），不是「沒有覆寫」。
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

    /// 這台有沒有存過覆寫值（**不過閘**，只看 UserDefaults 有沒有這個 key）。
    /// 沒存過的裝置——App Store 使用者一定是，同步實驗室只在 sandbox／Xcode＋允許名單打得開——
    /// 同步閘門對它們只多這一次 UserDefaults 讀取，不問環境、不問身分。
    static func hasStoredValue(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) is Bool
    }
}

// MARK: - 同步閘門讀覆寫用的快取（§7.3 最後一列；實測前必修 A）

/// 同步閘門（`CloudKitSyncService.noteFamilySyncGate`）讀到的覆寫。
enum DebugOverrideReading: Sendable, Equatable {
    /// 沒有覆寫：沒存值（絕大多數裝置），或存了值但雙閘不過（App Store 環境、帳號不在允許名單）。
    case none
    /// 雙閘通過的覆寫值。
    case value(Bool)
    /// 存了值，但環境或身分還沒讀到（冷啟動第一輪、讀取失敗、剛換 Apple ID）：**這一輪不能判斷開關**。
    /// 呼叫端整輪不做（不合併、不寫、不動開關、不停用記錄器，必修 A (a)）——當成「沒有覆寫」的話，
    /// Austin 試跑中的家庭會被這一輪照 AppConfig＝0 寫成 off、記錄器被停，這一輪加的星沒有事件。
    case notReady

    var overrideValue: Bool? {
        if case .value(let value) = self { return value }
        return nil
    }

    /// 同步實驗室的診斷 token（不含 Apple ID）。
    var diagnosticName: String {
        switch self {
        case .none: return "none"
        case .value(let on): return on ? "on" : "off"
        case .notReady: return "not-ready"
        }
    }
}

/// 覆寫要過的「環境＋允許名單」雙閘（`DebugSwitchOverride.stored`）兩個輸入都只能 async 取得
/// （`AppTransaction.shared`、CloudKit 的 userRecordName），而同步閘門刻意是同步函式（不多任何 await，F15）。
/// 所以兩者事先讀好放在這裡：**只在記憶體**，不持久化——同一台從 TestFlight 換成 App Store 版時
/// UserDefaults 裡的覆寫值會留著，只有每次啟動重讀環境才擋得住（App Store 環境 fail-closed）。
///
/// 讀取時機（`CloudKitSyncService.startDebugOverrideResolution`）：冷啟動、回前景、打開同步實驗室，以及
/// 同步那一輪開始前發現還沒讀到（await 在閘門函式之外）。**只在這台存過覆寫值時才讀**。
struct DebugOverrideContext: Sendable, Equatable {
    /// `AppTransaction.shared` 的環境。nil＝還沒讀成功。讀成功一次就固定：同一個執行檔的環境不會變。
    var environment: AppStore.Environment?
    /// 這台的 userRecordName（只在環境是 sandbox／Xcode 時才去問，同 `syncLabAvailable`）。
    /// nil＝還沒讀到；換 Apple ID（`CKAccountChanged`）時清掉重讀——允許名單要用新帳號重判。
    var userRecordName: String?

    /// 純函式：存下的值（不過閘）＋這份快取 → 閘門這一輪的讀法。
    ///
    /// 讀不到環境或身分是 `.notReady`，**不是** `.none`：`.none` 會讓 Austin 試跑中的家庭照 AppConfig＝0
    /// 走 kill switch（寫 off、停記錄器）。App Store 環境（production）與不在名單的帳號才是 `.none`。
    func reading(in defaults: UserDefaults = .standard) -> DebugOverrideReading {
        guard DebugSwitchOverride.hasStoredValue(in: defaults) else { return .none }
        guard let environment else { return .notReady }
        guard DebugSwitchOverride.isEligibleEnvironment(environment) else { return .none }
        guard let userRecordName else { return .notReady }
        guard let value = DebugSwitchOverride.stored(environment: environment, userRecordName: userRecordName,
                                                     in: defaults) else { return .none }
        return .value(value)
    }

    /// `.notReady` 的原因（實測前必修第二輪建議二：設定頁同步卡要講得出是哪一樣讀不到）。
    /// 讀法不是 `.notReady` 時回 nil。
    func stall(in defaults: UserDefaults = .standard) -> DebugOverrideStall? {
        guard reading(in: defaults) == .notReady else { return nil }
        return environment == nil ? .environmentUnavailable : .identityUnavailable
    }
}

/// 實測前必修第二輪（建議二）：存了本機開關覆寫、同步閘門卻判斷不了開關的原因——這一輪整輪沒有同步。
/// 設定頁同步卡用它講清楚「為什麼這台停了」，並提供［清除開關覆寫］（覆寫讀不到環境或身分時，
/// 同步實驗室本身也打不開，那是唯一的出口）。
enum DebugOverrideStall: Sendable, Equatable {
    /// `AppTransaction.shared` 讀不到或驗證不過（沒有安裝紀錄、離線、回傳 unverified…）。
    case environmentUnavailable
    /// 環境讀到了（TestFlight／Xcode），這台的 Apple ID（userRecordName）還沒讀到（沒登入 iCloud、離線…）。
    case identityUnavailable
}
