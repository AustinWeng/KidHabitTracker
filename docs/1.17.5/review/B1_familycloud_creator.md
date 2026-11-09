FAIL

# 區塊 B1：FamilyCloud 建立者側 — 唯讀靜態審查（1.17.5 (15)）

審查者：fresh Fable 5.1 agent（未參與實作）。審查基準：worktree `/Users/austinweng/Library/Caches/claude-kht/review-1175/` 的實際程式碼；規格只拿來對照，程式與規格不一致才算發現。沒有修改任何檔案、沒有 git 操作、沒有 build。

結論一句話：建立者 read-merge-write 迴圈的核心保證（基準取伺服器值、V 與 A 同一次條件寫入、先寫成功再改本機、journal 先於合併）在程式碼上成立；找到 **一條會讓星星靜默重複加的時序**（kill switch 關閉那一刻，同一個 Apple ID 的另一台建立者裝置在衝突重試時用「已經寫成關」的記錄繼續走完建立者發布），列為阻擋級。其餘是疑點與建議。

---

## 阻擋級

### B1-P1-1　衝突重試拿到「已寫成關」的記錄仍走完建立者發布，和關閉那一輪的 1.16 上傳疊加 → 星星重複加（F1，無卡片）

- 位置：`KidHabitTracker/Services/FamilyCloud/CreatorPublisher.swift:132-139`（serverRecordChanged 分支只換 `record` 就回到迴圈開頭）、`CreatorPublisher.swift:112`（`CreatorServerState` 不看 `extras.syncState.on`）、`CreatorPublishPlanner.swift:619-826`（`plan` 全程不檢查開關）；對照 `CloudKitSyncService.swift:2148-2182`（關閉那一輪的 state-only 寫入把交代不出來的小孩「照 1.16 上傳、不結算」，`LegacyUploadSettlement.writePlan` 於 `writesSwitch == true` 時一律 `.stateOnly`）。
- 問題一句話：整輪只在回合開頭（`noteFamilySyncGate`，`CloudKitSyncService.swift:946-954`）判一次 `effectiveOn`；之後衝突重試讀到的較新記錄若已被另一台建立者寫成 `extSyncState.on == false`，planner 照常套用成員事件與自己的 outbox 並寫出 V／A，而那一台「關」的寫入已經用最後寫入者勝把這台鏡射過去的星星值上傳進 dataJSON。
- 觸發情境（裝置順序）：
  1. 同一個 Apple ID 兩台建立者裝置 A、B，雙向開著。B 在本機替小孩加 3 顆（`PointsService` 直接改本機值，事件進 B 的 outbox，尚未發布）。私有庫鏡射把 B 的 +3 帶到 A 的本機 store（幾秒到幾分鐘）。
  2. Austin 在 Console 把 `memberSyncEnabled` 改成 0。A 回到前景、AppConfig 讀到新鮮可信的 0 → `effectiveOn == false`、`creatorStateWrite == off` → 走 1.16 那一段 ＋ state-only 寫「關」（`CloudKitSyncService.swift:716-723、777、816-851`）。A 自己沒有待結算事件，小孩的值和伺服器基準不同（含 B 的 +3）→ `settle` 判 `unexplained`（`CreatorPublishPlanner.swift:1036-1042`），`writePlan` 回 `.stateOnly` → **+3 以 1.16 LWW 寫進 dataJSON，A 裡沒有 B 的事件 id**（這是 §7.3 關閉那一輪的既定行為）。
  3. B 幾乎同時回到前景，但 B 的 AppConfig 快取還在一小時內、內容是「開」（或 B 離線讀不到新的）→ B 讀到的記錄還是開 → `effectiveOn == true` → 建立者路線。B 讀成員、合併、算 plan、送條件寫入，**晚 A 一步** → `serverRecordChanged`。
  4. B 重試：`record = fresher`（A 剛寫的、`on == false`、dataJSON 已含 +3），`CreatorServerState` 建得出來，`build` 重跑，planner 以 B＝A 上傳的值（已含 +3）為基準，B 的 outbox 事件 id 不在 A → 再套一次 → V ＝ 基準 ＋ 3 → **小孩多 3 顆**，寫入成功。`syncStateToWrite` 是 nil（B 的快取不新鮮），所以記錄維持「關」，B 下一輪走 1.16，不會再看到這件事。
- 影響：canonical 永久多出 δ；成員與另一台都採用。B 本機 `applyStarsToLocalStore` 的 §4.8 比對擋不住：canonical 的 `starsUpdatedAt` 正是 B 鏡射過去的時鐘（`StarEventLedger.isUnexplained` 以「本機時鐘＝canonical 時鐘」放行，`StarEventLedger.swift:899`），B 本機也被改成多 3 顆。沒有任何卡片（A 的寫入已更新雜湊，§4.7 不會標）。
- 為什麼不是 §9 已列的殘留：§4.5 第 3 列「兩台建立者同時套用同一批事件 → 另一台從較新記錄重算，那些 id 已在 A」只在**兩台都在開的狀態**才成立；§7.3「開啟變成關閉」假設所有裝置「下一輪」停止，沒有處理「同一輪內另一台已寫成關」。§7.3 結算表的「低於 minBuild／不更新雜湊」那條保護只在 `recordStaysOn` 時生效，關閉那一輪刻意不套（因為預期之後「重開一定換世代」，但 B 的套用發生在換世代之前）。
- 發生機率：低（需要兩台同 Apple ID 建立者、kill switch 剛切換、鏡射已到、兩台在同一個幾秒窗口內各跑一輪且 B 輸掉條件寫入）。但一旦發生是靜默的數字錯，且 kill switch 正是出事時才會按的開關。
- 建議修法方向：在 `CreatorPublisher.publish` 的重試分支（或 `CreatorServerState.init`）加一道守門：較新記錄的 `extras.syncState?.on == false`、而這一輪 `context.syncStateToWrite?.on != true` 時，丟 `.stopped`（或新 case `switchedOffMidRound`），讓這一輪什麼都不寫、下一輪照 1.16 走；順便在 `CreatorPublishTests` 補 `setConflicts(1, serverFields: [extSyncState: off])` 的測試。這和 §7.3「任何一台讀到關就立即停止」的精神一致。

---

## 疑點

### B1-Q-1　ext 欄位解碼失敗時 fail-open：`extAppliedStarEvents`／`extDecidedStarEvents` 長度不對 → 以空集合寫回 → A 被洗掉 → 成員記錄上的舊事件全部再套一次（信心：機制 高／觸發機率 低）

- 位置：`FamilyRecordExtras.swift:79-87`（解不開只記 issue，`unpack` 回空集合）、`FamilyRecordExtras.swift:149-150`（`encodedFields` 對集合類欄位「空集合也寫出去」）、`CreatorPublishPlanner.swift:683-686`（`extras.applied = pinned.applied`＝記錄上解出來的那份，再 insert 新的）、`CreatorPublishPlanner.swift:858-882`（state-only 同樣整份寫回）。`decodeIssues` 在建立者路線只用於 `heldTombstones`（`CloudKitSyncService.swift:1799`）；`LegacyUploadSettlement.settle` 有守（`CreatorPublishPlanner.swift:1045-1051`），但那只是結算這一小段。
- 情境：記錄上的 `extAppliedStarEvents` 任何原因不是 20 的倍數（寫入中斷、Console 手改、未來版本換格式），下一輪建立者讀到 → A 解成空 → 這一輪 V ＝ B ＋ Σ（所有還在成員記錄與 outbox 上、本來已套用過的事件）→ 重複加星，並把空的 A ＋ 這一輪新增的寫回。`AppliedMirror` 的還原只在「extEpoch 不存在」時觸發（`CreatorPublishPlanner.swift:154-168`），這裡 epoch 還在、走 `.keep`，鏡像不會補回。
- 同類：`extDeletionLogJSON`／`extHeldTombstonesJSON` 解碼失敗寫回 `[]`（`FamilyRecordExtras.swift:157-162`）：held 清單被洗掉後延遲跳過、直接進兩段式卡（不丟資料）；deletionLog 洗掉會讓「最近刪除」清單在別台消失、續帶暫存的壽命判斷（`carryableChildIds`）失效。
- 怎麼驗證：單元測試餵 `CreatorServerState` 一筆 `extAppliedStarEvents` 為 19 bytes 的記錄，再跑 `CreatorPublishPlanner.plan`，看 `fields[extAppliedStarEvents]` 是否只剩這一輪新增的；目前只有 `FamilyRecordExtrasTests:196-198` 驗 `isWellFormed`，沒有驗寫回。
- 建議方向：這三個欄位任一解不開時，建立者路線與 state-only 都 fail-closed（丟 `noBaseline` 類錯誤、顯示診斷），比照 `settle` 的守門；或至少 `encodedFields` 對「解碼時有 issue 的欄位」不寫（保留伺服器原值）。

### B1-Q-2　建立者記錄器在換世代那一輪先用舊 epoch 啟用，同一輪 await 期間家長加的星會變成舊世代事件（信心 中；規格視為已知取捨）

- 位置：`CloudKitSyncService.swift:1646-1649`（發布前用 `gate.extras.epoch` 啟用）→ `CloudKitSyncService.swift:1967-1968`（寫入成功後才換成 `outcome.epoch`）。
- 情境：Austin 在開著時把 generation 加 1，建立者這一輪 `decideEpoch` 回 `.rotate`。發布的 await（讀成員、合併）期間家長在這台加星 → 事件帶舊 epoch → 下一輪 `needsConfirmation`（預設略過）；本機值已含 +δ，canonical 沒有 → §4.8 判無法解釋 → 再出一張卡。方向是「少加、要家長按兩張卡」，不是重複；規格 §4.9 把「開著時加 generation 的換世代」列為放行項。
- 怎麼驗證：TimeTravel 情境：開著時 bump generation，建立者回合中（`FakeFamilyCloudGateway` 的 await 鉤子）記一筆事件，看它下一輪是否上舊世代卡。
- 建議方向：`build` 閉包拿到 `state.epoch` 時若與啟用中的 session 不同，先 `activateCreatorRecorder(epoch: state.epoch)`（寫入失敗時下一輪再換回記錄上的 epoch，事件照樣會被 `.keep` 的 epoch 判成舊世代——所以也可以選擇維持現狀、只補文案）。

### B1-Q-3　容量階梯縮到 14 天時，續帶暫存（`extStarsWritten` 的 parked 小孩基準）壽命跟著從 30 天縮成 14 天（信心 中）

- 位置：`CreatorPublishPlanner.swift:746-749`（deletionLog 以 `budget.deletionLogRetentionDays` 修剪）→ `:785-791`（`carryable = carryableChildIds(in: extras.deletionLog)`）。`FamilyRecordBudget.shorterDeletionLog`（`:36-38`）把紀錄縮到 14 天。
- 情境：記錄接近 900 KB 時踩第一階；另一台建立者 park 的小孩（這台不認得、靠續帶）在第 15–30 天被丟掉暫存；那一台之後按［保留］時 B 沒有他 → (g) 中和成 0（PR6b 的 F2 邊角重現，只在容量壓力下）。vault 本身仍是 30 天（`DeletionVault.retentionDays`），兩個壽命不一致。
- 怎麼驗證：planner 單元測試以 `.shorterDeletionLog` 餵一筆 20 天前的 profile 刪除紀錄 ＋ 不認得的 `recorded` 小孩，看 `carriedForward` 是否仍包含他。
- 建議方向：`carryable` 用 `DeletionLogEntry.retentionDays`（30）另算一份、不用縮過的那份；或階梯只縮非 profile 的紀錄。

---

## 建議（不影響 PASS／FAIL）

- B1-S-1　`CreatorDeletionStore` 的 journal 區段沒有修剪：`deletedAt` 超過 30 天（或被 200 筆上限擠掉）的項目永遠不會出現在 `publishedJournalEntries`（`CreatorPublishPlanner.swift:806-810` 只看最後留在記錄上的鍵），所以 `clear(written)` 永遠清不到它們，每輪重算一次、檔案只增不減；「最近刪除」會長期多出 `.expired` 列（`RecentDeletions.swift:169-180` 把 journal 併進列）。建議 `record` 或 planner 成功後順手丟掉超過保留期的 journal 項目。
- B1-S-2　`mergeDeletionLog` 的決定更新退路只吃「還沒決定」的同 (id, kind) 紀錄（`CreatorPublishPlanner.swift:580-583`、`PendingPublishJournal.swift:285-293`）：別台已把那筆記成 `kept`、這台又以重蓋後的 `deletedAt` 記 `deleted` 時，會多出第二筆同小孩不同決定的紀錄，「最近刪除」兩列並存。可考慮讓退路也接受已決定的那筆並覆蓋 decision（最後決定為準）。
- B1-S-3　`LegacyAlertMimic.learn`（`LegacyAlertMimic.swift:79-83`）把「記錄上 deviceName 等於學到的值」也算看見——因為沿用後是這台自己每輪寫上去的，180 天遺忘實際上永遠不會到（程式註解有寫明）。這是刻意的；建議在設定頁的舊版裝置清單提供「忘掉這台」的手動出口，否則 ≤1.7 裝置淘汰後 §4.7 卡上永遠顯示它的識別碼。
- B1-S-4　`AppConfigReader.refresh`（`AppConfigSwitch.swift:484-490`）：`appconfig-v1` 被刪除（unknownItem）時快取成 `unverifiable`、保留 `lastKnownMinBuild`，`effectiveOn` 因記錄上 `on == true` 而維持開（`AppConfigSwitch.swift:151-155`）。與規格 §7.3「驗證不通過的 AppConfig 不能拿來關」一致，但等於「刪掉記錄」不是 kill switch；runbook §7.4 應明寫只能改 0、不能刪。
- B1-S-5　`FamilyRecordBudget` 只縮 ext，`dataJSON` 本身接近 1 MB 時四階都無效，最後由 CloudKit `limitExceeded` 丟錯（`performSync` 一般錯誤處理接）。不是靜默，但設定頁只會看到「同步失敗：…」；建議 `FamilySnapshotSizeCheck` 的警示在建立者路線也接到 `creatorRoundDiagnostic`。

---

## 逐項檢查

### 1. 建立者 read-merge-write 迴圈與條件寫入
- 期望：衝突重試以重讀到的那版為底重算；寫成功才改本機；journal 不因重試或中途被殺而漏記或重套；App 在寫入中途被殺能恢復。
- 實際：
  - `CreatorPublisher.publish`（`CreatorPublisher.swift:103-141`）每次嘗試都在迴圈內重建 `CreatorServerState`（B、ext、epoch 全部取自這一次的記錄，`CreatorPublishPlanner.swift:122-177`）、重呼叫 `build`（重新合併、重新匯出）、重算 `plan`；`CreatorPublishOutcome` 的 init 是 `fileprivate`，只有成功分支做得出來，`CreatorPublishCommit.commit` 只吃它（`CreatorPublisher.swift:174-234`）。**符合**。
  - journal：`deletionStore.record` 在 `mergeRemoteChain` 之前、寫檔失敗整輪不合併不發布（`CloudKitSyncService.swift:1841-1846`）；重試時 `known.journal` 已含第一次寫下的項目、`preRound` 不重取（`:1666-1669、1797-1798`）；只有 commit 第 4 項用鍵清掉「真的留在記錄上的那幾筆」（`CreatorPublisher.swift:221-226`、`PendingPublishJournal.swift:144-151`）。「寫成功、journal 沒清」→ 下一輪 `mergeDeletionLog` 以整秒鍵去重、再清一次（`CreatorPublishPlanner.swift:567-603`）。**符合**。
  - 事件：「雲端寫成功、本機沒記」→ 下一輪 canonical 已含 V 與 A，outbox 看到 id 在 A 就移除（`CreatorPublisher.swift:194-207`），`ownExpected` 以套用前的 A 計算（`CreatorPublishPlanner.swift:660-677`）所以本機值對得上、直接採用 V。「本機記了、雲端寫失敗」→ outbox 不動、本機星星不改（型別保證）。**符合**。
  - 家長決定：`OldGenerationDecisions` 綁 epoch、成功後只移除 consumed（`CreatorSyncStore.swift:202-217`）；名單決定佇列成功後才出清（`CloudKitSyncService.swift:1972-1983`）。**符合**。
  - 缺口：重試分支不看較新記錄的 `extSyncState.on`（B1-P1-1）。
- 結論：**FAIL（B1-P1-1）**；其餘符合。

### 2. 刪除紀錄與墓碑修剪
- 期望：A／已決定的修剪不剪掉仍在 active 成員記錄上的 id；held 事件的結案條件與 §4.5 最後一列一致、不誤結案；vault 復原只走種子。
- 實際：
  - A 修剪：`CreatorEventPins.decide`（`CreatorEventPins.swift:134-209`）這一輪候選 id ∪ needsUpgrade 記錄上的 id ∪ 沒讀到者的記憶；只收 active、身分驗證過；沒讀到且無記憶 30 天內 `.suspend`；身分拿不到 `.suspend`。`extras.prune(pinning:)`（`FamilyRecordExtras.swift:242-251`）在 `.suspend` 時 A／已決定都不剪。C3 以鏡像補回舊版剪掉的 id（`CreatorEventPins.swift:292-308`，只補同 epoch、保留集合內、鏡像有的）。**與 §4.4 I3 一致**；殘留（lapsed、120 天讀不到）規格已列。
  - 刪除偵測：`CreatorDeletionDetector.newDeletions`（`CreatorDeletionDetector.swift:124-154`）(A) 在 preRound ∪ canonical 找實體、時鐘取三者最大值、整秒標記贏平手、「只在 canonical 有而本機自己的標記就殺得掉」不算；(B) journal ∪ 記錄紀錄 ∪ held（含 5 分鐘容許）∪ 決定（(id, kind) ＋ 5 分鐘容許）。`HeldTombstoneFilter.reconcile`（`:321-376`）以記錄重建、撤銷補決定、兩邊都有取較早 `heldUntil`；`strip`（`:381-406`）只剝成員快照不動 canonical；到期重蓋時間戳（`:411-416`）。**與 §3.2 (h)、§5.4、§6.3-6.4 一致**。復活檢查：成員舊記錄帶著已被［保留］的標記 → (A) 實體時鐘已晚於標記 → 不殺、不記；已 180 天被 canonical 剪掉的標記 → 實體兩邊都沒有 → 不算。
  - held 事件結案：`HeldEventResolution.permanentlyGone`（`HeldEventResolution.swift:79-93`）七條件全部成立才結案，只收成員事件；planner 在刪除紀錄合併修剪**之後**呼叫，`starsWrittenBefore` 用寫入前記錄上的（`CreatorPublishPlanner.swift:756-768`），記 skipped 前再檢查不在 A／未決定。**與 §4.5 最後一列逐條一致**。「別人還沒讀到」的誤結案：條件 7（held 事件 `at` 晚於墓碑就不結案）＋ 條件 5（合併鏈成員快照有他）擋住，殘留（按了保留後一顆都沒記）規格已列。
  - vault 復原：`RecentDeletionsModel.restore`（`RecentDeletions.swift:562-572`）種子只取 `mirror.starsWritten[id]`，沒有就 `needsSyncFirst`；`VaultRestoreBuilder` 以種子覆寫三欄、時鐘用種子的（`:297-311、314-334`）；檔內無 `currentStars +=`／事件記錄（註解與 `RecentDeletionsModelTests` 原始碼比對守住）。**符合**。
  - 兩段式卡決定掛鉤：`CreatorDeletionHooks.noteChildDecision`／`vaultChildBeforeConfirmedDelete`（`PendingChildDeletion.swift:151-212`）以 `store.exists(code:)` 守門、cascade 前重寫 vault、`canonicalStars` 取鏡像暫存。**符合**。
- 結論：**符合**；疑點 B1-Q-3（容量階梯縮短續帶壽命）、建議 B1-S-1／S-2。

### 3. 記錄大小與事件視窗
- 期望：接近 1 MB 時降級不靜默丟事件、不把等待中的事件剪掉。
- 實際：`planWithinBudget`（`CreatorPublishPlanner.swift:608-617`）以整筆 fields 的 byteCount（`:536-547`）≥ 900 KB 逐階往下：紀錄 14 天 → 保留期 90（接受窗口自動 60，`AppliedStarEventSet.acceptanceWindowDays`）→ `stopAbsorbing`（成員候選清空，但 `roster.absorbed` 不前進，`:718-725`，成員記錄下一輪照讀）。保留期縮短時 `.suspend`／`.keep(pins)` 仍保護記錄上的 id；`stopAbsorbing` 的事件仍留在成員記錄（I5）。A 到 8,000 上限時 `refusedAtCapacity`（`StarEventLedger.swift:715-716`）不進 A、留在記錄。接受窗口以成員記錄 `modificationDate` 計、建立者自己的 `serverSeenAt = now` 永不過期（`CreatorPublishPlanner.swift:631-633`），創作者 outbox 另由 90 天 `expire` 移進 `expired` 並提示（`CloudKitSyncService.swift:1632、2217-2219`）。**符合**：沒有靜默丟事件的路徑。
- 結論：**符合**；建議 B1-S-5、疑點 B1-Q-3。

### 4. 遠端開關與路由
- 期望：驗證失敗、記錄缺失、解析錯誤 fail-closed；全家一致切換不讓兩台互相覆蓋。
- 實際：
  - `AppConfigSwitch.verify`（`AppConfigSwitch.swift:86-105`）：建立者欄位缺 → impostor；`__defaultOwner__` 解不出 → unverifiable；最後修改者缺或解不出 → unverifiable；兩者任一不等於寫死的 Austin → impostor。`effectiveOn`（`:149-155`）：trusted 且新鮮的 0 立即關；`extSyncState.on != true` 關；從沒讀過 AppConfig 關；低於 minBuild 關。`AppConfigReader.refresh`（`:469-494`）：unknownItem／serverRejectedRequest → unverifiable（不能開也不能關）、離線不動快取。`FamilySyncRoute.decide` 第一行 `guard effectiveOn else { return .legacy }`（`FamilySyncRoute.swift:137`）、釘選不符 `.haltedPinMismatch`。`creatorStateDecision`（`:258-288`）只有新鮮可信才寫、記錄沒有 extSyncState 且 AppConfig 關 → 不寫；重開防護 `reopenNeedsNewGeneration`（`:296-304`）、generation 只往上；覆寫雙閘（環境＋允許名單，`:530-574`）、`.notReady` 整輪不做（`CloudKitSyncService.swift:708-712`）。只有 `isVerifiedCreator` 才寫開關（`:777、1021-1023`）。**fail-closed 成立**。
  - 切換時序：關閉方向靠「每一台讀到 trusted 0 立即關」＋建立者寫 off；開啟方向只靠建立者寫 on。兩台建立者裝置快取新舊不一時，同一輪內一台走 1.16、一台走建立者路線，條件寫入保證只有一台成功——但輸掉的那台重試時不重判開關（B1-P1-1）。
- 結論：**FAIL（B1-P1-1）**；其餘 fail-closed 符合；建議 B1-S-4。

### 5. 舊版相容
- 期望：1.7／1.16 混跑時不把舊版整包覆蓋當合法修改套用、不把新版成員事件判成舊版寫入；deviceName 沿用無例外路徑。
- 實際：
  - 舊版覆寫偵測靠雜湊不靠 deviceName（`FamilyRecordExtras.swift:185-189`、`CreatorPublishPlanner.swift:181-201`），逐小孩和 `extStarsWritten` 比、parked 暫存不誤報（只看 dataJSON 有的小孩）；偵測結果持久到 `LegacyOverwriteStore`（`LegacyOverwriteStore.swift:187-208`），卡片把家長選擇轉成 `adj:` 事件（`CloudKitSyncService.swift:1192-1216`）。舊版覆寫的 dataJSON 仍照 1.16 合併（LWW），星星由 §4.7 卡處理——與規格一致；成員事件不會被判成舊版寫入（成員寫不進 family-<code>）。
  - 版本探測在解碼前（`CreatorPublishPlanner.swift:124-126`），比這台新的記錄整輪不發布，衝突重試拿到的也一樣。
  - `LegacyAlertMimic`（`LegacyAlertMimic.swift:64-104`）只學 `version ≤ 3`、最後寫入者是自己（`__defaultOwner__` 或已知實名）、deviceName 非空且不是自己；兩條路線都用（`CloudKitSyncService.swift:1656、1661、803、841`）；`extWriter`、vaultRef、`foreignVaultChildIds` 一律用真實識別碼（`CreatorPublishPlanner.swift:211-213、516-522、787-789`）。不同 Apple ID 的 1.7 學不到、照舊跳提示但只影響自己（規格已載）。沒有找到讓 1.7 的整包覆蓋繞過雜湊偵測的路徑。
  - 1.16 建立者裝置在「低於 minBuild／拿不到身分」路線的假卡（§7.4 已知問題）程式行為與規格描述一致（`LegacyUploadSettlement.writePlan`，`CreatorPublishPlanner.swift:1126-1134`）。
- 結論：**符合**；建議 B1-S-3。

---

## 測試品質

- 對應測試實質斷言關鍵行為，沒有恆真斷言；`XCTSkip` 只出現在「讀不到原始碼」的結構守門測試（原始碼比對），與性質測試的範圍旗標。斷言數 ≤ 1 的測試多為 table-driven（迴圈內 `XCTAssertEqual`）或單一結果；`TimeTravelCreatorSiblingScenarioTests.testSixB_…` 0 斷言是委派給共用 runner（`runCreatorSiblingDeletesMemberKeeps`，斷言在裡面）。
- 覆蓋到位的：衝突重試重建 B 與內容（`CreatorPublishTests:355-407`）、journal 跨衝突只清一次（`:427`）、寫失敗本機不動（`:504、CreatorRouteTests:858`）、commit 順序（`:533`）、§4.8 兩個方向（`:565、675、708`）、配對規則十餘條、結算五條、ext 被舊版重建還原（`:1479`）、held 事件結案（`HeldEventResolutionTests` 17 條逐條反例）、pins 記憶／lapsed（`CreatorEventPinsTests`、`TimeTravelCreatorHousekeepingScenarioTests:316-419`）、27 組窮舉 `.legacy`、重開防護兩條路（`AppConfigSwitchTests:738`）、3a 沿用四條情境。
- 最該補、目前缺的 3 個情境：
  1. **kill switch 當輪的建立者兄弟衝突**：A 寫「關」後 B 的條件寫入衝突、重試讀到 `on == false` 的記錄 → 期望 B 整輪不寫（現況會寫並重複加星，B1-P1-1）。`FakeFamilyCloudGateway.setConflicts(1, serverFields:)` 已有，只缺 `extSyncState` off 的那組。
  2. **ext 欄位解碼失敗的建立者路線與 state-only 寫回**：記錄上 `extAppliedStarEvents`／`extDecidedStarEvents` 為非 20／21 倍數 bytes → 期望不寫回空集合（B1-Q-1）。現有只驗 `isWellFormed` 與結算那一段。
  3. **開著時加 generation、建立者回合中記事件**：驗 `activateCreatorRecorder` 在換世代那一輪的 epoch 取法與下一輪的卡片行為（B1-Q-2），以及 §4.9 所稱「放行」的淨額方向。

---

## 讀過的檔案與行數範圍

生產碼（`KidHabitTracker/Services/FamilyCloud/` 除非另註）：
- `CreatorPublishPlanner.swift` 1-1199（全文）
- `CreatorPublisher.swift` 1-402（全文）
- `CreatorSyncStore.swift` 1-386（全文）
- `PendingPublishJournal.swift` 1-343（全文）
- `CreatorDeletionDetector.swift` 1-445（全文）
- `CreatorEventPins.swift` 1-309（全文）
- `HeldEventResolution.swift` 1-95（全文）
- `FamilySyncRoute.swift` 1-98（全文）
- `FamilyRecordExtras.swift` 1-901（全文）
- `AppConfigSwitch.swift` 1-664（全文）
- `RecentDeletions.swift` 1-710（全文）
- `DeletionVault.swift` 1-490（全文）
- `LegacyAlertMimic.swift` 1-105、`LegacyOverwriteStore.swift` 1-174、`LegacyChangeScanner.swift` 1-607（全文）
- `FamilyRoster.swift` 1-552（全文）
- `FamilyCloudGateway.swift` 1-538、`FamilyCloudTypes.swift` 1-179（全文）
- `StarEventLedger.swift` 430-560、620-740、896-908（介面與 apply 前段；區塊 A 範圍只看介面）
- `StarEventOutbox.swift` 226-231、314、327（簽名）
- `KidHabitTracker/Services/CloudKitSyncService.swift` 620-900（performSync 分流與 1.16 那段）、920-1123（閘門、路由、狀態結構）、1617-2260（performCreatorSync、noteCreatorRound、legacyUploadExtras、finishLegacyRewrites、expire）、2306-2345（記錄器啟用、localStars）
- `KidHabitTracker/Services/PendingChildDeletion.swift` 1-250（全文）
- `KidHabitTracker/Services/SnapshotSchema.swift` 405（匯出預設 hiddenChildIds）

規格與文件：`SYNC_1.17_SPEC.md` §3.2-3.6、§4.1-4.9、§5、§7、§9；`SYNC_1.17_DECISION.md` 目錄。

測試（`KidHabitTrackerTests/FamilyCloud/`）：`HeldEventResolutionTests.swift`、`FamilySyncRouteTests.swift`、`PendingPublishJournalTests.swift`、`LegacyAlertMimicTests.swift` 全文；`CreatorPublishTests.swift`、`AppConfigSwitchTests.swift`、`CreatorRouteTests.swift`、`CreatorDeletionRouteTests.swift`、`CreatorEventPinsTests.swift`、`TimeTravelCreatorHousekeepingScenarioTests.swift`、`TimeTravelCreatorSiblingScenarioTests.swift` 測試名稱與斷言統計；19 個對應測試檔的斷言數掃描；`FamilyRecordExtrasTests.swift:196-198`。
