<!-- 1.17.3 同步另案二（設計：P2-1 兄弟裝置離開只摘代號、§6 啟用開視窗、永無結局事件 3a/3b/3c、.suspend 輪流讀與記憶（Opus 唯讀分析，指揮官審定採用））。由 agent 在 2026-10-31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中的 scratchpad 路徑不在 repo 內。行號以各文件標示的 commit 為準。 -->

<!-- 點點任務同步後續第二案設計（P2-1 根本修法、§6 啟用寫入開上傳視窗、永無結局事件的預算 H4-4、.suspend 長期成立）。Opus 唯讀分析，2026-10-31，給之後的實作 agent 照做。 -->

# 點點任務同步後續第二案設計：兄弟裝置離開、§6 上傳視窗、永無結局事件、`.suspend`

> 唯讀分析的產物。基準 commit **e981ca1**（main，含 PR #9、#10），行號都以它為準。
> 路徑縮寫同前一案：`FC/`＝`KidHabitTracker/Services/FamilyCloud/`；`SVC`＝`KidHabitTracker/Services/CloudKitSyncService.swift`；
> `KTT/`＝`KidHabitTrackerTests/FamilyCloud/`；「規格」＝`SYNC_1.17_SPEC.md`；「前一案」＝`docs/1.17.2/DESIGN_sync_followups.md`；
> 「審查」＝`docs/1.17.2/REVIEW_1.17.2_opus.md`；「A 報告」＝`docs/1.17.2/IMPL_REPORT_1.17.2_A.md`。
> 寫作時沒有改任何檔、沒有跑 xcodebuild 或測試；所有「現況會紅」都是讀程式推出來的，實作者要先寫測試確認真的紅。

## 0. 結論

| # | 建議方案 | 主要風險 |
|---|---|---|
| 1　P2-1 | 「離開／只清除這台」改成**兄弟感知**：記錄上 `activation.reviewedByDevice` 還有別台代號時，只用條件寫入摘掉自己的代號、清掉 dataJSON／contentHash，**不清事件、不改 state、不刪記錄、不排刪除**；只有最後一台才照現行告別寫入＋刪除。離線時佇列記成「摘代號」而不是「刪除」；這台又加入同一個家庭時，佇列不動它、成員路線寫入成功時撤掉。 | 兄弟裝置沒走離開就消失（重置、刪 App、Keychain 換值）時代號會殘留，最後一台離開只留下一筆清掉 dataJSON 的孤兒（F14 降到 idle 孤兒等級）；舊版（1.17.0–1.17.2）裝置離開照舊整筆刪除，P2-1 在那條路上仍在；隱私頁要改一句（新字串）。 |
| 2　P3-1 | §6 啟用寫入也開上傳視窗；`dropped` 改用「寫上去的 ∪ 這台 outbox」重算出的**完整** activationEvents 來扣（＝只刪規則捨棄的），和視窗無關；帶捨棄標記的舊世代扣星（含配對）強制帶上；⑥ 的顯示重算改用同一份完整集合；§6 本身不記 upAt。 | `dropped` 算錯就是 F2（沒送出的被當成捨棄刪掉）；漏了強制帶上，延後的扣星會以「沒標記的舊世代扣星」送出，建立者改成上卡等確認（語意改變）。 |
| 3　H4-4 | 三件：(3a) 建立者把「指向**已永久刪除**小孩」的 held 成員事件以 `skipped` 寫進 extDecidedStarEvents 結案——永久＝合併後快照沒有、不 parked、不在延遲清單、沒有刪除紀錄、不在記錄上的 extStarsWritten、這一輪沒有成員快照帶著他、profile 墓碑已滿 90 天；(3b) 成員上傳視窗替新事件保留 32 KB（記錄上已有的照樣全帶）；(3c) 新版成員不把這種結案算進「家長略過了 N 筆」。malformed、沒人處理的舊世代確認卡不自動結案（由 3b 兜住）；建立者判 expired 在 1.17.2 之後不是永久狀態，不處理。 | 3a 是不可逆的略過：小孩在刪除 90 天後才被成員［保留］或因編輯而復活時，那段期間的星星不會回來（F2）；3a 只有新版建立者會做，舊版建立者只能靠 3b；3b 讓記錄最多長到整筆 900 KB。 |
| 4　`.suspend` | 三件：(4a) 待讀清單改成依「這台上次嘗試讀取的時間」輪流（本機），active ≤ 40 位兩輪內讀遍——同時修掉 M12 之後「記錄常更新的成員永遠排不進前 20」的餓死；(4b) 建立者本機記住每位 active 成員最近一次讀到時記錄上的 id，這一輪沒讀到的成員用記憶當保留集合；(4c) 從沒讀到過、而且連續 30 天讀不到的成員不再擋修剪（診斷 `pins=lapsed`）。全部是建立者本機狀態。 | 記憶有空窗（上次讀到之後才寫上、同一個 id 又剛好從別處被套用、接著那筆記錄連續 120 天讀不到）仍會重複套用；判斷寫成「沒讀到也照樣 keep 空集合」就是 X1 回來（F1）。 |

**建議分組**：實作者 A＝成員端（1 → 2 → 3b → 3c），實作者 B＝建立者端（3a → 4）。兩人不碰同一個產品檔的同一段（第 6 節逐段劃分）。合併順序 A 先、B 後。
**這一案不加任何線上欄位**：成員記錄、family-<code>、名單 JSON、AppConfig、`FamilySnapshotData` 全部不動；新增的只有本機狀態（刪除佇列項目多一個 optional key、建立者 `<code>.creator.json` 多一個 optional 區塊）。

### 假設（讀程式推不出確定答案的部分）

1. 每台裝置的 `syncDeviceId`（Keychain，`SVC:441-458`）在 App 重裝、「只清除這台」之後不變，所以同一台清除後再用同一個代碼加入，代號和之前相同。Keychain 換值（換機還原等）時舊代號會變成沒人用的代號（第 1 節殘留）。
2. 「離開家庭」與「只清除這台」都是**單一裝置**的動作（`Views/Parent/SettingsView.swift:1359-1363` 的註解與 `performDeviceClear`）；產品裡沒有「這個 Apple ID 的所有裝置一起離開」。被建立者移出（removed）與整個家庭被刪除，則是整個 Apple ID 的事，每台都會自己走到刪除。
3. 建立者判斷「永久刪除」只能用它手上看得到的：合併後快照與墓碑、vault、刪除紀錄、延遲清單、extStarsWritten、這一輪讀到的成員快照。成員裝置上還沒按的兩段式刪除卡（`PendingChildDeletions`）建立者看不到——成員匯出時排除了那個小孩。
4. TimeTravel 骨架的時間推移沿用前一案（把存著的時間往回推，`KTT/TimeTravelHarness.swift:9-20`）。前一案刻意沒推的墓碑、刪除紀錄、vault 時間，第 3 節要針對單一小孩補（G14）。
5. 數字沿用 A 報告實測：每筆事件 273–298 B；骨架裡 memberId 短，約 250 B、一窗 2,047 筆。視窗常數在 `FC/MemberRecordStore.swift:830-840`。

---
## 1. P2-1 根本修法：兄弟裝置離開時不要毀掉共用記錄

### (a) 問題重述與位置

同一個 Apple ID 的兩台成員裝置（B1、B2）共用一筆成員記錄（記錄名以 userRecordName 命名，規格 §2.4）。B2「離開／只清除這台」走 §3.5：

| 環節 | 位置 | 行為 |
|---|---|---|
| 入口 | `Views/Parent/SettingsView.swift:1382-1400`（`armDeferredDeviceWipe` 成員分支） | `prepare`（先同步一輪）→ 有沒送出的要家長確認 → `departure.retire()` → `DeviceLocalWipe.armClearingLocalState()`（會清掉 familyCode） |
| 建立 departure | `SVC:1119-1121`（`makeDeparture`） | 只傳 `code`、`gateway`：outbox 用 `.default()`，**也不知道這台的代號** |
| departure | `FC/MemberDeparture.swift:124-142` | `retireMine(reason: .leaving)`，之後清本機同步狀態（`:163-196`） |
| 告別寫入 | `FC/MemberRecordStore.swift:1068-1077` | state＝left，清 dataJSON、contentHash、**starEventsJSON**；`activation`、`discardedJSON`、`label`、`epoch` 原樣留著——`memberFields` 不寫 nil 欄位（`FamilyCloudTypes.swift:139-142`、`FamilyCloudGateway.swift:293-295`） |
| 刪除 | `FC/MemberRecordStore.swift:1079-1089` | 刪共用記錄；失敗（離線）把**記錄名**放進 `PendingMemberRecordCleanup` |
| 找不到自己 | `FC/MemberRecordStore.swift:1098-1111` | `.undecided` 也把預設記錄名放進佇列 |
| 佇列清理 | `FC/MemberRecordStore.swift:1116-1133`；呼叫點 `SVC:639`、`SVC:2574-2580`、`App/KidHabitTrackerApp.swift:48`、`:463` | 只看記錄名，**一律刪除**，不看記錄現在是誰在用 |
| B1 回來 | `SVC:1395-1440` | `.absent` ⇒ `existing == nil` ⇒ activation nil ⇒ §6 `.firstTime`（`FC/MemberActivationFlow.swift:168-174`）；`.mine(left)` ⇒ activation 還有 B1 代號，照常走 ⑥ 把它寫回 active |
| upAt 規則 | `SVC:2183-2194`（P1-1 已擋 left）、`FC/MemberOutboxNotices.swift:53-69` | `existing == nil` 或 state 不是 active／idle 時不做 |
| §6 帶回事件 | `FC/MemberActivationFlow.swift:238-256`（`activationEvents`）、`:760-766`、`:857-860` | outbox 的目前世代事件只要不在 A／已決定就寫上記錄 |
| 建立者保留集合 | `FC/CreatorEventPins.swift:58-60` | missing 照樣 `.keep`——記錄不在就沒有東西可保留，A 照天數修剪（`FC/CreatorPublishPlanner.swift:751`） |
| 名單 | `FC/FamilyRoster.swift:150-163`（`noteMissing`） | 名單**沒有 left 狀態**：記錄不見只記 `missingSince`（「記錄已不在」），status 仍是 active，等家長決定移出；記錄是 `left` 時建立者也不特別處理（`MemberMergeGate.swift:371` 只看 idle） |

F14 的隱私理由（規格 §9 F14、`FC/MemberDeparture.swift:11-13`）：成員記錄的 dataJSON 是 200–300 KB 的明文家庭資料，`_icloud` 可讀；裝置離開後若沒人再用這筆記錄，它不能帶著內容留在公開庫。這個理由成立的前提是「沒人再用」——兄弟還在時，記錄是兄弟的，本來就會留著、帶著它自己的內容。

現行資料流（審查原文的四步，加上這次追到的副作用）：

```
 B1（iPad，閒置）                 共用成員記錄 R（activation [B1,B2]）              建立者
 D0  outbox{e}，寫 R{e} ───────────────────────────────────────────────────────► D1 套用 e，A={e:D1}
                                  D2 B2 看到 e∈A → R{}（e 拿掉）
                                  D3 B2「只清除這台」：告別寫入
                                     R{state=left, 事件清空, activation 仍 [B1,B2]}
                                     ├─ 刪除成功 → R 不見 ──────────────────────────► 名單 missingSince；C1 沒東西可保留
                                     └─ 刪除失敗 → R(left) 留著，B2 佇列記「刪 R」
                                                                                  D121 A 照天數剪掉 e
 D125 回來：
   R 不見 → activation nil → §6 firstTime（畫面跳出「開始雙向同步之前」）
     ├─ activationEvents 把 outbox 的 e 寫回 R ─────────────────────────────────► e∉A → 再套用一次（F1）
     └─ §6 掃描把 B1 啟用後做的、建立者還沒吸收的修改列成「單向期間的修改」、預設捨棄（內容遺失）
   R(left) 還在 → B1 寫回 active；B2 之後任何一次開 App 清佇列 → 把 B1 正在用的 R 刪掉 → 回到上一列
```

這次追到、審查沒寫的三點（讀程式推得，情境測試要確認）：
1. **§6 誤捨棄內容**：記錄不見之後 B1 走的是第一次啟用的完整檢視，共用的 `discardedJSON` 也跟著沒了。B1 啟用後做過、建立者還沒吸收的修改（新範本、改過的任務）會被列成「只有這台有／這台改過」，按「開始」就照 canonicalWins 捨棄。不只是重複加星。
2. **佇列誤刪**：佇列只認記錄名（`:1116-1133`）。B2 刪除失敗留下的項目，會在 B2 之後任何一次開 App 時刪掉 B1 已經寫回 active 的同一筆記錄。
3. **B2 已送出的事件被清掉**：告別寫入清掉記錄上 B2 已送出、建立者還沒套用的事件；盤點（`FC/MemberDeparture.swift:107-118`）把它們算成「沒傳回」，家長確認後就真的遺失——其實 B1 還在，記錄留著它們就會被套用。

### (b) 候選修法

| 候選 | 做法 | 取捨 |
|---|---|---|
| A　兄弟感知的離開（**建議**） | activation 還有別台代號 → 只摘掉自己的代號（條件寫入）、清 dataJSON，其他欄位與記錄本身都留著；只有最後一台才告別＋刪除 | 不改任何線上格式；P2-1、§6 誤捨棄、佇列誤刪、B2 已送出事件遺失一起解。代價：「別台代號」可能屬於已經消失的裝置（殘留）；隱私頁要改一句。 |
| B　離開永遠只做告別寫入、不刪 | 不刪，留 left 記錄 | 建立者刪不掉別人的記錄（`_creator` Write），left 記錄永遠留著：F14 退步。不採用。 |
| C　B1 看到記錄不見、本機又顯示已啟用 → 不走 §6，直接重建記錄 | 省掉檢視畫面 | 共用的 `discardedJSON` 跟著記錄刪了、B1 重建不回來，匯出會把當初捨棄的任務實例送出去；outbox 的 e 照樣重送，重複加星沒解。不採用。 |
| D　建立者本機「已套用封存」：A 修剪掉的 id 另存 400 天，之後在候選裡出現就當已套用 | 對 X1／P2-1／P3-8／P3-9 這整類都有效的後備 | 保留事件的 id 在 A 修剪後會被重用（`nextKeepIndex` 只看 A／已決定／記錄，`FC/MemberActivationFlow.swift:330-341`），封存會把新的保留事件當重放吞掉（F2）；同一個 Apple ID 的另一台建立者沒有封存；I3 的語意要大改。這一案不採用，列為之後的選項。 |

### (c) 建議方案（候選 A）

**D1　純函式**（`FC/MemberRecordStore.swift` 的 `MemberRecordPlanner`，放在 `unchanged`（`:929`）之後）：
```swift
enum DepartureDecision: Sendable, Equatable {
    case detach(MemberRecordDTO)   // 只摘掉自己的代號；記錄留給同一個 Apple ID 的其他裝置
    case retireWhole               // 最後一台：照現行告別寫入＋刪除
}
static func departure(existing: MemberRecordDTO, deviceTag: String, now: Date) -> DepartureDecision
```
- `activation` 欄位沒有值、`reviewedByDevice` 是空的、或只剩自己 → `.retireWhole`。
- `activation` 有值但解不開（比這台新的格式）→ `.detach`，但**不寫 activation**（只清 dataJSON／contentHash）：看不懂的不刪。
- 其餘 → `.detach(dto)`：`dto.activation`＝同一個 `activatedAt`／`generation`、`reviewedByDevice` 去掉自己（自己本來就不在也照樣 detach）；填 `familyCode`、`memberId`、`updatedAt`；`clearedFields` **剛好是** `[dataJSON, contentHash]`。不設 state，不碰 starEventsJSON、discardedJSON、label、epoch——`memberFields` 不寫 nil 欄位，它們原樣留著。
- 為什麼清 dataJSON：兄弟還在的話，它下一輪必然重寫自己的內容（`unchanged` 比 contentHash）；兄弟其實已經不在的話，留下的就只剩 idle 等級的欄位（F14 既有的接受範圍）。
- 為什麼不改 state：設成 left 會讓兄弟的 upAt 規則停用（P1-1 的守門），設成 idle 有被建立者整筆跳過的風險（`MemberMergeGate.swift:371`）。

**D2　`RetireReason` 加 `case detaching`**（`FC/MemberRecordStore.swift:1051-1057`；意思是「這台離開；同一個 Apple ID 還有別台就只摘代號」），`retire(…, deviceTag: String? = nil)`：
- `.detaching` → 算 `departure(existing: base, …)`。`.detach` → `save(dto, base:)`；`serverRecordChanged` 時重新 `locateMine`、重算、最多 2 次（同 `save(plan:…)` `:1022-1047` 的作法）；成功就結束，**不刪、不進佇列**；寫入失敗（離線、重試用盡）→ `enqueue(name, mode: .detach)`。`.retireWhole` → 現行 `.leaving` 那一段原樣（`:1068-1089`）。
- `retireMine(.detaching)` 的 `.undecided` → `enqueue(preferredName, mode: .detach)`（不是刪除）。
- `.removed` 與 `.leaving`（整個家庭被刪除那一條，`SVC:2546-2557`）**不變**：那是整個 Apple ID 的事，每台都會自己刪。

**D3　佇列**：`PendingMemberRecordCleanup.Entry`（`FC/MemberRecordStore.swift:1166-1169`）加 optional `mode: String?`（`"detach"`；nil＝舊項目＝刪除）。`drainCleanupQueue(deviceTag:defaults:)`：
- `mode == detach`：
  - 記錄名屬於**目前的 familyCode**（`defaults.string(forKey: "familyCode")`，`MemberRecordName.parse` 解得出來）→ **跳過**：這台又加入同一個家庭了，交給 D5 撤銷。這一條讀代碼要放在 `drainCleanupQueue` 裡，**不要**放進 `SVC.retryPendingMemberRecordCleanup` 的函式本體（`MemberDepartureTests.swift:565` 用原始碼比對釘住「重試不看家庭代碼」）。
  - 否則 `fetchMemberRecords([name])`（會進 gateway 快取，條件寫入要它，`FamilyCloudGateway.swift:249`）→ found：身分要是自己（`verifyIdentity`；拿不到身分就留著下次再試）→ 套 D1（detach 寫入或告別＋刪除）；missing → 移除項目；其他錯誤 → 留著。
- `mode == nil` → 照舊直接刪（升級前留下的、被移出、家庭被刪除的項目語意不變）。
- 代號在清理當下以這台的識別碼算（假設 1），不存進佇列。`SVC:2574-2580` 把 `memberDeviceTag` 傳進去。

**D4　`MemberDeparture`** init 多收 `deviceTag: String`；`retire(reason: = .detaching)`。`SVC:1119-1121` 改成 `MemberDeparture(code:, gateway:, outbox: starOutbox, deviceTag: memberDeviceTag)`——順便修掉「離開時清的是 `.default()` outbox」這個只在測試會露出來的不一致（正式路徑兩者相同）。`Views/Launch/RemovedFromFamilyView.swift:205` 的 `.removed` 不動。

**D5　成員路線撤佇列**：⑦ 寫入成功、或 noChange 而記錄就是自己的之後（`SVC:1543-1560` 一帶），`PendingMemberRecordCleanup.remove(recordName)`。這台又在用這筆記錄，佇列裡同名的項目都不該再執行（「同一台離開後又用同一個代碼加回來」；現行也有這個潛在誤刪）。

**D6　隱私頁**：`Views/Parent/FamilySyncPrivacyView.swift:35` 改成（新字串，en／ja 要補）：「離開家庭或清除這台裝置時，會刪除自己留在雲端的同步資料；同一個 Apple ID 還有其他裝置在同步時，只移除這台的紀錄並清掉家庭資料內容，記錄留給那幾台繼續使用。當下離線刪不掉的，之後每次開啟或回到 App 都會再試，最多 180 天（需要登入 iCloud）。」`MemberDepartureTests.testPrivacyPageDescribesTheActualRetryBehaviour` 比對的子字串要保留。

**D7（可選）盤點**：`readiness()`（`FC/MemberDeparture.swift:107-118`）在 detach 會成立時（多讀一次自己的記錄），已經在記錄上的事件不算「沒傳回」。不做也安全（只是多問一次家長）。

規格改寫（A 負責，見第 6 節）：§3.5 第一列（`:473`）改成「…先做一次同步…記錄上的 activation 還有同一個 Apple ID 其他裝置的代號時，只摘掉這台的代號並清空 dataJSON（事件、捨棄清單、state 不動，記錄不刪）；這台是最後一台才改成 left 再刪除。刪除或摘代號失敗時放進 PendingMemberRecordCleanup（記下是哪一種）…」；§4.4 I3 殘留 (a)（`:608`）改成「舊版（1.17.0–1.17.2）裝置離開時仍會整筆刪除…（新版離開只摘代號）」。

修後資料流：
```
 D3 B2「只清除這台」：activation [B1,B2] → 條件寫入 activation [B1]、清 dataJSON（事件、state 不動）
                      R 留著 ──────────────► 建立者每輪照常讀 R：C1 保留 R 上的 id；R 上沒有 e
 D121 A 剪掉 e
 D125 B1 回來：.mine(R)、activation 有 B1 → 不走 §6
      upAt 規則：e 上傳 >90 天、R 上沒有、A／已決定沒有 → 從 outbox 拿掉（前一案 X1-b）
      ⑦ 寫回內容（dataJSON 被清過 → 必然重寫一次）──► 建立者：e 不在任何地方 → 不再套用
```

### (d) 相容性
- 不動 CloudKit schema、AppConfig、`FamilySnapshotData`；成員記錄**一個欄位都不加**：detach 寫出的是「少一個代號的 activation」加上清空的 dataJSON，所有 1.17 版本都讀得懂（`MemberActivation` 格式不變，`FC/MemberRecordStore.swift:197-229`）。
- 本機：佇列項目多一個 optional key `mode`（UserDefaults JSON）。舊 build 解碼時忽略、重寫時丟掉——只有降版才遇到，那時那一筆就照舊刪除。
- 同一個成員 Apple ID 上的混版本：

| 離開的那台 | 留下的兄弟 | 結果 |
|---|---|---|
| 新版 | 新版 | detach；P2-1、§6 誤捨棄、佇列誤刪都不會發生 |
| 新版 | 1.17.2 | detach；1.17.2 兄弟照常讀寫（格式沒變），有 upAt 規則，閒置回來不重送 |
| 新版 | 1.17.0／1.17.1 | detach；舊兄弟沒有 upAt 規則，閒置超過 120 天回來仍重送（前一案殘留第 2 點，不變） |
| 1.17.0–1.17.2 | 任何 | 照舊告別＋刪除（佇列只認名字）→ P2-1 與 §6 誤捨棄在這條路上仍在；新版兄弟被迫重走 §6 時，第 2 節讓它至少寫得進去 |
| 新版（最後一台） | 無 | 和現行相同 |

- 建立者版本無關：建立者不看 `reviewedByDevice`。active 但沒有 dataJSON 的記錄，1.17.0 起都走 `.eventsOnly(.noContent)`（審查 H4-1 段已確認），不前進 absorbedTag。
- F14：兄弟真的還在時，記錄本來就會留著；兄弟其實已經消失（代號殘留）時，留下的是沒有 dataJSON 的孤兒，等同 §3.5「換 Apple ID、刪 App」那一列的 idle 孤兒。名單 30 天後顯示「久未同步」（`FC/FamilyRoster.swift:109-116`），家長可以移出。

### (e) 情境測試

骨架要補（A，新檔 `KTT/TimeTravelHarness+Departure.swift`，細節見第 5 節 G11、G12）：
- **G12 兄弟成員各有自己的識別碼**。現行 X1-b 情境的 B1、B2 共用行程的識別碼（`deviceTag: "b2-tag"` 只用在 §6，成員路線算出來的仍是共用的那個，`TimeTravelLongIdleScenarioTests.swift:109-160`），離開時「自己的代號」會把對方一起摘掉，測不出來。
- **G11 離開**：`departThisDevice(_:confirmUnsent:beforeRetire:)`、`drainCleanup(on:asLeftDevice:)`、`queuedCleanups(on:)`。前提：D4 讓 `makeDeparture` 用服務自己的 outbox，否則骨架清的是 `.default()`。

情境（A，新檔 `KTT/TimeTravelDepartureScenarioTests.swift`）：

1. `testP2_1_siblingClearsThisDevice_idleSiblingReturnsWithoutReviewOrResend`（主案，現況紅）
   1. G12 搭出 B1（`dev-B1`）、B2（`dev-B2`）；斷言記錄的 activation 有兩個代號。
   2. 第 0 天 `completeTask` 在 B1 → e；`memberRound`（B1）。
   3. 第 1 天 `creatorRound`；第 2 天 `round(b2)`；斷言記錄上沒有 e。
   4. 第 3 天 `departThisDevice(b2)`。斷言：記錄還在、activation 只剩 B1 的代號、dataJSON 為 nil、state 不是 left、`gateway.deletedNames` 不含它、B2 佇列是空的。**現況紅**：記錄被刪。
   5. 第 30、60、90、121 天 `creatorRound`；斷言第 121 天後 A 不含 e。
   6. 第 125 天 `memberRound`（B1）。斷言 `memberNeedsActivationReview == false`（**現況紅**）、B1 outbox 不含 e、記錄不含 e。現況下若真的要檢視，劇本照實跑 `memberActivation(on: p.member, expecting: .firstTime, keep: false)` 再一輪，好讓下一步量到重複加星。
   7. 第 125 天 `creatorRound`；斷言 canonical＝base＋δ（**現況紅**：base＋2δ）。
2. `testP2_1_siblingDepartsBeforeTheCreatorMerges_itsSentEventsStillLand`（現況紅）：B2 第 0 天記事件 f、`round(b2)`（f 上記錄）→ 同一天 `departThisDevice(b2, confirmUnsent: true)`（盤點應是 1 筆）→ 第 1 天 `creatorRound`。斷言 canonical 含 δf、A 含 f。現況：告別寫入清掉 f、記錄刪掉，少 δf。
3. `testP2_1_siblingDepartsOffline_queueDetachesInsteadOfDeleting`（現況紅）：`departThisDevice(b2, beforeRetire: { setErrorOnce("fetchMemberRecords", 離線) })`（錯誤要在 `prepare` 那一輪之後才注入，否則被 prepare 的同步吃掉）→ 斷言 B2 佇列有一筆 mode＝detach；`round(p.member)`；`drainCleanup(on: b2, asLeftDevice: true)` → 斷言記錄還在、activation 只剩 B1、B1 下一輪不需要檢視。現況：佇列項目把記錄刪掉。
4. `testP2_1_rejoinedDeviceKeepsItsRecord_queuedDetachIsCancelled`（現況紅）：在 B1 佇列手動塞一筆 `mode: "detach"`、記錄名是 B1 自己那一筆（familyCode 仍是這個家庭）→ `round(p.member)`。斷言記錄還在、B1 代號還在、佇列空（D3 跳過、D5 撤銷）。現況：`performSync` 一開頭的清理（`SVC:639`）就把記錄刪了。
5. `testP2_1_lastDeviceLeaves_recordIsClearedAndDeleted`（守門，現況綠、修後綠）：只有 B1 時離開 → 告別寫入（state left、清三個欄位）後刪除；`setErrorOnce("deleteRecord", …)` 版本 → 佇列有一筆，`drainCleanup` 之後記錄不在。

單元測試（A，現況紅、修後綠；新函式寫在新簽名上）：
- `MemberRecordStoreTests`：`departure` 的五種輸入（兩個代號、只剩自己、activation nil、空陣列、解不開）；`retire(.detaching)` 的呼叫序列只有 `saveMemberRecord`、沒有 `deleteRecord`，`clearedFields` 剛好兩個；第一次寫入 `serverRecordChanged` → 重讀重寫；離線 → 佇列 mode＝detach；`drainCleanupQueue` 對 detach 項目四種情況（兩個代號 → 寫入不刪；只剩自己 → 告別＋刪除；missing → 移除項目；屬於目前代碼 → 跳過）、舊項目（沒有 mode）照舊刪；舊格式佇列 JSON 解得出來。
- `MemberDepartureTests`：`retire()` 預設走 detaching；記錄有兩個代號時不刪，outbox、`MemberSyncState` 照樣清（本機清除不變）。
- `MemberRouteTests`：⑦ 寫入成功後同名佇列項目被撤。

### (f) 要改的既有測試
- 預期**不必改斷言**：`MemberDepartureTests` 的 `testRetireClearsTheContentBeforeDeletingTheRecord`、`testDeleteFailureKeepsTheRecordNameInTheRetryQueue`（`:136-171`，種的記錄沒有 activation → `.retireWhole`，行為不變）；`MemberRecordStoreTests` 的 `testLeavingClearsTheContentBeforeDeleting`、`testRemovedDeletesWithoutWritingAnything`、`testFailedDeleteGoesIntoTheRetryQueue`、`testCleanupQueueDrainsAndTreatsMissingAsDone`（`:472-540`，直接呼叫 `.leaving`／`.removed` 與沒有 mode 的舊項目）。
- `MemberDepartureTests.testCleanupQueueIsRetriedAtLaunchAndOnEveryForegroundWithoutAFamily`（`:549-571`）：`retryPendingMemberRecordCleanup` 的函式本體不能出現 `familyCode`——D3 把讀代碼放在 `drainCleanupQueue` 裡就不必改。
- `testPrivacyPageDescribesTheActualRetryBehaviour`：新句子保留「之後每次開啟或回到 App 都會再試，最多 180 天」就不必改；新字串的 en／ja 用既有的「字串都有英日文」測試模式補一支。
- 我沒有找到「兄弟裝置離開後斷言共用記錄被刪」的既有測試（審查也說這是缺口）。萬一有，那正是要反轉的錯誤行為，報告裡逐支說明。

### (g) 工作量與風險
- 工作量：D1–D3 約 1 天（含衝突重試、佇列格式、清理），D4–D6 約半天（含三語字串），G11／G12 約半天，情境＋單元測試約 1 天。合計 **2.5–3 天**。
- 風險：中。判斷反了（該刪的沒刪）是隱私問題；把消失的兄弟當成還在，只留 idle 等級的孤兒。detach 寫入若照抄告別寫入的 `clearedFields`（多清了 starEventsJSON）就是 F2——單元測試要釘「`clearedFields` 剛好是 dataJSON、contentHash」。

---
## 2. §6 啟用寫入開上傳視窗（審查 P3-1）

### (a) 問題重述與位置

| 環節 | 位置 | 行為 |
|---|---|---|
| ④ 要寫的事件 | `FC/MemberActivationFlow.swift:760-766` | `ownEvents`＝outbox committed（＋目前世代的 expired）＋保留事件；`events`＝`activationEvents(記錄上的, ownEvents)` |
| 顯示重算 | `:767-768` | `refreshKeptStars(events:)`：本機＝canonical＋**完整** events |
| 寫入 | `:769-800`；`writeInputs`（`:436-458`） | 沒設 `appliesUploadWindow`（預設 false，`FC/MemberRecordStore.swift:656`、`:663`）→ 整批寫 |
| 太大 | `:797-799` | `limitExceeded` → `recordWriteFailed("too-large")` → 畫面 `.failed` |
| 捨棄推算 | `:805-806` | `dropped = ownEvents − writtenEvents` → 從 outbox 移除 |
| 再重算 | `:810-813` | 寫上去的和 events 不同 → 用 writtenEvents 再算一次顯示 |
| 記錄器 | `:180-185`（`keepsRecordingWhileAwaitingRecord`） | ④ 失敗期間照樣記事件，積壓越來越大 |
| upAt | `SVC:1555-1558` | 只在成員路線，對 `saved ?? existing` 上的事件補記 |

§6 的記錄不帶 dataJSON（`writeInputs` 的 `snapshot: nil`），要約 3,500 筆（×約 280 B ≈ 1 MB）才會超過。實際會走到的路徑：(i) ④ 一直失敗（離線、quota）期間記錄器照樣記；(ii) **舊版兄弟離開把共用記錄刪掉**，T1 拓撲下帶著幾千筆目前世代事件的 B1 被迫重走 §6——第 1 節修好之後只剩舊版離開會觸發。

```
 現況
 outbox 4,500（目前世代）─► activationEvents ─► events 4,500 ─► plan（不開視窗）─► ≈1.12 MB ─► limitExceeded
                                                                  └► phase .failed（record-too-large），每次重試都一樣
 若只是把視窗打開（A 報告第 4 節第 1 點說的陷阱）：
   written＝視窗 ≈2,000 → dropped＝ownEvents − written＝2,500 筆沒送出的 → 從 outbox 刪掉（F2）
                       → ⑥ 以 written 重算顯示 → 本機少 2,500 顆
```

### (b) 候選修法

| 候選 | 做法 | 取捨 |
|---|---|---|
| A　開視窗、`dropped` 用完整集合、捨棄標記的扣星強制帶上（**建議**） | 見 (c) | 改動集中在 `performActivation` 與 `MemberWriteInputs` 一個欄位；積壓分輪送完，和成員路線同一套。 |
| B　§6 只寫「記錄上已有的＋捨棄標記的扣星」，這台 outbox 的目前世代事件一筆都不寫、一筆都不刪，交給下一輪成員路線 | 等於「新事件 0 筆」的視窗 | 更簡單；`dropped` 一樣要改成完整集合；只是第一窗晚一輪送。可接受的退路。 |
| C　在 outbox 持久化捨棄標記（`markDiscarded(ids:)`），延後的扣星由成員路線帶著標記送 | 不必強制帶上 | 要動 H4-2 剛改寫的兩層 outbox（熱檔、封存檔都要能改標記），面積大、F2 風險高。不採用。 |

### (c) 建議方案（候選 A）

**E1**　`MemberWriteInputs`（`FC/MemberRecordStore.swift:627-681`）加 `var forcedEventIds: Set<UUID> = []`。`plan` 的視窗呼叫（`:784-789`）把 `recordedIds` 換成 `recordedIds ∪ forcedEventIds`：強制帶上的和記錄上已有的走同一條「一律帶上、配對同進」規則（`uploadWindow` 的 `group(of:)`）。

**E2**　`MemberActivationPlanner.writeInputs`（`FC/MemberActivationFlow.swift:436-458`）加 `appliesUploadWindow: Bool`、`forcedEventIds: Set<UUID>` 兩個參數；`performActivation` 傳 `true` 與 `Set(events.filter(\.discarded).map(\.id))`。
- 只強制「帶捨棄標記的舊世代扣星」：outbox 裡那一份沒有標記（標記是 `activationEvents` 當場加的，`StarEventLedger.swift:74-78`），延後的話之後成員路線會以沒標記的舊世代扣星送出，建立者改成上卡等確認。它的配對退回由 `group(of:)` 一起帶。
- 舊世代的退回不必強制：延後送出的就是原樣，和 §6 會寫的一樣。目前世代事件不強制。舊世代的兌換／約定配對只有寥寥幾筆。

**E3**　寫入成功之後（取代 `:778` 的 `var writtenEvents`、`:801-803`、`:805-813`）：
```swift
let onRecord = StarEvent.decodeList((saved ?? existingRecord)?.starEventsJSON).events
// 完整集合＝寫上去的（含同一個 Apple ID 另一台的）∪ 這台 outbox 裡規則要留的；和視窗無關。
let fullAfter = MemberActivationPlanner.activationEvents(
    recorded: onRecord, outbox: ownEvents, applied: applied, decided: decided,
    epoch: epoch, excludedChildIds: localOnlyChildren)
let dropped = Set(ownEvents.map(\.id)).subtracting(fullAfter.map(\.id))   // 只剩規則捨棄的
try? outbox.remove(ids: dropped, code: code)
...
if Set(fullAfter.map(\.id)) != Set(events.map(\.id)) {
    refreshKeptStars(family:…, events: fullAfter, …)
}
```
`activationEvents` 是逐筆過濾（A／已決定、只在這台的小孩、世代與配對），所以 `dropped` 就是「ownEvents 裡被規則丟掉的」，和現行（不開視窗時）逐筆相同；被視窗延後的一定在 `fullAfter` 裡，不會被刪。`saved == nil`（plan 回 noChange，例如上一次寫成功但回應掉了）時用 `existingRecord`。

**E4**　§6 **不呼叫** `markUploaded`。upAt 照前一案由成員路線在寫入成功或 noChange 時，只對**記錄上的事件**補記（`SVC:1555-1558`）。延後的不在記錄上，不會被記；審查 P3-5 的守門測試（`MemberRouteTests.testEventsHeldBackByTheUploadWindowGetNoUploadTime`）照樣適用，這一案再加一支 §6 版本。

**E5**　idle 判定不受影響：§6 的 inputs 一律 `hasLocalOnlyContent: false, differsFromCanonical: false, absorbedTagMatches: false`，不會是 idle。§6 沒有 dataJSON，整筆 900 KB 的預算不會綁住，綁住的是事件 512,000 B。

**E6**　規格（A 負責）：§2.4 `starEventsJSON` 那一列（`:264`）最後一句改成「視窗也套在 §6 啟用（含 §6.4／§6.5）那一次；被視窗延後的事件留在 outbox，之後由步驟 7 送出；帶捨棄標記的舊世代扣星與它的配對一律帶上」；§6.2 第 4 步（`:943`）補同一句；§6.5 那一段（`:984`）的「outbox 照舊清空」本身就和 1.17.1 第二輪 C 不一致，改成「outbox 只移除規則捨棄的事件」。§9 F13 的「§6 不套視窗」殘留由指揮官拿掉。

```
 修後
 outbox 4,500 ─► activationEvents ─► events 4,500（完整）─► refreshKeptStars（本機＝canonical＋4,500）
                                         └► plan（視窗；捨棄標記的扣星強制在內）─► 記錄 ≈2,000 筆
 dropped＝ownEvents − activationEvents(寫上去的 ∪ ownEvents)＝規則捨棄的（舊世代非配對…）→ 只刪這些
 下一輪成員路線：記錄上的全帶、再補下一窗；建立者每輪消化一窗；upAt 只記上了記錄的
```

### (d) 相容性
- 線上格式完全不變：寫上去的仍是事件陣列，只是筆數少。1.17.0–1.17.2 建立者照常讀；同一個 Apple ID 的舊版兄弟照它自己的規則聯集（記錄上的一律帶）。
- 不動 schema、AppConfig、`FamilySnapshotData`、成員記錄欄位；`MemberWriteInputs` 是內部型別。

### (e) 情境測試

單元（A，`MemberActivationTests`，現況紅、修後綠）：
1. `testActivationWithMoreThanAWindowWritesAWindowAndKeepsTheRest`：fake gateway（G4 已在 `FakeFamilyCloudGateway.swift:404-415` 擋 1 MB）、outbox 3,800 筆目前世代 `adj:`。斷言 phase＝activated；記錄上的事件 ≤ 512,000 B；outbox 仍有 3,800 筆；本機星星＝canonical＋3,800；沒有一筆有 upAt。現況：phase `.failed`。（單元測試的 memberId 若是正式長度，要 3,600 筆以上才會超過 1 MB；用 A 報告實測值算。）
2. `testDeferredActivationEventsAreNotTreatedAsDiscarded`：再加一筆舊世代、非配對的事件 → 只有它被移出 outbox。
3. `testDiscardMarkedOldDebitIsAlwaysOnTheActivationRecord`：3,800 筆目前世代（`at` 都比較舊）＋一筆舊世代 `rdm:x:spend`（`at` 最新）＋它的退回 → 記錄上一定有帶 `discarded` 的扣星與退回。
4. `testActivationConflictRetryRecomputesTheFullSet`：第一次寫入 `serverRecordChanged`、較新的記錄多了兄弟的事件 → 顯示照「兄弟的 ∪ 3,800 筆」算，outbox 一筆不少。

情境（A，`KTT/TimeTravelDepartureScenarioTests.swift`，現況紅）：`testP3_1_reactivationWithABacklogBeyondOneRecord_drainsWithoutTooLarge`
1. `bringUp(kidStars: 10)`；`bulkFillOutbox(on: p.member, kid:, count: 4,500)`（G3 已有）。不跑 memberRound（全部沒上傳、沒有 upAt）。
2. 模擬舊版兄弟離開刪掉共用記錄：`await gateway.deleteRecord(name: memberRecordName)`（fake 直接刪，不需新能力）。
3. `memberRound`：斷言 `memberNeedsActivationReview`。
4. `memberActivation(on: p.member, expecting: .firstTime, keep: false)`：斷言 phase＝activated（**現況紅**：`.failed`，診斷 `record-too-large`）；記錄事件 ≤ 512,000 B；outbox committed 仍 4,500；`p.member.stars(kid)`＝4,510；沒有一筆 upAt。
5. 迴圈「`creatorRound`；`memberRound`」直到 `memberRecordEvents()` 為空（最多 5 次），每次斷言 canonical 只增不減、不超過 4,510。
6. 最後：canonical＝4,510、`bulkServerApplied().count`＝4,500、成員本機＝建立者本機＝4,510、`UnexplainedStarStore` 空。

骨架不缺能力（G3、G4、`gateway.deleteRecord` 都已在）。

### (f) 要改的既有測試
- `MemberRecordUploadWindowTests.testPlanWithoutTheWindowWritesEveryEventLikeBefore`（`:181-187`）：斷言（旗標關閉＝整批）不變，**只改說明**——「§6 不套視窗」已不成立，旗標關閉現在只剩測試在用。
- `MemberActivationTests` 的 `testGenerationChangeResetsReviewedDevicesAndClearsTheOutbox`、`testGenerationChangeKeepsOldDebitsMarkedDiscardedAndOldCreditsInTheRecord`、`testSecondDeviceReviewKeepsTheFirstDevicesEventsOnTheRecord`：事件少於一窗，`dropped` 與現行逐筆相同，預期不必改。
- `MemberActivationKeepStarsTests`：保留事件 `at`＝now，排在視窗最後；少量事件時一定寫得上去，預期不必改。

### (g) 工作量與風險
- 約 **1 天**（E1–E3 半天，測試半天）。
- 風險：中低。`dropped` 的算法是 F2 的關鍵，單元測試 2 要釘死；漏了 E2 只在「舊世代扣星被延後」時出錯（語意變成上卡），單元測試 3 釘住。

---
## 3. 永無結局事件的預算（H4-4，審查 P3-4）

### (a) 問題重述與位置

| 環節 | 位置 | 行為 |
|---|---|---|
| 視窗 | `FC/MemberRecordStore.swift:854-900` | 記錄上已有的（`recordedIds`）一律帶上；新事件累計超過 `uploadEventBytesCap`（512,000）就 break（`:892-899`） |
| noChange | `:929-937`、`:809-820` | 視窗滿＝比對相同＝不寫；30 天強制重寫只沿用記錄上那一份 |
| held | `FC/StarEventLedger.swift:702-704` | 小孩不在 `knownChildIds` → `heldForMissingChild`，不進 A、不記決定 |
| knownChildIds | `FC/CreatorPublishPlanner.swift:332` | 合併後匯出快照裡的小孩（已排除 `PendingChildDeletions`） |
| 決定記帳 | `:676-680` → `recordDecisions`（`:1103-1152`） | 只記家長決定與配對衍生的略過；held 從來沒有結局 |
| 成員移除 | `SVC:2163-2177`、`FC/MemberOutboxNotices.swift:25-40` | 看到 A／已決定才移除；skipped 累計成「家長略過了 N 筆」 |
| 建立者自己的 held | `SVC:1595-1598` | 建立者 outbox 90 天過期——只有它有出路 |
| 規格 | §4.5 最後一列（`:641`）、I5（`:623`） | 「成員的事件留在成員 outbox 與記錄上」 |

「沒有結局」的事件逐類確認是不是永久：

| 類別 | 永久嗎 | 理由 |
|---|---|---|
| held：小孩已永久刪除 | **是** | 小孩不會回到 `knownChildIds`；成員端不過期（1.17.1 第二輪 D）；記錄每 30 天重寫，永遠不會變 expired |
| held：小孩 park 中、延遲刪除中、vault 30 天內 | 否 | 家長按［保留］或 vault 復原就套用（`RecentDeletionsModelTests.testHeldEventSurvivesDeletionAndLandsAfterVaultRestore`，`:512`） |
| held：成員新建、內容還沒合併的小孩 | 否 | 內容合併那一輪就認得 |
| expired（建立者判） | **否（1.17.2 之後）** | 年齡＝這一輪讀到的記錄修改時間（`FC/MemberMergeGate.swift:444`）；成員只要開 App，30 天強制重寫（`FC/MemberRecordStore.swift:809-820`）就把它刷新，H4 視窗又保證寫得進去。沒有任何裝置開 App 的話，也沒有人被擋。 |
| malformed | 是，但極少 | bonusset 的 src 解不開，只有 bug 或未來的格式會產生。自動結案有前向相容風險（新格式被舊建立者判 malformed 後永久略過），不自動結案 |
| needsConfirmation（舊世代） | 等家長 | 有卡片，家長決定就結案 |
| refusedAtCapacity | 等 A 修剪 | 第 4 節修 `.suspend` 之後會消化 |

被擋住的機制：
```
 成員記錄：held(X 已刪) 約 1,800 筆 ≈ 512 KB（都是「記錄上已有」→ 永遠全帶）
 新事件 e_new ─► uploadWindow：recorded 已用滿 512 KB → break → 記錄不變 → noChange
 每 30 天強制重寫：原樣（held 照舊、e_new 仍不在）→ 同一個 Apple ID 的新星星永遠送不出去
 建立者：held 每輪照舊 held、沒有結局 → 成員永遠不會把它們拿掉
```

### (b) 候選修法

| 候選 | 做法 | 取捨 |
|---|---|---|
| A　成員端「休眠」：判定小孩已永久刪除後，這些事件移出上傳、留在 outbox | 版本無關，不靠建立者 | 破壞 X1 C2 的前提「記錄上消失＝有結局」：1.17.2 兄弟看到它們從記錄上不見、上傳超過 90 天、A 沒有，就用 upAt 規則從自己的 outbox 丟掉；新版還要在 upAt 規則加排除。成員也看不到 vault、刪除紀錄的完整狀態，判斷比建立者弱。不採用。 |
| B　建立者端結案：判定永久後以 `skipped` 寫進 extDecidedStarEvents（**建議 3a**） | 走 1.17.0 起每一版都懂的結局通道 | 所有成員版本都會把它們從 outbox 與記錄移除，X1 前提完好。不可逆；只有新版建立者會做；舊版成員會顯示「家長略過了 N 筆」（文案不精確）。 |
| C　視窗替新事件保留預算（**建議 3b**） | 記錄上已有的照樣全帶，新事件至少還能送 32 KB | 只改成員端、版本無關；兜住所有永無結局類別（含 malformed、沒人理的確認卡、A 滿）。單用 C 時 held 事件永遠佔著位置、每 30 天重寫一次 512 KB；記錄最多長到整筆 900 KB，內容可能因此延後。 |
| D　新的決定種類（例如位元組 3＝小孩已刪除結案） | 不會被當成「家長略過」 | 舊版 `DecidedStarEventSet.unpack` 遇到不認得的位元組只略過那一筆（`FC/FamilyRecordExtras.swift:553-554`），舊版建立者重寫時就把它抹掉，舊版成員也不會移除。不採用。 |

### (c) 建議方案（B＋C，外加提示修正）

**3a　建立者端結案（實作者 B）**

1. 新純函式，放新檔 `FC/HeldEventResolution.swift`：
   ```swift
   enum HeldEventResolution {
       static let permanentAfterDays = 90
       /// 這一輪 held 的成員事件裡，小孩已經「永久刪除」的那些 id。
       static func permanentlyGone(held: [StarEvent], snapshot: FamilySnapshotData,
                                   parked: Set<UUID>, heldTombstoneChildIds: Set<UUID>,
                                   deletionLog: [DeletionLogEntry], starsWrittenBefore: Set<UUID>,
                                   memberSnapshotChildIds: Set<UUID>, now: Date) -> Set<UUID>
   }
   ```
   小孩 X「永久刪除」＝下列**全部**成立：
   - X 不在 `snapshot.children`（合併後的匯出；本機 store 沒有他）；
   - X 不在 `parked`（`PendingChildDeletions` ∪ vault 30 天內，`SVC:1862`）、不在延遲清單；
   - `deletionLog`（合併、修剪後的 extDeletionLogJSON）沒有 X 的 profile 紀錄（紀錄 30 天後才被修剪，代表「最近刪除」已經不能復原）；
   - X 不在這一輪寫入**之前**記錄上的 `extStarsWritten`（另一台建立者裝置 park 中、或 vault 續帶中的小孩會在那裡，`FC/CreatorPublishPlanner.swift:733-748`）；
   - 這一輪合併鏈上的成員快照都沒有 X（成員按過［保留］或還在用他）；
   - `snapshot.tombstones` 有 X 的 profile 墓碑，而且 `deletedAt ≤ now − 90 天`。
   只收成員寫的事件（`isMemberAuthored`）；建立者自己的事件照舊走 outbox 90 天過期。沒有墓碑（被 180 天修剪掉、或從來沒存在過）的**不**結案，留給 3b，避免把「內容還沒合併的新小孩」誤判掉。
2. `CreatorRoundContent`（`FC/CreatorPublishPlanner.swift:292-372`）加 `var memberSnapshotChildIds: Set<UUID> = []`；`SVC` 組 content 時（`:1853-1864`）用 `plan.chain.dropFirst()` 的小孩 id 填。
3. `CreatorPublishPlanner.plan`：`recordDecisions`（`:676-680`）之後，對 `permanentlyGone` 的 id 呼叫 `extras.decided.record(id, .skipped, day: today)`，和 A 同一次條件寫入。同一個小孩的扣星與退回會一起被判，淨額 0。
4. 診斷：`noteCreatorRound` 的 parts（`SVC:2011-2028`）加 `heldResolved=<n>`（planner 回傳一份筆數）。
5. 為什麼是 90 天：vault 與刪除紀錄 30 天；再留 60 天給「成員裝置上還沒按的兩段式刪除卡」（假設 3）與晚到的鏡射。3b 已經讓新事件不被擋，3a 不必急。

**3b　視窗替新事件保留預算（實作者 A）**

`uploadWindow`（`FC/MemberRecordStore.swift:854-900`）：記錄上已有的照樣全帶；之後的新事件迴圈改用 `effectiveCap = max(eventBytesCap, recordedBytes + uploadNewEventReserveBytes)`（新常數 32,000，約 110 筆，放 `:830-840` 一帶），整筆上限 `recordBytesTarget` 與 `deferContent` 規則不變。記錄上已有的不到 `cap − 32 KB` 時，結果和現在逐位元組相同。

**3c　「家長略過了 N 筆」不算小孩已不在的（實作者 A）**

`MemberOutboxResolution.resolve`（`FC/MemberOutboxNotices.swift:25-40`）加 optional `knownChildIds: Set<UUID>?`；`skippedIds` 只收小孩還在本機 store 的。`SVC:1333` 傳本機小孩 id（`family.profiles` 裡 role＝child 的）。移除照舊（`resolvedIds` 不變）。

規格：I5（`:623`）加第五種結局「指向已永久刪除小孩的成員事件，由建立者以略過結案（§4.5）」、§4.5 最後一列（`:641`）改寫（B 負責）；§2.4 視窗那句加保留預算（A 負責）；§9 F2 殘留由指揮官改寫。

```
 修後
 成員每輪：uploadWindow＝記錄上已有的全帶 ＋ 新事件至少 32 KB → 同一個 Apple ID 的新星星照常前進（3b）
 建立者第 N 輪：held(X) → X 永久刪除？（快照沒有、不 parked、沒有刪除紀錄、不在 extStarsWritten、
               成員快照沒有、墓碑 ≥ 90 天）→ 是 → extDecidedStarEvents 記 skipped（和 A 同一次寫入，3a）
 成員下一輪：pruneResolvedMemberOutbox 移除（所有 1.17 版本都會），不算進「家長略過」（3c）→ 記錄縮回來
```

### (d) 相容性
- 線上格式不變：`skipped` 是 1.17.0 起就有的決定（`FC/FamilyRecordExtras.swift:523-526`）；3b 的記錄仍是事件陣列。
- 混版本：
  - 新版建立者＋任何 1.17 成員：成員看到已決定就移除（1.17.0 起的 `pruneResolvedMemberOutbox`）；1.17.0–1.17.2 成員會把它們算進「家長略過了 N 筆」（文案不精確，資料面正確）。
  - 1.17.0–1.17.2 建立者：讀到 skipped → `skippedAlreadyDecided`；自己不會結案，只有 3b 生效。
  - 1.13／1.16 不讀 ext、不讀成員記錄。
- 閒置兄弟：skipped 的 id 在已決定裡留 120 天（還在 active 記錄上時 C1 保留更久）；閒置超過 120 天的 1.17.2＋兄弟用 upAt 規則丟掉；1.17.0／1.17.1 兄弟重送 → 建立者再判一次 held＋永久 → 再記 skipped。不會加星。
- 已決定清單的大小：每筆 21 B，極端情況 1,800 筆約 38 KB，仍在 §2.3 的整筆預算內（900 KB 縮減階梯照常）。

### (e) 情境測試

單元：
- B：`KTT/HeldEventResolutionTests.swift`（新）——六個條件逐一做反例（墓碑 89 天、有刪除紀錄、parked、在 extStarsWritten、成員快照有他、沒有墓碑）＋正例；建立者自己的事件不收。`CreatorPublishTests` 加一支整合：planner 寫出的已決定含那幾筆 skipped、A 不含、V 不變。
- A：`MemberRecordUploadWindowTests`——記錄上已有 2,100 筆（≈600 KB）、dataJSON 200 KB、新事件 300 筆 → 新事件收了 1 組以上、累計 ≤ 32,000 B、整筆 ≤ 900,000 B；記錄上已有的不到 480 KB 時結果和現在逐筆相同。`MemberOutboxSiblingResolutionTests`——小孩不在本機時 skipped 不累計、仍移除。

情境（B，新檔 `KTT/TimeTravelCreatorHousekeepingScenarioTests.swift`）：`testH4_4_eventsForAPermanentlyDeletedChild_areResolvedAndStopBlocking`
1. `bringUp(kidStars: 10)`；`kid2 = addKid(on: p.creator, stars: 0)`（G13）→ `creatorRound` → `memberRound`（成員有 kid2）。
2. `bulkFillOutbox(on: p.member, kid: kid2, count: 2,100)` → `memberRound`（記錄上第一窗約 2,047 筆 kid2 事件）。
3. `deleteChildOnCreator(kid2, on: p.creator)`（產品碼的刪除，`KTT/TimeTravelHarness.swift:534-539`）→ `creatorRound`。斷言 A 不含那些 id、已決定也不含（還沒到 90 天）、診斷 `held=` 大於 0。
4. `memberRound` → 成員收到墓碑；出現兩段式刪除卡時用 `deleteChildOnCreator(kid2, on: p.member)`（同一支 `confirmDelete`）確認 → `memberRound`。
5. `ageChildDeletion(kid2, byDays: 91)`（G14）。`creatorRound` 兩次（第一次 extStarsWritten 可能還帶著 kid2，第二次才結案）。斷言（**現況紅**）：`bulkServerDecided()` 對記錄上那 2,047 筆都是 `.skipped`；A 不含。
6. `memberRound` → 記錄上已無 kid2 事件、outbox 只剩沒上傳過的 53 筆；再「`memberRound`；`creatorRound`；`memberRound`」→ outbox 沒有 kid2 事件。
7. `adjust(+1, kid: kid1, on: p.member)` → `memberRound` → `creatorRound` → canonical kid1＝11。

（3b 的情境斷言——第 4、5 步之間新事件就送得上記錄——等 A、B 都合併之後由指揮官加在第 4 步後面；兩邊各自的 PR 只用單元測試釘 3b。）

骨架要補（B）：G13 `addKid`、G14 `ageChildDeletion`（第 5 節）。

### (f) 要改的既有測試
- `CreatorRouteTests.testConfirmingTheDeletionDropsTheParkedBaselineButKeepsHeldEventsForExpiry`（`:498` 起）：墓碑是當下、刪除紀錄還在 → 3a 不會結案，`held=2` 照舊成立，**斷言不必改**；說明裡「指到永久刪除小孩的事件保留到 90 天過期」只對建立者自己的事件成立，改說明。
- `RecentDeletionsModelTests.testHeldEventSurvivesDeletionAndLandsAfterVaultRestore`（`:512`）：vault 30 天內 → 不結案，不必改。
- `StarSimulator`／`StarSimulatorTests`：3a 是 planner 裡另一個函式，模擬器呼叫的 `recordDecisions` 沒變；仍要跑一次。

### (g) 工作量與風險
- 3a 約 1.5 天＋G13／G14 約 1 天＝**2.5 天**；3b 約半天；3c 約 2 小時。
- 風險：3a 中（不可逆）——判斷條件少一個就可能略過還會復活的小孩的星星；殘留：小孩在刪除 90 天後才被成員卡片［保留］或因編輯而復活（`KidHabitTracker/Services/PendingChildDeletion.swift:112-114` 的「刪除之後又被編輯」規則），那段期間成員送出的星星不會回來。3b、3c 低。

---
## 4. `.suspend` 長期成立（審查 P3-2）

### (a) 問題重述與位置

| 環節 | 位置 | 行為 |
|---|---|---|
| 讀取上限 | `FC/FamilyRoster.swift:40`（20）、`:44`（名單上限 40） | 一輪最多讀 20 位 |
| 待讀清單 | `FC/FamilyRoster.swift:81-93`、排序 `:120-127` | active 先，依 `lastSeenAt` 由舊到新 |
| `lastSeenAt` | `FC/FamilyRoster.swift:137-148`（1.17.1 第二輪 M12） | 記錄的 `modificationDate`，**不是**讀取時間 |
| 保留集合 | `FC/CreatorEventPins.swift:48-70` | 任何 active 成員不在待讀清單、被略過、三個桶子都不在、或身分拿不到 → `.suspend` |
| 修剪 | `FC/CreatorPublishPlanner.swift:751` → `FC/FamilyRecordExtras.swift:242-251` | `.suspend`＝A／已決定整輪不剪 |
| 容量 | `FC/FamilyRecordExtras.swift:446`（8,000） | 滿了 → `refusedAtCapacity` |
| 呼叫點 | `SVC:1704`（讀）、`:1862-1864`（算 pins）、`:2030-2034`（診斷時**另外重算**一次） | — |

兩個成因：(1) active 超過 20 位，一定有人沒讀 → 每輪 `.suspend`；(2) 某位一直讀不到（逐筆錯誤長期存在）→ 每輪 `.suspend`。

這次另外發現一個相關的**餓死**問題（審查沒寫）：`fetchTargets` 的註解說「成員超過 20 位時是輪流讀」，但 M12 之後 `lastSeenAt` 是記錄的修改時間，讀了也不會變。只要有 20 位以上 active 成員的記錄比較舊（閒置、idle），它們每輪都佔滿名額，記錄常更新的那幾位永遠排不進來，**內容與事件永遠不會被合併**（星星停在成員端）。觸發面一樣是 active 超過 20 位。

```
 現況（active 22 位：21 位 idle、1 位天天用）
 每輪：fetchTargets＝lastSeenAt 最舊的 20 位（全是 idle，讀了 lastSeenAt 也不變）
       → 天天用的那位永遠不在名單 → 它的事件永遠不套用（餓死）
       → CreatorEventPins：有 active 沒讀 → .suspend → A 不剪
 約 1 年：A 滿 8,000 → 全家新事件 refusedAtCapacity → 留在記錄上佔滿視窗 → 星星同步停住
```

### (b) 候選修法

| 候選 | 做法 | 取捨 |
|---|---|---|
| A　本機輪流讀＋保留記憶＋讀不到 30 天後不再擋（**建議**） | 見 (c) | 不加網路量；兩輪讀遍 40 位；餓死一起修；讀不到的成員有記憶就照樣受保護。全部是建立者本機狀態。代價是本機檔多一個區塊、規則多一條。 |
| B　一輪讀取上限改成 40（＝名單上限） | 改一個常數 | 最簡單，也修掉餓死；但最壞情況每輪多讀一倍（多數是幾 KB 的 idle 記錄，有內容的每筆 200–300 KB）；「某位一直讀不到」完全沒解。可作為 (4a) 的退路。 |
| C　讀不到超過 30 天就不保留、不記憶 | 一條規則 | 那位成員之後讀得到時，他記錄上 120 天前套用、已被剪掉的 id 會再套用一次（X1 回來）。不採用。 |

### (c) 建議方案（候選 A）

**F1　輪流讀（4a）**：`FamilyRoster.fetchTargets(lastAttemptedAt: [String: Date])`——active 依「這台上次嘗試讀他的時間」由舊到新（沒試過＝最前面；同時間再比 `lastSeenAt`、memberId），pending 照舊排後面、上限照舊 20。**無參數版本＝傳空字典＝和現在逐筆相同**（`FamilyRosterTests` 不必改）。每輪 ③a 讀完就把這一輪的待讀名單全部記成 now。active ≤ 40 → 至多兩輪讀遍（每輪選最久沒試過的 20 位，是標準的輪流）。

**F2　保留記憶（4b）**：建立者本機記 `memory[memberId] = (ids, readAt)`：
- 這一輪 found、身分驗過、名單 active 的成員 → ids＝記錄上解得出來的事件 id（含 needsUpgrade 那一種，同現行 `:65-68`），readAt＝now；
- missing → ids＝[]、readAt＝now（記錄不在，沒東西可保留）；
- 被略過、沒排進來 → 記憶不變；身分不符 → 記憶不變（同現行「不算」）；
- 不再是 active 的成員 → 從記憶刪掉。

保留集合＝這一輪的候選 id（現行）∪ 這一輪沒讀到的 active 成員的記憶 id。

**F3　判定（4c）**：`CreatorEventPins.decide(roster:, targets:, batch:, plan:, state: PinState, now:) -> PinDecision`（`pinning`、新的 `state`、診斷）：
- 這台身分拿不到 → `.suspend`（同現行，暫時性）。
- 每位 active 成員：這一輪讀到 → OK；沒讀到但有記憶 → 用記憶；沒讀到、沒有記憶 → 記 `firstMissedAt`（第一次沒讀到的時間），未滿 30 天 → `.suspend`，滿 30 天 → 不擋（`lapsed`，保留集合裡沒有他的 id）。讀到一次就清掉 `firstMissedAt`。
- 現有三參數的 `make(roster:batch:plan:)` 保留成「空狀態、targets＝`roster.fetchTargets`」的包裝——現有 `CreatorEventPinsTests` 不必改。

**F4　呼叫點**（`SVC` 建立者路線）：
- 回合開頭和 `store.loadMirror` 同一處（`:1617-1626`）讀一次 `PinState`。
- ③a（`:1700-1705`）用 `roster.fetchTargets(lastAttemptedAt:)` 讀，把「真的讀了哪些名字」存在這一輪的變數裡（衝突重試沿用，和 `fetched` 一樣只在第一次嘗試取）。
- `build` 裡用 `decide` 算 `eventPinning`，存一份到 `lastPinDecision`（和 `lastPlan` 同一種寫法）。
- 發布成功後（`:1904-1931` 之間，`CreatorPublishCommit.commit` 之後、`noteCreatorRound` 之前）存回新的 `PinState`。發布失敗不存（和鏡像一樣「只記成功的那一輪」；下一輪會重讀同一批）。
- `noteCreatorRound`（`:2030-2034`）改用 `lastPinDecision` 的診斷，不再自己重算（重算用的待讀名單會不同）。

**F5　診斷**：`pins=suspend`（附原因 `unread`／`no-identity`）、`pins=memory:<n>`、`pins=lapsed:<n>`。不加畫面文字：讀不到的成員在名單上本來就會因為 `lastSeenAt` 超過 30 天顯示「久未同步」（`FC/FamilyRoster.swift:109-116`）。

**F6　本機檔**：`CreatorSyncStore.StoredFile`（`FC/CreatorSyncStore.swift:229-235`）加 optional `pins: StoredPinState?`＝`{ lastAttemptedAt: [memberId: Date], memory: [memberId: { ids: Data（16 B 一筆打包）, readAt: Date }], firstMissedAt: [memberId: Date] }`。`saveMirror` 是讀-改-寫整個檔（`:174-180`），新欄位會被保留——實作時要確認 `recordDecision`、`clearApprovals` 也是。`clear(code:)` 照舊整檔刪（離開、只清這台、刪家庭都會清）。最壞情況 40 位×約 3,600 筆×16 B ≈ 2.3 MB；實務上 active 記錄多半只帶幾十筆。

**正確性論證**（寫進 I3）：A 裡的 id e 若還在某一筆 active 記錄 R_m 上，而 R_m 這一輪沒讀到——
- e 在上次讀到 R_m 時就在上面 → 記憶有它 → 保留；
- e 是之後才寫上 R_m 的 → 成員裝置寫它時 e 若已在 A，`mergeEvents` 會濾掉（`FC/MemberRecordStore.swift:735-749`），所以只可能是「成員寫上之後，同一個 id 才從別處（另一位成員或建立者自己做了同一個動作）被套用」。輪流讀之下 R_m 至多兩輪就會被讀到，e 進入候選而被保留。只有 R_m 從那之後一直讀不到 120 天以上才會漏——殘留。

```
 修後（active 22 位）
 第 k 輪：讀「上次嘗試最久以前」的 20 位 → 記憶更新 → 保留＝候選 ∪ 另外 2 位的記憶 → .keep → A 照常修剪
 第 k+1 輪：讀另外 2 位＋18 位 → …（兩輪讀遍；天天用的那位不再餓死）
 某位一直讀不到：有記憶 → 照記憶保留、照常修剪；沒記憶 → 30 天內 .suspend、之後 lapsed（診斷看得到）
```

### (d) 相容性
- 全部是建立者本機狀態：名單 JSON、ext、成員記錄都不動。（刻意不放進名單：名單是 synthesized Codable，舊版建立者重寫時會丟掉不認得的 key。）
- 同一個 Apple ID 的多台建立者：各自輪流、各自記憶；修剪以這一次要寫的記錄上的 A 為底，誰寫都不會把別台剪掉的 id 加回來，C3（`restoringPinned`，`FC/CreatorEventPins.swift:79-95`）用各自的鏡像＋保留集合補回。新版裝置不 suspend；1.17.2 裝置照舊 suspend（不剪＝安全方向）；1.17.0／1.17.1 照天數剪（既有 X1 殘留）。
- 降版：舊 build 讀這個檔會忽略 `pins`、重寫時丟掉——回到現行行為。

### (e) 情境測試

單元（B）：
- `CreatorEventPinsTests` 新增：記憶補保留集合；沒記憶 30 天內 suspend、滿 30 天 lapsed；讀到一次清 `firstMissedAt`；removed 成員的記憶被刪；身分不符不更新記憶；needsUpgrade 的記錄 id 進記憶。
- `FamilyRosterTests` 新增：`fetchTargets(lastAttemptedAt:)` 兩輪涵蓋 40 位 active；空字典＝舊順序。
- `CreatorSyncStore`（可放 `CreatorPublishTests` 或新檔）：新欄位存取；沒有 `pins` 的舊檔解得出來；`saveMirror` 不會把 `pins` 洗掉。

情境（B，`KTT/TimeTravelCreatorHousekeepingScenarioTests.swift`）：
1. `testSuspend_moreThanTwentyActiveMembers_pruningResumesAndNobodyStarves`（現況紅）
   1. `bringUp`；`seedActiveMembers(count: 21, idle: true)`（G15，記錄修改時間設在 200 天前）；其中一位 `x` 的記錄帶一筆事件 x1（state active、沒有 dataJSON）。
   2. 第 0 天成員 `completeTask` → e；`memberRound`；第 1 天 `creatorRound` 兩次（讀遍 22 位；x1、e 進 A）；第 2 天 `memberRound`（e 從記錄拿掉）。
   3. 第 30、60、90 天各一次 `creatorRound`；第 121、122 天各一次。斷言：第 122 天之後 A 不含 e（**現況紅**：一直 suspend）；A 仍含 x1，canonical 不變（x 的記錄還帶著 x1；第 121 天那一輪 x 若沒排進來，就是靠記憶保留——漏了記憶，第 122 天讀到 x 時 x1 會再套用一次，canonical 多 δ）。
   4. 第 123 天成員再 `adjust(+1)` → `memberRound` → `creatorRound` 兩次 → canonical 含這 +1（**現況紅**：成員記錄 `lastSeenAt` 最新，永遠排不進前 20）。
   5. 斷言這幾輪的 `creatorRoundDiagnostic` 都不含 `pins=suspend`。
2. `testSuspend_oneMemberUnreadableWithMemory_pruningContinues`（現況紅）：G15 種一位 `y`（帶事件 y1）；第 1 天 `creatorRound`（y1 進 A、記憶建立）；第 2 天起 `gateway.setMemberFetchError(y 的記錄名, 一般錯誤)`（`KTT/FakeFamilyCloudGateway.swift:137`，非 unknownItem → 略過）；e 照上一支的節奏；第 122 天斷言 A 不含 e、含 y1；第 130 天清掉錯誤 → `creatorRound` → canonical 不變（y1 沒有重複套用）。
3. `testSuspend_unreadableWithoutMemory_suspendsThirtyDaysThenLapses`（現況紅）：y 從一開始就讀不到（沒有記憶）；第 29 天那一輪診斷含 `pins=suspend`；第 31 天之後含 `pins=lapsed:1`；第 152 天 A 不含 e。

骨架要補（B）：G15 `seedActiveMembers`、G16 `ageMirror` 一併推 `PinState` 的時間（第 5 節）。

### (f) 要改的既有測試
- `CreatorRouteTests.swift:1172` 的原始碼比對字串 `"fetchMembers(names: roster.fetchTargets)"`：呼叫點改成帶輪流參數後一定紅，**照新呼叫點更新字串**（它釘的是「成員記錄只在 ③a 讀一次」，語意不變）。
- `FamilyRosterTests.testFetchTargetsTakeActiveFirstAndCapAtTwenty`（`:259-280`）：無參數版本順序不變，斷言不改；說明裡「成員超過 20 位時輪流讀」改成指向新的有參數版本。
- `CreatorEventPinsTests.testMoreActiveMembersThanTheFetchLimitSuspendsPruning`（`:48-57`）等：三參數包裝＝空狀態，結果仍是 `.suspend`，不必改斷言；說明補一句「有記憶時見新測試」。

### (g) 工作量與風險
- F1 約 2 小時，F2／F3 約 1 天，F4–F6 約半天，G15／G16 約半天，測試約半天。合計 **2.5 天**。
- 風險：中。保留集合算少（記憶沒用上、lapsed 判得太早）＝X1 回來；算多只是 A 變大。輪流讀只改讀的順序，不影響合併順序（`MemberMergeGate` 依記錄修改時間 fold）。

---
## 5. TimeTravelHarness 要補的能力（彙總）

骨架的設計照舊是「時間往前走＝把已存的時間往回推」。每一項寫明負責人與位置，避免兩人改到同一段。

| # | 能力 | 誰需要 | 負責 | 放在哪裡 |
|---|---|---|---|---|
| G11 | `departThisDevice(_:confirmUnsent:beforeRetire:)`：`switchTo(d)` → `d.service.makeDeparture(code:)` → `prepare { syncAndWait }` → 需要確認而 `confirmUnsent` 為假就停 → 跑 `beforeRetire`（注入錯誤用）→ `retire()`。**不呼叫 `DeviceLocalWipe`**（它會清行程共用的東西）；之後劇本不再對 d 跑 round。`drainCleanup(on:asLeftDevice:)`：`switchTo(d)` 後呼叫 `d.service.retryPendingMemberRecordCleanup()`；`asLeftDevice` 為真時暫時拿掉 UserDefaults 的 `familyCode`（真機離開後代碼已清，否則 D3 會把 detach 項目當成「又加入同一家」而跳過），呼叫完放回。`queuedCleanups(on:)` 讀那台的 `PendingMemberRecordCleanup`（它已經是 per-device key，`KTT/TimeTravelHarness.swift:146`） | 1 | A | 新檔 `KTT/TimeTravelHarness+Departure.swift` |
| G12 | 兄弟成員各有自己的識別碼：`bringUpWithMemberDeviceId(_:)`（`stageA` → `assignDeviceId(_, to: p.member)` → `activateMember` → `approveMember`，三者都是既有公開函式）；`joinDistinctSibling(of:deviceId:)`（`joinSiblingOfMember` → `assignDeviceId` → `memberActivation(expecting: .secondDevice)`，**不傳** deviceTag，讓它取 `service.memberDeviceTag` → 一輪） | 1、2 | A | 同上 |
| G13 | `addKid(on:stars:) -> UUID`：建立者用產品碼的資料面加一個小孩並跑一輪 | 3 | B | 新檔 `KTT/TimeTravelHarness+Housekeeping.swift` |
| G14 | `ageChildDeletion(_ kidId:, byDays:)`：只推**這個小孩**的刪除時間——伺服器 dataJSON 裡他的 profile 墓碑（推完要重算 `extDataHash`，否則 §4.7 會當成舊版覆寫）、每台本機 `Family.tombstones` 裡他的那一筆、extDeletionLogJSON 裡他的紀錄（`deletedAt`／`publishedAt`）、每台 vault 與 `CreatorDeletionStore` 裡他的項目（vault 的 `deletedAt` 在檔名裡，`FC/DeletionVault.swift:294-306`）。**只能推已經從所有 store 消失的小孩**：store 裡還有他時把墓碑推舊，下一次合併會照「刪除之後又被編輯」讓他復活。實作者先照產品碼的刪除路徑（`PendingChildDeletion.swift:84-110` 的 `confirmDelete`、`CreatorDeletionHooks`）確認實際會留下哪些東西 | 3 | B | 同上 |
| G15 | `seedActiveMembers(count:idle:events:)`：直接寫成員記錄（三者一致的身分欄位、activation、epoch＝伺服器的、`modificationDate` 可指定）與名單 active 項目（`FamilyRecordExtras.decode` → 加成員 → `encodedFields()` → `gateway.setRecord`），不經核准畫面；回傳各成員的記錄名 | 4 | B | 同上 |
| G16 | `TimeTravelAdapter.ageMirror` 一併推 `PinState` 的 `readAt`、`firstMissedAt`、`lastAttemptedAt` | 4 | B | `KTT/TimeTravelHarness.swift:904-913` |

骨架自測（各寫自己的）：A `testHarness_distinctSiblingTagsAreBothOnTheRecord`（兩個代號都在、各自成員路線不需要檢視）；B `testHarness_ageChildDeletionMovesOnlyThatChild`（其他實體的墓碑時間不變、`extDataHash` 和 dataJSON 對得上、建立者下一輪沒有 §4.7 卡）。

---
## 6. 建議實作順序與分組

### 分組
- **實作者 A：成員端**。順序：G11、G12 → **1**（D1 → D2／D3 → D4／D5 → D6）→ **2**（E1 → E2／E3）→ **3b** → **3c**。1 先做：它是最高優先，而且 2 的情境（舊版兄弟刪記錄）在 1 修好之後才看得出「只剩舊版路徑」。
- **實作者 B：建立者端**。順序：G13、G14 → **3a** → G15、G16 → **4**（F1 → F2／F3 → F4–F6）。
- 兩組可以平行。合併順序 **A 先、B 後**（A 修的是會掉內容與重複加星的 P2-1；B 合併時重跑相關類別）。3b 的情境斷言等兩邊都合併後由指揮官補（第 3 節 (e)）。

### 會碰到同一個檔案的地方，逐段劃分

| 檔案 | A 只動 | B 只動 | 注意 |
|---|---|---|---|
| `FC/MemberRecordStore.swift` | `MemberWriteInputs`（`:627-681`，加 `forcedEventIds`）；`plan` 的視窗呼叫（`:784-789`）；`uploadWindow`（`:854-900`）與新常數（`:830-840` 一帶）；`MemberRecordPlanner.departure`（新，`unchanged` `:929-937` 之後）；`RetireReason`／`retire`／`retireMine`／`drainCleanupQueue`（`:1051-1133`）；`PendingMemberRecordCleanup`（`:1158-1209`） | 不動 | B 用到的 `BatchFetch`、`fetchMembers` 都不改 |
| `FC/MemberDeparture.swift` | 全歸 A | 不動 | — |
| `FC/MemberActivationFlow.swift` | `writeInputs`（`:436-458`）；`performActivation` ④–⑥（`:748-814`） | 不動 | — |
| `FC/MemberOutboxNotices.swift` | `resolve`（`:25-40`） | 不動 | — |
| `SVC` | `makeDeparture`（`:1119-1121`）；成員路線 `pruneResolvedMemberOutbox` 呼叫（`:1333`）與函式本體（`:2163-2177`）；⑦ 之後撤佇列（`:1543-1560`）；`retryPendingMemberRecordCleanup`（`:2574-2580`，只多傳代號，**本體不能出現 familyCode**） | 建立者路線：回合開頭讀 `PinState`（`:1617-1626` 一帶）；③a 讀取（`:1700-1705`）；content 組裝（`:1853-1864`，`memberSnapshotChildIds`、`eventPinning`）；發布成功後存 `PinState`（`:1904-1931` 之間）；`noteCreatorRound` 的 parts 與 pins 診斷（`:2011-2034`） | A 不碰 `:1583-2060`；B 不碰 `:1325-1566`、`:2155-2200`、`:2530-2585` |
| `FC/CreatorPublishPlanner.swift` | 不動 | `CreatorRoundContent`（`:292-372`）；`plan` 的 `recordDecisions` 之後（`:676-680` 下方新增幾行）；`CreatorPublishPlan` 加 `heldResolved` 筆數 | — |
| `FC/CreatorEventPins.swift`、`FC/FamilyRoster.swift`（`fetchTargets` `:81-93`）、`FC/CreatorSyncStore.swift`（`StoredFile` `:229-290`）、新檔 `FC/HeldEventResolution.swift` | 不動 | 全歸 B | — |
| `Views/Parent/FamilySyncPrivacyView.swift`、`Localizable.xcstrings` | A（改一句；xcstrings 只在檔尾附加新 key、移除舊 key） | 不動 | B 這一案不新增文字 |
| `KTT/TimeTravelHarness.swift` | 不動（A 的工具全放 `+Departure.swift`） | `TimeTravelAdapter.ageMirror`（`:904-913`，G16） | — |
| `KTT/FakeFamilyCloudGateway.swift` | 不動 | 不動 | 需要的錯誤注入（`setErrorOnce`、`setMemberFetchError`）都已經有 |
| 測試檔 | 新檔 `TimeTravelDepartureScenarioTests.swift`、`TimeTravelHarness+Departure.swift`；加測試到 `MemberDepartureTests`、`MemberRecordStoreTests`、`MemberRouteTests`、`MemberActivationTests`、`MemberRecordUploadWindowTests`、`MemberOutboxSiblingResolutionTests` | 新檔 `TimeTravelCreatorHousekeepingScenarioTests.swift`、`TimeTravelHarness+Housekeeping.swift`、`HeldEventResolutionTests.swift`；加測試到 `CreatorEventPinsTests`、`FamilyRosterTests`、`CreatorPublishTests`；`CreatorRouteTests` 只改 `:1172` 的字串 | **兩人都不要改** `TimeTravelLongIdleScenarioTests.swift`、`TimeTravelSyncScenarioTests.swift` |
| `KidHabitTracker.xcodeproj/project.pbxproj` | xcodegen | xcodegen | 兩邊都加新檔，合併時重跑 `xcodegen generate`，不要手解 |
| `SYNC_1.17_SPEC.md` | §2.4 `starEventsJSON` 列（`:264`）、§3.1 步驟 7（`:355-360`）、§3.5 第一列（`:473`）、§4.4 I3 殘留那一行（`:608`）、§6.2 第 4 步（`:943`）、§6.5 那一句（`:984`） | §3.2 步驟 3a（`:382`）；§4.4 I3：在 `:611`（「A 到上限時…」）之後**新增**一行寫保留記憶與 lapsed（不要改 `:607`）；I5（`:623`）；§4.5 最後一列（`:641`） | §9 表格每一列是一整行、F1 與 F2 相鄰：**兩人都不改 §9**，各自把要補的文字寫在實作報告，由指揮官合併後一次補（A：F1、F13、F14；B：F2） |
| `SYNC_REVIEW_2026-10-30.md`、`docs/1.17.2/*` | — | — | 指揮官合併後更新 |

### 每一項完成時要跑的測試類別（序列參數，不跑全量；全量留到合併後統一跑）
- A：`MemberDepartureTests`、`MemberRecordStoreTests`、`MemberRouteTests`、`MemberActivationTests`、`MemberActivationKeepStarsTests`、`PreActivationStarRestoreTests`、`MemberRecordUploadWindowTests`、`MemberOutboxSiblingResolutionTests`、`StarEventOutboxTierTests`、`FamilyMembershipTests`（佇列跨家庭保留那一支）、`TimeTravelLongIdleScenarioTests`（X1-b 不可變紅）、`TimeTravelSyncScenarioTests`，加上新類別。
- B：`CreatorEventPinsTests`、`FamilyRosterTests`、`CreatorPublishTests`、`CreatorRouteTests`、`HeldChildDeletionTests`、`CreatorDeletionRouteTests`、`RecentDeletionsModelTests`、`MemberMergeGateTests`、`TimeTravelCreatorSiblingScenarioTests`、`TimeTravelLongIdleScenarioTests`（X1-a 不可變紅）、`TimeTravelSyncScenarioTests`，加上新類別。
- 星星性質測試（`StarSimulatorTests`，2,000 個序列）：A、B 合併前各跑一次（2 改了啟用時的 outbox 移除；3a 改了已決定；4 改了修剪）。

### 工作量總表

| 項 | 實作者 | 估計 | 風險 |
|---|---|---|---|
| 1　P2-1 | A | 2.5–3 天（含 G11／G12） | 中（隱私與重複加星兩頭） |
| 2　§6 視窗 | A | 約 1 天 | 中低（`dropped` 是 F2 關鍵） |
| 3b 保留預算＋3c 提示 | A | 約 0.75 天 | 低 |
| 3a 建立者結案 | B | 約 2.5 天（含 G13／G14） | 中（不可逆略過） |
| 4　`.suspend` | B | 約 2.5 天（含 G15／G16） | 中（保留集合算少＝X1） |

A 合計約 4.5 天，B 合計約 5 天。B 若先做完，可以接手 A 的 3c（`MemberOutboxNotices` 與 `SVC:2163-2177`），但要先和 A 約好。

---
## 7. 已知殘留（實作完成後寫進規格 §9 與 PR 說明）

1. 舊版（1.17.0–1.17.2）成員裝置「離開／只清除這台」照舊整筆刪除共用記錄（佇列只認名字）：P2-1 與 §6 誤捨棄在那條路上仍存在；新版兄弟被迫重走 §6 時，第 2 節讓它至少寫得進去。不能用 minBuild 擋（不能改 Production appconfig）。
2. 同一個 Apple ID 的裝置沒走離開就消失（重置、刪 App、Keychain 換值）時，它的代號留在 activation 上；最後一台真正的裝置離開只會摘自己的代號，留下一筆清掉 dataJSON 的孤兒（F14：與 §3.5「換 Apple ID、刪 App」同級）。名單 30 天後顯示「久未同步」，家長可移出。
3. 3a 判定「永久刪除」之後是不可逆的略過：小孩在刪除 90 天後才被成員卡片［保留］或因編輯而復活，那段期間成員送出的星星不會回來；1.17.0–1.17.2 成員會把它們算進「家長略過了 N 筆」。
4. 3a 只在新版建立者生效；舊版建立者只能靠 3b 的 32 KB 保留預算讓新事件前進，held 事件仍佔著記錄（每 30 天重寫一次）。墓碑已被 180 天修剪的 held、malformed、沒人處理的舊世代確認卡都不自動結案。
5. 4 的記憶有空窗：成員在上次讀到之後才寫上、同一個 id 又剛好從別處被套用、接著那筆記錄連續讀不到 120 天以上，仍會重複套用一次；從沒讀到過的成員 30 天後 lapsed，他的記錄上若有別台建立者套用過的 id，同樣可能重複。
6. 前一案與審查的其他殘留不在這一案範圍、仍然存在：P3-6（視窗滿時上傳狀態顯示「已是最新」）、P3-7（關閉期間只清除這台不盤點 journal）、P3-8（移出超過 120 天再允許）、P3-9（舊版留下的 expired 沒有 upAt）、P3-3（降版看不到封存檔）。
