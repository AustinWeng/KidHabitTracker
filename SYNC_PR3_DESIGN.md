# 1.17 第 3 個 PR 設計：雲端介面抽象、開關與擴充欄位基礎

對應 `SYNC_1.17_SPEC.md` §12 表格第 3 列。基準 commit：`7eb4b8f`（branch `claude/1.17`）。
規格引用的行號是 `a407232`，本文件引用的行號一律是**目前 HEAD 的
`KidHabitTracker/Services/CloudKitSyncService.swift`（921 行）**，兩者因為 3d55e5b 的
1.17 第 2 個 PR 內容而有位移。

## 實作進度（2026-09-20 更新，對照 §8 的提交順序）

| §8 步驟 | 狀態 | 產出 |
|---|---|---|
| 1. `FamilyCloudTypes.swift` ＋ `FamilyCloudGateway.swift` | **已完成** | `KidHabitTracker/Services/FamilyCloud/`（尚未 commit） |
| 2. `FakeFamilyCloudGateway` ＋ `FamilyCloudGatewayTests` | **已完成** | `KidHabitTrackerTests/FamilyCloud/`，20 支測試全綠 |
| 3. `CloudKitSyncService` 改用注入（§4 全部）＋ §4.5 的 `FamilyMembership.swift` ＋ §6.2(c) 的 2 支字面值 | **已完成** | 全檔已無 `publicDB`／`CKRecord`／`CKContainer` |
| 4. `CloudKitSyncServiceBehaviourTests` | **已完成** | `KidHabitTrackerTests/FamilyCloud/CloudKitSyncServiceBehaviourTests.swift`，12 支全綠；需要 `ICloudSignInTestOverride`（DEBUG-only，見 §4.6） |
| 5. `FamilyRecordExtras.swift` ＋ 測試 | **已完成** | `KidHabitTracker/Services/FamilyCloud/FamilyRecordExtras.swift`；`FamilyRecordExtrasTests` 24 支 |
| 6. `AppConfigSwitch.swift` ＋ `FamilySyncRoute.swift` ＋ 測試 | **已完成** | 兩個新檔＋`AppConfigSwitchTests` 23 支、`FamilySyncRouteTests` 6 支，`CloudKitSyncServiceBehaviourTests` 再加 3 支開關關閉的行為測試（共 15 支）；`performSync` 只加一行 `noteFamilySyncGate(...)`（診斷 log，不分流） |
| 7. §6.2(d) 守門測試 | **已完成**（併在步驟 2 的檔案裡） | `testFamilySyncOnlyTouchesCloudKitThroughTheGateway` |

§6.1 的 `FamilyCloudGatewayTests` 另外補了 2 支**對正式實作**（不是 Fake）的測試：
快取 miss 時絕不重建記錄、CKRecord → DTO 的已知欄位／ext／數字型別分離。

驗證紀錄：全新 `derivedDataPath` 的 **Release 建置 0 error、0 個 Swift 警告**
（Swift 6 strict concurrency）；`xcodebuild build-for-testing` 通過（0 error、0 警告——
`CloudKitSyncServiceBehaviourTests` 的 `setUp`／`tearDown` 改成 async 版，
`@MainActor` 類別用同步版會出 actor 隔離警告）；
`xcodebuild test`（UDID `3E3A14AF-…`）執行 **775 支測試、0 失敗**
（步驟 1 到 3 完成時是 705 支，步驟 4 完成時是 719 支）。
§6.2(c) 的 8 支原始碼比對測試**全部實際執行並通過**（不是被 `XCTSkip` 跳過）；
全程唯一被跳過的是既有的 `DiaryRecorderServiceTests.testEngineConfigurationChangeStopsRecordingWithMeasuredDuration`
（模擬器音訊，與本 PR 無關）。

**負向對照 2（開關與 ext*，證明這一半的新測試也守得住）：** 同時做兩個退化並重跑
`FamilyCloud` 的 5 個測試類別（88 支）——
(a) 在 `performSync` 的上傳欄位裡併進 `extras.encodedFields()`（＝PR6a 的寫入鉤子提早接、
忘了守住開關），(b) 拿掉 `FamilySyncRoute.decide` 的
`guard effectiveOn else { return .legacy }`。結果 **36 個斷言、4 支測試立刻變紅**：
`testSyncReadsTombstoneThenFamilyThenSavesExactlyTheFourKeys`、
`testCloudSayingOnDoesNotChangeTheSyncAtAll`、
`testAVerifiedFreshSwitchStillDoesNotChangeTheReadWriteSequenceInThisPR`、
`testSwitchOffAlwaysMeansLegacyForAllTwentySevenCombinations`。兩處都改回來後重跑全綠。

**負向對照 1（證明新測試真的守得住 §7.1 第一名）：** 把 `performSync` 的
`gateway.saveFamilyRecord(base: serverRecord, …)` 暫時改成 `base: nil` 重跑，
4 支測試立刻變紅——`testSyncReadsTombstoneThenFamilyThenSavesExactlyTheFourKeys`、
`testSyncKeepsServerFieldsThisVersionDoesNotKnow`、`testTwoConflictsStillUpload`、
`testFamilySyncOnlyTouchesCloudKitThroughTheGateway`。改回來後重跑全綠。

---

## 0. 這個 PR 的邊界（先講結論）

做四件事，而且四件事都**不改變任何使用者看得到的行為**：

1. **把 CloudKit 關進 gateway。** `CloudKitSyncService` 內目前有 **17 處**直接碰
   CloudKit（`publicDB.` 的呼叫 15 處、`container.userRecordID()` 1 處、
   `wipePrivateZone` 自己建的 `CKContainer(identifier:)` 1 處），全部改成呼叫注入的
   `FamilyCloudGateway`；`shared` 仍然用正式實作，測試用 `FakeFamilyCloudGateway`。
   另外還有一處**在別的檔案**：`FamilyMembership.swift` 的 `FamilyJoinFailure`
   目前只認得 `CKError`，加入家庭的錯誤文案靠它（見 §4.5）。
2. **`AppConfigSwitch`。** 讀 `appconfig-v1`、三層驗證、1 小時快取、fail-closed、
   `effectiveOn` 純函式、TestFlight／Debug 的本機覆寫閘門。PR3 只把它接到
   「算出 `effectiveOn`」為止，**不接到任何寫入路徑**。
3. **`FamilyRecordExtras`。** ext* 的編解碼、保留、雜湊、epoch、`extSyncState`。
   PR3 只做**純編解碼＋讀取時解碼**，寫入鉤子留到 PR6a（理由見 §5.4）。
4. **角色分流（`FamilySyncRoute`）。** 純函式，PR3 只算出結果與寫測試，
   `effectiveOn == false` 時保證永遠是 `.legacy`，performSync 的程式碼路徑一行都不變。

### 開工前還沒滿足的兩個前置條件

| 前置 | 規格位置 | 現況 |
|---|---|---|
| dataJSON 實際大小量測 | §2.3「第 3 個 PR 開工前必須先量」、§12 的「量測」列 | **還沒做**。規格 §2.3 仍寫「還沒量過」。不擋 gateway 抽象本身，但擋 §2.3 的上限決策，PR3 合併前補上即可 |
| 階段 0 第 4 件：1.16 四欄寫回後伺服器保留 ext* | §10.1 第 4 件、附錄 B | **Austin 2026-09-20 決定不實測**（無法建立測試 Apple ID；用自己的帳號跑 Development 會把事故後雲端僅存一份的舊家庭資料拉進模擬器）。改採三道防線：程式碼證據、§4.6＋F5 的偵測還原、§11.3 第 12 步等湊得出建立者 Apple ID 的 1.16 裝置再補驗。**所以本設計的條件寫入必須沿用伺服器原件，這是三道防線的第一道。** |

---

## 1. 檔案配置

```
KidHabitTracker/Services/FamilyCloud/
    FamilyCloudTypes.swift        // DTO、FamilyFieldValue、FamilyCloudError
    FamilyCloudGateway.swift      // 協定 + CloudKitFamilyCloudGateway（actor）
    FamilyRecordExtras.swift      // ext* 編解碼
    AppConfigSwitch.swift         // 開關讀取、驗證、快取、effectiveOn
    FamilySyncRoute.swift         // 角色分流純函式
KidHabitTrackerTests/FamilyCloud/
    FakeFamilyCloudGateway.swift
    FamilyCloudGatewayTests.swift
    FamilyRecordExtrasTests.swift
    AppConfigSwitchTests.swift
    FamilySyncRouteTests.swift
```

`project.yml` 的 `sources` 用目錄 glob（`- path: KidHabitTracker` / `- path: KidHabitTrackerTests`），
新增子目錄不必改 `project.yml`，但要跑一次 `xcodegen generate`。

風格照 `Services/TravelShare/TravelShareGateway.swift`（附錄 A 指定的先例）：協定 `Sendable`、
只收發值型別 DTO、正式實作把 `CKRecord` 關在檔案內、錯誤對照成自己的型別、
測試用的 Fake 是 `actor`。

---

## 2. `FamilyCloudGateway`

### 2.1 值型別

```swift
import CloudKit
import Foundation

/// CKRecord 欄位值的值型別投影。FamilySync／FamilyMember／AppConfig 目前只用到這五種。
/// 認不得型別的欄位不會出現在 DTO 裡，但**伺服器上的原值仍然會被保留**（§2.2）。
enum FamilyFieldValue: Sendable, Equatable {
    case string(String)
    case data(Data)
    case date(Date)
    case int64(Int64)
    case double(Double)
}

/// gateway 層的錯誤。刻意**不**把 CKError 壓成語意化的 enum：
/// CloudKitSyncService 有 8 個 catch 點分別依賴「原始 code」與「拆掉 partialFailure 的 code」，
/// 而且 `syncError` 的文案直接吃 `error.localizedDescription`。壓扁就一定會改到行為。
struct FamilyCloudError: Error, Sendable {
    /// 原始 CKError 的 code。nil＝根本不是 CKError（URLError 之類）。
    var code: CKError.Code?
    /// 拆掉 partialFailure 之後的 code（＝ `CloudKitSyncService.effectiveCode` 的結果）。
    var effectiveCode: CKError.Code?
    /// serverRecordChanged 時伺服器上較新的那一版（＝ `ckError.serverRecord`）。
    var serverRecord: FamilyRecordDTO?
    /// **原始錯誤的 `localizedDescription` 原文**。設定頁的「同步失敗：…」「刪除雲端資料失敗：…」
    /// 直接用它，才能和 1.16 的文字一字不差。
    var message: String

    /// CKError 專用建構子（正式 gateway 用）。
    init(_ ckError: CKError, effectiveCode: CKError.Code, serverRecord: FamilyRecordDTO?)
    /// 非 CKError。
    init(other error: Error)
    /// 測試用。
    init(code: CKError.Code, effectiveCode: CKError.Code? = nil, serverRecord: FamilyRecordDTO? = nil, message: String = "")
}
```

> **Swift 6 注意：** `CKError.Code` 是從 ObjC 匯入的 `NS_ENUM`，匯入時隱含 `Sendable`，可以直接放進
> `Sendable` struct。若某版工具鏈抱怨，退路是改存 `rawValue: Int` 並提供 `var code: CKError.Code?`
> 的 computed 轉換，呼叫端寫法不變。

```swift
/// family-<code> 與 family-<code>-tombstone 的值型別投影。CKRecord 不外流到呼叫端。
struct FamilyRecordDTO: Sendable, Equatable {
    var recordName: String
    var recordType: String

    // 伺服器填的身分欄位，**未解析**：`__defaultOwner__` 保持原樣，
    // 由呼叫端用 AppleIDRelation.resolvedName 處理（FamilyMembership.swift:103）。
    var creatorUserRecordName: String?
    var lastModifiedUserRecordName: String?
    var creationDate: Date?
    var modificationDate: Date?
    /// 這一版的 change tag。診斷、以及 §3.2 名單 absorbedTag 用。
    var recordChangeTag: String?

    // 1.13／1.16 認得的四個欄位。
    var familyCode: String?
    var dataJSON: Data?
    var updatedAt: Date?
    var deviceName: String?

    /// 1.17 擴充欄位的原始值（key＝欄位名，見 §2.3）。解碼交給 FamilyRecordExtras。
    var ext: [String: FamilyFieldValue] = [:]

    /// 條件寫入用的握把：gateway 內部靠它找回「剛才從伺服器讀回來的那一個 CKRecord」。
    /// 呼叫端只負責原封不動傳回去，不解讀內容。Fake gateway 自己定義語意。
    var writeToken: String?
}

/// FamilyMember 記錄（§2.4）。PR3 只定義型別與 gateway 簽名，接線在 PR5／PR6a。
struct MemberRecordDTO: Sendable, Equatable {
    var recordName: String
    var creatorUserRecordName: String?
    var modificationDate: Date?
    var recordChangeTag: String?

    var familyCode: String?
    var memberId: String?
    var state: String?              // active / idle / left
    var dataJSON: Data?
    var contentHash: String?
    var starEventsJSON: Data?
    var discardedJSON: Data?
    var activation: Data?
    var epoch: String?
    var baseCanonicalAt: Date?
    var label: String?
    var appVersion: String?
    var schemaV: Int64?
    var updatedAt: Date?

    var writeToken: String?
}

/// 批次讀成員記錄的逐筆結果（§3.2 步驟 3a 的 partialFailure 要逐筆處理）。
enum MemberRecordFetch: Sendable {
    case found(MemberRecordDTO)
    case missing(recordName: String)              // unknownItem：成員離開或換了 Apple ID
    case failed(recordName: String, FamilyCloudError)
}

/// AppConfig（§2.5）。驗證所需的身分欄位一起帶出來。
struct AppConfigDTO: Sendable, Equatable {
    var memberSyncEnabled: Bool
    var generation: Int64
    var minBuild: Int64
    var heldChildDeletionHours: Int64
    var note: String?
    var updatedAt: Date?

    /// **未解析**的建立者／最後修改者（`__defaultOwner__` 保持原樣）。
    var creatorUserRecordName: String?
    var lastModifiedUserRecordName: String?
}
```

### 2.2 條件寫入必須沿用伺服器讀回來的那一個記錄物件

**這是整個 PR 最容易把 1.16 弄壞、而且單元測試抓不到的地方。**

1.16 之所以「舊版寫回只設四個欄位，新欄位會保留」（§2.7 的全部論證），靠的是
`let record = serverRecord ?? CKRecord(...)`（HEAD:348）——本機那個 `CKRecord` 物件是
**伺服器回來的原件**，身上帶著伺服器上的所有欄位，只被覆寫四個 key 之後整份送回去。

如果 gateway 用 DTO 重建一個 `CKRecord` 再存，所有這一版不認得的欄位（未來的 ext*、
別版寫的欄位）都會在條件寫入時被清掉。這**不會**讓任何單元測試變紅，只會在真機或
CloudKit Console 才看得出來，而且會直接推翻 §2.7。

**做法：** gateway 內部保留「最後一次讀回／存回的 CKRecord」，DTO 只帶一個
`writeToken`；寫入時用 token 找回原件，只覆寫 `fields` 列出的 key。

```swift
/// 正式實作內部（actor 隔離，不外流）。**key 是 token，不是 recordName。**
private var recordCache: [String: CachedRecord] = [:]   // token → (name, CKRecord)
private var cachedTokens: [String] = []                 // 發放順序，超過 32 筆淘汰最舊的
```

- 每次 `fetchFamilyRecord` 成功 → 進快取並發一個**新** token（UUID 字串）。
  **舊 token 不會被覆蓋**：同一筆 `family-<code>` 很容易在一輪同步進行中被別的流程再讀一次
  （`creatorRelation(code:)` 來自 `SettingsView.swift:2109`、`:2135` 與
  `TravelShare/TravelShareEngine.swift:166`，剛好對上 `performSync` 在 `pinCreator` 的懸掛點）。
  用 `recordName` 當 key 的話，後來那次讀取會淘汰掉進行中那一輪的 token，
  條件寫入就再也找不到原件——1.16 這一輪本來會寫入成功。（PR3 獨立驗收的必修 M1。）
- CKRecord 身上帶著 dataJSON，所以快取有 32 筆上限，超過就淘汰最舊的。
  一輪同步只用得到個位數個 token，這個上限不會淘汰進行中的那一輪。
- `serverRecordChanged` 回來的 `ckError.serverRecord` → 同樣進快取、拿到新 token，
  對應 HEAD:372 的 `serverRecord = fresher`。
- `saveFamilyRecord(base:)`：
  - `base?.writeToken` 在快取裡找得到、而且就是這一筆記錄 → 用快取裡那個 `CKRecord`（＝1.16 行為）。
  - `base == nil` → `CKRecord(recordType:recordID:)` 新建（＝1.16 的 `isNewRecord`）。
  - `base != nil` 但快取真的 miss（唯一的實際來源是換 Apple ID：`CKAccountChanged` →
    `invalidateIdentityCache` 會整份清空）→ **gateway 內重讀一次伺服器**，把讀回來的 DTO
    放進 `FamilyCloudError.serverRecord` 再丟 `serverRecordChanged`，由 `performSync`
    現成的重試迴圈（HEAD:389-399）收掉，行為回到 1.16。重讀本身也失敗就回報重讀的錯誤
    （1.16 在同一情境下條件寫入也會拿到同一類錯誤）。
    **絕對不要用 DTO 重建 `CKRecord` 再存**，否則就是上面那個看不見的資料損失。
- 帳號變更（`CKAccountChanged`）時清空快取；記錄被刪除時清掉它發出去的所有 token。
- **測試接縫：** 正式實作的單筆讀寫走 `#if DEBUG` 的 `FamilyCloudDatabaseOverride`
  （nil＝走 `publicDB`，Release 執行檔裡連分支都不存在）。沒有 iCloud 帳號的模擬器上碰
  `CKContainer` 會 trap-assert，上面這整套 token 語意只有這道縫驗得到；
  `FakeFamilyCloudGateway` 沒有 CKRecord 快取，驗不到這一層。

> 考慮過的替代方案：DTO 直接帶一個包著 `CKRecord` 的 `@unchecked Sendable` 盒子。
> 效果一樣，但 `CKRecord` 是可變 class，盒子會把不安全性攤在型別系統外面；
> token 方案把可變狀態留在 actor 內，Swift 6 下比較乾淨。兩者都**不可以**改成
> 「從 DTO 重建 CKRecord」。

### 2.3 協定

```swift
/// 所有家庭同步的 CloudKit 讀寫都經過這道門。
/// 正式實作是 actor（內部有 CKRecord 快取）；測試用 FakeFamilyCloudGateway。
protocol FamilyCloudGateway: Sendable {

    // MARK: 身分
    /// 這台登入的 Apple ID 的 userRecordName。未登入／拿不到 → nil（**不丟錯**，
    /// 對應 HEAD:791-794 現有的 `try?` 語意）。
    func currentUserRecordName() async -> String?
    /// CKAccountChanged 之後清掉內部快取（userRecordName 與 CKRecord 快取）。
    func invalidateIdentityCache() async

    // MARK: FamilySync（family-<code> 與 -tombstone）
    /// 讀一筆。不存在 → 丟 `FamilyCloudError(code: .unknownItem)`。
    func fetchFamilyRecord(name: String) async throws -> FamilyRecordDTO

    /// 條件寫入（`.ifServerRecordUnchanged`，＝ `CKDatabase.save` 的預設政策）。
    /// `base`：同一輪剛讀回來的那一筆；nil＝記錄不存在，建新的。
    /// 只覆寫 `fields` 列出的 key，其餘欄位沿用伺服器上的值（§2.2）。
    /// `serverRecordChanged` 時丟出的 `FamilyCloudError.serverRecord` 帶著較新的那一版。
    @discardableResult
    func saveFamilyRecord(
        base: FamilyRecordDTO?,
        name: String,
        fields: [String: FamilyFieldValue]
    ) async throws -> FamilyRecordDTO

    /// 強制覆寫：`serverRecordChanged` 時把 fields 疊到伺服器版本再存一次。
    /// **只給刪除標記用**（HEAD:841-851 `saveOverwriting` 的原樣搬家）。
    func saveOverwritingFamilyRecord(name: String, fields: [String: FamilyFieldValue]) async throws

    /// 刪一筆。unknownItem 照樣丟出來（呼叫端各自決定算不算成功，語意和 1.16 一致）。
    func deleteRecord(name: String) async throws

    // MARK: AppConfig（§7）
    /// 讀 `appconfig-v1`。不存在 → 丟 `FamilyCloudError(code: .unknownItem)`。
    func fetchAppConfig(name: String) async throws -> AppConfigDTO

    // MARK: FamilyMember（§2.4）——PR3 只定義簽名，接線在 PR5／PR6a
    /// 以 recordID 批次讀（強一致）。呼叫端自己分批（每批最多 5 筆，§3.2）。
    /// partialFailure 在裡面拆成逐筆結果，不整批丟錯。
    func fetchMemberRecords(names: [String]) async throws -> [MemberRecordFetch]
    /// `CKQuery(FamilyMember, familyCode == code)`，用於新成員發現（§3.4）。
    /// 沒有索引時丟 `serverRejectedRequest`（F9 的診斷靠它）。
    func queryMemberRecords(familyCode: String, limit: Int) async throws -> [MemberRecordDTO]
    /// 條件寫入自己的成員記錄；語意同 saveFamilyRecord。
    @discardableResult
    func saveMemberRecord(base: MemberRecordDTO?, dto: MemberRecordDTO) async throws -> MemberRecordDTO

    // MARK: 私有庫鏡射區（deleteAllData）
    /// `com.apple.coredata.cloudkit.zone`。`zoneNotFound` 在裡面視為成功。
    func deletePrivateMirrorZone() async throws
}
```

**PR3 的正式實作範圍：** 身分、FamilySync 四支、AppConfig、私有庫一支＝**實作**；
FamilyMember 三支＝**實作但沒有呼叫端**（Fake 也實作），這樣 PR5／PR6a 不必再回頭改協定。

### 2.4 正式實作要點

```swift
/// CKContainer 的建立**必須維持 lazy**：HEAD:77-85 的註解記載，沒有 iCloud 帳號的
/// iOS 26 模擬器上 `CKContainer(identifier:)` 會在 init 就 trap-assert，Swift catch 接不住。
/// `CloudKitSyncService.shared` 是 static let，App 一啟動就建；gateway 若在 init 就建 container，
/// 沒登入 iCloud 的裝置會開機即 crash。所以 container 在 actor 內 lazy。
actor CloudKitFamilyCloudGateway: FamilyCloudGateway {

    private lazy var container = CKContainer(identifier: "iCloud.com.austinweng.KidHabitTracker")
    private lazy var publicDB: CKDatabase = container.publicCloudDatabase
    private var recordCache: [String: (token: String, record: CKRecord)] = [:]
    private var cachedUserRecordName: String?

    // 錯誤對照：保留原始 code、effectiveCode 與 localizedDescription。
    private static func map(_ error: Error) -> FamilyCloudError {
        guard let ckError = error as? CKError else { return FamilyCloudError(other: error) }
        return FamilyCloudError(
            ckError,
            effectiveCode: CloudKitSyncService.effectiveCode(ckError),   // 既有純函式，PR3 加 nonisolated
            serverRecord: ckError.serverRecord.map { dto(from: $0, cacheAs: ...) }
        )
    }
}
```

- `record.recordType` 一律用 `"FamilySync"`（HEAD:88 的 `recordType` 常數留在 service，
  gateway 內部也放一份，不要讓呼叫端傳）。
- `currentUserRecordName()`：`guard CloudKitSyncService.isICloudSignedIn else { return nil }`
  →（快取）→ `try? await container.userRecordID().recordName`。
  **只快取非 nil 的成功值**，失敗與未登入不進快取（否則離線一次就永遠 nil）。
- `invalidateIdentityCache()`：清 `cachedUserRecordName` 與 `recordCache`。
  由 `CloudKitSyncService` 訂閱 `Notification.Name.CKAccountChanged` 後呼叫（§4.3）。

---

## 3. `FakeFamilyCloudGateway`（測試 target）

`actor`，照 `FakeTravelShareGateway` 的風格：可設定 + 呼叫紀錄。
任務要求能注入的五種行為（延遲、serverRecordChanged、permissionFailure、unknownItem、網路錯誤）
全部在內，另外補上 1.17 用得到的幾種。

```swift
actor FakeFamilyCloudGateway: FamilyCloudGateway {

    // MARK: 伺服器狀態
    /// recordName → 欄位。條件寫入靠 changeTag 判斷是否過期。
    var records: [String: FakeRecord] = [:]
    var appConfig: AppConfigDTO?
    /// fetchAppConfig 的建立者欄位（測 `__defaultOwner__` 與冒名）。
    var appConfigCreator: String? = "_1095e3d78c9d7b880c11aa725ed5f173"

    struct FakeRecord: Sendable {
        var fields: [String: FamilyFieldValue]
        var creator: String?              // 可設成 CKCurrentUserDefaultName 測解析
        var lastModifier: String?
        var changeTag: String
        var modificationDate: Date
    }

    // MARK: 身分
    var me: String? = "_member_A"
    /// currentUserRecordName 回 nil 幾次之後才回 me（測 fail-closed）。
    var identityFailuresRemaining = 0

    // MARK: 注入的行為
    /// 每支方法固定要等多久——F15 的 @MainActor 重入測試靠它（規格 §11.1）。
    var delay: Duration = .zero
    var delayByMethod: [String: Duration] = [:]
    /// 每支方法下一次呼叫要丟的錯誤（一次性，丟完就清）。
    var errorOnce: [String: FamilyCloudError] = [:]
    /// 每支方法每次都丟的錯誤。
    var errorAlways: [String: FamilyCloudError] = [:]
    /// 下 N 次 save 回 serverRecordChanged，並帶這一份「較新的伺服器版本」。
    var conflictsRemaining = 0
    var conflictServerFields: [String: FamilyFieldValue] = [:]
    /// 便利設定：等同 errorAlways["saveFamilyRecord"] = permissionFailure。
    func rejectWrites(with code: CKError.Code)
    /// 便利設定：fetchFamilyRecord / fetchAppConfig 回 unknownItem。
    func makeMissing(_ name: String)
    /// 便利設定：網路錯誤（networkUnavailable，message 可自訂以驗文案）。
    func goOffline(message: String = "The Internet connection appears to be offline.")
    /// partialFailure 包裹（驗 effectiveCode 的拆解沒被繞過）。
    func wrapNextErrorInPartialFailure()

    // MARK: 紀錄
    var calls: [String] = []                       // 方法名依序
    var savedFields: [(name: String, fields: [String: FamilyFieldValue])] = []
    var deletedNames: [String] = []
    /// 每次 saveFamilyRecord 收到的 base.writeToken——驗「有沒有沿用讀回來的那一筆」。
    var saveBaseTokens: [String?] = []
    var fetchedNames: [String] = []
}
```

**Fake 必須模擬的三個語意（不然測不到真正的風險）：**

1. **欄位保留。** `saveFamilyRecord(base:fields:)` 只把 `fields` 疊到 `records[name].fields` 上，
   不覆蓋整份。測試 `testSaveKeepsUnknownServerFields` 就靠這個斷言 ext* 沒被清掉。
2. **條件寫入。** `base?.writeToken` 對不上目前的 `changeTag` → 丟
   `serverRecordChanged` 並在 `serverRecord` 帶回目前的伺服器版本（含新 token）。
3. **`__defaultOwner__`。** `creator = CKCurrentUserDefaultName` 時，DTO 原樣帶出去，
   讓 `AppleIDRelation.resolvedName` 那一段被真的測到。

---

## 4. `CloudKitSyncService` 逐處改動清單

行號＝HEAD（`7eb4b8f`）的 `KidHabitTracker/Services/CloudKitSyncService.swift`。
標「⚠」的是原始碼比對測試會踩到的地方（§7）。

### 4.1 型別與建構

| # | 行 | 現況 | 改法 |
|---|---|---|---|
| 1 | 83-87 | `@ObservationIgnored private lazy var container` / `publicDB` | **刪掉**，改成 `@ObservationIgnored private let gateway: FamilyCloudGateway` |
| 2 | 88 | `private let recordType = "FamilySync"` | 留著（`markRemoteAsDeleted` 還會用到字面值；gateway 內部另有一份） |
| 3 | 93-101 | `syncInFlight` 等 | 不動 |
| 4 | 103 | `private init() {}` | 拆成兩個：<br>`private init() { self.gateway = CloudKitFamilyCloudGateway() }`<br>`init(gateway: FamilyCloudGateway) { self.gateway = gateway }`（internal，`@testable` 可見）<br>**`CloudKitFamilyCloudGateway()` 的 init 不可以碰 `CKContainer`**（§2.4） |
| 5 | 新增 | — | `private var accountChangeObserver: NSObjectProtocol?`，在 `private init()` 裡訂閱 `CKAccountChanged` → `Task { await gateway.invalidateIdentityCache() }`。注入 init **不訂閱**（測試不要有背景副作用） |

> **放置位置：** 新的 stored property 一律放在既有的 `// MARK: - Private` 區塊（82 行附近）。
> 原始碼比對測試的 `section(from:)` 把 `\n    private var `、`\n    // MARK: ` 當成區段結束符號，
> 放在既有 MARK 下面不會截斷任何被斷言的區段。

### 4.2 `performSync`（266-395）——核心

| # | 行 | 現況 | 改法 |
|---|---|---|---|
| 6 | 289 | `let recordID = CKRecord.ID(recordName: "family-\(code)")` | `let recordName = "family-\(code)"` |
| 7 | 290 | `var serverRecord: CKRecord?` | `var serverRecord: FamilyRecordDTO?` |
| 8 | 292 | `serverRecord = try await publicDB.record(for: recordID)` | `serverRecord = try await gateway.fetchFamilyRecord(name: recordName)` |
| 9 | 293 | `catch let ckError as CKError where ckError.code == .unknownItem` | `catch let error as FamilyCloudError where error.code == .unknownItem`。**注意這裡用的是原始 `code`，不是 `effectiveCode`**——語意照抄 |
| 10 ⚠ | 295 | `guard await mayCreateFamilyRecord(code: code, mode: mode) else {` | **一字不改**（FamilyMembershipTests:746 斷言這行字面值） |
| 11 | 302 | `if let serverRecord { await pinCreator(of: serverRecord, code: code) }` | 保留寫法，`pinCreator` 改吃 DTO（#28） |
| 12 | 308 | `guard let data = record["dataJSON"] as? Data else { throw SyncError.invalidData }` | `guard let data = record.dataJSON else { throw SyncError.invalidData }` |
| 13 ⚠ | 325-326 | `guard Self.mayStillMerge(...) else { return false }` + `try SnapshotMergeService.mergeRemote(remote, into: family, context: context)` | **兩行都一字不改、順序不變**（MergeSemanticsTests:723-726） |
| 14 | 347 | `let isNewRecord = serverRecord == nil` | 不變（`serverRecord` 現在是 DTO?，語意相同） |
| 15 | 348-352 | `let record = serverRecord ?? CKRecord(...)` ＋四個 `record[...] =` | 換成組 fields 字典：<br>`let fields: [String: FamilyFieldValue] = ["familyCode": .string(code), "dataJSON": .data(jsonData), "updatedAt": .date(Date()), "deviceName": .string(deviceIdentifier)]` |
| 16 | 355 | `_ = try await publicDB.save(record)` | `_ = try await gateway.saveFamilyRecord(base: serverRecord, name: recordName, fields: fields)`。**`base:` 一定要傳 `serverRecord`**（§2.2） |
| 17 | 365 | `catch let ckError as CKError where ckError.code == .serverRecordChanged` | `catch let error as FamilyCloudError where error.code == .serverRecordChanged` |
| 18 | 369 | `guard attempt <= Self.maxConflictRetries, let fresher = ckError.serverRecord else { throw ckError }` | `… let fresher = error.serverRecord else { throw error }` |
| 19 | 372-373 | `serverRecord = fresher` / `await pinCreator(of: fresher, code: code)` | 型別換成 DTO，其餘不變 |
| 20 | 375-386 | `catch let ckError as CKError` → `isMemberUploadRejection(ckError, code:)` | `catch let error as FamilyCloudError`；`isMemberUploadRejection` 改吃 `FamilyCloudError`（#30） |
| 21 | 388 | `catch let ckError as CKError where ckError.code == .serverRejectedRequest` | `catch let error as FamilyCloudError where error.code == .serverRejectedRequest`。**原始 code，不是 effectiveCode** |
| 22 | 391-392 | `catch { syncError = "同步失敗：\(error.localizedDescription)" }` | 保留通用 catch，但在它之前加一個 `catch let error as FamilyCloudError { syncError = String(localized: "同步失敗：\(error.message)") }`。`message` 就是原始錯誤的 `localizedDescription`，**輸出一字不差** |
| 23 ⚠ | 283-284 | `let deletionStatus = await remoteDeletionStatus(code: code)` / `if deletionStatus.isDeleted { return false }` | **兩行一字不改、縮排維持 12 空格**（FamilyMembershipTests:743） |
| 24 ⚠ | 273 | `guard FamilySyncGate.allows(code: code) else {` | 不動（FamilyLifecycleTests:469） |
| 25 | 新增 | — | `let route = await currentRoute(code: code)` 與 `effectiveOn` 的計算（§5.5）。**PR3 只算、不分流**，放在 302 之後、325 的 `mayStillMerge` guard 之前 |

### 4.3 其餘方法

| # | 行 | 現況 | 改法 |
|---|---|---|---|
| 26 | 411 | `fetchSnapshot`：`let record = try await publicDB.record(for: recordID)` | `let record = try await gateway.fetchFamilyRecord(name: "family-\(code)")` |
| 27 ⚠ | 407-408 | `if await performRemoteDeletionCheck(code: code).status.isDeleted {` / `throw SyncError.familyDeleted` | **一字不改、縮排 12 空格**（FamilyMembershipTests:741） |
| 28 | 414 | `record["dataJSON"] as? Data` | `record.dataJSON` |
| 29 ⚠ | 486-491 | `markRemoteAsDeleted`：建 tombstone `CKRecord` ＋ `try await saveOverwriting(tombstone)` | 改成 `try await saveOverwritingTombstone(name: tombstoneName, code: code, issuer: issuer)`；**FamilyMembershipTests:755 斷言的是 `try await saveOverwriting(tombstone)` 字面值，必須同步改測試**（§7 第 3 條） |
| 30 ⚠ | 469-473 | `FamilyDeletionPolicy.cloudPermission(` / `case .notPermitted:\n            return .notPermitted` / `pinnedCreator: FamilyCreatorPin.pinned(code: code)` | **全部一字不改，而且都要留在 tombstone 寫入之前**（FamilyMembershipTests:752-762） |
| 31 | 503 | `_ = try await publicDB.deleteRecord(withID: dataID)` | `try await gateway.deleteRecord(name: dataName)` |
| 32 | 504 | `catch let ckError as CKError where Self.effectiveCode(ckError) == .unknownItem` | `catch let error as FamilyCloudError where error.effectiveCode == .unknownItem`。**這裡是 effectiveCode**（和 #9 相反） |
| 33 | 507 | `(error as? CKError).map { Self.effectiveCode($0) == .permissionFailure }` | `(error as? FamilyCloudError)?.effectiveCode == .permissionFailure` |
| 34 ⚠ | 508 | `rollbackTombstone(tombstoneID, wroteTombstone: wroteTombstone, dataID: dataID)` | 參數型別由 `CKRecord.ID` 改成 `String`，**但呼叫字面值要維持**：把參數名照舊寫成 `rollbackTombstone(tombstoneID, wroteTombstone: wroteTombstone, dataID: dataID)`（local 變數改名成同名的 String 即可，FamilyMembershipTests:764） |
| 35 | 531 / 539 / 541 | `rollbackTombstone` 內的 `record(for: dataID)`、`deleteRecord(withID: tombstoneID)` | 改 gateway；`effectiveCode == .unknownItem` 的判斷照舊 |
| 36 ⚠ | 565-588 | `cancelWholeFamilyDeletion`：`record(for: dataID)`、`record(for: tombstoneID)`、`deleteRecord(withID: tombstoneID)` | 改 gateway。**`WholeFamilyDeletionCancelResult.forMissingFamilyRecord(` 要留在這個函式裡**（SyncSafetyReviewTests:382） |
| 37 | 570-574 | `TombstoneLookup.writers(creator: tombstone.creatorUserRecordID?.recordName, lastModifier: tombstone.lastModifiedUserRecordID?.recordName, …)` | `creator: tombstone.creatorUserRecordName, lastModifier: tombstone.lastModifiedUserRecordName`。**DTO 帶的是未解析值，語意完全相同** |
| 38 ⚠ | 608 | `guard FamilySyncGate.publicSyncConsented() else { return .notChecked }` | 不動（SyncSafetyReviewTests:140、FamilyLifecycleTests:472） |
| 39 ⚠ | 616 | `guard Self.isICloudSignedIn else { return .notChecked }` | 不動（FamilyLifecycleTests:474） |
| 40 | 621 | `tombstone = try await publicDB.record(for: …)` | gateway；`catch … effectiveCode == .unknownItem` 照舊 |
| 41 | 637-644 | writers ＋ `tombstone["dataJSON"] as? Data` | DTO 欄位 |
| 42 ⚠ | 643 | `RemoteDeletionCheck.evaluate(` | 留在 `performRemoteDeletionCheck` 內（SyncSafetyReviewTests:395） |
| 43 ⚠ | 661-667 | `mayCreateFamilyRecord` | 不碰 CloudKit，**完全不動**（FamilyLifecycleTests:481-483 斷言 `FamilyCreatorPin.pinned(code: code)` 與 `performRemoteDeletionCheck(code: code).status == .none`） |
| 44 ⚠ | 688 | `repairForeignDeletion`：`let tombstone = try await publicDB.record(for: tombstoneID)` | `let tombstone = try await gateway.fetchFamilyRecord(name: tombstoneName)` |
| 45 ⚠ | 694 | `if writers.contains(pinned) { return .deletedByCreator }` | 不動（FamilyLifecycleTests:485） |
| 46 ⚠ | 713 | `mode: .creatorRestore` | 不動，而且**必須維持在刪除標記那一行之前**（SyncSafetyReviewTests:391-392） |
| 47 ⚠ | 720 | `_ = try await publicDB.deleteRecord(withID: tombstoneID)` | `try await gateway.deleteRecord(name: tombstoneName)`。<br>**兩個硬限制：**（a）SyncSafetyReviewTests:392 斷言的字面值 `publicDB.deleteRecord(withID: tombstoneID)` 必須同步改測試；（b）SyncSafetyReviewTests:394 斷言這個函式裡 `deleteRecord(` 只能出現 **1 次**——新寫法剛好也是 1 次，不要多加任何 `deleteRecord(` 的呼叫或註解 |
| 48 ⚠ | 686-731 | `repairForeignDeletion` 全段 | **不可以出現 "wipe" 這五個字母**（FamilyLifecycleTests:487 `XCTAssertFalse(repair.contains("wipe"))`）。新 gateway 方法名 `deletePrivateMirrorZone` 刻意避開 `wipe` |
| 49 | 745-749 | `private enum FamilyRecordFetch { case found(CKRecord) … }` | `case found(FamilyRecordDTO)` |
| 50 | 752-762 | `fetchFamilyRecord(code:)` | 內部改用 gateway；`catch … effectiveCode == .unknownItem → .missing` 照舊 |
| 51 | 765-770 | `pinCreator(of record: CKRecord, code:)` | 簽名改 `of record: FamilyRecordDTO`；內部 `record.creatorUserRecordID?.recordName` → `record.creatorUserRecordName`，其餘（`CKCurrentUserDefaultName` 比對、`AppleIDRelation.resolvedName`、`pinIfAbsent`）**一行不動** |
| 52 | 783-789 | `isMemberUploadRejection(_ error: CKError, code:)` | 改成 `(_ error: FamilyCloudError, code:)`；`let effective = Self.effectiveCode(error)` → `let effective = error.effectiveCode ?? .internalError`，其餘不動。**`guard effective == .permissionFailure \|\| effective == .serverRejectedRequest` 的短路要保留**（註解寫明「只有權限類錯誤才去問這台的 Apple ID」，是為了不多打一次 CloudKit） |
| 53 | 791-794 | `currentUserRecordName()` | `await gateway.currentUserRecordName()`。`guard Self.isICloudSignedIn` 留在 gateway 內即可，但**兩邊都留著比較安全**（service 這一層擋住「gateway 是 Fake 但測試想模擬未登入」的情況） |
| 54 ⚠ | 798-804 | `static func effectiveCode(_ error: CKError) -> CKError.Code` | 加 `nonisolated`（gateway 不是 MainActor，要呼叫它）。**簽名、名稱、行為都不動**——FamilyUploadStatusTests:55-60 直接測它 |
| 55 | 820-834 | `wipePrivateZone()` | `CKContainer(identifier:)` 那兩行（822-823）改成 `try await gateway.deletePrivateMirrorZone()`；`zoneNotFound → true` 移進 gateway；錯誤文案改吃 `FamilyCloudError.message`。**這是全檔最後一處直接碰 CloudKit 的地方，不改就等於 gateway 沒有完全封住** |
| 56 | 841-851 | `private func saveOverwriting(_ record: CKRecord)` | **整支刪掉**，行為搬進 `gateway.saveOverwritingFamilyRecord`（conflict 時把 fields 疊到伺服器版本再存一次，邏輯原樣搬） |

### 4.4 改完之後的驗收

```bash
# 應該一筆都找不到
grep -n "publicDB\|CKRecord\|CKContainer\|CKError" KidHabitTracker/Services/CloudKitSyncService.swift
```
預期只剩：`import CloudKit` 與 `effectiveCode(_ error: CKError)`（測試要求保留）。
`CKError` 這個字串在全檔剛好出現 **2 次**（`effectiveCode` 的參數型別與函式內的 `error.code` 判斷所在那一行），
§6.2(d) 的守門測試就是照這個數字寫的。

### 4.5 `FamilyMembership.swift`：加入家庭的錯誤分類（唯一一處跨檔改動）

**這是 §4 表格以外、唯一一個必須跟著改的正式檔案，而且漏掉不會編譯錯、不會有測試變紅。**

`FamilyJoinFailure.init(_ error: Error)`（`FamilyMembership.swift:652`）是加入家庭失敗時
產生使用者文案的地方，`ProfilePickerView.swift:1032` 與 `SettingsView.swift:2613` 兩個入口都用它。
它的分類順序是 `FamilySyncError` → `DecodingError` → **`error as? CKError`** → 其餘一律 `.connection`。

`fetchSnapshot(code:)` 改走 gateway（#26）之後，這兩個入口收到的是 `FamilyCloudError`，
`as? CKError` 永遠不成立，於是：

| 使用者輸入 | 1.16 的文案 | 漏改之後的文案 |
|---|---|---|
| 不存在的代碼（`unknownItem`） | 找不到此家庭代碼 | 連線失敗 |
| schema 未部署（`serverRejectedRequest`） | 服務尚未就緒 | 連線失敗 |
| 未登入（`notAuthenticated`） | 請先登入 iCloud | 連線失敗 |

**改法：** 在 `as? CKError` 那一段之後、`.connection` 兜底之前，補一條 `FamilyCloudError` 的分支，
並新增一支私有 `classify(_ error: FamilyCloudError)`。因為 gateway 已經把 partialFailure 拆好，
這裡直接用 `error.effectiveCode ?? error.code`，結果與 `classify(_ ckError:)` 的遞迴完全一致。

```swift
if let cloudError = error as? FamilyCloudError {
    self = Self.classify(cloudError)
    return
}
…
private static func classify(_ error: FamilyCloudError) -> FamilyJoinFailure {
    // 不是 CKError（URLError 等）→ 兩個 code 都是 nil → 連線問題。
    guard let code = error.effectiveCode ?? error.code else { return .connection }
    switch code {
    case .unknownItem:          return .notFound
    case .serverRejectedRequest: return .serviceNotReady
    case .notAuthenticated:     return .notSignedIn
    default:                    return .connection
    }
}
```

**`CKError` 的那條路徑不可以刪。** `FamilyMembershipTests:418-424` 直接餵 `CKError` 驗這張對照表，
而且 `FamilySyncError`／`DecodingError` 的分支也還有呼叫端。新舊兩條路並存。

**必須新增的測試**（放在 `FamilyCloudGatewayTests`）：把 `CKError` 版本的四個斷言
用 `FamilyCloudError` 再跑一次，另加一筆 `FamilyCloudError(code: .partialFailure,
effectiveCode: .unknownItem)` 應得到 `.notFound`，以及 `FamilyCloudError(other: URLError(...))`
應得到 `.connection`。


### 4.6 `ICloudSignInTestOverride`：讓行為測試跑得起來的唯一一道縫

規格 §12 第 3 列要「以 Fake 跑的第一批行為測試」，但注入 Fake gateway **還不夠**：
`sync()`／`syncAndWait`／`performRemoteDeletionCheck` 的第一道守門都是
`CloudKitSyncService.isICloudSignedIn`，而它讀 `FileManager.ubiquityIdentityToken`，
在模擬器上恆為 nil。不開這道縫，注入 Fake 之後一行同步邏輯都跑不到。

```swift
nonisolated static var isICloudSignedIn: Bool {
    #if DEBUG
    if let forced = ICloudSignInTestOverride.forced { return forced }
    #endif
    return FileManager.default.ubiquityIdentityToken != nil
}

#if DEBUG
enum ICloudSignInTestOverride {
    nonisolated(unsafe) static var forced: Bool?
}
#endif
```

為什麼這不算改行為：

- 預設 `nil` → 走的還是 1.16 那一行，`forced` 只有測試的 `setUp`／`tearDown` 會寫。
- 整個型別包在 `#if DEBUG`，Release 建置裡函式本體就是原本那一行，連分支都不存在。
- 檔案層級的 `#if DEBUG`（縮排 0）不會撞到原始碼比對測試的切段符
  `"\n    #if DEBUG\n"`（縮排 4）；函式內那個 `#if` 縮排 8，也不會撞到。
- `FamilyCloudGatewayTests.testRealGatewayInitDoesNotTouchCloudKit` 原本斷言
  `isICloudSignedIn == false`，已改成直接看 `ubiquityIdentityToken == nil`——
  它要的前提是「這台真的沒帳號」，不該被覆寫旗標影響。

---

## 5. 新型別的介面

### 5.1 `FamilyRecordExtras`

```swift
/// family-<code> 的 1.17 擴充欄位（§2.3）。**純值型別＋純函式**，不碰 CloudKit、不碰 SwiftData。
struct FamilyRecordExtras: Sendable, Equatable {

    // MARK: 欄位名（唯一正本，gateway 與測試共用）
    enum Key {
        static let syncState          = "extSyncState"
        static let epoch              = "extEpoch"
        static let appliedStarEvents  = "extAppliedStarEvents"
        static let decidedStarEvents  = "extDecidedStarEvents"
        static let dailyBonus         = "extDailyBonus"
        static let roster             = "extRosterJSON"
        static let deletionLog        = "extDeletionLogJSON"
        static let heldTombstones     = "extHeldTombstonesJSON"
        static let dataHash           = "extDataHash"
        static let starsWritten       = "extStarsWritten"
        static let writer             = "extWriter"
        /// 這一版認得的全部 ext key。不在這個集合裡的 ext 欄位一律**不動**（§2.2 的保留規則）。
        static let all: Set<String> = [...]
    }

    var syncState: ExtSyncState?
    var epoch: String?
    var applied: AppliedStarEventSet          // 二進位打包，§2.3
    var decided: DecidedStarEventSet
    var dailyBonus: DailyBonusRegister
    var roster: FamilyRosterPayload?
    var deletionLog: [DeletionLogEntry]
    var heldTombstones: [HeldTombstone]
    var dataHash: String?
    var starsWritten: [UUID: StarsWrittenEntry]
    var writer: String?

    // MARK: 解碼（絕不丟錯）
    /// 單一欄位解不開時，該欄位當成 nil／空集合，其他欄位照常解，並在 `decodeIssues` 記一筆。
    /// 理由：ext* 壞掉不可以讓整個同步停擺，失效方向要是「退回 1.16 行為」。
    static func decode(from record: FamilyRecordDTO) -> (extras: FamilyRecordExtras, decodeIssues: [String])

    // MARK: 編碼
    /// 只產生這一版認得的 key。**不在字典裡的欄位不會被寫，也就不會被清掉。**
    func encodedFields() -> [String: FamilyFieldValue]

    // MARK: 雜湊（§4.7）
    /// dataJSON 的 SHA-256，小寫 hex，64 字元。
    static func hash(ofDataJSON data: Data) -> String
    /// 讀取時：記錄上有 extEpoch，而且 SHA256(dataJSON) != extDataHash → 上一次寫 dataJSON 的是舊版。
    /// 沒有 extEpoch（1.17 從來沒寫過這個家庭）→ 一律回 false，不做任何判斷。
    static func wasLastWrittenByLegacyApp(record: FamilyRecordDTO, extras: FamilyRecordExtras) -> Bool

    // MARK: epoch（§4.6、§7.3）
    enum EpochDecision: Sendable, Equatable {
        case keep(String)
        /// 沒有 epoch（第一次啟用，或舊版新建了記錄）
        case create(String)
        /// AppConfig.generation 比 extSyncState.generation 大 → 換世代
        case rotate(from: String, to: String, reason: RotateReason)
    }
    static func decideEpoch(
        current: String?,
        recordHasDataJSON: Bool,
        extSyncState: ExtSyncState?,
        configGeneration: Int64?,
        newEpoch: @Sendable () -> String = { UUID().uuidString }
    ) -> EpochDecision
}

/// §2.3 `extSyncState`：全家共同依據的雙向狀態與世代。
struct ExtSyncState: Codable, Sendable, Equatable {
    var on: Bool
    var generation: Int64
    var decidedAt: Date
}

/// §2.3 `extAppliedStarEvents`：16 B UUID ＋ 4 B「建立者第一次看到的日子」（自 2026-01-01 起的天數，
/// UInt32 little-endian），**依 id 排序**打包。
struct AppliedStarEventSet: Sendable, Equatable {
    static let epochDay = DateComponents(year: 2026, month: 1, day: 1)
    static let entryBytes = 20
    static let capacity = 8_000                 // §2.3：到上限時停止接受新事件，不修剪窗口內的 id

    private(set) var entries: [UUID: UInt32]    // id → firstSeenDay

    static func unpack(_ data: Data?) -> AppliedStarEventSet     // 長度不是 20 的倍數 → 空集合＋issue
    func packed() -> Data
    func contains(_ id: UUID) -> Bool
    /// 只新增，不移除（I1 單調）。已存在的 id 不更新 firstSeenDay。
    mutating func insert(_ id: UUID, firstSeenDay: UInt32)
    /// 修剪超過 retentionDays 的 id。retentionDays 預設 120，§2.3 縮減時傳 90。
    mutating func prune(today: UInt32, retentionDays: UInt32)
    /// 目前的接受窗口＝保留期 − 30（I3 的安全邊界，兩者一起縮）。
    static func acceptanceWindowDays(retentionDays: UInt32) -> UInt32
    var isAtCapacity: Bool { entries.count >= Self.capacity }
}

/// §2.3 `extDecidedStarEvents`：16 B UUID ＋ 1 B decision ＋ 4 B 決定日＝21 B。
struct DecidedStarEventSet: Sendable, Equatable {
    enum Decision: UInt8, Sendable { case applied = 1, skipped = 2 }
    static let entryBytes = 21
    private(set) var entries: [UUID: (decision: Decision, day: UInt32)]
    static func unpack(_ data: Data?) -> DecidedStarEventSet
    func packed() -> Data
    mutating func record(_ id: UUID, _ decision: Decision, day: UInt32)
    mutating func prune(today: UInt32, retentionDays: UInt32)
}

/// §2.3 `extDailyBonus`：`{childId: {yyyyMMdd: {amount, opId}}}`，只留最近 7 天。JSON。
struct DailyBonusRegister: Codable, Sendable, Equatable {
    struct Slot: Codable, Sendable, Equatable { var amount: Int; var opId: UUID }
    var byChild: [UUID: [String: Slot]]
    mutating func prune(today: Date, keepingDays: Int = 7)
}

/// §2.3 `extRosterJSON`。PR3 只做編解碼，狀態機在 PR6a 的 FamilyRoster。
struct FamilyRosterPayload: Codable, Sendable, Equatable {
    var v: Int                     // ＝1
    var members: [Member]
    struct Member: Codable, Sendable, Equatable {
        var memberId: String
        var recordName: String
        var label: String?
        var status: String         // pending / active / removed
        var firstSeenAt: Date
        var decidedAt: Date?
        var absorbedTag: String?
        var lastMergedAt: Date?
    }
}

/// §2.3 `extDeletionLogJSON`（30 天、上限 200 筆）與 `extHeldTombstonesJSON`（§5.4）。
struct DeletionLogEntry: Codable, Sendable, Equatable { … }
struct HeldTombstone: Codable, Sendable, Equatable { … }

/// §2.3 `extStarsWritten`：`{childId: [currentStars, totalStarsEarned, starsUpdatedAt]}`。
struct StarsWrittenEntry: Codable, Sendable, Equatable {
    var currentStars: Int
    var totalStarsEarned: Int
    var starsUpdatedAt: Date
}
```

**保留規則（PR3 必須寫成測試）：**
`encodedFields()` 只產生 `Key.all` 裡的 key；`saveFamilyRecord` 只覆寫傳進去的 key；
所以伺服器上任何 `Key.all` 以外的欄位都不會被動到。加上 §2.2 的「沿用伺服器記錄物件」，
未知欄位在條件寫入後仍然存在。

### 5.2 `AppConfigSwitch`

```swift
/// §7 的遠端開關。純邏輯與快取分開：驗證與 effectiveOn 是純函式，讀取與快取是 @MainActor。
enum AppConfigSwitch {

    /// App 內寫死的 Austin userRecordName（§7.2 第 2 層；Development 與 Production 相同，附錄 B 第 6 件）。
    static let trustedOwnerRecordName = "_1095e3d78c9d7b880c11aa725ed5f173"
    static let recordName = "appconfig-v1"
    /// §7.3：快取 ≤ 1 小時才算「新鮮」。
    static let freshness: TimeInterval = 3600

    // MARK: 第 2、3 層驗證（純函式）
    enum Verdict: Sendable, Equatable {
        /// 驗證通過，可以用來開也可以用來關。
        case trusted
        /// creator／lastModifier 不是 Austin → **當作這筆記錄不存在**（不能開，也不能關），記診斷。
        case impostor(reason: String)
        /// creator 是 `__defaultOwner__` 但拿不到這台的 userRecordName → fail-closed，當作關閉。
        case unverifiable
    }

    /// `creator` / `lastModifier` 傳**未解析**的值；`__defaultOwner__` 在這裡用
    /// `AppleIDRelation.resolvedName(_:currentUserName:)` 解析（和 pinCreator 同一套）。
    static func verify(
        creator: String?,
        lastModifier: String?,
        currentUserRecordName: String?,
        trustedOwner: String = trustedOwnerRecordName
    ) -> Verdict

    // MARK: effectiveOn（純函式，§7.3）
    /// - `extSyncState`：family-<code> 上的值，**全家共同依據**。
    /// - `verifiedConfig`：驗證通過的 AppConfig；`isFresh`＝快取在 1 小時內。
    /// - `lastKnownMinBuild`：上一次驗證通過的 minBuild（可以過期）。從來沒讀成功過 → nil。
    /// - `debugOverride`：本機除錯覆寫（§7.3 最後一列），只在通過 §5.3 的閘門時才有值。
    static func effectiveOn(
        extSyncState: ExtSyncState?,
        verifiedConfig: AppConfigDTO?,
        isFresh: Bool,
        lastKnownMinBuild: Int64?,
        thisBuild: Int64,
        debugOverride: Bool?
    ) -> Bool
}
```

**`effectiveOn` 的判斷順序（規格 §7.3 逐條對應）：**

```
1. debugOverride 有值            → 直接回它（限 §5.3 閘門通過）
2. verifiedConfig?.memberSyncEnabled == false && isFresh
                                 → false（kill switch，任何一台讀到就立刻關，不等建立者）
3. extSyncState?.on != true      → false（成員不因自己讀到 AppConfig=1 就自行開啟）
4. thisBuild < (verifiedConfig?.minBuild ?? lastKnownMinBuild ?? 0)
                                 → false
5. 其餘                          → true
```

第 4 條的 `?? 0`：從來沒讀成功過 AppConfig 時不做 minBuild 檢查。理由是
`extSyncState.on == true` 只可能由一台「AppConfig 讀取新鮮且驗證通過」的建立者寫出來，
所以此時開啟至少經過一次完整驗證；再加上 kill switch 的即時性，這個放寬不會讓有 bug 的
build 失控。**這是一個判讀，要在 PR 說明裡標出來讓 Austin 確認。**

```swift
/// 快取（§2.6 `AppConfigCache`，UserDefaults）。
struct AppConfigCache: Codable, Sendable, Equatable {
    var config: AppConfigDTO?
    var verdict: String            // trusted / impostor / unverifiable
    var fetchedAt: Date
    /// 最後一次驗證通過的 minBuild／generation，**過期也留著**（effectiveOn 第 4 條用）。
    var lastKnownMinBuild: Int64?
    var lastKnownGeneration: Int64?

    func isFresh(now: Date = .now, freshness: TimeInterval = AppConfigSwitch.freshness) -> Bool
}

@MainActor
final class AppConfigReader {
    init(gateway: FamilyCloudGateway, defaults: UserDefaults = .standard)
    /// §7.3 讀取時機：冷啟動；回前景時快取超過 1 小時；同步開始前快取超過 1 小時。
    /// 讀取失敗（離線）→ 不動快取、回目前快取值（可能已過期）。
    /// unknownItem（記錄根本不存在）→ 視為「沒有可信的開關」，快取成 unverifiable，**不當成關閉的證據**
    ///   （不能拿來關，也不能拿來開；effectiveOn 因為 extSyncState 為 nil 而自然是 false）。
    func refreshIfStale(now: Date = .now) async
    var cached: AppConfigCache? { get }
}
```

### 5.3 本機除錯覆寫的閘門（§7.3 最後一列）

```swift
enum DebugSwitchOverride {
    /// 允許名單：Austin 與測試帳號的 userRecordName。
    static let allowedRecordNames: Set<String> = ["_1095e3d78c9d7b880c11aa725ed5f173", …]

    /// 純函式：環境與帳號都要過。TestFlight 與 App Store 共用同一個 Release 執行檔，
    /// 所以**只能在執行期判斷**，不能用 `#if DEBUG`。
    static func isAvailable(environment: AppStore.Environment?, userRecordName: String?) -> Bool {
        guard let environment, environment == .sandbox || environment == .xcode else { return false }
        guard let userRecordName, allowedRecordNames.contains(userRecordName) else { return false }
        return true
    }

    /// `AppTransaction.shared` 的 environment。
    /// **只在使用者要打開設定頁隱藏選單的那一刻才呼叫**，不在同步路徑上呼叫。
    /// 失敗（沒登入 App Store、Xcode 沒設 StoreKit configuration、網路不通）→ nil → 選單不顯示。
    static func currentEnvironment() async -> AppStore.Environment?
}
```

> **風險：** `AppTransaction.shared` 在沒有 App Store 交易紀錄的裝置上會丟錯，
> 在 Xcode 直接跑、又沒設定 StoreKit configuration 檔時也可能丟錯或跳登入框。
> 所以它絕對不能在 `performSync` 路徑上被呼叫，也不能讓它的失敗影響 `effectiveOn`
> （失敗＝沒有 override＝走遠端開關）。

### 5.4 PR3 刻意不做的事：ext* 的寫入鉤子

§7.3 最後一行寫「不論 effectiveOn，1.17 寫入 family-<code> 時**只要記錄上有 extEpoch**，
一律維護 extDataHash 與 extStarsWritten」。

這個條件在 PR3 階段**永遠不成立**：extEpoch 只可能由 1.17 建立者在開關打開時建立（§7.3），
而 PR3 沒有任何路徑會建立它。所以：

- PR3 **只做讀取方向**：`FamilyRecordExtras.decode(from:)` 在 performSync 讀到記錄後解碼，
  結果只拿來算 `effectiveOn` 與寫診斷 log，**不改任何行為、不寫回任何欄位**。
- 寫入鉤子（`extras.encodedFields()` 併進 #15 的 fields）留到 PR6a，屆時 guard 是
  `if extras.epoch != nil { fields.merge(extras.encodedFields()) }`。

這樣「開關關閉時，寫入序列和 1.16 完全一樣（四個 key，一次 save）」是**結構上保證**的，
不是靠條件判斷保證的。代價是 §12 第 3 列的驗收標準「ext* 的單元測試」只驗到編解碼層，
不驗到端到端寫入——這正是 §11.1 寫的「只驗本機編解碼」。

### 5.6 實作時和 §5.1–5.5 的差異（已實作，逐條說明理由）

| # | 設計文件寫的 | 實作 | 理由 |
|---|---|---|---|
| 1 | `EpochDecision.create(String)` | `create(String, reason: CreateReason)`，`CreateReason` 是 `.firstActivation` / `.extrasLostToLegacyRebuild` | §4.6 第 1 條的兩種情況（第一次啟用 vs 舊版重建記錄）在 UI 上要講不同的話，而 `recordHasDataJSON` 是唯一能分辨的線索；不帶 reason 的話這個參數就沒有用途。另外補一個純函式 `extrasLostToLegacyRebuild(current:recordHasDataJSON:)` |
| 2 | `DecidedStarEventSet.entries: [UUID: (decision, day)]` | 值改成 `struct Entry`（同樣兩個欄位） | 帶 tuple 值的 Dictionary 不是 `Equatable`，整個型別就沒辦法 `Equatable`，測試沒得比 |
| 3 | `AppliedStarEventSet.unpack` 同時回報 issue | `unpack` 維持只回集合，另加 `isWellFormed(_:)` | 「絕不丟錯」與「要記 issue」兩件事分開，`decode` 自己組 issue 清單 |
| 4 | `AppConfigCache` 用快照用的 JSON 編碼 | 用預設日期策略的 `JSONEncoder()`／`JSONDecoder()` | 快照用的 ISO8601 會把時間截到秒，`fetchedAt` 存回來就不等於原值。這是純本機快取，不跨裝置 |
| 5 | `AppConfigReader` 在冷啟動／回前景／同步前重讀 | **PR3 沒有任何呼叫端** | 同步路徑上多一次 `fetchAppConfig` 就會改掉「讀標記 → 讀家庭 → 條件寫入」這個序列，違反本 PR 的鐵則。接線留給開關真的有用途的那個 PR |
| 6 | `performSync` 算出 route 寫診斷 log | 照做，但**不在同步路徑上問 Apple ID**（`me` 傳 nil），而且只讀本機快取 | 每多一個 `await` 就多一段 `@MainActor` 重入窗口（F15）。代價是開關真的打開時這一行會記成 `waiting-for-identity` |
| 7 | 覆寫值只講閘門 | 另加 `DebugSwitchOverride.stored(userRecordName:in:)` / `setStored(_:in:)` | 覆寫值要有地方放；讀取端再檢查一次允許名單，換 Apple ID 之後舊值自動失效 |

**`verify` 的兩個判讀（PR 說明要讓 Austin 確認）：**
- 建立者欄位缺或為空 → `.impostor`（當作這筆記錄不存在）。
- 最後修改者欄位缺、或解析不出實名 → `.unverifiable`（fail-closed）。
  兩者的效果一樣（`verifiedConfig` 為 nil，既不能開也不能關），差別只在診斷字串。

---

### 5.5 `FamilySyncRoute`（角色分流）

```swift
/// §2.2 的決策表，純函式。
enum FamilySyncRoute: Sendable, Equatable {
    /// 1.16 行為：讀 family-<code>、合併、條件寫回，被拒就顯示 3d55e5b 的中性說明。
    case legacy
    case creator
    case member
    /// 釘選的建立者與記錄目前的建立者不一致 → 停止雙向，設定頁顯示診斷。
    case haltedPinMismatch
    /// 拿不到自己的 userRecordName → 這一輪什麼都不寫。
    case waitingForIdentity
    /// 還沒釘住建立者 → 先讀一次 family-<code> 由 pinCreator 釘住，這一輪不寫成員記錄。
    case waitingForPin

    /// `recordCreatorResolved`：family-<code> 的 creatorUserRecordName **解析後**的值
    /// （`__defaultOwner__` 已經換成這台的實名）。
    static func decide(
        effectiveOn: Bool,
        pinnedCreator: String?,
        recordCreatorResolved: String?,
        me: String?
    ) -> FamilySyncRoute {
        guard effectiveOn else { return .legacy }      // ← 這一行是整個 PR 的鐵則
        guard let me else { return .waitingForIdentity }
        guard let pinnedCreator else { return .waitingForPin }
        let iAmPinned = (pinnedCreator == me)
        let iAmRecordCreator = (recordCreatorResolved == me)
        switch (iAmPinned, iAmRecordCreator) {
        case (true, true):   return .creator
        case (false, false): return .member
        default:             return .haltedPinMismatch
        }
    }
}
```

**PR3 的接線方式：** `performSync` 算出 `route`，只用來寫診斷 log，**不分流**。
單元測試（`FamilySyncRouteTests`）用窮舉驗
`effectiveOn == false ⇒ decide(...) == .legacy`（`pinnedCreator` × `recordCreator` × `me`
各取 {nil, 自己, 別人} 共 27 組），這就是「開關關閉時完全不走新路徑」的機器可驗證證明。

---

## 6. PR3 的測試清單

### 6.1 新增

| 檔案 | 內容 |
|---|---|
| `FamilySyncRouteTests` | 27 組窮舉：`effectiveOn == false` 一律 `.legacy`；開啟時四種組合＋兩種 waiting；同 Apple ID 第二台（`familyRole == member` 但 pinned == 自己）走 `.creator` |
| `AppConfigSwitchTests` | §11.1 那一列全部：`__defaultOwner__` ＋這台是 Austin → 通過；`__defaultOwner__` ＋拿不到 userRecordName → `unverifiable` → 關閉；冒名 → `impostor` → 當作不存在（**不能拿來關**，要有一個測試專門驗這點）；minBuild；kill switch 立即關閉；成員不因 AppConfig=1 自行開啟；`DebugSwitchOverride.isAvailable` 的真值表（environment × 允許名單） |
| `FamilyRecordExtrasTests` | 每個欄位 round-trip；`AppliedStarEventSet` 打包長度＝20n、排序穩定、`prune` 的 120/90 天與「接受窗口＝保留期−30」；上限 8000 時 `isAtCapacity`；`DecidedStarEventSet` 21 B；壞掉的欄位只影響自己（decode 不丟錯、其他欄位照常）；`hash(ofDataJSON:)` 對已知向量；`wasLastWrittenByLegacyApp` 在沒有 epoch 時恆為 false；`decideEpoch` 的 keep/create/rotate |
| `FamilyCloudGatewayTests` | **保留測試**：save 只覆寫傳入的 key，伺服器上的 `extFoo` 仍在；`base: nil` 會新建；`base` 的 token 過期 → `serverRecordChanged` 並帶回較新版本；`effectiveCode` 拆 partialFailure；`FamilyCloudError.message` 等於原始錯誤的 `localizedDescription` |
| `CloudKitSyncServiceBehaviourTests`（新，用 Fake） | §12 第 3 列的「第一批行為測試」：<br>① 開關關閉時 `performSync` 的呼叫序列＝`fetchFamilyRecord` → `saveFamilyRecord`，而且 `savedFields` 的 key 集合剛好是那四個；<br>② `serverRecordChanged` 兩次後成功，第三次丟出（`maxConflictRetries == 2`）；<br>③ `permissionFailure` ＋ `relation == .differentFromCreator` → `memberUploadNotAllowed == true`、`syncError == nil`；<br>④ `unknownItem` → 走 `mayCreateFamilyRecord`；<br>⑤ 網路錯誤 → `syncError` 的字串含 Fake 給的 message；<br>⑥ `delay` 注入下的 `@MainActor` 重入（F15）：await 期間改掉 `familyCode`，確認不寫入 |

### 6.2 既有測試的相依情況

#### (a) 純函式測試——完全不受影響

`FamilyUploadStatusTests`（除了 `effectiveCode` 那一支，見下）、`FamilyMembershipTests` 的
純函式部分、`MergeSemanticsTests`／`SnapshotMergeTests` 的合併語意、`TravelShareSafetyTests`
的旅行部分、`StreakExpiryTests` 等。這些完全不碰 `CloudKitSyncService` 的實例。

#### (b) 直接呼叫 `CloudKitSyncService` 靜態成員——**必須維持簽名**

| 測試 | 依賴 | 對策 |
|---|---|---|
| `FamilyUploadStatusTests.swift:55,59,60` | `CloudKitSyncService.effectiveCode(_:)` 收 `CKError` 回 `CKError.Code` | 簽名一字不改，只加 `nonisolated`（#54） |
| `MergeSemanticsTests.swift:654-662` | `CloudKitSyncService.mayStillMerge(family:code:defaults:)` | 完全不動 |
| `FamilyMembershipTests.swift:415` | `CloudKitSyncService.SyncError.familyDeleted`（typealias） | 完全不動 |
| `FamilyMembershipTests.swift:414-424` | `FamilyJoinFailure(_:)` 對 `FamilySyncError`／`DecodingError`／`CKError`／`URLError` 的分類對照表 | **`CKError` 那條路徑不可以刪**（§4.5）。新增的 `FamilyCloudError` 分支是加在它後面，這 11 個斷言原封不動仍然要綠 |

#### (c) 原始碼文字比對測試——**這是這個 PR 的主要維護成本**

四個檔案共 **8 支測試** 會讀 `CloudKitSyncService.swift` 的原始碼做字面比對。
它們的共同機制是：

```swift
private func source(_ relativePath: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    …String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
}
private func section(from marker: String, in text: String) throws -> String {
    // marker 之後，到下一個同層宣告之前
    let ends = ["\n    private func ", "\n    static func ", "\n    func ", "\n    private enum ",
                "\n    private var ", "\n    @MainActor\n", "\n    // MARK: ", "\n    #if DEBUG\n"]
    …
}
```

也就是說：**檔案路徑不能改、被斷言的字面值（含換行與縮排）不能改、
被斷言的語句之間的先後順序不能改，而且不能在「marker 與被斷言的字面值之間」插入
`private func` / `static func` / `func` / `private enum` / `private var` / `// MARK: ` 這些區段結束符號。**

| # | 測試 | 斷言 | PR3 影響 |
|---|---|---|---|
| 1 | `SyncSafetyReviewTests.testNothingTellsAClearedDeviceToTurnOnMirroring`（:138） | `syncPausedMessage` 區段含 `FamilySyncGate.publicSyncConsented()`；`remoteDeletionCheck(code:` 區段含 `guard FamilySyncGate.publicSyncConsented() else { return .notChecked }` | **不受影響**（不碰這兩處） |
| 2 | `SyncSafetyReviewTests.testCancelNeverDeletesLocalDataOnItsOwn`（:381） | `cancelWholeFamilyDeletion(` 區段含 `WholeFamilyDeletionCancelResult.forMissingFamilyRecord(` | **不受影響**（只換 fetch／delete 的呼叫，那一行不動） |
| 3 | `SyncSafetyReviewTests.testRepairRebuildsBeforeDeletingTheTombstone`（:388） | ① `mode: .creatorRestore` 在 `publicDB.deleteRecord(withID: tombstoneID)` **之前**；② 該區段裡 `deleteRecord(` 只出現 **1 次**；③ `performRemoteDeletionCheck(` 區段含 `RemoteDeletionCheck.evaluate(` | **會紅。** ① 的字面值要改成 `gateway.deleteRecord(name: tombstoneName)`；② 新寫法剛好也是 1 次，但要確保沒有第二個 `deleteRecord(`；③ 不受影響 |
| 4 | `FamilyMembershipTests.testEveryRemoteDeletionCheckUsesTheVerifiedStatus`（:732） | `sync` 不含 `isRemotelyDeleted(code`；含三段多行字面值（`fetchSnapshot` 的兩行、`performSync` 的兩行、`mayCreateFamilyRecord` 的 guard） | **不受影響**，前提是 #10／#23／#27 那三處一字不改（已列為硬限制） |
| 5 | `FamilyMembershipTests.testMarkerIsOnlyWrittenAfterThePermissionPreCheck`（:749） | `markRemoteAsDeleted(` 之後要出現 `try await saveOverwriting(tombstone)`，而且 `FamilyDeletionPolicy.cloudPermission(`、`case .notPermitted:\n            return .notPermitted`、`pinnedCreator: FamilyCreatorPin.pinned(code: code)` 都在它之前；另含 `rollbackTombstone(tombstoneID, wroteTombstone: wroteTombstone, dataID: dataID)` | **會紅。** `saveOverwriting(tombstone)` 這個呼叫消失（#29、#56）。字面值要改成新的呼叫，三個「在它之前」的斷言照舊成立。`rollbackTombstone(...)` 的呼叫字面值刻意維持（#34） |
| 6 | `FamilyLifecycleTests.testFamilySyncAndTravelEngineHonorTheGate`（:466） | `sync(family:`／`syncAndWait(`／`performSync(` 三個區段各含 `FamilySyncGate.allows(code: code)`；`remoteDeletionCheck(code:` 與 `performRemoteDeletionCheck(` 的兩個 guard | **不受影響**，前提是不要在 `performSync(` 的開頭到 `FamilySyncGate.allows` 之間插入任何區段結束符號（#24、#38、#39） |
| 7 | `FamilyLifecycleTests.testRecordRecreationIsGuardedByThePinAndAFreshTombstoneCheck`（:479） | `mayCreateFamilyRecord(` 區段含 `FamilyCreatorPin.pinned(code: code)` 與 `performRemoteDeletionCheck(code: code).status == .none`；`repairForeignDeletion(` 區段含 `if writers.contains(pinned) { return .deletedByCreator }`、`me == pinned`，且**不含 `"wipe"`** | **不受影響**，前提是 #43／#45／#48 的三個硬限制。特別注意 `"wipe"`：gateway 方法刻意命名為 `deletePrivateMirrorZone` 而不是 `wipePrivateZone`，就是為了這一條 |
| 8 | `MergeSemanticsTests.testWiring`（:719） | `sync` 含 `guard Self.mayStillMerge(family: family, code: code) else { return false }`，且在 `try SnapshotMergeService.mergeRemote(remote, into: family, context: context)` **之前** | **不受影響**（#13 已列為硬限制） |

**結論：8 支裡有 2 支（#3、#5）一定要改，而且只改字面值、不改斷言的語意。**
規格 §11.1 的要求是「行為等價，而且文字斷言的語意照舊，每一處修改都在 PR 說明中列出」——
這兩處的修改內容如下，直接抄進 PR 說明：

```
SyncSafetyReviewTests.swift:392
- let delete = try XCTUnwrap(repair.range(of: "publicDB.deleteRecord(withID: tombstoneID)"))
+ let delete = try XCTUnwrap(repair.range(of: "gateway.deleteRecord(name: tombstoneName)"))
  斷言語意不變：刪除標記仍然發生在 `mode: .creatorRestore` 重建之後，
  而且 repairForeignDeletion 裡仍然只有 1 次刪除呼叫。

FamilyMembershipTests.swift:755
- let save = try XCTUnwrap(rest.range(of: "try await saveOverwriting(tombstone)"))
+ let save = try XCTUnwrap(rest.range(of: "try await saveOverwritingTombstone("))
  斷言語意不變：權限預檢（FamilyDeletionPolicy.cloudPermission／
  case .notPermitted／pinnedCreator）仍然全部在寫出標記之前。
```

#### (d) 需要新增的「不再直接碰 CloudKit」守門測試

既然這個 PR 的目的就是把 CloudKit 關進 gateway，建議順手加一支同風格的原始碼比對測試，
讓之後的人不會不小心把 `publicDB` 加回來：

```swift
func testFamilySyncOnlyTouchesCloudKitThroughTheGateway() throws {
    let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
    for forbidden in ["publicDB", "CKContainer(", "CKRecord(", "CKRecord.ID("] {
        XCTAssertFalse(sync.contains(forbidden), forbidden)
    }
    // effectiveCode 是刻意保留的唯一 CKError 介面（FamilyUploadStatusTests 直接測它）。
    // 它自己就佔 3 次：簽名的 `_ error: CKError`、`-> CKError.Code`，
    // 以及函式內拆 partialFailure 的 `as? CKError`。數字寫 2 會紅（實測過）。
    XCTAssertEqual(sync.components(separatedBy: "CKError").count - 1, 3)
}
```

---

## 7. 風險清單

### 7.1 最容易把 1.16 行為弄壞的三個地方

**第一名：條件寫入沒有沿用「從伺服器讀回來的那一個 CKRecord」。**
1.16 的欄位保留行為（§2.7 的全部論證）建立在
`let record = serverRecord ?? CKRecord(...)`（HEAD:348）——送上去的是伺服器回來的原件。
只要 gateway 改成「用 DTO 重建 CKRecord 再存」，所有這一版不認得的欄位都會在條件寫入時
被清掉。**這件事不會讓任何單元測試變紅**，也不會在模擬器上看出來，要到 CloudKit Console
或真機混版本才會發現，而且發現時 ext* 已經掉了。
連帶的第二個陷阱是 `isNewRecord`（HEAD:347）：它現在等價於「這一輪有沒有讀到記錄」，
而它決定要不要 `FamilyCreatorPin.pinIfAbsent`（HEAD:358-363）。如果改用別的來源判斷
（例如 gateway 回傳的「我剛剛新建了一筆」），釘選時機就會錯位，直接影響 9/19 事故的防線。
→ **對策**：§2.2 的 token＋快取設計；快取 miss 時丟 `serverRecordChanged` 而不是靜默重建；
Fake gateway 的 save 一定要實作成「只疊加 fields」，並且加一支
`testSaveKeepsUnknownServerFields`。

**第二名：CKError 語意被攤平。**
`CloudKitSyncService` 目前的 CKError 判斷分兩套，**5 處用原始 `ckError.code`**
（HEAD:293 unknownItem、365 serverRecordChanged、388 serverRejectedRequest、
828 zoneNotFound、844 serverRecordChanged），**14 處用 `Self.effectiveCode(ckError)`**
（HEAD:493、504、507、532、541、566、579、589、622、696、721、723、757、784）。
兩者在 partialFailure 包裹的情況下答案不同。任何一處對應錯：
- HEAD:293 判錯 → `mayCreateFamilyRecord` 不執行 → 新家庭第一次上傳失敗，或反過來讓家庭
  以錯誤的 Apple ID 復活（就是 9/19 事故的形狀）；
- HEAD:784 判錯 → 成員寫回被拒又變回紅字，把 3d55e5b 剛修好的東西打回去；
- HEAD:504 判錯 → 刪除整個家庭時把「已經不在」當成失敗，觸發不必要的 tombstone 回滾。
還有文案：`syncError` 有**六處**直接吃 `error.localizedDescription`（HEAD:392、465、497、515、
518、831）。gateway 若把 CKError 換成語意化 enum，這些字串就全變了。
**第四個受影響的地方在另一個檔案**：`FamilyJoinFailure.init(_:)`
（`FamilyMembership.swift:652`）用 `error as? CKError` 把加入家庭的失敗分類成
「找不到此家庭代碼／服務尚未就緒／未登入／連線失敗」。`fetchSnapshot` 改走 gateway 之後
丟出來的是 `FamilyCloudError`，這個 `as? CKError` 就永遠不成立，
**所有加入失敗都會退化成「連線失敗」**，而且編譯不會報錯、既有測試（只餵 `CKError`）也不會紅。
處理方式見 §4.5。
→ **對策**：`FamilyCloudError` 同時帶 `code`、`effectiveCode` 與原始 `message`；
逐處對照表（§4.2、§4.3 的 #9／#21／#32／#33／#52）；
`effectiveCode` 靜態函式保持不動，gateway 內部直接呼叫它，兩邊用同一份邏輯。

**第三名：`CKContainer` 的建立時機。**
HEAD:77-85 的註解白紙黑字記著：沒有 iCloud 帳號的 iOS 26 模擬器上
`CKContainer(identifier:)` 會在 **init 就 trap-assert，Swift catch 接不住**，所以
`container` 與 `publicDB` 是 lazy。`CloudKitSyncService.shared` 是 `static let`，
App 啟動就會建。如果把 gateway 寫成 `init(container: CKContainer)`、或在
`CloudKitFamilyCloudGateway.init` 裡就建 container，**沒登入 iCloud 的裝置會開機即 crash**，
而且模擬器上很可能重現不了（要看是哪一版模擬器）。
→ **對策**：gateway 的 container 在 actor 內 `lazy`；`CloudKitFamilyCloudGateway()`
的 init 只設空狀態；所有入口維持既有的 `Self.isICloudSignedIn` 守門（HEAD:178、232、
449、561、616、681、792、821）；加一支測試：`CloudKitFamilyCloudGateway()` 建出來之後
不呼叫任何方法，不應該有任何 CloudKit 動作（可用「init 不會 trap」＋人工在無帳號模擬器跑一次驗證）。

### 7.2 其他風險

| 風險 | 說明 | 對策 |
|---|---|---|
| `currentUserRecordName` 快取變陳舊 | §12 要求做快取。目前每次都問 CloudKit；快取後換 Apple ID 而沒收到 `CKAccountChanged`，`FamilyCreatorPin` 的比對會用舊帳號判斷，影響刪除權限預檢（HEAD:468）與 `mayCreateFamilyRecord`（HEAD:664） | 只快取成功的非 nil 值；訂閱 `CKAccountChanged` 清快取；`isICloudSignedIn` 為 false 時**不回快取值**，直接回 nil；快取只存在記憶體，不落地 |
| gateway 是 actor 帶來新的 await 跳點 | 每個原本就是 `await` 的呼叫點現在多一次 actor hop，`@MainActor` 的重入窗口變長（F15） | 既有的 race guard（HEAD:325、345、381）都保留；新增一支用 Fake `delay` 注入的重入測試 |
| `saveOverwriting` 搬進 gateway 時弄丟語意 | 現在的行為是：conflict 時把**本機 record 的 allKeys** 疊到伺服器版本再存（HEAD:844-850）。這對 tombstone 是對的（就是要覆寫），但如果誤用在 family-<code> 就會清掉 ext* | gateway 只暴露 `saveOverwritingFamilyRecord`，註解寫明「只給刪除標記」；加一支測試確認 `performSync` 從不呼叫它 |
| `wipePrivateZone` 自己建第二個 `CKContainer`（HEAD:822-823） | 不改就等於 gateway 沒封住，而且測試仍然碰得到真 CloudKit | 改成 `gateway.deletePrivateMirrorZone()`（#55）；方法名避開 `wipe` 以免踩 §6.2(c) 第 7 條 |
| `AppTransaction.shared` 的副作用 | 可能丟錯、可能跳 App Store 登入框 | 只在開啟隱藏選單那一刻呼叫；失敗→選單不顯示；絕不在同步路徑上呼叫 |
| `effectiveOn` 第 4 條的 `?? 0` | 從沒讀成功過 AppConfig 時不檢查 minBuild | 已在 §5.2 標記為判讀，PR 說明要讓 Austin 確認 |
| Production schema 還沒有 AppConfig 型別 | `fetchAppConfig` 會拿到 `serverRejectedRequest`（schema 未部署）而不是 `unknownItem` | 兩種都視為「沒有可信的開關」→ `unverifiable`，不當成關閉的證據；記診斷。PR3 就要有這個測試 |
| 測試在 CI 上讀不到原始碼 | `source(_:)` 在讀不到檔案時是 `throw XCTSkip`，不是失敗 | 已知行為，不改；但 PR 說明要註明本機跑過、確認這 8 支是真的執行了（不是被 skip 掉） |

---

## 8. 建議的提交順序（每一步都能單獨編譯＋測試綠燈）

1. `FamilyCloudTypes.swift` ＋ `FamilyCloudGateway.swift`（協定與正式實作），**還沒有人用**。
2. `FakeFamilyCloudGateway.swift` ＋ `FamilyCloudGatewayTests`（含保留測試、條件寫入測試）。
3. `CloudKitSyncService` 改用注入：§4 的 56 處，**一次做完**（分次做會出現一半 publicDB 一半 gateway 的中間狀態，更難審）。同一個 commit 改 §4.5 的 `FamilyMembership.swift`（漏了不會編譯錯，但加入家庭的文案會全退化成「連線失敗」）與 §6.2(c) 的 2 支測試字面值。
4. 新增 `CloudKitSyncServiceBehaviourTests`（用 Fake 的第一批行為測試）。
5. `FamilyRecordExtras.swift` ＋ 測試（純編解碼，沒有呼叫端）。
6. `AppConfigSwitch.swift` ＋ `FamilySyncRoute.swift` ＋ 測試；`performSync` 只加「算出 route 與 effectiveOn 並寫診斷 log」。
7. 新增 §6.2(d) 的守門測試。

**每一步之後都要跑：**

```bash
# 先裝 app（模擬器 UDID 用 xcrun simctl list devices 查，機器上有兩台同名 iPhone 17 Pro）
xcrun simctl privacy <UDID> grant microphone com.austinweng.KidHabitTracker
xcrun simctl privacy <UDID> grant kTCCServiceSpeechRecognition com.austinweng.KidHabitTracker
xcrun simctl privacy <UDID> grant microphone com.austinweng.KidHabitTrackerTests
xcrun simctl privacy <UDID> grant kTCCServiceSpeechRecognition com.austinweng.KidHabitTrackerTests

xcodegen generate
xcodebuild test -scheme KidHabitTracker -destination "id=<UDID>"
```

destination 一律用 UDID，不要用 name（同名裝置會有歧義）。
