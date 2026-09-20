# 1.17 同步第 4 個 PR：星星事件核心（設計）

對應 `SYNC_1.17_SPEC.md` §4 全章、§9 的 F1／F2／F18、§11.2、§12 第 4 列。
基準：worktree `dian-dian-download-growth-b17590`，分支 `claude/1.17`，HEAD `8a21ea2`。
本文只做設計，**不改任何程式碼**。

前一個 PR（PR3，`3ee7c05`＋`8a21ea2`）已經在 `KidHabitTracker/Services/FamilyCloud/` 交付：
`FamilyCloudGateway`／DTO、`AppConfigSwitch`（`effectiveOn`）、`FamilyRecordExtras`
（含 `AppliedStarEventSet`、`DecidedStarEventSet`、`DailyBonusRegister`、`StarsWrittenEntry`、`ExtDay`）、
`FamilySyncRoute`。PR4 **不重新發明這些型別**，只補「事件」這一層。

```
   1.16 的星星                          1.17 開關打開後的星星
   ───────────                          ────────────────────
   PointsService 直接改 store           PointsService 直接改 store（畫面即時）
            │                                    │
            │                                    ├─► StarEventRecorder.record()  ← 先寫 outbox＋fsync
            ▼                                    │        失敗就不改星星
   SnapshotMerge 最後寫入者勝           ▼
   （SnapshotMergeService.swift:670-680）  outbox ──► 成員記錄 starEventsJSON
                                                  └─► 建立者：V = B(伺服器) + Σδ
                                                        同一次條件寫入同時寫 V 與 A
```

---

## 1. 星星變動點逐點清查（行號核對）

### 1.1 `KidHabitTracker/Services/PointsService.swift`（291 行，HEAD 未改）

規格附錄 A 列的 8 個行號 **全部仍然正確**：

| 行 | 程式碼 | 所在函式 | 誰加／扣 | 幅度 | 什麼情況會被撤銷 |
|---|---|---|---|---|---|
| :45 | `child.currentStars += total` | `awardPoints`（:25-49） | 家長核准任務 | `maxPoints + streakBonus`；partial 時 `max(1, maxPoints/2)` | 不會撤銷；退回再核准由 `pointsAwarded == 0`（:30）擋住 |
| :46 | `child.totalStarsEarned += total` | 同上 | 同上 | 同上 | 同上 |
| :66 | `child.currentStars -= reward.cost` | `redeemReward`（:54-71） | 小孩兌換獎勵 | `−reward.cost`，`totalStarsEarned` 不動 | 家長按［拒絕］時由 `RewardManagementView.swift:159` 退回 |
| :90 | `child.currentStars += bonus` | `checkDailyBonus`（:77-99） | 全勤獎勵（自動） | `max(1, family.dailyCompletionBonusStars)` | 關掉開關或調整星數時由 `revokeOrAdjustTodayBonus` 撤銷／調整 |
| :91 | `child.totalStarsEarned += bonus` | 同上 | 同上 | 同上 | 同上 |
| :124 | `child.currentStars = max(0, … − oldAmount)` | `revokeOrAdjustTodayBonus`（:108-145）關閉分支 | 家長關掉全勤開關 | `−oldAmount`，**會 clamp 到 0** | 這本身就是撤銷 |
| :125 | `child.totalStarsEarned = max(0, … − oldAmount)` | 同上 | 同上 | 同上、**也 clamp** | 同上 |
| :137 | `child.currentStars = max(0, … + diff)` | 同上，調整分支 | 家長改全勤星數 | `newAmount − oldAmount`，**clamp** | 再調一次就再產生一筆差額 |
| :138 | `child.totalStarsEarned = max(0, … + diff)` | 同上 | 同上 | 同上、**也 clamp** | 同上 |
| :159 | `child.currentStars -= actual` | `applyPenalty`（:155-163） | 家長記約定扣星 | `actual = min(stars, max(0, currentStars))`，**已先 clamp**；`totalStarsEarned` 不動 | `revokePenalty`（撤銷）或補救任務 `redeemPenalty`（賺回） |
| :176 | `child.currentStars += giveBack` | `redeemPenalty`（:172-184） | 補救任務核准 | `min(record.remainingStars, max(0, makeupPointValue))`；`totalStarsEarned` 不動 | 之後 `revokePenalty` 只退「淨值」，不重複退 |
| :195 | `child.currentStars += refund` | `revokePenalty`（:192-202） | 家長撤銷約定 | `record.remainingStars`（已扣 − 已賺回） | 撤銷後記錄被刪，不會再退 |

規格附錄 A 的兩處函式範圍有 1 到 3 行的小誤差，語意不變，**建議順手改掉**：
- `redeemReward` 規格寫 `:54-72`，實際 `:54-71`。
- `redeemPenalty` 規格寫 `:172-181`（那是「改星星＋改記錄狀態」那一段），函式實際到 `:184`。
- `revokePenalty` 規格寫 `:192-200`，函式實際到 `:202`。

### 1.2 `KidHabitTracker/Views/Parent/RewardManagementView.swift:159`

```swift
145  private func handleRedemption(_ redemption: RewardRedemption, approved: Bool) {
148      guard redemption.status == .requested else { return }        // 防連點
157      redemption.status = .denied
159      child.currentStars += redemption.pointsSpent                 // ← 變動點
161      child.starsUpdatedAt = Date()
```
**仍然正確（:159）。** 語意：家長拒絕兌換，把 `pointsSpent` 原數退回；`totalStarsEarned` 不動。
`guard redemption.status == .requested`（:148）是本機的冪等保護，事件層另外用
`rdm:<redemptionId>:refund` 保證跨裝置只退一次。

### 1.3 呼叫點（規格 §4.2「Swift 6 隔離」那一段的 HEAD 行號**已過期**）

| 規格寫的 | HEAD 實際 | 內容 |
|---|---|---|
| `ApprovalQueueView.swift:220-228` | `:216-232`（`redeemPenalty` 在 `:226-229`、`task.pointsAwarded = giveBack` 在 `:230`） | 補救任務核准，**不走 `awardPoints`** |
| `ApprovalQueueView.swift:239` | `:239` ✅ | 一般任務核准 |
| `ApprovalQueueView.swift:298` | `:298` ✅ | 部分完成 |
| `RewardShopView.swift:173` | **`:216`** | `.task {}` 裡主動補發全勤（`checkDailyBonus`） |
| `RewardShopView.swift:424` | **`:557`** | `redeemSelected()`（`:555`）呼叫 `redeemReward` |
| `AgreementSheetView.swift:410` | **`:413`** | `record()`（`:408`）呼叫 `applyPenalty` |
| `AgreementSheetView.swift:517` | **`:520`** | `revoke(id:)`（`:514`）呼叫 `revokePenalty` |
| `SettingsView.swift` HEAD `:1106`、`:1113`、`:1143` | **`:1116`、`:1123`、`:1153`** | 全勤 Toggle 的 `revokeOrAdjustTodayBonus`、重新打開時補發 `checkDailyBonus`、Stepper 的 `revokeOrAdjustTodayBonus` |
| `SettingsView.swift` HEAD `:2036-2040`（發起端刪小孩硬刪） | **`:2046-2052`**（`deleteChild` 在 `:2046`） | 不是星星變動點，但 §4.5「事件指到的小孩已被刪除」要用 |

`RewardShopView` 的兩個行號差 43 和 133 行，是 1.17 雙風格改版（`38e0257`、`ea607b9`）造成的；
`SettingsView` 差 10 行來自 `7a7f227`。**PR4 要一併把規格附錄 A 與 §4.2 的行號更新成 HEAD 值**，
否則下一個 PR 的接線審查會對不上。

### 1.4 澄清：`SettingsView` 的「扣星上限」不是星星變動點

`SettingsView.swift:1165`（`dailyPenaltyCapEnabled`）與 `:1188`（`dailyPenaltyCap`）只改家庭設定，
**不動任何小孩的星星**。它只透過 `AgreementSheetView.swift:412`
（`PointsService.remainingPenaltyAllowanceToday`）限制 `applyPenalty` 的上限。
所以 **不接 recorder**，也不產生事件；它是普通欄位，走既有的 dataJSON 合併。
規格附錄 A 那一列（`SettingsView.swift:1088、:1095、:1125`）講的其實是**全勤獎勵**的撤銷與再發，
不是扣星上限——這點要在規格裡寫清楚，免得 PR4 接線時多接一個不該接的點。

### 1.5 補救任務確實不走 `awardPoints`（規格說法屬實）

`ApprovalQueueView.swift:216-232`：`if task.isMakeup` 分支呼叫 `redeemPenalty`，
並把 `task.pointsAwarded = giveBack`（:230）。所以補救任務的 src 一定是 `pen:<penaltyId>:makeup`，
**永遠不可以用 `asg:`**。同一筆 `PenaltyRecord` 的冪等在本機靠 `record.statusEnum == .active`（:173），
跨裝置靠事件 id。

### 1.6 三個會影響事件設計的既有行為（讀程式碼才看得到）

1. **`approveTask` 接受 `.rejected` 再核准**（`ApprovalQueueView.swift:213`）。
   同一天同一個指派，A 台「退回 → 再核准」、B 台「核准」，兩台各自的 `TaskInstance` 是不同 id
   （`TaskSchedulerService.swift:13-70` 每台自產），但 `assignmentId + 日期` 相同 → 同一個事件 id → 只套用一次。
   **這正是規格不准用 `instanceId` 當 key 的原因，程式碼證據成立。**
2. **`checkDailyBonus` 會在小孩開獎勵商店時自動跑**（`RewardShopView.swift:216` 的 `.task {}`）。
   全勤事件的產生頻率比想像高，兩台同日各發一次是常態，不是邊角案例。
3. **四處 clamp**（`:124`、`:125`、`:137`、`:138`）與 **一處先行 clamp**（`:157` 的 `actual`）
   會讓「名目 δ」和「實際 δ」不一致。事件必須記**實際值**（見 §3.3）。

---

## 2. `StarEventLedger`（純函式，`nonisolated`）

新檔 `KidHabitTracker/Services/FamilyCloud/StarEventLedger.swift`。
**不碰 CloudKit、不碰 SwiftData、不碰 UserDefaults、不碰檔案**，和 `FamilyRecordExtras` 同一風格。

### 2.1 事件格式（§4.1）

```swift
/// §4.1。一般事件與全勤暫存器事件共用一個型別，用 `src` 前綴區分。
struct StarEvent: Codable, Sendable, Equatable, Identifiable {

    enum Kind: Sendable, Equatable { case general, bonusSet }

    var id: UUID          // 一般事件＝UUIDv5(src)；bonusset＝每次操作一個隨機 UUID
    var src: String
    var child: UUID
    var at: Date          // 記錄時夾到 now+1 天；建立者端再夾到 modificationDate+5 分鐘
    var ep: String        // 產生時看到的 extEpoch
    var by: String        // memberId，或建立者的 "creator"

    // 一般事件
    var dCur: Int = 0
    var dTot: Int = 0
    // 全勤暫存器事件：「這次操作之後，這個小孩當天的全勤金額」
    var amount: Int?

    var kind: Kind { amount == nil ? .general : .bonusSet }

    // 線上格式照 §4.1：一般事件只出 dCur/dTot，bonusset 只出 amount。
    enum CodingKeys: String, CodingKey { case id, src, child, dCur, dTot, at, ep, by, amount }
}
```

- 編碼器用 `JSONEncoder.snapshotEncoder`（既有，ISO8601），單筆約 150 B，符合 §4.1。
- `at` 只做顯示與 bonusset 排序，**一般事件的仲裁完全不看 `at`**（加法可交換）。
- 解碼不丟錯：整包 `starEventsJSON` 解不開時回空陣列並記 issue，失效方向是「退回 1.16 行為」，
  和 `FamilyRecordExtras.decode` 一致。**單筆解不開時只丟那一筆**（用 `[FailableEvent]` 包一層），
  否則一個壞欄位會吃掉整個成員的星星。

### 2.2 UUIDv5：namespace 與輸入

Foundation 沒有 UUIDv5，用 `CryptoKit.Insecure.SHA1` 自己實作（RFC 4122 §4.3）。
專案目前沒有任何 SHA-1 的用法，這是第一處。

```swift
enum StarEventLedger {

    /// **永久凍結，改了等於全家所有既有事件 id 失效（會重複加星）。**
    /// 產生方式：UUIDv5(namespace: DNS, name: "starevent.diandian.austinweng.com")，
    /// 算出來後寫死成常數，並附一個單元測試重算一次確認。
    static let namespace = UUID(uuidString: "…（PR 實作時填入算出來的值）…")!

    static func eventId(src: String) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        withUnsafeBytes(of: namespace.uuid) { bytes.replaceSubrange(0..<16, with: $0) }
        var hasher = Insecure.SHA1()
        hasher.update(data: Data(bytes))
        hasher.update(data: Data(src.utf8))          // ← 一律 UTF-8，不做任何正規化
        var digest = Array(hasher.finalize())        // 20 B
        digest[6] = (digest[6] & 0x0F) | 0x50        // version 5
        digest[8] = (digest[8] & 0x3F) | 0x80        // variant RFC 4122
        return UUID(uuid: (digest[0], digest[1], …, digest[15]))
    }
}
```

**測試向量（§11.1 要求）：** RFC 4122 的標準例子
`UUIDv5(DNS 6ba7b810-9dad-11d1-80b4-00c04fd430c8, "www.example.org") = 74738ff5-5367-5958-9aee-98fff723a8bd`。
把 `namespace` 當參數抽出一個 internal 版本，測試用 DNS namespace 驗這條，
正式路徑用凍結的常數。

**src 的輸入（§4.2 表格，逐點對應到 §1 清查的變動點）：**

| 變動點 | src | dCur / dTot |
|---|---|---|
| `PointsService.swift:45`（`awardPoints`，含 partial） | `asg:\(assignmentId):\(day):award` | `+total` / `+total` |
| `PointsService.swift:66`（`redeemReward`） | `rdm:\(redemption.id):spend` | `−cost` / `0` |
| `RewardManagementView.swift:159`（拒絕退回） | `rdm:\(redemption.id):refund` | `+pointsSpent` / `0` |
| `PointsService.swift:159`（`applyPenalty`） | `pen:\(record.id):apply` | `−actual` / `0` |
| `PointsService.swift:176`（`redeemPenalty`） | `pen:\(record.id):makeup` | `+giveBack` / `0` |
| `PointsService.swift:195`（`revokePenalty`） | `pen:\(record.id):revoke` | `+refund` / `0` |
| `PointsService.swift:90/124/137`（全勤三處） | `bonusset:\(childId):\(day)` | 用 `amount`，不用 δ |
| §4.7／§4.8 的確認卡 | `adj:\(UUID())` | 目標值 − 目前 canonical |
| §5.3 vault 復原 | `restore:\(childId):\(vaultRef)` | 復原值 − 目前 canonical |
| 匯入家庭資料 | `import:\(UUID())` | 匯入後 − 匯入前 |

**`day` 的定義（§4.2「日期與時區」）：**

```swift
/// 「實例的 date 在記錄裝置**時區**下的日期」，**曆法固定是公曆**。
static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
    let p = gregorian(like: calendar).dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d%02d%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
}
```
`DailyBonusRegister.dayKey(for:calendar:)`（`FamilyRecordExtras.swift:481`）是唯一的實作，
**直接沿用那一個，不要再寫第二份**。

**曆法不能吃 `Calendar.current` 的識別碼（PR4 驗收必修 M1）。** iOS 的
「設定 → 一般 → 語言與地區 → 行事曆」可以選民國曆／和曆／佛曆，同一時刻、同一時區下
`dateComponents` 會算出 20260921／01150921／00080921／25690921，四個都是 8 位數字、
都通過 `parseDailyBonus` 的格式檢查，所以只會安靜地錯兩種：
(a) 兩台裝置曆法不同 → 同一個動作得到不同的 `src` → 不同的 UUIDv5 → 重複加星（F1），
全勤更嚴重，同一天分成兩格各自全額生效；
(b) 暫存器 cutoff 是字串比大小，`"01150921" < "20260915"` 成立 → 成員的全勤事件被判成
過期、永遠不套用（F2）。所以 `dayKey`、`DailyBonusRegister.prune`、
`StarEventLedger.bonusCutoffDayKey` 一律先把曆法換成 `Calendar(identifier: .gregorian)`
（只沿用傳進來的時區），跨時區仍是已知限制 F19。

**`assignmentId` 拿不到的情況。** `TaskInstance.assignment` 是 optional（`TaskInstance.swift:7`）。
非補救任務理論上一定有 assignment，但 optional 就是 optional：
`assignment == nil` 時 **改用 `asgx:\(instance.id):award` 並在 log 記一筆**。
這種事件的冪等性退化成「以 instanceId 為準」，跨裝置可能各套用一次——
但比起 `asg::20261002:award`（空 id 造成**不同指派共用同一個 id**、星星整批遺失）安全太多。
這是新增的判斷，規格沒寫，要列進 PR 說明。

### 2.3 全勤暫存器（§4.2）

**記錄端**（成員或建立者裝置）：`checkDailyBonus`、`revokeOrAdjustTodayBonus` 每次改變當天金額，
就寫一筆 `bonusset`，`amount` ＝**這次操作之後當天的金額**（撤銷＝0）。
id 是隨機 UUID（每次操作一個），所以同一天可以有很多筆。

**套用端**（建立者）：

```
 對每個 (child, dayKey) 收集這一輪所有 bonusset 事件：
   1. 每筆的 at 先夾到 min(at, record.modificationDate + 5 分鐘)
   2. 取夾限後 at 最大的一筆當贏家 W（同時間用 id 位元組比大小，決定性 tie-break）
   3. 若 W.at <= register[child][day].at（這一格已經被更新的操作決定過）
        → 整批視為已過時：δ = 0，但**所有 id 一樣進 A**
      否則
        → T = W.amount；δ = T − register[child][day].amount
        → dCur += δ、dTot += δ
        → register[child][day] = Slot(amount: T, opId: W.id, at: W.at)
   4. 這一批的**每一筆 id 都進 A**（贏家與輸家都進），
      否則輸家會永遠留在成員的 outbox（違反 I5：成員只在看到 id 出現在 A 或已決定時才移除）
```

**PR3 的 `DailyBonusRegister.Slot` 少一個欄位。** 目前是
`FamilyRecordExtras.swift:427-439` 的 `{ amount, opId }`，沒有 `at`。
沒有 `at` 就做不到上面第 3 步，亂序重放時 δ 會把已經撤銷的全勤再加回去（§6 的重複加風險 C）。
**PR4 要加 `var at: Date?`**：`Slot` 是 synthesized `Codable`，加 optional 欄位
對舊 JSON 完全相容（舊資料解出 `at == nil`，視為 `.distantPast`）。
這個欄位到 PR6a 才會真的被寫出，但型別要在 PR4 就定案，否則 ledger 的簽名之後還要再改一次。

**7 天保留（§4.2 最後一條）：** `DailyBonusRegister.prune(today:keepingDays:)` 已經有了
（`FamilyRecordExtras.swift:471`）。超過 7 天的 bonusset 事件**不套用**，
直接以 `skipped` 寫進 `extDecidedStarEvents`，並回報給成員端提示。

### 2.4 重算規則（§4.3：`V = B + Σδ`，基準一律取伺服器值）

```swift
/// 星星群組的值（和 SnapshotMergeService 的 ChildSnap 星星三欄對齊）。
struct StarsValue: Sendable, Equatable {
    var currentStars: Int
    var totalStarsEarned: Int
    var starsUpdatedAt: Date?
}

/// 事件加上「建立者第一次看到它的伺服器時間」——年齡一律以這個為準，
/// 不以成員給的 `at` 為準（§4.4 I3）。
struct DatedStarEvent: Sendable, Equatable {
    var event: StarEvent
    var serverSeenAt: Date      // 成員記錄的 modificationDate；本機 outbox 用 now
}

struct ApplyInput: Sendable {
    var base: [UUID: StarsValue]          // B：**從 serverRecord 解碼出來的 dataJSON**
    var candidates: [DatedStarEvent]
    var applied: AppliedStarEventSet      // A
    var decided: DecidedStarEventSet
    var register: DailyBonusRegister
    var epoch: String
    var retentionDays: UInt32             // 預設 120；§2.3 縮減時 90
    var now: Date
    var knownChildIds: Set<UUID>          // 本機有的小孩（含 PendingChildDeletions）
}

struct ApplyResult: Sendable {
    var values: [UUID: StarsValue]        // V
    var newlyApplied: [UUID: UInt32]      // id → firstSeenDay，寫進 A
    var register: DailyBonusRegister
    var clamped: [(child: UUID, lost: Int)]        // 夾到 0，寫 extDeletionLogJSON(kind: starsClamped)
    var needsConfirmation: [StarEvent]             // ep ≠ epoch（§4.6）
    var expired: [StarEvent]                       // 年齡 > 接受窗口
    var heldForMissingChild: [StarEvent]           // 小孩被刪除中，保留不套用
    var refusedAtCapacity: [StarEvent]             // A 到 8,000 上限
}

static func apply(_ input: ApplyInput) -> ApplyResult
```

實作要點：

1. **基準 B 一定來自 `serverRecord` 解碼出來的 dataJSON，永遠不從本機 store 取。**
   程式碼證據：`PointsService` 八處都把 `starsUpdatedAt = Date()`
   （:48、:68、:93、:127、:140、:161、:178、:197），所以本機星星時鐘一定比 canonical 新；
   `SnapshotMergeService.swift:678-680` 的
   `let starsWinner = rStarsClock > lStarsClock ? r : l` 因此**一定保留本機值**，
   而本機值早就含了 outbox 事件。拿它當基準 = 保證重複加。
   → 在 `apply` 的 doc comment 和 `ApplyInput.base` 的註解各寫一次這句話。
2. **過濾順序（決定性）：** 先去掉 `applied.contains(id)`、再去掉 `decided.decision(for: id) != nil`、
   再分出 `ep != epoch` 的（→ `needsConfirmation`）、再算年齡
   （`ExtDay.day(for: serverSeenAt)` 對 `ExtDay.day(for: now)`，窗口＝
   `AppliedStarEventSet.acceptanceWindowDays(retentionDays:)`，PR3 已有，`FamilyRecordExtras.swift:348`）、
   再去掉 `child ∉ knownChildIds`（→ `heldForMissingChild`，事件保留，不進 A）。
3. **一般事件：** 直接 `V[child].currentStars += dCur`、`totalStarsEarned += dTot`。
   加法可交換，所以不排序也不影響結果——**但實作仍然依 `(serverSeenAt, id)` 排序後再跑**，
   讓 `newlyApplied` 的順序、A 到上限時的取捨、以及 log 都是決定性的（性質測試要能重現）。
4. **bonusset：** 依 §2.3 的四步驟，在一般事件之後處理（順序無關，但固定下來好除錯）。
5. **夾到 0：** 全部加完之後，每個小孩各做一次
   `if V.currentStars < 0 { clamped.append((child, −V.currentStars)); V.currentStars = 0 }`，
   `totalStarsEarned` 同理。**`max(0, B + Σδ)` 和順序無關**，所以這個位置是對的
   （先加完再夾，不要邊加邊夾——邊加邊夾就變成順序相依，性質測試一定會抓到）。
6. **星星時鐘前推：** `V ≠ B` 的小孩
   `V.starsUpdatedAt = max(now, (B.starsUpdatedAt ?? .distantPast) + 1)`。
   這是讓 1.13／1.16 在最後寫入者勝時採用新值的關鍵。
7. **A 到上限（8,000）：** `AppliedStarEventSet.isAtCapacity` 為真時停止接受新事件
   （`refusedAtCapacity`），**不修剪窗口內的 id**（PR3 的 `prune` 只砍超過保留期的，行為正確）。

**顯示值（所有已啟用的 1.17 裝置，§4.3 第二段）：**

```swift
/// 本機 store／畫面應該顯示的值。和 apply 共用同一套過濾，但：
/// - base 是 canonical（這一輪讀到的 serverRecord）
/// - candidates 只有「自己的 outbox ∪ 自己 Apple ID 的成員記錄 starEventsJSON」
/// - 不寫 A、不寫 register（register 用 canonical 上的值算 bonusset 差額）
static func displayValues(
    canonical: [UUID: StarsValue],
    pending: [DatedStarEvent],
    applied: AppliedStarEventSet,
    decided: DecidedStarEventSet,
    register: DailyBonusRegister,
    epoch: String,
    now: Date
) -> [UUID: StarsValue]
```

呼叫時機：**每一輪同步結束時重算一次，只有值不同時才寫回本機 store**，
寫回用 canonical 的星星時鐘。例外：§4.8 判定「無法解釋的差異」的小孩**這一輪整個跳過**。

### 2.5 §4.8「無法解釋的本機星星差異」

```swift
struct UnexplainedStarDiff: Codable, Sendable, Equatable {
    var childId: UUID
    var firstSeenAt: Date
    var successfulReadsSince: Int       // 至少 2 輪
    var localValue: StarsValue
    var canonicalPlusPending: StarsValue
}

/// 純函式：這一輪是否要跳過這個小孩。
/// 條件（§4.8）：本機 starsUpdatedAt 比 canonical 新，**而且** 本機值 ≠ canonical + 自己的待套用事件。
static func isUnexplained(local: StarsValue, expected: StarsValue) -> Bool
/// 寬限期：30 分鐘 **而且** successfulReadsSince >= 2 → 出確認卡（卡片本體在 PR7）。
static func needsConfirmation(_ diff: UnexplainedStarDiff, now: Date) -> Bool
```

存放：`UnexplainedStars.<code>`（UserDefaults，§2.6 已列）。
PR4 只做偵測、記錄與「這一輪不覆蓋」，**卡片 UI 留給 PR7**；
PR4 期間先用 `print("[StarEvents] unexplained …")` 診斷。
F18（成員 Apple ID 上的 1.16 裝置）走同一條路，不另外寫程式。

---

## 3. `StarEventRecorder`（`@MainActor`）

新檔 `KidHabitTracker/Services/FamilyCloud/StarEventRecorder.swift`。

### 3.1 唯一的守門：一個 nil 檢查

```swift
@MainActor
@Observable
final class StarEventRecorder {

    static let shared = StarEventRecorder()

    /// nil ＝ **未啟用**。開關關閉、還沒 priming、角色是 .legacy／.halted*／.waiting*、
    /// 或成員還沒完成 §6 檢視時，一律是 nil。
    private(set) var session: Session?

    struct Session: Sendable, Equatable {
        var code: String
        var epoch: String
        var by: String            // memberId，建立者是 "creator"
    }

    /// 最近一次寫入失敗（畫面拿去顯示）。成功時清成 nil。
    private(set) var lastFailure: String?

    enum Outcome { case notRecording, recorded, failed }

    /// **第一行就 return 是整個 PR 的行為保證**：開關關閉時，
    /// 這個函式不建事件、不叫 Date()、不算 SHA-1、不碰檔案系統，
    /// 只有一次 optional 檢查。`make` 是 closure 而不是參數，就是為了這件事。
    @discardableResult
    func record(_ make: (Session) -> StarEvent) -> Outcome {
        guard let session else { return .notRecording }     // ← 鐵則
        let event = clampAt(make(session))                  // at 夾到 now + 1 天
        do {
            try outbox.appendPending(event, code: session.code)   // 同步寫入 + fsync
            pendingThisTransaction.append(event.id)
            lastFailure = nil
            return .recorded
        } catch {
            lastFailure = String(localized: "星星紀錄寫入失敗，這次變更沒有生效，請再試一次。")
            return .failed
        }
    }
}
```

`Outcome` 的判讀：**`.notRecording` 和 `.recorded` 都要繼續改星星，只有 `.failed` 要中止。**
所以每個變動點寫成：

```swift
guard StarEventRecorder.shared.record({ … }) != .failed else { return … }
```

### 3.2 session 怎麼來（**最容易造成星星遺失的地方**）

session 由 `CloudKitSyncService.performSync` 在算出 `effectiveOn` 與 `FamilySyncRoute` 之後設定：

```
 route == .creator  且 extEpoch 存在                       → session = (code, epoch, "creator")
 route == .member   且 activation 存在且 epoch == extEpoch  → session = (code, epoch, memberId)
 其餘（.legacy / .halted* / .waiting*）                      → session = nil
```

**問題：冷啟動到第一輪同步之間有一段空窗。** App 剛開，還沒跑過 `performSync`，
`session == nil`；家長這時核准 5 個任務 → 不記事件 → 第一輪同步的重算
（`V = canonical + Σ事件`，事件是空的）把那 5 次加星整個抹掉。這是 F2 的最大來源。

**解法（PR4 必做）：**
1. session 的內容同時寫進 `MemberSyncState.<code>`（UserDefaults，§2.6 已列）：
   `{ epoch, generation, by, role, activated }`。
2. `KidHabitTrackerApp` 啟動時（在任何 View 能改星星之前）先
   `StarEventRecorder.shared.prime(from: MemberSyncState.load(code:))`，
   **不等網路、不碰 CloudKit**。UserDefaults 是同步的，不會增加啟動延遲。
3. 每一輪 `performSync` 再用伺服器的真值覆寫（可能從啟用變成未啟用，例如 kill switch）。
4. priming 用的是「上一輪看到的 epoch」。若這一輪發現 epoch 變了（換世代，§6.5），
   `performSync` **先清空 outbox 再換 session**，舊世代的事件不會被誤送。

**安全網：** 就算 priming 失手，§4.8 會擋住——重算前比對
「本機 starsUpdatedAt 比 canonical 新且本機值 ≠ canonical + 待套用事件」，
成立就**這一輪不覆蓋這個小孩**，寬限期後出卡片。所以失效方向是「家長要確認」而不是「星星靜默消失」。
但 priming 沒做好會讓這張卡片天天跳，等於功能不可用。

**啟用與換世代清空 outbox（§4.2）：** `StarEventRecorder.activate(session:clearingOutbox: true)`，
時機是成員完成 §6.2 第 4 步（PR5）與 §6.5 換世代。PR4 提供 API 與測試，呼叫點在 PR5。

### 3.3 逐點接線（12 處）

原則：**先記錄、後變動**。每個函式把 δ 先算出來，記錄成功（或未啟用）才動 model。

#### (1) `PointsService.awardPoints`（:25-49）→ 回傳值改 `@discardableResult -> Bool`

```swift
@MainActor
@discardableResult
static func awardPoints(for instance: TaskInstance, child: UserProfile, partial: Bool = false) -> Bool {
    guard instance.pointsAwarded == 0 else { return true }      // 已發過＝視為成功
    let basePoints = instance.maxPoints
    let bonus = streakBonus(for: child.streakRecord?.effectiveStreak ?? 0)
    let total = partial ? max(1, basePoints / 2) : basePoints + bonus

    let src: String
    if let assignmentId = instance.assignment?.id {
        src = "asg:\(assignmentId.uuidString):\(StarEventLedger.dayKey(instance.date)):award"
    } else {
        src = "asgx:\(instance.id.uuidString):award"            // §2.2 的退路
    }
    guard StarEventRecorder.shared.record({ s in
        StarEventLedger.general(src: src, child: child.id, dCur: total, dTot: total, session: s)
    }) != .failed else { return false }

    instance.pointsAwarded = total
    …（:43-48 原樣）…
    return true
}
```
`@discardableResult` 讓 `ApprovalQueueView.swift:239`、`:298` 與
`StreakExpiryTests.swift:98`、`PartialCompletionTests.swift:106` **一個字都不用改**就能編譯；
但 `ApprovalQueueView` 應該改成看回傳值（見 (11)）。

#### (2) `redeemReward`（:54-71）
`guard child.currentStars >= reward.cost`（:59）與 `activeRedemptionChildIDs`（:60）兩道守門照舊；
**在 `RewardRedemption(reward:redeemedBy:)` 之前**插 recorder（用 `let id = UUID()` 先決定 redemption id，
再把 id 傳進 `RewardRedemption`，這樣 src 和實體 id 一致）。
失敗回 `nil`，`RewardShopView.redeemSelected()`（:555）先看 `lastFailure` 再決定文案，
不要顯示成「星星不夠」。

#### (3) `checkDailyBonus`（:77-99）
在 `child.currentStars += bonus`（:90）之前記 `bonusset`，`amount` ＝「這次操作之後當天的金額」。
要從 `streak.lastDailyBonusAmount` 推目前值，**不要假設當天是 0**——
退回再核准的路徑可能已經有值。失敗回 0 並設 `lastFailure`。

#### (4)(5) `revokeOrAdjustTodayBonus`（:108-145）兩個分支
- 關閉分支（:122-131）：記 `bonusset`，`amount = 0`。
- 調整分支（:132-144）：記 `bonusset`，`amount = newAmount`。
兩邊都在 `child.currentStars = …` 之前記。
**注意 :124／:125／:137／:138 的 `max(0, …)` clamp 不影響事件**——事件送的是「當天最終金額」，
不是 δ，建立者端自己算差額。這正是規格用暫存器取代 δ 的價值。

#### (6) `applyPenalty`（:155-163）
δ 必須是 **`actual`（:157 已 clamp 過的值）**，不是呼叫端傳進來的 `stars`。
`guard actual > 0`（:158）之後、`child.currentStars -= actual`（:159）之前記錄。

#### (7) `redeemPenalty`（:172-184）
δ ＝ `giveBack`（:174 已 clamp）。`guard record.statusEnum == .active`（:173）之後記錄。
`giveBack == 0` 時**不記事件**（沒有星星變動），但 `record.statusEnum = .redeemed`（:181）照舊——
那是資料變更，走 dataJSON 合併，不走事件。

#### (8) `revokePenalty`（:192-202）
δ ＝ `refund`（`record.remainingStars`）。`refund == 0` 時不記事件。

#### (9) `RewardManagementView.handleRedemption`（:145-171，變動點 :159）
`redemption.status = .denied`（:157）**之後、`child.currentStars += …`（:159）之前**記
`rdm:<id>:refund`。失敗時把 `redemption.status` 改回 `.requested` 並不呼叫 `modelContext.save()`。

#### (10) `SettingsView` 全勤 Toggle／Stepper（:1116、:1123、:1153）
這三處都是 for 迴圈，**每個小孩各一筆事件**。迴圈中任何一個小孩記錄失敗：
不呼叫 `try? modelContext.save()`，Toggle／Stepper 的值回捲
（`family.dailyCompletionBonusEnabled = !newValue`），顯示 `lastFailure`。

#### (11) `ApprovalQueueView.approveTask`（:211）／`partialApproveTask`（:292）
```swift
let previousStatus = task.status   // :213 的 guard 之後先存（.submitted 或 .rejected）
task.status = .approved            // :214
…
} else if let child = task.assignment?.assignedTo {
    guard PointsService.awardPoints(for: task, child: child) else {
        task.status = previousStatus      // 回捲，不 save
        return
    }
    …
}
```

#### (12) `AgreementSheetView.record()`（:408）／`revoke(id:)`（:514）
`record()` 的 `actual == 0` 時本來就不建補救任務；recorder 失敗時
**在 `modelContext.insert(record)` 之前 return**，不留半套資料。

### 3.4 兩階段提交（規格 §4.2 的補強，要 Austin 點頭）

§4.2 只規範了一個方向：「outbox 寫入失敗就不改星星」。反方向沒規範：
**outbox 寫成功、`modelContext.save()` 失敗**（磁碟滿、SwiftData 約束衝突、使用者回捲）。
這時事件會被發布出去，建立者照樣加星，但這台裝置的動作其實沒發生 → 幽靈加星。

設計：

```
 outbox 檔案裡每筆事件帶一個狀態： "p"（pending）或 "c"（committed）

 1. record()          → 寫入 st="p"，fsync             ← 失敗就不改星星
 2. PointsService 改 model
 3. View 呼叫 try modelContext.save()
    成功 → StarEventRecorder.shared.commit()   （把這次交易的 id 全改成 "c"，fsync）
    失敗 → StarEventRecorder.shared.discard()  （把這次交易的 id 移除，fsync）
 4. 只有 st == "c" 的事件才會被送去成員記錄、才會進重算
 5. 下次啟動時還留著的 "p"：直接丟掉並記一筆 log
    （代表上次在第 2、3 步之間被殺掉——model 也沒存檔，兩邊都沒發生，一致）
```

代價是每次星星變動兩次 fsync。星星變動是人為頻率（每分鐘個位數），
小檔（< 1 MB）的 fsync 在 iOS NVMe 上是毫秒等級，**PR4 要實測並把數字寫進 PR 說明**；
若量到 > 20 ms 就退回單階段（只保留規格明訂的那個方向）並在規格記已知取捨。

---

## 4. `StarEventOutbox`（同步寫入 ＋ fsync）

新檔 `KidHabitTracker/Services/FamilyCloud/StarEventOutbox.swift`。值型別，`Sendable`，目錄可注入（測試用）。

### 4.1 位置與格式

```
 Application Support/SyncOutbox/<code>.json
 {
   "v": 1,
   "code": "ABC123",
   "epoch": "…",
   "events":  [ { "id": …, "src": …, "st": "c", … }, … ],
   "expired": [ … ]
 }
```
和 §2.6 的表格一致。`TravelShareStateStore`
（`KidHabitTracker/Services/TravelShare/TravelShareState.swift:144-165`）
已經是同一個模式（Application Support 下一個子目錄、每個家庭一個 json），**直接照抄結構**。

### 4.2 為什麼一定要 fsync（不是 `Data.write(options: .atomic)` 就好）

`Data.write(options: .atomic)` 只保證「不會讀到半個檔」：它寫暫存檔再 `rename`。
它**不呼叫 `fsync`**，所以在 iOS 上有兩個真實的失效：

1. **App 被殺（jetsam／使用者上滑）**：page cache 的內容通常還是會被核心刷出去，
   這個情況 `.atomic` 夠用。
2. **斷電／核心 panic**：`rename` 的目錄項目和檔案內容都可能沒落地。
   結果是「SwiftData 的星星存下去了（SQLite 自己有 WAL＋fsync），outbox 沒有」
   —— **星星改了、事件沒了**，下一輪重算把星星抹掉。這正是 §4.2「原子性」要防的事，也是 F2 的核心。

所以寫入序列必須是：

```swift
func writeAtomically(_ data: Data, to url: URL) throws {
    let tmp = url.appendingPathExtension("tmp")
    try data.write(to: tmp)
    // 1. 檔案內容落地
    let fd = open(tmp.path, O_RDONLY)
    guard fd >= 0 else { throw OutboxError.openFailed }
    defer { close(fd) }
    guard fsync(fd) == 0 else { throw OutboxError.fsyncFailed }
    // 2. 換名
    guard rename(tmp.path, url.path) == 0 else { throw OutboxError.renameFailed }
    // 3. 目錄項目也要落地，否則 rename 本身可能沒落地
    let dfd = open(url.deletingLastPathComponent().path, O_RDONLY)
    guard dfd >= 0 else { throw OutboxError.openFailed }
    defer { close(dfd) }
    guard fsync(dfd) == 0 else { throw OutboxError.fsyncFailed }
}
```

**資料保護等級。** 預設是 `.completeUntilFirstUserAuthentication`，這對「背景重新整理時寫入」
是安全的（裝置重開機後沒解鎖過才會失敗）。**但要明確設定，不要靠預設**：

```swift
try FileManager.default.setAttributes(
    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
    ofItemAtPath: directory.path)
```

如果哪天有人設成 `.complete`，鎖定狀態下的寫入會丟 `NSFileWriteNoPermissionError`，
recorder 回 `.failed`，星星就改不了——**會被使用者當成 bug，但其實是正確的失效方向**。

### 4.3 失敗處理

| 情況 | 行為 |
|---|---|
| 目錄不存在 | 先 `createDirectory(withIntermediateDirectories:)` 再重試一次；仍失敗才回 `.failed` |
| 磁碟滿（`ENOSPC`）／`fsync` 失敗 | `.failed` → 星星不變 → 顯示「星星紀錄寫入失敗，這次變更沒有生效，請再試一次。」 |
| 檔案損毀（解不開） | **不清空**。改名成 `<code>.json.corrupt-<timestamp>` 留證，起一個新檔，`lastFailure` 設成「有 N 筆星星變動可能遺失」讓 §4.8 的比對去補 |
| 事件數超過上限（建議 5,000 筆 ≈ 750 KB） | **拒絕新事件（`.failed`）**，不丟舊事件。丟舊事件＝星星遺失；拒絕新事件＝使用者看得到、可以求救 |
| 事件超過 90 天 | 移出 `events`、寫進同檔的 `expired`，設定頁提示「有 N 筆星星變動沒能傳回」（§4.4 I5） |

**絕對不做的事：** 任何「解不開就從頭來」「滿了就砍最舊的」的邏輯。
outbox 的每一筆都是家長或小孩真的做過的動作，靜默丟掉就是 F2。

---

## 5. §11.2 性質測試：`StarSimulator`

新檔 `KidHabitTrackerTests/FamilyCloud/StarSimulator.swift` ＋ `StarSimulatorTests.swift`。
**不是 `@MainActor`**：模擬器只用 `StarEventLedger`（純函式）與 `StarEventOutbox`（注入暫存目錄），
不碰 `StarEventRecorder`，這樣 2,000 個序列不會被主執行緒序列化。

### 5.1 世界模型

```
  SimWorld
   ├─ server: SimServer            // family-<code>：dataJSON 的星星群組 + ext*（A、decided、register、epoch）
   │            條件寫入靠 changeTag；衝突時回 serverRecordChanged
   ├─ appleIDs: [SimAppleID]
   │    └─ devices: [SimDevice]    // 同一個 Apple ID 的裝置共用 mirroredStars（模擬私有庫鏡射）
   │         kind: .v117Creator | .v117Member | .v116
   │         outbox: [StarEvent]   // 每台各自一份
   └─ truth: [TruthEntry]          // 標準答案
```

- 建立者 Apple ID：2 台 1.17 ＋ 可選 1 台 1.16。
- 成員 Apple ID：2 到 3 個，每個 1 到 2 台，可選 1 台 1.16。
- **亂數：** 自己寫一個 `SplitMix64`（seed 可重現），**不用 `SystemRandomNumberGenerator`**。
  失敗時印出 seed 與整串 step，可以單獨重跑。

### 5.2 動作與標準答案

```swift
enum SimAction {
    case approveTask(device: Int, child: Int, assignment: Int, day: Int, partial: Bool)
    case rejectThenReapprove(device: Int, …)            // ApprovalQueueView.swift:213 的路徑
    case approveMakeup(device: Int, penalty: Int)
    case redeem(device: Int, child: Int, cost: Int)
    case denyRedemption(device: Int, redemption: Int)
    case applyPenalty(device: Int, child: Int, stars: Int)
    case revokePenalty(device: Int, penalty: Int)
    case toggleDailyBonus(device: Int, on: Bool)
    case setDailyBonusAmount(device: Int, amount: Int)  // Stepper 3→4→3→4
    case sync(device: Int)
    case conflictingWrite(deviceA: Int, deviceB: Int)   // 條件寫入衝突
    case killAfterWriteBeforeLocal(device: Int)         // 寫入成功、改本機之前被殺
    case replayOldMemberRecord(member: Int)
    case legacyOverwrite(device: Int)                   // 1.16 最後寫入者勝
    case legacyRecreateRecord(device: Int)              // 1.16 新建記錄 → ext* 全失
    case flipSwitch(on: Bool)                           // generation + 1
    case appConfigUnreadable(device: Int)
    case deleteChild(device: Int, child: Int)
    case restoreChild(device: Int, child: Int)
    case parentDecision(event: Int, apply: Bool)        // 確認卡［套用］／［略過］
    case crossTimezoneApprove(device: Int, …)           // F19
}

/// 標準答案：**這個動作在 1.16 單機上會讓本機星星變多少**，不是事件 id。
struct TruthEntry {
    var seq: Int
    var child: UUID
    var dCur: Int
    var dTot: Int
    var expectation: Expectation
}

enum Expectation {
    case shouldApply
    case exceptClampedToZero
    case exceptLegacyOverwrite          // 有卡片（§4.7）
    case exceptParentSkipped
    case exceptOldGeneration            // ep ≠ extEpoch
    case exceptSameIdDifferentDelta     // 以第一個套用者為準
    case exceptCrossTimezone            // F19
}
```

每個動作產生標準答案時，δ **用 1.16 的公式算**（`streakBonus`、`max(1, base/2)`、
`min(stars, currentStars)` 的 clamp…），而且是在**那台裝置當下的本機值**上算——
這樣「同一個 src、兩台 δ 不同」自然會出現，不用刻意製造。

### 5.3 不變式（§11.2 的 a 到 e）

```
 (a) canonical.currentStars[child] == 初始值 + Σ{ shouldApply 的 dCur }
     扣掉明確列出的例外；totalStarsEarned 同理
 (b) 每個動作的結局 ∈ { 已生效, 某個 Expectation 例外且有對應提示／卡片 }
 (c) applyLog 裡沒有任何 eventId 出現兩次        ← 直接檢查 ApplyResult.newlyApplied
 (d) 每台已啟用的 1.17 裝置顯示值 == displayValues(canonical, 它自己的 pending)
     或 isUnexplained(...) == true 且有記錄
 (e) 「乾淨序列」（沒有 1.16、沒有 generation 變動、沒有例外動作）→ (a) 不允許任何例外
```

(e) 是最有價值的一條：它讓「開關打開、全部都是 1.17」這個目標狀態變成**零容忍**。
建議 2,000 個序列裡固定分配 30% 是乾淨序列。

### 5.4 規模與 CI 時間

- 2,000 序列 × 50-200 步，種子固定。
- **先量時間**：`StarEventLedger.apply` 是純函式，單次應該在微秒等級；
  真正的成本是 JSON 編解碼。若整包超過 60 秒，就把預設跑 200 序列、
  完整 2,000 掛在環境變數 `STAR_PROPERTY_FULL=1`（本機與上架前跑），並在 PR 說明寫明。

---

## 6. 風險清單

### 6.1 最容易造成「星星重複加」的三個地方

1. **重算基準誤用本機值（§4.3）。** 這是「預設會犯」的錯：`PointsService` 八處都把
   `starsUpdatedAt = Date()`（:48、:68、:93、:127、:140、:161、:178、:197），
   `SnapshotMergeService.swift:678-680` 的
   `let starsWinner = rStarsClock > lStarsClock ? r : l` 因此**一定保留本機值**，
   而本機值早就含了 outbox 事件。任何「`mergeRemote` 之後才取基準」的寫法都是重複加。
   → 防線：`ApplyInput.base` 只接受「從 `serverRecord` 解碼、還沒合併」的值；
   用一個只能由 `FamilyRecordDTO` 建構的 `struct ServerBaseline` 在型別層面擋住，不要只靠註解。
2. **`adj:`／`restore:`／`import:`／`bonusset` 四種隨機 id 事件沒有冪等性。**
   其餘六種都是 UUIDv5(來源實體 id)，重複呼叫得到同一個 id、被 A 擋掉；
   這四種每次呼叫都是新 id。任何重試、任何「使用者連點兩次確認卡」、
   任何「recorder 寫失敗後又寫成功」都會產生第二筆並加兩次。
   → 防線：(a) 確認卡按鈕按下後立刻 disable，並把產生的 id 記進本機「已處理」清單；
   (b) `record()` 失敗時**絕不自動重試**，一律讓使用者重新操作
   （重新操作會走 §3.4 的 pending／commit，不會留下半筆）。
3. **全勤暫存器的亂序重放，加上 PR3 的 `Slot` 少了 `at` 欄位。**
   `FamilyRecordExtras.swift:427-439` 的 `Slot` 只有 `{amount, opId}`。
   後到的舊 `bonusset`（成員記錄被重放，或某台離線很久才上傳）若直接算
   `δ = amount − register.amount`，會把已經撤銷的全勤再加回去。
   → 防線：`Slot` 加 `at`，套用前比對「這一格已經被更新的操作決定過就視為過時、δ = 0」，
   而且**輸家的 id 一樣要進 A**（否則它永遠留在成員 outbox，違反 I5）。

### 6.2 最容易造成「星星遺失」的三個地方

1. **冷啟動到第一輪 `performSync` 之間 recorder 沒 priming。**
   這段空窗的加星完全沒有事件，下一輪重算 `V = canonical + Σ事件` 直接抹掉。
   離線開 App 更嚴重（第一輪同步可能永遠不來）。
   → 防線：§3.2 的 UserDefaults priming 必做；§4.8 是安全網（變成確認卡而不是靜默消失）。
2. **名目 δ ≠ 實際 δ（五處 clamp）。**
   `PointsService.swift:124`、`:125`、`:137`、`:138` 的 `max(0, …)`，
   與 `:157` 的 `actual = min(stars, max(0, currentStars))`。
   如果 recorder 記的是呼叫端傳進來的 `stars`／`diff` 而不是實際生效的值，
   建立者端會扣掉比本機多的星星，小孩直接少星。
   → 防線：每個變動點的事件 δ **一律取函式的回傳值或函式內算出的實際值**；
   單元測試對每一處都驗一次「本機變動量 == 事件 δ」。
3. **outbox 的持久性缺口。** 三個具體破口：
   (a) `Data.write(.atomic)` 沒有 fsync，斷電時 SwiftData 存下去了、outbox 沒有；
   (b) 容量上限若實作成「砍最舊的」就是直接丟事件；
   (c) 檔案保護等級若設成 `.complete`，背景重新整理時寫不進去。
   → 防線：§4.2 的三段 fsync（內容、rename、目錄）、上限改成拒絕新事件、
   明確設 `.completeUntilFirstUserAuthentication`。

### 6.3 既有測試會被 `@MainActor` 影響的範圍

**結論：影響比規格預期的小，五個相關測試檔全部已經是 `@MainActor final class`，不用改一個字。**

| 測試檔 | 呼叫 `PointsService` 的地方 | 目前標註 | 加 `@MainActor` 後 |
|---|---|---|---|
| `StreakScheduleTests.swift` | :90、:99、:120、:140、:157、:173、:193、:201、:214-216 | `@MainActor final class`（:8-9） | 不用改 |
| `StreakExpiryTests.swift` | :98（`awardPoints`） | `@MainActor`（:6-7） | 不用改；`awardPoints` 加 `@discardableResult` 後仍是合法的 statement |
| `MakeupClampTests.swift` | :46、:59、:75 | `@MainActor`（:7-8） | 不用改 |
| `PartialCompletionTests.swift` | :87、:92、:96、:106 | `@MainActor`（:7-8） | 不用改 |
| `PenaltyServiceTests.swift` | :44、:53、:63、:81-:105、:118-:193 | `@MainActor`（:9-10） | 不用改 |

其他要一起確認的點：

1. **五個 View 不用加標註。** SwiftUI 的 `View` 協定本身帶 `@MainActor @preconcurrency`，
   conform 的 struct 會整個被推論成 `@MainActor`。證據：`ApprovalQueueView.swift:291`
   已經在 `private func approveTask` 裡呼叫 `@MainActor` 的
   `CloudKitSyncService.shared.sync(...)`（`CloudKitSyncService.swift:47-48` 是
   `@Observable @MainActor final class`），現在就編得過。
2. **`nonisolated(unsafe) private static var activeRedemptionChildIDs`（`PointsService.swift:9`）
   可以改成普通的 `private static var`**，`:6-8` 的註解要跟著改寫
   （「All callers run on the main actor」→「型別本身是 @MainActor」）。
   這是順手清理，**不是必要**；要做就在 PR 說明單列一行。
3. **沒有任何原始碼比對測試讀 `PointsService.swift` 或那五個 View。**
   會讀原始碼的測試是 `SyncSafetyReviewTests`、`MergeSemanticsTests`、`FamilyLifecycleTests`、
   `FamilyMembershipTests`、`TravelShare/TravelShareSafetyTests`、
   `FamilyCloud/FamilyCloudGatewayTests`；它們讀的是 `KidHabitTrackerApp.swift`、
   `CloudKitSyncService.swift`、`SnapshotMergeService.swift`、`SettingsView.swift`、
   `ProfilePickerView.swift`、`FamilyDeletedView.swift`、`DashboardView.swift`、
   `DiaryExportView.swift`、`PendingChildDeletionCard.swift`、`DeleteWholeFamilySheet.swift`、
   `TravelMemoryView.swift`。
   **但 `SettingsView.swift` 在名單上**（`SyncSafetyReviewTests.swift:451`、`:491`；
   `FamilyLifecycleTests.swift:145`、`:150`、`:364`、`:443`；
   `FamilyMembershipTests` 的 `settingsSource()`）——PR4 要改 `SettingsView` 的三個全勤呼叫點，
   **改之前先逐條確認那些斷言抓的字串不在那一段**（初步看它們抓的是同步說明文案與刪除流程，不重疊）。
4. **非測試端的其他呼叫點：零。** 全庫 grep `PointsService.` 只命中五個 View 與五個測試檔
   （`StreakRecord.swift:36`、`RewardShopView.swift:86`、`:101` 只是註解）。
   沒有背景執行緒、沒有 `Task.detached`、沒有 notification handler 呼叫它。
5. **新的 `@MainActor` 型別只有 `StarEventRecorder` 一個。**
   `StarEventLedger`、`StarEventOutbox`、`StarEvent`、`UnexplainedStarDiff` 全部
   `nonisolated` ＋ `Sendable`，性質測試才不會被主執行緒卡住。

---

## 7. 要 Austin 拍板的四件事（規格增補）

1. **`DailyBonusRegister.Slot` 加 `at: Date?`**（§2.3）。不加就做不到亂序保護。
2. **兩階段提交（pending／committed）**（§3.4）。超出 §4.2 的字面要求，代價是每次變動兩次 fsync。
3. **`assignment == nil` 時改用 `asgx:<instanceId>:award`**（§2.2）。規格沒有這條退路。
4. **outbox 滿了拒絕新變動**（§4.3 表格）。使用者會看到「暫時不能加星」，
   但替代方案是靜默丟事件。

另外建議把 §1.3 的行號更正（`RewardShopView` 差 43／133 行、`SettingsView` 差 10 行、
`AgreementSheetView` 差 3 行、`ApprovalQueueView` 補救那一段差 2 到 4 行）寫回
`SYNC_1.17_SPEC.md` 的附錄 A 與 §4.2，並補上 §1.4 的澄清（扣星上限不是星星變動點）。
