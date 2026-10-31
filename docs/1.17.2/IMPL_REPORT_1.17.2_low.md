<!-- 1.17.2 同步另案（低風險 P3-3/6/7/8/11）。由 agent 在 2026-10-31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中的 scratchpad 路徑不在 repo 內。行號以各文件標示的 commit 為準。 -->

# 1.17.2 低風險五項實作報告（P3-3／P3-6／P3-7／P3-8／P3-11）

- worktree：`/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/kht-fu-low`
- 分支：`fix/1.17.2-low-risk`（自 5ca1dea 切出），五個 commit，**沒有 push、沒有 merge**，工作區乾淨
- 行號以本分支 HEAD（b87fa34）為準；`FC/` ＝ `KidHabitTracker/Services/FamilyCloud/`

## 結論

五項都做完，每項一個 commit、各附新測試。動到的測試類別在 iPhone Air 模擬器上全部通過。
既有測試只改了一支（P3-11 的 L5 測試），因為它釘的正是這次要反轉的行為：沒有 extras 時也說確切的 N 筆。

| 項目 | commit | 一句話 |
|---|---|---|
| P3-3 | `a58dcf5` | 窗口外的全勤日：暫存器裡還有那一格就照常扣（不寫回），沒有那一格才當一般事件 |
| P3-6 | `ff046c8` | 只有範本有刪除標記、而且這台 vault 還有它時，才叫家長「先復原這個任務」；其他情況給做得到的提示 |
| P3-7 | `787ffd0` | `isCreatorRoute` 加上 `activated`；送完一輪後再判一次；兩處錯的註解改正 |
| P3-8 | `f96811b` | `clearLocalSyncState` 一併清掉 `restoredEventIds`；跨裝置雙按寫進註解 |
| P3-11 | `b87fa34` | 有建立者鏡像（A／已決定）就扣掉、說確切筆數；沒有就說「最多 N 筆」（三語） |

---

## P3-3（`a58dcf5`）窗口外的全勤日照常看暫存器

**改了什麼**
- `FC/StarEventLedger.swift:1031-1033`：`let slot = stale ? nil : …` 改成一律讀 `result.register.byChild[child]?[day]`。
  `stale` 只用來決定**不寫回**（`:1047` 的 `if !stale` 沒動）。
  暫存器裡有那一格時，過時判斷（贏家不比那一格新，δ＝0）和差額（δ＝目標－那一格）都照常算。
- `:995-1008` 函式說明、`:828-829` 呼叫處註解、`:530-532` `staleBonus` 欄位說明：照新規則改寫。
  剩下的已知邊角也寫進去了：建立者在那一格被修剪之後又發布過一次，後一筆才到。
- `SYNC_1.17_SPEC.md:537`：舊文寫「超過 7 天直接視為已決定」，H 之後就過時了，改成現行規則。
  這一行不在 P3-12 列的行號裡，應該不會和文件那一批衝突。

**為什麼「暫存器裡會有那一格」**：`CreatorPublishPlanner.swift:595-600` 先用記錄上的 `extras.dailyBonus` 呼叫 `apply`，`:712` 才用這一次的 now 去 `prune`。
所以 apply 當下的暫存器，是「上次發布」那一刻修剪過的版本。

**新增測試**（`KidHabitTrackerTests/FamilyCloud/StarEventLedgerTests.swift`）
- `:1444` `testStaleBonusDayStillUsesTheRegisterSlotLeftByTheLastPublish`：第 1 天的 +2 在窗口內套用，照正式路徑以發布當下修剪，那一格留著。第 10 天同一天的 +3 才到，canonical 只多 1（12 變 13，不是 15）。另外斷言：窗口外的格子原樣不寫回、照常進 A、`staleBonus` 診斷照舊。
- `:1475` `testStaleBonusOlderThanTheRegisterSlotIsSuperseded`：窗口外、暫存器那一格（已撤銷成 0）比後到的 +3 新，結果 δ＝0、歸到 superseded。

兩支在修改前都會失敗（slot 是 nil，δ 會等於 3）。既有的 `testBonusOlderThanTheRegisterWindowIsAppliedAsAGeneralEvent`、`testStaleBonusDayUsesItsLastAmountOnly` 暫存器是空的，結果不變，照樣通過。

---

## P3-6（`ff046c8`）復原指派的範本判斷

**改了什麼**（`FC/RecentDeletions.swift`）
- `:616-631` 新增 `assignmentRestoreBlocker(...)`，回 nil 表示放行：

  | 範本狀態 | 結果 |
  |---|---|
  | 啟用中，或指派沒有範本 id（v3） | 放行（不變） |
  | 有刪除標記，**而且**這台 vault 有它（沒過期、讀得開） | `.templateDeletedFirst`（原本的文案，現在只在真的能復原時出現） |
  | 在這台但停用（沒有標記，或範本的 vault 已過期／在別台） | 新的 `.templateArchivedFirst`：「請先到設定的「已封存的任務與獎勵」重新上架，再復原這個指派」 |
  | 不在這台、vault 也沒有 | 新的 `.templateMissing`：「請先同步一次再復原這個指派；同步之後還是沒有這個任務，這個指派就無法復原」 |

- `:396-403` 新增兩個 error case，`:426-429` 是它們的文案。`:542-548` 呼叫點改用新函式。不再使用的 `retiredTemplateTitle` 刪掉了。
- `Localizable.xcstrings`：兩句新字串補齊 zh-Hant、en、ja，接在 M15 那一句後面（用既有格式寫入，round-trip 驗過格式不變）。

**偏離指示的地方（假設）**：指示寫「其他情況放行復原指派（或給正確提示）」，我選了**給正確提示**，沒有放行。原因是查證後發現放行會出事：
- 範本停用時：`TaskSchedulerService.reconcileAssignments`（`:177-186`）會立刻把剛復原的指派再停用，決定卻已經記成「已復原」，也就是 M15 原本的問題。
- 範本不在這台時：指派的 vault 切片不帶範本（`DeletionVault.swift` 裡 `slice` 的 `.assignment` 分支），合併時找不到範本會 `continue` 整筆跳過（`SnapshotMergeService.swift` 約 `:1815`），一樣會記成已復原、實際上什麼都沒回來。

「重新上架」照 `ArchivedItemsView.restore(template:)` 的做法：啟用範本、拿掉刪除標記。重新上架之後，指派就能正常復原，測試裡驗過 reconcile 不會再停用它。

**新增測試**（`KidHabitTrackerTests/FamilyCloud/RecentDeletionsModelTests.swift`）
- `:301` `testRestoringAnAssignmentWhoseTemplateIsOnlyDeactivatedPointsToTheArchivedPage`：情況二。範本只是停用、沒有標記，結果是 `.templateArchivedFirst`、什麼都沒動。照封存頁重新上架後，復原成功，reconcile 也不再停用。
- `:332` `testRestoringAnAssignmentWhoseTemplateVaultIsGonePointsToTheArchivedPage`：情況三。範本有標記，但 vault 檔不在了（模擬過期或在別台），結果同上。
- `:363` `testAssignmentRestoreBlockerOnlyAsksToRestoreTheTemplateWhenItIsRestorable`：純函式判斷表，涵蓋啟用、只停用、有標記無 vault、有標記有 vault、vault 過期、範本不在這台（有 vault 和沒 vault）。
- 情況一（有標記而且 vault 有）沿用既有的 `testRestoringATemplateAlsoRestoresTheAssignmentsDeletedWithIt`，沒改，照樣通過。

---

## P3-7（`787ffd0`）關閉期間「只清除這台」不多問

**改了什麼**
- `FC/MemberDeparture.swift:57-66`：`isCreatorRoute` 的條件改成 `role == creator && state.activated`。
  唯一的呼叫點是 SettingsView 的建立者分支，已經 grep 確認過。說明文字改正：開過再關時 key 還在，只是 `activated` 變成 false。
- `KidHabitTracker/Views/Parent/SettingsView.swift:1393-1414`：
  - 註解改正：原本寫「開關關閉時恆為 false」，這句不對。
  - `syncAndWait` 之後**再判一次** `isCreatorRoute(code:)`。如果這一輪才看到開關關閉（記錄器剛停用、這一輪已經照 1.16 上傳），就不盤點、不問。

**新增測試**（`KidHabitTrackerTests/FamilyCloud/MemberDepartureTests.swift`）
- `:450` `testIsCreatorRouteIsFalseWhileTheSwitchIsOffSoClearingDoesNotAskAgain`：用真的 `StarEventRecorder.activate`／`deactivate` 走一次開與關。驗證關閉後 key 還在、role 仍是 creator、outbox 裡那一筆也還在，但 `isCreatorRoute` 回 false，所以不會走建立者的盤點和詢問。重新打開後又回 true。
- `:483` `testCreatorClearThisDeviceRechecksTheRouteAfterSyncing`：原始碼比對，順序必須是先送一輪、再判一次、最後盤點。

**假設與邊角**：halted（釘選不符）也會 `deactivate`。規格說 halted「行為同 1.16」，所以同樣視為已照 1.16 上傳、不問。
極少見的邊角：開過再關、後來重開時記錄上的 ext 剛好遺失（沒有 epoch，記錄器要等寫入成功才啟用），第一輪寫入又失敗，家長這時候清除。這種情況下 journal 裡那幾筆不會被問到。以前這條路也不完整（開關從沒開過時根本沒有 key），所以沒有另外處理。

---

## P3-8（`f96811b`）清掉 `restoredEventIds`

**改了什麼**
- `FC/PreActivationStarRestore.swift:131-134`：新增 `clearRestored(in:)`。
- `FC/MemberDeparture.swift:191-192`：`clearLocalSyncState` 在刪除啟用前備份的下一行呼叫它；`:147` 的說明順便補上。
  三條路都會經過這個函式：成員 `retire()`（離開、只清這台、被移出）、`DeviceLocalWipe.armClearingLocalState()`（建立者與 1.16 的只清這台、「家庭已被刪除」頁的清除）、刪除整個家庭。
- `FC/PreActivationStarRestore.swift:94-100`：跨裝置雙按寫成已知限制。情況是 iPad 用 `import:` 匯入、還沒發布，手機又按還原，結果會加兩次；目前只靠確認視窗那一行「家庭資料目前 N 顆」提醒。本輪不處理。
- `:113-118`：`restoredKey` 的說明補上「全域 key、在哪裡清、為什麼可以整個清」。

**假設**：這個 key 是全域的，存的是雜湊過的 id，分不出屬於哪個家庭代碼，所以清除時整份清掉。
理由是同一個函式也會刪掉這個代碼的啟用前備份，而一台裝置同時只在一個家庭。留著別的代碼的 id，只有在「沒有乾淨離開舊家庭、舊家庭的備份還在」這種情況才有意義，實際上碰不到。

**新增測試**（`MemberDepartureTests.swift`）
- `:414` `testClearLocalSyncStateForgetsRestoredBackupEventIds`：代碼是空的時候不動；清除之後 key 不在。
- `:433` `testRetireForgetsRestoredBackupEventIds`：成員離開家庭（`retire()`）之後 key 不在。

---

## P3-11（`b87fa34`）家庭已被刪除頁的未合併筆數

**改了什麼**（`KidHabitTracker/Views/Launch/FamilyDeletedView.swift`）
- `:244-251` 新增 `UnmergedStarEvents(count, isUpperBound)`。
- `:253-270` 原本的 `unmergedStarEventCount` 改成 `unmergedStarEvents(code:outbox:creatorStore:)`。家庭記錄已經不在，讀不到 A，所以分兩種：
  - 這台有建立者鏡像（`AppliedMirror`，最近一次成功寫出去的 A 和已決定清單）：用 `MemberOutboxResolution.unresolved` 扣掉已套用和已決定的，筆數是確切的。
  - 沒有鏡像（成員裝置）：committed 全部的筆數，標成上限。
- `:272-280` 文案：確切筆數沿用原本的「這台還有 N 筆…」；上限用新句「這台最多還有 N 筆星星變動沒能合併進家庭資料（有些可能已經合併、只是這台還沒收到確認），…」。
- `:233` 畫面改用新函式。
- `Localizable.xcstrings`：新句補齊 zh-Hant、en、ja。

**假設**：指示寫「有 extras（A／已決定）就扣掉」。到這一頁時 family 記錄已經刪了，伺服器上沒有 extras 可讀，成員端也沒有把上一次讀到的 extras 存下來。
所以 extras 唯一的本機來源是建立者路線的 `AppliedMirror`（和 outbox 在同一個目錄）。結果是成員裝置一律顯示「最多 N 筆」。

**新增測試**（`MemberDepartureTests.swift`）
- `:44` `testFamilyDeletedPageSubtractsWhatTheCreatorMirrorAlreadyResolved`：committed 有 3 筆，鏡像裡 A 有 1 筆、已決定（略過）有 1 筆，結果是確切的 1 筆，文案是「還有 1 筆」。三筆全部有結局時不顯示這一行。另外驗證新字串的 en 和 ja 確實編進了 App bundle。

---

## 改掉的既有測試（逐支理由）

- `MemberDepartureTests.testFamilyDeletedPageCountsUnmergedStarEvents`（`:18`）：它釘的是「沒有建立者鏡像時，筆數是 committed 全部，文案說確切的『還有 2 筆』」，這正是 P3-11 要反轉的行為。
  改成斷言 `UnmergedStarEvents(count: 2, isUpperBound: true)` 和「最多 2 筆」的文案。0 筆不顯示、代碼為空回 0 這兩點保留。測試名沒改，說明文字補上 P3-11。

其他既有測試一支都沒改。

---

## 驗證

每項各跑一次動到的測試類別（`-only-testing:`），用 iPhone Air `FCE40412-…`，`-parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1`，在背景執行並寫 log，同一時間只跑一個。

| 項目 | 跑的類別 | 結果 | log |
|---|---|---|---|
| P3-3 | StarEventLedgerTests | 89 支，0 失敗 | `scratchpad/build_p33.log` |
| P3-6 | RecentDeletionsModelTests | 14 支，0 失敗 | `scratchpad/build_p36.log` |
| P3-7 | MemberDepartureTests | 21 支，0 失敗 | `scratchpad/build_p37.log` |
| P3-8 | MemberDepartureTests、PreActivationStarRestoreTests | 23＋22 支，0 失敗 | `scratchpad/build_p38.log` |
| P3-11 | MemberDepartureTests | 24 支，0 失敗 | `scratchpad/build_p311.log` |
| 收尾（HEAD b87fa34） | 上面四個類別一起 | 149 支，0 失敗 | `scratchpad/build_final.log` |

（log 都在 `/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/` 底下）

- 三句新字串在建好的 `KidHabitTracker.app` 的 en、ja、zh-Hant 三個 lproj 都查得到（用 plistlib 讀編譯後的檔案確認）。
- 這幾個檔案在 build log 裡沒有新的 warning。
- 模擬器測完是 Shutdown 狀態。

## 沒做到／沒驗的事

- **沒跑全量測試**，照指示只跑了動到的類別。
- P3-3 改的是純函式的全勤規則。另一個也碰到窗口外全勤的 `TimeTravelSyncScenarioTests`（B1 劇本）**沒有跑**，因為照規則只跑動到的類別。我讀過它的劇本：建立者在那一天之前沒有套用過全勤，暫存器裡沒有那一格，新舊規則結果相同，所以判斷不受影響。合併前建議跑一次。
- P3-3 commit 在它自己的測試跑完之後，只重排了一段註解換行（`StarEventLedger.swift:530-532`）。收尾那一輪在 HEAD 重跑了 StarEventLedgerTests，照樣全過。
- P3-8 的跨裝置雙按依指示本輪不處理，只寫了註解。
- 觀察到但不在這次範圍內、所以沒改：SettingsView `:1371-1373`（成員分支）和 `:375-376`（刪小孩警語）也寫「開關關閉時 isMemberRoute 永遠 false」，和 P3-7 是同一類錯：`deactivate` 之後 key 還在、role 是 member。
  成員分支在開關關閉期間「只清除這台」可能也會多問一次。成員在 1.16 路線下的上傳路徑我沒查證，所以沒動，建議另外確認。
- P3-6 的細節：如果指派是在範本**之前**、分開的另一輪被刪，原文案「它的指派會一起回來」對這一筆不成立（範本的切片不會帶它）。流程照樣走得通：先復原範本，再復原這筆指派。文案沒有改。
- 沒有派 Codex 或 fresh agent 審查，也沒有 push、沒有開 PR。
