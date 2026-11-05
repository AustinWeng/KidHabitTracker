# 1.17.5 實作報告：合併工具的範本／獎勵／指派去重

Worktree：`scratchpad/kht-1175`，分支 `fix/1.17.5-template-dedupe`（base origin/main 063f0d1）。沒有 push、沒有開 PR。
模擬器只用 iPhone 17e `E0979390-…`，序列跑、單類 300 秒上限，跑完已 shutdown。設計：Fable（`IMPL_BRIEF_1.17.5.md`）；實作：Opus。

## 起因
同事案例（1.7 手機是建立者；同 Apple ID 的 iPad 用代碼加入＋私有庫鏡射）在 1.17.1 (14) 按「合併」之後，「選擇範本」每個範本出現兩次：
1.7 的快照不一定帶範本 id，iPad 加入時照標題新建範本、id 和鏡射來的那份不同；`dedupeTemplates`／`dedupeRewards` 只用 id 分組，
而且同 id 的輸家列也只記日誌、仍掛在家庭裡（第二階段預設關閉）。清單的 `@Query` 不看家庭；兩份範本各掛著同一個小孩的指派，
`generateTodaysTasks` 按 `template?.id` 去重，id 不同時今天會有兩張卡。

線上格式（CloudKit schema、`FamilySnapshotData`、Production `appconfig-v1`）一個欄位都沒動；沒改 `SnapshotMergeService`、`SnapshotSchema`、
`CloudKitSyncService`、`Localizable.xcstrings`、`project.yml` 版本號。

## 逐項

| 項 | commit | 內容 | 紅 → 綠 |
|---|---|---|---|
| A | 468a36a | `DuplicateFamilyMerge.dedupeTemplates`／`dedupeRewards` 改成跨來源家庭三層配對（id → 兩邊非 nil 且相等的 `builtinKey` → 去頭尾空白的標題），共用 `pairAcrossSources`。搬範本前先記下保留家庭與每個輸家家庭各自的列；逐個輸家：每列配到 pool 裡還沒被同一個輸家配走的一列，配到就合併，沒配到的等這個輸家配完才加進 pool。合併規則沿用（容器＝`createdAt` 最早、平手 `updatedAt`；欄位取 `updatedAt` 新者；`builtinKey` 非 nil 勝；指派／兌換改指容器）。輸家列 `family = nil`、記日誌；只有 id 不同的輸家加 `.template`／`.reward` 墓碑（`deletedAt = now`）。 | `A_red.log`：7 支中 6 支紅（同來源同名不合併那支本來就綠，當守門）→ `A_green.log` 7/7 |
| B | 49bb1d8 | `dedupeLeaves` 開頭：保留列底下 `isActive`、`template != nil` 的指派按 `template?.id` 分組，多於一筆時留 `createdAt` 最早（平手比 id）那筆，其他的實例搬過去（接著跑既有的同日去重），多出的 `isActive = false`、`updatedAt = now`、`assignedTo` 不動、加 `.assignment` 墓碑、記日誌 `.assignment`。 | `B_red.log`：1 支紅（5 個斷言）→ `B_green.log` 9/9 |
| C | 022b8c0 | `runIfDue` 範本／獎勵段：`(family == nil || 同 id 保留列還在) && 沒有 live 指派／兌換` 才刪；還掛著東西的不刪，`family == nil` 時接回 `families(in:).primary`，`kept += 1`。檔頭說明一起改。 | `C_red.log`：1 支紅（3 個斷言）→ `C_green.log` 10/10 |
| D | f3f1af1 | 新檔 `Models/TaskTemplate+Live.swift`（`[TaskTemplate].live`、`[Reward].live`：`family != nil && !isDeleted`）。`TaskManagementView` 兩個 struct、`RewardManagementView`、`RewardShopView` 把 `@Query` 變數改名 `allTemplates`／`allRewards`，原名改成 `.live` 計算屬性（所有使用處自動套用，`@Query` 本身不改）；`ArchivedItemsView` 兩個清單套 `.live`，還原只對 `family != nil` 生效。 | `D_red.log`：掃描測試紅 → `D_green.log` 11/11 |
| E | （本 commit） | 本報告；`DESIGN_dup_children_guard.md` 第 6 節與 `SYNC_1.17_SPEC.md` §9 加 F35；`SUBMISSION.md` 頂部加 1.17.5 節。 | — |

log 都在 `scratchpad/logs-1175/`。

## 測試（`KidHabitTrackerTests/DuplicateMergeTemplateTests.swift`，11 支）
1. `testSameTitleDifferentIdMergesAcrossFamilies`：同標題不同 id（含自訂、標題前後空白）→ 每個標題一筆、輸家 `family == nil`、指派指向容器、墓碑含輸家 id 不含容器 id、日誌有輸家。
2. `testSameBuiltinKeyDifferentTitleMerges`、`testNilBuiltinKeyAdoptsLoserKey`：zh／en 種子合成一筆、容器 `builtinKey` 非 nil。
3. `testSameTitleWithinOneSourceFamilyIsKept`、`testOneKeeperRowAbsorbsOnlyOneRowPerLoserFamily`：同一個來源家庭的同名列都留（保留家庭、輸家家庭各一組）；一對一配對。
4. `testSameIdMergesWithoutTombstone`：同 id 合成一筆、輸家脫離家庭、欄位取新者、沒有墓碑。
5. `testRewardsMergeByTitleAndId`：獎勵同 1、4，兌換改指容器。
6. `testDuplicateAssignmentsCollapseAfterTemplateMerge`、`testAssignmentWithoutTemplateIsUntouched`：每範本一筆 isActive 指派、實例搬過去、`generateTodaysTasks` 後今天一張卡、多出的有墓碑與日誌；`template == nil` 不碰。
7. `testPhaseTwoDeletesDetachedEmptyTemplatesAndReattachesBusyOnes`：第二階段刪脫離家庭的空範本與獎勵（含同 id）；第一階段後又被掛上指派的接回主家庭。
8. `testListsUseLiveFilter`：五處清單、封存頁還原的守門、擴充檔的原始碼掃描。

## 回歸（`regress.log`，一次序列跑）
| 類別 | 通過／失敗 |
|---|---|
| DuplicateMergeTemplateTests（新） | 11／0 |
| DuplicateMergeReviewTests | 15／0 |
| DuplicateFamilyDetectorTests | 11／0 |
| DuplicateAssignmentTests | 5／0 |
| MergeSemanticsTests | 30／0 |
| FamilyLifecycleTests | 25／0 |
| RecentDeletionsModelTests | 14／0 |
| TaskSchedulerServiceTests | 不存在這個類別，沒跑 |

合計 111 支、0 失敗。**沒有任何既有測試改期待值。** 沒跑的：`TimeTravelDuplicateChildScenarioTests`、`TimeTravelDuplicateReviewScenarioTests`（也會跑 `runPhaseOne`，簡報沒列，留指揮官的全量）。

## 對 1.17.4 行為的改變
- **輸家範本／獎勵脫離家庭**：1.17.4 的同 id 輸家只記日誌、仍掛在保留家庭（第二階段預設關閉，所以畫面一直看得到兩份）。1.17.5 起不論同 id 或不同 id，輸家一律 `family = nil`，不進匯出、不進清單（D 的 `.live`），日誌照記。
- **第二階段的對應**：1.17.4 只在「同 id 的保留列還在」時刪；不同 id 的輸家永遠不會滿足，所以 C 把「脫離家庭」加成「或」條件。還掛著指派／兌換的（例如另一台在第一階段後才在輸家列上新增）不刪、接回主家庭——代價是那一份會再出現在清單裡，下次合併才收（範本不在偵測器的合併卡觸發條件裡，見下方待決定 5）。
- **同一個家庭內的同 id 列不再合併**：1.17.4 是搬完之後在整個保留家庭裡按 id 分組，連保留家庭自己原有的同 id 兩列也會合併。照簡報「只在不同來源家庭之間配對」，1.17.5 不再合併同一個來源家庭裡的同 id 列。

## 待指揮官決定（照簡報實作了，但有風險）
1. **墓碑＋其他裝置的標題配對可能停用容器**：輸家 id 加了 `.template` 墓碑。若某台成員裝置的快照只有輸家那份（沒有容器 id），而本機有容器，`SnapshotMergeService.pairEntities` 第三層會用標題把「遠端輸家」配到「本機容器」，`canonicalId` 取遠端（＝輸家 id），`killingTombstone` 命中 → 本機容器被放進 `deactivateTemplateIds`（獎勵同理）。兩邊都同步過兩份時（第一層 id 配對）不會發生。沒改 `SnapshotMergeService`（禁改）；要不要實機或 TimeTravel 情境驗一次由指揮官決定。
2. **B 會停用「排程不重疊」的合法重複指派**：1.13 起 UI 允許同一個範本對同一個小孩排兩筆不撞日的指派（例如平日＋週末）。照簡報「同一範本多於一筆」全部收成一筆，週末那筆會被停用（歷史留著，未來不再排程）。替代：只收 `TaskSchedulerService.schedulesOverlap` 為真的那些。
3. **標題配對不看 `isActive`**：保留家庭裡已封存的「刷牙」可能先配走輸家家庭的有效「刷牙」（依 `createdAt` 順序），合併時 `isActive` 取 `updatedAt` 新者，可能把封存的重新上架、或把有效的收成封存。簡報沒寫要不要優先配同狀態，所以沒做。
4. **同一個家庭內的同 id 列不再合併**（上一節第 3 點）：要保留 1.17.4 的行為的話，可以在 pool 起點先做一次同 id 收斂。
5. 第二階段接回主家庭的範本／獎勵不會讓偵測器再出合併卡（`DuplicateScan.needsMerge` 只看 Family 與小孩）。
6. `TaskManagementView.swift:7` 的範本 `@Query` 在那個 struct 裡本來就沒有使用處；照簡報一樣改成 `allTemplates` ＋ `.live` 計算屬性，行為不變。

## 沒做
- 畫面沒有開模擬器目視（D 只有編譯與原始碼掃描）。
- 沒跑全量。
