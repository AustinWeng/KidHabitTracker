import Foundation
@testable import KidHabitTracker

// MARK: - 1.17 §11.2 性質測試：星星不重複、不遺失
//
// 這個模擬器隨機產生「使用者動作序列」，讓多台裝置亂序送達、重放、衝突、被舊版覆寫，
// 最後在所有裝置同步到靜止之後，拿**使用者動作的總和**去對帳 canonical 的星星值。
//
// 三條鐵律（違反就是這個檔案寫錯了，不是程式寫錯了）：
//   1. **標準答案只由使用者動作決定**，不呼叫 `StarEventLedger` 算任何預期值。
//      δ 一律用 1.16 的公式（`PointsService` 的 streakBonus／max(1, base/2)／min(stars, currentStars)）
//      在**那台裝置當下的本機值**上算出來。
//   2. **星星怎麼變是正式程式碼算的**：`StarEventLedger.apply`／`displayValues`／
//      `isUnexplained`／`SnapshotMergeService.merge` 都直接呼叫，模擬器不重寫任何公式。
//   3. **例外要事先講清楚**：每一筆標準答案在「動作發生的當下」就決定它算不算數
//      （`SimExpectation`），不是事後看程式跑出什麼再回填。唯二的事後調整是
//      `clampAdjust`（夾到 0，由 ledger 自己回報 `ClampedStars`）與
//      `legacyAdjust`（1.16 最後寫入者勝，由模擬器自己執行的寫入算出來），兩者都有明確出處。
//
// 世界模型（設計 §5.1）：
//
//   SimServer（family-<code>）
//     stars[child] ── ext*：A（已套用）／已決定／全勤暫存器／epoch／generation／changeTag
//        ▲                        ▲
//        │ 條件寫入（changeTag 不符就整個作廢）
//        │                        │
//   建立者 Apple ID               │ 讀
//     ├─ 1.17-A  outbox ──────────┤       成員 Apple ID ×2~3
//     ├─ 1.17-B  outbox ──────────┤         ├─ 1.17-1  outbox ──┐
//     └─（選配）1.16 ── 最後寫入者勝 ┘         ├─（選配）1.17-2 ──┤─► 成員記錄 starEventsJSON
//         同一個 Apple ID 的裝置共用本機 store  └─（選配）1.16 ─────┘   （建立者讀它來套用）
//         （私有庫鏡射）→ §4.8 的差異就是從這裡長出來的
//
// 收斂後檢查的不變式：
//   (a)  canonical ＝ 初始值 ＋ Σ生效的使用者動作 ＋ 全勤最終金額 ＋ 夾到 0 的補償 ＋ 1.16 覆寫
//        （每一次伺服器變動之後都檢查一次，失敗會停在出事的那一步）
//   (b)  每個使用者動作都有結局：生效／被家長決定／小孩被刪而保留／1.16 本機限定
//   (b') 被套用的事件一定對得上一筆「算數」的標準答案（模型自檢，見 `commit`）
//   (b'') 實測前必修 C：ledger 因為「配對扣星已略過」而跟著略過的退回（拒絕兌換的退回、撤銷約定、
//        補救），標準答案一定不算數（`pairedDebitSkipped`：退回記下時扣星已被略過，或扣星被略過時
//        退回還沒套用）。配對關係由動作本身記（拒絕的是哪一筆兌換），不用受測的對應表。
//   (b''') 同上：套用的退回，它配的扣星若就在同一批候選裡卻沒被套用，退回應該跟著等（不准先套用）。
//   (c)  同一個事件 id 不會被套用兩次
//   (d)  收斂後每台已啟用的 1.17 顯示值 ＝ canonical，否則一定是「沒有任何待送出事件」
//        的純顯示落差，而且一定會出 §4.8 的確認卡（不會靜默遺失）
//   (e)  乾淨序列零容忍：不准有任何例外、任何夾到 0、任何 1.16 覆寫
//   (f)  曆法不可以改變事件身分：同一時區、不同行事曆設定（公曆／民國曆／和曆／佛曆）的兩台，
//        同一個使用者動作必須算出同一個 `yyyyMMdd`（M1；見 `checkDayKeyIgnoresCalendar`）
//
// 隨機的維度：步數、小孩數、成員 Apple ID 數與裝置數、有沒有 1.16、每台裝置的**曆法與時區**、
// 動作種類與順序、送達順序、條件寫入衝突、家長決定。
//
// 實測前必修 C 的可見性：拒絕兌換、撤銷約定、核准補救只能按在**看得到**的兌換／約定上（`canSee`）——
// 做的那一台馬上看得到，同一個 Apple ID 的其他裝置等那一台同步過（私有庫鏡射），其他 Apple ID 等建立者
// 讀到它的扣星事件、發布進家庭資料。
//
// 已知殘留（`SimStats.creditsAppliedBeforeDebitSkip`，算進標準答案、不算失敗）：退回在配對扣星**到建立者
// 這一台之前**就被套用，之後扣星（舊世代）被家長略過——典型是建立者的另一台裝置在換世代後、自己第一次
// 同步前記了扣星（只在它自己的 outbox、另一台建立者裝置讀不到），另一台先把退回套用了。產品碼在扣星
// 被略過的那一刻分不出它的效果有沒有經 1.16 最後寫入者勝進過家庭資料，所以沒有自動補救，寫在交接說明。
//
// 沒有模擬的東西（有各自的測試，列在 PR 說明）：
//   - `StarEventRecorder` 的兩階段提交與 outbox 寫入失敗 → `StarEventRecorderTests`。
//   - outbox 的 fsync 與檔案損毀 → `StarEventRecorderTests`／`StarEventOutbox`。
//   - 事件年齡過期（90 天）與 A 的容量上限 → `StarEventLedgerTests`（序列只有幾小時）。
//   - 冷啟動到第一輪同步之間的 priming 空窗（設計 §3.2）→ `StarEventRecorderTests`。

// MARK: - 可重現亂數

/// SplitMix64：固定種子 → 固定序列。**刻意不用 `SystemRandomNumberGenerator`**，
/// 否則失敗的序列重跑不出來（設計 §5.1）。
struct SplitMix64: RandomNumberGenerator {

    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        guard range.lowerBound < range.upperBound else { return range.lowerBound }
        let span = UInt64(range.upperBound - range.lowerBound) &+ 1
        return range.lowerBound + Int(next() % span)
    }

    /// `percent` 的機率為真。
    mutating func chance(_ percent: Int) -> Bool { int(1 ... 100) <= percent }

    mutating func pick<T>(_ items: [T]) -> T { items[int(0 ... (items.count - 1))] }

    /// 決定性 UUID：兩個 64-bit 亂數拼成 16 bytes，種子相同就一模一樣。
    mutating func uuid() -> UUID {
        let hi = next()
        let lo = next()
        var b = [UInt8](repeating: 0, count: 16)
        for i in 0 ..< 8 { b[i] = UInt8(truncatingIfNeeded: hi >> (8 * UInt64(i))) }
        for i in 0 ..< 8 { b[8 + i] = UInt8(truncatingIfNeeded: lo >> (8 * UInt64(i))) }
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

// MARK: - 組態

struct SimConfig {

    var seed: UInt64
    var steps: Int
    var childCount: Int
    /// 成員 Apple ID 的數量（每個 1 到 2 台裝置）。
    var memberAppleIDs: Int
    /// 建立者 Apple ID 上多一台 1.16。
    var creatorHasLegacy: Bool
    /// 哪一個成員 Apple ID 上多一台 1.16（nil ＝ 沒有）。
    var memberWithLegacy: Int?
    /// 乾淨序列（§11.2 (e)）：沒有 1.16、沒有換世代、沒有舊版重建、沒有刪小孩、
    /// 沒有跨時區、沒有讀不到 AppConfig、沒有家長略過，而且**扣星一律先確認全家預算夠**
    /// 所以不會夾到 0。這種序列對 (a) 零容忍：canonical 必須等於使用者動作的總和，一顆不差。
    var clean: Bool

    /// 依種子隨機產生一組組態。30% 是乾淨序列（設計 §5.3 的建議）。
    static func random(seed: UInt64) -> SimConfig {
        var rng = SplitMix64(seed: seed &* 0x2545_F491_4F6C_DD1D &+ 0x9E37_79B9)
        let clean = rng.chance(30)
        let memberCount = rng.int(2 ... 3)
        return SimConfig(
            seed: seed,
            steps: rng.int(50 ... 200),
            childCount: rng.int(1 ... 3),
            memberAppleIDs: memberCount,
            creatorHasLegacy: clean ? false : rng.chance(45),
            memberWithLegacy: clean ? nil : (rng.chance(35) ? rng.int(0 ... (memberCount - 1)) : nil),
            clean: clean
        )
    }
}

// MARK: - 標準答案

/// 這一筆使用者動作在對帳時算不算數，以及為什麼不算。**在動作發生的當下就決定**。
enum SimExpectation: String {
    /// 應該生效，而且只生效一次。
    case shouldApply
    /// 同一個 src 已經有人做過（同一天同一個指派兩台都核准）：同一個 id，只套用一次。
    case duplicateSource
    /// 同一個 id、兩台 δ 不同：以第一個被套用的為準（§4.2 已知取捨）。
    case sameIdDifferentDelta
    /// 家長在確認卡上選了［略過］。
    case parentSkipped
    /// `ep` 不等於目前的 extEpoch（換世代或舊版重建），預設不自動套用。
    case oldGeneration
    /// F19：跨時區兩台算出不同的 `yyyyMMdd`，各套用一次。**會進 canonical**，是已知限制。
    case crossTimezone
    /// 1.16 裝置的本機變動：沒有事件，只有它自己寫回雲端時才會進 canonical（記在 legacyAdjust）。
    case legacyLocalOnly
    /// 事件指到的小孩已被刪除：事件保留、不套用（I5）。小孩復原後會被改回 `shouldApply`。
    case childDeleted
    /// 實測前必修 C：退回類事件（拒絕兌換的退回、撤銷約定、補救），對應的扣星被家長略過——
    /// 那一筆扣星從來沒有進家庭資料，退回也不算數（兌換＋拒絕、扣星＋撤銷的淨額是 0）。
    /// 在「退回記下的當下扣星已經被略過」與「扣星被略過的當下、退回還沒套用」兩個時間點決定，
    /// 都是使用者動作（家長的決定）本身，不看 ledger 算出什麼。
    case pairedDebitSkipped

    /// 只有這兩種會進 canonical。
    var counts: Bool { self == .shouldApply || self == .crossTimezone }
}

struct SimTruthEntry {
    let seq: Int
    let child: UUID
    let deviceLabel: String
    /// bonusset 以外的事件都有 id；1.16 的本機變動沒有事件。
    let eventId: UUID?
    let dCur: Int
    let dTot: Int
    /// 非 nil ＝ 全勤暫存器事件。對帳時用 `bonusAmount`（當天最終金額），不用 δ。
    let bonusDay: String?
    let bonusAmount: Int?
    var expectation: SimExpectation
    let describe: String

    var counts: Bool { expectation.counts }
}

// MARK: - 世界

private struct SimAssignment {
    let id: UUID
    let child: UUID
    /// `TaskInstance.maxPoints`。
    let base: Int
    /// 部分完成與否**固定在指派上**，不是每次核准擲骰子。
    ///
    /// 理由：`asg:<指派>:<日期>:award` 的 id 只由指派和日期決定，如果同一個 key 在 A 台是完成
    /// （`base + streakBonus`）、在 B 台是部分完成（`max(1, base/2)`），δ 就會不一樣，
    /// 「標準答案」會變成「看哪一台先送到」——那是規格 §4.2 明講的已知取捨，不該混進
    /// 隨機序列裡稀釋掉對帳的精確度。這一條改用 `actDuplicateApprove(divergent: true)`
    /// 在「第一筆已經進 A」之後單獨製造，並由 `StarSimulatorTests` 的手寫情境釘住。
    let partial: Bool
}

private struct SimRedemption {
    let id: UUID
    let child: UUID
    let cost: Int
    /// 實測前必修 C 的可見性（`StarSimulator.canSee`）：兌換的那一台裝置與它的 Apple ID。
    var origin: SimOrigin
    /// 建立者已經讀到這筆兌換的扣星事件（和兌換內容在同一筆成員記錄／同一台建立者裝置），
    /// 兌換從此在家庭資料裡、其他 Apple ID 也看得到（見 `commit`）。
    var published = false
}

/// 實測前必修 C：一筆兌換／約定是在哪一台裝置做的，那一台同步過了沒。
///
/// 現實裡「看得到」的時機：做的那一台馬上看得到；同一個 Apple ID 的另一台要等私有庫鏡射——
/// 和那一台自己的同步是同一個上線時機（每次改動都會觸發同步），所以模型成「那一台同步過之後」；
/// 其他 Apple ID 要等建立者讀到它、發布進家庭資料（`published`）。
private struct SimOrigin {
    let device: Int
    let appleID: Int
    var synced = false
}

private struct SimPenalty {
    let id: UUID
    let child: UUID
    /// 實際扣掉的星星（建立那一刻 clamp 過的值）。
    let stars: Int
    let makeupValue: Int
    var giveBack: Int?
    var revoked = false
    /// 同 `SimRedemption.origin`。
    var origin: SimOrigin
    /// 同 `SimRedemption.published`。
    var published = false
}

private enum SimDeviceKind {
    case creator117
    case member117
    case legacy116

    var isEnabled117: Bool { self != .legacy116 }
}

private final class SimDevice {
    let index: Int
    let appleID: Int
    let kind: SimDeviceKind
    let label: String
    /// 這台裝置「設定 → 一般 → 語言與地區」裡的行事曆與時區，每台各自隨機
    /// （見 `randomDeviceCalendar()`）。曆法識別碼是 M1 的維度，時區是 F19 的維度。
    var calendar: Calendar
    /// 這台自己的 outbox（已 commit 的事件）。
    var outbox: [StarEvent] = []
    /// 產生事件時看到的 extEpoch。換世代之後、這台還沒同步之前會是舊的。
    var sessionEpoch: String = ""
    /// §4.6 的 AppliedMirror：建立者裝置把 A／已決定／全勤暫存器鏡在本機，
    /// 舊版重建記錄時用來還原。
    var appliedMirror = AppliedStarEventSet()
    var decidedMirror = DecidedStarEventSet()
    var registerMirror = DailyBonusRegister()
    /// 鏡像裡的 `extStarsWritten`（設計 §5.5）：被刪／park 的小孩不在 dataJSON 裡之後，只剩它記得
    /// 他的 canonical 星星；舊版重建把 ext 洗掉時從這裡還原。
    var starsWrittenMirror: [UUID: StarsValue] = [:]
    /// 讀不到 AppConfig 的那幾步：保守起見整輪同步什麼都不做（事件留在 outbox）。
    var blockedUntilStep = -1

    init(index: Int, appleID: Int, kind: SimDeviceKind, label: String, calendar: Calendar) {
        self.index = index
        self.appleID = appleID
        self.kind = kind
        self.label = label
        self.calendar = calendar
    }
}

private final class SimAppleID {
    let index: Int
    let isCreator: Bool
    /// 事件的 `by`。
    let author: String
    /// 這個 Apple ID 的本機 store（同一個 Apple ID 的裝置靠私有庫鏡射共用，§11.2）。
    var localStars: [UUID: StarsValue] = [:]
    /// `StreakRecord.lastDailyBonusAmount`：這個 Apple ID 看到的「今天已發的全勤金額」。
    var bonusLocal: [String: Int] = [:]
    /// `TaskInstance.pointsAwarded == 0` 的本機守門：已經發過星的 (指派, 日期)。
    var awarded: Set<String> = []
    var deniedRedemptions: Set<UUID> = []
    var makeupDone: Set<UUID> = []
    var revokeDone: Set<UUID> = []
    /// 成員記錄的 starEventsJSON（建立者沒有）。
    var memberEvents: [StarEvent] = []
    var memberModified: Date
    /// 給 `replayOldMemberRecord` 用的歷史版本。
    var memberHistory: [(events: [StarEvent], modified: Date)] = []
    var devices: [Int] = []
    /// §4.8 的無法解釋差異。
    var unexplained: [UUID: UnexplainedStarDiff] = [:]

    init(index: Int, isCreator: Bool, author: String, now: Date) {
        self.index = index
        self.isCreator = isCreator
        self.author = author
        self.memberModified = now
    }
}

private struct SimServer {
    /// 每個小孩的 canonical 星星值。**不在 dataJSON 裡的小孩（`absentFromDataJSON`）也留著**——對應
    /// 產品碼 `extStarsWritten` 的基準暫存（設計 §5.5）：被刪／park 的小孩從發布那一輪起不在 dataJSON，
    /// 家長按［保留］（`actRestoreChild`）之後、下一次建立者發布之前，B 只能從這裡補回。
    /// 舊版重建（ext 洗掉）會連這一份一起洗掉，靠鏡像還原。
    var stars: [UUID: StarsValue] = [:]
    /// 最近一次寫出去的 dataJSON **沒有**哪些小孩：每一次寫 dataJSON（建立者發布、1.16 寫回、舊版重建）
    /// 都重設成當時被刪／park 的集合。復原後、下一次發布之前小孩仍在這裡——這正是產品碼
    /// 「B 沒有他、只剩 extStarsWritten 記得他」的那一輪。
    var absentFromDataJSON: Set<UUID> = []
    var applied = AppliedStarEventSet()
    var decided = DecidedStarEventSet()
    var register = DailyBonusRegister()
    var epoch = ""
    var generation: Int64 = 1
    var changeTag = 0
    var modified: Date
    /// 舊版重建記錄之後仍然有 dataJSON，但 ext* 全空（§4.6 第 1 條）。
    var hasDataJSON = true
}

private struct SimAdjust {
    var cur = 0
    var tot = 0
}

// MARK: - 結果

struct SimResult {
    var seed: UInt64
    var config: SimConfig
    var failures: [String] = []
    var trace: [String] = []
    var stats = SimStats()

    var passed: Bool { failures.isEmpty }

    /// 失敗時印給人看的完整重播資料。
    func report() -> String {
        var lines: [String] = []
        lines.append("種子 \(seed)（重跑：STAR_PROPERTY_SEED=\(seed)）")
        lines.append("組態：步數 \(config.steps)、小孩 \(config.childCount)、成員 Apple ID \(config.memberAppleIDs)、"
                     + "建立者有 1.16＝\(config.creatorHasLegacy)、成員有 1.16＝\(config.memberWithLegacy.map(String.init) ?? "無")、"
                     + "乾淨序列＝\(config.clean)")
        lines.append("—— 失敗的不變式 ——")
        lines.append(contentsOf: failures.map { "  ✗ \($0)" })
        lines.append("—— 可重播的動作序列 ——")
        lines.append(contentsOf: trace.map { "  \($0)" })
        return lines.joined(separator: "\n")
    }
}

struct SimStats {
    var starActions = 0
    var events = 0
    var applies = 0
    var conflicts = 0
    var clamps = 0
    var legacyWrites = 0
    var generationFlips = 0
    var extrasLosses = 0
    var parentDecisions = 0
    var unexplainedDiffs = 0
    var heldEvents = 0
    /// 收斂之後仍然留著的 §4.8 差異（純顯示落差，沒有任何待送出的事件）。見 PR 說明的發現 3。
    var staleClockDiffs = 0
    /// §5.4 的延遲刪除（`actDeleteChildHeld`）掛號次數。
    var heldChildDeletes = 0
    /// §5.3 的 vault 復原（`actRestoreFromVault`）成功次數。
    var vaultRestores = 0
    /// 實測前必修 C：ledger 因為配對扣星已略過而跟著略過的退回筆數（`skippedWithPairedDebit`）。
    var pairedSkips = 0
    /// 實測前必修 C：退回等配對扣星結局的次數（`waitingForPairedDebit`，同一筆可能等好幾輪）。
    var pairedWaits = 0
    /// 實測前必修 C 的已知殘留：退回在配對扣星**到建立者之前**就被套用（同一個 Apple ID 的另一台裝置
    /// 在扣星那台還沒同步前按了拒絕／撤銷），之後扣星換世代、被略過——這一筆退回照樣算數（淨多星）。
    var creditsAppliedBeforeDebitSkip = 0

    mutating func add(_ other: SimStats) {
        starActions += other.starActions
        events += other.events
        applies += other.applies
        conflicts += other.conflicts
        clamps += other.clamps
        legacyWrites += other.legacyWrites
        generationFlips += other.generationFlips
        extrasLosses += other.extrasLosses
        parentDecisions += other.parentDecisions
        unexplainedDiffs += other.unexplainedDiffs
        heldEvents += other.heldEvents
        staleClockDiffs += other.staleClockDiffs
        heldChildDeletes += other.heldChildDeletes
        vaultRestores += other.vaultRestores
        pairedSkips += other.pairedSkips
        pairedWaits += other.pairedWaits
        creditsAppliedBeforeDebitSkip += other.creditsAppliedBeforeDebitSkip
    }
}

// MARK: - 模擬器

final class StarSimulator {

    // MARK: 固定時間與曆法

    /// 2026-09-21 12:00:00 UTC。刻意挑 UTC 正午：UTC+14 會落到「隔天」，
    /// 跨時區動作（F19）才一定算出不同的 `yyyyMMdd`。
    ///
    /// **這裡的 `.gregorian` 不是「裝置設定」，不隨機**：它在定義一個絕對時刻，
    /// 同樣的 `year: 2026` 在民國曆是西元 3937 年、在佛曆是西元 1483 年，
    /// 換掉識別碼等於換掉整個基準日。裝置的曆法在 `randomDeviceCalendar()` 裡隨機。
    static let baseDate: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var parts = DateComponents()
        parts.year = 2026; parts.month = 9; parts.day = 21; parts.hour = 12
        return calendar.date(from: parts)!
    }()

    /// 公曆＋UTC。只當「參考錨點」用（`candidateDayKeys()` 的基準、手寫情境的輸入），
    /// **不是任何一台裝置的設定**——裝置一律走 `randomDeviceCalendar()`。
    static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    /// UTC+14（Kiribati）：同一個瞬間算出來的日期比 UTC 晚一天。
    static let farEastCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 14 * 3600)!
        return calendar
    }()

    /// 裝置可能選到的曆法：iOS「設定 → 一般 → 語言與地區 → 行事曆」的實際選項。
    ///
    /// 同一時刻、同一時區下，`dateComponents` 分別算出 20260921／01150921／00080921／25690921，
    /// 四個都是 8 位數字、全部通過 `StarEventSource.parseDailyBonus` 的格式檢查，
    /// 所以不會有任何地方報錯，只會安靜地重複加星（F1）或安靜地遺失星星（F2）。
    /// **這一維就是 PR4 驗收必修 M1 的根因**，寫死公曆的話 2,000 個序列對它完全盲。
    static let deviceCalendarIdentifiers: [Calendar.Identifier] = [
        .gregorian, .republicOfChina, .japanese, .buddhist,
    ]

    /// 裝置可能待的時區（F19 的維度）。刻意全部落在 UTC−11 ～ UTC+14：
    /// 配上 `baseDate`（UTC 正午）與最長幾小時的序列，每台算出來的公曆日期只會是
    /// 「基準日」或「基準日＋1」，`candidateDayKeys()` 才枚舉得完。
    static let deviceTimeZoneOffsets: [Int] = [
        -11 * 3600, -8 * 3600, -5 * 3600, 0, 19_800, 8 * 3600, 9 * 3600, 12 * 3600, 14 * 3600,
    ]

    // MARK: 狀態

    private let config: SimConfig
    private var rng: SplitMix64
    private var step = 0
    /// 每一次同步都推進 1 秒。
    ///
    /// 兩份成員記錄如果剛好在同一步被寫出去，`modificationDate` 會一模一樣；
    /// 一旦同一個事件 id 的兩份副本落在同一個 `serverSeenAt`，
    /// `StarEventLedger.apply` 的 `sorted(by: isOrderedBefore)` 就只能靠
    /// **不穩定排序**決定誰先——同一個種子跑兩次會得到不同結果，失敗就重播不出來。
    /// 推進時鐘讓每一次寫入都有自己的時間，模擬器才是決定性的。
    private var tick: TimeInterval = 0
    private var now: Date { Self.baseDate.addingTimeInterval(TimeInterval(step) * 60 + tick) }

    private var server: SimServer
    private var appleIDs: [SimAppleID] = []
    private var devices: [SimDevice] = []

    private var childIds: [UUID] = []
    private var initialStars: [UUID: StarsValue] = [:]
    private var knownChildIds: Set<UUID> = []
    private var deletedChildIds: Set<UUID> = []
    /// §5.4 的延遲發布（`actDeleteChildHeld`）：child → 到期步數。延遲期間小孩**完全照常**
    /// （事件照常記、照常套用、canonical 快照有他），到期那一刻才等同立即刪除
    /// （＝ heldTombstone 併入 Family.tombstones：事件開始 held、從 dataJSON 消失、暫存留著）。
    private var heldDeletions: [UUID: Int] = [:]

    private var assignments: [SimAssignment] = []
    private var redemptions: [SimRedemption] = []
    private var penalties: [UUID: SimPenalty] = [:]
    /// 實測前必修 C 的可見性：扣星事件 id → 它的兌換（`redemptions` 的索引）／約定 id。
    private var redemptionIndexBySpend: [UUID: Int] = [:]
    private var penaltyByApply: [UUID: UUID] = [:]
    /// 每個 Apple ID 對每個小孩看到的連續天數（決定 streakBonus）。
    /// 預設全家一致，這樣「同一個 src 兩台 δ 相同」，標準答案不會有歧義；
    /// `divergentDuplicateApprove` 才刻意讓它不一致（§4.2 的已知取捨）。
    private var streakByChild: [UUID: Int] = [:]
    private var familyBonusStars = 3

    /// 乾淨序列用：同一個 `src` 全世界只發一次。
    /// §11.2 (e) 的「沒有例外動作」包含「不要有重複來源」——兩個 Apple ID 對同一個 src 各做一次，
    /// 在 1.16 的語意下兩邊本機都會加，但事件只套用一次，第二台的本機值就會比 canonical 高，
    /// 那是 §4.8 的確認卡（正確行為），不是乾淨序列該有的東西。
    private var issuedSources: Set<String> = []

    private var truth: [SimTruthEntry] = []
    /// 小孩 → `truth` 的索引。對帳每次都要掃一遍，2,000 個序列下沒有索引會變成瓶頸。
    private var truthByChild: [UUID: [Int]] = [:]
    /// 事件 id → 第一次被套用的步數。(c) 不變式：不准出現第二次。
    private var appliedLog: [UUID: Int] = [:]
    /// 曾經被家長決定過的 id。`server.decided` 會被舊版重建洗掉（§4.6），
    /// 但「這筆事件有過結局」是歷史事實，(b) 要用這個判斷。
    private var decidedLog: Set<UUID> = []
    /// 實測前必修 C：家長略過、而且當時沒被套用過的扣星事件 id（歷史事實，同 `decidedLog`）。
    private var skippedDebitLog: Set<UUID> = []
    /// 實測前必修 C：扣星事件 id → 配它的退回事件 id（拒絕兌換的退回、撤銷約定、補救）。
    /// 由動作本身記（`recordStarChange` 的 `pairedDebitSrc`），不經過受測的對應表。
    private var creditsByDebit: [UUID: Set<UUID>] = [:]
    /// 反方向：退回事件 id → 它配的扣星事件 id（(b''') 用）。
    private var debitByCredit: [UUID: UUID] = [:]
    /// §4.6 家長在舊版重建之後明確按［套用］、而這筆本來就已經套用過的 id。
    private var allowedReapply: Set<UUID> = []
    private var approvedOldGeneration: Set<UUID> = []
    /// 等家長確認的事件（`ep` 不等於目前 epoch）。
    private var pendingConfirmation: [UUID: StarEvent] = [:]
    /// 被重放的舊成員記錄，下一輪建立者同步時一起當候選。
    private var replayQueue: [DatedStarEvent] = []

    private var clampAdjust: [UUID: SimAdjust] = [:]
    private var legacyAdjust: [UUID: SimAdjust] = [:]

    /// `serverBaseline()` 的快取（key ＝ 當下的伺服器星星值 ＋ 不在 dataJSON 裡的小孩）。見那個函式的說明。
    private var baselineCache: (stars: [UUID: StarsValue], absent: Set<UUID>, base: ServerBaseline)?

    /// 乾淨序列（§11.2 (e) 明講「沒有跨時區」）全家共用的時區；其他序列是 nil ＝ 每台各自隨機。
    private var sequenceTimeZone: TimeZone?

    /// `candidateDayKeys()` 的快取。裝置在 `setUpWorld()` 之後就不再變動，所以算一次就夠。
    private var candidateDayKeyCache: [String]?

    private var failures: [String] = []
    private var trace: [String] = []
    private var stats = SimStats()

    // MARK: 建構

    init(config: SimConfig) {
        self.config = config
        self.rng = SplitMix64(seed: config.seed)
        self.server = SimServer(modified: Self.baseDate)
    }

    convenience init(seed: UInt64) { self.init(config: .random(seed: seed)) }

    // MARK: 主流程

    func run() -> SimResult {
        setUpWorld()
        for i in 0 ..< config.steps {
            step = i + 1
            guard failures.isEmpty else { break }   // 第一個失敗就停，序列才讀得懂
            performRandomAction()
        }
        if failures.isEmpty { quiesce() }
        if failures.isEmpty { verify() }
        return SimResult(seed: config.seed, config: config, failures: failures, trace: trace, stats: stats)
    }

    // MARK: 建立世界

    private func setUpWorld() {
        server.epoch = "EP-\(rng.uuid().uuidString.prefix(8))"

        for _ in 0 ..< config.childCount {
            let id = rng.uuid()
            childIds.append(id)
            // 乾淨序列給大一點的底，扣星才有空間做而不會夾到 0（另外還有預算守門）。
            let current = config.clean ? rng.int(200 ... 400) : rng.int(0 ... 60)
            let value = StarsValue(currentStars: current,
                                   totalStarsEarned: current + rng.int(0 ... 80),
                                   starsUpdatedAt: Self.baseDate)
            server.stars[id] = value
            initialStars[id] = value
            knownChildIds.insert(id)
            clampAdjust[id] = SimAdjust()
            legacyAdjust[id] = SimAdjust()
            streakByChild[id] = rng.pick([0, 3, 7, 30])
            for _ in 0 ..< rng.int(1 ... 3) {
                assignments.append(SimAssignment(id: rng.uuid(), child: id,
                                                 base: rng.int(1 ... 10), partial: rng.chance(25)))
            }
        }
        familyBonusStars = rng.int(1 ... 5)

        // 乾淨序列不准有跨時區（§11.2 (e)），所以全家綁同一個時區——但曆法照樣每台隨機，
        // M1 的維度在乾淨序列裡也要涵蓋到（而且乾淨序列對 (a) 是零容忍的）。
        if config.clean { sequenceTimeZone = TimeZone(secondsFromGMT: rng.pick(Self.deviceTimeZoneOffsets))! }

        // 建立者 Apple ID：2 台 1.17（規格 §11.2），可選 1 台 1.16。
        let creator = SimAppleID(index: 0, isCreator: true, author: StarEvent.creatorAuthor, now: Self.baseDate)
        creator.localStars = server.stars
        appleIDs.append(creator)
        addDevice(appleID: 0, kind: .creator117, label: "建立者-A")
        addDevice(appleID: 0, kind: .creator117, label: "建立者-B")
        if config.creatorHasLegacy { addDevice(appleID: 0, kind: .legacy116, label: "建立者-1.16") }

        for m in 0 ..< config.memberAppleIDs {
            let member = SimAppleID(index: appleIDs.count, isCreator: false,
                                    author: "member-\(m + 1)", now: Self.baseDate)
            member.localStars = server.stars
            appleIDs.append(member)
            let deviceCount = rng.int(1 ... 2)
            for d in 0 ..< deviceCount {
                addDevice(appleID: member.index, kind: .member117, label: "成員\(m + 1)-\(d + 1)")
            }
            if config.memberWithLegacy == m {
                addDevice(appleID: member.index, kind: .legacy116, label: "成員\(m + 1)-1.16")
            }
        }

        for device in devices { device.sessionEpoch = server.epoch }
        log("世界建立：小孩 \(childIds.count)、裝置 "
            + devices.map { "\($0.label)〔\(calendarLabel($0.calendar))〕" }.joined(separator: "／")
            + "、epoch \(server.epoch)")
    }

    private func addDevice(appleID: Int, kind: SimDeviceKind, label: String) {
        let device = SimDevice(index: devices.count, appleID: appleID, kind: kind,
                               label: label, calendar: randomDeviceCalendar())
        devices.append(device)
        appleIDs[appleID].devices.append(device.index)
    }

    /// 每台裝置自己的行事曆設定：曆法一律隨機（M1），時區在乾淨序列固定成全家同一個、
    /// 其他序列才隨機（F19 只在允許跨時區的序列裡出現）。
    private func randomDeviceCalendar() -> Calendar {
        var calendar = Calendar(identifier: rng.pick(Self.deviceCalendarIdentifiers))
        calendar.timeZone = sequenceTimeZone
            ?? TimeZone(secondsFromGMT: rng.pick(Self.deviceTimeZoneOffsets))!
        return calendar
    }

    // MARK: 動作分派

    private func performRandomAction() {
        expireHeldDeletions()
        var weights: [(Int, () -> Void)] = [
            (20, { self.actApproveTask() }),
            (5, { self.actApproveMakeup() }),
            (8, { self.actRedeem() }),
            (5, { self.actDenyRedemption() }),
            (8, { self.actApplyPenalty() }),
            (5, { self.actRevokePenalty() }),
            (4, { self.actDailyBonusAward() }),
            (3, { self.actDailyBonusRevoke() }),
            (4, { self.actDailyBonusAdjust() }),
            (20, { self.actSyncRandomDevice() }),
            (4, { self.actConflictingWrite() }),
            (3, { self.actKillAfterWriteBeforeLocal() }),
            (3, { self.actReplayOldMemberRecord() }),
        ]
        if !config.clean {
            weights.append(contentsOf: [
                (3, { self.actLegacyLocalChange() }),
                (2, { self.actLegacyOverwrite() }),
                (1, { self.actLegacyRecreateRecord() }),
                (1, { self.actFlipSwitch() }),
                (1, { self.actAppConfigUnreadable() }),
                (1, { self.actDeleteChild() }),
                (1, { self.actDeleteChildHeld() }),
                (1, { self.actRestoreChild() }),
                (1, { self.actRestoreFromVault() }),
                (2, { self.actParentDecision() }),
                (5, { self.actDuplicateApprove(divergent: false) }),
                (1, { self.actDuplicateApprove(divergent: true) }),
                (1, { self.actCrossTimezoneApprove() }),
            ] as [(Int, () -> Void)])
        }
        let total = weights.reduce(0) { $0 + $1.0 }
        var roll = rng.int(1 ... total)
        for (weight, action) in weights {
            roll -= weight
            if roll <= 0 { action(); return }
        }
        weights[0].1()
    }

    // MARK: - 星星變動點（δ 一律用 1.16 的公式算）

    /// 所有「會記事件」的裝置：1.17 而且沒被 AppConfig 擋住。
    private var recordingDevices: [SimDevice] {
        devices.filter { $0.kind.isEnabled117 }
    }

    private var legacyDevices: [SimDevice] { devices.filter { $0.kind == .legacy116 } }

    private var creatorDevices: [SimDevice] { devices.filter { $0.kind == .creator117 } }

    private var memberDevices: [SimDevice] { devices.filter { $0.kind == .member117 } }

    private var liveChildIds: [UUID] { childIds.filter { !deletedChildIds.contains($0) } }

    private func randomRecordingDevice() -> SimDevice? {
        let pool = recordingDevices
        guard !pool.isEmpty else { return nil }
        return pool[rng.int(0 ... (pool.count - 1))]
    }

    /// 實測前必修 C：這台裝置看不看得到這筆兌換／約定（見 `SimOrigin`）。
    private func canSee(origin: SimOrigin, published: Bool, from device: SimDevice) -> Bool {
        published || device.index == origin.device || (device.appleID == origin.appleID && origin.synced)
    }

    /// 那一台同步了：它做的兌換／約定從此經私有庫鏡射，同一個 Apple ID 的其他裝置看得到。
    private func noteOriginSynced(_ device: SimDevice) {
        for index in redemptions.indices where redemptions[index].origin.device == device.index {
            redemptions[index].origin.synced = true
        }
        for id in penalties.keys where penalties[id]?.origin.device == device.index {
            penalties[id]?.origin.synced = true
        }
    }

    /// `PointsService.streakBonus`（1.16 公式，模擬器自己算標準答案用）。
    private func streakBonus(_ streak: Int) -> Int {
        if streak >= 30 { return 3 }
        if streak >= 7 { return 2 }
        if streak >= 3 { return 1 }
        return 0
    }

    /// 乾淨序列不准重複來源；其他序列一律放行（重複來源正是 F1 要測的東西）。
    private func mayIssue(_ src: String) -> Bool { !config.clean || !issuedSources.contains(src) }

    private func awardKey(_ assignmentId: UUID, _ day: String) -> String { "\(assignmentId.uuidString)|\(day)" }

    /// **(f) 曆法不可以改變事件身分。**（PR4 驗收必修 M1）
    ///
    /// 家裡兩台裝置時區相同、只有「行事曆」設定不同（公曆 vs 民國曆／和曆／佛曆），
    /// 同一個使用者動作必須算出同一個 `yyyyMMdd` → 同一個 src → 同一個事件 id。
    /// 不成立的話：任務核准各套用一次（F1 重複加星）、全勤分成兩格各自全額生效。
    ///
    /// **這一條沒辦法從 (a) 對帳長出來**：標準答案本身就是拿 `dayKey` 算出來的 src 記的，
    /// `dayKey` 壞掉時標準答案會跟著壞掉，兩邊一起錯就對得起來。所以直接檢查。
    /// （(a) 抓得到的是另一半：F2 的暫存器 cutoff 會把成員的全勤事件判成過期。）
    private func checkDayKeyIgnoresCalendar(_ device: SimDevice, day: String, action: String) {
        let offset = device.calendar.timeZone.secondsFromGMT()
        for peer in devices
        where peer.index != device.index
            && peer.calendar.identifier != device.calendar.identifier
            && peer.calendar.timeZone.secondsFromGMT() == offset {
            let peerDay = StarEventLedger.dayKey(now, calendar: peer.calendar)
            guard peerDay != day else { continue }
            failures.append("(f) 第 \(step) 步 \(action)：\(device.label)〔\(calendarLabel(device.calendar))〕"
                            + "算出 \(day)，同一時區的 \(peer.label)〔\(calendarLabel(peer.calendar))〕算出 \(peerDay)"
                            + "——同一個使用者動作會變成兩個 src、兩個事件 id，各套用一次（F1 重複加星）；"
                            + "字串比大小的暫存器 cutoff 還會把其中一邊判成過期（F2 星星遺失）")
            return
        }
    }

    private func calendarLabel(_ calendar: Calendar) -> String {
        let offset = calendar.timeZone.secondsFromGMT()
        let hours = abs(offset) / 3600
        let minutes = (abs(offset) % 3600) / 60
        let zone = "UTC\(offset < 0 ? "-" : "+")\(hours)" + (minutes == 0 ? "" : String(format: ":%02d", minutes))
        return "\(calendar.identifier)@\(zone)"
    }

    private func bonusKey(_ child: UUID, _ day: String) -> String { "\(child.uuidString)|\(day)" }

    /// 乾淨序列的扣星預算守門：只在「全家帳面（＝標準答案的跑分）」夠扣的時候才扣，
    /// 這樣 canonical 永遠不會走到負數，(e) 才能對「夾到 0」零容忍。
    private func budget(for child: UUID) -> Int {
        var value = initialStars[child]?.currentStars ?? 0
        var bonusWinner: [String: (seq: Int, amount: Int)] = [:]
        for index in truthByChild[child] ?? [] {
            let entry = truth[index]
            guard entry.counts else { continue }
            if let day = entry.bonusDay, let amount = entry.bonusAmount {
                if (bonusWinner[day]?.seq ?? Int.min) < entry.seq { bonusWinner[day] = (entry.seq, amount) }
            } else {
                value += entry.dCur
            }
        }
        for (_, winner) in bonusWinner { value += winner.amount }
        return value
    }

    private func allowsSpending(_ amount: Int, on child: UUID) -> Bool {
        guard config.clean else { return true }
        return budget(for: child) >= amount
    }

    // MARK: 一般任務核准（asg:<指派>:<日期>:award）

    private func actApproveTask() {
        guard let device = randomRecordingDevice() else { return }
        let live = assignments.filter { !deletedChildIds.contains($0.child) }
        guard !live.isEmpty else { return }
        let assignment = live[rng.int(0 ... (live.count - 1))]
        let apple = appleIDs[device.appleID]
        let day = StarEventLedger.dayKey(now, calendar: device.calendar)
        checkDayKeyIgnoresCalendar(device, day: day, action: "核准任務")
        let key = awardKey(assignment.id, day)
        // 1.16 的 `guard instance.pointsAwarded == 0`：同一個 Apple ID 的 store 只發一次。
        guard !apple.awarded.contains(key) else { return }
        let src = StarEventSource.taskAward(assignmentId: assignment.id, day: day)
        guard mayIssue(src) else { return }
        apple.awarded.insert(key)

        let streak = streakByChild[assignment.child] ?? 0
        let total = assignment.partial ? max(1, assignment.base / 2) : assignment.base + streakBonus(streak)
        recordStarChange(device: device, child: assignment.child, dCur: total, dTot: total, src: src,
                         describe: "\(device.label) 核准任務\(assignment.partial ? "（部分完成）" : "") 指派=\(short(assignment.id)) 日期=\(day) δ=+\(total)")
    }

    /// 另一個 Apple ID 核准同一天同一個指派：同一個 src → 同一個 id → 只套用一次。
    /// `divergent == true` 時刻意讓連續天數不同，製造「同 id 兩台 δ 不同」（§4.2 已知取捨）；
    /// 為了讓標準答案沒有歧義，**只在第一筆已經進 A 之後才做**，這樣一定是「第一個套用的為準」。
    private func actDuplicateApprove(divergent: Bool) {
        let candidates = truth.filter { $0.expectation == .shouldApply && $0.describe.contains("核准任務") }
        guard !candidates.isEmpty else { return }
        let source = candidates[rng.int(0 ... (candidates.count - 1))]
        guard let eventId = source.eventId else { return }
        if divergent && appliedLog[eventId] == nil { return }
        // 找出這筆事件對應的指派與日期。
        guard let parts = parseAwardSource(source) else { return }
        guard let assignment = assignments.first(where: { $0.id == parts.assignment }),
              !deletedChildIds.contains(assignment.child) else { return }
        let others = recordingDevices.filter { appleIDs[$0.appleID].author != deviceAuthor(for: source.deviceLabel) }
        guard !others.isEmpty else { return }
        let device = others[rng.int(0 ... (others.count - 1))]
        let apple = appleIDs[device.appleID]
        let key = awardKey(assignment.id, parts.day)
        guard !apple.awarded.contains(key) else { return }
        apple.awarded.insert(key)

        let streak = divergent
            ? ([0, 3, 7, 30].filter { streakBonus($0) != streakBonus(streakByChild[assignment.child] ?? 0) }.first ?? 0)
            : (streakByChild[assignment.child] ?? 0)
        let total = divergent
            ? assignment.base + streakBonus(streak)
            : (assignment.partial ? max(1, assignment.base / 2) : assignment.base + streakBonus(streak))
        let src = StarEventSource.taskAward(assignmentId: assignment.id, day: parts.day)
        recordStarChange(device: device, child: assignment.child, dCur: total, dTot: total, src: src,
                         expectationOverride: divergent ? .sameIdDifferentDelta : nil,
                         describe: "\(device.label) 也核准同一天同一個指派 \(short(assignment.id)) 日期=\(parts.day) δ=+\(total)"
                             + (divergent ? "（δ 和第一台不同，以第一個套用者為準）" : "（同一個事件 id）"))
    }

    /// F19：跨時區的第二台算出不同的 `yyyyMMdd` → 不同 src → 各套用一次。
    private func actCrossTimezoneApprove() {
        let candidates = truth.filter { $0.expectation == .shouldApply && $0.describe.contains("核准任務") }
        guard !candidates.isEmpty, let parts = parseAwardSource(candidates[rng.int(0 ... (candidates.count - 1))]) else { return }
        guard let assignment = assignments.first(where: { $0.id == parts.assignment }),
              !deletedChildIds.contains(assignment.child) else { return }
        guard let device = randomRecordingDevice() else { return }
        let apple = appleIDs[device.appleID]
        let farDay = StarEventLedger.dayKey(now, calendar: Self.farEastCalendar)
        guard farDay != parts.day else { return }
        let key = awardKey(assignment.id, farDay)
        guard !apple.awarded.contains(key) else { return }
        let src = StarEventSource.taskAward(assignmentId: assignment.id, day: farDay)
        // 裝置時區隨機之後，家裡可能**本來就有一台**住在 UTC+14，那個 src 早就發過了。
        // 這個動作的意思是「F19 造出一個全新的 src」，撞上既有的就跳過：
        // 否則同一個 id 上會出現兩個不同的 δ，而 §4.2 的那條已知取捨只准由
        // `actDuplicateApprove(divergent: true)`（在第一筆已經進 A 之後）製造。
        guard !issuedSources.contains(src) else { return }
        apple.awarded.insert(key)

        // δ 用和 `actApproveTask` 完全相同的 1.16 公式（含部分完成），不要自己另外算一套。
        let total = assignment.partial
            ? max(1, assignment.base / 2)
            : assignment.base + streakBonus(streakByChild[assignment.child] ?? 0)
        recordStarChange(device: device, child: assignment.child, dCur: total, dTot: total, src: src,
                         expectationOverride: .crossTimezone,
                         describe: "\(device.label) 在 UTC+14 核准同一個指派 \(short(assignment.id))，日期算成 \(farDay)（F19，會重複加 \(total)）")
    }

    private func parseAwardSource(_ entry: SimTruthEntry) -> (assignment: UUID, day: String)? {
        // describe 裡有「指派=xxxxxxxx 日期=yyyymmdd」，但短碼不夠還原；改從事件本身找。
        guard let eventId = entry.eventId else { return nil }
        for assignment in assignments {
            for day in candidateDayKeys() {
                if StarEventLedger.eventId(src: StarEventSource.taskAward(assignmentId: assignment.id, day: day)) == eventId {
                    return (assignment.id, day)
                }
            }
        }
        return nil
    }

    /// 序列最多幾小時，所以每台裝置只會落在「基準日」或「基準日＋1」。
    /// 枚舉**每台裝置自己的行事曆**（曆法＋時區）× 三個時間錨點，外加 UTC 與 UTC+14 兩個參考錨點，
    /// `parseAwardSource` 才還原得回 (指派, 日期)。
    ///
    /// 故意直接呼叫 `StarEventLedger.dayKey`：`dayKey` 被改壞（M1 回退）時，這裡枚舉出來的
    /// 就是同一組壞掉的字串，動作不會因為「查不到 src」而被安靜跳過、把失敗蓋掉。
    private func candidateDayKeys() -> [String] {
        if let cached = candidateDayKeyCache { return cached }
        let span = TimeInterval(config.steps + 120) * 60
        let anchors = [Self.baseDate.addingTimeInterval(-86_400),
                       Self.baseDate,
                       Self.baseDate.addingTimeInterval(span)]
        var seen: Set<String> = []
        var keys: [String] = []
        for calendar in devices.map(\.calendar) + [Self.utcCalendar, Self.farEastCalendar] {
            for anchor in anchors {
                let key = StarEventLedger.dayKey(anchor, calendar: calendar)
                if seen.insert(key).inserted { keys.append(key) }
            }
        }
        candidateDayKeyCache = keys
        return keys
    }

    private func deviceAuthor(for label: String) -> String {
        devices.first(where: { $0.label == label }).map { appleIDs[$0.appleID].author } ?? ""
    }

    // MARK: 兌換與拒絕退回

    private func actRedeem() {
        guard let device = randomRecordingDevice(), let child = randomLiveChild() else { return }
        let apple = appleIDs[device.appleID]
        let cost = rng.int(1 ... 12)
        // 1.16：`guard child.currentStars >= reward.cost`。
        guard (apple.localStars[child]?.currentStars ?? 0) >= cost else { return }
        guard allowsSpending(cost, on: child) else { return }
        let redemption = SimRedemption(id: rng.uuid(), child: child, cost: cost,
                                       origin: SimOrigin(device: device.index, appleID: device.appleID))
        redemptionIndexBySpend[StarEventLedger.eventId(src: StarEventSource.rewardSpend(redemptionId: redemption.id))]
            = redemptions.count
        redemptions.append(redemption)
        recordStarChange(device: device, child: child, dCur: -cost, dTot: 0,
                         src: StarEventSource.rewardSpend(redemptionId: redemption.id),
                         describe: "\(device.label) 兌換獎勵 \(short(redemption.id)) δ=-\(cost)")
    }

    private func actDenyRedemption() {
        guard let device = randomRecordingDevice() else { return }
        let apple = appleIDs[device.appleID]
        // 實測前必修 C 的可見性：拒絕只能按在**看得到**的兌換上（`canSee`）。以前任何裝置都能拒絕
        // 任何一筆，造出「退回比扣星先到建立者」這種現實裡幾乎不會有的順序。
        let open = redemptions.filter {
            !apple.deniedRedemptions.contains($0.id) && !deletedChildIds.contains($0.child)
                && canSee(origin: $0.origin, published: $0.published, from: device)
        }
        guard !open.isEmpty else { return }
        let redemption = open[rng.int(0 ... (open.count - 1))]
        guard mayIssue(StarEventSource.rewardRefund(redemptionId: redemption.id)) else { return }
        apple.deniedRedemptions.insert(redemption.id)
        recordStarChange(device: device, child: redemption.child, dCur: redemption.cost, dTot: 0,
                         src: StarEventSource.rewardRefund(redemptionId: redemption.id),
                         pairedDebitSrc: StarEventSource.rewardSpend(redemptionId: redemption.id),
                         describe: "\(device.label) 拒絕兌換 \(short(redemption.id))，退回 δ=+\(redemption.cost)")
    }

    // MARK: 約定扣星、補救、撤銷

    private func actApplyPenalty() {
        guard let device = randomRecordingDevice(), let child = randomLiveChild() else { return }
        let apple = appleIDs[device.appleID]
        let requested = rng.int(1 ... 10)
        // 1.16：`actual = min(stars, max(0, child.currentStars))`，δ 一律記實際值。
        let actual = min(requested, max(0, apple.localStars[child]?.currentStars ?? 0))
        guard actual > 0 else { return }
        guard allowsSpending(actual, on: child) else { return }
        let record = SimPenalty(id: rng.uuid(), child: child, stars: actual, makeupValue: rng.int(1 ... 8),
                                origin: SimOrigin(device: device.index, appleID: device.appleID))
        penalties[record.id] = record
        penaltyByApply[StarEventLedger.eventId(src: StarEventSource.penaltyApply(penaltyId: record.id))] = record.id
        recordStarChange(device: device, child: child, dCur: -actual, dTot: 0,
                         src: StarEventSource.penaltyApply(penaltyId: record.id),
                         describe: "\(device.label) 記約定扣星 \(short(record.id)) 要求=\(requested) 實際 δ=-\(actual)")
    }

    private func actApproveMakeup() {
        guard let device = randomRecordingDevice() else { return }
        let apple = appleIDs[device.appleID]
        // 可見性同 `actDenyRedemption`（`canSee`）。
        let open = penalties.values.filter {
            !$0.revoked && !apple.makeupDone.contains($0.id) && !deletedChildIds.contains($0.child)
                && canSee(origin: $0.origin, published: $0.published, from: device)
        }
        guard !open.isEmpty else { return }
        let record = open.sorted { ExtBinary.less($0.id, $1.id) }[rng.int(0 ... (open.count - 1))]
        guard mayIssue(StarEventSource.penaltyMakeup(penaltyId: record.id)) else { return }
        apple.makeupDone.insert(record.id)
        // 1.16：`giveBack = min(record.remainingStars, max(0, makeupPointValue))`。
        // 兩個 Apple ID 都核准同一筆補救任務時算出來的值一樣（stars 與 makeupValue 都是記錄上的欄位），
        // 所以同一個 id 的兩筆 δ 相同，標準答案沒有歧義。
        let giveBack = min(record.stars, record.makeupValue)
        guard giveBack > 0 else { return }
        let first = penalties[record.id]?.giveBack == nil
        if first { penalties[record.id]?.giveBack = giveBack }
        recordStarChange(device: device, child: record.child, dCur: giveBack, dTot: 0,
                         src: StarEventSource.penaltyMakeup(penaltyId: record.id),
                         pairedDebitSrc: StarEventSource.penaltyApply(penaltyId: record.id),
                         describe: "\(device.label) 核准補救任務 \(short(record.id)) δ=+\(giveBack)"
                             + (first ? "" : "（第二個 Apple ID，同一個事件 id）"))
    }

    private func actRevokePenalty() {
        guard let device = randomRecordingDevice() else { return }
        let apple = appleIDs[device.appleID]
        // 可見性同 `actDenyRedemption`。
        let open = penalties.values.filter {
            !$0.revoked && !apple.revokeDone.contains($0.id) && !deletedChildIds.contains($0.child)
                && canSee(origin: $0.origin, published: $0.published, from: device)
        }
        guard !open.isEmpty else { return }
        let record = open.sorted { ExtBinary.less($0.id, $1.id) }[rng.int(0 ... (open.count - 1))]
        guard mayIssue(StarEventSource.penaltyRevoke(penaltyId: record.id)) else { return }
        apple.revokeDone.insert(record.id)
        let refund = record.stars - (record.giveBack ?? 0)
        guard refund > 0 else { return }
        penalties[record.id]?.revoked = true
        recordStarChange(device: device, child: record.child, dCur: refund, dTot: 0,
                         src: StarEventSource.penaltyRevoke(penaltyId: record.id),
                         pairedDebitSrc: StarEventSource.penaltyApply(penaltyId: record.id),
                         describe: "\(device.label) 撤銷約定 \(short(record.id)) 退回 δ=+\(refund)")
    }

    // MARK: 全勤獎勵（暫存器）

    private func actDailyBonusAward() {
        guard let device = randomRecordingDevice(), let child = randomLiveChild() else { return }
        let apple = appleIDs[device.appleID]
        let day = StarEventLedger.dayKey(now, calendar: device.calendar)
        checkDayKeyIgnoresCalendar(device, day: day, action: "發全勤獎勵")
        let key = bonusKey(child, day)
        // 1.16 `checkDailyBonus` 的 `lastDailyBonusDate` 去重：當天已發過就不再發。
        guard (apple.bonusLocal[key] ?? 0) == 0 else { return }
        let amount = familyBonusStars
        apple.bonusLocal[key] = amount
        recordBonusChange(device: device, child: child, day: day, amount: amount, localDelta: amount,
                          describe: "\(device.label) 發今天的全勤獎勵 \(amount) 顆（\(day)）")
    }

    private func actDailyBonusRevoke() {
        guard let device = randomRecordingDevice(), let child = randomLiveChild() else { return }
        let apple = appleIDs[device.appleID]
        let day = StarEventLedger.dayKey(now, calendar: device.calendar)
        checkDayKeyIgnoresCalendar(device, day: day, action: "關掉全勤獎勵")
        let key = bonusKey(child, day)
        let old = apple.bonusLocal[key] ?? 0
        guard old > 0 else { return }
        apple.bonusLocal[key] = 0
        recordBonusChange(device: device, child: child, day: day, amount: 0, localDelta: -old,
                          describe: "\(device.label) 關掉全勤獎勵開關（\(day)），當天金額改成 0")
    }

    private func actDailyBonusAdjust() {
        guard let device = randomRecordingDevice(), let child = randomLiveChild() else { return }
        let apple = appleIDs[device.appleID]
        let day = StarEventLedger.dayKey(now, calendar: device.calendar)
        checkDayKeyIgnoresCalendar(device, day: day, action: "調整全勤星數")
        let key = bonusKey(child, day)
        let old = apple.bonusLocal[key] ?? 0
        guard old > 0 else { return }
        let newAmount = rng.int(1 ... 6)
        guard newAmount != old else { return }
        apple.bonusLocal[key] = newAmount
        recordBonusChange(device: device, child: child, day: day, amount: newAmount, localDelta: newAmount - old,
                          describe: "\(device.label) 把全勤星數從 \(old) 調成 \(newAmount)（\(day)）")
    }

    // MARK: 記錄一筆星星變動

    /// - Parameter pairedDebitSrc: 實測前必修 C——這一筆是「退回」（拒絕兌換、撤銷約定、補救）時，
    ///   它退的是哪一筆扣星的 src。**由動作本身給**（拒絕的是哪一筆兌換、撤銷的是哪一個約定），
    ///   不呼叫受測的 `StarEventSource.pairedDebit(of:)`——標準答案不能和產品碼共用同一個對應表，
    ///   否則對應表寫錯時兩邊一起錯、對帳照樣過。
    private func recordStarChange(device: SimDevice, child: UUID, dCur: Int, dTot: Int, src: String,
                                  pairedDebitSrc: String? = nil,
                                  expectationOverride: SimExpectation? = nil, describe: String) {
        stats.starActions += 1
        let apple = appleIDs[device.appleID]
        if !src.isEmpty { issuedSources.insert(src) }

        // 1. 先記事件（1.17 的順序：先寫 outbox，寫不進去就不改星星）。
        var eventId: UUID?
        if device.kind.isEnabled117 {
            let event = StarEvent.general(src: src, child: child, dCur: dCur, dTot: dTot,
                                          ep: device.sessionEpoch, by: apple.author, at: now, now: now)
            device.outbox.append(event)
            eventId = event.id
            stats.events += 1
        }
        // 實測前必修 C：記下「這一筆退回配的是哪一筆扣星」，扣星之後被家長略過時要跟著改分類。
        var pairedDebitId: UUID?
        if let pairedDebitSrc, let id = eventId {
            let debitId = StarEventLedger.eventId(src: pairedDebitSrc)
            pairedDebitId = debitId
            creditsByDebit[debitId, default: []].insert(id)
            debitByCredit[id] = debitId
        }

        // 2. 再改本機（1.16 的行為照舊，畫面即時更新）。
        var value = apple.localStars[child] ?? .zero
        value.currentStars += dCur
        value.totalStarsEarned += dTot
        value.starsUpdatedAt = now
        apple.localStars[child] = value

        // 3. 決定標準答案。順序有意義，不要換：
        //    已決定 > 配對扣星已略過 > 小孩被刪 > 舊世代 > 重複來源 > 生效。
        //    例如「原本那筆被家長略過了」，後來同一個 src 再做一次也一樣進不去（decided 擋在 ep 之前），
        //    所以新的那筆也是 parentSkipped，不是 duplicateSource。
        //    實測前必修 C：退回的那一筆扣星已經被家長略過（扣星從沒進家庭資料）→ 退回不算數，
        //    而且不論它自己是不是舊世代、小孩在不在（ledger 的配對判斷在世代與小孩兩道之前）。
        var expectation: SimExpectation = .shouldApply
        if device.kind == .legacy116 {
            expectation = .legacyLocalOnly
        } else if let id = eventId {
            if server.decided.decision(for: id) != nil {
                expectation = .parentSkipped
            } else if let debitId = pairedDebitId, debitWasSkipped(debitId), appliedLog[id] == nil {
                // 同一個退回 id 已經被套用過（另一個 Apple ID 先按、ledger 當時還看不到扣星）的話，
                // 這一筆和 ledger 一樣先被「已在 A」擋下＝重複來源，交給下面的分支。
                expectation = .pairedDebitSkipped
            } else if deletedChildIds.contains(child) {
                expectation = .childDeleted
            } else if device.sessionEpoch != server.epoch {
                expectation = .oldGeneration
            } else if appliedLog[id] != nil || hasCountingTruth(eventId: id) {
                // 已經有一筆算數的在同一個 id 上：這一筆一定不會再生效。
                expectation = expectationOverride == .sameIdDifferentDelta ? .sameIdDifferentDelta : .duplicateSource
            } else {
                // 只有走到這裡（其他檢查都說會生效）才吃呼叫端的提示，
                // 目前唯一的用途是 F19 的跨時區重複（會生效，但是已知限制）。
                expectation = expectationOverride ?? .shouldApply
            }
        }
        appendTruth(SimTruthEntry(seq: step, child: child, deviceLabel: device.label, eventId: eventId,
                                  dCur: dCur, dTot: dTot, bonusDay: nil, bonusAmount: nil,
                                  expectation: expectation, describe: describe))
        log("\(describe)｜標準答案＝\(expectation.rawValue)")
    }

    private func recordBonusChange(device: SimDevice, child: UUID, day: String, amount: Int,
                                   localDelta: Int, describe: String) {
        stats.starActions += 1
        let apple = appleIDs[device.appleID]

        var eventId: UUID?
        if device.kind.isEnabled117 {
            let event = StarEvent.bonusSet(child: child, dayKey: day, amount: amount,
                                           ep: device.sessionEpoch, by: apple.author,
                                           opId: rng.uuid(), at: now, now: now)
            device.outbox.append(event)
            eventId = event.id
            stats.events += 1
        }

        // 1.16 的四處 `max(0, …)` clamp 只影響本機顯示，事件送的是當天最終金額。
        var value = apple.localStars[child] ?? .zero
        value.currentStars = max(0, value.currentStars + localDelta)
        value.totalStarsEarned = max(0, value.totalStarsEarned + localDelta)
        value.starsUpdatedAt = now
        apple.localStars[child] = value

        var expectation: SimExpectation = .shouldApply
        if device.kind == .legacy116 {
            expectation = .legacyLocalOnly
        } else if device.sessionEpoch != server.epoch {
            expectation = .oldGeneration
        } else if deletedChildIds.contains(child) {
            expectation = .childDeleted
        }
        appendTruth(SimTruthEntry(seq: step, child: child, deviceLabel: device.label, eventId: eventId,
                                  dCur: localDelta, dTot: localDelta, bonusDay: day, bonusAmount: amount,
                                  expectation: expectation, describe: describe))
        log("\(describe)｜標準答案＝當天最終金額 \(amount)（\(expectation.rawValue)）")
    }

    /// 實測前必修 C：家長對這一筆扣星按過［略過］（或收斂時照預設略過），而且它從來沒被套用過
    /// ——扣星從沒進家庭資料。看的是**歷史紀錄**（`skippedDebitLog`），不是伺服器上的已決定清單：
    /// 舊版重建會把清單洗掉再由鏡像還原，那段空窗裡家長的決定仍然是事實。
    private func debitWasSkipped(_ debitId: UUID) -> Bool {
        skippedDebitLog.contains(debitId) && appliedLog[debitId] == nil
    }

    /// 實測前必修 C：一筆扣星被家長略過（而且沒被套用過）的那一刻，配它的退回改成不算數——
    /// 已經被套用的除外（那是 ledger 在扣星到達之前就收下的退回，見 `stats.creditsAppliedBeforeDebitSkip`）。
    private func notePairedCredits(ofSkippedDebit debitId: UUID) {
        guard appliedLog[debitId] == nil else { return }
        skippedDebitLog.insert(debitId)
        for credit in (creditsByDebit[debitId] ?? []).sorted(by: ExtBinary.less) {
            if appliedLog[credit] != nil {
                stats.creditsAppliedBeforeDebitSkip += 1
                log("★ 退回 \(short(credit)) 在扣星 \(short(debitId)) 被略過之前就已經套用（扣星當時還沒到建立者）")
                continue
            }
            reclassify(eventId: credit, to: .pairedDebitSkipped,
                       from: [.shouldApply, .crossTimezone, .oldGeneration, .childDeleted,
                              .duplicateSource, .sameIdDifferentDelta])
        }
    }

    /// 已經有一筆「算數」的標準答案用同一個事件 id：新的這筆就是重複來源。
    /// 反過來說，如果既有的那筆是舊世代／被刪小孩這類**不算數**的結局，新的這筆才是會生效的那一筆。
    private func hasCountingTruth(eventId: UUID) -> Bool {
        truth.contains { $0.eventId == eventId && $0.counts }
    }

    /// 同一個事件 id 可能有好幾筆標準答案（兩台做同一件事）。改分類時**只有最早那一筆變成 target**，
    /// 其餘一律降成 `duplicateSource`，否則同一個 id 會被算兩次。
    private func reclassify(eventId id: UUID, to target: SimExpectation, from: Set<SimExpectation>) {
        // **同一個事件 id 最多只能有一筆算數**——這是 (a) 對帳的地基。
        // 已經有一筆算數了（例如另一台用新世代重做同一件事、而且已經生效），
        // 那這次改分類就只能降成 duplicateSource，不能再產生第二筆算數的。
        var hasCounting = truth.contains { $0.eventId == id && $0.counts }
        for index in truth.indices where truth[index].eventId == id && from.contains(truth[index].expectation) {
            if target.counts && hasCounting {
                truth[index].expectation = .duplicateSource
            } else {
                truth[index].expectation = target
                if target.counts { hasCounting = true }
            }
        }
    }

    private func appendTruth(_ entry: SimTruthEntry) {
        truthByChild[entry.child, default: []].append(truth.count)
        truth.append(entry)
    }

    private func existingEventIds() -> Set<UUID> {
        var ids: Set<UUID> = []
        for device in devices { for event in device.outbox { ids.insert(event.id) } }
        for apple in appleIDs { for event in apple.memberEvents { ids.insert(event.id) } }
        return ids
    }

    private func randomLiveChild() -> UUID? {
        let live = liveChildIds
        guard !live.isEmpty else { return nil }
        return live[rng.int(0 ... (live.count - 1))]
    }

    // MARK: - 同步

    private func actSyncRandomDevice() {
        let pool = recordingDevices
        guard !pool.isEmpty else { return }
        sync(pool[rng.int(0 ... (pool.count - 1))])
    }

    private func sync(_ device: SimDevice, skipLocalWriteBack: Bool = false) {
        guard device.kind.isEnabled117 else { return }
        guard step > device.blockedUntilStep else {
            log("\(device.label) 讀不到 AppConfig，這一輪整個跳過（事件留在 outbox）")
            return
        }
        switch device.kind {
        case .creator117: syncCreator(device, skipLocalWriteBack: skipLocalWriteBack)
        case .member117: syncMember(device)
        case .legacy116: break
        }
        noteOriginSynced(device)
    }

    /// §3.2：建立者讀取、合併、套用事件、條件寫入，**寫入成功之後才改本機**。
    private func syncCreator(_ device: SimDevice, skipLocalWriteBack: Bool = false) {
        tick += 1
        var attempts = 0
        while attempts < 4 {
            attempts += 1
            let readTag = server.changeTag
            recoverExtrasIfNeeded(device)
            device.sessionEpoch = server.epoch

            let (result, candidateById) = computeCreatorApply(device)
            if server.changeTag == readTag {
                commit(result: result, candidates: candidateById, by: device)
                if !skipLocalWriteBack {
                    pruneOutbox(device)
                    recomputeLocal(device: device)
                }
                return
            }
            stats.conflicts += 1
            log("\(device.label) 條件寫入遇到 serverRecordChanged，重讀重算（第 \(attempts) 次）")
        }
        failures.append("第 \(step) 步：\(device.label) 連續 4 次條件寫入都失敗，模擬器設計有問題")
    }

    private func computeCreatorApply(_ device: SimDevice) -> (StarApplyResult, [UUID: StarEvent]) {
        var candidates: [DatedStarEvent] = []
        var byId: [UUID: StarEvent] = [:]
        for event in device.outbox {
            candidates.append(DatedStarEvent(event: event, serverSeenAt: now))
            byId[event.id] = event
        }
        for apple in appleIDs where !apple.isCreator {
            for event in apple.memberEvents {
                candidates.append(DatedStarEvent(event: event, serverSeenAt: apple.memberModified))
                byId[event.id] = event
            }
        }
        for dated in replayQueue {
            candidates.append(dated)
            byId[dated.event.id] = dated.event
        }
        replayQueue.removeAll()

        let input = StarApplyInput(
            base: serverBaseline(),
            candidates: candidates,
            applied: server.applied,
            decided: server.decided,
            register: server.register,
            epoch: server.epoch,
            approvedOldGenerationIds: approvedOldGeneration,
            now: now,
            knownChildIds: knownChildIds,
            clockPolicy: .advanceWhenChanged,
            // 套用端用的是「這台建立者裝置自己的行事曆」（PR6a 會傳 `.current`）。
            // M1 之後曆法被正規化掉、只剩時區有作用；M1 之前，建立者公曆／成員民國曆時
            // 暫存器 cutoff 的字串比大小會把成員的全勤事件判成過期（F2，星星遺失）。
            calendar: device.calendar
        )
        return (StarEventLedger.apply(input), byId)
    }

    private func commit(result: StarApplyResult, candidates: [UUID: StarEvent], by device: SimDevice) {
        stats.applies += 1

        // (c)：同一筆事件不准被套用兩次。
        for id in result.appliedOrder {
            if let previous = appliedLog[id], !allowedReapply.contains(id) {
                let describe = truth.first(where: { $0.eventId == id })?.describe ?? "（找不到動作）"
                failures.append("(c) 事件 \(short(id)) 被套用兩次：第 \(previous) 步與第 \(step) 步。動作＝\(describe)")
                return
            }
            if appliedLog[id] == nil { appliedLog[id] = step }
            allowedReapply.remove(id)
        }

        // (b') 模型自檢：被套用的事件，一定要有一筆「算數」的標準答案對得上。
        // 沒有的話不是程式重複套用，就是模擬器把結局分類錯了——兩種都要當場停下來，
        // 不要拖到最後變成一句看不懂的「差了 N 顆」。
        for id in result.appliedOrder where !truth.contains(where: { $0.eventId == id && $0.counts }) {
            let entries = truth.filter { $0.eventId == id }
                .map { "第 \($0.seq) 步 \($0.expectation.rawValue)：\($0.describe)" }
            failures.append("(b') 第 \(step) 步 \(device.label) 套用了事件 \(short(id))，"
                            + "但它的標準答案沒有任何一筆算數（ep＝\(candidates[id]?.ep ?? "?")、目前 epoch＝\(server.epoch)）："
                            + entries.joined(separator: "；"))
            return
        }

        // (b'') 實測前必修 C 的模型自檢：ledger 因為「配對扣星已略過」而跟著略過的退回，
        // 標準答案一定不能算數（家長略過扣星的那一刻、或退回記下的那一刻就已經改成 pairedDebitSkipped）。
        // 算數的話不是 ledger 把退回錯判成略過（星星遺失），就是模擬器漏改分類。
        for event in result.skippedWithPairedDebit where truth.contains(where: { $0.eventId == event.id && $0.counts }) {
            let entries = truth.filter { $0.eventId == event.id }
                .map { "第 \($0.seq) 步 \($0.expectation.rawValue)：\($0.describe)" }
            failures.append("(b'') 第 \(step) 步 \(device.label) 把退回 \(short(event.id)) 判成「配對扣星已略過」，"
                            + "但它的標準答案算數：" + entries.joined(separator: "；"))
            return
        }

        // (b''') 實測前必修 C：套用的退回，它配的扣星如果**就在這一批候選裡**、卻沒有被套用（等家長確認、
        // 小孩刪除中……），退回應該跟著等——先套用的話，扣星之後被略過就是淨多星。扣星不在這一批（只在
        // 別台裝置的 outbox，這一台讀不到）才是已知殘留（`creditsAppliedBeforeDebitSkip`），ledger 不可能等。
        let appliedNow = Set(result.appliedOrder)
        for credit in result.appliedOrder {
            guard let debitId = debitByCredit[credit], candidates[debitId] != nil else { continue }
            let debitSettled = appliedNow.contains(debitId) || server.applied.contains(debitId)
                || server.decided.decision(for: debitId) == .applied
            guard debitSettled else {
                let describe = truth.first(where: { $0.eventId == credit })?.describe ?? "（找不到動作）"
                failures.append("(b''') 第 \(step) 步 \(device.label) 套用了退回 \(short(credit))，但它配的扣星 "
                                + "\(short(debitId)) 就在這一批、還沒被套用——退回應該跟著等。動作＝\(describe)")
                return
            }
        }

        server.stars = result.values
        for (id, day) in result.newlyApplied { server.applied.insert(id, firstSeenDay: day) }
        // 家長按過［套用］而且這一輪真的套用成功的，現在才和 A 一起寫進 extDecidedStarEvents，
        // 下一輪才不會再問一次（§4.6）。
        for id in result.appliedOrder where approvedOldGeneration.contains(id) {
            server.decided.record(id, .applied, day: ExtDay.day(for: now))
            decidedLog.insert(id)
            approvedOldGeneration.remove(id)
        }
        // 實測前必修 C：和產品碼的 planner 一樣，跟著扣星略過的退回以 skipped 寫進已決定清單。
        for event in result.skippedWithPairedDebit {
            server.decided.record(event.id, .skipped, day: ExtDay.day(for: now))
            decidedLog.insert(event.id)
        }
        stats.pairedSkips += result.skippedWithPairedDebit.count
        stats.pairedWaits += result.waitingForPairedDebit.count
        // 實測前必修 C 的可見性：這一輪讀到的扣星事件（不論套用、等確認或保留），它們的兌換／約定內容
        // 和事件在同一筆成員記錄（或同一台建立者裝置）裡，這一次寫入之後就在家庭資料裡、全家看得到。
        for id in candidates.keys {
            if let index = redemptionIndexBySpend[id] { redemptions[index].published = true }
            if let penaltyId = penaltyByApply[id] { penalties[penaltyId]?.published = true }
        }
        server.register = result.register
        server.changeTag += 1
        server.modified = now
        server.hasDataJSON = true
        // 這一次寫出去的 dataJSON ＝ 當下沒被刪／park 的小孩；被刪的小孩不在快照裡、事件也 held，
        // `result.values` 對他只是 B 原樣（暫存跟著寫入走）。
        server.absentFromDataJSON = deletedChildIds

        for clamp in result.clamped {
            stats.clamps += 1
            clampAdjust[clamp.child, default: SimAdjust()].cur += clamp.lostCurrent
            clampAdjust[clamp.child, default: SimAdjust()].tot += clamp.lostTotal
            log("★ 夾到 0：小孩 \(short(clamp.child)) 少算 currentStars \(clamp.lostCurrent)／total \(clamp.lostTotal)（有紀錄、會出卡片）")
        }
        for event in result.needsConfirmation where pendingConfirmation[event.id] == nil {
            pendingConfirmation[event.id] = event
        }
        stats.heldEvents += result.heldForMissingChild.count

        device.appliedMirror = server.applied
        device.decidedMirror = server.decided
        device.registerMirror = server.register
        device.starsWrittenMirror = server.stars

        log("   暫存器：\(registerDump())")
        if !result.appliedOrder.isEmpty || !result.needsConfirmation.isEmpty {
            log("↳ \(device.label) 套用 \(result.appliedOrder.count) 筆"
                + "（等確認 \(result.needsConfirmation.count)、小孩已刪保留 \(result.heldForMissingChild.count)"
                + "、已在 A \(result.skippedAlreadyApplied.count)、已決定 \(result.skippedAlreadyDecided.count)"
                + "、暫存器過時 \(result.supersededBonus.count)）："
                + result.appliedOrder.map { short($0) }.joined(separator: " "))
        }

        checkRunningTotals(after: "第 \(step) 步 \(device.label) 套用 \(result.appliedOrder.count) 筆事件")
    }

    private func pruneOutbox(_ device: SimDevice) {
        device.outbox.removeAll { server.applied.contains($0.id) || server.decided.decision(for: $0.id) != nil }
    }

    /// §3.1／§3.3：成員把 outbox 併進自己的記錄，再依 canonical 重算本機值。
    private func syncMember(_ device: SimDevice) {
        tick += 1
        device.sessionEpoch = server.epoch
        let apple = appleIDs[device.appleID]
        apple.memberHistory.append((events: apple.memberEvents, modified: apple.memberModified))
        if apple.memberHistory.count > 6 { apple.memberHistory.removeFirst() }

        var union = apple.memberEvents
        let existing = Set(union.map(\.id))
        for event in device.outbox where !existing.contains(event.id) { union.append(event) }
        // 看到 id 進 A 或已決定才移除（I5）。
        union.removeAll { server.applied.contains($0.id) || server.decided.decision(for: $0.id) != nil }
        // 走一次正式的線上格式，確保欄位不會在編解碼時掉（§4.1）。
        if let data = StarEvent.encodeList(union) {
            let decoded = StarEvent.decodeList(data)
            if decoded.events.count != union.count {
                failures.append("第 \(step) 步：成員記錄 starEventsJSON 編解碼掉了事件（\(union.count) → \(decoded.events.count)）")
                return
            }
            union = decoded.events
        }
        apple.memberEvents = union
        apple.memberModified = now
        pruneOutbox(device)
        recomputeLocal(device: device)
    }

    /// §4.3 第二段＋§4.8：本機 store／畫面＝ canonical ＋ **自己的**待套用事件
    /// （`e ∈ 本機 outbox ∪ 自己 Apple ID 的成員記錄 starEventsJSON`）；
    /// 對不起來而且本機時鐘比 canonical 新的小孩**這一輪不覆蓋**。
    ///
    /// 刻意**不**把同一個 Apple ID 上另一台裝置的 outbox 算進來：那一份別台看不到，
    /// 這正是 §4.8「同 Apple ID 的兩台 1.17 可能暫時顯示不同的值」的來源。
    private func recomputeLocal(device: SimDevice) {
        let apple = appleIDs[device.appleID]
        var pending: [DatedStarEvent] = []
        var seen: Set<UUID> = []
        for event in device.outbox where !seen.contains(event.id) {
            pending.append(DatedStarEvent(event: event, serverSeenAt: now))
            seen.insert(event.id)
        }
        for event in apple.memberEvents where !seen.contains(event.id) {
            pending.append(DatedStarEvent(event: event, serverSeenAt: now))
            seen.insert(event.id)
        }

        let input = StarApplyInput(
            base: serverBaseline(),
            candidates: pending,
            applied: server.applied,
            decided: server.decided,
            register: server.register,
            epoch: server.epoch,
            approvedOldGenerationIds: approvedOldGeneration,
            now: now,
            knownChildIds: knownChildIds,
            clockPolicy: .keepCanonical,
            // 同上：顯示值也是這台裝置自己算的。
            calendar: device.calendar
        )
        let expected = StarEventLedger.displayValues(input)

        // 被刪／park 的小孩在每台裝置上都是隱藏的一列：`applyStarsToLocalStore`／`recalculateLocalStars`
        // 都跳過他，本機值原樣留著，復原之後才重算。
        for child in childIds where !deletedChildIds.contains(child) {
            let canonical = server.stars[child] ?? .zero
            let local = apple.localStars[child] ?? .zero
            let target = expected[child] ?? canonical
            if StarEventLedger.isUnexplained(local: local, canonical: canonical, expected: target) {
                if var diff = apple.unexplained[child] {
                    diff.successfulReadsSince += 1
                    diff.localValue = local
                    diff.canonicalPlusPending = target
                    apple.unexplained[child] = diff
                } else {
                    apple.unexplained[child] = UnexplainedStarDiff(childId: child, firstSeenAt: now,
                                                                   localValue: local, canonicalPlusPending: target)
                    stats.unexplainedDiffs += 1
                    log("§4.8 無法解釋的差異：\(apple.author) 的小孩 \(short(child)) 本機 \(local.currentStars) ≠ 預期 \(target.currentStars)，這一輪不覆蓋")
                }
            } else {
                apple.unexplained[child] = nil
                apple.localStars[child] = target
            }
        }
    }

    // MARK: 條件寫入衝突與「寫入成功、改本機之前被殺」

    private func actConflictingWrite() {
        let pool = creatorDevices.filter { step > $0.blockedUntilStep }
        guard pool.count >= 2 else { return }
        let first = pool[0]
        let second = pool[1]
        log("兩台建立者裝置同時套用同一批事件：\(first.label) 先寫成功，\(second.label) 收到 serverRecordChanged")
        // 兩台都基於同一個 changeTag 算完；先寫的成功，後寫的被拒後重讀重算。
        tick += 1
        recoverExtrasIfNeeded(first)
        first.sessionEpoch = server.epoch
        second.sessionEpoch = server.epoch
        let (resultA, candidatesA) = computeCreatorApply(first)
        let (resultB, _) = computeCreatorApply(second)   // 兩台基於同一個 changeTag
        commit(result: resultA, candidates: candidatesA, by: first)
        guard failures.isEmpty else { return }
        pruneOutbox(first)
        recomputeLocal(device: first)
        stats.conflicts += 1
        // 第二台的條件寫入以舊的 changeTag 送出 → serverRecordChanged，結果整個作廢。
        // 如果它真的寫出去，`resultB` 裡這些 id 就會被套用第二次——這就是條件寫入擋掉的東西。
        let wouldDoubleApply = resultB.appliedOrder.filter { server.applied.contains($0) }
        if !wouldDoubleApply.isEmpty {
            log("條件寫入擋下 \(wouldDoubleApply.count) 筆會被重複套用的事件（\(second.label) 的結果作廢）")
        }
        syncCreator(second)
    }

    private func actKillAfterWriteBeforeLocal() {
        let pool = creatorDevices.filter { step > $0.blockedUntilStep }
        guard let device = pool.first else { return }
        log("\(device.label) 在「條件寫入成功、改本機之前」被殺掉（outbox 沒清、本機沒更新）")
        syncCreator(device, skipLocalWriteBack: true)
    }

    private func actReplayOldMemberRecord() {
        let pool = appleIDs.filter { !$0.isCreator && !$0.memberHistory.isEmpty }
        guard !pool.isEmpty else { return }
        let apple = pool[rng.int(0 ... (pool.count - 1))]
        let old = apple.memberHistory[rng.int(0 ... (apple.memberHistory.count - 1))]
        guard !old.events.isEmpty else { return }
        replayQueue.append(contentsOf: old.events.map { DatedStarEvent(event: $0, serverSeenAt: old.modified) })
        log("重放 \(apple.author) 的舊成員記錄（\(old.events.count) 筆事件，伺服器時間 \(shortTime(old.modified))）")
    }

    // MARK: 1.16 裝置

    private func actLegacyLocalChange() {
        let pool = legacyDevices
        guard !pool.isEmpty, let child = randomLiveChild() else { return }
        let device = pool[rng.int(0 ... (pool.count - 1))]
        let delta = rng.chance(60) ? rng.int(1 ... 8) : -rng.int(1 ... 6)
        let apple = appleIDs[device.appleID]
        let current = apple.localStars[child]?.currentStars ?? 0
        let actual = delta < 0 ? -min(-delta, current) : delta
        guard actual != 0 else { return }
        recordStarChange(device: device, child: child, dCur: actual, dTot: max(0, actual), src: "",
                         describe: "\(device.label)（1.16）本機改星星 δ=\(actual)")
    }

    /// 1.16 用最後寫入者勝把自己的本機值寫回家庭記錄。**走正式的 `SnapshotMergeService.merge`。**
    private func actLegacyOverwrite() {
        let pool = legacyDevices
        guard !pool.isEmpty else { return }
        let device = pool[rng.int(0 ... (pool.count - 1))]
        let apple = appleIDs[device.appleID]
        let before = server.stars
        let resolution = SnapshotMergeService.merge(local: localSnapshot(from: apple.localStars),
                                                    remote: snapshot(from: server.stars))
        applyLegacyWrite(merged: resolution.merged, before: before, apple: apple,
                         describe: "\(device.label)（1.16）寫回家庭記錄，星星群組走最後寫入者勝")
    }

    /// 舊版新建 family-<code>：dataJSON 還在，ext* 全部遺失（§4.6 第 1 條）。
    private func actLegacyRecreateRecord() {
        let pool = legacyDevices
        guard !pool.isEmpty else { return }
        let device = pool[rng.int(0 ... (pool.count - 1))]
        // 先讓每一台建立者裝置同步一次，再把鏡像統一對齊到「重建當下的伺服器狀態」。
        //
        // **為什麼要多這一步（PR 說明的發現 1）：** 兩台建立者裝置依序同步時，先同步的那一台
        // 鏡像會落後後同步那一台一次寫入。如果落後的那一台去做 §4.6 的還原，
        // `extDailyBonus` 會被還原成**比實際舊**的值；接下來同一天的全勤事件
        // 就會拿舊的 amount 當基準再加一次差額 —— 星星重複加（F1）。
        // A 有 epoch 保護（舊世代事件預設略過），**全勤暫存器沒有任何保護**。
        // 規格 §4.6 只寫了還原 A 與 extDecidedStarEvents，沒有定義暫存器該怎麼辦，
        // 也沒有定義鏡像落後時的預期值，所以模擬器把場景收斂到「重建當下全家鏡像一致」，
        // 落後鏡像那一條留在 PR 說明裡當待解問題（種子 30 是可重現的例子）。
        for creator in creatorDevices { syncCreator(creator) }
        guard failures.isEmpty else { return }
        for creator in creatorDevices {
            creator.appliedMirror = server.applied
            creator.decidedMirror = server.decided
            creator.registerMirror = server.register
            creator.starsWrittenMirror = server.stars
        }

        let apple = appleIDs[device.appleID]
        let before = server.stars
        var wiped = SimServer(modified: now)
        // 1.16 的本機匯出也排除 parked 小孩：重建後的 dataJSON 沒有他，ext 裡的基準暫存也一起沒了，
        // 等下一次建立者同步用鏡像還原（`recoverExtrasIfNeeded`）。
        wiped.stars = snapshotStars(localSnapshot(from: apple.localStars))
        wiped.absentFromDataJSON = deletedChildIds
        wiped.changeTag = server.changeTag + 1
        wiped.generation = server.generation
        wiped.hasDataJSON = true
        wiped.epoch = ""
        server = wiped
        stats.extrasLosses += 1
        stats.legacyWrites += 1
        for child in childIds where !deletedChildIds.contains(child) {
            let after = server.stars[child] ?? .zero
            let old = legacyBefore(child, before: before)
            legacyAdjust[child, default: SimAdjust()].cur += after.currentStars - old.cur
            legacyAdjust[child, default: SimAdjust()].tot += after.totalStarsEarned - old.tot
        }
        log("\(device.label)（1.16）重建了家庭記錄：ext* 全部遺失，等建立者用 AppliedMirror 還原")
        checkRunningTotals(after: "第 \(step) 步 舊版重建家庭記錄")
    }

    private func applyLegacyWrite(merged: FamilySnapshotData, before: [UUID: StarsValue],
                                  apple: SimAppleID, describe: String) {
        let values = snapshotStars(merged)
        // 1.16 只寫 dataJSON、不碰 ext：被刪／park 的小孩不在兩邊的快照裡，他在 ext 裡的基準暫存留著。
        var next = values
        for child in deletedChildIds { next[child] = before[child] }
        server.stars = next
        server.absentFromDataJSON = deletedChildIds
        server.changeTag += 1
        server.modified = now
        stats.legacyWrites += 1
        for child in childIds where !deletedChildIds.contains(child) {
            let after = values[child] ?? .zero
            let old = legacyBefore(child, before: before)
            legacyAdjust[child, default: SimAdjust()].cur += after.currentStars - old.cur
            legacyAdjust[child, default: SimAdjust()].tot += after.totalStarsEarned - old.tot
        }
        // 1.16 自己也把合併結果寫回本機 store（`mergeRemote`），同一個 Apple ID 的裝置跟著鏡射；
        // parked 小孩隱藏的那一列不在合併結果裡，原樣留著。
        for (child, value) in values { apple.localStars[child] = value }
        log(describe)
        checkRunningTotals(after: "第 \(step) 步 1.16 寫回")
    }

    /// 1.16 覆寫記帳（`legacyAdjust`）的「覆寫前的值」。伺服器條目在（正常情況）就用它；
    /// 條目**遺失**時（舊版重建把 ext 洗掉、鏡像還原之前的窗口——只有已刪小孩的暫存會這樣遺失，
    /// 復原動作又可能讓他在窗口內回到活著）用**使用者視角的目前值**（＝預期公式此刻的值，
    /// (a) 不變式保證遺失前一刻兩者相等）。拿 0 當前值會把小孩的整個星星值誤記成一次覆寫差
    /// ——ext 遺失是記錄層的事故，使用者看到的 canonical 並沒有變（種子 1330 抓到的模型記帳縫）。
    private func legacyBefore(_ child: UUID, before: [UUID: StarsValue]) -> (cur: Int, tot: Int) {
        if let value = before[child] { return (value.currentStars, value.totalStarsEarned) }
        return expectedCanonical(child)
    }

    /// §4.6：建立者讀到「有 dataJSON 但沒有 extEpoch」→ 產生新 epoch，用本機鏡像還原 A。
    private func recoverExtrasIfNeeded(_ device: SimDevice) {
        guard FamilyRecordExtras.extrasLostToLegacyRebuild(current: server.epoch.isEmpty ? nil : server.epoch,
                                                           recordHasDataJSON: server.hasDataJSON) else { return }
        let fresh = "EP-\(rng.uuid().uuidString.prefix(8))"
        let decision = FamilyRecordExtras.decideEpoch(current: nil, recordHasDataJSON: true,
                                                      extSyncState: nil, configGeneration: nil,
                                                      newEpoch: { fresh })
        guard case .create(let epoch, let reason) = decision else { return }
        server.epoch = epoch
        server.applied = device.appliedMirror
        server.decided = device.decidedMirror
        // §4.6 只寫了還原 A 與 extDecidedStarEvents。全勤暫存器不一起還原的話，
        // 同一天後續的 bonusset 會拿 0 當基準再加一次（重複加星），所以這裡一起還原。
        // 這是模擬器對規格的補充，要寫進 PR 說明。
        server.register = device.registerMirror
        // 設計 §5.5：`extStarsWritten` 一起鏡、一起還原——只補重建後的 dataJSON 沒有的小孩
        // （被刪／park 的），dataJSON 有的以 dataJSON 為準（`AppliedMirror.restored` 同一條規則）。
        for (child, value) in device.starsWrittenMirror where server.stars[child] == nil {
            server.stars[child] = value
        }
        markInFlightEventsAsOldGeneration()
        log("\(device.label) 偵測到 \(reason == .extrasLostToLegacyRebuild ? "舊版重建" : "第一次啟用")，換 epoch \(epoch)，"
            + "用鏡像還原 A（\(server.applied.count) 筆）、已決定（\(server.decided.count) 筆）、暫存器 \(registerDump())")
    }

    // MARK: 開關換世代、AppConfig、小孩刪除復原、家長確認

    private func actFlipSwitch() {
        server.generation += 1
        let fresh = "EP-\(rng.uuid().uuidString.prefix(8))"
        let decision = FamilyRecordExtras.decideEpoch(
            current: server.epoch, recordHasDataJSON: true,
            extSyncState: ExtSyncState(on: true, generation: server.generation - 1, decidedAt: now),
            configGeneration: server.generation, newEpoch: { fresh })
        guard case .rotate(_, let to, _) = decision else { return }
        server.epoch = to
        server.changeTag += 1
        server.modified = now
        stats.generationFlips += 1
        markInFlightEventsAsOldGeneration()
        log("開關關閉再打開：generation → \(server.generation)，epoch → \(to)；還沒套用的事件全部變成舊世代")
    }

    /// 還沒進 A 的事件在換世代／舊版重建之後一律不自動套用（I4）。
    private func markInFlightEventsAsOldGeneration() {
        // 家長是對「上一個世代的那一批」按的［套用］。世代再換一次，同意就作廢，
        // 事件退回等確認——否則那個 id 會在新世代被自動放行，家長從來沒同意過這一次。
        // （PR6a 的 `approvedOldGenerationIds` 要跟著 epoch 存，不要當成永久白名單。）
        approvedOldGeneration.removeAll()
        pendingConfirmation.removeAll()
        for index in truth.indices {
            guard let id = truth[index].eventId else { continue }
            guard truth[index].expectation == .shouldApply || truth[index].expectation == .crossTimezone else { continue }
            guard appliedLog[id] == nil else { continue }
            truth[index].expectation = .oldGeneration
        }
    }

    private func actAppConfigUnreadable() {
        let pool = recordingDevices
        guard !pool.isEmpty else { return }
        let device = pool[rng.int(0 ... (pool.count - 1))]
        device.blockedUntilStep = step + rng.int(3 ... 15)
        log("\(device.label) 讀不到 AppConfig，到第 \(device.blockedUntilStep) 步為止不同步")
    }

    private func actDeleteChild() {
        // 至少留一個小孩，序列才有東西可做——把掛號中的延遲刪除也算成「將要消失的」，
        // 全部到期之後仍然要剩至少一個。
        let candidates = liveChildIds.filter { heldDeletions[$0] == nil }
        guard candidates.count > 1 else { return }
        let child = candidates[rng.int(0 ... (candidates.count - 1))]
        finalizeChildDeletion(child, describe: "刪掉小孩")
    }

    /// §5.4：成員刪小孩走發布延遲（設計 §9.4 承諾的動作）。延遲期間小孩完全照常——事件照常記、
    /// 照常套用、canonical 快照有他；到期那一刻（`expireHeldDeletions`）才等同 `actDeleteChild`。
    private func actDeleteChildHeld() {
        let candidates = liveChildIds.filter { heldDeletions[$0] == nil }
        guard candidates.count > 1 else { return }
        let child = candidates[rng.int(0 ... (candidates.count - 1))]
        let due = step + rng.int(2 ... 30)
        heldDeletions[child] = due
        stats.heldChildDeletes += 1
        log("成員刪小孩 \(short(child))，發布延遲中（第 \(due) 步到期）：期間照常顯示、事件照常套用（§5.4）")
    }

    /// 到期的延遲刪除在下一個動作（或收斂）前生效。每步都檢查，序列與收斂都涵蓋。
    private func expireHeldDeletions() {
        // **決定性順序**：Dictionary 的迭代順序每次跑都可能不同，固定種子就重播不出來。
        for child in heldDeletions.keys.sorted(by: ExtBinary.less) {
            guard let due = heldDeletions[child], step >= due else { continue }
            finalizeChildDeletion(child, describe: "延遲到期，刪掉小孩")
        }
    }

    /// 立即刪與延遲到期共用的刪除本體（I5：canonical 快照消失、事件保留、暫存留在 extStarsWritten）。
    private func finalizeChildDeletion(_ child: UUID, describe: String) {
        deletedChildIds.insert(child)
        knownChildIds.remove(child)
        heldDeletions.removeValue(forKey: child)
        for index in truth.indices where truth[index].child == child {
            guard let id = truth[index].eventId, appliedLog[id] == nil else { continue }
            if truth[index].expectation == .shouldApply || truth[index].expectation == .crossTimezone {
                truth[index].expectation = .childDeleted
            }
        }
        log("\(describe) \(short(child))：從 canonical 快照消失、指到它的事件保留、不套用（I5）；"
            + "星星群組 \(server.stars[child]?.currentStars ?? 0)/\(server.stars[child]?.totalStarsEarned ?? 0) 留在 extStarsWritten 當基準暫存")
    }

    private func actRestoreChild() {
        // **決定性挑選**：Set 的迭代順序在 Swift 每次跑都可能不同，固定種子就重播不出來。
        guard let child = deletedChildIds.sorted(by: ExtBinary.less).first else { return }
        deletedChildIds.remove(child)
        knownChildIds.insert(child)
        var ids: [UUID] = []
        for index in truthByChild[child] ?? [] where truth[index].expectation == .childDeleted {
            if let id = truth[index].eventId, !ids.contains(id) { ids.append(id) }
        }
        for id in ids { reclassify(eventId: id, to: .shouldApply, from: [.childDeleted]) }
        log("復原小孩 \(short(child))：回到 canonical 快照、B 從暫存補回，保留的事件照常套用（\(ids.count) 個事件 id）")
    }

    /// §5.3：家長在「最近刪除」從 vault 復原（設計 §9.4 承諾的動作）。星星的記帳語意和
    /// `actRestoreChild`（家長按［保留］）相同——B 從暫存補回、保留的事件恢復套用；差別是
    /// 復原那台建立者裝置的本機值被**種子**（鏡像裡的暫存）蓋掉、時鐘＝種子的時鐘（設計 §7）。
    /// 鏡像沒有他的暫存 → 產品碼回 `.needsSyncFirst`、什麼都不動（6b 驗收 B1），這裡就跳過。
    private func actRestoreFromVault() {
        guard let child = deletedChildIds.sorted(by: ExtBinary.less).first else { return }
        let pool = creatorDevices
        guard !pool.isEmpty else { return }
        let device = pool[rng.int(0 ... (pool.count - 1))]
        guard let seed = device.starsWrittenMirror[child] else {
            log("vault 復原小孩 \(short(child))：\(device.label) 的鏡像沒有他的暫存 → needsSyncFirst，這一步不做（B1）")
            return
        }
        deletedChildIds.remove(child)
        knownChildIds.insert(child)
        appleIDs[device.appleID].localStars[child] = seed
        var ids: [UUID] = []
        for index in truthByChild[child] ?? [] where truth[index].expectation == .childDeleted {
            if let id = truth[index].eventId, !ids.contains(id) { ids.append(id) }
        }
        for id in ids { reclassify(eventId: id, to: .shouldApply, from: [.childDeleted]) }
        stats.vaultRestores += 1
        log("家長在 \(device.label) 從 vault 復原小孩 \(short(child))：本機＝種子（暫存 \(seed.currentStars)/\(seed.totalStarsEarned)）、"
            + "B 從暫存補回，保留的事件照常套用（\(ids.count) 個事件 id）")
    }

    private func actParentDecision() {
        guard !pendingConfirmation.isEmpty else { return }
        let ids = pendingConfirmation.keys.sorted { ExtBinary.less($0, $1) }
        let id = ids[rng.int(0 ... (ids.count - 1))]
        guard let event = pendingConfirmation.removeValue(forKey: id) else { return }
        stats.parentDecisions += 1
        // 全勤暫存器的舊世代事件一律［略過］：規格 §4.6 的預設就是略過，
        // 而「套用一筆舊世代的 bonusset」的預期金額規格沒有定義。
        let apply = event.kind == .general && rng.chance(40)
        if apply {
            // **順序有意義**：只放進 `approvedOldGenerationIds`，**這一輪還不能寫 extDecidedStarEvents**。
            // `StarEventLedger.apply` 的過濾順序是 A → 批內重複 → decided → ep，
            // decided 排在 ep 檢查**之前**：先寫 decided(.applied) 的話，這筆事件會被
            // 當成「已經決定過」直接略過，家長按了［套用］卻永遠加不到星星（F2）。
            // 正確作法是套用成功、和 A 一起寫出去（見 `commit`）。
            approvedOldGeneration.insert(id)
            if server.applied.contains(id) {
                // A 已經收錄這筆，ledger 會在 ep 檢查之前就擋掉：家長按了也不會再加一次。
                // 這是正確行為，不產生新的標準答案。
                log("家長按［套用］但事件 \(short(id)) 已經在 A 裡，ledger 會略過（不會重複加）")
            } else if appliedLog[id] != nil,
                      creatorDevices.contains(where: { $0.appliedMirror.contains(id) }) {
                // 舊版重建剛把伺服器上的 A 洗掉，但**建立者的 AppliedMirror 還留著這筆**：
                // 下一次建立者同步會先 `recoverExtrasIfNeeded` 把 A 還原回去，這筆又變成
                // 「已在 A」，ledger 照樣略過。家長按了也不會再加一次，和上面那一支同理。
                // （`actLegacyRecreateRecord` 在重建當下把所有建立者的鏡像設成同一份，
                //   所以只要有一台留著，先同步的那一台就會把它還原回去。）
                log("家長按［套用］但事件 \(short(id)) 還在建立者的 AppliedMirror 裡，"
                    + "還原 A 之後 ledger 會略過（不會重複加）")
            } else if appliedLog[id] != nil {
                // 舊版重建把 A 洗掉、鏡像也沒收錄：家長按［套用］就是明確要再加一次。
                allowedReapply.insert(id)
                appendTruth(SimTruthEntry(seq: step, child: event.child, deviceLabel: "家長確認卡",
                                          eventId: id, dCur: event.dCur, dTot: event.dTot,
                                          bonusDay: nil, bonusAmount: nil, expectation: .shouldApply,
                                          describe: "家長在確認卡上對已套用過的事件 \(short(id)) 按［套用］，刻意再加一次 δ=\(event.dCur)"))
            } else {
                // 小孩還在刪除狀態時，家長按［套用］也只會讓事件繼續保留（I5），不會生效。
                let target: SimExpectation = deletedChildIds.contains(event.child) ? .childDeleted : .shouldApply
                reclassify(eventId: id, to: target, from: [.oldGeneration, .parentSkipped, .childDeleted])
            }
            log("家長在確認卡上按［套用］：事件 \(short(id))")
        } else {
            server.decided.record(id, .skipped, day: ExtDay.day(for: now))
            decidedLog.insert(id)
            if appliedLog[id] == nil {
                for index in truth.indices where truth[index].eventId == id
                    && truth[index].expectation != .duplicateSource && truth[index].expectation != .sameIdDifferentDelta {
                    truth[index].expectation = .parentSkipped
                }
                // 實測前必修 C：略過的若是扣星，配它的退回（還沒套用的）跟著不算數。
                notePairedCredits(ofSkippedDebit: id)
            }
            log("家長在確認卡上按［略過］：事件 \(short(id))")
        }
        server.changeTag += 1
        server.modified = now
    }

    // MARK: - 收斂到靜止

    private func quiesce() {
        // 放一小時再看，§4.8 的寬限期才會到（30 分鐘 ＋ 至少 2 輪成功讀取）。
        step += 90
        for device in devices { device.blockedUntilStep = -1 }
        // 延遲刪除的到期最遲在掛號後 30 步，+90 之後全部到期（收斂是「所有延遲都走完」的世界）。
        expireHeldDeletions()
        log("—— 收斂：解除所有 AppConfig 封鎖，時間前進到 \(shortTime(now)) ——")

        for round in 0 ..< 14 {
            let before = worldFingerprint()
            // 家長把剩下的確認卡全部按［略過］（規格 §4.6 的預設）。
            while let id = pendingConfirmation.keys.sorted(by: { ExtBinary.less($0, $1) }).first {
                pendingConfirmation.removeValue(forKey: id)
                server.decided.record(id, .skipped, day: ExtDay.day(for: now))
                decidedLog.insert(id)
                guard appliedLog[id] == nil else { continue }
                reclassify(eventId: id, to: .parentSkipped,
                           from: [.oldGeneration, .shouldApply, .crossTimezone, .childDeleted])
                notePairedCredits(ofSkippedDebit: id)
            }
            for device in memberDevices { syncMember(device) }
            guard failures.isEmpty else { return }
            for device in creatorDevices { syncCreator(device) }
            guard failures.isEmpty else { return }
            for device in memberDevices { syncMember(device) }
            guard failures.isEmpty else { return }
            step += 1
            if worldFingerprint() == before && pendingConfirmation.isEmpty {
                log("—— 第 \(round + 1) 輪收斂完成 ——")
                settleUnexplainedGrace()
                return
            }
        }
        log("—— 收斂跑滿 14 輪 ——")
        settleUnexplainedGrace()
    }

    /// 收斂當下才冒出來的 §4.8 差異還沒過寬限期（30 分鐘＋至少 2 輪讀取）。
    /// 再放一小時、多讀兩輪，這樣 (d) 才能要求「每一筆差異都是會出確認卡的差異」，
    /// 而不是把「時間還沒到」當成合格。
    private func settleUnexplainedGrace() {
        step += 60
        for _ in 0 ..< 2 {
            for device in memberDevices { syncMember(device) }
            guard failures.isEmpty else { return }
            for device in creatorDevices { syncCreator(device) }
            guard failures.isEmpty else { return }
            step += 5
        }
        log("—— 再放一小時讓 §4.8 的寬限期到期（現在 \(shortTime(now))）——")
    }

    private func worldFingerprint() -> String {
        var parts: [String] = []
        for child in childIds.sorted(by: ExtBinary.less) {
            let value = server.stars[child] ?? .zero
            parts.append("\(short(child)):\(value.currentStars)/\(value.totalStarsEarned)")
        }
        parts.append("A=\(server.applied.count)")
        parts.append("D=\(server.decided.count)")
        for device in devices { parts.append("\(device.label)=\(device.outbox.count)") }
        for apple in appleIDs where !apple.isCreator { parts.append("\(apple.author)=\(apple.memberEvents.count)") }
        return parts.joined(separator: ",")
    }

    // MARK: - 不變式

    /// 每次伺服器的星星被改動之後都跑一次（(a) 的連續版本），這樣失敗會停在出事的那一步。
    private func checkRunningTotals(after context: String) {
        guard failures.isEmpty else { return }
        for child in childIds where !deletedChildIds.contains(child) {
            let expected = expectedCanonical(child)
            let actual = server.stars[child] ?? .zero
            if actual.currentStars != expected.cur || actual.totalStarsEarned != expected.tot {
                failures.append("""
                (a) \(context)：小孩 \(short(child)) 的 canonical 和使用者動作的總和對不起來。
                      currentStars 實際 \(actual.currentStars)、預期 \(expected.cur)（差 \(actual.currentStars - expected.cur)）
                      totalStarsEarned 實際 \(actual.totalStarsEarned)、預期 \(expected.tot)（差 \(actual.totalStarsEarned - expected.tot)）
                      預期＝初始 \(initialStars[child]?.currentStars ?? 0) ＋ 生效的動作 ＋ 全勤最終金額 ＋ 夾到 0 的補償 \(clampAdjust[child]?.cur ?? 0) ＋ 1.16 覆寫 \(legacyAdjust[child]?.cur ?? 0)
                      逐筆明細：
                \(breakdown(child))
                """)
                return
            }
        }
    }

    /// (a) 失敗時列出這個小孩的每一筆動作：標準答案怎麼分類、事件有沒有真的被套用。
    private func breakdown(_ child: UUID) -> String {
        (truthByChild[child] ?? []).map { index -> String in
            let entry = truth[index]
            let applied = entry.eventId.map { appliedLog[$0] != nil ? "已套用@\(appliedLog[$0]!)" : "未套用" } ?? "無事件"
            let value = entry.bonusAmount.map { "全勤=\($0)" } ?? "δ=\(entry.dCur)/\(entry.dTot)"
            return "        [\(String(format: "%3d", entry.seq))] \(entry.expectation.rawValue)"
                + "｜\(entry.counts ? "算" : "不算")｜\(value)｜\(applied)"
                + "｜\(entry.eventId.map { short($0) } ?? "—")｜\(entry.describe)"
        }.joined(separator: "\n")
    }

    /// **標準答案**：初始值 ＋ 已經套用的「使用者動作」δ ＋ 每個 (小孩, 日期) 的全勤最終金額
    /// ＋ ledger 自己回報的夾到 0 補償 ＋ 1.16 覆寫造成的跳動。
    ///
    /// 全勤不加 δ 而是取「家長最後一次設定的金額」，因為規格 §4.2／§4.5 對全勤的承諾就是
    /// 「當天的最終金額」；模擬器的時鐘嚴格遞增，所以「`at` 最大的一筆」＝「動作序號最大的一筆」，
    /// 這仍然是一句使用者層級的話，不是把暫存器的公式抄一遍。
    private func expectedCanonical(_ child: UUID) -> (cur: Int, tot: Int) {
        var cur = initialStars[child]?.currentStars ?? 0
        var tot = initialStars[child]?.totalStarsEarned ?? 0
        var bonusWinner: [String: (seq: Int, amount: Int)] = [:]

        for index in truthByChild[child] ?? [] {
            let entry = truth[index]
            guard entry.counts, let id = entry.eventId, appliedLog[id] != nil else { continue }
            if let day = entry.bonusDay, let amount = entry.bonusAmount {
                if (bonusWinner[day]?.seq ?? Int.min) < entry.seq { bonusWinner[day] = (entry.seq, amount) }
            } else if entry.bonusDay == nil {
                cur += entry.dCur
                tot += entry.dTot
            }
        }
        for (_, winner) in bonusWinner {
            cur += winner.amount
            tot += winner.amount
        }

        cur += (clampAdjust[child]?.cur ?? 0) + (legacyAdjust[child]?.cur ?? 0)
        tot += (clampAdjust[child]?.tot ?? 0) + (legacyAdjust[child]?.tot ?? 0)
        return (cur, tot)
    }

    private func verify() {
        // (a)：最終對帳。
        checkRunningTotals(after: "收斂後的最終對帳")
        guard failures.isEmpty else { return }

        // (b)：每個動作都要有結局。
        for entry in truth {
            guard let id = entry.eventId else {
                if entry.expectation != .legacyLocalOnly {
                    failures.append("(b) 第 \(entry.seq) 步「\(entry.describe)」沒有事件，但標準答案不是 legacyLocalOnly")
                }
                continue
            }
            // 舊版重建（§4.6）會把 A 與 extDecidedStarEvents 整組洗掉，鏡像也只還原得回一部分。
            // 「這筆事件有沒有過結局」是歷史事實，所以有發生過舊版重建的序列改看歷史紀錄；
            // 沒有發生過的序列一律嚴格看伺服器上的 A 與已決定，不放水。
            let extrasWereLost = stats.extrasLosses > 0
            let inApplied = server.applied.contains(id) || (extrasWereLost && appliedLog[id] != nil)
            let decision = server.decided.decision(for: id)
            let everDecided = decision != nil || (extrasWereLost && decidedLog.contains(id))
            let stillHeld = existingEventIds().contains(id)
            switch entry.expectation {
            case .shouldApply, .crossTimezone:
                if !inApplied {
                    failures.append("(b) 第 \(entry.seq) 步「\(entry.describe)」應該生效，但收斂後事件 \(short(id)) 不在 A 裡"
                                    + "（已決定＝\(decision.map { "\($0)" } ?? "無")、還在 outbox＝\(stillHeld)）")
                }
            case .duplicateSource, .sameIdDifferentDelta:
                if !inApplied && !everDecided && !(stillHeld && deletedChildIds.contains(entry.child)) {
                    failures.append("(b) 第 \(entry.seq) 步「\(entry.describe)」是重複來源，但事件 \(short(id)) 既沒進 A 也沒被決定")
                }
            case .parentSkipped, .oldGeneration:
                if !everDecided && !inApplied && !(stillHeld && deletedChildIds.contains(entry.child)) {
                    failures.append("(b) 第 \(entry.seq) 步「\(entry.describe)」應該被家長決定過，但事件 \(short(id)) 沒有決定紀錄")
                }
            case .childDeleted:
                if !stillHeld && !inApplied && !everDecided {
                    failures.append("(b) 第 \(entry.seq) 步「\(entry.describe)」的小孩被刪除，事件 \(short(id)) 應該保留著，卻不見了（I5 違反）")
                }
            case .pairedDebitSkipped:
                // 實測前必修 C：扣星被略過，退回要跟著有「略過」的決定紀錄（成員看到才會移除，I5）。
                // 被套用過＝多退了星星，(b') 在套用當下就會攔下來，這裡只要求有結局。
                if !everDecided && !(stillHeld && deletedChildIds.contains(entry.child)) {
                    failures.append("(b) 第 \(entry.seq) 步「\(entry.describe)」的扣星被略過，退回 \(short(id)) 應該跟著被決定成略過，"
                                    + "卻沒有決定紀錄（已套用＝\(inApplied)、還在 outbox＝\(stillHeld)）")
                }
            case .legacyLocalOnly:
                break
            }
        }
        guard failures.isEmpty else { return }

        // (d)：每台已啟用的 1.17 顯示值。
        for apple in appleIDs {
            let enabled = apple.devices.contains { devices[$0].kind.isEnabled117 }
            guard enabled else { continue }
            for child in childIds where !deletedChildIds.contains(child) {
                let canonical = server.stars[child] ?? .zero
                let local = apple.localStars[child] ?? .zero
                if local.currentStars == canonical.currentStars && local.totalStarsEarned == canonical.totalStarsEarned {
                    continue
                }
                guard let diff = apple.unexplained[child] else {
                    failures.append("(d) 收斂後 \(apple.author) 的小孩 \(short(child)) 本機 \(local.currentStars)/"
                                    + "\(local.totalStarsEarned) ≠ canonical \(canonical.currentStars)/\(canonical.totalStarsEarned)，"
                                    + "而且沒有記成 §4.8 的無法解釋差異")
                    continue
                }
                // 收斂之後這台已經沒有任何待送出的事件了，所以「canonical ＋ 待套用」一定就是 canonical。
                // 差異只可能是純粹的顯示落差（見 PR 說明的發現 3：這一輪淨變動為 0 時星星時鐘不前推，
                // §4.8 的旗標就再也翻不回來）。如果 expected 還不等於 canonical，代表真的有事件沒送出去。
                // **不要改成「expected == canonical 就清掉旗標」**：F18（同 Apple ID 的 1.16 裝置
                // 加扣星）也是「沒有任何待套用事件」，那樣會把它的星星靜默蓋掉。決定與收尾方式
                // 寫在 SYNC_1.17_SPEC.md §4.8 的「已知殘留」，由第 7 個 PR 用「自己最後寫入值」收掉。
                if diff.canonicalPlusPending.currentStars != canonical.currentStars
                    || diff.canonicalPlusPending.totalStarsEarned != canonical.totalStarsEarned {
                    failures.append("(d) 收斂後 \(apple.author) 的小孩 \(short(child)) 還有待套用的事件沒進 canonical："
                                    + "預期 \(diff.canonicalPlusPending.currentStars)、canonical \(canonical.currentStars)")
                    continue
                }
                if !StarEventLedger.needsConfirmation(diff, now: now) {
                    failures.append("(d) \(apple.author) 的小孩 \(short(child)) 有無法解釋的差異，但過了寬限期還不會出確認卡"
                                    + "（讀取 \(diff.successfulReadsSince) 輪、first \(shortTime(diff.firstSeenAt))）——會變成靜默遺失")
                    continue
                }
                stats.staleClockDiffs += 1
            }
        }
        guard failures.isEmpty else { return }

        // (e)：乾淨序列零容忍。
        if config.clean {
            for child in childIds {
                if (clampAdjust[child]?.cur ?? 0) != 0 || (clampAdjust[child]?.tot ?? 0) != 0 {
                    failures.append("(e) 乾淨序列不該出現夾到 0：小孩 \(short(child)) 補了 \(clampAdjust[child]?.cur ?? 0)")
                }
                if (legacyAdjust[child]?.cur ?? 0) != 0 {
                    failures.append("(e) 乾淨序列不該有 1.16 覆寫：小孩 \(short(child))")
                }
            }
            for entry in truth where entry.expectation != .shouldApply && entry.expectation != .duplicateSource {
                failures.append("(e) 乾淨序列不該出現例外：第 \(entry.seq) 步「\(entry.describe)」＝\(entry.expectation.rawValue)")
            }
            // 乾淨序列裡唯一允許殘留的 §4.8 差異，是上面 (d) 已經確認過的「純顯示落差」
            // （沒有任何待套用事件、而且會出確認卡）。其餘一律失敗。
            for apple in appleIDs {
                for (child, diff) in apple.unexplained where !deletedChildIds.contains(child) {
                    let canonical = server.stars[child] ?? .zero
                    if diff.canonicalPlusPending.currentStars != canonical.currentStars
                        || diff.canonicalPlusPending.totalStarsEarned != canonical.totalStarsEarned {
                        failures.append("(e) 乾淨序列收斂後 \(apple.author) 的小孩 \(short(child)) 還有事件沒進 canonical")
                    }
                }
            }
        }

        // I5 的補強：收斂之後不該有 committed 事件卡在 outbox 而且既沒進 A 也沒被決定，
        // 除非它指到的小孩被刪掉了。
        for device in devices {
            for event in device.outbox {
                let decided = server.applied.contains(event.id) || server.decided.decision(for: event.id) != nil
                if !decided && !deletedChildIds.contains(event.child) {
                    let describe = truth.first(where: { $0.eventId == event.id })?.describe ?? "？"
                    failures.append("(I5) 收斂後 \(device.label) 的 outbox 還卡著事件 \(short(event.id))"
                                    + "，既沒進 A 也沒被決定，小孩也沒被刪除。動作＝\(describe)")
                }
            }
        }
    }

    // MARK: - 小工具

    /// §4.3 的基準 B。`ServerBaseline` 只認得「從伺服器記錄 dataJSON 解出來的快照」
    /// （PR4 驗收 S3：擋掉「拿合併後的本機快照當基準」＝保證重複加星），
    /// 所以模擬器也走一次真正的編碼→解碼，順便確認星星三欄在正式格式裡活得下來。
    /// 一輪同步會問兩次，所以照 `server.stars` 的內容快取，值沒變就不重解。
    ///
    /// 被刪／park 的小孩不在 dataJSON 裡（`snapshot(from:)` 排除他），他的基準走產品碼的第二條路：
    /// `ServerBaseline.merging(recorded:)` 從 `extStarsWritten`（這裡＝`server.stars` 裡被刪小孩的那幾筆）
    /// 補回。以前模擬器把所有小孩都寫進 canonical，伺服器從不丟掉被刪小孩的星星群組，2,000 序列對
    /// 「復原後 B 沒有他」這條路是盲的（驗收複驗發現）。
    private func serverBaseline() -> ServerBaseline {
        if let cache = baselineCache, cache.stars == server.stars, cache.absent == server.absentFromDataJSON {
            return cache.base
        }
        var record = FamilyRecordDTO(recordName: "family-SIMCODE01")
        // 兩個 `!`：這是模擬器自己剛編出來的資料，編不出來或解不回來就是模擬器壞了，要當場炸。
        record.dataJSON = try! JSONEncoder.snapshotEncoder.encode(snapshot(from: server.stars))
        var recorded: [UUID: StarsWrittenEntry] = [:]
        for child in server.absentFromDataJSON {
            if let value = server.stars[child] { recorded[child] = StarsWrittenEntry(value) }
        }
        let base = ServerBaseline(serverRecord: record)!.merging(recorded: recorded)
        baselineCache = (server.stars, server.absentFromDataJSON, base)
        return base
    }

    /// 伺服器上的 dataJSON（讀取端看到的）：**最近一次寫出去時被刪／park 的小孩不在裡面**
    /// （和產品碼一樣——建立者的匯出排除 `PendingChildDeletions`，1.16 的匯出也排除 parked 小孩），
    /// 復原後要等下一次發布才回來。
    private func snapshot(from stars: [UUID: StarsValue]) -> FamilySnapshotData {
        snapshot(from: stars, excluding: server.absentFromDataJSON)
    }

    /// 某一台裝置**現在**匯出的本機快照：當下被刪／park 的小孩不在裡面（隱藏的一列不匯出）。
    private func localSnapshot(from stars: [UUID: StarsValue]) -> FamilySnapshotData {
        snapshot(from: stars, excluding: deletedChildIds)
    }

    private func snapshot(from stars: [UUID: StarsValue], excluding hidden: Set<UUID>) -> FamilySnapshotData {
        let children = childIds.filter { !hidden.contains($0) }.map { id -> FamilySnapshotData.ChildSnap in
            let value = stars[id] ?? .zero
            return FamilySnapshotData.ChildSnap(
                id: id, name: "小孩\(short(id))", avatarName: "bear",
                currentStars: value.currentStars, totalStarsEarned: value.totalStarsEarned,
                currentStreak: 0, longestStreak: 0, assignments: [],
                updatedAt: value.starsUpdatedAt, streakUpdatedAt: nil,
                starsUpdatedAt: value.starsUpdatedAt,
                lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
                bonusHistory: nil, birthDate: nil, gender: nil, growthRecords: nil
            )
        }
        return FamilySnapshotData(
            version: 4, exportedAt: now, familyName: "性質測試家庭",
            levelDefinitions: [], taskTemplates: [], rewards: [], children: children,
            tombstones: nil, instances: nil, redemptions: nil, achievements: nil, penalties: nil,
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil,
            travelShareGeneration: nil, travelOwnerRecordName: nil
        )
    }

    private func snapshotStars(_ snapshot: FamilySnapshotData) -> [UUID: StarsValue] {
        var values: [UUID: StarsValue] = [:]
        for child in snapshot.children {
            guard let id = child.id else { continue }
            values[id] = StarsValue(currentStars: child.currentStars,
                                    totalStarsEarned: child.totalStarsEarned,
                                    starsUpdatedAt: child.starsUpdatedAt)
        }
        return values
    }

    /// 全勤暫存器現況，(a) 對不起來時最需要看的東西。
    private func registerDump() -> String {
        var parts: [String] = []
        for child in childIds.sorted(by: ExtBinary.less) {
            for (day, slot) in (server.register.byChild[child] ?? [:]).sorted(by: { $0.key < $1.key }) {
                parts.append("\(short(child))/\(day)=\(slot.amount)@\(slot.at.map { shortTime($0) } ?? "無")")
            }
        }
        return parts.isEmpty ? "（空）" : parts.joined(separator: " ")
    }

    private func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    private func shortTime(_ date: Date) -> String {
        "+\(Int(date.timeIntervalSince(Self.baseDate) / 60))分"
    }

    private func log(_ line: String) {
        trace.append("[\(String(format: "%3d", step))] \(line)")
    }
}
