# 1.17.5 實作報告：合併工具的範本／獎勵／指派去重

Worktree：`scratchpad/kht-1175`，分支 `fix/1.17.5-template-dedupe`（base origin/main 063f0d1）。沒有 push、沒有開 PR。
模擬器只用 iPhone 17e `E0979390-…`，序列跑、單類 300 秒上限，跑完已 shutdown。設計：Fable（`IMPL_BRIEF_1.17.5.md`）；實作：Opus。
第一輪五項之後，指揮官看過風險清單決定四項補修（補修 1–4）、兩項接受（寫成殘留 F36）；之後 Codex 審查（`codex_review_1175.md`）在 B 項回了三個 P1，指揮官判定都成立，再補三項（審查補修 P1-1～P1-3）。

## 起因
同事案例（1.7 手機是建立者；同 Apple ID 的 iPad 用代碼加入＋私有庫鏡射）在 1.17.1 (14) 按「合併」之後，「選擇範本」每個範本出現兩次：
1.7 的快照不一定帶範本 id，iPad 加入時照標題新建範本、id 和鏡射來的那份不同；`dedupeTemplates`／`dedupeRewards` 只用 id 分組，
而且同 id 的輸家列也只記日誌、仍掛在家庭裡（第二階段預設關閉）。清單的 `@Query` 不看家庭；兩份範本各掛著同一個小孩的指派，
`generateTodaysTasks` 按 `template?.id` 去重，id 不同時今天會有兩張卡。

線上格式（CloudKit schema、`FamilySnapshotData`、Production `appconfig-v1`）一個欄位都沒動；沒改 `SnapshotMergeService`、`SnapshotSchema`、
`CloudKitSyncService`、`Localizable.xcstrings`、`project.yml` 版本號。

## 最終行為（`DuplicateFamilyMerge.swift`）
- **範本／獎勵配對**（`pairAcrossSources`）：
  1. 先在保留家庭與每個輸家家庭**各自**把同 id 的列收成一列（保留 1.17.4 的行為，鏡射情境）。
  2. 再跨來源家庭三層配對：同 `id` → 兩邊都非 nil 且相等的 `builtinKey` → 去頭尾空白的標題**且 `isActive` 相同**。
     逐個輸家家庭：每列配到 pool 裡還沒被同一個輸家配走的一列；沒配到的等這個輸家配完才加進 pool。同一個來源家庭裡不同 id 的同名列不互相合併。
  3. 合併規則：容器＝`createdAt` 最早（平手 `updatedAt`）；欄位取 `updatedAt` 新者；`builtinKey` 非 nil 勝；指派／兌換改指容器。
  4. 輸家列 `family = nil`（不刪、不改 `isActive`）、記日誌；**不加任何範本／獎勵墓碑**。
- **重複指派**（`dedupeLeaves` 開頭）：
  1. 先把保留列底下**同 id** 的指派（鏡射的同 id 不同物件）收成一筆：欄位取 `updatedAt` 新者、實例全部搬到留下的那筆、多出的 `assignedTo = nil`、記日誌、**不加墓碑**（比照 `moveRelations` 的 emptied 路線；審查補修 P1-1）。
  2. 再看 `isActive`、`template != nil`、同 `template?.id`、**排程完全相等**（`sameSchedule`：`recurrenceRuleRaw` 相同、`startDate` 同一天、`endDate` 兩邊都 nil 或同一天；審查補修 P1-2）的指派，收成一筆（`createdAt` 最早、平手比 id）；多出的 `isActive = false`、`updatedAt = now`、`assignedTo` 不動、記日誌，加 `.assignment` 墓碑（加之前再確認留下的指派裡沒有同一個 id）。其他（平日＋週末、平日＋每天、開始日不同）一律兩筆都留。
  3. 實例逐筆搬（`moveInstances`；審查補修 P1-3）：留下的那天沒有實例 → 搬過去；留下的那天已有：多餘那筆 pending → 刪；多餘那筆不是 pending、留下的那天全是 pending → 刪留下的 pending、把多餘那筆搬到留下的指派（審查補修 P1-3b，指揮官決定）；兩邊都有非 pending → 各留原位（多餘那筆留在停用的指派上）。留下的指派同一天不會有兩筆實例，`generateTodaysTasks` 的「同一指派同日」分支不會刪到已審核的紀錄。之後照舊跑同 id 實例與同日去重。
- **第二階段**：日誌裡的範本／獎勵，`(family == nil || 同 id 保留列還在) && 沒有 live 指派／兌換` 才刪；還掛著東西的不刪、`family == nil` 時接回主家庭、`kept += 1`。
- **清單**：`Models/TaskTemplate+Live.swift` 的 `[TaskTemplate].live`／`[Reward].live`（`family != nil && !isDeleted`）；`TaskManagementView` 兩個 struct、`RewardManagementView`、`RewardShopView` 把 `@Query` 變數改名 `allTemplates`／`allRewards`、原名改成 `.live` 計算屬性；`ArchivedItemsView` 兩個清單套 `.live`，還原只對 `family != nil` 生效。

### 為什麼不加範本／獎勵墓碑（指揮官決定，補修 1）
同事的重複只在同一個 Apple ID 的兩台，私有庫鏡射會把合併結果帶過去，不需要墓碑。其他 Apple ID 的成員裝置讀到只剩容器的快照時，
`pairEntities` 第三層按標題把它那份配到容器、canonical 取遠端（容器）就收斂。反過來，若加了墓碑，建立者讀成員記錄時，成員那份（輸家 id）
按標題配到本機容器、canonical 取成員那邊的輸家 id，`killingTombstone` 命中，容器會被停用。指派的墓碑保留：那些是不同 id，指派配對不走標題。

## 逐項 commit

| 項 | commit | 內容 | 紅 → 綠（log 在 `scratchpad/logs-1175/`） |
|---|---|---|---|
| A | 468a36a | 跨來源家庭三層配對、輸家脫離家庭（當時含 id 不同輸家的墓碑，補修 1 拿掉） | `A_red` 7 支中 6 紅 → `A_green` 7/7 |
| B | 49bb1d8 | 同小孩同範本的重複指派收成一筆 | `B_red` 1 紅 → `B_green` 9/9 |
| C | 022b8c0 | 第二階段收脫離家庭的範本／獎勵、還掛著東西的接回主家庭 | `C_red` 1 紅 → `C_green` 10/10 |
| D | f3f1af1 | 清單套 `.live`、封存頁還原守門 | `D_red` 掃描紅 → `D_green` 11/11 |
| E | 337130b | 文件（第一版） | — |
| 補修 1 | 83b09ac | 範本／獎勵輸家不加墓碑；測試 1、4、5 的墓碑斷言改成「沒有任何範本／獎勵墓碑」 | `F1_red` 2 紅（1、5）→ `F1_green` 11/11 |
| 補修 2 | 0d090b6 | 重複指派只收 `schedulesOverlap` 為真的 | `F2_red` 1 紅 → `F2_green` 12/12 |
| 補修 3 | e1faba7 | 標題層只配 `isActive` 相同的兩列 | `F3_red` 1 紅 → `F3_green` 13/13 |
| 補修 4 | 6fe6ec1 | 跨家庭配對前先在各家庭內做同 id 收斂 | `F4_red` 1 紅 → `F4_green` 14/14 |
| E2 | （本 commit） | 文件改成最終行為、F35 同步、F36 | — |
| P1-1 | b2572f3 | 保留列底下同 id 的指派先收斂、不寫墓碑；id 不同的才寫，寫前再確認 | `G1_red` 1 紅 → `G1_green` 15/15 |
| P1-2 | a0912a7 | 重複指派只收排程完全相等的（`sameSchedule`） | `G2_red` 2 紅 → `G2_green` 18/18 |
| P1-3 | edffa9c | 實例逐筆搬（`moveInstances`） | `G3_red` 2 紅 → `G3_green` 20/20 |
| E3 | 1ae9aac | 文件改成審查補修後的 B 項 | — |
| P1-3b | ae29182 | 「多餘非 pending、留下的 pending」改成刪留下的 pending 並把多餘那筆搬到留下的指派 | `H1_red` 1 紅（排程器多生一張 pending）→ `H1_green` 20/20 |
| E4 | （本 commit） | 文件：P1-3b、F37 | — |

## 測試（`KidHabitTrackerTests/DuplicateMergeTemplateTests.swift`，20 支）
1. `testSameTitleDifferentIdMergesAcrossFamilies`：同標題不同 id（含自訂、標題前後空白）→ 每個標題一筆、輸家 `family == nil`、指派指向容器、沒有任何範本墓碑、日誌有輸家。
2. `testSameBuiltinKeyDifferentTitleMerges`、`testNilBuiltinKeyAdoptsLoserKey`：zh／en 種子合成一筆、容器 `builtinKey` 非 nil。
3. `testSameTitleWithinOneSourceFamilyIsKept`、`testOneKeeperRowAbsorbsOnlyOneRowPerLoserFamily`：同一個來源家庭不同 id 的同名列都留；一對一配對。
4. `testSameIdMergesWithoutTombstone`：同 id 合成一筆、輸家脫離家庭、欄位取新者、沒有範本墓碑。
5. `testRewardsMergeByTitleAndId`：獎勵同 1、4，兌換改指容器，沒有獎勵墓碑。
6. `testDuplicateAssignmentsCollapseAfterTemplateMerge`、`testAssignmentWithoutTemplateIsUntouched`：重疊的每範本一筆、實例搬過去、今天一張卡、多出的有墓碑與日誌；`template == nil` 不碰。
7. `testPhaseTwoDeletesDetachedEmptyTemplatesAndReattachesBusyOnes`：第二階段刪脫離家庭的空列（含同 id）；後來被掛上指派的接回主家庭。
8. `testListsUseLiveFilter`：五處清單、封存頁還原守門、擴充檔的原始碼掃描。
9. 補修新增：`testNonOverlappingAssignmentsAreBothKept`（平日＋週末兩筆都 isActive）、`testArchivedAndActiveSameTitleAreNotMerged`（封存與有效的「刷牙」都留）、`testSameIdWithinOneFamilyCollapses`（同一家庭內同 id 兩列收成一列，範本與獎勵各一組、不加墓碑、記日誌）。
10. 審查補修新增：`testSameIdAssignmentsOnKeeperCollapseWithoutTombstone`（保留小孩兩筆同 id 指派 → 一筆 isActive、沒有該 id 墓碑、多出的 `assignedTo == nil` 且記日誌）、`testOverlappingButDifferentSchedulesAreBothKept`（平日早建＋每天晚建兩筆都留）、`testDifferentStartDateIsBothKept`、`testIdenticalSchedulesCollapse`（完全相同收成一筆）、`testBothApprovedTodayStayInPlace`（兩筆今天 approved 各留原位，排程器跑完都在、不新生 pending）、`testApprovedExtraReplacesKeeperPending`（留下的 pending 被刪、approved 搬到留下的指派，合併後再跑排程器，今天只有那一張 approved、沒有新生 pending）。`testNonOverlappingAssignmentsAreBothKept` 保留。

## 回歸
補修 4 之後（`regress2.log`）：DuplicateMergeTemplateTests 14／0、DuplicateMergeReviewTests 15／0、DuplicateFamilyDetectorTests 11／0、DuplicateAssignmentTests 5／0、MergeSemanticsTests 30／0、FamilyLifecycleTests 25／0、RecentDeletionsModelTests 14／0（合計 114 支、0 失敗）。

審查補修 P1-3 之後（`regress3.log`，指揮官指定三類）：
| 類別 | 通過／失敗 |
|---|---|
| DuplicateMergeTemplateTests | 20／0 |
| DuplicateMergeReviewTests | 15／0 |
| DuplicateAssignmentTests | 5／0 |

P1-3b 之後（`H1_green.log`）同三類：20／0、15／0、5／0。

`TaskSchedulerServiceTests` 不存在。**既有測試沒有任何一支改期待值**（改的只有本案新增的測試 1、4、5 的墓碑斷言，依補修 1）。
沒跑的：`TimeTravelDuplicateChildScenarioTests`、`TimeTravelDuplicateReviewScenarioTests`（留指揮官的全量）。

## 對 1.17.4 行為的改變
- **輸家範本／獎勵脫離家庭**：1.17.4 的同 id 輸家只記日誌、仍掛在保留家庭（第二階段預設關閉，畫面一直看得到兩份）。1.17.5 起不論同 id 或不同 id，輸家一律 `family = nil`，不進匯出、不進清單（`.live`），日誌照記。
- **第二階段的對應**：1.17.4 只在「同 id 的保留列還在」時刪；不同 id 的輸家永遠不會滿足，所以加了「脫離家庭」的「或」條件。還掛著指派／兌換的（另一台在第一階段後才在輸家列上新增）不刪、接回主家庭。
- 同一家庭內的同 id 收斂（1.17.4 行為）保留（補修 4）。

## 殘留
- **F36 第二階段接回主家庭的範本／獎勵不再出合併卡**（指揮官接受）：`DuplicateScan.needsMerge` 只看 Family 與小孩，接回來的那一份會再出現在清單裡，要等下一次有其他原因出合併卡、或家長手動封存。
- `TaskManagementView.swift:7` 的範本 `@Query` 在那個 struct 本來就沒有使用處；照簡報改成 `allTemplates` ＋ `.live` 計算屬性，行為不變（指揮官接受）。
- （已處理）P1-3 原本把多餘的 approved 留在停用指派上，下次排程會再生一張 pending；`H1_red` 實跑重現後依指揮官決定改成搬到留下的指派（P1-3b）。
- **F37 同 id 指派搬實例後同日兩筆已審核會被排程器收掉**（1.17.4 既有行為，這次不改）：同 id 指派收斂（P1-1）與 `moveRelations` 都把實例全部搬到留下的那筆；兩份同 id 指派上各有一筆 id 不同、同一天、都已審核的實例時，搬完後同一指派同日兩筆，`generateTodaysTasks` 的同指派同日分支會不分狀態刪掉非 canonical 那筆（已發的星星對不到紀錄）。同 id 的實例由 `instanceWinner` 收，不受影響。
- 畫面沒有開模擬器目視（D 只有編譯與原始碼掃描）；沒跑全量。
