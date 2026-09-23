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
//      `isUnexplained`／`SnapshotMergeService.merge`／`MemberActivationPlanner.activationEvents`／
//      `CreatorPublishPlanner.recordDecisions`（家長的決定與配對規則衍生的略過怎麼寫進已決定清單）
//      都直接呼叫，模擬器不重寫任何規則。
//   3. **例外要事先講清楚**：每一筆標準答案在「動作發生的當下」就決定它算不算數
//      （`SimExpectation`），不是事後看程式跑出什麼再回填。唯二的事後調整是
//      `clampAdjust`（夾到 0，由 ledger 自己回報 `ClampedStars`）與
//      `legacyAdjust`（1.16 最後寫入者勝，由模擬器自己執行的寫入算出來），兩者都有明確出處。
//      兌換／約定的扣星與退回不用逐筆的標準答案，改用配對群組（下面的 (P)），同樣只看使用者動作。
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
//        （每一次伺服器變動之後都檢查一次，失敗會停在出事的那一步）。配對群組的成員以「真的被套用的
//        那幾筆」計入——該不該套用由 (P1)–(P3) 管。
//   (b)  每個使用者動作都有結局：生效／被家長決定／§6.5 捨棄／小孩被刪而保留／1.16 本機限定
//   (b') 被套用的事件（配對群組以外）一定對得上一筆「算數」的標準答案（模型自檢，見 `commit`）
//   (P)  實測前必修 C 的不變式（第三輪改寫）：被拒絕的兌換、被撤銷或補救的約定，扣星與退回的淨額
//        一定是 0——一個**配對群組**（一筆兌換或約定的扣星事件＋它全部的退回類事件）只能「全部套用」或
//        「全部不套用」，不論送達順序、在哪一輪套用、有沒有換世代、家長按［套用］或［略過］。
//        群組**由動作本身建立**（兌換開群組、拒絕掛上去：拒絕的是哪一筆兌換），不呼叫受測的
//        `StarEventSource.pairedDebit/pairedCredits`、`StarEventLedger.pairedDebitId/pairedCreditIds`。
//        (P1) 群組的第一個結局要有使用者動作撐腰。第一筆被套用的：目前世代的事件、家長在那台按過［套用］的、
//             或成員記的退回（§4.9：成員寫不進家庭記錄，效果只可能經過帳本）；第一筆被略過的：家長按過
//             ［略過］（含收斂時的預設略過）、或成員在 §6.5 檢視時捨棄的扣星。
//        (P2) 有了結局就不准翻盤（每一次寫入都檢查——已決定清單裡的略過會永遠留著）：「全部套用」的群組
//             不准有一筆被記成略過（退回先生效、扣星之後被略過＝淨多星，第一輪的殘留以前只計數、現在是失敗；
//             扣星生效、退回被略過＝淨少星），「全部不套用」的群組不准有一筆被套用。
//             唯一放行的是規格 §9 F25（`isF25Exempt`，條件收得很窄、每一筆計數）：建立者裝置記的舊世代
//             退回、扣星更早就照一般規則扣過（不是家長核准的、也不是和這筆退回同一輪收下的），家長略過。
//             真實世界裡它多半在開關關閉那一輪照 1.16 上傳過；模擬器的「關閉再打開」是瞬間的、沒有那一次
//             上傳，所以這裡看起來是淨少星。要不要接受這個例外等 Austin 決定。
//        (P3) 收斂後每個群組都完整：「全部套用」的每一筆都在 A（少一筆＝淨額不是 0），(P3') 「全部不套用」的
//             每一筆都有略過的決定紀錄（§6.5 捨棄的扣星也要有——少了它，之後才按的拒絕找不到扣星就會照常退），
//             (P3⁰) 沒有一個群組一個結局都沒有（事件不見了或一直卡著，I5）。
//   (D)  已決定清單不可以把已經套用的事件記成略過（planner 自己的規則「A 裡有它就是套用過了」；每一次寫入都檢查）。
//        它是 (P) 的前哨：家長在一台核准過的扣星被另一台舊卡片上的［略過］蓋掉，之後才到的建立者舊世代退回
//        就會照 F25 上卡、預設略過淨少星（第三輪排查種子 8095 抓到）。
//   (c)  同一個事件 id 不會被套用兩次
//   (d)  收斂後每台已啟用的 1.17 顯示值 ＝ canonical，否則一定是「沒有任何待送出事件」
//        的純顯示落差，而且一定會出 §4.8 的確認卡（不會靜默遺失）
//   (e)  乾淨序列零容忍：不准有任何例外、任何夾到 0、任何 1.16 覆寫；每個配對群組都必須「全部套用」
//   (f)  曆法不可以改變事件身分：同一時區、不同行事曆設定（公曆／民國曆／和曆／佛曆）的兩台，
//        同一個使用者動作必須算出同一個 `yyyyMMdd`（M1；見 `checkDayKeyIgnoresCalendar`）
//
// 隨機的維度：步數、小孩數、成員 Apple ID 數與裝置數、有沒有 1.16、每台裝置的**曆法與時區**、
// 動作種類與順序、送達順序、條件寫入衝突、家長決定。
//
// 實測前必修 C 第三輪的**配對專用排程**（一次做一串有目的的步驟，中間的裝置、要不要同步、要不要換世代、
// 家長怎麼按仍然隨機；每一步都是一般的使用者動作或同步）：兌換後立刻拒絕、成員扣星延遲上傳、換世代夾在
// 扣星與退回之間、家長對舊世代卡交錯按［套用］／［略過］、§6.5 換世代檢視、約定的補救與撤銷。
//
// 可見性（拒絕、撤銷、補救只能按在**看得到**的兌換／約定上，`canSee`）：做的那一台馬上看得到；同一個 Apple ID
// 的其他裝置等私有庫鏡射（那一台同步過，或「扣星延遲上傳」排程裡鏡射先到）；其他 Apple ID 等它進家庭資料——
// 建立者讀到它的扣星事件，或同一個 Apple ID 的兄弟裝置已經把含它的內容寫進成員記錄（扣星事件還在做的那一台的
// outbox）。§6.5 檢視時還沒進家庭資料的會被 canonicalWins 硬刪，從此沒有人看得到。
//
// 家長的決定（§2.3 舊世代事件卡）：卡片是**每台建立者裝置各自的**（那台最近一次發布的 needsConfirmation），
// 決定記在那台（`CreatorSyncStore`，綁 epoch）、下一次那台發布時才寫進已決定清單；家長按完那台就接著同步
// （`recordOldGenerationDecision` 的呼叫端）。收斂時家長把每台卡上剩下的照預設全部略過。
//
// 成員的 §6.5／§6.4 檢視：generation 變大後，每台成員裝置的下一次同步先做檢視（確認「開始雙向同步」）——
// 寫進記錄的是正式的 `MemberActivationPlanner.activationEvents` 的結果，outbox 清空，本機對齊 canonical。
// 標準答案那一半由模擬器自己判斷：這個 Apple ID 的記錄與這台 outbox 裡、還沒有結局的舊世代事件被捨棄
// （兌換／約定的扣星記成「成員捨棄」，退回原樣跟著扣星走）。
//
// 沒有模擬的東西（有各自的測試，列在 PR 說明）：
//   - `StarEventRecorder` 的兩階段提交與 outbox 寫入失敗 → `StarEventRecorderTests`。
//   - outbox 的 fsync 與檔案損毀 → `StarEventRecorderTests`／`StarEventOutbox`。
//   - 事件年齡過期（90 天）與 A 的容量上限 → `StarEventLedgerTests`（序列只有幾小時）。
//   - 冷啟動到第一輪同步之間的 priming 空窗（設計 §3.2）→ `StarEventRecorderTests`。
//   - 「開關關閉時代的舊兌換」（扣星照 1.16 直接進家庭資料、沒有扣星事件）→ `StarEventLedgerTests`
//     （模擬器的兌換一律由 1.17 記扣星事件；開關關閉那一輪的 1.16 上傳也沒有模擬，所以 F25 只能計數放行）。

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
    /// §6.5／§6.4：成員在換世代（或第二台）的檢視裡確認「開始雙向同步」，舊世代裡還沒有結局的星星變動
    /// 捨棄（§6.5「其他舊世代事件：照舊不送」）。結局＝不算數，不需要決定紀錄。兌換／約定的扣星與退回
    /// 不走這一條（它們是配對群組的成員）。
    case discardedAtReview
    /// 實測前必修 C：兌換／約定的扣星與退回——配對群組的成員。這一筆算不算數不由它自己決定，
    /// 整個群組一起「全部套用」或「全部不套用」，見檔頭的 (P1)–(P3)。
    case pairMember

    /// 只有這兩種會進 canonical（配對群組的成員另外算，見 `expectedCanonical`）。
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
    /// 記下這一筆的裝置當時的 epoch（1.17 事件才有）。§6.5 捨棄了「算數的那一份」之後，另一個 Apple ID 的
    /// 同一個 id 要接手時，看它自己的世代決定分類（`promoteDuplicateAfterReview`）。
    var ep: String? = nil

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

/// 實測前必修 C：一筆兌換／約定是在哪一台裝置做的。
private struct SimOrigin {
    let device: Int
    let appleID: Int
    /// 做的那一台同步過：私有庫鏡射和同步是同一個上線時機（每次改動都會觸發同步），同一個 Apple ID 的
    /// 其他裝置從此看得到。
    var synced = false
    /// 私有庫鏡射**先**到了同一個 Apple ID 的兄弟裝置，做的那一台的家庭同步卻還沒跑（「成員扣星延遲上傳」
    /// 排程：扣星事件還在它的 outbox）。
    var mirrored = false
}

/// 誰看得到這筆兌換／約定，或它的狀態改變（拒絕、補救）（`StarSimulator.canSee`）。
private struct SimVisibility {
    var origin: SimOrigin
    /// 建立者讀到這個事件＝內容（和事件在同一筆成員記錄／同一台建立者裝置）一起進家庭資料：
    /// 兌換→扣星事件、拒絕→退回事件、補救→補救事件、約定→扣星事件。
    var eventId: UUID?
    /// 在家庭資料裡，全家看得到：建立者讀到它的扣星事件（內容和事件在同一筆成員記錄／同一台建立者裝置），
    /// 或建立者合併了已經帶著它的內容（兄弟裝置寫進成員記錄的，或建立者自己本機就有的）。
    var published = false
    /// 同一個 Apple ID 的某一台（做的那一台或鏡射到的兄弟）已經把含它的內容寫進成員記錄：建立者下一次發布
    /// 就把它合併進家庭資料——扣星事件可能還在做的那一台的 outbox。
    var contentUploaded = false
    /// §6.5 檢視時它還沒進家庭資料 → canonicalWins 硬刪（§6.2 第 3 步），從此沒有人看得到、也不能再拒絕。
    /// 它的扣星事件仍然帶著捨棄標記留在成員記錄上，由建立者以略過結案。
    var wipedAtReview = false

    init(origin: SimOrigin) { self.origin = origin }
}

private struct SimRedemption {
    let id: UUID
    let child: UUID
    let cost: Int
    var visibility: SimVisibility
    /// 扣星事件的 id（記下扣星的那一刻由事件本身給）。拒絕時拿它掛進配對群組——**拒絕的是哪一筆兌換
    /// 由動作本身記**，不經過受測的對應表。
    var spendId: UUID?
    /// 拒絕＝狀態改成 `.denied`（`RewardManagementView.handleRedemption`），每一台按拒絕的各一份可見性。
    /// 看得到任何一份的裝置不能再拒絕（`status == .requested` 守門）；還沒看到的另一個 Apple ID 可以同時
    /// 拒絕（同一個退回 id，帳本只套一次）。
    var denials: [SimVisibility] = []
}

private struct SimPenalty {
    let id: UUID
    let child: UUID
    /// 實際扣掉的星星（建立那一刻 clamp 過的值）。
    let stars: Int
    let makeupValue: Int
    var giveBack: Int?
    var revoked = false
    var visibility: SimVisibility
    /// 記約定那一筆扣星事件的 id（同 `SimRedemption.spendId`）。
    var applyId: UUID?
    /// 補救＝狀態改成 `.redeemed`（`PointsService.redeemPenalty` 的 `status == .active` 守門），同 `denials`。
    var makeups: [SimVisibility] = []
}

/// 一筆兌換或約定用在排程裡的把手。
private enum SimPairTarget {
    case redemption(Int)
    case penalty(UUID)
}

private enum SimDeviceKind {
    case creator117
    case member117
    case legacy116

    var isEnabled117: Bool { self != .legacy116 }
}

/// 家長在某一台建立者裝置的舊世代卡上按下的決定（`CreatorSyncStore.recordDecision`，綁 epoch）。
/// 下一次**這一台**發布時才生效（planner 步驟 5／6）。
private struct SimApprovals {
    var epoch = ""
    var applied: Set<UUID> = []
    var skipped: Set<UUID> = []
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
    /// 這幾步整輪同步什麼都不做（事件留在 outbox）：讀不到 AppConfig，或「扣星延遲上傳」排程。
    var blockedUntilStep = -1
    var blockedReason = "讀不到 AppConfig"
    /// §2.3 舊世代事件卡（`creatorPendingConfirmations`）：這台最近一次發布成功時的 needsConfirmation，
    /// 扣掉已決定的。只有建立者裝置有；家長只能對這台卡上的事件按［套用］／［略過］。
    var cards: [UUID: StarEvent] = [:]
    /// 卡片是哪一個 epoch 出的（`creatorEpoch`；家長的決定綁它）。
    var cardsEpoch = ""
    var approvals = SimApprovals()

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
    /// 成員記錄的 activation（§6.4／§6.5）：它的 generation，以及在這個 generation 檢視過的裝置。
    var activationGeneration: Int64 = 1
    var reviewedDevices: Set<Int> = []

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

/// 實測前必修 C：一筆兌換或約定＝一個配對群組（扣星事件＋它的退回類事件）。**由動作本身建立**：
/// 兌換／記約定時開群組，拒絕／補救／撤銷時掛上去。見檔頭的 (P1)–(P3)。
private struct SimPairGroup {
    enum Kind: String {
        case redemption = "兌換"
        case penalty = "約定"
    }
    enum Outcome: Equatable {
        case open
        case all
        case nothing
    }
    let debitId: UUID
    let kind: Kind
    let child: UUID
    /// 兌換／約定 id 的前 8 碼（重播用）。
    let label: String
    /// 退回類事件（拒絕、補救、撤銷），依記下的順序；同一個 id 只記一次（兩個 Apple ID 都按拒絕＝同一個 id）。
    var creditIds: [UUID] = []
    var outcome: Outcome = .open
    /// 第一個結局出現在第幾次寫入（`commitSerial`）、第幾步、為什麼（使用者動作）。
    var decidedAtCommit = 0
    var decidedAtStep = 0
    var reason = ""
    /// 使用者動作：成員在 §6.5／§6.4 檢視時捨棄了這筆扣星（當時還沒有結局的舊世代扣星）。
    var discardedAtReview = false

    var members: [UUID] { [debitId] + creditIds }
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
    /// 實測前必修 C：ledger 因為配對規則而略過的事件筆數（`pairSkipped` 三個桶子）。
    var pairedSkips = 0
    /// 實測前必修 C：退回等配對扣星結局的次數（`waitingForPairedDebit`，同一筆可能等好幾輪）。
    var pairedWaits = 0
    /// 配對群組（每一筆兌換或約定一個）、有退回的、收斂時「全部套用」／「全部不套用」的各幾個。
    var pairGroups = 0
    var pairGroupsWithCredits = 0
    var groupsAll = 0
    var groupsNothing = 0
    /// (b) 那條修法真的被走到：舊世代、沒被核准的扣星跟著先生效的退回套用（不上卡、家長的［略過］蓋不掉）。
    var debitsFollowingAppliedCredit = 0
    /// (a) 那條修法真的被走到：建立者的舊世代退回跟著同一輪收下或被家長核准的扣星套用（不單獨過世代檢查）。
    var creditsFollowingDebitAcrossGenerations = 0
    /// (c) 那條修法真的被走到：成員 §6.5 捨棄（帶標記留在記錄上）的扣星被建立者以略過結案。
    var discardedDebitsSkipped = 0
    /// §6.5／§6.4 檢視的次數、檢視時被捨棄的扣星筆數。
    var memberReviews = 0
    var reviewDiscardedDebits = 0
    /// 規格 §9 F25（§4.9 已知例外，待 Austin 決定）：建立者的舊世代退回、扣星更早就照一般規則扣過，
    /// 家長略過——(P2) 放行的筆數。
    var lwwProtectedCredits = 0
    /// 配對專用排程各跑了幾次。
    var scheduleRedeemDeny = 0
    var scheduleDelayedDebit = 0
    var schedulePenaltyPair = 0
    var scheduleParentAlternate = 0
    var scheduleReview = 0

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
        pairGroups += other.pairGroups
        pairGroupsWithCredits += other.pairGroupsWithCredits
        groupsAll += other.groupsAll
        groupsNothing += other.groupsNothing
        debitsFollowingAppliedCredit += other.debitsFollowingAppliedCredit
        creditsFollowingDebitAcrossGenerations += other.creditsFollowingDebitAcrossGenerations
        discardedDebitsSkipped += other.discardedDebitsSkipped
        memberReviews += other.memberReviews
        reviewDiscardedDebits += other.reviewDiscardedDebits
        lwwProtectedCredits += other.lwwProtectedCredits
        scheduleRedeemDeny += other.scheduleRedeemDeny
        scheduleDelayedDebit += other.scheduleDelayedDebit
        schedulePenaltyPair += other.schedulePenaltyPair
        scheduleParentAlternate += other.scheduleParentAlternate
        scheduleReview += other.scheduleReview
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
    /// 可見性：扣星事件 id → 它的兌換（`redemptions` 的索引）／約定 id（建立者讀到扣星＝內容一起進家庭資料）。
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
    /// 曾經被家長決定過（或配對規則衍生的略過）的 id。`server.decided` 會被舊版重建洗掉（§4.6），
    /// 但「這筆事件有過結局」是歷史事實，(b)／(P3) 要用這個判斷。
    private var decidedLog: Set<UUID> = []

    // 實測前必修 C：配對群組（見檔頭 (P)）。
    /// 扣星事件 id → 群組。
    private var pairGroups: [UUID: SimPairGroup] = [:]
    /// 事件 id（扣星或退回）→ 它的群組（扣星事件 id）。**由動作本身記**。
    private var groupOfEvent: [UUID: UUID] = [:]
    /// 有成員裝置記過的事件 id（同一個 id 只要有一份是成員記的，就照成員的規則：§4.9）。
    private var memberAuthoredEvents: Set<UUID> = []
    /// 退回：它的扣星在它也在候選裡的那一次寫入被收下（規格 §4.9「這一輪一起收下」→ 應該跟著套用）。
    /// F25 的放行不算它們。
    private var settledTogetherEligible: Set<UUID> = []
    /// (P2) 放行的 F25 退回（`isF25Exempt`）。
    private var f25Exempt: Set<UUID> = []
    /// 家長在舊世代卡上按［套用］、而且真的生效了的事件 id（歷史事實，同 `decidedLog`）。
    private var approvedAppliedLog: Set<UUID> = []
    /// 建立者成功寫入的序號（(P) 判斷「同一次寫入」「更早的寫入」用；`step` 在一步裡可能寫好幾次）。
    private var commitSerial = 0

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

        for device in devices {
            device.sessionEpoch = server.epoch
            device.cardsEpoch = server.epoch
            device.approvals = SimApprovals(epoch: server.epoch)
        }
        // 成員在目前世代都已經檢視過（§6.2 第一次啟用不在性質測試的範圍）。
        for apple in appleIDs where !apple.isCreator {
            apple.activationGeneration = server.generation
            apple.reviewedDevices = Set(apple.devices.filter { devices[$0].kind == .member117 })
        }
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
            // 實測前必修 C 第三輪：配對專用排程（檔頭說明）。乾淨序列也跑（不換世代、不封鎖、不略過）。
            (6, { self.scheduleRedeemThenDeny() }),
            (4, { self.scheduleDelayedDebit() }),
            (4, { self.schedulePenaltyMakeupRevoke() }),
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
                (4, { self.scheduleParentAlternates() }),
                (3, { self.scheduleReviewAfterFlip() }),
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

    private func pickDevice(_ pool: [SimDevice]) -> SimDevice? {
        guard !pool.isEmpty else { return nil }
        return pool[rng.int(0 ... (pool.count - 1))]
    }

    /// 實測前必修 C：這台裝置看不看得到這筆兌換／約定（見 `SimVisibility`）。
    private func canSee(_ visibility: SimVisibility, from device: SimDevice) -> Bool {
        guard !visibility.wipedAtReview else { return false }
        return visibility.published || canSeeLocally(visibility, from: device)
    }

    /// 本機看得到：做的那一台，或同一個 Apple ID 的兄弟裝置在鏡射到了之後。
    private func canSeeLocally(_ visibility: SimVisibility, from device: SimDevice) -> Bool {
        device.index == visibility.origin.device
            || (device.appleID == visibility.origin.appleID && (visibility.origin.synced || visibility.origin.mirrored))
    }

    /// 每一份可見性（兌換、拒絕、約定、補救）。決定性順序：兌換照記下的順序、約定照 id 位元組。
    private func updateVisibilities(_ body: (inout SimVisibility) -> Void) {
        for index in redemptions.indices {
            body(&redemptions[index].visibility)
            for d in redemptions[index].denials.indices { body(&redemptions[index].denials[d]) }
        }
        for id in penalties.keys.sorted(by: ExtBinary.less) {
            guard var penalty = penalties[id] else { continue }
            body(&penalty.visibility)
            for m in penalty.makeups.indices { body(&penalty.makeups[m]) }
            penalties[id] = penalty
        }
    }

    /// 那一台同步了：它做的兌換／約定（和狀態改變）從此經私有庫鏡射，同一個 Apple ID 的其他裝置看得到。
    private func noteOriginSynced(_ device: SimDevice) {
        updateVisibilities { if $0.origin.device == device.index { $0.origin.synced = true } }
    }

    /// 成員裝置把內容寫進成員記錄：這台本機看得到的兌換／約定與狀態改變（做的那一台或鏡射到的兄弟）從此在
    /// 記錄上，建立者下一次發布就合併進家庭資料（扣星事件可能還在做的那一台的 outbox）。
    private func markContentUploaded(by device: SimDevice) {
        updateVisibilities { visibility in
            guard visibility.origin.appleID == device.appleID, !visibility.wipedAtReview,
                  canSeeLocally(visibility, from: device) else { return }
            visibility.contentUploaded = true
        }
    }

    /// 建立者這一次寫入之後，哪些兌換／約定與狀態改變進了家庭資料（見 `SimVisibility.published`）。
    private func publishVisible(readEvents: Set<UUID>, by device: SimDevice) {
        updateVisibilities { visibility in
            guard !visibility.published, !visibility.wipedAtReview else { return }
            let readEvent = visibility.eventId.map { readEvents.contains($0) } ?? false
            if readEvent || visibility.contentUploaded
                || (device.appleID == visibility.origin.appleID && canSeeLocally(visibility, from: device)) {
                visibility.published = true
            }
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

    /// 乾淨序列的扣星預算守門：只在「全家帳面」夠扣的時候才扣，這樣 canonical 永遠不會走到負數，
    /// (e) 才能對「夾到 0」零容忍。**保守**：加星的動作只算已經套用的（配對群組的退回可能比扣星晚很多才生效，
    /// 也可能還在別台裝置），扣星的一律先扣——任何一輪的 canonical 都不會低於這個值。
    private func budget(for child: UUID) -> Int {
        var value = initialStars[child]?.currentStars ?? 0
        var bonusWinner: [String: (seq: Int, amount: Int)] = [:]
        var pairSeen: Set<UUID> = []
        for index in truthByChild[child] ?? [] {
            let entry = truth[index]
            if entry.expectation == .pairMember {
                guard let id = entry.eventId, pairSeen.insert(id).inserted else { continue }
                if entry.dCur < 0 || appliedLog[id] != nil { value += entry.dCur }
                continue
            }
            guard entry.counts else { continue }
            if let day = entry.bonusDay, let amount = entry.bonusAmount {
                if (bonusWinner[day]?.seq ?? Int.min) < entry.seq { bonusWinner[day] = (entry.seq, amount) }
            } else if entry.dCur < 0 || (entry.eventId.map { appliedLog[$0] != nil } ?? false) {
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
        // 排程動作一步裡會同步好幾次（每次 1 秒），多留幾小時的餘裕。
        let span = TimeInterval(config.steps + 120) * 60 + 4 * 3600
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

    private func appleIDIndex(forDeviceLabel label: String) -> Int? {
        devices.first(where: { $0.label == label })?.appleID
    }

    // MARK: 兌換與拒絕退回

    private func actRedeem() {
        guard let device = randomRecordingDevice() else { return }
        redeem(on: device)
    }

    /// 兌換：記扣星事件、開一個配對群組。回傳 `redemptions` 的索引（做不了回 nil）。
    @discardableResult
    private func redeem(on device: SimDevice) -> Int? {
        guard let child = randomLiveChild() else { return nil }
        let apple = appleIDs[device.appleID]
        let cost = rng.int(1 ... 12)
        // 1.16：`guard child.currentStars >= reward.cost`。
        guard (apple.localStars[child]?.currentStars ?? 0) >= cost else { return nil }
        guard allowsSpending(cost, on: child) else { return nil }
        let redemptionId = rng.uuid()
        let origin = SimOrigin(device: device.index, appleID: device.appleID)
        let index = redemptions.count
        redemptions.append(SimRedemption(id: redemptionId, child: child, cost: cost,
                                         visibility: SimVisibility(origin: origin)))
        let spendId = recordStarChange(device: device, child: child, dCur: -cost, dTot: 0,
                                       src: StarEventSource.rewardSpend(redemptionId: redemptionId),
                                       pair: .debit(.redemption, label: short(redemptionId)),
                                       describe: "\(device.label) 兌換獎勵 \(short(redemptionId)) δ=-\(cost)")
        redemptions[index].spendId = spendId
        redemptions[index].visibility.eventId = spendId
        if let spendId { redemptionIndexBySpend[spendId] = index }
        return index
    }

    private func actDenyRedemption() {
        guard let device = randomRecordingDevice() else { return }
        // 拒絕只能按在**看得到**、而且還沒看到被拒絕的兌換上（`mayDeny`）。
        let open = redemptions.indices.filter { mayDeny($0, on: device) }
        guard !open.isEmpty else { return }
        deny(open[rng.int(0 ... (open.count - 1))], on: device)
    }

    /// 這台現在按得到「拒絕」：看得到這筆兌換、這個 Apple ID 沒拒絕過，而且還沒看到任何一份拒絕
    /// （`handleRedemption` 的 `status == .requested` 守門）。
    private func mayDeny(_ index: Int, on device: SimDevice) -> Bool {
        let redemption = redemptions[index]
        return redemption.spendId != nil
            && !appleIDs[device.appleID].deniedRedemptions.contains(redemption.id)
            && !deletedChildIds.contains(redemption.child)
            && canSee(redemption.visibility, from: device)
            && !redemption.denials.contains(where: { canSee($0, from: device) })
    }

    /// 拒絕兌換：記退回事件、掛進**那一筆兌換**的配對群組（由動作本身給）。
    @discardableResult
    private func deny(_ index: Int, on device: SimDevice) -> Bool {
        guard mayDeny(index, on: device), let spendId = redemptions[index].spendId else { return false }
        let redemption = redemptions[index]
        let src = StarEventSource.rewardRefund(redemptionId: redemption.id)
        guard mayIssue(src) else { return false }
        appleIDs[device.appleID].deniedRedemptions.insert(redemption.id)
        let refundId = recordStarChange(device: device, child: redemption.child, dCur: redemption.cost, dTot: 0,
                                        src: src, pair: .credit(debitId: spendId),
                                        describe: "\(device.label) 拒絕兌換 \(short(redemption.id))，退回 δ=+\(redemption.cost)")
        var denial = SimVisibility(origin: SimOrigin(device: device.index, appleID: device.appleID))
        denial.eventId = refundId
        redemptions[index].denials.append(denial)
        return true
    }

    // MARK: 約定扣星、補救、撤銷

    private func actApplyPenalty() {
        guard let device = randomRecordingDevice() else { return }
        applyPenalty(on: device)
    }

    /// 記約定扣星：開一個配對群組。回傳約定 id（做不了回 nil）。
    @discardableResult
    private func applyPenalty(on device: SimDevice) -> UUID? {
        guard let child = randomLiveChild() else { return nil }
        let apple = appleIDs[device.appleID]
        let requested = rng.int(1 ... 10)
        // 1.16：`actual = min(stars, max(0, child.currentStars))`，δ 一律記實際值。
        let actual = min(requested, max(0, apple.localStars[child]?.currentStars ?? 0))
        guard actual > 0 else { return nil }
        guard allowsSpending(actual, on: child) else { return nil }
        let penaltyId = rng.uuid()
        penalties[penaltyId] = SimPenalty(id: penaltyId, child: child, stars: actual, makeupValue: rng.int(1 ... 8),
                                          visibility: SimVisibility(origin: SimOrigin(device: device.index,
                                                                                      appleID: device.appleID)))
        let applyId = recordStarChange(device: device, child: child, dCur: -actual, dTot: 0,
                                       src: StarEventSource.penaltyApply(penaltyId: penaltyId),
                                       pair: .debit(.penalty, label: short(penaltyId)),
                                       describe: "\(device.label) 記約定扣星 \(short(penaltyId)) 要求=\(requested) 實際 δ=-\(actual)")
        penalties[penaltyId]?.applyId = applyId
        penalties[penaltyId]?.visibility.eventId = applyId
        if let applyId { penaltyByApply[applyId] = penaltyId }
        return penaltyId
    }

    private func actApproveMakeup() {
        guard let device = randomRecordingDevice() else { return }
        // 可見性同 `actDenyRedemption`（`mayMakeup`）。
        let open = penalties.values.filter { mayMakeup($0.id, on: device) }
        guard !open.isEmpty else { return }
        let record = open.sorted { ExtBinary.less($0.id, $1.id) }[rng.int(0 ... (open.count - 1))]
        makeup(record.id, on: device)
    }

    /// 這台現在按得到「核准補救」：看得到這個約定、沒撤銷、這個 Apple ID 沒核准過，而且還沒看到任何一份
    /// 補救（`redeemPenalty` 的 `status == .active` 守門）。
    private func mayMakeup(_ penaltyId: UUID, on device: SimDevice) -> Bool {
        guard let record = penalties[penaltyId], record.applyId != nil else { return false }
        return !record.revoked && !appleIDs[device.appleID].makeupDone.contains(record.id)
            && !deletedChildIds.contains(record.child)
            && canSee(record.visibility, from: device)
            && !record.makeups.contains(where: { canSee($0, from: device) })
    }

    /// 核准補救任務：記退回事件、掛進**那一個約定**的配對群組。
    @discardableResult
    private func makeup(_ penaltyId: UUID, on device: SimDevice) -> Bool {
        guard mayMakeup(penaltyId, on: device), let record = penalties[penaltyId],
              let applyId = record.applyId else { return false }
        let apple = appleIDs[device.appleID]
        let src = StarEventSource.penaltyMakeup(penaltyId: record.id)
        guard mayIssue(src) else { return false }
        apple.makeupDone.insert(record.id)
        // 1.16：`giveBack = min(record.remainingStars, max(0, makeupPointValue))`。
        // 兩個 Apple ID 都核准同一筆補救任務時算出來的值一樣（stars 與 makeupValue 都是記錄上的欄位），
        // 所以同一個 id 的兩筆 δ 相同，標準答案沒有歧義。
        let giveBack = min(record.stars, record.makeupValue)
        guard giveBack > 0 else { return false }
        let first = record.giveBack == nil
        if first { penalties[record.id]?.giveBack = giveBack }
        let makeupId = recordStarChange(device: device, child: record.child, dCur: giveBack, dTot: 0, src: src,
                                        pair: .credit(debitId: applyId),
                                        describe: "\(device.label) 核准補救任務 \(short(record.id)) δ=+\(giveBack)"
                                            + (first ? "" : "（第二個 Apple ID，同一個事件 id）"))
        var status = SimVisibility(origin: SimOrigin(device: device.index, appleID: device.appleID))
        status.eventId = makeupId
        penalties[record.id]?.makeups.append(status)
        return true
    }

    private func actRevokePenalty() {
        guard let device = randomRecordingDevice() else { return }
        // 可見性同 `actDenyRedemption`（`mayRevoke`）。
        let open = penalties.values.filter { mayRevoke($0.id, on: device) }
        guard !open.isEmpty else { return }
        let record = open.sorted { ExtBinary.less($0.id, $1.id) }[rng.int(0 ... (open.count - 1))]
        revoke(record.id, on: device)
    }

    /// 這台現在按得到「撤銷」：看得到這個約定、沒撤銷過，而且**看得到每一份補救**——退回的 δ 是這台看到的
    /// `remainingStars`（扣掉補救），模擬器用的是全家那一份 `giveBack`；還沒看到別台的補救就撤銷，真實的 δ 會
    /// 是整筆（補救＋撤銷同時發生在兩個 Apple ID 的領域競態），不在這個性質測試的範圍，這裡不製造。
    private func mayRevoke(_ penaltyId: UUID, on device: SimDevice) -> Bool {
        guard let record = penalties[penaltyId], record.applyId != nil else { return false }
        return !record.revoked && !appleIDs[device.appleID].revokeDone.contains(record.id)
            && !deletedChildIds.contains(record.child)
            && canSee(record.visibility, from: device)
            && record.makeups.allSatisfy({ canSee($0, from: device) })
    }

    /// 撤銷約定：記退回事件、掛進**那一個約定**的配對群組。
    @discardableResult
    private func revoke(_ penaltyId: UUID, on device: SimDevice) -> Bool {
        guard mayRevoke(penaltyId, on: device), let record = penalties[penaltyId],
              let applyId = record.applyId else { return false }
        let apple = appleIDs[device.appleID]
        let src = StarEventSource.penaltyRevoke(penaltyId: record.id)
        guard mayIssue(src) else { return false }
        apple.revokeDone.insert(record.id)
        let refund = record.stars - (record.giveBack ?? 0)
        guard refund > 0 else { return false }
        penalties[record.id]?.revoked = true
        recordStarChange(device: device, child: record.child, dCur: refund, dTot: 0, src: src,
                         pair: .credit(debitId: applyId),
                         describe: "\(device.label) 撤銷約定 \(short(record.id)) 退回 δ=+\(refund)")
        return true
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

    /// 實測前必修 C：這一筆在配對群組裡的角色。**由動作本身給**（兌換的是哪一筆、拒絕的是哪一筆兌換），
    /// 不呼叫受測的配對函式——標準答案不能和產品碼共用同一個對應表，否則對應表寫錯時兩邊一起錯、對帳照樣過。
    private enum SimPairRole {
        /// 兌換或記約定：開一個群組（群組 id ＝ 這一筆扣星事件的 id）。
        case debit(SimPairGroup.Kind, label: String)
        /// 拒絕、補救、撤銷：掛到那一筆扣星的群組。
        case credit(debitId: UUID)
    }

    /// 記一筆使用者動作。回傳事件 id（1.16 裝置沒有事件，回 nil）。
    @discardableResult
    private func recordStarChange(device: SimDevice, child: UUID, dCur: Int, dTot: Int, src: String,
                                  pair: SimPairRole? = nil,
                                  expectationOverride: SimExpectation? = nil, describe: String) -> UUID? {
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
        if let id = eventId, !apple.isCreator { memberAuthoredEvents.insert(id) }
        // 實測前必修 C：配對群組由動作本身建立與掛上。
        if let id = eventId, let pair {
            switch pair {
            case .debit(let kind, let label):
                if pairGroups[id] == nil {
                    pairGroups[id] = SimPairGroup(debitId: id, kind: kind, child: child, label: label)
                    stats.pairGroups += 1
                }
                groupOfEvent[id] = id
            case .credit(let debitId):
                if var group = pairGroups[debitId] {
                    if !group.creditIds.contains(id) { group.creditIds.append(id) }
                    pairGroups[debitId] = group
                    groupOfEvent[id] = debitId
                }
            }
        }

        // 2. 再改本機（1.16 的行為照舊，畫面即時更新）。
        var value = apple.localStars[child] ?? .zero
        value.currentStars += dCur
        value.totalStarsEarned += dTot
        value.starsUpdatedAt = now
        apple.localStars[child] = value

        // 3. 決定標準答案。順序有意義，不要換：
        //    配對群組 > 已決定 > 小孩被刪 > 舊世代 > 重複來源 > 生效。
        //    例如「原本那筆被家長略過了」，後來同一個 src 再做一次也一樣進不去（decided 擋在 ep 之前），
        //    所以新的那筆也是 parentSkipped，不是 duplicateSource。
        //    兌換／約定的扣星與退回一律是 `.pairMember`：算不算數整個群組一起決定（(P1)–(P3)）。
        var expectation: SimExpectation = .shouldApply
        if device.kind == .legacy116 {
            expectation = .legacyLocalOnly
        } else if let id = eventId {
            if groupOfEvent[id] != nil {
                expectation = .pairMember
            } else if server.decided.decision(for: id) != nil {
                expectation = .parentSkipped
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
                                  expectation: expectation, describe: describe,
                                  ep: eventId == nil ? nil : device.sessionEpoch))
        log("\(describe)｜標準答案＝\(expectation.rawValue)"
            + (eventId.map { "｜事件 \(short($0))" } ?? "")
            + (eventId.flatMap { groupOfEvent[$0] }.map { "｜群組 \(short($0))" } ?? "")
            + (device.kind.isEnabled117 && device.sessionEpoch != server.epoch ? "｜舊世代 ep" : ""))
        return eventId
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
                                  expectation: expectation, describe: describe,
                                  ep: eventId == nil ? nil : device.sessionEpoch))
        log("\(describe)｜標準答案＝當天最終金額 \(amount)（\(expectation.rawValue)）")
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

    // MARK: - 配對專用排程（實測前必修 C 第三輪：提高觸發率）
    //
    // 隨機動作要剛好排成「兌換→換世代→拒絕→家長按套用／略過→成員檢視」這種順序的機率很低。
    // 這幾個排程一次做一串有目的的步驟；中間的裝置、要不要同步、要不要換世代、家長怎麼按仍然隨機，
    // 每一步都是一般的使用者動作或同步，標準答案照舊只由使用者動作決定。

    private func syncRandomCreator(excluding excluded: SimDevice? = nil) {
        let pool = creatorDevices.filter { $0.index != excluded?.index }
        guard let device = pickDevice(pool) else { return }
        sync(device)
    }

    private func pairKey(of target: SimPairTarget) -> UUID? {
        switch target {
        case .redemption(let index): return redemptions[index].spendId
        case .penalty(let id): return penalties[id]?.applyId
        }
    }

    private func canSeeTarget(_ target: SimPairTarget, from device: SimDevice) -> Bool {
        switch target {
        case .redemption(let index): return canSee(redemptions[index].visibility, from: device)
        case .penalty(let id): return penalties[id].map { canSee($0.visibility, from: device) } ?? false
        }
    }

    /// 退回：拒絕兌換，或約定的補救／撤銷（隨機一種）。
    @discardableResult
    private func creditTarget(_ target: SimPairTarget, on device: SimDevice) -> Bool {
        switch target {
        case .redemption(let index): return deny(index, on: device)
        case .penalty(let id): return rng.chance(50) ? makeup(id, on: device) : revoke(id, on: device)
        }
    }

    private func setMirrored(_ target: SimPairTarget) {
        switch target {
        case .redemption(let index): redemptions[index].visibility.origin.mirrored = true
        case .penalty(let id): penalties[id]?.visibility.origin.mirrored = true
        }
    }

    /// 家長對某個配對群組在卡上的成員（可能分在兩台建立者裝置上）**交錯**按［套用］／［略過］，
    /// 每按一次那台就接著同步（`recordOldGenerationDecision` 的呼叫端就是這樣做的）。
    private func decideGroupCards(_ key: UUID, startWithApply: Bool) {
        guard !server.epoch.isEmpty else { return }
        var apply = startWithApply
        for device in creatorDevices {
            for id in device.cards.keys.filter({ groupOfEvent[$0] == key }).sorted(by: ExtBinary.less) {
                guard let event = device.cards[id] else { continue }   // 前一次同步可能已經換掉卡片
                parentDecide(device, id: id, event: event, apply: apply)
                sync(device)
                apply.toggle()
            }
        }
    }

    /// 兌換後立刻拒絕：同一台接著按拒絕（兩筆都還在這台 outbox），或先同步、再由另一台拒絕。
    /// 非乾淨序列有一部分在兩者之間換世代（扣星與退回跨世代，做的那一台可能還沒看到新世代），
    /// 之後家長可能對卡上的扣星按［套用］或［略過］。
    private func scheduleRedeemThenDeny() {
        guard let device = randomRecordingDevice(), let index = redeem(on: device) else { return }
        stats.scheduleRedeemDeny += 1
        let flip = !config.clean && rng.chance(35)
        log("▶ 排程：兌換後立刻拒絕（\(device.label)\(flip ? "，中間換世代" : "")）")
        if rng.chance(50) {
            if flip { actFlipSwitch() }
            deny(index, on: device)
            if rng.chance(60) { sync(device) }
        } else {
            sync(device)
            if flip { actFlipSwitch() }
            if rng.chance(50) { syncRandomCreator() }
            if let denier = pickDevice(recordingDevices.filter { canSee(redemptions[index].visibility, from: $0) }) {
                deny(index, on: denier)
                if rng.chance(60) { sync(denier) }
            }
        }
        if !config.clean, rng.chance(40), let key = redemptions[index].spendId {
            syncRandomCreator()
            decideGroupCards(key, startWithApply: rng.chance(50))
        }
    }

    /// 成員（或建立者另一台）的扣星延遲上傳：兌換已經經私有庫鏡射到同一個 Apple ID 的兄弟裝置、由它寫進
    /// 成員記錄（或由建立者的兄弟裝置直接發布）進了家庭資料，做的那一台的家庭同步卻遲遲沒跑（扣星事件還在它的
    /// outbox）。這段期間有人拒絕 → 退回先生效（找不到扣星照常退）；非乾淨序列多半接著換世代，扣星之後才到、
    /// 而且是舊世代（做的那一台是成員的話還要先做 §6.5 檢視，扣星帶著捨棄標記）。
    private func scheduleDelayedDebit() {
        let pool = appleIDs.filter { apple in apple.devices.filter { devices[$0].kind.isEnabled117 }.count >= 2 }
        guard !pool.isEmpty else { return }
        let apple = pool[rng.int(0 ... (pool.count - 1))]
        let enabled = apple.devices.map { devices[$0] }.filter { $0.kind.isEnabled117 }
        let origin = enabled[rng.int(0 ... (enabled.count - 1))]
        let siblings = enabled.filter { $0.index != origin.index }
        let sibling = siblings[rng.int(0 ... (siblings.count - 1))]
        var target: SimPairTarget?
        if rng.chance(35) {
            if let id = applyPenalty(on: origin) { target = .penalty(id) }
        } else if let index = redeem(on: origin) {
            target = .redemption(index)
        }
        guard let target else { return }
        stats.scheduleDelayedDebit += 1
        setMirrored(target)
        if !config.clean {
            origin.blockedUntilStep = step + rng.int(4 ... 20)
            origin.blockedReason = "扣星延遲上傳"
        }
        log("▶ 排程：\(origin.label) 的扣星延遲上傳（鏡射先到 \(sibling.label)"
            + (config.clean ? "）" : "，到第 \(origin.blockedUntilStep) 步才同步）"))
        sync(sibling)
        if !apple.isCreator { syncRandomCreator() }
        guard let denier = pickDevice(recordingDevices.filter { $0.index != origin.index && canSeeTarget(target, from: $0) })
        else { return }
        creditTarget(target, on: denier)
        sync(denier)
        if !appleIDs[denier.appleID].isCreator { syncRandomCreator(excluding: origin) }
        if !config.clean && rng.chance(60) { actFlipSwitch() }
    }

    /// 約定的補救與撤銷：記約定，（非乾淨序列）中間可能換世代，然後在隨機的裝置上補救、撤銷——同一筆扣星配
    /// 兩筆退回；最後家長可能對卡上的成員交錯按［套用］／［略過］。
    private func schedulePenaltyMakeupRevoke() {
        guard let device = randomRecordingDevice(), let penaltyId = applyPenalty(on: device) else { return }
        stats.schedulePenaltyPair += 1
        log("▶ 排程：約定扣星後補救與撤銷（\(device.label)）")
        if rng.chance(50) { sync(device) }
        if !config.clean && rng.chance(30) { actFlipSwitch() }
        if rng.chance(75), let visibility = penalties[penaltyId]?.visibility,
           let helper = pickDevice(recordingDevices.filter { canSee(visibility, from: $0) }) {
            makeup(penaltyId, on: helper)
            if rng.chance(50) { sync(helper) }
        }
        if !config.clean && rng.chance(25) { actFlipSwitch() }
        if rng.chance(70), let visibility = penalties[penaltyId]?.visibility,
           let revoker = pickDevice(recordingDevices.filter { canSee(visibility, from: $0) }) {
            revoke(penaltyId, on: revoker)
            if rng.chance(50) { sync(revoker) }
        }
        if !config.clean, rng.chance(35), let key = penalties[penaltyId]?.applyId {
            syncRandomCreator()
            decideGroupCards(key, startWithApply: rng.chance(50))
        }
    }

    /// 家長對舊世代卡交錯按［套用］／［略過］：先讓一台建立者同步（卡片是新的），再挑一個卡上有成員的配對群組。
    private func scheduleParentAlternates() {
        guard !server.epoch.isEmpty else { return }
        syncRandomCreator()
        var keys: [UUID] = []
        for device in creatorDevices {
            for id in device.cards.keys.sorted(by: ExtBinary.less) {
                if let key = groupOfEvent[id], !keys.contains(key) { keys.append(key) }
            }
        }
        guard !keys.isEmpty else { return }
        stats.scheduleParentAlternate += 1
        let key = keys[rng.int(0 ... (keys.count - 1))]
        log("▶ 排程：家長對舊世代卡交錯按［套用］／［略過］（\(pairGroups[key]?.kind.rawValue ?? "")"
            + " \(pairGroups[key]?.label ?? short(key))）")
        decideGroupCards(key, startWithApply: rng.chance(50))
    }

    /// §6.5 換世代檢視：成員兌換（或記約定），事件寫進成員記錄，然後換世代——建立者可能先讀到舊世代的扣星
    /// （上卡、兌換內容進家庭資料），成員再做 §6.5 檢視（扣星帶捨棄標記留在記錄上），之後有人拒絕／補救／撤銷。
    private func scheduleReviewAfterFlip() {
        guard let device = pickDevice(memberDevices) else { return }
        var target: SimPairTarget?
        if rng.chance(35) {
            if let id = applyPenalty(on: device) { target = .penalty(id) }
        } else if let index = redeem(on: device) {
            target = .redemption(index)
        }
        guard let target else { return }
        stats.scheduleReview += 1
        log("▶ 排程：\(device.label) 的扣星還沒有結局就換世代，之後 §6.5 檢視")
        if rng.chance(80) { sync(device) }
        if rng.chance(30) { syncRandomCreator() }
        if rng.chance(35) { creditTarget(target, on: device) }
        actFlipSwitch()
        if rng.chance(70) { syncRandomCreator() }
        sync(device)
        if rng.chance(60) { syncRandomCreator() }
        if let denier = pickDevice(recordingDevices.filter { canSeeTarget(target, from: $0) }) {
            creditTarget(target, on: denier)
            if rng.chance(70) { sync(denier) }
        }
        if rng.chance(40), let key = pairKey(of: target) {
            syncRandomCreator()
            decideGroupCards(key, startWithApply: rng.chance(50))
        }
    }

    // MARK: - 同步

    private func actSyncRandomDevice() {
        let pool = recordingDevices
        guard !pool.isEmpty else { return }
        sync(pool[rng.int(0 ... (pool.count - 1))])
    }

    private func sync(_ device: SimDevice, skipLocalWriteBack: Bool = false) {
        guard device.kind.isEnabled117, failures.isEmpty else { return }
        guard step > device.blockedUntilStep else {
            log("\(device.label) \(device.blockedReason)，這一輪整個跳過（事件留在 outbox）")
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

            let (result, copies) = computeCreatorApply(device)
            if server.changeTag == readTag {
                commit(result: result, copies: copies, by: device)
                if !skipLocalWriteBack && failures.isEmpty {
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

    /// 這一輪的候選（這台 outbox ∪ 每一份成員記錄 ∪ 重放的舊記錄）與每個 id 的全部副本。
    private func computeCreatorApply(_ device: SimDevice) -> (StarApplyResult, [UUID: [StarEvent]]) {
        // 家長的決定綁 epoch（`CreatorSyncStore.loadApprovals`）：世代換了就整份作廢。
        if device.approvals.epoch != server.epoch { device.approvals = SimApprovals(epoch: server.epoch) }
        var candidates: [DatedStarEvent] = []
        var copies: [UUID: [StarEvent]] = [:]
        for event in device.outbox {
            candidates.append(DatedStarEvent(event: event, serverSeenAt: now))
            copies[event.id, default: []].append(event)
        }
        for apple in appleIDs where !apple.isCreator {
            for event in apple.memberEvents {
                candidates.append(DatedStarEvent(event: event, serverSeenAt: apple.memberModified))
                copies[event.id, default: []].append(event)
            }
        }
        for dated in replayQueue {
            candidates.append(dated)
            copies[dated.event.id, default: []].append(dated.event)
        }
        replayQueue.removeAll()

        let input = StarApplyInput(
            base: serverBaseline(),
            candidates: candidates,
            applied: server.applied,
            decided: server.decided,
            register: server.register,
            epoch: server.epoch,
            approvedOldGenerationIds: device.approvals.applied,
            now: now,
            knownChildIds: knownChildIds,
            clockPolicy: .advanceWhenChanged,
            // 套用端用的是「這台建立者裝置自己的行事曆」（PR6a 會傳 `.current`）。
            // M1 之後曆法被正規化掉、只剩時區有作用；M1 之前，建立者公曆／成員民國曆時
            // 暫存器 cutoff 的字串比大小會把成員的全勤事件判成過期（F2，星星遺失）。
            calendar: device.calendar
        )
        return (StarEventLedger.apply(input), copies)
    }

    private func role(of id: UUID, in group: SimPairGroup) -> String { id == group.debitId ? "扣星" : "退回" }

    private func describeMembers(_ ids: [UUID], in group: SimPairGroup) -> String {
        ids.map { "\(role(of: $0, in: group)) \(short($0))" }.joined(separator: "、")
    }

    /// 失敗訊息用：群組每一筆成員的現況與動作。
    private func groupDump(_ group: SimPairGroup) -> String {
        let parts = group.members.map { id -> String in
            let state: String
            if let at = appliedLog[id] {
                state = "已套用@\(at)"
            } else if let decision = server.decided.decision(for: id) {
                state = "已決定=\(decision)"
            } else if existingEventIds().contains(id) {
                state = "還在 outbox／成員記錄"
            } else {
                state = "哪裡都沒有"
            }
            let actions = truth.filter { $0.eventId == id }.map { "第 \($0.seq) 步 \($0.describe)" }.joined(separator: "／")
            return "\(role(of: id, in: group)) \(short(id))〔\(state)〕\(actions)"
        }
        return "〔\(group.kind.rawValue) \(group.label)" + (group.discardedAtReview ? "，成員 §6.5 捨棄過扣星" : "") + "〕"
            + parts.joined(separator: "；")
    }

    /// 規格 §9 F25（§4.9 已知例外，待 Austin 決定）——(P2) 唯一放行的「全部套用之後又略過一筆」。條件全部要成立：
    ///   · 略過的是退回（扣星永遠不放行：退回生效、扣星略過＝淨多星，沒有任何例外），而且是家長（或收斂時的
    ///     預設）按的［略過］；
    ///   · 這一次寫入的候選裡，它的副本全是建立者裝置記的舊世代事件（成員那一份也在這一批的話，ledger 照成員的
    ///     規則讓它跟著扣星、根本不會被略過；成員那一份之後才到的話，家長的略過已經在已決定清單裡——同一個退回 id，
    ///     真實世界裡它的效果一樣可能已經照 1.16 上傳過，是同一個取捨）；
    ///   · 扣星**不是**家長核准的（核准過 → 退回跟著套用，第二輪必須修那一條）；
    ///   · 扣星**不是**在這筆退回也在候選裡的那一次寫入被收下的（同一輪收下 → 退回跟著套用）。
    /// 剩下的就是「扣星更早就照一般規則扣過」——產品碼刻意讓家長決定（它可能在開關關閉那一輪照 1.16 上傳過），
    /// 模擬器沒有那一次上傳，所以計數放行、交給 Austin 決定。
    private func isF25Exempt(_ id: UUID, group: SimPairGroup, byParent: Bool, batch: [StarEvent],
                             decided: DecidedStarEventSet) -> Bool {
        guard id != group.debitId, byParent else { return false }
        guard !batch.isEmpty, batch.allSatisfy({ !$0.isMemberAuthored && $0.ep != server.epoch }) else { return false }
        guard !settledTogetherEligible.contains(id) else { return false }
        guard !approvedAppliedLog.contains(group.debitId), decided.decision(for: group.debitId) != .applied,
              server.decided.decision(for: group.debitId) != .applied else { return false }
        return true
    }

    private func commit(result: StarApplyResult, copies: [UUID: [StarEvent]], by device: SimDevice) {
        stats.applies += 1
        commitSerial += 1
        let approvals = device.approvals
        let appliedBefore = server.applied
        let decidedBefore = server.decided
        let appliedNow = Set(result.appliedOrder)
        let today = ExtDay.day(for: now)

        // 1. 家長在**這台**按［套用］、這一輪會生效的（配對群組以外的）事件：標準答案現在改成算數。
        //    只看輸入（事件在這一批、不在 A、沒有決定、小孩在），和 ledger 算出什麼無關：家長核准的舊世代
        //    一般事件，ledger 一定照單全收（§4.6）；對不上的話下面的 (b') 會攔下來。
        for id in approvals.applied.sorted(by: ExtBinary.less) where groupOfEvent[id] == nil {
            guard let event = copies[id]?.first, event.kind == .general,
                  !appliedBefore.contains(id), decidedBefore.decision(for: id) == nil,
                  appliedLog[id] == nil, knownChildIds.contains(event.child) else { continue }
            reclassify(eventId: id, to: .shouldApply,
                       from: [.oldGeneration, .parentSkipped, .childDeleted, .discardedAtReview, .duplicateSource])
        }

        // 2. (c)：同一筆事件不准被套用兩次。唯一的例外是規格 §4.6：舊版重建把 A 洗掉、鏡像也沒收錄，
        //    家長在這台的確認卡上對已套用過的事件明確按［套用］＝刻意再加一次（標準答案另記一筆）。
        for id in result.appliedOrder {
            if let previous = appliedLog[id] {
                if approvals.applied.contains(id), !appliedBefore.contains(id), let event = copies[id]?.first {
                    appendTruth(SimTruthEntry(seq: step, child: event.child, deviceLabel: "家長確認卡", eventId: id,
                                              dCur: event.dCur, dTot: event.dTot, bonusDay: nil, bonusAmount: nil,
                                              expectation: .shouldApply,
                                              describe: "家長在 \(device.label) 的確認卡上對已套用過的事件 \(short(id)) 按［套用］，刻意再加一次 δ=\(event.dCur)"))
                    log("家長對舊版重建後不在 A 的事件 \(short(id)) 按過［套用］：再加一次（第 \(previous) 步套用過）")
                    continue
                }
                let describe = truth.first(where: { $0.eventId == id })?.describe ?? "（找不到動作）"
                failures.append("(c) 事件 \(short(id)) 被套用兩次：第 \(previous) 步與第 \(step) 步。動作＝\(describe)")
                return
            }
            appliedLog[id] = step
        }

        // 3. (b') 模型自檢（配對群組以外）：被套用的事件，一定要有一筆「算數」的標準答案對得上。
        //    沒有的話不是程式重複套用，就是模擬器把結局分類錯了——兩種都要當場停下來，
        //    不要拖到最後變成一句看不懂的「差了 N 顆」。
        for id in result.appliedOrder where groupOfEvent[id] == nil
            && !truth.contains(where: { $0.eventId == id && $0.counts }) {
            let entries = truth.filter { $0.eventId == id }
                .map { "第 \($0.seq) 步 \($0.expectation.rawValue)：\($0.describe)" }
            failures.append("(b') 第 \(step) 步 \(device.label) 套用了事件 \(short(id))，"
                            + "但它的標準答案沒有任何一筆算數（ep＝\(copies[id]?.first?.ep ?? "?")、目前 epoch＝\(server.epoch)）："
                            + entries.joined(separator: "；"))
            return
        }

        // 4. 已決定清單：**直接呼叫** planner 步驟 6 的 `CreatorPublishPlanner.recordDecisions`（配對規則衍生的略過、
        //    這台的［套用］／［略過］、消化掉的批准）——模擬器不另抄一份，planner 那一側改壞了這裡一樣會紅。
        //    模型只看結果：這一次寫入**新記成略過**的是哪些（不論哪一條規則記的），再拿使用者動作去核對（(P1)／(P2)）。
        var decided = decidedBefore
        let consumed = CreatorPublishPlanner.recordDecisions(
            result: result,
            approvals: OldGenerationDecisions(epoch: server.epoch, applied: approvals.applied, skipped: approvals.skipped),
            appliedBefore: appliedBefore, decidedBefore: decidedBefore, into: &decided, today: today)
        let newlySkipped = decided.entries.keys
            .filter { decided.decision(for: $0) == .skipped && decidedBefore.decision(for: $0) != .skipped }
            .sorted(by: ExtBinary.less)
        let newlyApproved = decided.entries.keys
            .filter { decided.decision(for: $0) == .applied && decidedBefore.decision(for: $0) != .applied }
        /// 家長在這台按了［略過］、而且這一次真的記進去的。
        let parentSkipSet = Set(newlySkipped.filter { approvals.skipped.contains($0) })
        // (D) 已決定清單不可以把**已經套用**的事件記成略過（planner 自己的規則：「A 裡有它就是套用過了，另記一筆
        // 略過只會讓已決定清單和事實對不上」）。這一條是配對淨額的前哨：扣星被核准過的 applied 被舊卡片上的［略過］
        // 蓋掉之後，之後才到的建立者舊世代退回就會照 F25 上卡、預設略過淨少星（第三輪的排查種子 8095 等）。
        if let wrong = newlySkipped.first(where: { appliedBefore.contains($0) || appliedNow.contains($0) }) {
            let describe = truth.first(where: { $0.eventId == wrong })?.describe ?? "（找不到動作）"
            failures.append("(D) 第 \(step) 步 \(device.label) 把已經套用的事件 \(short(wrong)) 記成略過"
                            + "（\(appliedNow.contains(wrong) ? "這一輪才套用" : "更早就在 A")、"
                            + "之前的決定＝\(decidedBefore.decision(for: wrong).map { "\($0)" } ?? "無")）。動作＝\(describe)")
            return
        }

        // 5. (P1)／(P2) 配對群組：這一次寫入讓哪些成員被套用、哪些**真的**被略過（第一次記成略過、而且不在 A）。
        var touched: [UUID: (applied: [UUID], skipped: [UUID])] = [:]
        for id in result.appliedOrder {
            guard let key = groupOfEvent[id] else { continue }
            touched[key, default: ([], [])].applied.append(id)
        }
        for id in newlySkipped {
            guard let key = groupOfEvent[id], !appliedBefore.contains(id), !appliedNow.contains(id) else { continue }
            touched[key, default: ([], [])].skipped.append(id)
        }
        for key in touched.keys.sorted(by: ExtBinary.less) {
            guard var group = pairGroups[key], let change = touched[key] else { continue }
            if !change.applied.isEmpty {
                switch group.outcome {
                case .nothing:
                    failures.append("(P2) 第 \(step) 步 \(device.label) 套用了 \(describeMembers(change.applied, in: group))，"
                                    + "但這筆\(group.kind.rawValue)在第 \(group.decidedAtStep) 步已經「全部不套用」（\(group.reason)）"
                                    + "——淨額不是 0。\(groupDump(group))")
                    return
                case .open:
                    var justification: String?
                    for id in change.applied {
                        let own = copies[id] ?? []
                        if own.contains(where: { $0.ep == server.epoch }) {
                            justification = "\(role(of: id, in: group)) \(short(id)) 是目前世代"
                        } else if approvals.applied.contains(id) {
                            justification = "家長在 \(device.label) 對\(role(of: id, in: group)) \(short(id)) 按過［套用］"
                        } else if id != group.debitId, own.contains(where: \.isMemberAuthored) {
                            justification = "成員記的退回 \(short(id))（§4.9：只可能經過帳本）"
                        }
                        if justification != nil { break }
                    }
                    guard let justification else {
                        failures.append("(P1) 第 \(step) 步 \(device.label) 套用了 \(describeMembers(change.applied, in: group))，"
                                        + "但沒有任何使用者動作支持這筆\(group.kind.rawValue)「全部套用」：都不是目前世代、"
                                        + "家長沒在這台按過［套用］、也不是成員記的退回。\(groupDump(group))")
                        return
                    }
                    group.outcome = .all
                    group.decidedAtCommit = commitSerial
                    group.decidedAtStep = step
                    group.reason = justification
                    log("配對：\(group.kind.rawValue) \(group.label) 全部套用（\(justification)）")
                case .all:
                    break
                }
            }
            if !change.skipped.isEmpty {
                switch group.outcome {
                case .all:
                    for id in change.skipped {
                        if isF25Exempt(id, group: group, byParent: parentSkipSet.contains(id), batch: copies[id] ?? [],
                                       decided: decided) {
                            f25Exempt.insert(id)
                            stats.lwwProtectedCredits += 1
                            log("★ F25：建立者的舊世代退回 \(short(id)) 被家長略過，扣星 \(short(group.debitId)) 更早就照一般規則扣過"
                                + "（§4.9 已知例外：真實世界裡它多半已經照 1.16 上傳過，模擬器沒有那一次上傳；待 Austin 決定）")
                            continue
                        }
                        failures.append("(P2) 第 \(step) 步 \(device.label) 把\(role(of: id, in: group)) \(short(id)) 記成略過"
                                        + "（\(parentSkipSet.contains(id) ? "家長按的［略過］" : "配對規則衍生")），"
                                        + "但這筆\(group.kind.rawValue)在第 \(group.decidedAtStep) 步已經「全部套用」（\(group.reason)）——"
                                        + (id == group.debitId ? "退回生效、扣星略過＝淨多星" : "扣星生效、退回略過＝淨少星")
                                        + "。\(groupDump(group))")
                        return
                    }
                case .open:
                    var justification: String?
                    for id in change.skipped {
                        if parentSkipSet.contains(id) {
                            justification = "家長在 \(device.label) 對\(role(of: id, in: group)) \(short(id)) 按［略過］"
                        } else if id == group.debitId, group.discardedAtReview {
                            justification = "成員在 §6.5 檢視時捨棄了扣星 \(short(id))"
                        }
                        if justification != nil { break }
                    }
                    guard let justification else {
                        failures.append("(P1) 第 \(step) 步 \(device.label) 略過了 \(describeMembers(change.skipped, in: group))，"
                                        + "但沒有任何使用者動作支持這筆\(group.kind.rawValue)「全部不套用」：家長沒按過［略過］、"
                                        + "成員也沒在 §6.5 捨棄扣星。\(groupDump(group))")
                        return
                    }
                    group.outcome = .nothing
                    group.decidedAtCommit = commitSerial
                    group.decidedAtStep = step
                    group.reason = justification
                    log("配對：\(group.kind.rawValue) \(group.label) 全部不套用（\(justification)）")
                case .nothing:
                    break
                }
            }
            pairGroups[key] = group
        }

        // 6. 三條修法真的被走到的次數（驗收要求 2,000 序列裡都 > 0），以及 F25 放行要排除的「同一輪收下」。
        for id in result.appliedOrder {
            guard let key = groupOfEvent[id], let group = pairGroups[key] else { continue }
            let own = copies[id] ?? []
            guard !own.isEmpty, own.allSatisfy({ $0.ep != server.epoch }), !approvals.applied.contains(id) else { continue }
            if id == group.debitId {
                stats.debitsFollowingAppliedCredit += 1
            } else if own.allSatisfy({ !$0.isMemberAuthored }),
                      appliedNow.contains(group.debitId) || decided.decision(for: group.debitId) == .applied {
                stats.creditsFollowingDebitAcrossGenerations += 1
            }
        }
        stats.discardedDebitsSkipped += result.skippedDiscardedByMember.count
        for id in result.appliedOrder where groupOfEvent[id] == id {
            for credit in pairGroups[id]?.creditIds ?? [] where copies[credit] != nil {
                settledTogetherEligible.insert(credit)
            }
        }

        // 7. 寫出去：V、A、已決定清單（和 A 同一次條件寫入，§4.4 I2）。
        server.stars = result.values
        for (id, day) in result.newlyApplied { server.applied.insert(id, firstSeenDay: day) }
        server.decided = decided
        // 家長核准過（已決定清單記成 applied）的事件：之後才到的退回跟著它（F25 的放行不算）。
        for id in newlyApproved { approvedAppliedLog.insert(id) }
        for id in decided.entries.keys { decidedLog.insert(id) }
        // 這一次真的記成略過的（配對群組以外的事件只可能是家長按的）：標準答案改成不算數（同一個 id 的每一份副本
        // 都會被已決定清單擋掉）。
        for id in newlySkipped where groupOfEvent[id] == nil && appliedLog[id] == nil {
            for index in truth.indices where truth[index].eventId == id {
                switch truth[index].expectation {
                case .duplicateSource, .sameIdDifferentDelta, .legacyLocalOnly, .discardedAtReview, .pairMember:
                    continue
                default:
                    truth[index].expectation = .parentSkipped
                }
            }
        }
        device.approvals.applied.subtract(consumed)
        device.approvals.skipped.subtract(consumed)
        stats.pairedSkips += result.pairSkipped.count
        stats.pairedWaits += result.waitingForPairedDebit.count

        // 8. 可見性：這一次寫入之後哪些兌換／約定進了家庭資料（`SimVisibility.published`）。
        publishVisible(readEvents: Set(copies.keys), by: device)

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
        // 9. 這台的舊世代事件卡（`creatorPendingConfirmations`）：這一輪的 needsConfirmation 扣掉已決定的。
        device.cards = [:]
        device.cardsEpoch = server.epoch
        for event in result.needsConfirmation where decided.decision(for: event.id) == nil {
            device.cards[event.id] = event
        }
        stats.heldEvents += result.heldForMissingChild.count

        device.appliedMirror = server.applied
        device.decidedMirror = server.decided
        device.registerMirror = server.register
        device.starsWrittenMirror = server.stars

        log("   暫存器：\(registerDump())")
        if !result.appliedOrder.isEmpty || !result.needsConfirmation.isEmpty || !result.pairSkipped.isEmpty {
            log("↳ \(device.label) 套用 \(result.appliedOrder.count) 筆"
                + "（等確認 \(result.needsConfirmation.count)、小孩已刪保留 \(result.heldForMissingChild.count)"
                + "、已在 A \(result.skippedAlreadyApplied.count)、已決定 \(result.skippedAlreadyDecided.count)"
                + "、配對略過 \(result.pairSkipped.count)、退回等扣星 \(result.waitingForPairedDebit.count)"
                + "、家長略過記入 \(parentSkipSet.count)、暫存器過時 \(result.supersededBonus.count)）："
                + result.appliedOrder.map { short($0) }.joined(separator: " ")
                + (result.pairSkipped.isEmpty ? "" : "｜配對略過 " + result.pairSkipped.map { short($0.id) }.joined(separator: " ")))
        }

        checkRunningTotals(after: "第 \(step) 步 \(device.label) 套用 \(result.appliedOrder.count) 筆事件")
    }

    private func pruneOutbox(_ device: SimDevice) {
        device.outbox.removeAll { server.applied.contains($0.id) || server.decided.decision(for: $0.id) != nil }
    }

    /// 走一次正式的線上格式，確保欄位（含捨棄標記）不會在編解碼時掉（§4.1）。
    private func roundTrip(_ events: [StarEvent]) -> [StarEvent]? {
        guard let data = StarEvent.encodeList(events) else { return events }
        let decoded = StarEvent.decodeList(data).events
        if decoded.count != events.count || decoded.filter(\.discarded).count != events.filter(\.discarded).count {
            failures.append("第 \(step) 步：成員記錄 starEventsJSON 編解碼掉了事件或捨棄標記（\(events.count) → \(decoded.count)）")
            return nil
        }
        return decoded
    }

    /// §3.1／§3.3：成員把 outbox 併進自己的記錄，再依 canonical 重算本機值。
    /// 這個 Apple ID 的 activation 是舊世代、或這台在目前世代還沒檢視過 → 這一輪先做 §6.5／§6.4 檢視。
    private func syncMember(_ device: SimDevice) {
        tick += 1
        let apple = appleIDs[device.appleID]
        if apple.activationGeneration != server.generation || !apple.reviewedDevices.contains(device.index) {
            reviewBeforeTwoWaySync(device)
            return
        }
        device.sessionEpoch = server.epoch
        apple.memberHistory.append((events: apple.memberEvents, modified: apple.memberModified))
        if apple.memberHistory.count > 6 { apple.memberHistory.removeFirst() }

        var union = apple.memberEvents
        let existing = Set(union.map(\.id))
        for event in device.outbox where !existing.contains(event.id) { union.append(event) }
        // 看到 id 進 A 或已決定才移除（I5）。
        union.removeAll { server.applied.contains($0.id) || server.decided.decision(for: $0.id) != nil }
        guard let written = roundTrip(union) else { return }
        apple.memberEvents = written
        apple.memberModified = now
        // 這一次寫入也帶著這台的內容快照：這台本機看得到的兌換／約定從此在成員記錄上。
        markContentUploaded(by: device)
        pruneOutbox(device)
        recomputeLocal(device: device)
    }

    /// §6.5（換世代）／§6.4（同一個 Apple ID 的第二台）的檢視：成員（家長）在這台確認「開始雙向同步」。
    ///
    /// **兩半分開做**：
    ///   · 標準答案（使用者層級）：這一次捨棄了哪些動作——模型用自己的紀錄判斷：這個 Apple ID 的記錄與這台
    ///     outbox 裡、還沒進 A／沒有決定的舊世代事件。兌換／約定的扣星記成「成員捨棄」（配對群組的意圖），
    ///     退回原樣跟著扣星走，其他的改成 `discardedAtReview`。不呼叫受測的 `activationEvents`／配對函式。
    ///   · 機制：寫進成員記錄的是正式的 `MemberActivationPlanner.activationEvents` 的結果；outbox 清空；
    ///     canonicalWins 讓本機星星＝canonical，還沒進家庭資料的兌換／約定被硬刪。
    private func reviewBeforeTwoWaySync(_ device: SimDevice) {
        let apple = appleIDs[device.appleID]
        let generationChanged = apple.activationGeneration != server.generation
        apple.memberHistory.append((events: apple.memberEvents, modified: apple.memberModified))
        if apple.memberHistory.count > 6 { apple.memberHistory.removeFirst() }

        // 標準答案：這一次捨棄了什麼。
        var unresolved: [UUID: StarEvent] = [:]
        for event in apple.memberEvents + device.outbox where unresolved[event.id] == nil {
            guard !server.applied.contains(event.id), server.decided.decision(for: event.id) == nil else { continue }
            unresolved[event.id] = event
        }
        var discardedDebits: [UUID] = []
        var discardedOthers = 0
        for id in unresolved.keys.sorted(by: ExtBinary.less) {
            guard let event = unresolved[id], event.ep != server.epoch else { continue }
            if let key = groupOfEvent[id] {
                if key == id, var group = pairGroups[key], !group.discardedAtReview {
                    group.discardedAtReview = true
                    pairGroups[key] = group
                    discardedDebits.append(id)
                }
                // 退回：原樣留著，跟著扣星走（不是這一次的捨棄）。
            } else {
                discardedOthers += 1
                for index in truth.indices where truth[index].eventId == id
                    && appleIDIndex(forDeviceLabel: truth[index].deviceLabel) == apple.index
                    && truth[index].expectation != .legacyLocalOnly && appliedLog[id] == nil {
                    truth[index].expectation = .discardedAtReview
                }
                promoteDuplicateAfterReview(id, reviewedAppleID: apple.index)
            }
        }

        // 機制：正式的 activationEvents 決定記錄上留什麼。
        let kept = MemberActivationPlanner.activationEvents(recorded: apple.memberEvents, outbox: device.outbox,
                                                             applied: server.applied, decided: server.decided,
                                                             epoch: server.epoch)
        guard let written = roundTrip(kept) else { return }
        apple.memberEvents = written
        apple.memberModified = now
        device.outbox.removeAll()
        device.sessionEpoch = server.epoch
        for child in childIds where !deletedChildIds.contains(child) {
            apple.localStars[child] = server.stars[child] ?? .zero
        }
        apple.unexplained.removeAll()
        // canonicalWins：這個 Apple ID 還沒進家庭資料的兌換／約定與狀態改變（拒絕、補救）被硬刪或退回 canonical。
        updateVisibilities { visibility in
            if visibility.origin.appleID == apple.index && !visibility.published { visibility.wipedAtReview = true }
        }
        if generationChanged {
            apple.activationGeneration = server.generation
            apple.reviewedDevices = [device.index]
        } else {
            apple.reviewedDevices.insert(device.index)
        }
        stats.memberReviews += 1
        stats.reviewDiscardedDebits += discardedDebits.count
        log("\(device.label) \(generationChanged ? "§6.5 換世代" : "§6.4 第二台")檢視：捨棄扣星 \(discardedDebits.count) 筆"
            + (discardedDebits.isEmpty ? "" : "（" + discardedDebits.map { short($0) }.joined(separator: " ") + "）")
            + "、其他舊世代 \(discardedOthers) 筆；記錄上留 \(kept.count) 筆（帶捨棄標記 \(kept.filter(\.discarded).count)）")
    }

    /// §6.5 捨棄的是「算數的那一份」，而另一個 Apple ID 也做了同一件事（同一天同一個指派兩邊都核准＝同一個事件
    /// id，那一份記成 `duplicateSource`）：另一份不受這一次檢視影響，照它自己的世代接手——目前世代＝會生效，
    /// 舊世代＝等家長確認，小孩刪除中＝保留。沒有這一步，另一份被套用時 (b') 會找不到算數的標準答案
    /// （排查種子 15675 抓到的模型漏洞）。
    private func promoteDuplicateAfterReview(_ id: UUID, reviewedAppleID: Int) {
        guard !truth.contains(where: { $0.eventId == id && $0.counts }),
              let index = truth.indices.first(where: {
                  truth[$0].eventId == id && truth[$0].expectation == .duplicateSource
                      && appleIDIndex(forDeviceLabel: truth[$0].deviceLabel) != reviewedAppleID
              }) else { return }
        let entry = truth[index]
        let next: SimExpectation = deletedChildIds.contains(entry.child)
            ? .childDeleted : (entry.ep == server.epoch ? .shouldApply : .oldGeneration)
        truth[index].expectation = next
        log("§6.5 捨棄了事件 \(short(id)) 算數的那一份：\(entry.deviceLabel) 的同一個 id 接手（\(next.rawValue)）")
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
            // 建立者 planner 的 `ownExpected` 帶這台的批准；成員的 `recalculateLocalStars` 不帶。
            approvedOldGenerationIds: device.kind == .creator117 && device.approvals.epoch == server.epoch
                ? device.approvals.applied : [],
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
        let (resultA, copiesA) = computeCreatorApply(first)
        let (resultB, _) = computeCreatorApply(second)   // 兩台基於同一個 changeTag
        commit(result: resultA, copies: copiesA, by: first)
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
        for creator in creatorDevices where failures.isEmpty { syncCreator(creator) }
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
        log("開關關閉再打開：generation → \(server.generation)，epoch → \(to)；還沒套用的事件全部變成舊世代"
            + "（成員下一次同步先做 §6.5 檢視）")
    }

    /// 還沒進 A 的事件在換世代／舊版重建之後一律不自動套用（I4）。配對群組的成員不在這裡改——
    /// 它們算不算數整個群組一起決定（(P1)–(P3)）。
    private func markInFlightEventsAsOldGeneration() {
        // 家長是對「上一個世代的那一批」按的決定。世代再換一次就作廢（`CreatorSyncStore` 綁 epoch），
        // 卡片也在下一次發布時重出。
        for device in creatorDevices {
            device.cards = [:]
            device.approvals = SimApprovals(epoch: server.epoch)
        }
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
        device.blockedReason = "讀不到 AppConfig"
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

    /// 家長在某一台建立者裝置的舊世代卡上按［套用］（40%，只對一般事件）或［略過］，那台接著同步。
    private func actParentDecision() {
        // 舊版重建把 ext 洗掉、還沒還原（epoch 是空的）：卡片還是上一個 epoch 出的，決定會在還原那一輪作廢。
        guard !server.epoch.isEmpty else { return }
        guard let device = pickDevice(creatorDevices.filter { !$0.cards.isEmpty }) else { return }
        let ids = device.cards.keys.sorted { ExtBinary.less($0, $1) }
        let id = ids[rng.int(0 ... (ids.count - 1))]
        guard let event = device.cards[id] else { return }
        // 全勤暫存器的舊世代事件一律［略過］：規格 §4.6 的預設就是略過，
        // 而「套用一筆舊世代的 bonusset」的預期金額規格沒有定義。
        let apply = event.kind == .general && rng.chance(40)
        parentDecide(device, id: id, event: event, apply: apply)
        sync(device)
    }

    /// 家長按下（`CreatorSyncStore.recordDecision`）：記在這台、綁卡片的 epoch，［套用］與［略過］互斥；
    /// 卡片立即收掉這一筆。**這一刻不寫已決定清單**——下一次這台發布時才由 planner 寫（見 `commit` 第 4 段）。
    ///
    /// ［套用］的順序有意義：只放進 `approvedOldGenerationIds`，這一輪還不能寫 extDecidedStarEvents——
    /// `StarEventLedger.apply` 的過濾順序是 A → 批內重複 → decided → ep，先寫 decided(.applied) 的話，
    /// 這筆事件會被當成「已經決定過」直接略過，家長按了［套用］卻永遠加不到星星（F2）。
    private func parentDecide(_ device: SimDevice, id: UUID, event: StarEvent, apply: Bool) {
        stats.parentDecisions += 1
        if device.approvals.epoch != device.cardsEpoch { device.approvals = SimApprovals(epoch: device.cardsEpoch) }
        if apply {
            device.approvals.applied.insert(id)
            device.approvals.skipped.remove(id)
        } else {
            device.approvals.skipped.insert(id)
            device.approvals.applied.remove(id)
        }
        device.cards[id] = nil
        let group = groupOfEvent[id].flatMap { pairGroups[$0] }
        log("家長在 \(device.label) 的舊世代卡上按［\(apply ? "套用" : "略過")］：事件 \(short(id))"
            + (group.map { "（\($0.kind.rawValue) \($0.label) 的\(role(of: id, in: $0))）" } ?? ""))
    }

    // MARK: - 收斂到靜止

    private func quiesce() {
        // 放一小時再看，§4.8 的寬限期才會到（30 分鐘 ＋ 至少 2 輪成功讀取）。
        step += 90
        for device in devices { device.blockedUntilStep = -1 }
        // 延遲刪除的到期最遲在掛號後 30 步，+90 之後全部到期（收斂是「所有延遲都走完」的世界）。
        expireHeldDeletions()
        log("—— 收斂：解除所有封鎖，時間前進到 \(shortTime(now)) ——")

        for round in 0 ..< 14 {
            let before = worldFingerprint()
            // 家長把每台卡上剩下的全部按［略過］（規格 §4.6 的預設），記在那台、下一次那台發布時寫入。
            // 舊版重建把 ext 洗掉、建立者還沒用鏡像還原之前（epoch 是空的），卡片是上一個 epoch 的，
            // 決定會在還原那一輪作廢：這一輪先不按，等建立者還原、重出卡片之後。
            if !server.epoch.isEmpty {
                for device in creatorDevices where !device.cards.isEmpty {
                    let count = device.cards.count
                    for id in device.cards.keys.sorted(by: ExtBinary.less) {
                        guard let event = device.cards[id] else { continue }
                        parentDecide(device, id: id, event: event, apply: false)
                    }
                    log("收斂：\(device.label) 卡上 \(count) 筆照預設略過")
                }
            }
            for device in memberDevices { syncMember(device) }
            guard failures.isEmpty else { return }
            for device in creatorDevices { syncCreator(device) }
            guard failures.isEmpty else { return }
            for device in memberDevices { syncMember(device) }
            guard failures.isEmpty else { return }
            step += 1
            let settled = creatorDevices.allSatisfy { $0.cards.isEmpty && $0.approvals.skipped.isEmpty }
            if worldFingerprint() == before && settled {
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
        for device in devices { parts.append("\(device.label)=\(device.outbox.count)/\(device.cards.count)") }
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
            let counted = entry.expectation == .pairMember ? "配對" : (entry.counts ? "算" : "不算")
            return "        [\(String(format: "%3d", entry.seq))] \(entry.expectation.rawValue)"
                + "｜\(counted)｜\(value)｜\(applied)"
                + "｜\(entry.eventId.map { short($0) } ?? "—")｜\(entry.describe)"
        }.joined(separator: "\n")
    }

    /// **標準答案**：初始值 ＋ 已經套用的「使用者動作」δ ＋ 每個 (小孩, 日期) 的全勤最終金額
    /// ＋ ledger 自己回報的夾到 0 補償 ＋ 1.16 覆寫造成的跳動。
    ///
    /// 全勤不加 δ 而是取「家長最後一次設定的金額」，因為規格 §4.2／§4.5 對全勤的承諾就是
    /// 「當天的最終金額」；模擬器的時鐘嚴格遞增，所以「`at` 最大的一筆」＝「動作序號最大的一筆」，
    /// 這仍然是一句使用者層級的話，不是把暫存器的公式抄一遍。
    ///
    /// 配對群組的成員按「真的被套用的那幾筆」計入（每個 id 一次）：它們該不該套用由 (P1)–(P3) 管——
    /// 收斂時每個群組都全部套用或全部不套用，被拒絕的兌換與撤銷的約定兩種結局的淨額都是 0。
    private func expectedCanonical(_ child: UUID) -> (cur: Int, tot: Int) {
        var cur = initialStars[child]?.currentStars ?? 0
        var tot = initialStars[child]?.totalStarsEarned ?? 0
        var bonusWinner: [String: (seq: Int, amount: Int)] = [:]
        var pairSeen: Set<UUID> = []

        for index in truthByChild[child] ?? [] {
            let entry = truth[index]
            if entry.expectation == .pairMember {
                guard let id = entry.eventId, appliedLog[id] != nil, pairSeen.insert(id).inserted else { continue }
                cur += entry.dCur
                tot += entry.dTot
                continue
            }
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

        // (b)：每個動作都要有結局（配對群組的成員由 (P3) 管）。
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
            case .discardedAtReview, .pairMember, .legacyLocalOnly:
                break
            }
        }
        guard failures.isEmpty else { return }

        // (P3) 收斂後每個配對群組都完整。先找淨額不是 0 的（全部套用、卻有一筆沒套用），再找少了略過紀錄的，
        // 最後才是一個結局都沒有的——失敗訊息先講最嚴重的，標籤分開（(P3)／(P3')／(P3⁰)）方便負向對照分類。
        let extrasWereLost = stats.extrasLosses > 0
        let groups = pairGroups.keys.sorted(by: ExtBinary.less).compactMap { pairGroups[$0] }
        for group in groups {
            if !group.creditIds.isEmpty { stats.pairGroupsWithCredits += 1 }
            switch group.outcome {
            case .all: stats.groupsAll += 1
            case .nothing: stats.groupsNothing += 1
            case .open: break
            }
        }
        // 小孩被刪、事件保留中（I5，復原後照常）：不要求結局。
        let live = groups.filter { !deletedChildIds.contains($0.child) }
        for group in live where group.outcome == .all {
            for id in group.members where appliedLog[id] == nil && !f25Exempt.contains(id) {
                failures.append("(P3) \(group.kind.rawValue) \(group.label) 在第 \(group.decidedAtStep) 步「全部套用」"
                                + "（\(group.reason)），但\(role(of: id, in: group)) \(short(id)) 收斂後沒有套用——"
                                + "淨額不是 0。\(groupDump(group))")
                return
            }
        }
        for group in live where group.outcome == .nothing {
            for id in group.members {
                let skipped = server.decided.decision(for: id) == .skipped || (extrasWereLost && decidedLog.contains(id))
                guard !skipped else { continue }
                failures.append("(P3') \(group.kind.rawValue) \(group.label) 在第 \(group.decidedAtStep) 步「全部不套用」"
                                + "（\(group.reason)），但\(role(of: id, in: group)) \(short(id)) 收斂後沒有略過的決定紀錄"
                                + "——之後才到的另一筆找不到它的結局。\(groupDump(group))")
                return
            }
        }
        for group in live where group.outcome == .open {
            failures.append("(P3⁰) \(group.kind.rawValue) \(group.label) 收斂後一個結局都沒有（沒有一筆被套用、也沒有一筆被略過，"
                            + "事件不見了或一直卡著；I5）。" + groupDump(group))
            return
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
            for entry in truth where ![.shouldApply, .duplicateSource, .pairMember].contains(entry.expectation) {
                failures.append("(e) 乾淨序列不該出現例外：第 \(entry.seq) 步「\(entry.describe)」＝\(entry.expectation.rawValue)")
            }
            for key in pairGroups.keys.sorted(by: ExtBinary.less) where pairGroups[key]?.outcome != .all {
                if let group = pairGroups[key] {
                    failures.append("(e) 乾淨序列的配對群組一定要全部套用：\(group.kind.rawValue) \(group.label)。\(groupDump(group))")
                }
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
