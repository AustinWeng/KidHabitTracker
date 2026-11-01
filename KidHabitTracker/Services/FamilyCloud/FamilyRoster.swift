import Foundation

// MARK: - 名單與新成員發現（SYNC_1.17_SPEC.md §3.2 步驟 3／4a、§3.4、§3.5；SYNC_PR6A_DESIGN.md §3）
//
// 切法同 PR3／PR4／PR5：**純函式做決策、薄殼做 I/O**。
//
//   FamilyRoster              ← 名單狀態機（純值型別，不碰 CloudKit／SwiftData／UserDefaults）
//   MemberDiscoveryThrottle   ← §3.4「10 分鐘最多一次」的節流（唯一碰 UserDefaults 的地方）
//   MemberRecordStore         ← 批次讀與發現查詢的薄殼（唯一碰 gateway 的地方，見 MemberRecordStore.swift）
//
// 名單的正本在 `family-<code>` 的 `extRosterJSON`（`FamilyRecordExtras.roster`），
// 只有建立者寫得到，而且**只在 §3.2 步驟 6 的那一次條件寫入**裡和 dataJSON 一起寫。
// 這個檔案一行 I/O 都沒有，所以「這一輪到底改了名單的哪一格」可以逐條單測。
//
// 狀態機（狀態字串共用 `MemberRosterStatus`，不另外定義 rawValue）：
//
//                       發現查詢／批次讀看到新的 memberId
//                                    │
//                                    ▼
//   （不在名單）────────────────► pending ──[家長按「允許」＋PIN]──► active
//                                    │                                  │
//                                    │[家長按「不允許」＋PIN]            │[家長按「移除」＋PIN]
//                                    ▼                                  ▼
//                                 removed ◄─────────────────────────────┘
//                                    │
//                                    └─ 成員下一輪看到自己是 removed → 刪自己的記錄（PR5 已做）
//
// - **removed 是終點**：同一個 memberId 再被查到也不會自動回到 pending（不然被移除的人
//   只要重寫一次自己的記錄就能刷回名單）。要讓他回來只有一條路：PR7 的「重新允許」，
//   ＝ `apply(.reallow, …)`，一樣要家長 PIN。
// - **合併流程永遠不改狀態**：它只改 `absorbedTag`／`lastMergedAt`／`lastSeenAt`／
//   `missingSince`／`label`。狀態只由三個入口改：發現（→pending）、家長決定
//   （→active／removed／pending）、§4.6 的擴充欄位重建（`resetAllToPending`）。

struct FamilyRoster: Sendable, Equatable {

    // MARK: - 上限與週期（§3.4 的表）

    /// 一輪批次讀最多讀幾筆（＝名單裡排最前面的 20 位）。
    static let maxFetchTargets = 20
    /// 一輪發現查詢最多新增幾筆 pending。
    static let maxNewPendingPerRound = 5
    /// 名單總量上限；超過就不再新增，回報 `rosterFull`。
    static let maxMembers = 40
    /// §3.5「久未同步」：最後一次看到這筆記錄超過這麼多天。
    static let staleDays = 30

    // MARK: - 內容

    private(set) var payload: FamilyRosterPayload

    init(_ payload: FamilyRosterPayload? = nil) {
        self.payload = payload ?? FamilyRosterPayload()
    }

    // MARK: - 讀

    var members: [FamilyRosterPayload.Member] { payload.members }
    var isEmpty: Bool { payload.members.isEmpty }

    func member(memberId: String) -> FamilyRosterPayload.Member? {
        payload.members.first { $0.memberId == memberId }
    }

    func member(recordName: String) -> FamilyRosterPayload.Member? {
        payload.members.first { $0.recordName == recordName }
    }

    /// nil＝不在名單上。
    func status(memberId: String) -> String? { member(memberId: memberId)?.status }

    /// §3.2 步驟 3a 的跳過判定要用：這台上一次真的把這一位的 dataJSON 合併進來時，
    /// 那一版記錄的 `recordChangeTag`。
    func absorbedTag(recordName: String) -> String? { member(recordName: recordName)?.absorbedTag }

    /// 要合併內容與套用事件的成員：只有 active，依「最久沒看到的排前面」。
    var mergeTargets: [FamilyRosterPayload.Member] {
        payload.members.filter { $0.status == MemberRosterStatus.active }.sorted(by: Self.leastRecentlySeen)
    }

    /// §3.2 步驟 3a 的待讀清單：active ∪ pending，上限 `maxFetchTargets`。
    ///
    /// **active 排在 pending 前面**：名單滿 40 筆而上限是 20 筆時，被截掉的必須是
    /// 「還沒核准、這一輪本來就不會合併內容」的那些（pending 只差在少記一次
    /// `lastSeenAt`，而且發現查詢本來就會幫他們補上）。同一個狀態內依 `lastSeenAt` 由舊到新。
    ///
    /// 這是無參數版本（＝`fetchTargets(lastAttemptedAt: [:])`，1.17.2 以前的順序）。**成員超過 20 位時要輪流讀得用
    /// 有參數的版本**：1.17.1 第二輪 M12 之後 `lastSeenAt` 是記錄的修改時間，讀了也不會變，只看它會讓記錄比較舊的
    /// 20 位每輪佔滿名額（見 `fetchTargets(lastAttemptedAt:)`）。
    var fetchTargets: [String] { fetchTargets(lastAttemptedAt: [:]) }

    /// 1.17.3（審查 P3-2；設計 DESIGN_sync_followups_2.md 第 4 節 F1）：輪流讀。
    ///
    /// active 依「這台上次**嘗試**讀他的時間」由舊到新（沒試過＝最前面；同時間再比 `lastSeenAt`、memberId），
    /// pending 照舊排在後面、依 `lastSeenAt`，上限照舊 20。`lastAttemptedAt` 是建立者本機狀態（memberId → 時間，
    /// `CreatorSyncStore` 的 `PinState`），每輪 ③a 讀完就把這一輪的待讀名單全部記成 now——每輪選「最久沒試過」的
    /// 20 位，active ≤ 40 位時至多兩輪讀遍。
    ///
    /// 修掉的餓死：只看 `lastSeenAt`（記錄的修改時間）時，20 位以上記錄比較舊的 active 成員（閒置、idle）每輪都佔滿
    /// 名額，記錄常更新的那幾位永遠排不進來——內容與事件永遠不合併；同時永遠有人沒讀到，A 每輪 `.suspend`。
    /// 只改讀的順序，不影響合併順序（`MemberMergeGate` 依記錄修改時間疊合）。
    func fetchTargets(lastAttemptedAt: [String: Date]) -> [String] {
        let active = payload.members.filter { $0.status == MemberRosterStatus.active }
            .sorted { lhs, rhs in
                let left = lastAttemptedAt[lhs.memberId] ?? .distantPast
                let right = lastAttemptedAt[rhs.memberId] ?? .distantPast
                if left != right { return left < right }
                return Self.leastRecentlySeen(lhs, rhs)
            }
        let pending = payload.members.filter { $0.status == MemberRosterStatus.pending }
            .sorted(by: Self.leastRecentlySeen)
        return (active + pending).prefix(Self.maxFetchTargets).map(\.recordName)
    }

    /// 1.17.1 第二輪（M12）：記錄超過 60 天沒更新（`MemberMergeGate.contentStaleDays`）的成員——
    /// 合併關卡 (d) 對他們只收星星事件、**不再合併內容**（`.staleContent`）。家庭成員頁要標出來。
    /// 記錄已不在的不算（那一種另有「記錄已不在」的說明）；`lastSeenAt` 從 1.17.1 起是記錄的
    /// `modificationDate`（`sawRecord`）。
    func staleContentMembers(now: Date, days: Int = MemberMergeGate.contentStaleDays) -> [FamilyRosterPayload.Member] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return payload.members.filter { member in
            guard member.status == MemberRosterStatus.active, member.missingSince == nil,
                  let seen = member.lastSeenAt else { return false }
            return seen < cutoff
        }
    }

    /// §3.5：久未同步（記錄已不在、或超過 30 天沒看到）。顯示在 PR7，這裡只算。
    func staleMembers(now: Date, days: Int = staleDays) -> [FamilyRosterPayload.Member] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return payload.members.filter { member in
            guard member.status != MemberRosterStatus.removed else { return false }
            if member.missingSince != nil { return true }
            return (member.lastSeenAt ?? member.firstSeenAt) < cutoff
        }
    }

    /// 「最久沒看到的排前面」。沒看過（`lastSeenAt == nil`）排最前面；
    /// 同時間再比 memberId，讓順序是決定性的（疊合順序會影響仲裁結果）。
    private static func leastRecentlySeen(_ lhs: FamilyRosterPayload.Member,
                                          _ rhs: FamilyRosterPayload.Member) -> Bool {
        let left = lhs.lastSeenAt ?? .distantPast
        let right = rhs.lastSeenAt ?? .distantPast
        if left != right { return left < right }
        return lhs.memberId < rhs.memberId
    }

    // MARK: - 合併流程會改的四格（**永遠不改 status**）

    /// 這一輪看到這筆記錄了（批次讀讀到、或發現查詢查到）。
    /// `removed` 不動：被移除的人再怎麼寫記錄都不該讓名單有任何變化。
    ///
    /// 1.17.1 第二輪（M12）：`now` 由呼叫端傳**記錄的 `modificationDate`**（缺才退回讀到的時間）。
    /// 以前傳讀到的 now，只要記錄還讀得到 `lastSeenAt` 就天天刷新，「久未同步」（30 天）與 60 天
    /// `.staleContent` 永遠不會出現——成員 iPad 幾個月沒開，名單上卻像天天在同步。
    @discardableResult
    mutating func sawRecord(memberId: String, recordName: String? = nil,
                            label: String? = nil, at now: Date) -> Bool {
        guard let index = payload.members.firstIndex(where: { $0.memberId == memberId }),
              payload.members[index].status != MemberRosterStatus.removed
        else { return false }
        var member = payload.members[index]
        // 記錄名字可能換過（被搶名之後改用亂數後綴，§2.4）；memberId 才是身分。
        if let recordName, !recordName.isEmpty { member.recordName = recordName }
        if let label, !label.isEmpty { member.label = label }
        member.lastSeenAt = now
        member.missingSince = nil
        payload.members[index] = member
        return true
    }

    /// 批次讀回 unknownItem：記錄已不在（成員離開、換了 Apple ID、或刪了 App）。
    /// **不從名單刪掉**——由家長在 PR7 決定要不要移除（§3.5）。
    /// 第一次看到就記下時間，之後重複讀到照樣保留第一次的時間。
    @discardableResult
    mutating func noteMissing(recordName: String, at now: Date) -> Bool {
        guard let index = payload.members.firstIndex(where: { $0.recordName == recordName }),
              payload.members[index].status != MemberRosterStatus.removed,
              payload.members[index].missingSince == nil
        else { return false }
        payload.members[index].missingSince = now
        return true
    }

    /// §3.2 步驟 6：這一輪**真的**把這一位的 dataJSON 疊進合併鏈了。
    ///
    /// 只有 active 會被寫入——被 (b) schemaV 擋下、被 (d) 時效擋下、或只解了事件沒合併
    /// 內容的一律不叫這支，否則那一位的內容會被下一輪的「tag 相同 → 跳過」永久跳過。
    /// `label`：記錄上成員自己取的暱稱（空的不覆蓋，同 `sawRecord`）。
    /// `seenAt`：記錄的 `modificationDate`（1.17.1 第二輪 M12，同 `sawRecord`）；nil＝退回 `now`。
    @discardableResult
    mutating func absorbed(memberId: String, tag: String?, label: String? = nil, at now: Date,
                           seenAt: Date? = nil) -> Bool {
        guard let index = payload.members.firstIndex(where: { $0.memberId == memberId }),
              payload.members[index].status == MemberRosterStatus.active
        else { return false }
        if let label, !label.isEmpty { payload.members[index].label = label }
        payload.members[index].absorbedTag = tag
        payload.members[index].lastMergedAt = now
        payload.members[index].lastSeenAt = seenAt ?? now
        payload.members[index].missingSince = nil
        return true
    }

    // MARK: - 發現（§3.4）

    /// 發現查詢的結果。`changed` 為真＝名單真的動過，這一輪的 `extRosterJSON` 要重寫。
    struct DiscoveryOutcome: Sendable, Equatable {
        /// 這一輪新加為 pending 的 memberId。
        var added: [String] = []
        /// 已經在名單上、只更新了 `lastSeenAt`／`label`／`recordName` 的 memberId。
        var refreshed: [String] = []
        /// 三者一致驗證不過的筆數（F10：搶名、灌垃圾記錄）——整筆忽略。
        var ignored: Int = 0
        /// 驗證通過、但不在名單上的筆數（＝「不明的加入要求」）。
        var unknownCount: Int = 0
        /// 已經被移除的人又出現：整筆忽略，名單一格都不動。
        var removedSeen: Int = 0
        /// 不明的筆數 ≥ resultsLimit ＝ 查詢被截斷 →「代碼可能外流」。
        /// **這一輪一個 pending 都不加**，避免名單被灌爆、記錄被撐大。
        var overflow = false
        /// 名單已經到 `maxMembers`，不再新增。
        var rosterFull = false
        /// 這一輪的新 pending 被 `maxNewPendingPerRound` 截斷（還有人排隊，下一輪再加）。
        var cappedThisRound = false
        /// 拿不到這台的 userRecordName → 整個發現結果不採用（fail-closed，同 PR5）。
        var identityUnknown = false

        var changed: Bool { !added.isEmpty || !refreshed.isEmpty }
    }

    /// 發現查詢回來的記錄 → 名單。
    ///
    /// - `me`：**建立者自己**的 userRecordName。`AppleIDRelation.resolvedName` 只有在值是
    ///   `__defaultOwner__` 時才換成 `me`，而成員記錄不是這台建的，伺服器一定回實名，
    ///   所以不會把別人的記錄誤認成自己的（設計 §4.2 (a) 的論證）。
    /// - 每一筆都先過三者一致驗證，不過的**整筆忽略**（F10）。
    mutating func discovered(_ records: [MemberRecordDTO],
                             code: String,
                             me: String?,
                             now: Date,
                             limit: Int = MemberRecordStore.queryLimit) -> DiscoveryOutcome {
        var outcome = DiscoveryOutcome()
        guard let me, !me.isEmpty else {
            outcome.identityUnknown = true
            return outcome
        }

        var candidates: [MemberRecordDTO] = []
        for record in records {
            guard case .ok(let memberId) = MemberRecordPlanner.verifyIdentity(record: record, code: code, me: me) else {
                outcome.ignored += 1
                continue
            }
            if let existing = member(memberId: memberId) {
                if existing.status == MemberRosterStatus.removed {
                    outcome.removedSeen += 1
                    continue
                }
                if sawRecord(memberId: memberId, recordName: record.recordName,
                             label: record.label, at: record.modificationDate ?? now) {
                    outcome.refreshed.append(memberId)
                }
            } else {
                outcome.unknownCount += 1
                candidates.append(record)
            }
        }

        // 查詢被 resultsLimit 截斷：只提示「代碼可能外流」，一個都不加（§3.4）。
        if outcome.unknownCount >= limit {
            outcome.overflow = true
            return outcome
        }

        // 決定性順序：舊的記錄先進名單（同時間再比 recordName）。
        let ordered = candidates.sorted {
            let left = $0.modificationDate ?? .distantPast
            let right = $1.modificationDate ?? .distantPast
            if left != right { return left < right }
            return $0.recordName < $1.recordName
        }
        for record in ordered {
            guard let memberId = record.memberId else { continue }
            guard payload.members.count < Self.maxMembers else {
                outcome.rosterFull = true
                break
            }
            guard outcome.added.count < Self.maxNewPendingPerRound else {
                outcome.cappedThisRound = true
                break
            }
            payload.members.append(FamilyRosterPayload.Member(
                memberId: memberId,
                recordName: record.recordName,
                label: record.label,
                status: MemberRosterStatus.pending,
                firstSeenAt: now,
                lastSeenAt: now
            ))
            outcome.added.append(memberId)
        }
        return outcome
    }

    // MARK: - 批次讀的逐筆結果（§3.2 步驟 3a）

    /// 這一輪批次讀對名單做了什麼。
    struct FetchOutcome: Sendable, Equatable {
        /// 讀到而且身分驗證通過的 memberId。
        var seen: [String] = []
        /// unknownItem：記錄已不在，名單上標起來（不刪）。
        var missing: [String] = []
        /// 讀失敗：這一位這一輪略過，名單一格都不動，下一輪再讀。
        var skipped: [String] = []
        /// 身分驗證不過（F10）：整筆忽略。
        var ignored: Int = 0
        var identityUnknown = false

        var changed: Bool { !seen.isEmpty || !missing.isEmpty }
    }

    /// 批次讀的逐筆結果 → 名單。**不做合併、不碰內容**，只更新
    /// `lastSeenAt`／`missingSince`／`label`／`recordName`。
    mutating func noteFetch(_ results: [MemberRecordFetch],
                            code: String,
                            me: String?,
                            now: Date) -> FetchOutcome {
        var outcome = FetchOutcome()
        guard let me, !me.isEmpty else {
            outcome.identityUnknown = true
            return outcome
        }
        for result in results {
            switch result {
            case .found(let record):
                guard case .ok(let memberId) = MemberRecordPlanner.verifyIdentity(record: record, code: code, me: me) else {
                    outcome.ignored += 1
                    continue
                }
                if sawRecord(memberId: memberId, recordName: record.recordName,
                             label: record.label, at: record.modificationDate ?? now) {
                    outcome.seen.append(memberId)
                }
            case .missing(let recordName):
                if noteMissing(recordName: recordName, at: now) {
                    outcome.missing.append(recordName)
                }
            case .failed(let recordName, _):
                outcome.skipped.append(recordName)
            }
        }
        return outcome
    }

    // MARK: - 家長的決定（§3.4 核准卡、§3.5 移除成員）

    /// 家長能對一位成員做的四件事。**每一件都要家長 PIN**（`ParentPINProof`）。
    enum Decision: Sendable, Equatable {
        /// 核准：pending → active。
        case allow
        /// 不允許：pending → removed。
        case deny
        /// 移除已核准的成員：active → removed。
        case remove
        /// PR7 的「重新允許」：removed → pending，重新走一次核准。
        case reallow

        var status: String {
            switch self {
            case .allow: return MemberRosterStatus.active
            case .deny, .remove: return MemberRosterStatus.removed
            case .reallow: return MemberRosterStatus.pending
            }
        }
    }

    enum DecisionOutcome: Sendable, Equatable {
        case changed(status: String)
        case unchanged(status: String)
        /// 名單上沒有這個 memberId（卡片按下去之前家庭被換掉／名單被重建）。
        case unknownMember
    }

    /// 套用家長的決定。
    ///
    /// `proof` 是**只有通過家長 PIN 才拿得到**的憑證（`ParentPINProof.verify`），
    /// 型別層面擋住「忘了驗 PIN 就改名單」——核准等於把整個家庭的資料交出去，
    /// 這是規格 §3.4 明文要求 PIN 的原因。
    @discardableResult
    mutating func apply(_ decision: Decision, memberId: String,
                        proof: ParentPINProof, at now: Date) -> DecisionOutcome {
        guard let index = payload.members.firstIndex(where: { $0.memberId == memberId }) else {
            return .unknownMember
        }
        let target = decision.status
        guard payload.members[index].status != target else {
            return .unchanged(status: target)
        }
        payload.members[index].status = target
        payload.members[index].decidedAt = decision == .reallow ? nil : now
        if target != MemberRosterStatus.active {
            // 不再採納他的修改：下次重新核准時要從頭合併一次（tag 不能留）。
            payload.members[index].absorbedTag = nil
        }
        return .changed(status: target)
    }

    /// §4.6：擴充欄位被舊版重建掉了——名單全部退回 pending，由家長重新核准。
    /// `absorbedTag` 一起清掉：那個 tag 對應的是「舊的那一份 ext」，已經沒有意義了。
    /// 回傳真的被降回 pending 的人數（PR7 的卡片要講「N 位成員要重新允許」）。
    @discardableResult
    mutating func resetAllToPending() -> Int {
        var changed = 0
        for index in payload.members.indices {
            guard payload.members[index].status != MemberRosterStatus.pending else {
                payload.members[index].absorbedTag = nil
                continue
            }
            payload.members[index].status = MemberRosterStatus.pending
            payload.members[index].decidedAt = nil
            payload.members[index].absorbedTag = nil
            payload.members[index].lastMergedAt = nil
            changed += 1
        }
        return changed
    }
}

// MARK: - 家長 PIN 憑證

/// 通過家長 PIN 驗證才拿得到的憑證。
///
/// 刻意做成「private init ＋ 只有一個生產者」：核准／不允許／移除新成員都要它當參數，
/// 所以「忘了驗 PIN」在型別層面就做不出來（和 PR4 用 `ServerBaseline` 擋住基準誤用同一招）。
/// 憑證**不帶任何身分資訊**，只帶驗證時間，讓 UI 可以決定要不要重問。
struct ParentPINProof: Sendable, Equatable {

    let verifiedAt: Date

    private init(verifiedAt: Date) { self.verifiedAt = verifiedAt }

    /// PIN 正確才回憑證。驗證與舊格式升級一律交給既有的 `Family.verifyAndMigratePIN`
    /// （PBKDF2＋salt，並在成功時把 v0.x／v1 的舊雜湊就地升級），這裡不自己比字串。
    static func verify(pin: String, family: Family, now: Date = .now) -> ParentPINProof? {
        guard family.verifyAndMigratePIN(pin) else { return nil }
        return ParentPINProof(verifiedAt: now)
    }
}

// MARK: - 發現查詢的節流（§2.6、§3.4）

/// `MemberDiscovery.<code>`（UserDefaults）。**key 是家庭代碼，不是裝置**：
/// 換家庭要重新計時，不然剛加入的新家庭會被上一個家庭的計時擋住 10 分鐘。
///
/// 這是這個檔案裡唯一碰 UserDefaults 的型別；名單本身（`FamilyRoster`）一格都不存在本機，
/// 正本永遠是 `family-<code>` 上的 `extRosterJSON`。
enum MemberDiscoveryThrottle {

    /// §3.4：距離上次查詢超過 10 分鐘才自動再查一次。
    static let interval: TimeInterval = 600
    /// 「代碼可能外流」的提示保留多久（PR7 顯示用）。
    static let overflowNoticeDays = 7

    /// §3.4 的三種時機。
    enum Trigger: Sendable, Equatable {
        /// 一般的一輪同步：受 10 分鐘節流。
        case syncRound
        /// 手動同步：一定查。
        case manualSync
        /// 建立者打開設定頁的「家庭成員」：一定查。
        case memberScreen
    }

    struct State: Codable, Sendable, Equatable {
        var lastQueryAt: Date?
        /// 上一次查詢有幾筆「不明的加入要求」。
        var lastUnknownCount: Int = 0
        /// 上一次查詢被 resultsLimit 截斷的時間（＝「代碼可能外流」）。
        var lastOverflowAt: Date?
        /// 上一次查詢失敗的診斷代號（no-index／offline…）。**不含代碼、不含 Apple ID**。
        var lastFailure: String?

        init(lastQueryAt: Date? = nil, lastUnknownCount: Int = 0,
             lastOverflowAt: Date? = nil, lastFailure: String? = nil) {
            self.lastQueryAt = lastQueryAt
            self.lastUnknownCount = lastUnknownCount
            self.lastOverflowAt = lastOverflowAt
            self.lastFailure = lastFailure
        }
    }

    static func key(code: String) -> String { "MemberDiscovery.\(code)" }

    static func load(code: String, in defaults: UserDefaults = .standard) -> State {
        guard !code.isEmpty, let data = defaults.data(forKey: key(code: code)),
              let state = try? JSONDecoder().decode(State.self, from: data)
        else { return State() }
        return state
    }

    static func save(_ state: State, code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty, let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key(code: code))
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }

    /// 這一輪要不要跑發現查詢。
    ///
    /// 時鐘往回調（`lastQueryAt` 在未來）也回 true：寧可多查一次，也不要因為使用者
    /// 調過時間就再也查不到新成員。
    static func shouldQuery(code: String, trigger: Trigger, now: Date = .now,
                            in defaults: UserDefaults = .standard) -> Bool {
        guard !code.isEmpty else { return false }
        guard trigger == .syncRound else { return true }
        guard let last = load(code: code, in: defaults).lastQueryAt else { return true }
        let elapsed = now.timeIntervalSince(last)
        return elapsed >= interval || elapsed < 0
    }

    /// 查詢成功：更新計時與上一輪的結果。
    static func noteSuccess(code: String, outcome: FamilyRoster.DiscoveryOutcome,
                            now: Date = .now, in defaults: UserDefaults = .standard) {
        var state = load(code: code, in: defaults)
        state.lastQueryAt = now
        state.lastUnknownCount = outcome.unknownCount
        if outcome.overflow { state.lastOverflowAt = now }
        state.lastFailure = nil
        save(state, code: code, in: defaults)
    }

    /// 查詢失敗（F9 索引沒部署、離線）：**不更新 `lastQueryAt`**，只記診斷。
    /// 不然索引壞掉時會變成每 10 分鐘安靜地失敗一次，使用者永遠看不到原因。
    static func noteFailure(code: String, reason: String,
                            in defaults: UserDefaults = .standard) {
        var state = load(code: code, in: defaults)
        state.lastFailure = reason
        save(state, code: code, in: defaults)
    }

    /// PR7 的提示：最近是不是查到過「不明的加入要求」多到被截斷。
    static func codeMayHaveLeaked(code: String, now: Date = .now,
                                  within days: Int = overflowNoticeDays,
                                  in defaults: UserDefaults = .standard) -> Bool {
        guard let at = load(code: code, in: defaults).lastOverflowAt else { return false }
        return now.timeIntervalSince(at) <= Double(days) * 86_400
    }
}
