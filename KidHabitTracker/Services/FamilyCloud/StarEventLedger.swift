import CryptoKit
import Foundation

// MARK: - 星星事件（SYNC_1.17_SPEC.md §4，1.17 第 4 個 PR）
//
// **純值型別＋純函式**：不碰 CloudKit、不碰 SwiftData、不碰 UserDefaults、不碰檔案系統，
// 也不是 @MainActor——性質測試（§11.2）要用它跑 2,000 個隨機序列，不能被主執行緒序列化。
// 有狀態的那一層是 `StarEventRecorder`（@MainActor），持久化那一層是 `StarEventOutbox`。
//
// 這一層負責四件事：
//   1. 事件格式與 id（§4.1、§4.2）——同一個使用者動作在不同裝置算出同一個 id。
//   2. 「每筆事件只套用一次」的判斷（§4.4 I1–I5），和 PR3 的 `AppliedStarEventSet`／
//      `DecidedStarEventSet` 對接。
//   3. 星星重算（§4.3）——基準 **一律取伺服器值**，V = B + Σδ。
//   4. §4.8「無法解釋的本機差異」的判定（卡片 UI 在 PR7）。

// MARK: - §4.1 資料格式

/// 一般事件與全勤暫存器事件共用一個型別，用 `amount` 是否存在區分（線上格式也照 §4.1 分開寫）。
struct StarEvent: Codable, Sendable, Equatable, Identifiable {

    enum Kind: Sendable, Equatable {
        /// `dCur`／`dTot` 是差額。
        case general
        /// `amount` 是「這次操作之後，這個小孩當天的全勤金額」，**不是差額**。
        case bonusSet
    }

    /// 一般事件＝`UUIDv5(namespace, src)`；bonusset＝每次操作一個隨機 UUID（§4.2）。
    var id: UUID
    var src: String
    var child: UUID
    /// 只用來顯示與排序全勤暫存器，**一般事件的仲裁完全不看它**（加法可交換）。
    /// 記錄時夾到 now＋1 天（§4.1）；建立者端再夾到 modificationDate＋5 分鐘（§4.5、F6）。
    var at: Date
    /// 產生時看到的 extEpoch（§4.4 I4）。
    var ep: String
    /// memberId，或建立者的 `StarEvent.creatorAuthor`。
    var by: String

    // 一般事件
    var dCur: Int = 0
    var dTot: Int = 0
    // 全勤暫存器事件
    var amount: Int?
    /// 實測前必修 C 第二輪（殘留二）：成員在 §6.5（或 §6／§6.4）檢視時**捨棄**的扣星事件
    /// （`rdm:<id>:spend`、`pen:<id>:apply`）。成員不再把它丟掉，而是加上這個標記、留在成員記錄裡：
    /// 建立者的 ledger 把它當成「家長決定略過」記進 extDecidedStarEvents（配對退款跟著略過，淨額 0），
    /// 除非它的配對退款已經套用過（那就跟著套用，淨額同樣是 0）。見 `StarEventLedger.apply` 的第一趟。
    /// 線上格式只在為真時寫 `"discarded": true`；舊版 1.17 讀不懂這個欄位，會把它當一般舊世代事件
    /// （等家長確認、預設略過），方向一樣安全。
    var discarded: Bool = false

    var kind: Kind { amount == nil ? .general : .bonusSet }

    /// 建立者自己記的事件的 `by`。
    static let creatorAuthor = "creator"

    init(id: UUID, src: String, child: UUID, at: Date, ep: String, by: String,
         dCur: Int = 0, dTot: Int = 0, amount: Int? = nil, discarded: Bool = false) {
        self.id = id
        self.src = src
        self.child = child
        self.at = at
        self.ep = ep
        self.by = by
        self.dCur = dCur
        self.dTot = dTot
        self.amount = amount
        self.discarded = discarded
    }

    /// 同一筆事件、加上捨棄標記（id、δ、ep 全部原樣）。
    func markedDiscarded() -> StarEvent {
        var copy = self
        copy.discarded = true
        return copy
    }

    /// 這筆事件是不是成員記的（`by` 不是 `creatorAuthor`）。成員的事件**只可能經過 ledger 進家庭資料**
    /// ——成員寫不進 family-<code>（`_icloud`＝Create），開關關閉期間也不會照 1.16 上傳；建立者的事件
    /// 則可能在開關關閉的那一輪照 1.16 上傳過（見 `StarEventLedger.apply` 第二趟的說明）。
    var isMemberAuthored: Bool { by != StarEvent.creatorAuthor }

    // MARK: 工廠（記錄端）

    /// 一般事件：id 由 src 決定，所以兩台裝置做同一個動作會得到同一個 id（§4.2）。
    /// `at` 在這裡就先夾到 `now + 1 天`（§4.1），呼叫端不必自己記得夾。
    static func general(src: String, child: UUID, dCur: Int, dTot: Int,
                        ep: String, by: String, at: Date = .now, now: Date = .now) -> StarEvent {
        StarEvent(id: StarEventLedger.eventId(src: src), src: src, child: child,
                  at: StarEventLedger.clampedRecordingAt(at, now: now),
                  ep: ep, by: by, dCur: dCur, dTot: dTot)
    }

    /// 全勤暫存器事件：**每次操作一個新 id**，`amount` 是這次操作之後當天的金額（撤銷＝0）。
    /// 同一天可以有很多筆；套用端取 `at` 最新的一筆當目標值（§4.2）。
    static func bonusSet(child: UUID, dayKey: String, amount: Int,
                         ep: String, by: String, opId: UUID = UUID(),
                         at: Date = .now, now: Date = .now) -> StarEvent {
        StarEvent(id: opId,
                  src: StarEventSource.dailyBonusSet(childId: child, day: dayKey),
                  child: child,
                  at: StarEventLedger.clampedRecordingAt(at, now: now),
                  ep: ep, by: by, amount: amount)
    }

    // MARK: 線上格式（§4.1）

    enum CodingKeys: String, CodingKey { case id, src, child, dCur, dTot, at, ep, by, amount, discarded }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        src = try c.decode(String.self, forKey: .src)
        child = try c.decode(UUID.self, forKey: .child)
        at = try c.decode(Date.self, forKey: .at)
        ep = try c.decode(String.self, forKey: .ep)
        by = try c.decode(String.self, forKey: .by)
        amount = try c.decodeIfPresent(Int.self, forKey: .amount)
        dCur = try c.decodeIfPresent(Int.self, forKey: .dCur) ?? 0
        dTot = try c.decodeIfPresent(Int.self, forKey: .dTot) ?? 0
        discarded = try c.decodeIfPresent(Bool.self, forKey: .discarded) ?? false
    }

    /// 一般事件只寫 `dCur`／`dTot`，bonusset 只寫 `amount`（§4.1 的兩個範例）。
    /// `discarded` 只在為真時寫（§4.1 第三個範例；沒有這個標記的事件線上格式和以前逐字相同）。
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(src, forKey: .src)
        try c.encode(child, forKey: .child)
        try c.encode(at, forKey: .at)
        try c.encode(ep, forKey: .ep)
        try c.encode(by, forKey: .by)
        if let amount {
            try c.encode(amount, forKey: .amount)
        } else {
            try c.encode(dCur, forKey: .dCur)
            try c.encode(dTot, forKey: .dTot)
        }
        if discarded { try c.encode(true, forKey: .discarded) }
    }

    // MARK: 整包編解碼（成員記錄的 starEventsJSON／outbox）

    /// **單筆解不開時只丟那一筆**，不要讓一個壞欄位吃掉整個成員的星星（§4.4 I5 的精神）。
    /// 整包解不開（連陣列都不是）時回空陣列並記 issue，失效方向是「退回 1.16 行為」。
    static func decodeList(_ data: Data?, decoder: JSONDecoder = .snapshotDecoder) -> (events: [StarEvent], issues: [String]) {
        guard let data, !data.isEmpty else { return ([], []) }
        guard let boxes = try? decoder.decode([LossyEvent].self, from: data) else {
            return ([], ["starEvents: JSON 解碼失敗（整包）"])
        }
        var events: [StarEvent] = []
        var issues: [String] = []
        for (index, box) in boxes.enumerated() {
            if let event = box.event {
                events.append(event)
            } else {
                issues.append("starEvents[\(index)]: 單筆解碼失敗，已略過")
            }
        }
        return (events, issues)
    }

    static func encodeList(_ events: [StarEvent], encoder: JSONEncoder = .snapshotEncoder) -> Data? {
        try? encoder.encode(events)
    }

    private struct LossyEvent: Decodable {
        let event: StarEvent?
        init(from decoder: Decoder) throws { event = try? StarEvent(from: decoder) }
    }
}

// MARK: - §4.2 src（唯一正本，所有變動點共用）

/// `src` 決定一般事件的 id，所以**每個字元都是相容性合約**：改了就等於全家所有既有事件 id 失效。
enum StarEventSource {

    /// 一般任務核准或部分完成（`PointsService.awardPoints`）。
    /// 用 `assignmentId + 日期` 而不是 instanceId：每台裝置各自產生今日實例，用 instanceId
    /// 會讓兩台核准同一天同一個指派各套用一次（§4.2）。
    static func taskAward(assignmentId: UUID, day: String) -> String {
        "asg:\(assignmentId.uuidString):\(day):award"
    }

    /// `TaskInstance.assignment` 是 optional（`TaskInstance.swift:7`）。拿不到 assignment 時的退路：
    /// 冪等性退化成「以 instanceId 為準」（跨裝置可能各套用一次），但比起 `asg::<day>:award`
    /// （空 id 會讓**不同指派共用同一個 id**、星星整批遺失）安全太多。規格沒有這一條，見 PR 說明。
    static func taskAwardWithoutAssignment(instanceId: UUID) -> String {
        "asgx:\(instanceId.uuidString):award"
    }

    /// 兌換獎勵（`PointsService.redeemReward`）。
    static func rewardSpend(redemptionId: UUID) -> String { "rdm:\(redemptionId.uuidString):spend" }

    /// 兌換被拒退回（`RewardManagementView.swift:159`）。
    static func rewardRefund(redemptionId: UUID) -> String { "rdm:\(redemptionId.uuidString):refund" }

    /// 記約定扣星（`PointsService.applyPenalty`）。δ 要用函式內 clamp 過的 `actual`。
    static func penaltyApply(penaltyId: UUID) -> String { "pen:\(penaltyId.uuidString):apply" }

    /// 補救任務核准（`PointsService.redeemPenalty`，**不走 awardPoints**）。
    static func penaltyMakeup(penaltyId: UUID) -> String { "pen:\(penaltyId.uuidString):makeup" }

    /// 撤銷約定（`PointsService.revokePenalty`）。
    static func penaltyRevoke(penaltyId: UUID) -> String { "pen:\(penaltyId.uuidString):revoke" }

    /// 全勤暫存器（`checkDailyBonus`／`revokeOrAdjustTodayBonus`）。
    static func dailyBonusSet(childId: UUID, day: String) -> String {
        "\(bonusPrefix):\(childId.uuidString):\(day)"
    }

    /// 確認卡［改成 N］［手動輸入］（§4.7、§4.8）。**每次都是新 id，沒有冪等性**——
    /// 按鈕按下要立刻 disable，`record()` 失敗絕不自動重試。
    static func adjustment(_ token: UUID = UUID()) -> String { "adj:\(token.uuidString)" }

    /// vault 復原小孩（§5.3）的事件源格式。`vaultRef` 穩定時這個 src 就是冪等的。
    /// **6b 起復原不記事件**（驗收 B1：「鏡像沒有暫存」≠「記錄上沒有」，補差額事件會雙算），
    /// 目前沒有產品碼寫這種事件；格式保留，套用端把它當一般事件、不需特判。
    static func vaultRestore(childId: UUID, vaultRef: String) -> String {
        "restore:\(childId.uuidString):\(vaultRef)"
    }

    /// 匯入家庭資料帶來的星星差異。同樣沒有冪等性。
    static func familyImport(_ token: UUID = UUID()) -> String { "import:\(token.uuidString)" }

    /// 實測前必修 C：「退回類」事件對應的扣星事件 src——
    /// `rdm:<id>:refund` → `rdm:<id>:spend`；`pen:<id>:revoke`、`pen:<id>:makeup` → `pen:<id>:apply`。
    /// 其他事件（含扣星本身、全勤、`adj:`）回 nil。
    ///
    /// 退回是「把那一筆扣掉的星星還回去」：扣星從來沒有進家庭資料（被家長略過、還在等確認）時，
    /// 退回照單全收就是淨多星（兌換被略過再拒絕、約定被略過再撤銷／補救）。配對規則在
    /// `StarEventLedger.apply` 的兩趟（第一趟：扣星跟著退回之前的結局；第二趟：退回跟著扣星這一輪的結局），
    /// 不變式是「兩筆的淨額一定是 0」（規格 §4.9）。
    ///
    /// **只做字串上的對應，id 段原樣保留、不正規化大小寫**：事件 id 由 src 逐位元組決定
    /// （§4.2），正規化會讓算出來的 id 和扣星那一筆對不上。id 段不是 UUID 的一律回 nil
    /// （沒有配對＝照一般事件處理，不會因為格式怪異就被擋下來）。
    static func pairedDebit(of src: String) -> String? {
        let parts = src.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, UUID(uuidString: String(parts[1])) != nil else { return nil }
        switch (String(parts[0]), String(parts[2])) {
        case ("rdm", "refund"):
            return "rdm:\(parts[1]):spend"
        case ("pen", "revoke"), ("pen", "makeup"):
            return "pen:\(parts[1]):apply"
        default:
            return nil
        }
    }

    /// `pairedDebit(of:)` 的反方向（實測前必修 C 第二輪）：扣星事件 src 對應的退回類 src——
    /// `rdm:<id>:spend` → `[rdm:<id>:refund]`；`pen:<id>:apply` → `[pen:<id>:revoke, pen:<id>:makeup]`。
    /// 其他事件回空陣列。規則同 `pairedDebit(of:)`：id 段原樣保留、不是 UUID 一律回空（兩個方向逐字對稱，
    /// `testPairedCreditsIsTheExactInverseOfPairedDebit` 釘住）。
    static func pairedCredits(of src: String) -> [String] {
        let parts = src.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, UUID(uuidString: String(parts[1])) != nil else { return [] }
        switch (String(parts[0]), String(parts[2])) {
        case ("rdm", "spend"):
            return ["rdm:\(parts[1]):refund"]
        case ("pen", "apply"):
            return ["pen:\(parts[1]):revoke", "pen:\(parts[1]):makeup"]
        default:
            return []
        }
    }

    static let bonusPrefix = "bonusset"

    /// 解析 `bonusset:<childId>:<yyyyMMdd>`。格式不對回 nil（呼叫端當成 malformed 處理）。
    static func parseDailyBonus(_ src: String) -> (child: UUID, day: String)? {
        let parts = src.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == bonusPrefix,
              let child = UUID(uuidString: String(parts[1])) else { return nil }
        let day = String(parts[2])
        guard day.count == 8, day.allSatisfy(\.isNumber) else { return nil }
        return (child, day)
    }
}

// MARK: - 星星值與基準

/// 星星群組的值，和 `FamilySnapshotData.ChildSnap` 的星星三欄對齊
/// （`SnapshotSchema.swift:180-193`，仲裁用自己的時鐘 `starsUpdatedAt`）。
struct StarsValue: Codable, Sendable, Equatable {
    var currentStars: Int
    var totalStarsEarned: Int
    var starsUpdatedAt: Date?

    static let zero = StarsValue(currentStars: 0, totalStarsEarned: 0, starsUpdatedAt: nil)

    init(currentStars: Int, totalStarsEarned: Int, starsUpdatedAt: Date? = nil) {
        self.currentStars = currentStars
        self.totalStarsEarned = totalStarsEarned
        self.starsUpdatedAt = starsUpdatedAt
    }
}

/// **§4.3 的基準 B：只能從「伺服器記錄解碼出來、還沒合併」的快照建構。**
///
/// 這個型別存在的唯一理由是在**型別層面**擋掉「拿本機 store 當基準」這個預設會犯的錯：
/// `PointsService` 八處都把 `starsUpdatedAt = Date()`（:48、:68、:93、:127、:140、:161、:178、:197），
/// 所以本機星星時鐘一定比 canonical 新；`SnapshotMergeService.swift:678-680` 的
/// `starsWinner` 因此**一定保留本機值**，而本機值早就含了 outbox 事件。
/// 拿 `mergeRemote` 之後的值當基準 ＝ 保證重複加星（F1）。
/// 所以這裡**沒有**任何「從一組數值建構」的入口，只有兩條路：伺服器記錄、伺服器快照。
struct ServerBaseline: Sendable, Equatable {

    private(set) var values: [UUID: StarsValue]

    private init(values: [UUID: StarsValue]) { self.values = values }

    /// 正式路徑：`FamilyRecordDTO.dataJSON`（還沒合併）。dataJSON 缺或解不開 → nil，
    /// 這一輪就**不要套用任何事件**（沒有基準就沒有正確答案）。
    init?(serverRecord: FamilyRecordDTO, decoder: JSONDecoder = .snapshotDecoder) {
        guard let decoded = ServerDecodedSnapshot(serverRecord: serverRecord, decoder: decoder) else { return nil }
        self.init(serverSnapshot: decoded)
    }

    /// 已經解碼好的伺服器快照（建立者路線會先解一次，不必解兩遍；性質測試也走這條）。
    ///
    /// 參數型別是 `ServerDecodedSnapshot` 而不是 `FamilySnapshotData`：後者**任何地方都做得出來**，
    /// 包括 `mergeRemote` 之後的本機快照——拿它當基準就是保證重複加星（F1）。
    /// `ServerDecodedSnapshot` 只有一條入口（伺服器記錄的 dataJSON），型別檢查就擋掉了誤用。
    init(serverSnapshot decoded: ServerDecodedSnapshot) {
        var values: [UUID: StarsValue] = [:]
        for child in decoded.snapshot.children {
            guard let id = child.id else { continue }
            values[id] = StarsValue(currentStars: child.currentStars,
                                    totalStarsEarned: child.totalStarsEarned,
                                    starsUpdatedAt: child.starsUpdatedAt)
        }
        self.init(values: values)
    }

    /// §3.2 (g)：成員新建的小孩，星星群組**中和成 0**，星星全部由事件決定。
    /// 基準裡本來就沒有的小孩會自動從 0 起算，這個方法是給「已經在基準裡、但要強制歸零」用的。
    func neutralizing(childIds: Set<UUID>) -> ServerBaseline {
        guard !childIds.isEmpty else { return self }
        var copy = values
        for id in childIds { copy[id] = .zero }
        return ServerBaseline(values: copy)
    }

    /// 等家長決定刪除（parked，`PendingChildDeletions`）的小孩已經不在 dataJSON 裡，但 1.17 最後一次
    /// 寫出去的星星群組還記在記錄的 `extStarsWritten`（規格 §2.3、§4.7；設計 §5.5）。家長按［保留］那一輪
    /// 他回到匯出快照、dataJSON 卻沒有他——沒有這一份，ledger 會拿 0 當 B[child]，held 住的事件
    /// 套上去就變成「0 ＋ δ」，他原本的星星整組遺失（F2，驗收複驗發現）。
    ///
    /// **只補 dataJSON 沒有的小孩**，dataJSON 有的一律以 dataJSON 為準。
    ///
    /// 這是「伺服器記錄、伺服器快照」之外的**第三條入口**，但仍然只吃伺服器記錄上的東西：產品碼唯一的
    /// 呼叫點是 `CreatorServerState.init`，餵的是 `FamilyRecordExtras.decode(from:)` 從這一筆記錄的
    /// `extStarsWritten` 解出來的值（上一輪從 B 寫出去的，`CreatorPublishPlanner.starsWritten(of:carrying:…)`
    /// 的來源參數就是 `ServerBaseline`）。參數型別是 `StarsWrittenEntry`——本機 store 的 `StarsValue`
    /// 要進來得先手動包一層，而那樣的呼叫點在建立者路線一個都沒有；「不從本機數值建構」靠這條
    /// 呼叫點約束守住，不是靠型別完全擋死。
    func merging(recorded: [UUID: StarsWrittenEntry]) -> ServerBaseline {
        guard !recorded.isEmpty else { return self }
        var copy = values
        for (id, entry) in recorded where copy[id] == nil { copy[id] = entry.starsValue }
        return ServerBaseline(values: copy)
    }
}

/// 「**從伺服器記錄的 dataJSON 解出來、還沒合併**」的快照。
///
/// 存在的唯一理由是給 `ServerBaseline` 一個型別層面的守門員：`FamilySnapshotData`
/// 到處都做得出來（`SnapshotExportService` 的本機匯出、`mergeRemote` 的合併結果……），
/// 而那些值早就含了 outbox 事件——拿來當 §4.3 的基準 B ＝ 每一輪都把自己的事件再加一次（F1）。
/// 這個 wrapper 沒有可以從外面呼叫的 `init`，只有下面這一條「吃 `FamilyRecordDTO`」的路，
/// 所以 PR6a 想把合併後的快照塞進來時**編譯就會失敗**。
///
/// `snapshot` 本身是可讀的：建立者路線解一次之後，合併與基準共用同一份，不必解兩遍。
struct ServerDecodedSnapshot: Sendable {

    let snapshot: FamilySnapshotData

    /// 唯一的建構子，而且是 private——宣告了它，Swift 就不會再合成 memberwise init。
    private init(snapshot: FamilySnapshotData) { self.snapshot = snapshot }

    /// dataJSON 缺或解不開 → nil，呼叫端這一輪不要套用任何事件。
    init?(serverRecord: FamilyRecordDTO, decoder: JSONDecoder = .snapshotDecoder) {
        guard let data = serverRecord.dataJSON,
              let snapshot = try? decoder.decode(FamilySnapshotData.self, from: data) else { return nil }
        // 1.17.4 D0：同一個小孩 id 只留一筆（舊版跨 Family 匯出的同 id 多筆）。基準 B、§4.7 的 current 與建立者
        // 合併都吃這一份，只改這一處就三邊一致。
        self.init(snapshot: snapshot.collapsingDuplicateChildren())
    }
}

/// 事件 ＋「建立者第一次看到它的伺服器時間」。
/// 年齡一律以 `serverSeenAt` 為準，不以成員給的 `at` 為準——`at` 可能被調快的時鐘拉到未來（§4.4 I3）。
struct DatedStarEvent: Sendable, Equatable {
    var event: StarEvent
    /// 成員記錄的 `modificationDate`；建立者自己 outbox 裡的事件用 now。
    var serverSeenAt: Date

    init(event: StarEvent, serverSeenAt: Date) {
        self.event = event
        self.serverSeenAt = serverSeenAt
    }
}

// MARK: - 套用的輸入與輸出

/// 星星時鐘要不要前推（§4.3）。
enum StarClockPolicy: Sendable, Equatable {
    /// 建立者上傳用：V ≠ B 的小孩把 `starsUpdatedAt` 推成 `max(伺服器時間, B 的時鐘 + 1 秒)`，
    /// 這樣 1.13／1.16 在最後寫入者勝時會採用新值。伺服器時間＝建立者本機 now 扣掉量到的時鐘偏差
    /// （`StarApplyInput.serverClock`，1.17.1 第二輪 E），沒有就退回本機 now。
    case advanceWhenChanged
    /// 顯示與本機寫回用：時鐘照 canonical，不要憑空製造比 canonical 新的時鐘
    /// （否則下一輪自己會把自己判成 §4.8 的無法解釋差異）。
    case keepCanonical
}

struct StarApplyInput: Sendable {

    /// B：**只能是伺服器值**（型別層面保證）。
    var base: ServerBaseline
    /// 這一輪的候選事件（成員記錄 starEventsJSON ∪ 本機 outbox）。
    var candidates: [DatedStarEvent]
    /// A：已套用集合（§4.4 I1 單調）。
    var applied: AppliedStarEventSet
    /// 家長已經決定過的事件（套用／略過）。
    var decided: DecidedStarEventSet
    /// 全勤暫存器（§4.2）。
    var register: DailyBonusRegister
    /// 目前的 extEpoch；`ep` 不同的事件不自動套用（§4.4 I4）。
    var epoch: String
    /// §4.6：家長在確認卡上對**舊世代事件**按了［套用］的 id。
    /// 這些 id 的 `ep` 檢查被跳過，其餘（A、已決定、年齡、小孩、上限）一律照走。
    ///
    /// 有這個入口，PR6a 就不必在 ledger 外面自己加星——那是 F1 最容易出現的地方。
    /// 呼叫端把家長的選擇同時寫進 `extDecidedStarEvents`（applied），下一輪就不會再問一次。
    var approvedOldGenerationIds: Set<UUID>
    /// A 的保留期；接受窗口＝保留期 − 30（§2.3 縮減時兩者一起縮）。
    var retentionDays: UInt32
    var now: Date
    /// 這一輪匯出快照裡的小孩（**不含** `PendingChildDeletions`：等家長決定刪除的小孩不算「已知」，
    /// 兩條路線同一條規則——建立者 `CreatorRoundContent.knownChildIds`、成員 `recalculateLocalStars`）。
    /// 不在這裡的小孩，事件留成 `heldForMissingChild`、不進 A（I5）。
    var knownChildIds: Set<UUID>
    var clockPolicy: StarClockPolicy
    /// 全勤的日期換算曆法，和記錄端用的是同一套（`DailyBonusRegister.dayKey`）。
    var calendar: Calendar
    /// 規格 §9 F27 (e)：這一筆記錄上的開關關閉紀錄（`ExtSyncState.closeHistory`）。第二趟用它判斷建立者記的退回是不是在
    /// 最後一次關閉之前記的。建立者路線傳記錄上的值；其他呼叫端（結算、成員重算、顯示）候選裡沒有「同一個退回 id
    /// 另有成員的一份」，傳不傳結果都一樣，預設 `.none`（照舊）。
    var closeHistory: SwitchCloseHistory
    /// 1.17.1 第二輪（D）：成員端的顯示值（只吃這台自己還沒有結局的事件）不套接受窗口——事件的年齡只由建立者以
    /// 成員記錄的伺服器時間判（記錄每 30 天會被重寫，建立者那邊一直是新的）；成員端拿 `at` 估年齡、90 天就從顯示值
    /// 拿掉，會在建立者久未開啟時讓星星先掉、建立者開了又回來（F2）。建立者套用一律 false。
    var ignoresAcceptanceWindow: Bool
    /// 1.17.1 第二輪（E）：建立者前推星星時鐘用的「伺服器現在時間」估計值＝本機 now − 量到的時鐘偏差
    /// （`CreatorClockSkew`；只在偏差超過 `MemberMergeGate.clockSkewAllowance` 時給，沒給＝照舊用 now）。
    /// 給了的時候，B 的時鐘落在它的未來超過容忍也一併拉回（見 `apply` 的時鐘那一段）。用建立者本機 now 的話，建立者裝置時鐘快 Δ 時 canonical 的時鐘落在成員的「未來」：
    /// 成員本機剛加的星在 ③ 的最後寫入者勝被蓋回舊值（要到 ⑥a 才補回），同 Apple ID 1.16 裝置鏡射來的星星也在 ③ 就被
    /// 蓋掉（F4）。nil＝沒量過，退回 `now`。
    ///
    /// 不直接用「讀到的記錄的 modificationDate ＋ 1 秒」（規格原文）：那是**上一次**寫入的時間，建立者久未開啟時是好幾天前，
    /// 前推出來的時鐘比成員與 1.16 裝置這段期間的本機修改都舊——1.16 裝置不再採用新值、同 Apple ID 的 1.16 兄弟會把舊值
    /// 寫回去（§4.7 舊版覆寫）；連續兩次發布在一秒內時又會落在未來一秒。
    var serverClock: Date?

    init(base: ServerBaseline,
         candidates: [DatedStarEvent],
         applied: AppliedStarEventSet = AppliedStarEventSet(),
         decided: DecidedStarEventSet = DecidedStarEventSet(),
         register: DailyBonusRegister = DailyBonusRegister(),
         epoch: String,
         approvedOldGenerationIds: Set<UUID> = [],
         retentionDays: UInt32 = AppliedStarEventSet.defaultRetentionDays,
         now: Date = .now,
         knownChildIds: Set<UUID>,
         clockPolicy: StarClockPolicy = .advanceWhenChanged,
         calendar: Calendar = .current,
         closeHistory: SwitchCloseHistory = .none,
         ignoresAcceptanceWindow: Bool = false,
         serverClock: Date? = nil) {
        self.base = base
        self.candidates = candidates
        self.applied = applied
        self.decided = decided
        self.register = register
        self.epoch = epoch
        self.approvedOldGenerationIds = approvedOldGenerationIds
        self.retentionDays = retentionDays
        self.now = now
        self.knownChildIds = knownChildIds
        self.clockPolicy = clockPolicy
        self.calendar = calendar
        self.closeHistory = closeHistory
        self.ignoresAcceptanceWindow = ignoresAcceptanceWindow
        self.serverClock = serverClock
    }
}

/// 夾到 0 的紀錄（§4.3）：建立者要寫進 `extDeletionLogJSON`（kind＝`starsClamped`）並出卡片。
struct ClampedStars: Sendable, Equatable {
    var child: UUID
    var lostCurrent: Int
    var lostTotal: Int
}

/// `apply` 的結果。**每一筆候選事件都會落在其中一個桶子裡**（§4.4 I5：事件不會靜默消失），
/// 單元測試 `testEveryCandidateLandsInExactlyOneBucket` 就是在驗這件事。
struct StarApplyResult: Sendable, Equatable {

    /// V：要寫進「準備上傳的快照」的值。
    var values: [UUID: StarsValue] = [:]
    /// 要加進 A 的 id → 建立者第一次看到的日子（`ExtDay`）。
    var newlyApplied: [UUID: UInt32] = [:]
    /// 套用順序（決定性；性質測試的不變式 (c) 直接檢查這個陣列沒有重複）。
    var appliedOrder: [UUID] = []
    /// 套用後的全勤暫存器。
    var register: DailyBonusRegister = DailyBonusRegister()

    var clamped: [ClampedStars] = []
    /// `ep` ≠ 目前 epoch：等家長確認，預設［略過］（§4.6）。
    var needsConfirmation: [StarEvent] = []
    /// 年齡超過接受窗口（以 `serverSeenAt` 計）。
    var expired: [StarEvent] = []
    /// 小孩不在這台（刪除中或永久刪除）：事件保留、不進 A（I5）。
    var heldForMissingChild: [StarEvent] = []
    /// A 已達 8,000 上限：停止接受新事件，**不修剪窗口內的 id**（§2.3）。
    var refusedAtCapacity: [StarEvent] = []
    /// 超過暫存器保留天數的 bonusset。1.17.1 第二輪（H）：**不再是另一個桶子**——它們照常套用（暫存器裡還有那一格就照常扣，
    /// 沒有才當一般事件、δ＝那一天最後一筆的金額，`StarEventLedger.applyBonusSets`），同時也在 `newlyApplied`
    /// （或其他照常的桶子）裡；這裡只留一份診斷清單（成員狀態卡的「全勤獎勵超過 7 天還沒合併」）。以前直接丟在這裡、不套用也不進 A：建立者超過 7 天沒開，
    /// 成員那幾天的全勤星就靜默消失（成員顯示值走同一個過濾，B1）。
    var staleBonus: [StarEvent] = []
    /// bonusset 的 src 解不開，或 src 裡的小孩和 `child` 欄位不一致。
    var malformed: [StarEvent] = []
    /// 進了 A 但沒有造成差額的 bonusset（亂序的舊操作、或同一批的輸家）。診斷用。
    var supersededBonus: [StarEvent] = []
    /// id 已經在 A 裡（重放；§4.4 I3）。
    var skippedAlreadyApplied: [StarEvent] = []
    /// 家長已經決定過（套用或略過）。
    var skippedAlreadyDecided: [StarEvent] = []
    /// **同一輪裡出現第二次的 id**：兩台裝置對同一個動作各記了一筆（同一個 src ⇒ 同一個 id），
    /// 但 δ 可能不同。§4.2：以第一個被套用的 δ 為準，後面的直接丟掉。
    /// 少了這一道，同一輪同時讀到兩台的事件就會加兩次（F1）。
    var skippedDuplicateInBatch: [StarEvent] = []
    /// 實測前必修 C：退回類事件（`StarEventSource.pairedDebit(of:)`），對應的扣星**已被略過**
    /// （`extDecidedStarEvents` 是 skipped、而且不在 A；或這一輪才跟著略過，見下面兩個桶子）——扣星從來
    /// 沒有進家庭資料，退回也不能進。結局＝和扣星一樣是略過：呼叫端（建立者 planner）要在同一次寫入裡
    /// 把這些 id 以 skipped 寫進 `extDecidedStarEvents`，成員看到就從 outbox 移除（§4.4 I5）。
    var skippedWithPairedDebit: [StarEvent] = []
    /// 實測前必修 C：對應的扣星**還在這一批裡、這一輪沒有被套用**（等家長確認、小孩刪除中、過期、
    /// A 滿了……）：退回跟著等——不套用、不進 A、不記決定，也不上舊世代卡（卡片只讓家長決定扣星那一筆），
    /// 扣星有了結局之後的那一輪再判斷。事件留在 outbox 與成員記錄裡（I5）。
    var waitingForPairedDebit: [StarEvent] = []
    /// 實測前必修 C 第二輪：扣星事件，它的配對退回**已經被家長略過**（在舊世代卡上單獨按了［略過］，
    /// 當時找不到扣星）——扣星跟著略過，淨額 0。同 `skippedWithPairedDebit`，呼叫端以 skipped 記進已決定清單。
    var skippedWithPairedCredit: [StarEvent] = []
    /// 實測前必修 C 第二輪（殘留二）：成員在 §6.5 檢視時捨棄的扣星（`StarEvent.discarded`）。結局＝略過
    /// （呼叫端記進已決定清單），配對退回跟著略過。它的配對退回已經套用過時不會落在這裡——那一筆扣星照樣套用。
    var skippedDiscardedByMember: [StarEvent] = []

    /// 這一輪由配對規則衍生、要以 skipped 寫進 `extDecidedStarEvents` 的事件（三個桶子合起來）。
    var pairSkipped: [StarEvent] { skippedWithPairedDebit + skippedWithPairedCredit + skippedDiscardedByMember }

    /// 實測前必修 C 第三輪：這一輪**因為配對的另一筆已經有結局而不過世代檢查**的事件 id（`admit(_:followingPair: true)`：
    /// 扣星跟著已套用的退回、退回跟著同一輪收下或核准的扣星、成員記的退回）——不論這一輪被收下（`newlyApplied`），
    /// 還是因為小孩刪除中、過期、A 滿了而先落在別的桶子。它們的結局由配對的另一筆決定：呼叫端**不可以**把家長在
    /// 舊世代卡上對它按的［略過］記進已決定清單（卡片是更早那一輪出的）——記了就永遠擋住它，兌換＋拒絕（或約定＋
    /// 撤銷／補救）的淨額不再是 0，小孩復原後才看得到（性質測試種子 1464、1559）。
    /// 不是桶子、只是標記：每一筆仍然落在上面某一個桶子裡。
    var followingPair: Set<UUID> = []
}

// MARK: - StarEventLedger

enum StarEventLedger {

    // MARK: §4.2 UUIDv5

    /// **永久凍結。改了等於全家所有既有事件 id 失效（＝會重複加星）。**
    ///
    /// 產生方式：`UUIDv5(namespace: DNS, name: "starevent.diandian.austinweng.com")`。
    /// `testNamespaceConstantIsTheFrozenValue` 會用同一條公式重算一次，確認這個常數沒被手改。
    static let namespace = UUID(uuidString: "F6AA0D8C-3CAA-5C89-BE76-4B8F7F9B993E")!

    /// RFC 4122 的 DNS namespace（只有測試與上面那個常數的推導會用到）。
    static let dnsNamespace = UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!

    /// 一般事件的 id。同一個 src 在任何裝置、任何時間都得到同一個 UUID。
    static func eventId(src: String) -> UUID { uuidV5(namespace: namespace, name: src) }

    /// RFC 4122 §4.3 的 UUIDv5（Foundation 沒有，用 CryptoKit 的 `Insecure.SHA1` 自己實作）。
    /// `name` 一律以 UTF-8 取位元組，**不做任何 Unicode 正規化**——正規化會讓同一個 src
    /// 在不同 OS 版本算出不同 id。
    static func uuidV5(namespace: UUID, name: String) -> UUID {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data(ExtBinary.bytes(of: namespace)))
        hasher.update(data: Data(name.utf8))
        var digest = Array(hasher.finalize())            // 20 B
        digest[6] = (digest[6] & 0x0F) | 0x50            // version 5
        digest[8] = (digest[8] & 0x3F) | 0x80            // variant RFC 4122
        return ExtBinary.uuid(from: digest[0 ..< 16]) ?? UUID()
    }

    // MARK: 日期與時間夾限

    /// 全勤與任務的 `yyyyMMdd`。實作只有一份（`DailyBonusRegister.dayKey`），這裡只是轉呼叫。
    ///
    /// 切日的那一刻仍然和 `TaskSchedulerService` 的去重規則一致：那邊用 `startOfDay`／
    /// `isDate(_:inSameDayAs:)`，日界線只看時區，不看曆法識別碼；這裡換掉的只是「標籤」。
    ///
    /// **曆法固定是公曆、只沿用時區**：裝置把行事曆設成民國曆／和曆／佛曆時，
    /// 同一天會算出 01150921／00080921／25690921，同一個使用者動作在兩台裝置上
    /// 就得到不同的 `src` → 不同的事件 id → 重複加星（F1）；字串比大小的暫存器 cutoff
    /// 還會把成員的全勤事件判成過期（F2）。理由與例子寫在 `DailyBonusRegister.dayKey`。
    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        DailyBonusRegister.dayKey(for: date, calendar: calendar)
    }

    /// 記錄端（§4.1）：`at` 超過 now＋1 天就改成 now。
    static func clampedRecordingAt(_ at: Date, now: Date) -> Date {
        at > now.addingTimeInterval(86_400) ? now : at
    }

    /// 建立者端（§4.5、F6）：再夾到「這筆記錄的伺服器時間＋5 分鐘」。
    static func clampedServerAt(_ at: Date, serverSeenAt: Date) -> Date {
        min(at, serverSeenAt.addingTimeInterval(300))
    }

    /// 接受窗口（§4.4 I3）：以 `serverSeenAt` 計，窗口＝保留期 − 30 天。
    static func isWithinAcceptanceWindow(serverSeenAt: Date, now: Date,
                                         retentionDays: UInt32 = AppliedStarEventSet.defaultRetentionDays) -> Bool {
        // F13：任一端的時間早於 epochStart＝裝置時鐘設錯（成員端的 serverSeenAt 是自己的 `at`），視為窗口內。
        if ExtDay.isBeforeEpoch(now) || ExtDay.isBeforeEpoch(serverSeenAt) { return true }
        let today = ExtDay.day(for: now)
        let seen = ExtDay.day(for: serverSeenAt)
        guard today > seen else { return true }
        return today - seen <= AppliedStarEventSet.acceptanceWindowDays(retentionDays: retentionDays)
    }

    /// 1.17.1 第二輪（H）：全勤事件裡，日期已經在暫存器保留天數之外的那幾筆（成員狀態卡的診斷計數）。
    /// 它們仍會被套用（`applyBonusSets` 當一般事件），只是提醒家長「建立家庭的裝置超過 7 天沒合併」。
    static func lateBonusEvents(_ events: [StarEvent], now: Date, calendar: Calendar = .current) -> [StarEvent] {
        let cutoff = bonusCutoffDayKey(now: now, calendar: calendar)
        return events.filter { event in
            guard event.kind == .bonusSet, let parsed = StarEventSource.parseDailyBonus(event.src) else { return false }
            return parsed.day < cutoff
        }
    }

    /// 暫存器保留天數之外的 `yyyyMMdd`（和 `DailyBonusRegister.prune` 同一條線）。
    static func bonusCutoffDayKey(now: Date,
                                  keepingDays: Int = DailyBonusRegister.defaultKeepingDays,
                                  calendar: Calendar = .current) -> String {
        let gregorian = DailyBonusRegister.gregorian(like: calendar)
        let cutoffDate = gregorian.date(byAdding: .day, value: -(max(keepingDays, 1) - 1), to: now) ?? now
        return DailyBonusRegister.dayKey(for: cutoffDate, calendar: gregorian)
    }

    // MARK: §4.3 套用與重算

    /// **V = B + Σδ(這一輪新套用的事件)**，B 一律是伺服器值（型別層面由 `ServerBaseline` 保證）。
    ///
    /// 純函式：同樣的輸入永遠得到同樣的輸出，而且和候選事件的順序無關
    /// （加法可交換；排序只是為了讓 `appliedOrder`、上限取捨與 log 具決定性）。
    ///
    /// 呼叫端（PR6a）要記住 §4.4 I2：`values` 與 `newlyApplied` 必須在**同一次條件寫入**裡
    /// 一起寫出去，寫入成功之後才改本機 store。
    static func apply(_ input: StarApplyInput) -> StarApplyResult {
        var result = StarApplyResult()
        result.values = input.base.values
        result.register = input.register

        // 1. 過濾（順序固定，讓結果可重現）
        var survivors: [DatedStarEvent] = []
        var acceptedIds: Set<UUID> = []
        /// 這一輪由配對規則略過的 id（`pairSkipped` 三個桶子）：批內重複與第二趟的配對判斷都要看得到。
        var pairSkippedIds: Set<UUID> = []
        var projectedAppliedCount = input.applied.count
        let bonusCutoff = bonusCutoffDayKey(now: input.now, calendar: input.calendar)
        let ordered = input.candidates.sorted(by: isOrderedBefore)

        /// A／批內重複／已決定三道之後的其餘六道（世代、年齡、小孩、全勤格式、全勤過期、A 上限）；
        /// 全部通過就收進 survivors。
        ///
        /// - Parameter followingPair: 實測前必修 C 第二輪——這一筆的結局已經由配對的另一筆決定
        ///   （退回跟著已套用的扣星、扣星跟著已套用的退回），**不再單獨經過世代檢查**：它不會上舊世代卡，
        ///   家長沒有機會單獨對它按［略過］而讓兌換＋拒絕（或約定＋撤銷／補救）的淨額不是 0。
        ///   其餘五道（年齡、小孩、全勤格式、全勤過期、A 上限）照走——那幾道是全體事件共用的規則。
        func admit(_ dated: DatedStarEvent, followingPair: Bool = false) {
            let event = dated.event
            if followingPair { result.followingPair.insert(event.id) }
            if !followingPair, event.ep != input.epoch, !input.approvedOldGenerationIds.contains(event.id) {
                result.needsConfirmation.append(event); return
            }
            if !input.ignoresAcceptanceWindow,
               !isWithinAcceptanceWindow(serverSeenAt: dated.serverSeenAt, now: input.now,
                                         retentionDays: input.retentionDays) {
                result.expired.append(event); return
            }
            guard input.knownChildIds.contains(event.child) else {
                result.heldForMissingChild.append(event); return
            }
            if event.kind == .bonusSet {
                guard let parsed = StarEventSource.parseDailyBonus(event.src), parsed.child == event.child else {
                    result.malformed.append(event); return
                }
                // 1.17.1 第二輪（H）：暫存器窗口之外的全勤事件照常收下（年齡仍由上面的接受窗口以伺服器時間計），
                // 在 `applyBonusSets` 當一般事件套用；這裡只記一份診斷。
                if parsed.day < bonusCutoff { result.staleBonus.append(event) }
            }
            guard projectedAppliedCount < AppliedStarEventSet.capacity else {
                result.refusedAtCapacity.append(event); return
            }
            projectedAppliedCount += 1
            acceptedIds.insert(event.id)
            survivors.append(dated)
        }

        // 第一趟：退回類事件（有配對扣星的，`StarEventSource.pairedDebit(of:)`）只先過 A／批內重複／
        // 已決定三道——它自己的結局要看配對扣星在**這一批**的結局，而扣星可能排在它後面。
        //
        // 扣星事件（有配對退回的，`StarEventSource.pairedCredits(of:)`）在這一趟就看配對退回**之前**的結局
        // （實測前必修 C 第二輪；退回在這一批的結局反過來跟著扣星，所以只看 A 與已決定清單）：
        //   退回已套用（在 A，或家長按過［套用］）→ 扣星跟著套用、不上舊世代卡（殘留一：退回比扣星先到，
        //                                        例如家長在建立者手機拒絕兌換時成員的扣星還沒到）
        //   退回已被略過                         → 扣星跟著略過
        //   成員在 §6.5 捨棄了這筆扣星（`discarded`）→ 略過（殘留二），除非家長在舊世代卡上按過［套用］
        //   其餘                                 → 照一般規則（舊世代的等家長確認）
        var credits: [(dated: DatedStarEvent, debitId: UUID)] = []
        for dated in ordered {
            let event = dated.event
            if input.applied.contains(event.id) { result.skippedAlreadyApplied.append(event); continue }
            if acceptedIds.contains(event.id) || pairSkippedIds.contains(event.id) {
                result.skippedDuplicateInBatch.append(event); continue
            }
            if input.decided.decision(for: event.id) != nil { result.skippedAlreadyDecided.append(event); continue }
            if let debitId = pairedDebitId(of: event) {
                credits.append((dated: dated, debitId: debitId)); continue
            }
            if event.kind == .general, !StarEventSource.pairedCredits(of: event.src).isEmpty {
                switch pairedCreditsStatus(ofDebit: event, input: input) {
                case .applied:
                    admit(dated, followingPair: true); continue
                case .skipped:
                    result.skippedWithPairedCredit.append(event)
                    pairSkippedIds.insert(event.id); continue
                case .undecided:
                    if event.discarded, !input.approvedOldGenerationIds.contains(event.id) {
                        result.skippedDiscardedByMember.append(event)
                        pairSkippedIds.insert(event.id); continue
                    }
                }
            }
            admit(dated)
        }

        // 第二趟（實測前必修 C）：退回類事件跟著配對扣星走，和先後順序無關——
        //   扣星略過了（含這一輪才跟著略過的）→ 退回也略過（呼叫端記進已決定清單）
        //   扣星還在這一批等                 → 退回跟著等（不套用、不上舊世代卡）
        //   扣星扣過了                       → 退回照常；以下三種**不再單獨過世代檢查**（第二輪必須修）：
        //       · 扣星是這一輪一起收下的（家長剛在卡片上按了［套用］，或扣星是目前世代）
        //       · 家長對扣星按過［套用］（已決定清單記成 applied）
        //       · 退回是成員記的
        //     建立者自己記的舊世代退回、扣星又是更早就照一般規則扣過的，仍然上卡片讓家長決定：它可能是開關
        //     關閉那一輪還沒發布、已經照 1.16 上傳過的（§7.3「開啟變成關閉」），自動套用就是重複加星。
        //   哪裡都找不到（開關關閉時代的舊兌換：扣星已照 1.16 直接進家庭資料）→ 照常退；成員記的退回同樣
        //     不過世代檢查（它不可能照 1.16 上傳過），建立者的舊世代退回照舊上卡片。
        let candidateIds = Set(ordered.map(\.event.id))
        // 同一筆退回可能同時有成員與建立者各記一份（兩邊都按了拒絕：同一個 src ⇒ 同一個 id）。只要有一份是
        // 成員記的，就照成員的規則——兩份各走各的規則會讓同一個 id 一份上卡片、一份被套用。
        let memberCreditIds = Set(credits.filter { $0.dated.event.isMemberAuthored }.map(\.dated.event.id))
        // 規格 §9 F27 (e)（開啟雙向前必修）：例外是建立者那一份在**最後一次關閉之前**記的（舊世代、`ep` 不是關閉之後才
        // 出現的 epoch，`SwitchCloseHistory.isBeforeLastClose`）——它的效果可能已經在關閉期間照 1.16 上傳進了家庭資料
        // （那一次交代不出來、沒結算），照成員的規則自動套用就是再加一次（性質測試排查種子 3028 的那一類，淨多 cost 顆）。
        // 這種 id **整個**照建立者的舊世代退回處理（F25：扣星更早就扣過的上卡、預設略過；跟著同一輪收下或核准的扣星、
        // 扣星已被略過、扣星還在等，都照建立者那一份的規則）；成員那幾份由建立者那一份代表（批內重複），家長在卡上的
        // 決定就是整個 id 的結局。代價同 F25 (1)：效果其實沒上傳過時，預設略過淨少（寧可少）。
        let preCloseCreatorCreditIds = Set(credits.filter { credit in
            let event = credit.dated.event
            return !event.isMemberAuthored && event.ep != input.epoch && input.closeHistory.isBeforeLastClose(event.ep)
        }.map(\.dated.event.id))
        for credit in credits {
            let event = credit.dated.event
            if acceptedIds.contains(event.id) || pairSkippedIds.contains(event.id) {
                result.skippedDuplicateInBatch.append(event); continue
            }
            if event.isMemberAuthored, preCloseCreatorCreditIds.contains(event.id) {
                result.skippedDuplicateInBatch.append(event); continue
            }
            let memberAuthored = memberCreditIds.contains(event.id) && !preCloseCreatorCreditIds.contains(event.id)
            switch pairedDebitStatus(credit.debitId, input: input, acceptedIds: acceptedIds,
                                     pairSkippedIds: pairSkippedIds, candidateIds: candidateIds) {
            case .skipped:
                result.skippedWithPairedDebit.append(event)
                pairSkippedIds.insert(event.id)
            case .pending:
                result.waitingForPairedDebit.append(event)
            case .applied(let settledTogether):
                admit(credit.dated, followingPair: settledTogether || memberAuthored)
            case .notFound:
                // 扣星還沒到，但同一筆約定的另一筆退回（撤銷與補救配同一筆扣星）已經被略過：扣星之後到時會跟著
                // 略過（第一趟），這一筆也跟著略過——否則兩筆退回一略過、一套用，扣星怎麼判都不是淨額 0。
                if pairedCreditsStatus(creditIds: siblingCreditIds(of: event), input: input) == .skipped {
                    result.skippedWithPairedDebit.append(event)
                    pairSkippedIds.insert(event.id)
                } else {
                    admit(credit.dated, followingPair: memberAuthored)
                }
            }
        }
        // 第二趟收進來的退回排回決定性的順序（`appliedOrder`、log 與沒有配對規則時一致）。
        survivors.sort(by: isOrderedBefore)

        // 2. 一般事件：直接加。加法可交換，夾到 0 留到最後一起做。
        for dated in survivors where dated.event.kind == .general {
            let event = dated.event
            var value = result.values[event.child] ?? .zero
            value.currentStars += event.dCur
            value.totalStarsEarned += event.dTot
            result.values[event.child] = value
            result.newlyApplied[event.id] = ExtDay.day(for: dated.serverSeenAt)
            result.appliedOrder.append(event.id)
        }

        // 3. 全勤暫存器：每個 (child, day) 取「夾限後 at 最新」的一筆當目標值（§4.2）。
        //    暫存器窗口之外的日子（第二輪 H）：不寫回暫存器；暫存器裡還有那一格就照常扣（1.17.2 P3-3），
        //    沒有那一格才當一般事件，δ＝那一天最後一筆的金額。
        applyBonusSets(survivors.filter { $0.event.kind == .bonusSet }, cutoff: bonusCutoff, into: &result)

        // 4. 夾到 0（§4.3）：全部加完才夾，**不要邊加邊夾**（邊加邊夾就變成順序相依）。
        //    再處理星星時鐘。
        for child in result.values.keys.sorted(by: ExtBinary.less) {
            guard var value = result.values[child] else { continue }
            let baseValue = input.base.values[child] ?? .zero
            var lostCurrent = 0
            var lostTotal = 0
            if value.currentStars < 0 { lostCurrent = -value.currentStars; value.currentStars = 0 }
            if value.totalStarsEarned < 0 { lostTotal = -value.totalStarsEarned; value.totalStarsEarned = 0 }
            if lostCurrent > 0 || lostTotal > 0 {
                result.clamped.append(ClampedStars(child: child, lostCurrent: lostCurrent, lostTotal: lostTotal))
            }
            let changed = value.currentStars != baseValue.currentStars
                || value.totalStarsEarned != baseValue.totalStarsEarned
            if input.clockPolicy == .advanceWhenChanged {
                if let serverNow = input.serverClock {
                    // 1.17.1 第二輪（E）：這台時鐘已知偏快——用伺服器時間的估計，不用本機 now（F4）。B 的時鐘在伺服器時間的
                    // 未來超過容忍（＝這台之前用偏快的時鐘寫的）就**拉回**伺服器時間，值沒變的小孩也一樣：不然 V 永遠得比 B 新，
                    // canonical 的時鐘一直留在成員的未來。只動時鐘、值不變，已經採用 B 的裝置值本來就一樣。
                    let baseClock = baseValue.starsUpdatedAt ?? .distantPast
                    let futureBase = baseClock > serverNow.addingTimeInterval(MemberMergeGate.clockSkewAllowance)
                    if futureBase {
                        // 審查 P2-3 (b)：只抵銷量到的偏差、不多拉——不早於「B 的時鐘 − 偏差」。B 是更快的時鐘寫的時候，
                        // 拉回之後仍可能比伺服器時間新，那一段留給下一輪。
                        let skew = max(0, input.now.timeIntervalSince(serverNow))
                        value.starsUpdatedAt = max(serverNow, baseClock.addingTimeInterval(-skew))
                    } else if changed {
                        value.starsUpdatedAt = max(serverNow, baseClock.addingTimeInterval(1))
                    }
                } else if changed {
                    let bumped = (baseValue.starsUpdatedAt ?? .distantPast).addingTimeInterval(1)
                    value.starsUpdatedAt = max(input.now, bumped)
                }
            }
            result.values[child] = value
        }

        return result
    }

    /// 所有已啟用的 1.17 裝置**顯示與本機 store** 應該用的值（§4.3 第二段）：
    /// canonical ＋ 自己的待套用事件。和 `apply` 共用同一套過濾，但不寫 A、不寫暫存器，
    /// 星星時鐘照 canonical（`clockPolicy` 強制成 `.keepCanonical`）。
    static func displayValues(_ input: StarApplyInput) -> [UUID: StarsValue] {
        var display = input
        display.clockPolicy = .keepCanonical
        return apply(display).values
    }

    // MARK: §4.8 無法解釋的本機星星差異

    /// 本機值和「canonical ＋ 自己的待套用事件」對不起來：很可能是同一個 Apple ID 上的另一台裝置（1.16，或還沒發布的
    /// 1.17）改的。**這一輪不要覆蓋這個小孩的星星**——除非呼叫端的出處判定（`SelfWrittenStars`，本機值＝這台自己最後
    /// 寫的值）說這個差異是自己造成的。
    ///
    /// 1.17.1 第二輪（E）：**不再比時鐘**。以前要求「本機時鐘比 canonical 新」：建立者裝置時鐘快的時候 canonical 的時鐘
    /// 落在未來，這個條件永遠不成立，§4.8 對鏡射來的星星（F18）的保護整個失效、被 ⑥a／發布靜默覆寫（F4）。
    /// 「是不是自己寫的」本來就只靠出處判定，時鐘不是必要條件。`canonical` 參數保留（呼叫端與性質測試的形狀不變）。
    ///
    /// 唯一的例外是本機時鐘**等於** canonical 的時鐘：那是 1.17 照 canonical 時鐘重算寫回的值（⑥a、發布寫回、§6 重算，
    /// §4.3 的 keepCanonical），不是任何一台裝置改星星的結果（`PointsService` 一律寫 now，1.16 也是）——交代得出來，
    /// 照常覆蓋（被建立者略過的事件退回去的「幽靈星星」就是這一種）。
    static func isUnexplained(local: StarsValue, canonical: StarsValue, expected: StarsValue) -> Bool {
        guard local.currentStars != expected.currentStars
                || local.totalStarsEarned != expected.totalStarsEarned else { return false }
        if let localClock = local.starsUpdatedAt, localClock == canonical.starsUpdatedAt { return false }
        return true
    }

    /// 寬限期：30 分鐘**而且**至少經過 2 輪成功讀取 family-<code>，之後才出確認卡（卡片在 PR7）。
    static func needsConfirmation(_ diff: UnexplainedStarDiff, now: Date,
                                  grace: TimeInterval = UnexplainedStarDiff.defaultGrace,
                                  minimumReads: Int = UnexplainedStarDiff.minimumReads) -> Bool {
        guard diff.successfulReadsSince >= minimumReads else { return false }
        return now.timeIntervalSince(diff.firstSeenAt) >= grace
    }

    // MARK: - 實測前必修 C：退回與扣星配對

    /// 退回類事件對應的扣星事件 id（`StarEventSource.pairedDebit(of:)` 的 UUIDv5）。
    /// 全勤暫存器事件與其他一般事件回 nil。
    static func pairedDebitId(of event: StarEvent) -> UUID? {
        guard event.kind == .general, let debit = StarEventSource.pairedDebit(of: event.src) else { return nil }
        return eventId(src: debit)
    }

    /// 扣星事件的配對退回 id（`StarEventSource.pairedCredits(of:)` 的 UUIDv5）。不是扣星回空陣列。
    static func pairedCreditIds(of event: StarEvent) -> [UUID] {
        guard event.kind == .general else { return [] }
        return StarEventSource.pairedCredits(of: event.src).map { eventId(src: $0) }
    }

    private enum PairedDebitStatus: Equatable {
        /// 扣星扣過了。`settledTogether`：扣星是**這一輪一起收下的**，或家長對它按過［套用］
        /// （已決定清單是 applied）——退回跟著它，不再單獨過世代檢查（實測前必修 C 第二輪）。
        case applied(settledTogether: Bool)
        case skipped
        case pending
        case notFound
    }

    /// 配對扣星這一輪的結局。**先看 A**：扣星進過 A 就是扣過了，就算已決定清單另外記了略過也一樣
    /// （家長對已套用的舊世代事件按［略過］不會把星星退回去，退回照常才對得上帳）。
    private static func pairedDebitStatus(_ debitId: UUID, input: StarApplyInput,
                                          acceptedIds: Set<UUID>, pairSkippedIds: Set<UUID>,
                                          candidateIds: Set<UUID>) -> PairedDebitStatus {
        if acceptedIds.contains(debitId) { return .applied(settledTogether: true) }
        let decision = input.decided.decision(for: debitId)
        if input.applied.contains(debitId) { return .applied(settledTogether: decision == .applied) }
        switch decision {
        case .applied?: return .applied(settledTogether: true)
        case .skipped?: return .skipped
        case nil: break
        }
        // 扣星這一輪才跟著配對規則略過（退回先被略過、成員在 §6.5 捨棄）。
        if pairSkippedIds.contains(debitId) { return .skipped }
        // 扣星在這一批、這一輪卻沒有被套用（等家長確認、小孩刪除中、過期、A 滿了……）。
        if candidateIds.contains(debitId) { return .pending }
        // 哪裡都找不到：開關關閉時代的舊兌換／約定（沒有扣星事件，扣星已照 1.16 進了家庭資料），
        // 或扣星在 A 裡已經超過保留期被修剪（很久以前扣過的），或扣星還在別台裝置的 outbox（之後到的時候
        // 由第一趟的「退回已套用 → 扣星跟著套用」接住，淨額一樣是 0）。
        return .notFound
    }

    private enum PairedCreditsStatus: Equatable { case applied, skipped, undecided }

    /// 扣星事件的配對退回**在這一輪之前**的結局（第一趟用；退回在這一批的結局反過來跟著扣星）。
    private static func pairedCreditsStatus(ofDebit debit: StarEvent, input: StarApplyInput) -> PairedCreditsStatus {
        pairedCreditsStatus(creditIds: pairedCreditIds(of: debit), input: input)
    }

    /// 任何一筆退回已套用（在 A，或已決定清單是 applied）→ `.applied`，優先於略過；
    /// 否則任何一筆退回已被略過（已決定清單是 skipped、不在 A）→ `.skipped`。
    private static func pairedCreditsStatus(creditIds: [UUID], input: StarApplyInput) -> PairedCreditsStatus {
        guard !creditIds.isEmpty else { return .undecided }
        if creditIds.contains(where: { input.applied.contains($0) || input.decided.decision(for: $0) == .applied }) {
            return .applied
        }
        if creditIds.contains(where: { input.decided.decision(for: $0) == .skipped }) {
            return .skipped
        }
        return .undecided
    }

    /// 同一筆扣星的全部退回 id（含這一筆自己；由退回自己的 src 反推，不必拿到扣星事件本身）。
    private static func siblingCreditIds(of credit: StarEvent) -> [UUID] {
        guard let debitSrc = StarEventSource.pairedDebit(of: credit.src) else { return [] }
        return StarEventSource.pairedCredits(of: debitSrc).map { eventId(src: $0) }
    }

    // MARK: - 內部

    /// 決定性排序：先看伺服器時間，再看 id 的位元組。
    private static func isOrderedBefore(_ lhs: DatedStarEvent, _ rhs: DatedStarEvent) -> Bool {
        if lhs.serverSeenAt != rhs.serverSeenAt { return lhs.serverSeenAt < rhs.serverSeenAt }
        return ExtBinary.less(lhs.event.id, rhs.event.id)
    }

    private struct BonusKey: Hashable {
        var child: UUID
        var day: String
    }

    /// §4.2 的四個步驟。**同一批的每一筆 id 都要進 A（贏家與輸家都進）**，
    /// 否則輸家會永遠留在成員的 outbox（違反 I5）。
    ///
    /// 1.17.1 第二輪（H）：`day < cutoff`（暫存器保留天數之外）的那一格**不寫回暫存器**（寫了也會在這一次發布的修剪裡被丟掉）。
    ///
    /// 1.17.2（P3-3）：窗口外的日子**暫存器裡還有那一格就照常用**——記錄上的暫存器是以「上次發布」的時間修剪的，
    /// 建立者上次發布時那一格往往還在；同一天的全勤在第一次套用之後被調高（先 +2 後改 +3、第二筆超過 7 天才到），
    /// 照常扣掉那一格才是 δ＝1，以前一律當沒有那一格，δ 會算成整個 3（多加星）。過時的判斷（贏家不比那一格新 → δ＝0）
    /// 也照常。只有暫存器裡**沒有**那一格（已經被更晚的一次發布修剪掉）才當**一般事件**：拿不到「之前套用過多少」，
    /// 就以「沒有套用過」計，δ＝這一批夾限後 `at` 最新那一筆的金額（同一天先設 2 再撤銷成 0，贏家是 0，δ＝0，不會把兩筆
    /// 都加上去）。兩端同一條規則：建立者套用、成員顯示都走這個函式。
    ///
    /// 剩下的已知邊角：同一天的前一筆已經被套用、而且之後建立者又發布過一次（那一次的修剪把格子丟掉了），後一筆才到，
    /// 後一筆的 δ 仍會多算前一筆的金額（暫存器沒有那一格可扣）。
    private static func applyBonusSets(_ events: [DatedStarEvent], cutoff: String,
                                       into result: inout StarApplyResult) {
        guard !events.isEmpty else { return }

        var groups: [BonusKey: [(dated: DatedStarEvent, at: Date)]] = [:]
        for dated in events {
            guard let parsed = StarEventSource.parseDailyBonus(dated.event.src) else { continue }
            let key = BonusKey(child: parsed.child, day: parsed.day)
            // 1. 每筆的 at 先夾到 min(at, 伺服器時間 + 5 分鐘)
            groups[key, default: []].append((dated: dated,
                                             at: clampedServerAt(dated.event.at, serverSeenAt: dated.serverSeenAt)))
        }

        for key in groups.keys.sorted(by: { lhs, rhs in
            lhs.child == rhs.child ? lhs.day < rhs.day : ExtBinary.less(lhs.child, rhs.child)
        }) {
            guard let batch = groups[key] else { continue }
            // 2. 取夾限後 at 最大的一筆；同時間用 id 的位元組比大小（決定性 tie-break）
            guard let winner = batch.max(by: { lhs, rhs in
                lhs.at == rhs.at ? ExtBinary.less(lhs.dated.event.id, rhs.dated.event.id) : lhs.at < rhs.at
            }) else { continue }

            // P3-3：窗口外的日子也先看暫存器——有那一格就照常扣（只是不寫回），沒有才當一般事件（slot＝nil）。
            let stale = key.day < cutoff
            let slot = result.register.byChild[key.child]?[key.day]
            // PR3 寫出的舊 JSON 沒有 `at`（解出 nil）→ 視為 .distantPast，照常被新事件決定。
            let slotAt = slot?.at ?? .distantPast

            // 3. 這一格已經被更新的操作決定過 → 整批視為過時：δ = 0
            if slot != nil, winner.at <= slotAt {
                result.supersededBonus.append(contentsOf: batch.map { $0.dated.event })
            } else {
                let target = winner.dated.event.amount ?? 0
                let delta = target - (slot?.amount ?? 0)
                var value = result.values[key.child] ?? .zero
                value.currentStars += delta
                value.totalStarsEarned += delta
                result.values[key.child] = value
                if !stale {
                    result.register.set(DailyBonusRegister.Slot(amount: target,
                                                                opId: winner.dated.event.id,
                                                                at: winner.at),
                                        childId: key.child, dayKey: key.day)
                }
                result.supersededBonus.append(contentsOf: batch
                    .filter { $0.dated.event.id != winner.dated.event.id }
                    .map { $0.dated.event })
            }

            // 4. 這一批的每一筆 id 都進 A
            for entry in batch.sorted(by: { isOrderedBefore($0.dated, $1.dated) }) {
                result.newlyApplied[entry.dated.event.id] = ExtDay.day(for: entry.dated.serverSeenAt)
                result.appliedOrder.append(entry.dated.event.id)
            }
        }
    }
}

// MARK: - §4.8 的持久狀態（存在 `UnexplainedStars.<code>`，UserDefaults；§2.6）

struct UnexplainedStarDiff: Codable, Sendable, Equatable {

    /// 寬限期 30 分鐘。
    static let defaultGrace: TimeInterval = 30 * 60
    /// 而且至少經過 2 輪成功讀取 family-<code>。
    static let minimumReads = 2

    var childId: UUID
    var firstSeenAt: Date
    var successfulReadsSince: Int
    var localValue: StarsValue
    var canonicalPlusPending: StarsValue
    /// PR7 §2.2：家長按過［加進家庭］的時間。**旗標不清**（事件套用發布後 canonical 追上，
    /// 差異消失才照既有規則清），但卡片不再顯示、也不能再按一次（每按一次都是一筆新的
    /// `adj:` 事件，按兩次＝星星加兩次）。optional：舊資料解出來是 nil（照常出卡）。
    var decidedAt: Date?

    init(childId: UUID, firstSeenAt: Date, successfulReadsSince: Int = 1,
         localValue: StarsValue, canonicalPlusPending: StarsValue, decidedAt: Date? = nil) {
        self.childId = childId
        self.firstSeenAt = firstSeenAt
        self.successfulReadsSince = successfulReadsSince
        self.localValue = localValue
        self.canonicalPlusPending = canonicalPlusPending
        self.decidedAt = decidedAt
    }

    /// 差額（本機 − 預期）。卡片文案用：「這台『X』的星星和家庭資料差 ＋3」。
    var currentDelta: Int { localValue.currentStars - canonicalPlusPending.currentStars }
    var totalDelta: Int { localValue.totalStarsEarned - canonicalPlusPending.totalStarsEarned }
}
