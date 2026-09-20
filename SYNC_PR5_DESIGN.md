# 1.17 同步第 5 個 PR：成員路線與 §6（設計）＋ 第 5b 個 PR：canonicalWins

對應 `SYNC_1.17_SPEC.md` §2.4、§2.6、§3.1、§3.3、§3.4、§3.5、§5.1、§6 全章、§9 的 F12／F14／F16／F20、§12 第 5 與 5b 列。
基準：worktree `dian-dian-download-growth-b17590`，分支 `claude/1.17`，HEAD `bcd5e61`。
本文只做設計，**除了文末第 10 節列的那一行修補以外不改任何程式碼**。

已經在 `KidHabitTracker/Services/FamilyCloud/` 交付、本 PR 直接沿用而**不重新發明**的東西：

| PR | 檔案 | 本 PR 會用到的部分 |
|---|---|---|
| PR3 | `FamilyCloudGateway.swift` | `fetchMemberRecords(names:)`、`queryMemberRecords(familyCode:limit:)`、`saveMemberRecord(base:dto:)`、`deleteRecord(name:)`、`currentUserRecordName()` |
| PR3 | `FamilyCloudTypes.swift` | `MemberRecordDTO`、`MemberRecordFetch`、`FamilyRecordDTO`、`FamilyCloudError` |
| PR3 | `FamilySyncRoute.swift` | `FamilySyncRoute.decide(effectiveOn:pinnedCreator:recordCreatorResolved:me:)` |
| PR3 | `AppConfigSwitch.swift` | `AppConfigSwitch.effectiveOn(...)`、`AppConfigCache` |
| PR3 | `FamilyRecordExtras.swift` | `decode(from:)`、`ExtSyncState`、`FamilyRosterPayload`、`AppliedStarEventSet`、`DecidedStarEventSet`、`DailyBonusRegister` |
| PR4 | `StarEventLedger.swift` | `StarEvent`、`decodeList/encodeList`、`ServerBaseline(serverRecord:)`、`StarApplyInput`、`displayValues(_:)` |
| PR4 | `StarEventOutbox.swift` | `committedEvents(code:)`、`discardAll`／`reset`（換世代清空） |
| PR4 | `StarEventRecorder.swift` | `MemberSyncState`、`activate(_:generation:role:)`、`deactivate(code:)`、`prime(code:)` |

```
  成員裝置（1.17，開關開、pinned != 自己、記錄建立者 != 自己）
  ─────────────────────────────────────────────────────────
   performSync
      │  ① 閘門（FamilySyncGate／remoteDeletionStatus）
      │  ② 讀 family-<code>  ──► FamilyRecordExtras.decode
      │       沒有 extEpoch／沒有名單 → 建立者還不是 1.17 → 什麼都不做
      │  ③ mergeRemote(canonical)（1.16 原樣）→ hasLocalOnlyContent
      │  ④ 名單狀態：removed → 刪自己的記錄並停止
      │  ⑤ 讀自己的成員記錄（MemberRecordStore.locateMine）
      │       沒有 activation／這台沒完成檢視 → §6 檢視畫面（家長 PIN）
      │  ⑥ 星星重算（displayValues）＋ 事件聯集 ＋ 匯出快照（剝旅行／濾捨棄／濾 pending 小孩）
      │  ⑦ contentHash 和「記錄上目前的值」比 → 沒變就不寫；變了才條件寫入
      │  ⑧ 設「已送出，等合併」 ── return false（永遠）
      ▼
   family-<code>-m-<自己>          ← 只有這一筆會被成員寫
```

---

## 1. 現況邊界（讀過的程式碼，設計以此為準）

本節只列「會改變設計」的事實，行號以 HEAD `bcd5e61` 為準。

1. **`performSync` 目前完全沒有分流。** `CloudKitSyncService.swift:283-429` 是一條 read-merge-write；PR3 只在 `:433` 的 `noteFamilySyncGate` 算出 route 寫 log，**不分流**（`recordCreatorResolved: nil`、`me: nil` 兩個參數是寫死的 nil）。PR5 要做的就是把這兩個值真的填進去，並在 route 為 `.member` 時走另一條分支。
2. **`syncAndWait` 的回傳值直接來自 `performSync`**（`:246-261` → `startSyncTask` `:210-232` → `performSync`）。旅行共享 owner 選舉只看它（`Services/TravelShare/TravelShareEngine.swift:76`）。所以「成員路線一律回 false」不需要新的旗標，只要成員分支的每一條出口都 `return false`。
3. **`mergeRemote` 的簽名是 `@MainActor throws -> Bool`**（`SnapshotMergeService.swift:1077-1096`），回傳值就是 `hasLocalOnlyContent`。它內部會 `FamilySnapshotData(from:profiles:hiddenChildIds:)` 匯出本機、跑純函式 `merge`、`apply`，最後把 `PendingChildDeletions` 整組換掉。
4. **`MergeResolution`（`SnapshotMergeService.swift:10-34`）沒有 `deleteRedemptionIds`，`apply` 的兌換段（`:1525-1560`）是 upsert-only。** `Tombstone.Kind`（`Models/Family.swift:199-207`）也沒有 redemption。所以 §6.2 說的「兌換照既有規則硬刪」**現在沒有既有規則可走**，PR5b 必須補一個欄位與一段刪除迴圈（第 5.4 節）。
5. **`apply` 對任務實例是 upsert-only**（`:1467` 的註解 `local history is never deleted`）。canonicalWins 不能破壞這條不變式。
6. **`apply` 一開始就 `family.setTombstones(merged.tombstones)`**（`:1165`）。整組覆寫，所以「移除本機標記」只要讓 `merged.tombstones` **不要聯集本機的那一份**就會自動發生，不需要另外寫刪除程式碼。
7. **`merge` 第一步就把兩邊 tombstone 取聯集**（`:100-112`），而且把「remote 沒有的本機標記」算成 `hasLocalOnlyContent`。canonicalWins 要繞過這一整段。
8. **成員刪小孩在發起端是硬刪**：`SettingsView.swift:2084-2085`（`appendTombstone(kind: .profile)` 後 `modelContext.delete`）。所以 §5.4 的「成員自己後悔」在成員端無解，這點規格已寫明，PR5 不動它。
9. **`FamilySnapshotData` 的欄位全是 `let`**，要改任何一欄只能整份重建（`strippingTravelShare()`，`SnapshotSchema.swift:331-355` 就是這個寫法）。`exportedAt` 每次匯出都設成 `now`（`:382` 的 `self.exportedAt = now`）。
10. **`JSONEncoder.snapshotEncoder`（`Models/Family.swift:275-279`）沒有 `.sortedKeys`**，而 `FamilySnapshotData(from:)` 的多數陣列直接來自 SwiftData 關聯陣列，**順序不保證跨 fetch 穩定**（只有 `levelDefinitions` 有 `sorted(by: order)`）。這一點直接決定 `contentHash` 的設計（第 2.4 節）。
11. **`DeviceLocalWipe.arm()`（`DeviceLocalWipe.swift:83-101`）在清代碼之前不做任何網路動作**，而且 `armClearingLocalState()`（`:106-114`）是同步的 `@MainActor`。§3.5 要求「先把 outbox 送出去」，所以新的等待步驟必須放在呼叫端（設定頁）而不是塞進 `arm()`——`arm()` 被「這個家庭已被刪除」頁等多處共用，塞進去會讓那些路徑也開始等網路。
12. **`PendingMemberRecordCleanup` 必須跨家庭保留**（§2.6），而 `arm()` 會把一整批 UserDefaults key 清掉。新 key 不能加進 `arm()` 的清除清單，這點要在 PR 說明與測試裡各釘一次。

---

## 2. `MemberRecordStore`（新檔 `Services/FamilyCloud/MemberRecordStore.swift`）

### 2.1 職責切法

`MemberRecordStore` 不是 actor、也不是 `@MainActor` class，而是**一個薄的 `Sendable` struct，持有 gateway**，把「決策」全部推到 `nonisolated` 的純函式。理由和 PR3 一樣：`CloudKitSyncService` 整個類別是 `@MainActor`，每多一個 `await` 就多一段重入窗口（F15），所以要讓「決定要不要寫、要寫什麼」變成可以在背景算、可以單獨測的純值運算。

```
  MemberRecordStore（薄殼，只做 I/O）
    ├─ locateMine(code:me:) async throws -> MemberRecordLocation
    ├─ save(plan:) async throws -> MemberRecordDTO
    └─ deleteMine(recordName:) async throws

  MemberRecordPlanner（全部 nonisolated 純函式，沒有 gateway）
    ├─ verifyIdentity(record:me:) -> MemberIdentityVerdict
    ├─ contentHash(of:) -> String
    ├─ plan(...) -> MemberWritePlan
    └─ mergeDiscarded(_:_:) / mergeEvents(_:_:)
```

### 2.2 找到「自己的那一筆」（§2.4）

規格：預設名字是 `family-<code>-m-<userRecordName>`；被搶走時改用 `-<8 碼亂數>` 後綴；**同一個 Apple ID 的其他裝置不靠本機記憶**。

```
 locateMine(code, me)
   1. 直接讀 recordID `family-<code>-m-<me>`
        unknownItem            → .absent(preferredName)      // 第一次，用預設名建
        found 且三者一致        → .mine(dto)
        found 但三者不一致       → 被別人搶名了，進第 2 步
   2. queryMemberRecords(familyCode: code, limit: 20)
        取「三者一致而且 memberId == me」的那一筆（多筆時取 modificationDate 最新）
          → .mine(dto)
        沒有                    → .absent("family-<code>-m-<me>-<8碼亂數>")
   3. 查詢失敗（serverRejectedRequest＝F9 沒索引；或離線）
          → .undecided(diagnostic)   // 這一輪不寫記錄，設定頁顯示診斷
```

三個要點：

- **步驟 2 只有在步驟 1 撞名時才跑**，不受 §3.4 的「10 分鐘一次查詢」節流限制（那是建立者的發現查詢）。撞名是極少數情況（F10），不會變成每輪查一次。
- **`.undecided` 不等於 `.absent`。** 查詢失敗時**絕對不能**退回「用亂數後綴建新記錄」——那會在每次離線後多留一筆孤兒記錄（F14 的放大器）。
- 亂數後綴一旦用過，記錄名字本身就是權威，**不存進 UserDefaults**；下一輪一樣靠步驟 1→2 找回來。多裝置因此天然一致。

### 2.3 三者一致驗證（§2.4「讀取時的驗證」）

```swift
enum MemberIdentityVerdict: Sendable, Equatable {
    case ok(memberId: String)
    case mismatch(reason: String)   // 整筆忽略，只記診斷
    case unknownSelf                // 拿不到這台的 userRecordName → 這一輪略過自己的記錄
}
```

比對三個來源，**先解析 `__defaultOwner__`**（`AppleIDRelation.resolvedName(_:currentUserName:)`，`FamilyMembership.swift:103`）：

1. `record.creatorUserRecordName`（伺服器填的，客戶端偽造不了）
2. `record.memberId` 欄位
3. `recordName` 去掉 `family-<code>-m-` 前綴之後的字串；**有 `-<8 碼亂數>` 後綴時取前段**

解析前綴時要小心：`userRecordName` 本身是 `_` 開頭的 32 位元組十六進位字串，不含 `-`，所以「最後一個 `-` 之後如果剛好是 8 個 `[0-9A-Z]`，就視為亂數後綴」這條規則是安全的。這一點寫成純函式 `MemberRecordName.parse(_:code:)` 並附反例測試（代碼本身含 `-` 的情況不存在：`generateFamilyCode()` 的字母表是 `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`）。

`mismatch` 的診斷字串**不得包含 recordName 或任何 userRecordName**（代碼等於加入家庭的憑證，Apple ID 是個資），只記 `reason` 代號，比照 PR3 的 `AppConfigSwitch.redacted`。

### 2.4 `contentHash`：必須先正規化，否則每輪都會重寫

規格只說「dataJSON 去掉 `exportedAt` 之後的 SHA-256」。照字面做會踩到第 1.10 點：`FamilySnapshotData(from:)` 的陣列順序來自 SwiftData 關聯，不保證穩定，**內容沒變、位元組卻變了**，成員就會每一輪都重寫記錄——把 §3.1 步驟 7 的節流整個廢掉，並且在 CloudKit 上製造無謂的寫入。

做法：新增 `MemberSnapshotCodec`（放在 `MemberRecordStore.swift` 內），提供

```swift
/// 只給「要放進成員記錄的那一份」用，不影響 family-<code> 的上傳。
static func canonicalized(_ snapshot: FamilySnapshotData) -> FamilySnapshotData
static func payload(_ snapshot: FamilySnapshotData) throws -> Data      // 真正上傳的 dataJSON
static func contentHash(_ snapshot: FamilySnapshotData) throws -> String
```

- `canonicalized`：每個陣列依 `id` 排序（instances 依 `(date, id)`、redemptions 依 `(requestedAt, id)`、tombstones 用既有的 `Tombstone.normalized` 再依 `(id, kind)` 排），巢狀的 `ChildSnap.assignments`／`growthRecords` 一起排。`FamilySnapshotData` 全是 `let`，所以照 `strippingTravelShare()` 的寫法整份重建。
- `payload` ＝ `canonicalized` 之後、帶**真實** `exportedAt` 的編碼結果。
- `contentHash` ＝ `canonicalized` 之後、把 `exportedAt` 換成固定值（`Date(timeIntervalSince1970: 0)`）再編碼，用**帶 `.sortedKeys` 的專用 encoder**（不要動 `JSONEncoder.snapshotEncoder`，那是全 App 共用的）算 SHA-256。

這樣 `payload` 與 `contentHash` 是同一份排序、只差一個欄位，兩者永遠對得起來。另外要加一個「`withExportedAt(_:)`」到 `SnapshotSchema.swift`，緊接在 `strippingTravelShare()` 後面，寫法完全相同。

**測試**：同一份家庭資料用兩個不同順序的 `profiles` 陣列匯出，`contentHash` 必須相同；只改 `exportedAt` 時 hash 不變；改一個任務標題時 hash 要變。

### 2.5 寫入決策：`MemberWritePlan`（純函式）

```swift
struct MemberWriteInputs: Sendable {
    var existing: MemberRecordDTO?         // 記錄上目前的值（不是這台上次寫的值）
    var rosterStatus: String?              // pending / active / removed / nil
    var snapshot: FamilySnapshotData?      // 已剝旅行、已濾捨棄、已濾 pending 小孩
    var events: [StarEvent]                // 記錄上的事件 ∪ 本機 outbox − A − decided
    var discarded: DiscardList
    var activation: MemberActivation?
    var epoch: String
    var hasLocalOnlyContent: Bool          // mergeRemote 的回傳值
    var differsFromCanonical: Bool         // 排除星星群組與時間戳後的內容差異
    var absorbedTagMatches: Bool           // 名單上的 absorbedTag == 記錄目前的 recordChangeTag
    var now: Date
}

enum MemberWritePlan: Sendable, Equatable {
    case skip(reason: SkipReason)                 // 什麼都不寫
    case write(MemberRecordDTO, base: MemberRecordDTO?)
}
```

`plan(_:)` 的判斷順序（對應 §3.1 步驟 6-7）：

```
 1. rosterStatus == "removed"                  → .skip(.removed)       // 呼叫端改走刪除
 2. activation == nil                          → .skip(.notActivated)
 3. idle 條件：
      !hasLocalOnlyContent && !differsFromCanonical
      && events.isEmpty && absorbedTagMatches
        → state = "idle", dataJSON = nil, contentHash = nil
 4. 否則 state = "active"，dataJSON = payload(snapshot)
 5. 和 existing 比：contentHash、事件 id 集合、discarded、activation、epoch、state 全同
      → 且 existing.updatedAt 距今 < 30 天           → .skip(.noChange)
      → 或沒有未決事件                                → .skip(.noChange)
      （兩個條件都不成立＝有未決事件且記錄超過 30 天 → 強制重寫，只更新 updatedAt）
 6. → .write(dto, base: existing)
```

第 5 步就是規格的「和記錄上目前的值比，不和這台上次寫的值比」。實作上這一條**完全靠 `existing` 這個參數**：`MemberRecordPlanner` 沒有任何持久狀態可以拿來「記上次寫了什麼」，所以誤用在型別層面就做不出來（和 PR4 用 `ServerDecodedSnapshot` 擋住基準誤用是同一招）。

60 天時效是建立者端的規則（§3.2 (d)），成員端用 30 天強制重寫來保證不會被它擋掉——兩者差 30 天的安全邊界，和 `AppliedStarEventSet.acceptanceMargin` 的用意一致。

### 2.6 idle 縮減（§2.4、F14）

idle 的意義是「建立者已經吸收完，這筆記錄不必再帶內容」。三個細節：

- `state = "idle"` 時 `dataJSON`、`contentHash` 都設 `nil`，`starEventsJSON` 只在真的沒有未決事件時才設 `nil`（有未決事件就不會進 idle，見第 3 步）。
- `discardedJSON`、`activation`、`epoch`、`label` **不清**：它們是 §6.4 給同 Apple ID 第二台用的權威值。
- 判斷 idle 需要 `absorbedTag == existing.recordChangeTag`。`absorbedTag` 在名單裡（`FamilyRosterPayload.Member.absorbedTag`），由建立者在 §3.2 步驟 6 寫；成員只讀。**建立者還沒合併過這一位時 `absorbedTag` 是 nil，永遠不會誤判成 idle。**

隱私上這是 F14 的主要緩解：穩定狀態下，公開庫上留著的成員記錄小於 2 KB，不含任何家庭內容。

### 2.7 `discardedJSON`（§6.2、§6.4）

```swift
struct DiscardedEntry: Codable, Sendable, Equatable, Hashable {
    var id: UUID
    var kind: String            // template / reward / assignment / level / growth
                                // / penalty / redemption / instance / profile
    var discardedVersion: Date  // 捨棄當下那一版的 updatedAt
}

struct DiscardList: Codable, Sendable, Equatable {
    static let currentVersion = 1
    var v: Int = currentVersion
    var entries: [DiscardedEntry] = []
}
```

- **聯集規則**：同 `(id, kind)` 取 `discardedVersion` **較新**的那一筆。理由：版本越新擋得越多，而且第二台（§6.4）如果又捨棄了更新的一版，那一版本來就不該送出。
- **放行規則（F20 的解法）**：匯出成員快照時，實體若在清單裡 **而且** 目前 `updatedAt <= discardedVersion` 就不匯出；`updatedAt` 較新就照常匯出。所以清單只擋「捨棄當下那一版」，不是永久黑名單。
- **`kind = "profile"` 是唯一的例外**（§6.3）：不套用放行規則，永久排除。實作上把它做成 `DiscardedEntry.isPermanent`（`kind == "profile"`）的一個 `var`，讓過濾函式只有一處判斷。
- `discardedVersion` 對「本來就沒有 updatedAt 的實體」（例如某些 `InstanceSnap`）用 `Date.distantPast`，配合 `kind = "instance"` 時一律照 `(assignmentId, 日期)` 比對而不是只看 id。
- 清單大小：每筆約 60 B，§6 一次捨棄通常十幾筆，不設上限；超過 500 筆時在診斷 log 警告一次（不阻擋）。

### 2.8 `activation`

```swift
struct MemberActivation: Codable, Sendable, Equatable {
    var activatedAt: Date
    var generation: Int64
    var reviewedByDevice: [String]   // deviceIdentifier 的 SHA-256 前 8 碼，不放原值
}
```

- **權威值在記錄上**，本機 `MemberSyncState.<code>`（PR4 已有，`StarEventRecorder.swift:40-74`）只是快取：`epoch`、`generation`、`activated`。兩者不一致時以記錄為準，並把本機改成記錄的值。
- `reviewedByDevice` 是 §6.4 的關鍵：第二台看到自己的代號不在裡面，就跑「簡短版」檢視（只列新差異），完成後把自己的代號聯集進去。放雜湊而不是 `deviceIdentifier` 原值，是因為這筆記錄在公開庫、`_icloud` 可讀。
- `generation` 變大（§6.5）時 `reviewedByDevice` 清空，所有裝置重跑簡短版。

### 2.9 離開清理佇列 `PendingMemberRecordCleanup`（§3.5、§3.6）

```swift
enum PendingMemberRecordCleanup {
    static let key = "pendingMemberRecordCleanup"   // 跨家庭保留，arm() 不得清掉
    struct Entry: Codable, Equatable { var recordName: String; var queuedAt: Date }
    static func enqueue(_ recordName: String, in: UserDefaults = .standard)
    static func entries(in: UserDefaults = .standard) -> [Entry]
    static func remove(_ recordName: String, in: UserDefaults = .standard)
}
```

- 觸發點：名單 `removed`（§3.1 步驟 4）、家庭已被刪除（§3.6）、成員自己離開／清除這台（§3.5）。
- 重試時機：App 啟動與回前景，`isICloudSignedIn` 為真時各試一次，一次最多 5 筆；`unknownItem` 視為成功並移除；其他錯誤留著。
- 保留 180 天（對齊 tombstone 的保留期，`Family.swift:223`）後放棄並在診斷 log 記一次——避免換了 Apple ID 之後永遠刪不掉、每次開 App 都打一次 CloudKit。
- **這個 key 絕對不能進 `DeviceLocalWipe.arm()` 的清除清單**（第 1.12 點）。要加一個測試：`arm()` 之後 `PendingMemberRecordCleanup.entries()` 仍然非空。

### 2.10 錯誤處理與節流（§3.1「節流與重試」）

| 錯誤 | 行為 |
|---|---|
| `serverRecordChanged` | 重讀自己的記錄、事件與 discarded 取聯集、重算 plan、重寫；最多 2 次（沿用 `maxConflictRetries`，`:118`） |
| `requestRateLimited` / `zoneBusy` / `serviceUnavailable` | 依 `CKErrorRetryAfterKey` 退避；沒有值就從 30 秒指數退避，上限 15 分鐘。退避狀態存在 `CloudKitSyncService` 的記憶體（不持久），`resetFamilyStatusIfCodeChanged` 時清掉 |
| `limitExceeded` | **不重試**，設定頁顯示「資料太大，無法傳回」 |
| `quotaExceeded` | 設定頁顯示「雲端暫時無法接收，已保留在這台」，本機資料不動 |
| `permissionFailure` | 不應該發生（`_creator` = Write）。發生時當成「記錄被別人搶名」，下一輪走 `locateMine` 步驟 2 |
| 其他 | 照 1.16 的 `syncError = "同步失敗：…"`（`:427`） |

退避不影響 `family-<code>` 的讀取與合併：成員被退避時仍然照常下載，只是不寫自己的記錄。

---

## 3. 成員路線的 `performSync`

### 3.1 分流怎麼接（把 PR3 的 nil 填掉）

`performSync` 現在讀完 `serverRecord`、`pinCreator` 之後呼叫 `noteFamilySyncGate`（`:296-299`）。PR5 把它換成：

```swift
let extras = FamilyRecordExtras.decode(from: serverRecord)      // 已經在 noteFamilySyncGate 裡算過
let effectiveOn = AppConfigSwitch.effectiveOn(...)              // 同上，改讀同一份
let me = effectiveOn ? await currentUserRecordName() : nil      // ← 只有開關開才多問一次
let resolved = AppleIDRelation.resolvedName(serverRecord?.creatorUserRecordName,
                                            currentUserName: me)
let route = FamilySyncRoute.decide(effectiveOn: effectiveOn,
                                   pinnedCreator: FamilyCreatorPin.pinned(code: code),
                                   recordCreatorResolved: resolved,
                                   me: me)
switch route {
case .legacy, .waitingForIdentity, .waitingForPin, .haltedPinMismatch:
    break                       // ← 1.16 的那一段原封不動，一行都不改
case .member:
    return await performMemberSync(...)
case .creator:
    break                       // PR6a；在 PR5 暫時也走 1.16 的那一段
}
```

**鐵則的機器可驗證形式**：`effectiveOn` 為假時，`me` 是 `nil`（連 `currentUserRecordName()` 都不呼叫，一個 await 都沒多），`route` 必然是 `.legacy`，控制流必然落到 `break`。`FamilySyncRouteTests` 已經用 27 組窮舉驗過 `decide`；PR5 再加一個「開關關閉時 gateway 的呼叫序列和 1.16 逐字相同」的 Fake gateway 測試（記錄所有呼叫並比對陣列）。

`haltedPinMismatch` 要在這裡多做一件事：設一個新的 `@Observable` 旗標 `memberSyncHaltedPinMismatch`，設定頁顯示「這個家庭的雲端資料建立者和這台記得的不同，雙向同步已暫停」（§2.2）。它和 `memberUploadNotAllowed` 一樣受 `resetFamilyStatusIfCodeChanged`（`:829-837`）管理。

### 3.2 `performMemberSync` 逐步

```
 performMemberSync(family, profiles, context, code, serverRecord, extras, me)  -> Bool（永遠 false）

 ① 閘門已經在 performSync 做過（`FamilySyncGate.allows` :288、`remoteDeletionStatus` :303-306）
    → 家庭已刪除的分支在 :305 就 return false 了；PR5 在那裡**之前**插一段：
      deletionStatus.isDeleted 時先 PendingMemberRecordCleanup.enqueue(自己的記錄名)
      並嘗試刪一次，再照 1.16 return false

 ② serverRecord 已經在外層讀好、版本閘門已經過（:290-296）
    extras.epoch == nil || extras.roster == nil
      → 建立者還不是 1.17：設 memberWaitingForCreatorUpgrade = true，return false
        （**不寫記錄、不記事件、不做 §6**，§8 的 1.13/1.16 建立者那兩列）

 ③ mergeRemote 已經在外層做過（:313-315），回傳值 hasLocalOnlyContent 帶進來

 ④ 名單狀態
      roster 裡找 memberId == me
        status == "removed" → 停止寫入、刪自己的記錄（失敗就 enqueue）、
                              設 memberRemovedFromFamily = true，return false
        找不到               → 當成 pending
        pending / active     → 繼續

 ⑤ let location = try await store.locateMine(code: code, me: me)
      .undecided → 設診斷，return false
      需要檢視（activation 缺、generation 不符、或這台不在 reviewedByDevice）
        → 設 pendingActivationReview = ReviewRequest(...)，return false
          （畫面由 ContentView 依這個旗標推出 MemberActivationView，第 6 節）

 ⑥ 已啟用：
      a. 星星：StarEventLedger.displayValues(StarApplyInput(
             base: ServerBaseline(serverRecord: serverRecord)!,   // nil → 這一輪不動星星
             candidates: 自己的事件（見 b）, applied: extras.applied,
             decided: extras.decided, register: extras.dailyBonus,
             epoch: extras.epoch!, knownChildIds: 本機小孩（含 PendingChildDeletions）,
             clockPolicy: .keepCanonical))
         值不同才寫回本機 store；§4.8 判定為「無法解釋」的小孩跳過不覆蓋
      b. 事件 = decodeList(location.dto?.starEventsJSON) ∪ outbox.committedEvents(code:)
              − extras.applied − extras.decided
         （同一個 Apple ID 多台寫同一筆記錄 → 以 id 取聯集，§2.4）
      c. 內容 = FamilySnapshotData(from: family, profiles:)          // 已自動濾 PendingChildDeletions
                  .strippingTravelShare()                            // ← 鐵則，SnapshotSchema.swift:331
                  |> DiscardList.filter(_:)                          // §6.2 捨棄清單
                  |> clampTimestamps(to: now + 5min)
      d. differsFromCanonical = 排除星星群組與時間戳後和 canonical 比

 ⑦ let plan = MemberRecordPlanner.plan(MemberWriteInputs(...))
      .skip → 只更新狀態
      .write → try await store.save(plan:)；serverRecordChanged 時重讀→聯集→重寫（最多 2 次）

 ⑧ memberUploadState = .submittedWaitingForMerge(at: now)
    return false                                    // ← F12：每一條出口都是 false
```

### 3.3 `syncAndWait` 一律回 false（§9 F12）

不需要在 `syncAndWait` 加特例：`performMemberSync` 的每一條出口都是 `return false`，而 `startSyncTask` 的 `repeat { uploaded = await performSync(...) } while followUpRequested` 只是把最後一輪的值往外傳。

要加的是**測試層面的硬保證**，三道：

1. `MemberRouteTests.testSyncAndWaitAlwaysFalse`：用 `FakeFamilyCloudGateway` 讓 `saveMemberRecord` 成功，`syncAndWait` 仍然回 false。
2. `MemberRouteTests.testMemberNeverWritesFamilyRecord`：Fake gateway 記錄所有呼叫，斷言 `saveFamilyRecord` 與 `saveOverwritingFamilyRecord` 的呼叫次數為 0。
3. **原始碼比對測試**（沿用 `SyncSafetyReviewTests` 的風格）：`performMemberSync` 的函式本體內不得出現 `saveFamilyRecord`、`return true` 這兩個字串。這一條擋得住「以後有人在成員分支裡加一條 happy path 回 true」。

另外 §9 F12 的另一半是「寫入端剝除旅行四欄」，測試：`MemberRecordStoreTests.testWrittenSnapshotHasNoTravelFields`——建一份四欄都有值的本機 family，走完 ⑥c，斷言 `travelShareURL/UpdatedAt/Generation/travelOwnerRecordName` 全是 nil。再加一條原始碼比對：`performMemberSync` 通往 `store.save` 的路徑上一定要有 `strippingTravelShare`。

### 3.4 節流

- 沿用既有的 60 秒回前景節流（`syncIfStale`，`:234-237`）與單一 in-flight 串行加 followUp（`:196-232`）。成員路線不新增任何計時器。
- 成員記錄只在 ⑦ 判定有差異時才寫。**canonical 變動本身不會讓成員重寫**，因為比的是「和 canonical 的差異」與「記錄上目前的值」，兩者都跟著 canonical 走。
- `queryMemberRecords` 只在撞名時跑（第 2.2 節），不進節流計算。

### 3.5 重入（F15）

成員路線在 ⑤（`locateMine`）、⑦（`save`）兩處有 await。兩處之後都要重新呼叫 `CloudKitSyncService.mayStillMerge(family:code:)`（`:267-273`）與 `UserDefaults.standard.string(forKey: "familyCode") == code`，和 1.16 的 race guard（`:325`）同一種檢查。`mergeRemote` 本身在外層已經做過。

---

## 4. §6：單向期間的舊修改

### 4.1 偵測（新檔 `Services/FamilyCloud/LegacyChangeScanner.swift`，純函式）

```swift
struct LegacyChangeReport: Sendable, Equatable {
    var localOnly:      [LegacyChangeItem]   // 只有這台有
    var locallyEdited:  [LegacyChangeItem]   // 這台改得比較新
    var locallyDeleted: [LegacyChangeItem]   // 這台刪了、別人還在
    var starDiffs:      [StarDiffItem]       // 星星不同
    var localOnlyChildren: [LegacyChangeItem] // §6.3 獨立一區
    var isEmpty: Bool
}

struct LegacyChangeItem: Sendable, Equatable {
    var id: UUID
    var kind: String
    var title: String          // 顯示用；不進任何雲端欄位
    var updatedAt: Date?       // 進 DiscardList 的 discardedVersion
    var detail: String?        // 「點數 2 → 3」這種
}

static func scan(local: FamilySnapshotData,      // mergeRemote 之後匯出的本機
                 canonical: FamilySnapshotData,  // 剛讀到、還沒合併的伺服器快照
                 pendingSchedulerInstanceIds: Set<UUID>,
                 now: Date) -> LegacyChangeReport
```

演算法（對應 §6.1 的四類）：

```
 對每一種實體（template / reward / assignment / level / growth / penalty / redemption）：
   L = local 的 id 集合，C = canonical 的 id 集合，T = canonical 的刪除標記 key 集合
   只有這台有   ： id ∈ L − C 且 (id,kind) ∉ T
   這台改得比較新： id ∈ L ∩ C 且 local.updatedAt > canonical.updatedAt 且「內容不同」
   這台刪了     ： (id,kind) ∈ local 的標記 − canonical 的標記，且 canonical 裡這個實體還活著
                   （活著＝存在，而且 canonical 的標記沒殺掉它）

 小孩（profile）：
   只有這台有 → localOnlyChildren（§6.3，獨立一區、不自動移除）
   改得比較新 → 併入 locallyEdited（改名字／生日之類，照第 3 步回到 canonical）
   這台刪了   → 併入 locallyDeleted

 星星：對每個 canonical ∩ local 的小孩，
   (currentStars, totalStarsEarned) 不同 → starDiffs（寫出兩個數字）

 任務實例：以 (assignmentId, 日期) 對應，不只看 id
   已被推進過狀態（status != pending）的本機實例：
     canonical 有同一個 (assignment, 日期)  → locallyEdited
     canonical 沒有                        → localOnly
   狀態仍是 pending 的排程器實例（id ∈ pendingSchedulerInstanceIds）→ 完全不列入
```

**不列入比對的三類**（§6.1，防誤捨棄，F16）：

1. **排程器自動產生、狀態仍是 pending 的任務實例。** 判定不靠「是不是今天」，而是靠 `status == .pending && submittedAt == nil && reviewedAt == nil && pointsAwarded == 0`——`TaskSchedulerService.swift:13-70` 每台各自以新 UUID 產生，canonical 在建立者當天還沒開 App 時本來就沒有這一筆。這一條直接決定「啟用當天小孩在這台完成今日任務，照常傳得回去」（§11.1 的驗收項）。
2. **衍生資料**：成就（`achievements`）、連續天數（`StreakRecord`）。它們由其他資料重算，列出來只會嚇到家長。
3. **旅行共享四欄**。

`scan` 是 `nonisolated` 純函式，輸入輸出都是值型別，可以在背景跑，單元測試直接構造兩份 `FamilySnapshotData`。

### 4.2 「開始雙向同步」要做的四件事（§6.2）

```
 開始（家長 PIN 已驗過）
   ①【備份】把「本機完整快照」（不剝任何東西、不濾捨棄）用既有匯出格式寫到
       Application Support/PreActivationBackup/<code>-<yyyyMMdd-HHmmss>.json
       ← 同步寫入 + fsync，**沒寫成功就整個中止**（沿用 StarEventOutbox 的寫檔工具）
   ②【建清單】DiscardList ← 只收 localOnly（＋ localOnlyChildren，kind = "profile"）
       locallyEdited / locallyDeleted / 星星 **不進清單**（第 3 步會對齊）
   ③【對齊】SnapshotMergeService.merge(local:remote:mode: .canonicalWins) → apply
   ④【寫記錄】discardedJSON（與記錄上既有的聯集）、activation、epoch
       成功之後才：MemberSyncState 標成 activated、outbox 清空、
                   StarEventRecorder.activate(session)
```

順序是刻意的：**備份在最前、寫記錄在最後**。第 ③ 步若中途失敗，第 ② 步的清單還在記憶體裡沒寫出去，下一輪重跑 `scan` 會重新算出同樣的差異（因為本機還是舊的），不會半套。第 ④ 步若失敗，本機已經對齊 canonical 但記錄上沒有 activation——下一輪 `scan` 會算出「沒有差異」的空報告，畫面直接跳過，重寫一次記錄就補上。兩個方向都安全。

**安全網**（規格明寫）：就算第 ③ 步沒完全對齊，捨棄清單也保證被捨棄的那一版不會出現在成員記錄裡（第 2.7 節的過濾）。

### 4.3 §6.3 只在這台的小孩

- `localOnlyChildren` 在畫面上**獨立成一區**，不併進「只有這台有」的數字裡，文案：「『小寶』只在這台。1.17 不會把他送到其他裝置；他會留在這台，但不會同步。你也可以先匯出他的日記，再刪除。」
- 進 `DiscardList` 時 `kind = "profile"`，`isPermanent = true`，**不套用 `updatedAt` 放行規則**。理由在規格：`ChildSnap` 巢狀包著指派與成長紀錄（`SnapshotMergeService.swift:319-330`），放行一次就整棵子樹送出去。
- **canonicalWins 的 `deleteProfileIds` 永遠是空集合**（第 5.2 節），所以小孩不會被第 ③ 步刪掉，日記不會串聯消失（F16）。
- 這個小孩上產生的星星事件不記錄：`StarEventRecorder.record` 的 session 不變，但 `PointsService` 的變動點會因為 `knownChildIds` 不含他而永遠不被套用——所以要在 `StarEventRecorder.Session` 加一個 `excludedChildIds: Set<UUID>`（從 `DiscardList` 的 profile 項目算出來），`record` 第一行就過濾掉。這是 PR5 要回頭改 PR4 的唯一一處。
- 區塊裡要給「匯出日記」的入口（既有 `DiaryExportService`）。

### 4.4 §6.4 同一個成員 Apple ID 有多台裝置

```
 第二台（經鏡射帶著第一台的本機資料）進到 ⑤
   讀記錄 → activation 存在、generation 相符，但 reviewedByDevice 不含這台
     → 跑 scan，得到 report
     → 用記錄上的 DiscardList 過濾 report：
          (id, kind) 在清單裡 而且 updatedAt <= discardedVersion  → 移除（第一台已捨棄）
          canonicalWins 已經對齊掉的，scan 本來就算不出差異
     → 過濾後 report.isEmpty
          true  → 不顯示畫面，直接把這台的代號聯集進 reviewedByDevice 並寫記錄
          false → 顯示簡短版畫面（同 §6.2 格式，只列新差異）
                  確認後把新捨棄項目聯集進 discardedJSON，代號聯集進 reviewedByDevice
   完成之前：不記事件、不寫記錄（和第一台的規則相同）
```

星星在第二台完成檢視後依 §4.3 重算（`displayValues`），不需要特別處理。

### 4.5 §6.5 換世代的簡短版

- 觸發：記錄上 `activation.generation < extras.syncState.generation`（建立者已依 §7.3 寫入新的 `extEpoch` 與 generation）。
- 只列兩類：
  1. **星星差異**（含舊世代 outbox 裡還沒套用的事件——把它們的 δ 加總顯示成「這台有 N 顆還沒傳回去的星星變動」）；
  2. **關閉期間這台做了、沒有傳回去的修改**（＝同一個 `scan`，因為關閉期間本機照樣改、canonical 照樣被建立者更新）。
- 一樣預設捨棄、明確告知、自動備份。
- 確認後：`activation.generation` 更新、`epoch` 更新、`reviewedByDevice` 只留自己、**outbox 清空**（舊世代事件一律不自動套用，F17）。
- 不需要新的畫面，重用 `MemberActivationView` 的 `.generationChanged` 狀態（第 6 節）。

---

## 5. 第 5b 個 PR：`canonicalWins`

### 5.1 API 形狀：讓既有測試一個字都不用改

規格說「`SnapshotMergeService` 新增 `.canonicalWins` 選項」。做法：

```swift
enum SnapshotMergeMode: Sendable, Equatable {
    case standard        // 1.16 起的雙向仲裁，預設
    case canonicalWins   // 只在 §6.2 第 3 步用
}

static func merge(local: FamilySnapshotData,
                  remote: FamilySnapshotData,
                  localActivity: [UUID: Date] = [:],
                  mode: SnapshotMergeMode = .standard) -> MergeResolution {
    switch mode {
    case .standard:      return standardMerge(local: local, remote: remote, localActivity: localActivity)
    case .canonicalWins: return canonicalWinsMerge(local: local, canonical: remote)
    }
}
```

- `standardMerge` ＝ 今天 `merge` 的函式本體**原封搬過去、一個字元都不改**（只改 `static func` 那一行的名字）。
- `mode` 有預設值，所以 `MergeSemanticsTests`、`SnapshotMergeTests`、`mergeRemote` 的既有呼叫點全部不動。
- diff 在審查時要能一眼看出「`standardMerge` 的本體只是縮排／改名」，PR 說明附上 `git diff --color-moved` 的結果。

### 5.2 `canonicalWinsMerge` 的輸出

```
 merged.familyName            = canonical.familyName
 merged.levelDefinitions      = canonical（本機多的 → deleteLevelIds）
 merged.taskTemplates         = canonical（本機多的 → deactivateTemplateIds）
 merged.rewards               = canonical（本機多的 → deactivateRewardIds）
 merged.children              = canonical ∪ 本機獨有的小孩（§6.3：不刪、原樣保留）
     child 內的 assignments   = canonical（本機多的 → deactivateAssignmentIds）
     child 內的 growthRecords = canonical（本機多的 → deleteGrowthRecordIds）
     星星群組                  = canonical 的值（clock 照 canonical）
 merged.instances             = canonical ∪ 本機獨有的實例       ← 永不刪
     兩邊都有 → 取 canonical 的 status/pointsAwarded/submittedAt/reviewedAt/updatedAt
     只有本機有 → 原樣保留（並由呼叫端放進 DiscardList）
 merged.redemptions           = canonical（本機多的 → deleteRedemptionIds，**新欄位**）
 merged.penalties             = canonical（本機多的 → deletePenaltyIds）
 merged.achievements          = canonical（衍生資料，直接對齊）
 merged.tombstones            = canonical.tombstones            ← **不聯集**
 merged.travelShare*          = canonical 的四欄
 deleteProfileIds             = []                              ← 永遠空集合
 hasLocalOnlyContent          = false                           ← 永遠 false
```

四條硬規則，每一條都要有測試：

1. **不刪實例**：`merged.instances` 一定包含 `local.instances` 的每一個 id。`apply` 的實例段本來就是 upsert-only（第 1.5 點），所以只要 merged 帶著它們就不會被刪。
2. **實例狀態退回**：兩邊都有的實例，欄位取 canonical。這就是「送出／通過／退回退回 canonical 的值」。
3. **移除本機標記**：`merged.tombstones` 只取 canonical 的那一份，`apply` 的 `family.setTombstones(...)`（第 1.6 點）整組覆寫，本機標記自動消失。**這是第 3 步能「把這台刪掉的實體從 canonical 重建」的唯一機制**——標記若留著，`apply` 之後的下一輪合併又會把它殺掉。
4. **小孩不刪**：`deleteProfileIds` 空集合，`mergeRemote` 的 `stillPending`（`:1092`）因此不會多出任何人，`PendingChildDeletions` 不受影響。

### 5.3 `hasLocalOnlyContent` 必須是 false

`canonicalWinsMerge` 的語意是「本機向 canonical 投降」，沒有任何東西需要推上去。回 true 會讓呼叫端（以及未來任何誤用者）以為要上傳，在成員裝置上等於把剛剛捨棄的東西又送出去。加一個測試把它釘死。

### 5.4 必須補的缺口：`deleteRedemptionIds`

第 1.4 點已經查證：`MergeResolution` 沒有兌換的刪除集合，`apply` 的兌換段是 upsert-only，`Tombstone.Kind` 也沒有 redemption。所以 §6.2 的「兌換照既有規則硬刪」現在做不到。PR5b 要補：

```swift
struct MergeResolution {
    ...
    /// 5b：只有 .canonicalWins 會填。standard 模式永遠是空集合（兌換沒有 tombstone kind）。
    var deleteRedemptionIds: Set<UUID> = []
}
```

- **給預設值**，`standardMerge` 結尾那一次 memberwise init（`:563-573`）因此一行都不用改，任何手動構造 `MergeResolution` 的測試也不會壞。
- `apply` 補一段刪除迴圈，位置在兌換段（`:1525`）**之前**，寫法比照等級段（`:1171-1176`）。
- 測試：standard 模式下 `deleteRedemptionIds` 恆空（對既有語意的回歸鎖）。

### 5.5 呼叫端

```swift
@MainActor
static func applyCanonicalWins(_ canonical: FamilySnapshotData,
                               to family: Family,
                               context: ModelContext,
                               pendingDefaults: UserDefaults = .standard) throws
```

寫法完全比照 `mergeRemote`（`:1077-1096`），差別只有兩個：`mode: .canonicalWins`，以及**不寫 `PendingChildDeletions`**（`deleteProfileIds` 恆空，`stillPending` 不會變，寫了也是同一個值；不寫就少一個副作用）。

---

## 6. `MemberActivationView` 的狀態機與文案要點

實際文案 PR7 細修；這裡只定狀態機與每個狀態**非有不可**的句子。

```
                        ┌──────────────┐
      route == .member  │  .locked     │  全螢幕，只有「輸入家長 PIN」
      且需要檢視         └──────┬───────┘
                               │ PIN 通過
                        ┌──────▼───────┐
                        │  .scanning   │  「正在比對這台和家庭的資料…」（通常 < 1 秒）
                        └──────┬───────┘
              report.isEmpty   │   report 非空
            ┌──────────────────┴────────────────┐
            ▼                                   ▼
      ┌───────────┐                     ┌──────────────┐
      │ .nothing  │ 直接啟用，不打擾      │  .review     │ §6.2 的四區＋小孩區
      └─────┬─────┘                     └──┬────────┬──┘
            │                              │        │「暫時不要」
            │                  「我知道了」 │        ▼
            │                              │   ┌─────────┐
            │                              │   │.declined│ 維持 1.16 單向
            │                              │   └─────────┘
            ▼                              ▼
      ┌──────────────────────────────────────────┐
      │  .activating  備份 → 建清單 → canonicalWins → 寫記錄 │
      └───────┬──────────────────────────┬───────┘
              │ 成功                      │ 失敗
        ┌─────▼─────┐              ┌──────▼───────┐
        │ .activated│              │ .failed(msg) │ 可重試；本機已備份
        └───────────┘              └──────────────┘

 另外兩個入口狀態：
   .generationChanged  → 同 .review，但只列星星與關閉期間的修改（§6.5）
   .secondDevice       → 同 .review，但只列「記錄上的捨棄清單沒涵蓋的新差異」（§6.4）
```

文案要點（§6.2 明列，逐條都要驗）：

1. **開頭就寫「不會補送」和「會從這台移除」**，不能只寫「不會同步」。
2. 每一類列出**筆數與前幾個名稱**，可以展開成完整清單。
3. **星星要寫出兩個數字**：「小倢：這台 42 顆，家庭資料 37 顆」。
4. 明寫「**開始之後，你在這台做的新修改都會正常傳回**」——避免家長以為之後改這些項目也送不出去。
5. 「先匯出備份」是**獨立按鈕**（分享既有匯出檔），但即使不按，`.activating` 也會自動存一份（§6.2 第 1 步）。
6. 「暫時不要，維持單向」→ `.declined`：這台不寫記錄、不記事件，行為＝1.16；設定頁要有「重新檢視」的入口回到這個畫面。
7. 小孩區（§6.3）的句子照抄規格，並附「匯出日記」按鈕。
8. 三語（繁中／英／日）都要，VoiceOver 可讀（PR7）。

進入條件與 PIN：**每一次進入都要家長 PIN**（§6.2、F16），包含 `.secondDevice` 與 `.generationChanged` 的簡短版。`.nothing` 不需要（沒有東西要捨棄，也不顯示畫面）。

---

## 7. 離開、清除與家庭刪除的清理（§3.5、§3.6）

| 情況 | 新增行為 | 放哪裡 |
|---|---|---|
| 成員「離開家庭」／「清除這台」 | ① 先跑一次同步把 outbox 送出；② 送不出去時列出「還有 N 筆星星變動沒有傳回」並要家長確認；③ 記錄改 `state = "left"`；④ 刪記錄；⑤ 失敗就 `enqueue`；⑥ 才呼叫 `DeviceLocalWipe.armClearingLocalState()` | **設定頁的確認流程**，不是 `arm()`（第 1.11 點） |
| 建立者「只清除這台」／離開 | 先發布 outbox（建立者寫入即套用）；失敗時列出未發布的星星變動並警告；`DeletionVault`／`AppliedMirror`／`PendingPublishJournal` 一起清（PR6b 建立這些檔案，PR5 先留掛勾） | 同上 |
| 被建立者移除（`status = "removed"`） | 停止寫入、刪自己的記錄、顯示「你已被移出這個家庭」頁；保留離線副本或清除**都要 PIN**，不自動清除 | §3.1 步驟 ④ |
| 整個家庭被刪除 | `RemoteDeletionStatus` 為 `deletedByCreator` 或 `deletedUnverified` 時（`FamilyMembership.swift:390-409`），先刪自己的成員記錄、失敗就 `enqueue`，再顯示既有的「已被刪除」頁；本機不自動清（WP1） | `performSync` 的 `:303-306` 之前 |
| 孤兒記錄 | 成員端做不到；由建立者在名單上標「久未同步」（PR6a） | — |

「N 筆星星變動沒有傳回」的 N ＝ `outbox.committedEvents(code:)` 扣掉已在 `extras.applied` 或 `extras.decided` 的筆數。

---

## 8. 風險清單

### 8.1 最容易讓成員資料外流的三個地方

| # | 地方 | 為什麼危險 | 防線 |
|---|---|---|---|
| 1 | **忘了剝旅行四欄就寫成員記錄** | `travelShareURL` 是 CKShare 的 URL，寫進 `_icloud` 可讀的公開庫記錄＝把旅行相簿的邀請連結交給任何知道家庭代碼的人；`travelOwnerRecordName` 還會讓成員搶走 owner（F12） | ⑥c 固定經過 `strippingTravelShare()`；`testWrittenSnapshotHasNoTravelFields`；原始碼比對測試要求成員寫入路徑上必須出現 `strippingTravelShare` |
| 2 | **`state = "left"` 之後記錄刪不掉** | 帶著完整 `dataJSON`（200–300 KB 的家庭資料，含小孩姓名、生日、任務、成長紀錄）以明文留在公開庫（F14） | 改 `state` 的那一次寫入**同時把 `dataJSON` 設成 nil**，不要等刪除成功；刪除失敗才進 `PendingMemberRecordCleanup`。順序是「先清空內容、再刪記錄」，不是「先刪、刪不掉就算了」 |
| 3 | **診斷字串／log 帶了 recordName 或 userRecordName** | recordName 含家庭代碼（＝加入憑證）與 Apple ID 的 userRecordName | 沿用 PR3 的規則：log 一律不帶代碼、不帶 Apple ID；`MemberIdentityVerdict.mismatch` 只帶代號；加一條原始碼比對測試，成員路線的 `print` 參數不得出現 `code`／`recordName`／`me` |

補一個結構性的：**`idle` 縮減是 F14 的主要緩解**，但它依賴建立者寫 `absorbedTag`。建立者路線是 PR6a，所以 **PR5 單獨上線的期間，所有成員記錄都會停在 `active` 並帶著完整 dataJSON**。這在 `memberSyncEnabled = 0` 時不會發生（根本不寫記錄），但 TestFlight 用 `DebugSwitchOverride` 試跑時會。PR5 的 PR 說明要寫明：**PR5 合併後、PR6a 合併前，不要在 TestFlight 打開本機覆寫**。

### 8.2 最容易誤刪本機資料的三個地方

| # | 地方 | 失效模式 | 防線 |
|---|---|---|---|
| 1 | **canonicalWins 把「排程器今天剛產生的實例」當成「只有這台有」** | 啟用當天小孩在這台完成的今日任務被捨棄，家長看到星星憑空少掉 | `scan` 排除 `status == .pending && submittedAt == nil && reviewedAt == nil && pointsAwarded == 0` 的實例；而且 canonicalWins **永不刪實例**（第 5.2 節規則 1），最壞情況只是那一筆不送出 |
| 2 | **`deleteProfileIds` 不小心非空** | 小孩被 `apply` 刪掉＝日記（錄音、照片）串聯消失，救不回來（F16 的最壞結果） | `canonicalWinsMerge` 裡 `deleteProfileIds` 是**字面常數空集合**，不是算出來的；加測試「本機有 canonical 沒有的小孩時，`deleteProfileIds` 為空且 merged 仍含該小孩」；`applyCanonicalWins` 也不寫 `PendingChildDeletions` |
| 3 | **備份沒寫成功就開始對齊** | 第 ③ 步刪掉的東西完全無法還原 | 第 ④.2 節的順序：備份寫檔 + fsync 失敗 → 整個中止，畫面停在 `.failed`，本機一個位元都不動。沿用 `StarEventOutbox` 已經驗過的同步寫檔工具，不要自己再寫一份 |

還有一個第二順位但值得列：**`merged.tombstones` 不聯集**這件事是刻意的，但它同時也丟掉了「這台在單向期間刪掉、而且 canonical 也不知道的東西」的標記。如果將來有人為了別的目的把 canonicalWins 拿去用在別處（例如匯入檔），會靜默丟掉刪除意圖。所以 `canonicalWinsMerge` 的文件註解要寫死「**只給 §6.2 第 3 步用**」，並且不對外暴露成 `SnapshotMergeService` 以外的入口。

### 8.3 既有測試會受影響的範圍

| 測試檔 | 影響 | 需要的動作 |
|---|---|---|
| `SnapshotMergeTests`、`MergeSemanticsTests` | **不受影響**——`mode` 有預設值、`standardMerge` 是原樣搬家 | 不改；PR 說明附 `--color-moved` 的 diff 證明本體沒變 |
| `SnapshotMergeTests`（若有手動構造 `MergeResolution` 的地方） | `deleteRedemptionIds` 是新欄位 | 給預設值 `= []` 就不用改；合併前 grep 一次確認 |
| `CloudKitSyncServiceBehaviourTests` | `performSync` 多了分流 switch。開關關閉時呼叫序列必須逐字相同 | 新增一條「gateway 呼叫序列陣列比對」的測試；既有斷言應全部照舊 |
| `SyncSafetyReviewTests`、`FamilyLifecycleTests` | 這兩支是**原始碼文字比對**（規格 §11.1 點名 `SyncSafetyReviewTests.swift:381-395`、`FamilyLifecycleTests.swift:467-483`）。`performSync` 的本體被切出一個 `performMemberSync` 會動到被比對的文字範圍 | 逐條檢查被比對的字串是否還在同一個函式裡；需要調整時在 PR 說明**逐處列出**並說明「行為等價、語意照舊」（規格對這件事有明文要求） |
| `FamilyMembershipTests` | `DeviceLocalWipe.arm()` 不改，但新增「`arm()` 之後 `PendingMemberRecordCleanup` 仍在」的測試 | 新增，不改既有 |
| `FamilyUploadStatusTests` | 新增 `memberSyncHaltedPinMismatch`、`memberWaitingForCreatorUpgrade`、`memberRemovedFromFamily`、`memberUploadState` 四個狀態 | 新增測試；既有的 `memberUploadNotAllowed` 語意不動（開關關閉時仍然是唯一會亮的那個） |
| `StarEventRecorderTests` | `Session` 多一個 `excludedChildIds`（§6.3） | 給預設空集合，既有測試不改；新增「被排除的小孩不產生事件」 |
| `StarSimulatorTests`（2,000 序列） | 成員路線接上之後，模擬器要能跑「成員寫記錄 → 建立者合併」的完整迴圈；但建立者合併是 PR6a | PR5 期間模擬器維持現狀（建立者直寫），PR6a 再接。PR5 只保證它**不變紅** |

---

## 9. 新增檔案與測試清單

| 檔案 | 內容 |
|---|---|
| `Services/FamilyCloud/MemberRecordStore.swift` | `MemberRecordStore`、`MemberRecordPlanner`、`MemberSnapshotCodec`、`MemberRecordName`、`MemberIdentityVerdict`、`MemberWritePlan`、`PendingMemberRecordCleanup` |
| `Services/FamilyCloud/MemberActivation.swift` | `MemberActivation`、`DiscardList`／`DiscardedEntry`、`LegacyChangeReport`／`LegacyChangeItem`、`PreActivationBackup` |
| `Services/FamilyCloud/LegacyChangeScanner.swift` | `scan(local:canonical:pendingSchedulerInstanceIds:now:)` |
| `Views/Parent/MemberActivationView.swift` | 第 6 節的狀態機 |
| `Services/SnapshotMergeService.swift`（改） | `SnapshotMergeMode`、`standardMerge`（搬家）、`canonicalWinsMerge`、`applyCanonicalWins`、`MergeResolution.deleteRedemptionIds`、`apply` 的兌換刪除段 |
| `Services/SnapshotSchema.swift`（改） | `withExportedAt(_:)`（緊接 `strippingTravelShare()`） |
| `Services/CloudKitSyncService.swift`（改） | 分流 switch、`performMemberSync`、四個新 `@Observable` 狀態、`resetFamilyStatusIfCodeChanged` 一起重設 |
| `Services/FamilyCloud/StarEventRecorder.swift`（改） | `Session.excludedChildIds` |
| `KidHabitTrackerTests/FamilyCloud/MemberRecordStoreTests.swift` | 第 2 節全部 |
| `KidHabitTrackerTests/FamilyCloud/MemberRouteTests.swift` | 第 3 節全部，含三道 F12 保證 |
| `KidHabitTrackerTests/FamilyCloud/LegacyChangeScannerTests.swift` | 第 4.1 節四類＋三種不列入 |
| `KidHabitTrackerTests/CanonicalWinsTests.swift` | 第 5 節四條硬規則＋`hasLocalOnlyContent == false`＋standard 模式回歸鎖 |

---

## 10. 順手修掉的尾巴（本次唯一的程式碼變更）

`KidHabitTracker/Views/Child/RewardShopView.swift` 的「儲存失敗 → 重試」按鈕原本是裸的 `save()`：

```swift
Button("重試") {
    do { try modelContext.save() } catch { saveError = error.localizedDescription }
}
```

改成和 `ApprovalQueueView.swift:81-90`、`RewardManagementView.swift:136-145` 同一條路：成功才 `commit()`、失敗就 `discard()` 並在有記錄事件時 `rollback()`。裸 `save()` 會讓星星落地而事件停在 `p` 永遠送不出去，下一輪重算（V ＝ canonical ＋ Σ事件）再把它抹掉（F2）。

全 repo 掃過，這是最後一處：`SettingsView.swift:345` 與 `TodayView.swift:229` 的重試鈕雖然也是裸 `save()`，但那兩支的星星變動路徑（`SettingsView.swift:1129-1190`）不經過 `saveError`，所以按到重試時 `openTransaction` 必為空。

---

## 11. 要 Austin 拍板的三件事

1. **`contentHash` 要先正規化排序**（第 2.4 節）。規格只寫「去掉 exportedAt 的 SHA-256」，照字面實作會讓成員每輪重寫記錄。建議把規格 §2.4 的 `contentHash` 欄位說明補上「先依 id 正規化排序」。
2. **`MergeResolution` 要補 `deleteRedemptionIds`**（第 5.4 節）。§6.2 說兌換硬刪，但現在沒有既有規則可走。要嘛補這個欄位，要嘛把兌換改成「和任務實例一樣不刪，只列入捨棄清單」。建議補欄位（兌換沒有日記那種不可逆的附屬資料）。
3. **PR5 合併後、PR6a 合併前不要在 TestFlight 打開本機覆寫**（第 8.1 節）。沒有建立者路線就沒有 `absorbedTag`，成員記錄會停在 `active` 並帶著完整家庭資料留在公開庫。
