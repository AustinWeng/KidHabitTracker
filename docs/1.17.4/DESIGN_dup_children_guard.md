<!-- 點點任務另案三（1.17.4 候選）設計：重複小孩合併、同 Apple ID 加入守門、殘留 1.7 裝置保護。Opus 唯讀分析，2026-11-01，給之後的實作 agent 照做。 -->

# 點點任務另案三設計：重複小孩、同 Apple ID 加入守門、殘留 1.7 裝置

> 唯讀分析的產物。基準 commit **43ca818**（origin/main，含 1.17.1 (13)），行號都以它為準；舊版程式以 `L17:` 表示 `dba69fa^:`（1.7.1，78dae68）。
> 路徑縮寫：`FC/`＝`KidHabitTracker/Services/FamilyCloud/`；`SVC`＝`KidHabitTracker/Services/CloudKitSyncService.swift`；`SMS`＝`KidHabitTracker/Services/SnapshotMergeService.swift`；`APP`＝`KidHabitTracker/App/KidHabitTrackerApp.swift`；`PPV`＝`KidHabitTracker/Views/Launch/ProfilePickerView.swift`（`OnboardingView` 也在這個檔）；`SET`＝`KidHabitTracker/Views/Parent/SettingsView.swift`；`KTT/`＝`KidHabitTrackerTests/FamilyCloud/`；「規格」＝`SYNC_1.17_SPEC.md`。
> 寫作時沒有改任何檔、沒有跑 xcodebuild 或測試；所有「現況會紅」都是讀程式推出來的，實作者要先寫測試確認真的紅。事故的精確根因沒有用兩台匯出資料實證，推論的部分逐條標「推論」。

## 0. 結論

| # | 建議方案 | 主要風險 |
|---|---|---|
| 1　重複小孩 | 分三層。**D0（自動、不刪任何列）**：同一個小孩 id 在快照裡只准出現一筆——匯出時每個 id 只出一筆、合併配對與星星基準遇到同 id 多筆時用同一條決定性規則取一筆、`apply` 不讓第二筆同 id 覆寫已認領的列。**D1（自動、不刪列）**：「目前的家庭」改成決定性的 `primary`（有小孩的、`createdAt` 最早的 Family），取代所有 `families.first`／`families[0]`。**D2＋D3（家長確認）**：偵測到「同一個家庭有多個 Family 列」或「同一個小孩 id 有多列」→ 總覽橫幅＋「設定 → 小孩管理」的合併卡（家長 PIN、動手前自動備份）→ 第一階段只搬關係（re-point）與合併欄位、刪同 id 的葉節點重複；第二階段等這台的私有庫匯出完成後，才刪掉已經清空的列。同 id 合併**不寫 `.profile` 刪除標記**（標記以 id 為鍵，會連保留列一起判死）。同名不同 id 只偵測、提示，不在 1.17.4 合併。 | 第二階段刪空列時，同一個 Apple ID 的另一台若還沒匯入第一階段的搬移，鏡射匯入的 cascade 可能刪掉那幾筆（含日記）——以「等這台匯出成功＋只刪空列＋只有做第一階段的那台刪」降低，**要實機驗證（假設 2）**；主家庭改成「最早建立的」會讓 iPad 上原本在用的那一份（加入時建的）在合併前退到幕後。 |
| 2　同 Apple ID 加入守門 | 查詢代碼時順便判斷 Apple ID 關係（記錄的 `creatorUserRecordID` 回 `__defaultOwner__`＝自己）。同一個 Apple ID、而且這台「啟用 iCloud 同步」開著 → **不建新 Family**，改成「等 iCloud 把家庭帶過來，到了自動接上代碼」（沿用設定頁「重新連結原本的家庭」的做法：不建家庭、不建家長、角色 unknown）；等不到可以選「仍在這台建立一份」並說明之後要合併。`joinFamily` 動手前再數一次 store 裡的 Family。這台 iCloud 同步關著時照舊加入（沒有鏡射就不會重複）。 | 鏡射一直不來（建立者那台沒開 iCloud 同步）時使用者要多按一次；同一個 Apple ID 想以第二個家長名字加入的人失去這條路（原本就只是副作用：產品沒有「新增家長」）；拿不到身分時 fail-open（照舊加入，之後靠第 1 項收尾）。 |
| 3　殘留 1.7 裝置 | 兩件。**(3a)** 建立者 Apple ID 上出現 ≤1.7 的寫入者（dataJSON `version ≤ 3`、`lastModifiedUserRecordID` 解析後＝自己）時，1.17 之後寫 family-<code> 的 `deviceName` 改寫成那台舊版的識別碼——1.7 只在 `deviceName` 和自己不同時跳「收到同步資料／套用」（L17:CloudKitSyncService.swift:124-141），它就不會再有機會按「套用」；它和 1.17 同一個 Apple ID，經私有庫鏡射本來就拿得到同一份資料。**(3b)** §4.7 卡與舊版裝置清單加一句「不要在那台按『套用』、請更新」；SVC 檔頭「1.8 會還原」的承諾改寫成實際範圍。獎勵／範本不另做去重（1.7 保留 id）。 | 舊版從沒寫過（或重裝換了識別碼）時學不到，保護不了；同一個 Apple ID 有兩台 1.17 建立者時只有讀到那筆舊版寫入的那台學得到；開關關閉時（1.16 路線）也要做才有用，會打破「關閉時一個位元都不多寫」的慣例（SVC:672-680 的註解），**要 Austin 決定**。 |

**建議分組**：實作者 A＝第 1 項（D0、D1 先合併，D2、D3 後合併）；實作者 B＝第 2、3 項；低風險組＝合併前就能出的診斷列（先上 TestFlight 驗證假設 1）、文案與規格。三組可平行，合併順序 低風險 → A 的 D0/D1 → B → A 的 D2/D3（第 5 節）。
**這一案不加任何線上欄位**：CloudKit schema、Production `appconfig-v1`、`FamilySnapshotData` 欄位、成員記錄 JSON 全部不動。新增的只有本機狀態（合併日誌、等待中的同 Apple ID 加入、學到的舊版識別碼）與既有欄位 `deviceName` 的內容。

### 假設（讀程式推不出確定答案的部分）

1. **事故 iPad 上的三份 Joseph 是同一個 id。** 第 1 節 (a) 推出來的每一條產生路徑（加入、鏡射、匯入途中的競態、1.7 套用）新建的小孩都沿用快照的 id（`SMS:1725`、L17:SettingsView.swift:1852）。如果三份 id 不同，D2 的同 id 合併收不到，要走同名不同 id 那條（本案只偵測）。驗證方法：低風險組 L1 的診斷列（Family 列數、每個小孩 id 的列數與所屬 Family、照片有無），請同事兩台各截一張。
2. **NSPersistentCloudKitContainer 匯入刪除時會套用 cascade；同一批匯入裡「更新」與「刪除」的處理順序未知；跨批次依伺服器變更順序處理。** 這決定第二階段刪空列安不安全（第 1 節 (c) D2-6）。要實機驗證：兩台同 Apple ID，一台開飛航，另一台做完兩階段後等它恢復，看日記與任務紀錄還在不在。
3. 公開庫 FamilySync 的 `_icloud` 是 Create（規格 §4.7、附錄 B），不同 Apple ID 寫不進 family-<code>。第 3 項仍以 `lastModifiedUserRecordName` 驗證是同一個 Apple ID，不靠這條假設。
4. ≤1.7.x 只用 `deviceName` 判斷要不要跳「收到同步資料」（L17:CloudKitSyncService.swift:124-141，`deviceIdentifier` 在 :45-51）；1.8 以後只寫不讀 `deviceName`（`git grep deviceName` 於 dba69fa、aa536eb、a407232 都只有寫入）。更早用 `UIDevice.current.name` 的版本（L17 :41-44 的註解）學到的值就是它自己寫的值，一樣有效。
5. 同一列在每台裝置的 `createdAt` 相同（鏡射欄位）；加入或競態新建的列 `createdAt`＝建立當下（`UserProfile.swift:76`），`ChildSnap` 沒有 `createdAt`（`SnapshotSchema.swift:176-204`），`apply` 也不設它（`SMS:1717-1735`）。所以「`createdAt` 最早」是只看列內容、各台算出同一個答案的規則，而且通常就是原列。
6. 事故家庭：手機是建立者、停在 ≤1.7；iPad 同一個 Apple ID、1.17.x、用代碼加入、iCloud 同步開著。全家開關狀態未知（RUNSHEET_1.17.md:13 的送審狀態是 on），本案兩種都推演。

---
## 1. 重複小孩合併（主項）

### (a) 重複怎麼長出來

先釘住五個事實（程式證實）：

| 事實 | 位置 |
|---|---|
| 主 store 的 13 個 model 全部私有庫鏡射，`iCloudSyncEnabled` 沒設時預設 true | `APP:148`、`:162-164`；`ModelStoreLayout.swift:39-56` |
| `UserProfile.id` 沒有 unique 約束（Models 裡沒有任何 `.unique`；CloudKit 鏡射本來也不允許），同一個 id 可以有多列、分屬不同 Family | `UserProfile.swift:8` |
| `@Query private var families: [Family]` 沒有排序，`families.first`／`families[0]` 在 App 與畫面上約 40 處，選到哪個 Family 不穩定 | `APP:299`、`:406`、`:464`、`:530`、`:671`、`:688`；`SET:179`；`grep -rn 'families.first'` |
| 家長看的小孩與家長清單是**所有 Family**的列；選人頁只看 `families[0]` 的列 | `SET:202-209`（小孩、家長都是 `allProfiles`）；`DashboardView.swift:47-48`；`PPV:32-45` |
| 程式已經承認「同一個家庭在 store 裡出現多份是常態：同 Apple ID 的裝置用代碼加入時會新建一個 Family 再合併快照（成員 id 沿用快照的），鏡射再把兩份帶到彼此的裝置」 | `FamilyMembership.swift:261-265` |

事故的「家長列出 Ruby／Ruby-iPad」正好是兩個 Family 各一位家長被 `SET:207-209` 一起列出來：Ruby 是手機的 Family 經鏡射帶來的，Ruby-iPad 是 iPad 加入時新建的家長（`PPV:1053-1060`）。

**產生路徑逐條推演：**

| # | 組合 | 長出什麼 | id | 照片 | 依據 | 狀態 |
|---|---|---|---|---|---|---|
| M1 | 同一個 Apple ID 的第二台在 store 還空著時用代碼加入（匯入等待 45 秒逾時或使用者按「不等了」：`ICloudImportGate.swift:24`、`:67-78`；說明文案自己寫「之後可能會出現兩個家庭」`:81-83`） | 新 Family（新 UUID）＋家長＋每個小孩一列 | 沿用快照的 id（＝手機原列的 id） | 沒有（`ChildSnap` 不帶照片） | `PPV:1050-1067`；空本機合併時快照小孩全是 remoteOnly、保留 id（`SMS:365-379`），`apply` 新建列再設 `child.id = snap.id`（`SMS:1717-1725`）；`SnapshotSchema.swift:176-204` | 程式證實 |
| M2 | 之後鏡射把手機的 Family 帶進 iPad | 第二個 Family＋原列 | 原 id | 有 | 同上第一列；`FamilyMembership.swift:261-265` | 程式證實 |
| M3 | 鏡射匯入途中 Family 先到、小孩還沒接上，這時剛好 `families.first` 選到它並跑同步 | 那個 Family 裡多一列 | 快照 id | 沒有 | 同步拿 `families.first`（`APP:464-468`、`:530`）；`mergeRemoteChain` 只看 `family.profiles`（`SMS:1377-1380`），本機沒有小孩 → 全部新建（`SMS:1717-1725`）。和等級的 A7（`DataSeeder.swift:36-48`）同型 | 推論 |
| M4 | 手機 1.7 經鏡射也收到 iPad 的 Family；1.7 按「套用」時 `families.first` 剛好是還沒接上小孩的那個 | 1.7 新建一列 | 快照 id | 沒有 | L17:KidHabitTrackerApp.swift:144-151（套用到 `families.first`）；L17:SettingsView.swift:1847-1856（新建列並設 id） | 推論 |
| M5 | 同一台「離開／只清除這台」後重新加入，之後又打開 iCloud 同步 | 第二個加入用的 Family | 快照 id | 沒有 | `DeviceLocalWipe` 不鏡射刪除（`APP:124-130` 的註解）；`PPV:626-631` | 推論（事故沒提） |
| M6 | 快照裡同一個 id 有兩筆（1.7 用 `allProfiles` 匯出，跨 Family 全部帶上：L17:SettingsView.swift:1715-1717；1.17 若同一個 Family 有兩列同 id，`SnapshotSchema.swift:447` 也照樣兩筆） | **不新增列**，但同一列被排在後面那筆覆寫；星星基準取最後一筆 | — | — | 配對第 1 輪每個 id 只配一次，第二筆變 remoteOnly／localOnly 照樣進 merged（`SMS:1270-1279`、`:365-411`）；`apply` 依 id 認領不看 `claimed`（`SMS:1709`）；`ServerBaseline` 後蓋前（`FC/StarEventLedger.swift:329-335`）；§4.7 的 current 也一樣（`FC/CreatorPublishPlanner.swift:186-191`） | 程式證實 |
| M7 | 快照裡同名不同 id（或沒有 id 的舊快照）有多筆 | `apply` 一對一認領、多出來的新建 | 不同 id | 沒有 | 名字配對一對一（`SMS:1282-1301`）；`apply` 名字認領要求未認領且 id 不在 merged（`SMS:1709-1723`） | 程式證實，但前提是已經有不同 id 的來源；事故不太可能 |
| M8 | 1.7「套用」：等級刪掉重插新 UUID、獎勵與範本刪掉重插（id 保留）、範本 cascade 帶走指派與實例 | 不產生小孩重複；等級的暫時重複由 builtinKey／order 收斂 | — | — | L17:SettingsView.swift:1770-1816；`TaskTemplate.swift:33`、`TaskAssignment` 的 instances cascade | 程式證實（第 3 節詳述） |

**三份怎麼來（推論）：** M1＋M2 給出兩份（照片那份來自鏡射、預設圖示那份來自加入），第三份是 M3、M4、M5 其中之一；三條都沿用快照 id，所以三份同 id、只有原列有照片——和事故描述「一份有照片、兩份預設圖示」一致。

```
 手機（1.7，Apple ID X）                           iPad（1.17，Apple ID X）
 Family F_m ─ Ruby、Joseph(J,照片)                 store 空 → 用代碼加入
     │                                               Family F_j ─ Ruby-iPad、Joseph(J,預設)   ← M1
     └──────── 私有庫鏡射 ─────────────────────────► F_m 先到、小孩還沒接上
                                                     families.first＝F_m → 同步合併 canonical
                                                     → F_m 新建 Joseph(J,預設)                ← M3
                                                     小孩接上 → F_m 也有 Joseph(J,照片)       ← M2
 SET:202-209 用 allProfiles → 家長看到三份 Joseph、兩位家長
```

**星星被蓋掉（推論）：** 兩條機制都成立，哪一條是事故的主因要靠匯出資料確認。
1. 1.7 寫的 v3 快照沒有任何時鐘；1.17 合併星星群組時兩邊都退到 `distantPast`，平手保留本機（`SMS:940-943`）。iPad 加入時那一列的星星停在加入當下（`apply` 寫入 `starsUpdatedAt = nil`、`updatedAt = distantPast`：`SMS:1732-1739`），開關關閉（1.16 路線）時永遠不跟上手機；iPad 上傳後手機 1.7 跳提示，按「套用」直接寫星星（L17:SettingsView.swift:1857-1858）。
2. M6：同一個 id 兩筆時，建立者路線的基準 B 與 `apply` 都拿排在後面那筆，可能是舊副本。

### (b) 候選修法

| 候選 | 內容 | 資料遺失風險 |
|---|---|---|
| D0（每個方案都要） | 同 id 防擴散：匯出、配對、基準、§4.7 比對、`apply` 遇到同 id 多筆時取同一筆；不動本機任何列 | 低：不刪列。取錯一筆時是「這一輪星星取舊副本」，和現況同級但改成決定性 |
| A　自動收斂 | 比照 `dedupeBuiltinLevels`（`DataSeeder.swift:49-85`）在啟動與回前景靜默合併 | 高：會刪列（日記搬家後刪殼）、星星值靜默決定；兩台同時跑、或匯入順序不對（假設 2）時可能刪到有內容的列；碰到同名不同 id 誤判就是刪小孩。違反「同步路徑不得靜默刪小孩」的精神 |
| B　家長確認的合併工具 | 偵測自動；動手要家長在合併卡按［合併］並輸 PIN；先自動備份；規則只看列內容 | 中：機制上的風險和 A 相同（cascade 順序），但家長看得到各份的星星與內容、可以先匯出日記；只做一次、只有一台做 |
| C　只擋不合併 | 第 2 項的守門＋D0＋D1，不處理已經長出來的重複 | 低，但事故裝置上的三份永遠在：家長要自己判斷刪哪一份，刪錯就經 cascade 刪掉那一份的日記與紀錄（`UserProfile.swift:38-65` 全是 cascade），而且同 id 刪一份會寫 `.profile` 標記、把另外兩份也判死（`FC/../PendingChildDeletion.swift:99`） |

### (c) 建議方案（D0＋D1 自動，D2＋D3 家長確認＝候選 B）

**D0　同 id 防擴散（不刪列）**
- 新增純函式 `ChildSnapCollapse.collapse(_ children: [ChildSnap]) -> [ChildSnap]`：同 id 多筆時保留一筆。規則（全部只看快照內容）：星星時鐘（`starsUpdatedAt ?? updatedAt ?? distantPast`）最新 → `totalStarsEarned` 較大 → 指派數較多 → 第一筆。沒有 id 的不動。
- 套用點：匯出（`SnapshotSchema.swift:447` 之後，先依同一條規則把本機同 id 的列排序後只取一列；被略過的列的實例與兌換照舊留在本機）；`standardMerge` 配對前兩邊各 collapse（`SMS:338-341`）；`ServerDecodedSnapshot` 解碼後 collapse（`FC/StarEventLedger.swift:386-390`，B 與 §4.7 都吃這一份，所以只改這一處就兩邊一致）；`apply` 依 id 認領時跳過已認領的 snap id（`SMS:1707-1709`：`claimedSnapIds` 已有就 `continue`）。
- 效果：不論快照是誰寫的（1.7 跨 Family 匯出、舊版 1.17），每台都只看到每個 id 一筆、取同一筆；canonical 下一輪就只剩一筆。

**D1　決定性的主家庭（不刪列）**
- 新增 `extension Array where Element == Family { var primary: Family? }`：有任何 profile 的優先 → `createdAt` 最早 → `id.uuidString` 最小。空殼 Family（鏡射途中、或合併後清空的）永遠不會被選到。
- 取代所有 `families.first`／`families[0]`（`APP:373`、`:406`、`:464`、`:481`、`:530`、`:560`、`:671`、`:688`、`:750`、`:768`；`SET:179`、`:1128`、`:1384`、`:1413`、`:1734`、`:1796`、`:2520`；`ApprovalQueueView`、`AgreementSheetView`、`PendingChildDeletionCard`、`ArchivedItemsView`、`RemovedFromFamilyView`、`FamilyDeletedView`、`TwoWaySyncSettingsViews` 各處；以 grep 為準）。
- 這一條同時擋掉 M3（同步不再選到還沒接上小孩的 Family）。M4 是 1.7 的行為，擋不了（第 3 項處理）。
- 小孩與家長清單（`SET:202-209`、`DashboardView.swift:47-48` 等用 `allProfiles` 的）**這一步不改**：合併前家長要看得到所有份，合併卡才有東西可指。

**D2　合併引擎（家長確認後才跑）**

D2-1　偵測（純函式 `DuplicateFamilyDetector.scan(families:)`，啟動、回前景、合併後各跑一次）：
- 相關 Family 群組：小孩 id 集合有交集的 Family 併成一群（同 `FamilyDeletionPolicy.hasUnrelatedFamilies` 的演算法，`FamilyMembership.swift:266-280`），群裡超過一個 Family 就是「同一個家庭多份」。
- 同 id 小孩群組：主家庭群組裡同一個 `id` 有兩列以上。
- 同名不同 id（只報告，不合併）：同一群裡同名、不同 id、兩列都有內容。

D2-2　保留誰（每台算出同一個答案）：
- Family：`primary` 的規則（有小孩 → `createdAt` 最早 → id）。
- 小孩列（同 id）：`createdAt` 最早 → `updatedAt` 最早 → 有照片 → 名字；全部相同就**不選、不刪**（列入診斷，等下次）。不用「有照片」或「歷史多」當第一順位：照片與歷史都會在合併時搬過去，保留哪一列只是容器；`createdAt` 最早就是原列（假設 5），而且和家人順序（`UserProfile.swift:200-202`）一致。

D2-3　第一階段（一次存檔，只搬不刪非葉節點）：
1. Family 合併：保留 Family 以外的 Family，把 `profiles`、`taskTemplates`、`rewards`、`levelDefinitions` 的反向關係（`UserProfile.family`、`TaskTemplate.family`、`Reward.family`、`LevelDefinition.family`）改指向保留 Family；`tombstonesData` 取聯集（`Family.setTombstones`，`Family.swift:243-246`）；約定設定比 `penaltySettingsUpdatedAt` 新者；旅行共享四欄用 `SnapshotMergeService.arbitrateTravelShare`（`SMS:889`）；名稱、PIN、全勤設定沿用保留 Family（卡上寫明）。被清空的 Family 記進日誌，第二階段刪。
2. 範本／獎勵／等級同 id 去重：保留 `updatedAt` 新者的欄位、`builtinKey` 非 nil 者勝；`TaskAssignment.template`、`RewardRedemption.reward` 改指向保留列；等級是葉節點直接刪；範本、獎勵的輸家（有 cascade 關係）記進日誌第二階段刪。同 builtinKey 不同 id 的預設等級交給既有的 `dedupeBuiltinLevels`。
3. 小孩同 id 合併，欄位：
   - 名字、`avatarName`、生日、性別：`updatedAt` 新者整組勝（`SMS:931-933` 的規則 5）；生日、性別 nil 不蓋掉非 nil（`SMS:1729-1731` 同一條）。
   - `avatarImageData`：非 nil 勝；多份都有就取 `updatedAt` 新者。
   - 星星群組：星星時鐘（`starsUpdatedAt ?? updatedAt`）最新那列整組（`SMS:940-943` 同一條，不取 max、不加總）。卡上列出每一份的星星；家長若選別的值，合併完成後走既有的「校正星星」：記錄器啟用時記一筆 `adj:` 事件（`SVC:1177-1189` 的 `recordCardAdjustment`），沒啟用（1.16 路線）就直接寫值並把 `starsUpdatedAt` 設成現在。
   - `updatedAt` 取各列最大值，`createdAt` 留保留列的。
4. 小孩的關係逐一改指向保留列（欄位名照 model）：
   | 關係 | 改哪個欄位 | 同 id 重複時 |
   |---|---|---|
   | 指派 | `TaskAssignment.assignedTo` | 同 id 指派：保留 `updatedAt` 新者欄位；輸家的實例改指 `TaskInstance.assignment`；輸家指派記日誌第二階段刪 |
   | 任務實例 | `TaskInstance.assignment`（隨指派）、補救實例 `TaskInstance.makeupChild` | 同 id 實例：`SnapshotMergeService.instanceWinner`（`SMS:1208`，規則 3）勝者欄位寫進保留列，輸家是葉節點，直接刪 |
   | 兌換 | `RewardRedemption.redeemedBy` | 規則 4：已決定勝未決定，否則 `updatedAt` 新者；輸家直接刪 |
   | 成長紀錄 | `GrowthRecord.child` | `updatedAt` 新者；輸家直接刪 |
   | 約定 | `PenaltyRecord.child`（`makeupInstanceId` 是實例 id，不用改） | `updatedAt` 新者；輸家直接刪 |
   | 徽章 | `Achievement.child` | 同 `badgeId` 留 `earnedAt` 早者（`SMS:1858-1872` 的 childBadgeKeys 同一條）；輸家直接刪 |
   | 連續天數 | `StreakRecord.child`（一對一） | 留 `updatedAt` 新者欄位、`longestStreak` 取大（規則 5）；輸家直接刪 |
   | 日記 | `DiaryEntry.child` | **一律只搬不刪**，同 id 也兩列都留 |
5. 若目前登入的身分（`appState.currentProfile`）是輸家列，改成保留列（同 id）。
6. 存檔前把整組（所有相關 Family 的完整匯出＋日記清單，不含錄音照片本體）寫一份本機備份（比照 `PreActivationBackup` 的位置與保留期）；存檔失敗 `rollback`（同 `SMS:1980-1990` 的作法）。

D2-4　不用動的 1.17 機制（同 id 合併的最大好處）：小孩 id 沒變，所以 `StarEvent.child`（`FC/StarEventLedger.swift:32`；事件 id 由 src 推出，本來就改不了）、`PendingChildDeletions`（以 id 為鍵，`PendingChildDeletion.swift:27-64`）、`extStarsWritten`／`AppliedMirror`／`UnexplainedStars`／`SelfWrittenStars`、`extDailyBonus` 的 childId、`DeletionVault` 的 entityId、刪除偵測器（看「本輪前本機實體」的 id，SVC:1649）**全部照常有效**，不需要改指向、也不會被當成新刪除。成員、§5.4 延遲發布、vault 一行都不用碰。

D2-5　**同 id 絕不寫 `.profile` 刪除標記**：標記以 (id, kind) 為鍵（`Family.swift:192-198`、`:255-267`），寫了就是把保留列一起判死——1.16 以上每台出「另一台裝置刪除了『Joseph』」卡、建立者走 §5.4 延遲發布、1.13 串聯硬刪（規格 §5.5）。同 Apple ID 的其他裝置靠鏡射收斂；其他 Apple ID 的裝置本來就只有一列（`apply` 依 id 認領），canonical 經 D0 變成一筆後它們什麼都不用做。

D2-6　第二階段（刪空列）：
- 刪的對象只限日誌裡的列，而且刪之前再確認一次**沒有任何關係**（小孩：八種關係全空；指派：沒有實例；範本：沒有指派；獎勵：沒有兌換；Family：沒有任何子項）。有東西的不刪、重新跑偵測。
- 時機：第一階段存檔之後，這台觀察到一次**開始時間晚於第一階段**、而且成功結束的鏡射匯出事件（`APP:800-812` 的 `handleMirrorEvent` 加記 `.export`），再過 10 分鐘；鏡射沒開（`ICloudImportGate.mirroringActiveKey` 為假）時可以立刻刪。
- 理由（假設 2）：一起存檔的話，「改指向」和「刪父列」在同一批匯出、另一台匯入順序不定，先刪父列就 cascade 掉還沒改指向的子列，再把刪除匯出回來。等第一階段先到伺服器，另一台照伺服器變更順序匯入時，改指向會先於刪除。
- 只有做第一階段的那台刪（日誌在本機）。另一台若也被家長按了合併，它的第一階段只是搬（同一條決定性規則、結果相同）；刪除仍各自只刪「這台日誌裡、而且已經是空的列」，兩邊各留一列的情況靠 D2-2 的平手不刪擋住。
- `FamilyLifecycleTests.swift:428-432` 要求 `APP` 原始碼裡沒有 `modelContext.delete(`：刪除寫在新的服務檔，`APP` 只呼叫。

**D3　畫面**
- 總覽：`SyncConfirmationCardsView`（`DashboardView.swift:121`）上方一張橫幅「這台裝置上 Joseph、Ethan 各有 3 份資料（可能是 iCloud 從同一個 Apple ID 的另一台帶來的）」→［檢視並合併］。
- 「設定 → 小孩管理」（`SET:3145`）同一張卡。卡內逐位列出每一份：所屬家庭名稱與建立時間、照片有無、星星（目前／累積）、任務紀錄筆數、兌換筆數、日記筆數；下方說明「合併後保留最早建立的那一份，其他份的任務、兌換、成長、約定、日記都搬過去；星星預設採最近更新的那一份，可以改」；［先匯出日記］（沿用 `DiaryExportView`）、［合併］（家長 PIN；PIN 接受群組裡任何一個 Family 的密碼，合併後以保留 Family 的密碼為準，卡上寫明）。
- 同名不同 id 另一張資訊卡：「Joseph 有兩位，資料各自獨立。如果是同一個孩子，請保留紀錄較多的一位，另一位在確認他的日記已匯出後再刪除」——不提供合併按鈕。

**同名不同 id 為什麼本案不合併**：事件 `child` 指向被併掉的 id，成員記錄與各台 outbox 裡的那幾筆改不了（id 由 src 推出），建立者會留成 `heldForMissingChild`、90 天後由 3a 以略過結案（規格 §4.5 最後一列），星星就丟了；要不丟得在建立者本機與 `extDeletionLogJSON` 既有 JSON 裡加一張「併入」對照表，舊版建立者重寫時會丟掉那個 key。另外它必須寫 `.profile` 標記，其他 Apple ID 的 1.13 會串聯硬刪那一份（含那台在那一份下記的日記）。成本與風險都和同 id 不同級，列入殘留另案。

### (d) 相容性

| 對象 | 同 id 合併之後 |
|---|---|
| 同 Apple ID 的 1.17.4 | 鏡射收到搬移與刪除；它的偵測器看不到重複，卡自己消失 |
| 同 Apple ID 的 1.17.0–1.17.3、1.16、1.13 | 鏡射收到搬移與刪除；第二階段之前它們的匯出可能還有同 id 兩筆，D0 在讀取端收掉 |
| 同 Apple ID 的 1.7 | 沒有 tombstone（L17:Family.swift 沒有 `tombstonesData`；`Family.swift:43-47` 註明 1.8 才加）。它不需要：同 id 合併本來就不寫標記，刪列靠鏡射。1.7 下次「套用」（第 3 項以前）不會帶回被合併的列：它只在 id 與名字都對不上時新建（L17:SettingsView.swift:1835-1856），合併後的快照一個 id 一筆、名字相同，認領得到；它的匯出若又帶出同 id 兩筆（鏡射還沒到的空窗），D0 收掉 |
| 其他 Apple ID（任何版本） | 不受影響：它們本來每個 id 一列；canonical 從兩筆變一筆不構成刪除 |
| schema／`FamilySnapshotData` | 不改。D0 只是「一個 id 只寫一筆」，舊版本來就會這樣寫 |

### (e) 情境測試（現況紅 → 修後綠）

新檔 `KTT/TimeTravelDuplicateChildScenarioTests.swift`（骨架見第 4 節 G17–G21）：

| 測試 | 劇本 | 現況 | 修後 |
|---|---|---|---|
| `testMirrorPlusJoinMakesTwoCopies_mergeLeavesOne` | 建立者 C（Apple ID X）小孩 K 有照片；同 Apple ID 的 iPad I 空 store `joinByCode`（G18）→ `mirror(C, into: I, .full)`（G17） | I 有 2 個 Family、id K 兩列（紅在「偵測器找得到、合併後只剩一列」這兩條斷言：偵測器與合併還不存在） | 偵測到一群；合併後 1 個非空 Family、K 一列、照片在、家長兩位都在保留 Family |
| `testPartialMirrorRaceMakesThirdCopy` | 承上但 `mirror(.familyShell)` 先到 → `roundWithFirstFamily(I, pick: shell)`（G19，模擬 `families.first` 選到空殼）→ 再 `mirror(.linkProfiles)` | K 三列（M3 重現） | 用 `primary` 跑同一輪不會選到空殼，K 兩列；合併後一列 |
| `testLegacyApplyOnUnlinkedFamilyMakesThirdCopy` | 手機 L（1.7）以 `apply17`（G20）套用到還沒接上小孩的 Family | K 三列（M4 重現；這條修後**仍紅**的是「1.7 不新建」——那是 1.7 行為，斷言改成：合併工具收得掉） | 合併後一列 |
| `testDuplicateIdSnapshotDoesNotOverwriteStars` | canonical 被 `writeLegacyV3` 寫成同 id 兩筆（第二筆星星是舊值）→ 建立者一輪、成員一輪 | 建立者 B 取第二筆（舊值）、成員本機被第二筆覆寫 | 兩台都取 D0 的那一筆；canonical 下一輪只剩一筆 |
| `testMergeMovesHistoryToKeeper` | K 兩列：保留列有 3 筆實例、1 筆兌換；輸家列有 2 筆**不同 id**實例（iPad 上新做的）、1 筆同 id 實例、1 筆日記、1 筆成長、1 筆約定、1 個徽章 | 無合併工具 | 保留列：實例 5 筆（同 id 那筆依規則 3 收成一筆）、日記 1、成長 1、約定 1、徽章不重複；第一階段後輸家列八種關係全空、還在；第二階段後不見；沒有任何 `.profile` 標記 |
| `testSiblingAndMemberConvergeAfterMerge` | 合併後 `mirror(I, into: C, .replace)` 模擬鏡射收斂；成員 M（另一個 Apple ID）照常一輪 | — | C 一列、星星不變；canonical 一筆；M 本機沒有任何刪除卡、`PendingChildDeletions` 空、星星不變 |
| `testKeeperChoiceIsContentOnly` | 兩個 store 以不同插入順序建出同樣三列 | — | 兩邊選到同一列（看 `createdAt`）；三列 `createdAt` 全同時不選、不刪 |
| `testMergeNeverLosesStars` | K 兩列星星 10／7（時鐘一新一舊），outbox 有 1 筆 +2 未套用事件 → 合併（預設）→ 建立者一輪；另一支家長改選 7 | — | 預設：本機 10、canonical＝10＋2、沒有 §4.8 卡、A 只多那一筆；改選 7：多一筆 `adj:`（−3），canonical＝7＋2，沒有重複套用 |
| `testPhaseTwoWaitsForExport` | 第一階段後沒有匯出事件 | — | 不刪；送一個開始時間晚於第一階段的成功匯出事件、過 10 分鐘 → 刪；輸家列若被塞回一筆實例 → 不刪、重新偵測 |

單元測試（各自的類別）：`ChildSnapCollapseTests`（規則、沒有 id 不動、單一筆恆等）、`FamilyPrimaryTests`（空殼不選、`createdAt`、平手看 id）、`DuplicateFamilyDetectorTests`（群組化、同名不同 id 只報告）。

**實機（不能用骨架做，假設 2）**：兩台同 Apple ID，B 開飛航；A 合併、等第二階段完成；B 恢復網路 → B 的日記、任務紀錄、兌換都在保留列，A 也沒有被刪回來。這一條沒過，D2-6 改成「永遠不刪，只把空殼移到被清空的 Family」並把小孩清單改成只列主家庭（第 6 節殘留 1 的退路）。

### (f) 要改的既有測試
- 沒有既有測試斷言同 id 多筆的行為（`grep duplicate` 只有等級、指派、獎勵牆等），D0 不會讓既有測試變紅；但 `MergeSemanticsTests` 與 `SnapshotMergeTests` 要整包重跑（配對前多一層 collapse）。
- `TravelStoreSplitTests.swift:241`、`:296-325` 用的是測試自己的 `families.first`，不受 D1 影響。
- `FamilyLifecycleTests.swift:428-432`（`APP` 不得出現 `modelContext.delete(`）：照 D2-6 把刪除放服務檔，不改這支測試。
- `FamilyLifecycleTests.swift:319` 一帶（三語文案必須齊）：新文案三語都要加。

### (g) 工作量與風險
- D0 約 1 天；D1 約 1 天（機械取代＋單元測試）；D2 約 2.5 天；D3 約 1.5 天；骨架 G17–G21 約 1.5 天。合計約 7.5 天。
- 風險：D0 低；D1 中低（主家庭換人會改變 iPad 上看到哪一份，合併前「加入時建的那一份」退到幕後——但它的資料都還在、家長清單照樣列出）；D2 中高（第二階段的 cascade 順序，靠實機驗證把關；欄位規則寫錯就是丟日記或星星）。

---
## 2. 同 Apple ID 加入守門

### (a) 現況

- 唯一會新建 Family 的加入入口是 Onboarding 的「加入現有家庭」：`searchFamily`（`PPV:1010-1035`）→ `fetchSnapshot`（`SVC:2655-2668`）→ `joinFamily`（`PPV:1037-1108`）新建 `Family`＋家長、`mergeRemote`、寫代碼、`FamilyRoleStore.set(.member)`（`PPV:1084`）、要求設新 PIN。現有守門只有「未登入 iCloud」（`PPV:883-884`、`:1013-1018`）與「iCloud 同步關著」的說明（`PPV:885-891`），沒有同 Apple ID 判斷。
- Onboarding 只在 `families.isEmpty` 時出現（`APP:398-404`）；鏡射在查詢與按加入之間到了，畫面會換掉（`APP:816-822` 的重建），但 `joinFamily` 本身沒有再檢查一次。
- 設定頁的加入只剩「家庭代碼遺失」時的「重新連結原本的家庭」：不建 Family，合併進現有的家庭、角色清成 unknown（`SET:1795-1867`、`:1869-1915`，`FamilyRejoinPolicy.looksLikeSameFamily` 在 `FamilyMembership.swift:1006-1015`）。這正是同 Apple ID 該走的路。
- 規格 §2.2（`SYNC_1.17_SPEC.md:215-216`）「同一個 Apple ID 的第二台用代碼加入時 familyRole 是 member，但走建立者路線」在程式裡的判法：`FamilySyncRoute.decide`（`FC/FamilySyncRoute.swift:36-52`）比「釘住的建立者」與「記錄的建立者（解析後）」是否都等於這台的 userRecordName。
  - 建立者的 userRecordName **沒有存在任何自訂欄位**：是 CloudKit 系統欄位 `creatorUserRecordID`（`FC/FamilyCloudGateway.swift:415`）；自己建的記錄伺服器回 `__defaultOwner__`，要用 `AppleIDRelation.resolvedName` 換成實名（`FamilyMembership.swift:103-111`）。
  - 這台的 userRecordName：`gateway.currentUserRecordName()`＝`CKContainer.userRecordID()`，同一個 App 生命週期快取（`FC/FamilyCloudGateway.swift:135-141`）。
  - 釘住的建立者：`FamilyCreatorPin`（UserDefaults `familyCreator.<code>`，還沒釘才寫，`FamilyMembership.swift:120-143`），由 `pinCreator`（`SVC:3034-3039`）在 `fetchSnapshot`（`SVC:2661-2662`）與每一輪讀記錄（`SVC:666`）時寫。
  - `FamilyRoster` 不辨識兄弟裝置：同 Apple ID 的裝置走建立者路線、不寫成員記錄，所以永遠不在名單上（規格 §3.4，`SYNC_1.17_SPEC.md:474`）；兄弟建立者之間只靠裝置識別碼分 vault（`FC/CreatorPublishPlanner.swift:510-517`、`SVC:436-443`）。`CreatorEventPins` 管的是成員記錄的保留集合，和兄弟無關。
- 副作用：同 Apple ID 的第二台被設成 `member`（`PPV:1084`），設定頁照 `FamilyDeletionOptions` 只給「離開家庭並清除這台」；它加入時另設的 PIN 屬於新建的 Family，鏡射之後兩個 Family 兩個 PIN，用哪一個看 `families.first`。產品沒有「新增家長」（只有 `PPV:1053-1060` 與 `DataSeeder.swift:104-110` 會建家長），所以「家長列表多一個名字」不是功能，是這條路的副作用。

### (b) 候選修法

| 候選 | 內容 | 邊界 |
|---|---|---|
| A　Apple ID 一樣就擋 | 查到的記錄建立者＝這台 Apple ID → 不加入，說明「資料會自動透過 iCloud 同步」 | 鏡射一直不來（建立者那台關了 iCloud 同步）時卡住；這台 iCloud 同步關著時其實可以加入（不會重複），擋了反而沒路 |
| B　store 已有 Family 就擋 | `joinFamily` 動手前數 Family | Onboarding 本來就只在沒有 Family 時出現，只擋得到查詢到按加入之間的空窗；擋不到「鏡射還沒到」這個主因 |
| C　允許但走「已在家庭」路線 | 同 Apple ID 時不建 Family：記下代碼，等鏡射把家庭帶來後接上（同設定頁「重新連結」） | 要一個等待畫面與逾時出口；鏡射來的家庭和查到的不是同一個（`looksLikeSameFamily` 不成立）時不能接 |

### (c) 建議方案（A 的判斷＋C 的去處＋B 的再檢查）

1. **查詢時判斷關係**：`fetchSnapshot` 旁邊加 `lookupFamilyForJoin(code:) -> (snapshot, relation)`，用同一筆記錄算 `AppleIDRelation.classify(recordCreatorName: record.creatorUserRecordName, currentUserName: await currentUserRecordName())`（`FamilyMembership.swift:87-92`：`__defaultOwner__` 直接判成同一人，不必等身分）。不多讀一次記錄。
2. **決策表**（純函式 `SameAppleIDJoinPolicy.decide`）：
   | 關係 | 這台 iCloud 同步 | 結果 |
   |---|---|---|
   | 同一個 Apple ID | 開（`TravelShareSettings.isICloudSyncEnabled`，且 `ICloudImportGate.mirroringActiveKey`） | `.waitForMirror`：顯示「這個家庭是用這個 Apple ID 建立的，資料會由 iCloud 帶過來，不需要加入」，記下 `PendingSameAppleIDJoin{code, 快照小孩 id, at}`（本機 UserDefaults），進等待頁 |
   | 同一個 Apple ID | 關 | `.joinWithWarning`：照舊加入，加一句「之後不要在這台打開『啟用 iCloud 同步』，否則會出現兩份家庭資料」（`iCloudOffAfterLeaving` 那段文案的同類） |
   | 不同 Apple ID | — | `.join`（現況） |
   | 拿不到（離線、沒登入、欄位缺） | — | `.join`（fail-open；之後由第 1 項收尾） |
3. **等待頁**：沿用 `ICloudImportWaitingView` 的樣式但不設 45 秒逾時；出口兩個：［再等等］與［不等了，在這台建立一份］（後者確認框寫「之後 iCloud 帶來原本的資料時會出現兩份，需要到設定合併」，走原本的 `joinFamily`）。
4. **接上**：`APP` 偵測到 `families` 從空變非空、而且有 `PendingSameAppleIDJoin` 時，呼叫服務檔 `SameAppleIDJoin.resolveIfArrived(families:)`：主家庭的小孩 id 與記下的快照小孩 id 有交集（`FamilyRejoinPolicy.looksLikeSameFamily`）→ 寫 `familyCode`、`FamilyRoleStore.clear()`（同 `SET:1830-1832`）、清掉 pending；沒有交集 → 不接，留著 pending，設定頁照舊顯示「家庭代碼遺失」卡。只寫代碼不呼叫 `generateFamilyCode`（`FamilyLifecycleTests.swift:450-465` 照樣綠）。
5. **再檢查**：`joinFamily` 第一行 `fetchCount(FetchDescriptor<Family>()) > 0` → 不建 Family，改走同一個 relink。

### (d) 相容性
- 只改這台的加入流程，雲端不動。舊版裝置不受影響。
- 拿不到關係時照舊加入，和現況完全相同。

### (e) 情境測試
- 純函式 `SameAppleIDJoinPolicyTests`（四列決策表，加 `__defaultOwner__` 與實名兩種寫法；Fake 可設 `CKCurrentUserDefaultName`，`KTT/FakeFamilyCloudGateway.swift:30`）。
- `TimeTravelDuplicateChildScenarioTests.testSameAppleIDJoinWaitsForMirror`：同 Apple ID 的 iPad 空 store 查代碼 → 現況（`joinByCode`）會建第二個 Family；修後 decision＝`.waitForMirror`、沒有 Family → `mirror(C, into: I, .full)` → `resolveIfArrived` 接上代碼 → I 只有 1 個 Family、K 一列、家長只有 Ruby、角色 unknown；I 下一輪走建立者路線。
- `testSameAppleIDJoinWithICloudOffStillJoins`：iCloud 同步關 → 照舊加入、沒有等待。
- `testArrivedFamilyUnrelatedIsNotAttached`：鏡射來的是另一個家庭（小孩 id 不交集）→ 不寫代碼。
- `testJoinRechecksStoreBeforeCreatingFamily`：查詢後、按加入前先 `mirror` → 不建 Family。

### (f) 要改的既有測試
- `FamilyLifecycleTests` 的原始碼掃描（`:450-465`、`:490-497`）不受影響；`:319` 起的三語文案檢查要把新字串納入。
- `FamilyMembershipTests` 不改，只加新測試。

### (g) 工作量與風險
- 約 1.5–2 天（含等待頁與三語文案）。
- 風險中低：決策錯成「同一人」會讓真的不同 Apple ID 的家長加不進去——判斷只認伺服器回的 `__defaultOwner__` 或實名相等，錯判機會低；等待頁讓同 Apple ID 而建立者那台沒開 iCloud 同步的人多按一次。

---
## 3. 殘留 1.7 裝置的保護

### (a) 現況

**1.7 會做什麼（程式證實）：**
- 冷啟動時讀 family-<code>，`deviceName` 和自己的識別碼不同就跳「收到同步資料」（L17:KidHabitTrackerApp.swift:144-157、`:238-249`；L17:CloudKitSyncService.swift:124-141）。1.17 每次寫都用自己的識別碼（`SVC:826`、`FC/CreatorPublishPlanner.swift:525`），所以 1.17 一寫，1.7 下次冷啟動就跳。
- 按「套用」＝`applyFamilySnapshot` 整份覆蓋到 `families.first`（L17:SettingsView.swift:1762-1880）：等級全刪重插新 UUID、沒有 builtinKey（:1770-1778）；獎勵、範本全刪重插、id 保留（:1783-1816）——範本 cascade 帶走所有指派與實例（`TaskTemplate.swift:33`、`TaskAssignment` 的 instances），獎勵 cascade 帶走兌換（`Reward.swift:27`），已退役的範本與獎勵因為不在快照裡（只匯出 active，`SnapshotSchema.swift:425`、`:437`）就此消失；快照裡沒有的小孩（id 與名字都對不上）直接刪（:1827-1832）；星星直接寫入、不推任何時鐘（:1857-1858）。
- 1.7 平常每次編輯都盲寫 v3 快照（`syncNow`，L17:CloudKitSyncService.swift:151-160、`saveOverwriting` :250-260），ext* 保留（規格 §2.7 第 3 條）。

**1.17 現在怎麼應對：**
- §4.7 偵測只在記錄上已有 extEpoch 時做（`FC/FamilyRecordExtras.swift:185-189`）：`SHA256(dataJSON) != extDataHash` 就是舊版寫的；逐一比 `extStarsWritten`，星星不同的小孩出卡（`FC/CreatorPublishPlanner.swift:181-200`），結果存進 `LegacyOverwriteStore`（`SVC:2010-2014`），卡上［保留／改回／手動］改回都以 `adj:` 事件做（`SVC:1191-1217`）。
- **內容會自動重新發布**：同一輪先把舊版的 dataJSON 合併進本機（`SVC:1844`），再從本機匯出發布（`SVC:1881`）；v3 沒有時鐘，合併時本機勝（`SMS:940-943`），沒有 `tombstones` 欄位就保留本機的標記——所以刪除標記、任務實例（30 天）、兌換（90 天）都回到 canonical。**星星不自動回**：基準 B 就是舊版寫的值（`FC/CreatorPublishPlanner.swift:174`），只靠卡片。開關關閉（1.16 路線）時一樣合併後上傳（`SVC:790-797`），只是沒有 §4.7 卡。
- 檔頭承諾「下一輪 1.8 裝置會還原」（`SVC:41-46`）**只對公開記錄成立**，前提是 1.17 那台的本機資料還完整。舊版在**同一個 Apple ID**上按「套用」時不成立：它在本機做的刪除經私有庫鏡射，直接進 1.17 那台的 store——
  - 範圍外的歷史（30 天以前的實例、90 天以前的兌換，`SnapshotSchema.swift:387`、`:394`）與已退役的範本、獎勵：兩邊都沒了，救不回來。
  - 等家長決定刪除（parked）的小孩、§6.3「只在這台」的小孩：不在 dataJSON（`SnapshotSchema.swift:447` 的 `hiddenChildIds`），1.7 照 :1827-1832 刪掉，鏡射到 1.17 那台時依 1.17 的 model cascade，**日記一起刪**（`UserProfile.swift:64-65`）。
  - 等級：新 UUID、沒有 key；1.17 啟動時 `backfillBuiltinKeys`（`APP:546`）按中文原名認回 key，合併時依 builtinKey／order 配對、`apply` 把 id 改回 canonical（`SMS:203-208`、`:1546-1556`），會收斂；`dedupeBuiltinLevels` 在鏡射空窗可能把 1.7 新插的那列判成重複並寫 `.level` 標記，標記的是新 UUID，不影響 canonical 那一列，下一輪會補回。
  - 獎勵、範本：id 保留，第 1 輪 id 就配得上，`builtinKey` 由「非 nil 勝」補回（`SMS:1631-1633` 一帶）。`pairEntities` 的 builtinKey／title fallback 用不到——**夠**，不需要比照等級去重。
  - 星星：1.7 直接寫值、不推時鐘，鏡射到 1.17 那台時本機時鐘沒有比 canonical 新，§4.8 不成立，下一輪被重算成 canonical＋待套用（`SVC:2395-2440`）——等於 1.17 把它改回去；1.7 之後若又上傳，才由 §4.7 出卡。
- 1.7 也是第 1 項 M4、M6 的來源（跨 Family 匯出、套用到還沒接上小孩的 Family）。

### (b) 候選修法

| 候選 | 內容 | 評估 |
|---|---|---|
| A　偵測到就重新發布＋提示 | 本機＋標記的完整狀態重新發布 | 內容部分**現況已經是**（同一輪合併後發布）；星星自動改回會蓋掉舊版可能合理的加扣星（F18），維持卡片。只剩加強提示 |
| B　獎勵／範本比照等級去重 | | 不需要：1.7 保留 id，第 1 輪就收斂 |
| C　什麼都不做，只寫 §9 | | 「套用」造成的歷史與 parked 小孩日記遺失照舊 |
| D　**沿用舊版寫入者的 `deviceName`** | 學到同 Apple ID 的 ≤1.7 識別碼後，1.17 寫入時 `deviceName` 用它 | 1.7 不再跳「收到同步資料」，就沒有「套用」；1.7 透過鏡射照樣拿到 1.17 合併後的資料（包括其他家長的修改）。只動既有欄位的內容 |

### (c) 建議方案（D＋A 的提示）

1. **學**：建立者路線與 1.16 路線讀到 family-<code> 時，`SnapshotVersionProbe.version(of: dataJSON) ≤ 3`，而且 `AppleIDRelation.resolvedName(record.lastModifiedUserRecordName, currentUserName: me) == me`，而且 `deviceName` 不是空的、不等於這台自己的識別碼 → 存進本機 `LegacyAlertMimic.<code>`（UserDefaults：`{deviceName, learnedAt, lastSeenAt}`，只留最新一台）。`version ≤ 3` 才學：1.8 以後寫 v4、不讀 `deviceName`，學它沒有意義。180 天沒再看到 v3 寫入就清掉。
2. **用**：`CreatorPublishContext` 加 `recordDeviceName`（預設＝`deviceIdentifier`），`FC/CreatorPublishPlanner.swift:794-795` 改傳它；1.16 路線 `SVC:820-827` 同樣用學到的值。`vaultRef` 與 `extWriter` 照舊用這台真正的識別碼（`FC/CreatorPublishPlanner.swift:510-517`），診斷不受影響。整個家庭刪除的標記（`SVC:3194`）不改。
3. **開關關閉時也做**：事故家庭可能根本沒開過雙向（那時記錄沒有 extEpoch，§4.7 不偵測），最需要保護的正是 1.16 路線。這打破 `SVC:672-680` 註解的「開關關閉時完全不走新路徑」，**要 Austin 決定**；不同意的話只在建立者路線做。
4. **提示**：`LegacyWritersCard`（`TwoWaySyncSettingsViews.swift:359-410`）與 §4.7 卡加一句「這台舊版裝置若跳出『收到同步資料』，請按［略過］，並盡快更新到最新版」。學到之後它不會再跳，但學到之前、或重裝之後仍可能跳。
5. **文件**：`SVC:36-46` 檔頭改寫成實際範圍（公開記錄會還原；同 Apple ID 舊版「套用」造成的本機刪除不會）；規格 §8「建立者 Apple ID 上同時有新舊裝置」表加 1.7 一列，§9 加 F33（第 6 節）。

### (d) 相容性
- 1.8 以後所有版本都不讀 `deviceName`（假設 4），不受影響；1.17 自己也只拿它當 §4.7 卡上的名稱（`FC/CreatorPublishPlanner.swift:200`）與舊版寫入者清單的鍵（`FC/LegacyOverwriteStore.swift:90`），真正的舊版寫入一樣靠雜湊偵測。
- 不同 Apple ID 的 1.7 成員：寫不進來（假設 3），學不到它，它照舊跳提示——它的「套用」只影響它自己的 Apple ID。
- 1.7 升級後：學到的值留著無害，180 天後清掉。

### (e) 情境測試
新檔 `KTT/LegacyAlertMimicTests.swift`＋骨架 G20：
- `testCreatorWritesLegacyDeviceNameAfterV3Write`：`writeLegacyV3(deviceName: "legacy-17", asUser: creatorId)` → 建立者一輪 → `serverDeviceName() == "legacy-17"`（現況紅：寫的是 `dev-C1`）；`L17AlertPredicate(record, own: "legacy-17")`（測試內照抄 L17:CloudKitSyncService.swift:133-136）為假。
- `testNoMimicForV4WriterOrOtherAppleID`：1.16 寫 v4、或 `lastModifiedUserRecordName` 不是自己 → 照舊寫自己的識別碼。
- `testLegacyRouteAlsoMimics`（Austin 同意第 3 點才留）：開關關、1.16 路線上傳 → 同上。
- `testVaultRefAndWriterKeepRealIdentifier`：`extWriter`、vaultRef 仍是 `dev-C1`。
- 既有 `TimeTravelCreatorSiblingScenarioTests.testHarness_creatorSiblingSharesTheRecord`（`:24-50`）沒有舊版寫入者，照樣綠。

### (f) 要改的既有測試
- 無斷言需要改；`CreatorPublishTests`、`CreatorRouteTests`、`TimeTravelCreatorSiblingScenarioTests` 整包重跑。

### (g) 工作量與風險
- 約 1–1.5 天。
- 風險低到中：錯學成別台（例如其實是不同 Apple ID）會讓那台不再自動收到更新——以 `lastModifiedUserRecordName` 擋住；學到之前那一段保護不了；做不到的部分：1.7 的「套用」本身、它的盲寫、它對 parked 小孩的刪除都是 1.7 已上架的行為，1.17 改不了，只能讓它沒機會按。

---
## 4. TimeTravelHarness 要補的能力

現有骨架每台一個 store、一個 `let family`（`KTT/TimeTravelHarness.swift:43-75`）；同 Apple ID 的鏡射只有兩種替身：「canonical 合併進空 store」（`joinSiblingOfCreator`，`KTT/TimeTravelHarness+CreatorSibling.swift:36-43`）與「只搬小孩刪除標記」（`mirrorChildDeletion`，`:65-77`）。**模擬不了私有庫鏡射把另一台的列（同 id、不同物件）帶進來**，也沒有多個 Family、`families.first` 的不穩定、1.7 寫入與套用。要補：

| # | 能力 | 誰需要 | 負責 | 放在哪裡 |
|---|---|---|---|---|
| G17 | `mirror(_ source:, into target:, scope:)`：在 target 的 store 以**同樣的 id 新建物件**複製 source 的列，模擬鏡射。`scope`：`.familyShell`（只有 Family 列、沒有任何關係）、`.linkProfiles(familyId)`（把那個 Family 的小孩與全部子孫補上並接回）、`.full`（Family＋全部子孫）、`.replace`（清空 target 後整份複製＝鏡射收斂後的狀態）。日記只複製中繼資料欄位。**做不到**：Core Data 匯入的批次與 cascade 順序（假設 2 只能實機驗證） | 1、2 | A | 新檔 `KTT/TimeTravelHarness+Mirror.swift` |
| G18 | `joinByCode(on:)`：`OnboardingView.joinFamily` 的資料面逐行照抄（`PPV:1044-1084`：新 Family＋家長＋`mergeRemote`＋角色 member），可對已有 Family 的 store 呼叫 | 1、2 | A（B 共用） | 同上 |
| G19 | 多 Family 的裝置：`families(of:)`（從 context 抓）、`rows(of: kidId, on:)`（跨 Family 同 id 的列）、`roundWithFamily(_ device:, pick: .first(Family) / .primary)`（把指定的 Family 傳給 `syncAndWait`，重現 `families.first` 選到空殼） | 1 | A | 同上 |
| G20 | 舊版工具：`writeLegacyV3(from:deviceName:asUser:)`——照 L17:SettingsView.swift:1629-1745 的格式（version 3、沒有時鐘、`children` 取**整個 store**的小孩），經 `saveOverwritingFamilyRecord` 寫入（ext 保留，同 L17 `saveOverwriting`），Fake 的 `lastModifier` 設成 `asUser`；`apply17(_:on:family:)`——L17:SettingsView.swift:1762-1880 的測試內副本（用現在的 model，等級不給 builtinKey） | 1、3 | B（A 共用；B 先做） | 新檔 `KTT/TimeTravelHarness+Legacy17.swift` |
| G21 | 合併工具的資料面：`mergeDuplicates(on:pickStars:)`（偵測 → 計畫 → 第一階段，PIN 用 `ParentPINProof`）、`finishMergePhaseTwo(on:simulateExport:)`（送一個假的成功匯出事件、把日誌時間往回推 10 分鐘） | 1 | A | `+Mirror.swift` |
| G22 | Fake 閘道：`creatorUserRecordName` 回 `__defaultOwner__` 的開關已有（`KTT/FakeFamilyCloudGateway.swift:30`）；補「寫入時 `lastModifier` 可指定」（`:367-382` 一帶，若已支援就只寫輔助函式） | 2、3 | B | `KTT/FakeFamilyCloudGateway.swift`（只加不改） |

`TimeTravelDevice.family` 維持 `let`（既有劇本全部依賴它）；多 Family 只在新工具裡處理。骨架自測：A `testHarness_mirrorCreatesSameIdDistinctRows`（兩個物件、id 相同、分屬兩個 Family）；B `testHarness_legacyV3WriteKeepsExt`（ext 欄位全在、`version == 3`、§4.7 下一輪偵測得到）。

---
## 5. 建議實作順序與分組

### 分組
- **低風險組（先做、先上 TestFlight）**：L1 診斷列——同步實驗室與設定頁同步卡加一行「這台有 N 個家庭資料、M 位小孩有重複（id 相同 K 份／名字相同 J 位）」，只讀不寫；請同事兩台各截一張，確認假設 1 再開始 A 的 D2。L2 文案與規格（第 3 項 (c) 5、各項新字串三語）。
- **實作者 A：第 1 項**。順序：G17、G19 → **D0** → **D1** →（L1 結果確認同 id）→ G21 → **D2**（偵測 → 計畫 → 第一階段 → 第二階段）→ **D3**。D0、D1 可以先單獨成一個 PR 合併（低風險、立刻止血）。
- **實作者 B：第 2、3 項**。順序：G20、G22 → **3a**（學、用、測試）→ G18（向 A 借，或 B 先寫、A 沿用）→ **第 2 項**（決策函式 → lookup → 等待頁 → 接上 → 再檢查）。
- 合併順序：低風險組 → A 的 D0/D1 → B → A 的 D2/D3。B 的 3a 會改寫 `deviceName`，A 的情境若斷言 `serverDeviceName()` 要在 B 合併後重跑。

### 會碰到同一個檔案的地方，逐段劃分

| 檔案 | A 只動 | B 只動 | 注意 |
|---|---|---|---|
| `SnapshotSchema.swift` | 匯出的小孩那一段（`:447` 起） | 不動 | — |
| `SMS` | 配對前 collapse（`:338-341`）；`apply` 小孩認領（`:1701-1742`） | 不動 | — |
| `FC/StarEventLedger.swift` | `ServerDecodedSnapshot` 解碼後 collapse（`:386-390`） | 不動 | — |
| `FC/CreatorPublishPlanner.swift` | 不動（§4.7 的 current 吃 `ServerDecodedSnapshot`，自動拿到 collapse） | `CreatorPublishContext` 加 `recordDeviceName`；`:794-795` 改傳它 | — |
| `SVC` | 不動 | `lookupFamilyForJoin`（`fetchSnapshot` `:2655-2668` 旁新增，不改原函式）；1.16 路線的 `deviceName`（`:820-827`）；建立者路線讀記錄後學舊版識別碼（`noteCreatorRound` `:2002-2034` 一帶）；檔頭 `:36-46` | A 不碰 SVC |
| `APP` | `families.first`／`[0]` 換 `primary`（`:373`、`:406`、`:464`、`:481`、`:530`、`:560`、`:671`、`:688`、`:750`、`:768`）；`handleMirrorEvent` 記匯出（`:800-812`）；呼叫第二階段 | Onboarding 分支（`:398-404`）；`families` 由空變非空時呼叫 `SameAppleIDJoin.resolveIfArrived` | `APP` 不得出現 `modelContext.delete(`（`FamilyLifecycleTests.swift:431`）；B 的接上寫代碼放服務檔 |
| `PPV` | `ProfilePickerView` 結構（`:5-610`，若需要） | `OnboardingView` 的加入（`:881-1108`） | — |
| `SET` | `families.first` 換 `primary`；「小孩管理」合併卡（`:3145` 一帶） | 不動 | — |
| 其他畫面（`DashboardView`、`ApprovalQueueView`、`AgreementSheetView`、`PendingChildDeletionCard`、`ArchivedItemsView`、`RemovedFromFamilyView`、`FamilyDeletedView`、`TwoWaySyncSettingsViews`） | `families.first` 換 `primary`；`DashboardView` 橫幅 | `TwoWaySyncSettingsViews` 的 `LegacyWritersCard` 文案（`:359-410`） | `TwoWaySyncSettingsViews`：A 只改 `:511`、`:590`，B 只改 `:359-410` |
| 新檔 | `Services/DuplicateFamilyMerge.swift`（偵測、計畫、兩階段、日誌）、`Views/Parent/DuplicateMergeCard.swift` | `Services/SameAppleIDJoin.swift`、`FC/LegacyAlertMimic.swift` | — |
| `Localizable.xcstrings` | 只在檔尾附加新 key | 只在檔尾附加新 key | 合併時兩邊都是附加，衝突就保留兩邊 |
| `KidHabitTracker.xcodeproj/project.pbxproj` | xcodegen | xcodegen | 合併時重跑 `xcodegen generate`，不要手解 |
| 測試 | 新檔 `TimeTravelDuplicateChildScenarioTests.swift`、`TimeTravelHarness+Mirror.swift`、`ChildSnapCollapseTests`、`FamilyPrimaryTests`、`DuplicateFamilyDetectorTests` | 新檔 `TimeTravelHarness+Legacy17.swift`、`LegacyAlertMimicTests.swift`、`SameAppleIDJoinPolicyTests`；`FakeFamilyCloudGateway.swift` 只加 | 兩人都不改既有 `TimeTravel*ScenarioTests` |
| `SYNC_1.17_SPEC.md` | §4.5「成員同一個 Apple ID 有兩台」那一列後新增一列（同 id 快照只取一筆）；§6.4 之後新增「同一個 Apple ID 的重複資料」小節 | §2.2 補「同 Apple ID 加入改為等鏡射」；§4.7 補 `deviceName` 沿用；§8 建立者 Apple ID 新舊裝置表加 1.7 一列 | **兩人都不改 §9**，各自把文字寫在實作報告，由指揮官一次補 |

### 每一項完成時要跑的測試類別（序列參數，不跑全量；全量留到合併後統一跑）
- A：`SnapshotMergeTests`、`MergeSemanticsTests`、`CanonicalWinsTests`、`StarEventLedgerTests`、`CreatorRouteTests`、`CreatorPublishTests`、`MemberRouteTests`、`FamilyLifecycleTests`、`FamilyMembershipTests`、`TravelStoreSplitTests`、`TimeTravelSyncScenarioTests`、`TimeTravelCreatorSiblingScenarioTests`，加上新類別；D0 改了合併，`StarSimulatorTests`（2,000 個序列）合併前跑一次。
- B：`FamilyLifecycleTests`、`FamilyMembershipTests`、`CreatorPublishTests`、`CreatorRouteTests`、`TimeTravelCreatorSiblingScenarioTests`、`FamilyMembersFlowTests`，加上新類別。
- 模擬器同時最多兩個 agent（同時開模擬器的上限）。

### 工作量總表

| 項 | 實作者 | 估計 | 風險 |
|---|---|---|---|
| L1 診斷＋L2 文案規格 | 低風險組 | 約 0.5＋0.5 天 | 低 |
| 1　D0＋D1 | A | 約 2 天（含 G17、G19） | 低到中低 |
| 1　D2＋D3 | A | 約 5.5 天（含 G21、實機驗證） | 中高（cascade 順序） |
| 2　加入守門 | B | 約 1.5–2 天（含 G18） | 中低 |
| 3　舊版保護 | B | 約 1–1.5 天（含 G20、G22） | 低到中 |

A 合計約 7.5 天，B 合計約 3–3.5 天。B 先做完可以接手 D3 的畫面，但 D2 的引擎要等 A。

---
## 6. 已知殘留（實作完成後寫進規格 §9 與 PR 說明）

建議新增三列：F32（同 Apple ID 的重複資料與合併工具）、F33（同 Apple ID 的 ≤1.7「套用」造成的本機刪除）、F34（同名不同 id 的重複）。

1. **（指揮官 2026-11-01 定案：第二階段預設關閉，`duplicateMerge.phaseTwoEnabled`，同步實驗室可開；實機驗證假設 2 與審查 P2-6 之後再改預設）** 第二階段的匯入順序沒有實證（假設 2）：以「等這台匯出成功＋10 分鐘＋只刪空列＋只有做第一階段的那台刪」降低。實機驗證不過時的退路：永遠不刪空列，把空殼移到已清空的 Family，小孩與家長清單改成只列主家庭（`SET:202-209` 等）；代價是舊版裝置（用 `allProfiles`）會一直看到空殼。
2. 合併前，主家庭改成最早建立的那個，iPad 上加入時建的那一份暫時不在選人頁（資料都在，家長清單看得到）。
3. 同名不同 id 不合併（第 1 節 (c) 末段的理由）：家長只能自己刪掉一位，那一位的日記與歷史隨 cascade 刪除（要先匯出）；其他 Apple ID 的 1.13 會串聯硬刪那一份。
4. 合併卡的 PIN 接受群組裡任一個 Family 的密碼；合併後以保留 Family 的密碼為準，iPad 加入時另設的密碼失效。同一個 Apple ID 的第二位家長名字保留、不去重。
5. 第 2 項只擋得住 1.17.4 以後的加入；已經用代碼加入、鏡射也到了的裝置只能靠合併工具。拿不到身分時照舊加入。
6. 第 3 項學不到的情況保護不了：舊版從沒在 1.17 之後寫過、或重裝換了識別碼；同 Apple ID 有兩台 1.17 建立者時，只有讀到那筆舊版寫入的那台學得到（學到的值在本機，不上傳）；一台以上的 ≤1.7 時只壓得住最後寫入的那台。不同 Apple ID 的 1.7 成員照舊會跳提示、在自己的 Apple ID 上按「套用」。
7. 學到之前已經發生的「套用」：30 天以前的任務實例、90 天以前的兌換、已退役的範本與獎勵、parked 與「只在這台」的小孩（含日記）救不回來；SVC 檔頭的承諾改寫後照實寫進規格 §8 與更新說明。
8. 1.7 的盲寫（v3、沒有時鐘）照舊；它在鏡射空窗用 `allProfiles` 匯出的同 id 多筆由 D0 收掉，星星取哪一筆是規則決定，不保證是家長心中的值（§4.7 卡兜底）。
9. **F35（1.17.5 已修）範本／獎勵只認 id 去重**：1.7 的快照不一定帶範本 id，iPad 用代碼加入時照標題新建範本，合併後每個範本兩份（同 id 的輸家也還掛在家庭裡），小孩今天兩張卡。1.17.5 改成先在各家庭內同 id 收斂、再跨來源家庭三層配對（id → builtinKey → 標題且 isActive 相同）、輸家脫離家庭、範本／獎勵id 不同的輸家加墓碑；快照合併時墓碑只殺自己的 id、不順著標題配對殺活著的列（1.17.5 整理卡審查補修 P1，取代先前的「不加墓碑」）；同小孩同範本、排程完全相等的指派收成一筆（同 id 副本先收斂不加墓碑；id 不同的多的停用＋指派墓碑；實例逐筆搬）；清單只列還在家庭裡的列；第二階段收脫離家庭的空列。見 `docs/1.17.5/IMPL_REPORT_1.17.5.md`。
10. **F36 第二階段接回主家庭的範本／獎勵不再出合併卡**（1.17.5 接受）：還掛著指派／兌換的輸家列接回主家庭後會再出現在清單裡，偵測器只看 Family 與小孩，不會因此再出合併卡。
