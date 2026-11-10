import CloudKit
import SwiftData
import UIKit
import Observation
import Security
import StoreKit

/// Minimal decode used to detect snapshots from newer app versions before
/// attempting (and mis-attributing) a full decode failure.
/// 1.13 (#7)：升為 file-scope，雲端同步、加入代碼與檔案匯入三個入口共用
/// 同一道版本閘門——synthesized Codable 會把不認識的欄位靜默丟掉，v5 匯出檔
/// 用 v4 解會「成功」，再以 v4 格式合併回去就把新欄位弄丟了。
struct SnapshotVersionProbe: Codable {
    let version: Int

    /// 解得出版本欄位的 snapshot 版本；不是 JSON／沒有 version 時為 nil
    /// （交給完整解碼去報格式錯誤，閘門不擋）。
    static func version(of data: Data) -> Int? {
        (try? JSONDecoder.snapshotDecoder.decode(SnapshotVersionProbe.self, from: data))?.version
    }

    /// 由比本 App 更新的版本寫出 → 不能讀也不能覆寫，要請使用者更新 App。
    static func isFromNewerApp(_ data: Data) -> Bool {
        guard let version = version(of: data) else { return false }
        return version > FamilySnapshotData.currentVersion
    }
}

/// Synchronises family state across different Apple-ID accounts via the
/// CloudKit **public** database.  Each family is identified by a short code
/// (10 characters for families created on 1.8+, 6 for older ones — both stay
/// valid); records are stored as `FamilySync` records with id `"family-{code}"`.
///
/// v4 protocol (1.8): every sync is **read-merge-write** —
///   1. fetch the remote snapshot,
///   2. merge it into the local store (SnapshotMergeService; silent, no
///      alert, no logout),
///   3. upload the merged result with a *conditional* save (server change
///      tag). On `serverRecordChanged` the fresher server copy is fetched,
///      re-merged and re-saved (bounded retries) — no more blind overwrite.
/// Stale-clobber problems of the 1.7 last-writer-wins protocol disappear as
/// soon as all family devices run 1.8+. A remaining 1.7 device still
/// overwrites blindly (shipped behaviour we can't change).
///
/// 1.17.4（第 3 項 3b）把「下一輪 1.8 裝置會還原」改寫成實際的範圍：
/// * **公開記錄（family-<code> 的 dataJSON）會還原**：同一輪先把舊版的 v3 合併進本機、再從本機匯出發布；
///   v3 沒有時鐘，合併時本機勝，刪除標記、範圍內的任務實例（30 天）與兌換（90 天）都回到 canonical。
///   星星不自動改回（基準就是舊版寫的值），建立者路線由 §4.7 卡讓家長決定。前提是這台的本機資料還完整。
/// * **同一個 Apple ID 上的 ≤1.7 按了「收到同步資料」的［套用］不會還原**：它在本機做的刪除經私有庫鏡射直接進
///   這台的 store——30 天以前的實例、90 天以前的兌換、已退役的範本與獎勵、等家長決定（parked）與「只在這台」的
///   小孩（含日記）兩邊都沒了。1.17 改不了 1.7 的行為，只能讓它沒機會按：學到它的識別碼之後，寫 family-<code>
///   的 `deviceName` 沿用它，1.7 就不再跳那個提示（`LegacyAlertMimic`）。學到之前、或它重裝換了識別碼，仍可能跳；
///   舊版裝置清單與 §4.7 卡請家長按［略過］並更新那台。
///
/// - All stored properties on `@Observable` must be mutated on the main actor.
@Observable @MainActor
final class CloudKitSyncService {

    // MARK: - Singleton

    static let shared = CloudKitSyncService()

    // MARK: - Observable State

    var isSyncing    = false
    var lastSyncTime: Date?
    var syncError:   String?
    /// Set when the cloud record was written by a newer app version
    /// (snapshot version > 4). We must neither apply nor overwrite it —
    /// the UI should tell the user to update the app.
    var syncBlockedNeedsUpgrade = false
    /// 1.17：這台是用家庭代碼加入、和建立者不同 Apple ID 的家長——讀得到、合併得進來，
    /// 但寫回 family-<code> 被公開庫權限擋下（_icloud＝Create）。不是錯誤：設定頁顯示中性
    /// 說明、不顯示紅字（判定見 FamilyUploadRejection）。
    var memberUploadNotAllowed = false
    /// 1.17：最後一次成功讀到並合併 family-<code> 的時間（成員寫回被拒時，設定頁顯示這個）。
    var lastDownloadSyncTime: Date?
    /// 1.17：最近一次要上傳的家庭快照超過 700 KB（CloudKit 單筆上限 1 MB）。不阻擋上傳。
    var familyDataSizeWarning = false
    /// 1.17 §2.2：釘住的建立者和記錄目前的建立者不一致 → 雙向同步暫停（行為回到 1.16）。
    var memberSyncHaltedPinMismatch = false
    /// 1.17 §8：建立家庭的那支手機還不是 1.17（family-<code> 沒有 extEpoch 或沒有名單），
    /// 或開關已經由 AppConfig 打開、那支手機卻還沒寫出 extSyncState（還是 1.16，或更新後還沒同步過；
    /// 這台走 1.16 路線，見 `noteTwoWaySyncRoute`）。這台不寫成員記錄、不記事件，顯示等待說明。
    var memberWaitingForCreatorUpgrade = false
    /// 1.17 §3.1 步驟 4：被建立者移出家庭（名單 status＝removed）。停止寫入、刪自己的記錄。
    var memberRemovedFromFamily = false
    /// 1.17 §6：這台還沒完成「單向期間的舊修改」檢視。在完成之前維持 1.16 的單向行為。
    var memberNeedsActivationReview = false
    /// 1.17 §3.1 步驟 8：成員記錄這一輪的結果（**不從 syncAndWait 的回傳值推斷**）。
    var memberUploadState: MemberUploadState = .idle
    /// 1.17 §7.3「開啟變成關閉」（PR7 驗收必修 6 的 S12）：這台曾以成員身分啟用過雙向同步、
    /// 現在開關關了——設定頁顯示「雙向同步暫停中，有 N 筆星星變動暫停傳回」，N＝outbox 裡還沒
    /// 送出的事件數（事件、成員記錄、ext 一筆都不刪，§7.3）。nil＝不是這個狀態。
    /// **只在 `MemberSyncState.<code>` 存在（曾經啟用）時才會設**：開關從沒開過的家庭永遠是 nil。
    var memberPausedStarEvents: Int?
    /// 1.17.1 第二輪（B）：開關關閉期間，這台自己還沒有結局的事件在本機保留著的星星（canonical 之上多出的顆數）。
    /// 設定頁寫「這台還沒傳回的 N 顆星星留在這台；…重新開啟時以家庭資料為準」（審查 P2-2：關閉期間建立者改了同一位小孩的
    /// 星星時，最後寫入者勝會蓋回、折不回來，所以不承諾一定補回）。只在 `memberPausedStarEvents` 有值的那幾輪會設。
    var memberPausedKeptStars = 0
    /// 1.17.1 第二輪（D）：建立家庭的裝置多久沒發布（family 記錄的伺服器時間），而這台還有幾顆星星在等它合併。
    /// 設定頁同步卡寫「建立家庭的裝置已超過 N 天沒同步，這台的 M 顆星星要等它打開 App 才會進家庭資料」，
    /// 總覽在 N ≥ 7 時出同一句橫幅。只有成員路線會設、回到 1.16 路線時收掉；開關從沒開過的家庭永遠是 nil。
    var memberCreatorQuiet: MemberCreatorQuiet?
    /// 1.17.1 第二輪（H）：這台還沒有結局的全勤事件裡，日期已經超過暫存器 7 天的筆數（診斷計數）。它們照樣會被套用
    /// （以前 7 天後靜默作廢，B1），成員狀態卡提示一句。只有成員路線會設、回到 1.16 路線時收掉。
    var memberLateBonusEvents = 0
    /// 1.17：成員記錄這一輪的診斷代號。**不含家庭代碼、不含 Apple ID**（PR3 的 log 規則）。
    /// 設定頁把 too-large／quota 兩種翻成家長看得懂的一句（`MemberRecordProblem`，§3.1）。
    var memberRecordDiagnostic: String?
    /// 1.17.0 WP-G（規格 §9 F31）：成員路線量到這台時鐘比伺服器快超過 5 分鐘時，快了幾秒（`MemberClockSkew`）。
    /// 設定頁同步卡據此提示「到日期與時間打開自動設定」。只有成員路線會設、回到 1.16 路線時收掉
    /// （`clearTwoWayRouteStatus`）；開關從沒開過的家庭永遠是 nil。
    var memberClockAheadBy: TimeInterval?
    /// WP-G：這台上一次成功寫入成員記錄的 recordChangeTag 與本機開始寫入的時間。下一輪讀回同一版記錄時
    /// 再用伺服器的 modificationDate 量一次（寫入當下拿到的值之後才被伺服器改寫的情況也量得到）。
    @ObservationIgnored private var memberLastWrite: (tag: String, startedAt: Date)?
    /// 1.17 PR7 驗收（必修 5／6）：上一輪真的走到的雙向路線（`.member`／`.creator`）。
    /// 回到 1.16 路線（`.legacy`／`.haltedPinMismatch`）時是 nil，拿不到身分之類的暫時狀態不動。
    /// **開關從沒開過的家庭永遠是 nil**（`FamilySyncRoute.decide` 第一行 `guard effectiveOn`）——
    /// 設定頁跟著雙向同步才出現的東西（這台的暱稱、雙向說明的 footer、手動同步順帶跑的那一輪、
    /// 舊版裝置清單）都掛在它上面。
    var twoWaySyncRoute: FamilySyncRoute?
    /// 1.17 §4.4 I3／I5（PR7 驗收必修 6）：還沒提示過的「超過 90 天沒能傳回」事件筆數。
    /// 成員路線每輪重算（`noteMemberOutboxNotices`），家長按［知道了］寫進 `SeenExpiredStarEvents`。
    var memberExpiredStarEvents = 0
    /// 1.17 §4.6（PR7 驗收必修 6）：家長略過、這台已經從 outbox 移除、還沒提示過的事件筆數
    /// （持久在 `SkippedStarEventsNotice.<code>`，按［知道了］才清）。
    var memberSkippedStarEvents = 0
    /// 1.17 §4.6 第 1 條（建立者路線）：雲端的 ext* 被舊版重建，名單已全部退回 pending，
    /// 成員需要重新允許（診斷用；卡片讀 `creatorRebuiltNoticeEpoch`）。
    var creatorExtrasRebuilt = false
    /// 1.17 §3.2 (b)（建立者路線）：這一輪有幾位成員的記錄比這台新而被略過
    /// （設定頁同步狀態卡與「家庭成員」頁提示「把這台更新到最新版」）。
    var creatorMembersNeedingUpgrade = 0
    /// 1.17 §2.3（建立者路線）：容量階梯踩到底，這一輪沒有套用任何成員記錄，只發布自己的。
    var creatorStoppedAbsorbing = false
    /// 1.17 §2.3（建立者路線，PR7 驗收必修 6）：A 到上限 8,000 筆、這一輪沒有套用的事件筆數
    /// （事件留在成員記錄與 outbox，不遺失；設定頁提示）。
    var creatorRefusedAtCapacity = 0
    /// 1.17.1 第二輪 L2：建立者自己的 outbox 裡超過 90 天沒能發布、還沒提示過的事件筆數（以前只有成員路線有提示）。
    /// 建立者路線每輪重算；［知道了］和成員共用 `acknowledgeExpiredStarEvents`（同一份 `SeenExpiredStarEvents`）。
    var creatorExpiredStarEvents = 0
    /// 1.17.1 第二輪 L5：名單還在等待允許時，這台的刪除裡 canonical 還沒有的筆數（建立者不合併 pending 成員，
    /// 這些刪除只在這台生效）。成員路線每輪重算；不是 pending 就是 0。
    var memberPendingDeletions = 0
    /// 1.17 §4.7（建立者路線）：上一次寫 dataJSON 的是建立者 Apple ID 上的舊版裝置、而且改了
    /// 星星。nil＝沒有偵測到（或記錄上還沒有 extEpoch）。確認卡讀持久層 `LegacyOverwriteStore`。
    var creatorLegacyOverwrite: CreatorLegacyOverwrite?
    /// 1.17（建立者路線）：這一輪的摘要代號（成員數、套用數、等確認數…）。
    /// **不含家庭代碼、不含 Apple ID**。
    var creatorRoundDiagnostic: String?
    /// 1.17 §5.4（建立者路線）：延遲發布中的小孩刪除（最近一次成功寫出去的 `extHeldTombstonesJSON`）。
    /// 「最近刪除」的［撤銷］列與倒數、總覽的延遲橫幅從這裡來。
    var creatorHeldDeletions: [HeldTombstone] = []
    /// 1.17 §5.3（建立者路線）：最近一次成功寫出去的 `extDeletionLogJSON`（30 天、200 筆）。
    var creatorDeletionLog: [DeletionLogEntry] = []
    /// 1.17 §5.3（建立者路線）：總覽的一次性橫幅「X 刪除了 N 項，可在「最近刪除」復原」。
    /// `noteCreatorRound` 從記錄上的紀錄算（還沒決定、還沒看過、成員發起的），關閉後寫進 `seenBanners`。
    var creatorNewDeletionBanner: DeletionBanner?
    /// 1.17 PR7（§3.4）：最近一次成功寫出去的名單（`extRosterJSON`）。**只有建立者路線的
    /// `noteCreatorRound` 會設**——設定頁「家庭成員」入口的唯一守門：開關關閉時
    /// `performCreatorSync` 沒有呼叫點（`FamilySyncRoute.decide` 第一行 `guard effectiveOn`），
    /// 這個屬性永遠是 nil，入口一格都不長出來。
    var creatorRoster: FamilyRosterPayload?
    /// 1.17 PR7（§3.4）：成員路線步驟 ④ 讀到「自己在名單上的狀態」（pending／active；
    /// removed 走 `memberRemovedFromFamily` 的全螢幕頁）。開關關閉時永遠 nil。
    var memberRosterStatus: String?
    /// 1.17 PR7（§4.6 第 2 條）：這一輪 `ep ≠ extEpoch`、等家長確認的事件（預設［略過］）。
    /// 跨輪穩定：事件本體留在成員記錄／outbox（I5），每輪重算都會再出現，所以不持久化。
    /// 開關關閉時 `noteCreatorRound` 沒有呼叫點，永遠是空陣列（舊世代事件卡的唯一守門）。
    /// 兌換「拒絕」的反灰另外有一份持久清單（`RedemptionDenyHold`，F30）：回到 1.16 路線時這裡被清掉，
    /// 關閉期間要靠那一份。
    var creatorPendingConfirmations: [StarEvent] = []
    /// 1.17 PR7（§4.3／§2.4）：還沒看過的「星星夾到 0」紀錄（來自 `creatorDeletionLog`，
    /// kind＝starsClamped）。看過寫進 `seenBanners`（`dismissClampAlert`）。
    var creatorClampAlerts: [DeletionLogEntry] = []
    /// 1.17 PR7（§4.6 第 1 條）：「雲端的同步紀錄被舊版重建」資訊卡要不要顯示——
    /// 偵測那一輪建立的新 epoch，家長按［知道了］前一直顯示（持久在 `SeenExtrasRebuilt.<code>`，
    /// 這裡是它的鏡像，讓 SwiftUI 觀察得到）。
    var creatorRebuiltNoticeEpoch: String?
    /// 1.17 PR7：這一輪成功發布用的 extEpoch（舊世代事件的決定要綁 epoch，§4.6）。
    private(set) var creatorEpoch: String?
    /// 1.17 PR7（§3.4／§3.5）：家長在「家庭成員」頁按下、還沒隨建立者發布寫出去的決定。
    /// **記憶體佇列、不持久化**（PIN 憑證本來就不能持久化；App 被殺掉家長重按一次即可）。
    /// `performCreatorSync` 每次嘗試都整包帶進 `CreatorRosterChanges.decisions`，
    /// **寫入成功才移除已消化的項目**；失敗保留，列上顯示「還沒送出」。
    private(set) var pendingRosterDecisions: [CreatorRosterChanges.Decision] = []
    /// 1.17 PR7（§3.4 交接項 (1)）：下一輪發現查詢要用的觸發。`.manualSync`／`.memberScreen`
    /// 不受 10 分鐘節流（`MemberDiscoveryThrottle.shouldQuery` 對它們一定回 true）。
    /// 這一輪真的執行過發現判斷之後清掉（不論查詢成功與否——失敗本來就不更新計時，
    /// 下一輪 `.syncRound` 仍會再試）。
    private var pendingDiscoveryTrigger: MemberDiscoveryThrottle.Trigger?
    /// 上面的 1.17 狀態屬於哪個家庭代碼：換代碼（離開、清除、加入另一個家庭）時一起重設，
    /// 不讓上一個家庭的說明與時間留在設定頁。
    private var familyStatusCode: String?
    /// 實測前必修 A（§7.3 最後一列）：同步閘門讀本機除錯覆寫要的環境與身分，**事先讀好放在記憶體**
    /// （閘門函式不多任何 await）。只有存過覆寫值的裝置才會去讀（`startDebugOverrideResolution`）；
    /// 其他裝置這裡永遠是初始值。同步實驗室的診斷列也讀它。
    private(set) var debugOverrideContext = DebugOverrideContext()
    /// 實測前必修第二輪（建議三）：**這次開 App** 最後一次讀到的 family-<code>（同步實驗室的「ext 那一行」）。
    /// nil＝這次開 App 還沒讀到；其餘分清「雲端沒有記錄」「記錄上沒有擴充欄位」「讀到的開關與 epoch」，
    /// 都帶讀到的時間。覆寫還沒就緒而整輪不做的那一輪也會更新（記錄已經讀回來了）。
    /// 只在記憶體、只有同步實驗室讀它；不影響同步行為（呼叫序列、寫出的欄位）。
    private(set) var lastFamilySwitchReading: FamilySwitchReading?
    /// 實測前必修 A 的舊介面：讀到的開關與 epoch（記錄上沒有擴充欄位、或還沒讀到時是 nil）。
    var lastReadFamilySwitch: FamilyRecordSwitchSnapshot? { lastFamilySwitchReading?.snapshot }
    /// 實測前必修第二輪（建議二）：這台存了同步實驗室的開關覆寫，這一輪卻讀不到 App 的安裝環境或這台的
    /// Apple ID——閘門判斷不了開關，**整輪沒有同步**。設定頁的同步卡顯示原因與［清除開關覆寫］。
    /// 只有存過覆寫值的裝置才可能是非 nil（App Store 使用者永遠是 nil、一次都不寫）。
    private(set) var debugOverrideStall: DebugOverrideStall?
    /// 實測前必修第二輪（建議一）：這一輪有人要把開關由關轉開（覆寫＝開，或新鮮可信的 AppConfig＝1），
    /// 但家庭記錄在關閉之後還沒換過世代，所以維持關閉（`AppConfigSwitch.reopenNeedsNewGeneration`）。
    /// 同步實驗室顯示「重新開啟之前要先把 generation 加 1」。開關從沒開過的家庭永遠是 false。
    /// 實測前必修第三輪（必修一）：**只在建立者裝置上設**（`isCreatorDevice`）——成員的強制開啟不會被擋，
    /// AppConfig 那一條也只有建立者寫得了開關，那句 Console 操作只對建立者有意義。
    private(set) var switchReopenBlocked = false

    // MARK: - Private

    /// 1.17 第 3 個 PR：所有 CloudKit 讀寫都走這道門（`FamilyCloudGateway`）。
    /// 正式實作 `CloudKitFamilyCloudGateway` 的 init 不碰 CKContainer——沒有 iCloud
    /// 帳號的 iOS 26 模擬器上 `CKContainer(identifier:)` 會在 init 就 trap-assert，
    /// Swift 的 catch 接不住，而 `shared` 是 static let、App 一啟動就建。
    /// `@ObservationIgnored` 讓 Observation 的 init-accessor macro 不去合成儲存屬性。
    @ObservationIgnored
    private let gateway: FamilyCloudGateway
    /// 1.17 第 6a 個 PR：建立者路線的本機檔案（outbox 與 `<code>.creator.json` 同一個目錄）。
    /// 正式路徑用 `.default()`（Application Support/SyncOutbox），測試注入暫存目錄。
    /// **開關從沒開過的家庭沒有任何一行會碰它們**（寫入只在 `performCreatorSync`）。開過又關掉的家庭
    /// （記錄上已有 extEpoch），1.16 那一段寫入只**讀**鏡像（`legacyPathIntegrityFields`，實測前必修 E）。
    @ObservationIgnored
    private let starOutbox: StarEventOutbox
    @ObservationIgnored
    private let creatorStore: CreatorSyncStore
    /// (h) 刪除偵測（純函式；測試可注入 `NoOpDeletionDetector`）。
    @ObservationIgnored
    private let deletionDetector: any CreatorDeletionDetecting
    /// `PendingPublishJournal`／`DecidedDeletions`／延遲清單本機副本（`<code>.deletions.json`，和 outbox 同目錄）。
    /// **開關關閉時沒有任何一行會碰它**（唯一的呼叫點在 `performCreatorSync`）。
    @ObservationIgnored
    private let deletionStore: CreatorDeletionStore
    /// `DeletionVault/<code>/`：被刪實體的完整資料，只在這台（§5.3；6b）。永遠在 outbox 目錄底下
    /// （`DeletionVault.sibling(of:)`），和其他三個本機檔同一棵樹。**開關從沒開過的家庭沒有任何一行會碰它**；
    /// 開過又關掉的家庭，1.16 那一段寫入只**讀**它的小孩清單（parked 暫存續帶，實測前必修 E）。
    @ObservationIgnored
    private let vault: DeletionVault
    /// §7.3 讀取時機（設計 §7.1 A）：AppConfig 只在 App 冷啟動與回前景讀，同步路徑不碰。
    @ObservationIgnored
    private lazy var appConfigReader = AppConfigReader(gateway: gateway)
    /// 換 Apple ID 之後清掉 gateway 的 userRecordName 與 CKRecord 快取。
    @ObservationIgnored
    private var accountChangeObserver: NSObjectProtocol?
    /// §3.5 重試佇列同一時間只跑一趟（`retryPendingMemberRecordCleanup`）。
    @ObservationIgnored
    private var memberRecordCleanupInFlight = false
    /// §3.6（實測前必修 F）：家庭被刪除之後的成員記錄清理，進行中的那一趟（同一時間只跑一趟）。
    /// 由判定出「已刪除」的那一刻（`remoteDeletionCheck`）開始，不擋呼叫端；`performSync` 會等它做完。
    @ObservationIgnored
    private(set) var familyDeletionCleanupTask: Task<Void, Never>?
    /// 實測前必修 A：`AppTransaction.shared` 的環境（正式＝`DebugSwitchOverride.currentEnvironment`；
    /// 測試注入固定值，模擬器的 AppTransaction 不可靠）。
    @ObservationIgnored
    private let environmentResolver: @Sendable () async -> AppStore.Environment?
    /// 進行中的那一次環境／身分讀取（冷啟動、回前景、同步那一輪可能同時要它，共用同一個 Task）。
    @ObservationIgnored
    private var debugOverrideResolution: Task<Void, Never>?
    /// `CKAccountChanged` 的次數：身分讀取的 await 期間換了 Apple ID，讀回來的舊身分就不能存。
    @ObservationIgnored
    private var accountChanges = 0

    /// Serialises sync passes. A sync() arriving while one is in flight sets
    /// `followUpRequested` instead of racing; the in-flight pass reruns once
    /// on completion so the newest mutation still gets pushed.
    private var syncInFlight = false
    private var followUpRequested = false
    /// 1.17.1 第二輪 M14：這次開 App 已經做過「本機 store 空、只讀不發布」那一輪的代碼（只在記憶體）。
    private var creatorReadOnlyRoundDone: Set<String> = []
    /// 雙向開啟 G5：這一輪改了「下一輪才生效」的雙向狀態——建立者把開關寫開（state-only 寫入之後，下一輪才走
    /// 建立者路線：讀成員、發現查詢）、或家長在「家庭成員」按的「允許」寫進了名單（這一輪的合併關卡用的還是舊名單）。
    /// `startSyncTask` 在這一輪結束後補跑一輪，不必等下一次回前景或下一個修改。只有 `performSync` 裡那兩個
    /// 寫入成功的地方會設；開關從沒開過的家庭走不到那兩處，永遠是 false。
    @ObservationIgnored
    private var stateChangeFollowUp = false
    /// 一次同步最多補幾輪（正常情況補一輪就收斂；上限只是防任何意外的來回）。
    private static let maxStateChangeFollowUps = 2
    /// 雙向開啟 G5：同步閘門上一次判斷開關時用的 AppConfig 快取（nil＝這次開 App 還沒跑過閘門）。
    @ObservationIgnored
    private var lastGateAppConfigInputs: AppConfigGateInputs?
    /// 雙向開啟 G5：AppConfig 讀回來之後要補一輪同步、而這時沒有同步在跑——App 的根畫面看到這個數字變了就排一輪
    /// （`ContentView` 的 `.onChange`；服務自己拿不到 family／context）。開關從沒開過、AppConfig 也不是開的家庭
    /// 永遠不會加（`AppConfigGateInputs.needsFollowUpSync`）。
    private(set) var appConfigSyncRequests = 0
    /// in-flight 那一輪的 Task（syncAndWait 直接 await 它，不用輪詢）。回傳值＝這輪
    /// 最後一次 performSync 有沒有把 merged 快照上傳成功。
    private var syncTask: Task<Bool, Never>?
    /// When the last sync pass *started* — used by the scene-active throttle.
    private var lastSyncAttempt: Date?
    /// Max conditional-save retries after `serverRecordChanged`.
    private static let maxConflictRetries = 2

    private init() {
        let gateway = CloudKitFamilyCloudGateway()
        self.gateway = gateway
        self.starOutbox = .default()
        self.creatorStore = .default()
        self.deletionDetector = CreatorDeletionDetector()
        self.deletionStore = .default()
        self.vault = .default()
        self.environmentResolver = { await DebugSwitchOverride.currentEnvironment() }
        // 換 Apple ID 時把身分與記錄快取丟掉：釘住的建立者比對、刪除權限預檢與
        // mayCreateFamilyRecord 都以 userRecordName 為準，不能用上一個帳號的答案。
        // 實測前必修 A：覆寫的允許名單也要用新帳號重判（身分清掉，下一輪同步前重讀）。
        accountChangeObserver = NotificationCenter.default.addObserver(
            forName: .CKAccountChanged, object: nil, queue: nil
        ) { [weak self] _ in
            Task { await gateway.invalidateIdentityCache() }
            Task { @MainActor [weak self] in self?.noteAccountChanged() }
        }
    }

    /// 測試注入（`@testable` 可見）。刻意**不**訂閱 `CKAccountChanged`：
    /// 單元測試不要有背景副作用。`outbox`／`creatorStore` 不傳就用正式位置
    /// （建立者路線的測試一律傳暫存目錄，別把測試事件留給其他測試）。
    /// `environmentResolver`：覆寫閘門的環境（必修 A）；只有存過覆寫值的測試才會用到它。
    init(gateway: FamilyCloudGateway,
         outbox: StarEventOutbox = .default(),
         creatorStore: CreatorSyncStore? = nil,
         deletionDetector: any CreatorDeletionDetecting = CreatorDeletionDetector(),
         deletionStore: CreatorDeletionStore? = nil,
         environmentResolver: @escaping @Sendable () async -> AppStore.Environment? = { nil }) {
        self.gateway = gateway
        self.starOutbox = outbox
        self.creatorStore = creatorStore ?? CreatorSyncStore(directory: outbox.directory)
        self.deletionDetector = deletionDetector
        let store = deletionStore ?? CreatorDeletionStore(directory: outbox.directory)
        self.deletionStore = store
        // vault 跟著 deletions.json 的目錄走（注入被檔案佔住的目錄時，vault 也一起寫不進去）。
        self.vault = DeletionVault.sibling(of: store.directory)
        self.environmentResolver = environmentResolver
    }

    /// 1.17 §7.3 讀取時機（設計 §7.1 A）：App 冷啟動與回前景呼叫；快取 ≤ 1 小時就不讀。
    /// **不在同步路徑上**：`performSync` 只從本機快取（`AppConfigCache`）讀開關值，
    /// 開關關閉時一輪同步的 CloudKit 呼叫序列和 1.16 一模一樣。
    ///
    /// 實測前必修 A：同一個時機也開始讀本機除錯覆寫要的環境與身分（`startDebugOverrideResolution`，
    /// 同步呼叫、只建 Task）。**只有存過覆寫值的裝置才會真的去讀**；其他裝置那一行只是一次
    /// UserDefaults 讀取。放在 AppConfig 讀取之前：冷啟動／回前景接著排的那一輪同步開始時，
    /// 這個讀取已經在進行中，`performSync` 等它讀完再進閘門。
    func refreshAppConfigIfStale() async {
        startDebugOverrideResolution()
        await appConfigReader.refreshIfStale()
        requestSyncIfAppConfigChanged()
    }

    /// 雙向開啟 G5：AppConfig 讀回來的值和上一輪同步閘門用的不同（開關、generation、minBuild、快取從過期變新鮮），
    /// 而且可能改變這個家庭的開關判斷 → 補一輪同步，新值馬上生效（`AppConfigGateInputs.needsFollowUpSync`）。
    /// 有同步在跑就掛 followUp（那一輪做完再跑一次）；沒有就讓 App 的根畫面排一輪（`appConfigSyncRequests`）。
    /// 開關從沒開過的家庭而 AppConfig 也不是開：什麼都不做（逐行等於 1.16）。
    private func requestSyncIfAppConfigChanged() {
        guard AppConfigGateInputs.needsFollowUpSync(usedByLastGate: lastGateAppConfigInputs,
                                                    now: AppConfigGateInputs(cache: AppConfigCache.load()),
                                                    familyEverOpened: lastFamilySwitchReading?.snapshot != nil)
        else { return }
        if syncInFlight {
            followUpRequested = true
        } else {
            appConfigSyncRequests += 1
        }
    }

    // MARK: - 本機除錯覆寫的環境與身分（§7.3 最後一列；實測前必修 A）

    /// 同步閘門這一輪的覆寫讀法：一次 UserDefaults 讀取＋記憶體裡事先讀好的環境與身分，**不 await**。
    func debugOverrideReading() -> DebugOverrideReading {
        debugOverrideContext.reading()
    }

    /// 開始讀覆寫閘門要的環境與身分。**只在這台存過覆寫值、而且還沒讀齊時才讀**（其他裝置回 nil，
    /// 不碰 `AppTransaction`、不問身分）。進行中就回同一個 Task。同步呼叫、只建 Task：
    /// 呼叫端（冷啟動、回前景）接著排的那一輪 `performSync` 找得到它、會等它讀完。
    @discardableResult
    func startDebugOverrideResolution() -> Task<Void, Never>? {
        if let running = debugOverrideResolution { return running }
        guard debugOverrideReading() == .notReady else { return nil }
        let task = Task { @MainActor [weak self] in
            await self?.resolveDebugOverrideContext()
            self?.debugOverrideResolution = nil
        }
        debugOverrideResolution = task
        return task
    }

    /// 環境讀成功一次就固定（同一個執行檔的環境不會變）；讀失敗留 nil，下一次再讀。
    /// 身分只在環境是 sandbox／Xcode 時才問（同 `syncLabAvailable`：App Store 版連 Apple ID 都不必問）。
    private func resolveDebugOverrideContext() async {
        if debugOverrideContext.environment == nil, let environment = await environmentResolver() {
            debugOverrideContext.environment = environment
        }
        guard debugOverrideContext.userRecordName == nil,
              let environment = debugOverrideContext.environment,
              DebugSwitchOverride.isEligibleEnvironment(environment) else { return }
        let changes = accountChanges
        let name = await currentUserRecordName()
        // await 期間換了 Apple ID：讀回來的可能是舊帳號，不存（下一次再讀）。
        guard changes == accountChanges, debugOverrideContext.userRecordName == nil,
              let name, !name.isEmpty else { return }
        debugOverrideContext.userRecordName = name
    }

    /// 同步實驗室入口剛讀到的環境與身分，一併給同步閘門用（同一個 Apple ID、同一個執行檔）。
    private func noteDebugOverrideContext(environment: AppStore.Environment?, userRecordName: String?,
                                          accountChangesAtStart: Int) {
        if debugOverrideContext.environment == nil, let environment {
            debugOverrideContext.environment = environment
        }
        guard accountChangesAtStart == accountChanges, debugOverrideContext.userRecordName == nil,
              let userRecordName, !userRecordName.isEmpty else { return }
        debugOverrideContext.userRecordName = userRecordName
    }

    private func noteAccountChanged() {
        accountChanges += 1
        if debugOverrideContext.userRecordName != nil { debugOverrideContext.userRecordName = nil }
    }

    /// Stable per-install device identifier, persisted in the Keychain with
    /// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so it does NOT
    /// migrate with device backups (a restored backup on a new device gets a
    /// fresh id). Pre-1.8 installs stored it in UserDefaults; the first read
    /// migrates that value into the Keychain and removes the old copy.
    /// Keychain read/write failures fall back to UserDefaults — diagnostics
    /// must never crash sync.
    /// v4 note: no longer used as an apply-gate (read-merge-write is
    /// idempotent against our own uploads) — written for diagnostics only.
    private var deviceIdentifier: String { Self.localDeviceIdentifier }

    #if DEBUG
    /// 1.17.2（G6）：測試用的 per-device 識別碼覆寫。測試行程裡 Keychain 的 `syncDeviceId` 整個行程只有一個值，
    /// 同一支測試裡的「同一個 Apple ID 的兩台建立者」分不出 vault 在哪一台（6b、L4 的情境）；骨架切換裝置時設定或清空。
    /// 預設 nil＝完全沿用下面的 Keychain 值。整個屬性包在 `#if DEBUG` 裡，Release 建置根本不存在
    /// （同 `ICloudSignInTestOverride`）。`@MainActor`（和整個類別一樣），只有測試在 MainActor 上寫。
    static var deviceIdentifierOverride: String?
    #endif

    /// 同一個值的靜態入口（`@MainActor`，和整個類別一樣）：兩段式卡片的［刪除］掛鉤替 vault 檔補
    /// `vaultRef` 時用（`CreatorDeletionHooks`，不經 `shared`）。
    static var localDeviceIdentifier: String {
        #if DEBUG
        if let override = deviceIdentifierOverride { return override }
        #endif
        let key = "syncDeviceId"
        if let fromKeychain = KeychainStore.string(for: key) { return fromKeychain }
        if let legacy = UserDefaults.standard.string(forKey: key) {
            if KeychainStore.set(legacy, for: key) {
                UserDefaults.standard.removeObject(forKey: key)
            }
            return legacy
        }
        let newId = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        if !KeychainStore.set(newId, for: key) {
            // Keychain unavailable — degrade to the pre-1.8 behaviour.
            UserDefaults.standard.set(newId, forKey: key)
        }
        return newId
    }

    // MARK: - Family Code

    /// Number of characters in newly generated family codes. 10 chars over a
    /// 32-symbol alphabet ≈ 50 bits — far beyond online guessing range for a
    /// public-DB record id (6-char legacy codes remain joinable).
    static let familyCodeLength = 10
    /// Codes accepted by the join flows: 6-char legacy through 12.
    static let familyCodeAcceptedLengths = 6...12

    /// Returns a fresh random family code (uppercase letters + digits,
    /// excluding visually ambiguous characters like O/0/I/1).
    func generateFamilyCode() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<Self.familyCodeLength).compactMap { _ in chars.randomElement() })
    }

    // MARK: - Sync (v4 read-merge-write)

    /// Fire-and-forget sync entry point — call after every local mutation,
    /// on cold start, and on scene-activation. Replaces the 1.7 `syncNow`
    /// upload-only path.
    ///
    /// Short-circuits in App-Store-screenshot mode so simulator runs never
    /// surface CloudKit CREATE/permission errors in marketing shots.
    /// 未登入 iCloud 的裝置上，CKContainer(identifier:) 可能在 init 就
    /// trap-assert（gateway 讓 container 維持 lazy 的同一行為，實機也會發生，
    /// Swift catch 接不住）。所以任何要碰 CloudKit 的進入點都必須先過
    /// 這個檢查——ubiquityIdentityToken 不經過 CKContainer，不會 trap。
    /// nonisolated（1.16）：旅行共享引擎（actor）與 gateway 工廠也要在非 MainActor
    /// 的情境守門；FileManager 這個查詢本身執行緒安全。
    nonisolated static var isICloudSignedIn: Bool {
        #if DEBUG
        if let forced = ICloudSignInTestOverride.forced { return forced }
        #endif
        return FileManager.default.ubiquityIdentityToken != nil
    }

    func sync(family: Family, profiles: [UserProfile], context: ModelContext) {
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") {
            syncError = nil
            return
        }
        let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
        guard !code.isEmpty else { return }
        // WP1：「啟用 iCloud 同步」關掉＝資料只存本機，家庭快照也不上傳、不合併（審查
        // destructive A10／mirror A8）；這個代碼停在「這個家庭已被刪除」頁時也不碰雲端。
        guard FamilySyncGate.allows(code: code) else {
            syncError = Self.syncPausedMessage
            return
        }
        guard Self.isICloudSignedIn else {
            syncError = String(localized: "尚未登入 iCloud，資料僅保存在本機")
            return
        }
        guard !syncInFlight else {
            // A pass is already running; make sure this mutation still gets
            // pushed by rerunning once the current pass finishes.
            followUpRequested = true
            return
        }
        startSyncTask(family: family, profiles: profiles, context: context, code: code)
    }

    /// 同一條 read-merge-write，`sync()`（fire-and-forget）與 `syncAndWait` 共用。
    @discardableResult
    private func startSyncTask(family: Family, profiles: [UserProfile], context: ModelContext, code: String, mode: SyncMode = .normal) -> Task<Bool, Never> {
        syncInFlight = true
        lastSyncAttempt = Date()
        let task = Task { () -> Bool in
            defer {
                syncInFlight = false
                syncTask = nil
            }
            var uploaded = false
            var pass = mode
            var stateChangeFollowUps = 0
            repeat {
                followUpRequested = false
                stateChangeFollowUp = false
                uploaded = await performSync(family: family, profiles: profiles, context: context, code: code, mode: pass)
                // 建立者修復只做第一輪；之後掛上的 followUp 走一般閘門。
                pass = .normal
                // 雙向開啟 G5：這一輪把開關寫開、或把「允許」寫進名單 → 補跑一輪讓它馬上生效（有上限）。
                if stateChangeFollowUp, stateChangeFollowUps < Self.maxStateChangeFollowUps {
                    stateChangeFollowUps += 1
                    followUpRequested = true
                }
            } while followUpRequested
            stateChangeFollowUp = false
            return uploaded
        }
        syncTask = task
        return task
    }

    /// Scene-activation variant: skipped entirely when a sync ran less than
    /// `interval` seconds ago (spec: 60s throttle for foreground pokes).
    func syncIfStale(family: Family, profiles: [UserProfile], context: ModelContext, interval: TimeInterval = 60) {
        if let last = lastSyncAttempt, Date().timeIntervalSince(last) < interval { return }
        sync(family: family, profiles: profiles, context: context)
    }

    /// 1.16 旅行共享 owner 選舉用：**同一條** read-merge-write（不另開第二條寫
    /// FamilySync 的路徑），只是把完成點暴露出來——引擎把 URL／generation 寫進
    /// Family 後要等這一輪 conditional save 做完，再讀 Family 看自己有沒有贏。
    /// 有一輪在跑：掛 followUp 讓它重跑一次（帶上剛寫的欄位），並 await 它的 Task。
    /// 守門與 sync() 一致：截圖模式、沒家庭代碼、未登入 iCloud 都直接返回 false。
    /// 回傳 true = 只有條件寫入真的成功（tombstone、需升級、解析失敗、雲端錯誤
    /// 都是 false）——引擎憑它決定要不要宣告自己是 owner。
    func syncAndWait(family: Family, profiles: [UserProfile], context: ModelContext) async -> Bool {
        if ProcessInfo.processInfo.arguments.contains("-screenshotMode") { return false }
        let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
        guard !code.isEmpty, Self.isICloudSignedIn else { return false }
        // WP1：同 sync()——開關關掉或停在「已被刪除」頁時不碰雲端。
        guard FamilySyncGate.allows(code: code) else { return false }
        if Task.isCancelled { return false }
        if syncInFlight, let running = syncTask {
            followUpRequested = true
            return await running.value
        }
        let task = startSyncTask(family: family, profiles: profiles, context: context, code: code)
        return await task.value
    }

    /// WP1：一般同步 vs 建立者修復（已驗證這台的 Apple ID＝釘住的建立者；資料記錄被
    /// 不是建立者的人刪掉後，用這台的資料重建，不受刪除標記閘門限制）。
    private enum SyncMode { case normal, creatorRestore }

    /// WP2（稽核 snapshot A13）：await 回來之後、合併之前再確認一次——代碼沒換、Family 還在
    /// store 裡、這一輪沒被取消、同步沒被關掉／停在「已被刪除」頁。
    static func mayStillMerge(family: Family, code: String, defaults: UserDefaults = .standard) -> Bool {
        !Task.isCancelled
            && defaults.string(forKey: "familyCode") == code
            && FamilySyncGate.allows(code: code, defaults: defaults)
            && !family.isDeleted
            && family.modelContext != nil
    }

    /// WP1：同步被開關擋下時，設定頁「雲端共享」卡顯示的說明（nil＝不是開關的關係）。
    /// 第四輪審查：開關是 App 為了清除這台而關的，家庭同步照常，不顯示這句（也不叫使用者去打開）。
    /// 1.17.1 第二輪 L4：建立者路線偵測到成員的刪除，卻寫不進本機的刪除日誌或 vault——這一輪不合併、不發布。
    static var deletionSafetyWriteFailedMessage: String {
        String(localized: "這台裝置暫時無法保存刪除紀錄，這一輪先不合併其他家人的變更。請確認儲存空間後再同步一次。")
    }

    static var syncPausedMessage: String? {
        FamilySyncGate.publicSyncConsented() ? nil : String(localized: "iCloud 同步已關閉，這台不會和其他家人同步。")
    }

    /// 回傳 true = 這一輪把 merged 快照上傳成功（conditional save 過了）。
    @discardableResult
    private func performSync(family: Family, profiles: [UserProfile], context: ModelContext, code: String, mode: SyncMode = .normal) async -> Bool {
        isSyncing = true
        syncError = nil
        defer { isSyncing = false }
        resetFamilyStatusIfCodeChanged(code)

        // WP1：開關或「已被刪除」頁在這一輪開始前才關上時，也不碰雲端。
        guard FamilySyncGate.allows(code: code) else {
            syncError = Self.syncPausedMessage
            return false
        }

        // Deletion tombstone gate — the family is gone from the public DB;
        // never resurrect it with an upload. ContentView's foreground checks
        // show the "family deleted" page (WP1: nothing is wiped automatically).
        // 被忽略的標記（不是建立者寫的、或建立者的刪除還在進行中）不擋同步。
        if mode == .normal {
            let deletionStatus = await remoteDeletionStatus(code: code)
            // 1.17 §3.6：整個家庭被刪掉了——先刪掉自己留在公開庫的成員記錄（建立者刪不掉
            // 別人建的記錄），再照 1.16 顯示「已被刪除」頁。本機一樣不自動清（WP1）。
            // 實測前必修 F：清理由 `remoteDeletionCheck` 在判定出「已刪除」的那一刻開始（冷啟動那一條
            // 存了頁面之後就再也走不到這裡），這裡只等它做完。沒在清的時候（沒刪除、1.16 行為）是 nil。
            await familyDeletionCleanupTask?.value
            if deletionStatus.isDeleted { return false }
        }
        // 1.17 §3.5：離線時離開家庭留下、還沒刪掉的自己的成員記錄。佇列是空的時候
        // 整段只有一次 UserDefaults 讀取——1.16 行為下永遠是空的。
        await drainMemberRecordCleanupQueue()

        // 實測前必修 A (a)：這台存過本機除錯覆寫、但環境或身分還沒讀到（冷啟動第一輪、剛換 Apple ID）
        // → 先等這一次讀完再進閘門（await 在閘門函式之外）。沒存過覆寫值的裝置（App Store 使用者一定是）
        // 這一段只是一次 UserDefaults 讀取，呼叫序列和 1.16 相同。讀完仍然不確定的那一輪在閘門之後整輪不做。
        if debugOverrideReading() == .notReady, let resolution = startDebugOverrideResolution() {
            await resolution.value
            // await 期間家庭可能已經被離開／清除／刪除，或同步被關掉（同 1.16 的 race guard）。
            guard UserDefaults.standard.string(forKey: "familyCode") == code,
                  FamilySyncGate.allows(code: code) else { return false }
        }

        do {
            // ---- 1. Fetch ------------------------------------------------
            let recordName = "family-\(code)"
            var serverRecord: FamilyRecordDTO?
            do {
                serverRecord = try await gateway.fetchFamilyRecord(name: recordName)
            } catch let error as FamilyCloudError where error.code == .unknownItem {
                // 資料記錄不在：新代碼第一次上傳、或被刪掉了。能不能建新的見 mayCreateFamilyRecord。
                guard await mayCreateFamilyRecord(code: code, mode: mode) else {
                    syncError = String(localized: "暫時找不到家庭的雲端資料，已暫停上傳。建立家庭的裝置開啟點點任務後就會恢復。")
                    return false
                }
                serverRecord = nil
            }
            // WP1：每次成功讀到 family-<code> 都釘住建立者（還沒釘才寫）。
            if let serverRecord { await pinCreator(of: serverRecord, code: code) }
            // 1.17.1 第二輪 F14：記錄上開關是開、這台卻一次都沒讀完過 AppConfig（重裝、快取被清、冷啟動的讀取還沒回來）
            // → 進閘門之前先讀一次（await 在閘門函式之外）；讀不到的話閘門當關閉（`effectiveOn` 的 `appConfigEverRead`）。
            // 開關從沒開過或關閉中的家庭不會走進來，呼叫序列和 1.16 相同（有快取的裝置只多一次 UserDefaults 讀取）。
            if let serverRecord, AppConfigCache.load() == nil,
               AppConfigSwitch.needsAppConfigReadBeforeRouting(
                   extSyncState: FamilyRecordExtras.decode(from: serverRecord).extras.syncState,
                   cache: nil,
                   hasDebugOverride: debugOverrideReading() != .none) {
                await appConfigReader.refresh()
                guard UserDefaults.standard.string(forKey: "familyCode") == code,
                      FamilySyncGate.allows(code: code) else { return false }
            }
            // 1.17 第 5 個 PR：算出全家雙向狀態與這台的角色，並**分流**。
            //
            // 「開關關閉時完全不走新路徑」的機器可驗證形式就在這三行：
            // `noteFamilySyncGate` 是同步函式（不多一個 await、不多一段重入窗口），
            // `effectiveOn` 為假時連 `currentUserRecordName()` 都不呼叫，`decide` 的第一行是
            // `guard effectiveOn else { return .legacy }`，所以控制流必然落到 `case .legacy`
            // 再往下走 1.16 的 read-merge-write（第 6a 個 PR 唯一的例外是 state-only 發布：只有
            // 釘住的建立者手上有新鮮且驗證過的 AppConfig 要寫時，才多問一次身分、多帶開關欄位）。
            // 1.17.4 第 3 項 3a（指揮官決定、待 Austin 確認；不同意的話只在建立者路線做）：開關關閉時，學到同一個
            // Apple ID 上 ≤1.7 的識別碼之後，1.16 那一段寫的 `deviceName` 沿用它——只動既有欄位 `deviceName` 的值，
            // 不多寫位元、不多一個 await、不問身分（`LegacyAlertMimic`；沒學到時寫出去的和 1.16 逐位元相同）。
            var gate = noteFamilySyncGate(serverRecord: serverRecord, code: code)
            // 實測前必修 A (a)：這台存過覆寫、環境或身分卻還是沒讀到（讀取失敗）→ 這一輪不能判斷開關，
            // **整輪不做**：不寫開關、不停用記錄器、不合併、不上傳，只屬於雙向路線的畫面狀態也不動
            // （暫時狀態，同 `.waitingForIdentity`）。照「沒有覆寫」走的話，Austin 試跑中的家庭會被這一輪
            // 照 AppConfig＝0 寫成 off、記錄器被停（這一輪加的星沒有事件）；只停手不上傳也不行——
            // 記錄器開著時本機星星含還沒發布的事件，照 1.16 上傳後下一輪建立者路線會再套一次（F1）。
            // 實測前必修第二輪（建議二）：整輪不做的原因記下來，設定頁同步卡才講得出「這台為什麼停了」
            // （AppTransaction 一直失敗時這台會完全停止家庭同步；那時同步實驗室也打不開，同步卡提供
            // ［清除開關覆寫］當出口）。閘門判斷得了的那一輪就收掉。兩個寫入都只在值真的變了時發生，
            // 沒存過覆寫值的裝置（App Store 使用者一定是）永遠是 nil、一次都不寫。
            if gate.overrideNotReady {
                let stall = debugOverrideContext.stall()
                if debugOverrideStall != stall { debugOverrideStall = stall }
                return false
            }
            if debugOverrideStall != nil { debugOverrideStall = nil }
            if gate.effectiveOn {
                gate = await resolveMemberRoute(gate, serverRecord: serverRecord, code: code)
            } else if gate.creatorStateWrite != nil {
                // 1.17 第 6a 個 PR（設計 §7.1 B）：開關還沒生效（或已經不再生效），但這台手上有
                // 新鮮且驗證過的 AppConfig 要寫進 extSyncState——只有釘住的建立者寫得到，所以要
                // 問一次身分（唯一多出來的網路呼叫）。route 仍然是 `.legacy`：走 1.16 的
                // read-merge-write，只在同一次條件寫入裡多帶開關欄位（§7.1 C，見下面的 state-only）。
                // `creatorStateWrite` 在「記錄上沒有 extSyncState 而 AppConfig 是關閉」時恆為 nil，
                // 開關從沒開過的家庭走不進這個分支。
                gate = await resolveMemberRoute(gate, serverRecord: serverRecord, code: code)
            }
            // §7.3 S12 的「雙向同步暫停中」只屬於 `.legacy`；其他路線一律收掉（值真的變了才寫）。
            if gate.route != .legacy, memberPausedStarEvents != nil { memberPausedStarEvents = nil }
            if gate.route != .legacy, memberPausedKeptStars != 0 { memberPausedKeptStars = 0 }
            // PR7 驗收（必修 5／6）：記下這一輪的雙向路線；回到 1.16 路線時把只屬於雙向路線的畫面狀態
            // 收掉（§6 檢視入口、成員狀態、家庭成員入口…）。開關從沒開過的家庭每一個都是初始值，一行都不寫。
            // 成員在等建立家庭的那支手機寫出開關時，「等建立家庭的那支手機更新」的旗標在這裡設（§8）。
            noteTwoWaySyncRoute(gate.route, memberAwaitsCreatorSwitchOn: gate.awaitsCreatorSwitchOn)
            switch gate.route {
            case .legacy, .waitingForIdentity, .waitingForPin, .haltedPinMismatch:
                noteMemberSyncHalted(gate.route == .haltedPinMismatch)
                // 1.17 第 6a 個 PR（設計 §7.2）：開關從開變關、或這台不再是建立者／成員 → 停止記錄
                // 星星事件。**只在這個代碼曾經啟用過**（`MemberSyncState.<code>` 存在）才做——
                // 開關從沒開過的家庭連一次 UserDefaults 寫入都不會發生。拿不到身分／還沒釘住的
                // 暫時狀態不動（下一輪就會恢復，中途停掉會讓這段期間的加星沒有事件）。
                if gate.route == .legacy || gate.route == .haltedPinMismatch,
                   let state = MemberSyncState.load(code: code) {
                    let wasMember = state.role == FamilySyncRoute.member.diagnosticName
                    // §7.3「開啟變成關閉」（PR7 驗收必修 6 的 S12）：成員**先**把本機星星還原成這一輪
                    // 讀到的 canonical，含待套用事件的「虛的星星」才不會在關閉期間被拿去兌換。
                    // 只在「還在啟用中 → 第一次看到關閉」那一輪做（`activated` 在下面的 deactivate
                    // 翻成 false，之後的關閉輪不會再動星星）。必須在 deactivate 之前：還原要用出處
                    // （deactivate 會清掉）分出哪些是別台鏡射來的星星。
                    if gate.route == .legacy, wasMember, state.activated {
                        restoreMemberStarsAfterSwitchOff(family: family, profiles: profiles, context: context,
                                                         record: serverRecord, code: code)
                    }
                    StarEventRecorder.shared.deactivate(code: code)
                    // **不刪任何東西**：成員記錄、outbox、ext* 都留著（§7.3），只把筆數顯示出來。
                    // 筆數只算**還沒有結局**的（不在 A、也沒被決定過）：關閉前最後一輪才被套用的那幾筆
                    // 不是「暫停傳回」（PR7 驗收必修 6；記錄上的 ext* 在關閉時照樣讀得到）。
                    if gate.route == .legacy, wasMember {
                        let onHold = MemberOutboxResolution.unresolved(starOutbox.committedEvents(code: code),
                                                                       applied: gate.extras.applied,
                                                                       decided: gate.extras.decided).count
                        if memberPausedStarEvents != onHold { memberPausedStarEvents = onHold }
                        // 1.17.1 第二輪（B）：這些事件的星星留在本機（不再退回），重新開啟後由 §6.5 的保留事件折回。
                        let kept = pausedKeptStars(family: family, profiles: profiles, record: serverRecord,
                                                   extras: gate.extras, code: code)
                        if memberPausedKeptStars != kept { memberPausedKeptStars = kept }
                    }
                }
            case .member:
                return try await performMemberSync(family: family, profiles: profiles, context: context,
                                                   code: code, serverRecord: serverRecord, gate: gate)
            case .creator:
                // 1.17 第 6a 個 PR：建立者路線（規格 §3.2 的八個步驟）。
                return try await performCreatorSync(family: family, profiles: profiles, context: context,
                                                    code: code, serverRecord: serverRecord, gate: gate)
            }
            // 1.17 第 6a 個 PR（設計 §7.1 C）：state-only 發布的輸入。只有「釘住的建立者＝自己、
            // 記錄的建立者＝自己」而且這一輪有要寫的 extSyncState 時才非 nil；其餘情況——含開關
            // 從沒開過的家庭、成員、拿不到身分——恆為 nil，下面 1.16 的那一段一個位元都不多寫。
            let creatorStateWrite: ExtSyncState? = gate.isVerifiedCreator ? gate.creatorStateWrite : nil

            var attempt = 0
            while true {
                // ---- 2. Decode + version gate ----------------------------
                if let record = serverRecord {
                    guard let data = record.dataJSON else { throw SyncError.invalidData }
                    if SnapshotVersionProbe.isFromNewerApp(data) {
                        // Written by a newer app — do NOT apply, do NOT upload
                        // (uploading would destroy data fields we can't parse).
                        syncBlockedNeedsUpgrade = true
                        return false
                    }
                    guard let remote = try? JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data) else {
                        // Unparseable/corrupt payload of a version we should
                        // understand: don't apply, and don't overwrite either —
                        // keep it for diagnosis rather than destroy evidence.
                        syncError = String(localized: "雲端資料無法解析，已暫停同步（版本 \(SnapshotVersionProbe.version(of: data) ?? -1)）")
                        return false
                    }
                    // ---- 3. Merge into local store (silent) --------------
                    // WP2（稽核 snapshot A13）：fetch 期間家庭可能已經換了（離開、清除、刪除整個
                    // 家庭會先清代碼）或被刪掉——不要把遠端資料合併進已經不在的 Family。
                    guard Self.mayStillMerge(family: family, code: code) else { return false }
                    // 1.17.4 第 3 項 3a（開關關閉也做，指揮官決定）：同一個 Apple ID 上 ≤1.7 寫的 v3 → 記下它的識別碼。
                    // 這條路線不問身分：只認伺服器回的 `__defaultOwner__`（＝這台登入的 Apple ID），`gate.me` 有值時才比實名。
                    LegacyAlertMimic.learn(from: record, me: gate.me, ownDeviceName: deviceIdentifier, code: code)
                    try SnapshotMergeService.mergeRemote(remote, into: family, context: context)
                    lastDownloadSyncTime = Date()
                }
                syncBlockedNeedsUpgrade = false

                // ---- 4. Upload merged state (conditional save) -----------
                // Re-export AFTER the merge so the upload carries the union.
                let mergedSnapshot = FamilySnapshotData(from: family, profiles: family.profiles ?? profiles)
                // 1.17 的 ext 那一半（第 6a 個 PR 的 state-only、實測前必修 E 的雜湊、實測前必修第三輪必修二的結算：這台
                // outbox 裡效果已經在這次上傳的事件同一次寫入記進 A）先準備好——結算可能把某幾個小孩的星星群組改成帳本的值，
                // dataJSON 要在那之後才編碼。記錄上從沒有 extEpoch、也沒有要寫的開關（開關從沒開過的家庭）→ nil：上傳的
                // 快照與寫出去的 key 都和 1.16 一個位元都不差。衝突重試時 `serverRecord` 已換成較新的那一版，這一段跟著重算。
                let legacyExt = serverRecord.flatMap {
                    legacyUploadExtras(record: $0, stateWrite: creatorStateWrite, snapshot: mergedSnapshot, code: code)
                }
                let jsonData = try JSONEncoder.snapshotEncoder.encode(legacyExt?.snapshot ?? mergedSnapshot)
                // 1.17：家庭資料大小預警（不阻擋，照樣上傳）。只在警告剛出現時印一次；
                // log 不帶家庭代碼（代碼等於加入家庭的憑證）。
                let sizeWarning = FamilySnapshotSizeCheck.shouldWarn(byteCount: jsonData.count)
                if sizeWarning && !familyDataSizeWarning {
                    print("[FamilySync] family snapshot is \(jsonData.count) bytes (\(FamilySnapshotSizeCheck.level(byteCount: jsonData.count))); CloudKit record limit is \(FamilySnapshotSizeCheck.recordLimitBytes) bytes")
                }
                familyDataSizeWarning = sizeWarning

                // Race guard — deleteAllData clears familyCode before tearing
                // down; a late in-flight sync must not resurrect the family.
                guard UserDefaults.standard.string(forKey: "familyCode") == code else { return false }

                let isNewRecord = serverRecord == nil
                // 1.16 的四個 key，一次 save。`base:` 一定要傳這一輪讀回來的那一筆——
                // gateway 靠它把伺服器回來的 CKRecord 原件送回去，這一版不認得的欄位
                // 才不會在條件寫入時被清掉（規格 §2.7）。
                var fields: [String: FamilyFieldValue] = [
                    "familyCode": .string(code),
                    "dataJSON":   .data(jsonData),
                    "updatedAt":  .date(Date()),
                    // 1.17.4 第 3 項 3a：學到同一個 Apple ID 上 ≤1.7 的識別碼時寫它（只動這一欄的值，見 `LegacyAlertMimic`）。
                    "deviceName": .string(LegacyAlertMimic.recordDeviceName(code: code, own: deviceIdentifier))
                ]
                // 1.17 第 6a 個 PR（設計 §7.1 C）：state-only 發布；實測前必修 E（規格 §7.3 最後一條、§4.7）：記錄上
                // 已經有 extEpoch 時 1.16 寫入也維護 extDataHash 與 extStarsWritten；實測前必修第三輪（必修二）：這台
                // outbox 的結算和 dataJSON 同一次寫入。`legacyExt` 為 nil（開關從沒開過、或結算交代不出來而要留給
                // §4.7 標出來）時這一段不執行，寫出去的仍然只有 1.16 的四個 key。
                if let legacyExt {
                    for (key, value) in legacyExt.fields(dataJSON: jsonData) {
                        fields[key] = value
                    }
                }

                do {
                    // default policy: fails on stale change tag
                    _ = try await gateway.saveFamilyRecord(base: serverRecord, name: recordName, fields: fields)
                    lastSyncTime = Date()
                    memberUploadNotAllowed = false
                    // 必修二：寫入成功之後才動本機（先寫成功再改本機，§4.3）——上傳時星星群組被改成帳本的值的小孩，
                    // 本機拿掉同一筆差額。沒有改寫（絕大多數情況，含開關從沒開過的家庭）時這一行什麼都不做。
                    if let rewrites = legacyExt?.settlement?.rewrites, !rewrites.isEmpty {
                        finishLegacyRewrites(rewrites, family: family, profiles: profiles, context: context, code: code)
                    }
                    // 雙向開啟 G5：這一次寫入把開關寫開（第一次打開、或換世代重開）——下一輪才走建立者路線（讀成員、
                    // 發現查詢），補跑一輪。寫關不必補（下一輪一樣是 1.16 路線）。
                    if legacyExt?.stateOnly == true, creatorStateWrite?.on == true {
                        stateChangeFollowUp = true
                    }
                    if isNewRecord {
                        // WP1：這台建立了 family-<code>（新家庭第一次上傳、或建立者修復）——
                        // 釘住自己是建立者（還沒釘才寫）。
                        let me = await currentUserRecordName()
                        FamilyCreatorPin.pinIfAbsent(me, code: code)
                    }
                    return true
                } catch let error as FamilyCloudError where error.code == .serverRecordChanged {
                    // Someone uploaded between our fetch and save. Take their
                    // copy, merge again, save again — bounded retries.
                    attempt += 1
                    guard attempt <= Self.maxConflictRetries, let fresher = error.serverRecord else {
                        throw error
                    }
                    serverRecord = fresher
                    await pinCreator(of: fresher, code: code)
                    continue
                } catch let error as FamilyCloudError {
                    // 1.17：用代碼加入的家長寫回被拒＝預期中的狀態，不是錯誤（下載與合併已經做完）。
                    // 其他錯誤照 1.16 往外丟，由下面的一般錯誤處理接。
                    if await isMemberUploadRejection(error, code: code) {
                        // 問 Apple ID 的 await 期間 MainActor 可重入：家庭可能已經被離開／清除／刪除，
                        // 這時不要再把旗標設回去（和上面的 race guard 同一種檢查）。
                        guard UserDefaults.standard.string(forKey: "familyCode") == code else { return false }
                        memberUploadNotAllowed = true
                        return false
                    }
                    throw error
                }
            }
        } catch let error as FamilyCloudError where error.code == .serverRejectedRequest {
            // CloudKit Production schema not yet deployed — developer action needed.
            syncError = String(localized: "雲端服務設定中，請稍後再試或聯絡開發者")
        } catch {
            syncError = String(localized: "同步失敗：\(error.localizedDescription)")
        }
        return false
    }

    /// 1.17（規格 §2.2、§7.3；SYNC_PR3_DESIGN.md §5.5、SYNC_PR5_DESIGN.md §3.1）：
    /// 把「全家雙向狀態」與「這台的角色」算出來。
    ///
    /// 三個刻意的限制，合起來就是「開關關閉時行為和 1.16 完全相同」的保證：
    /// 1. **同步函式**：只讀本機快取（`AppConfigCache`，UserDefaults），完全不碰 CloudKit、
    ///    不問 Apple ID。開關關閉時一輪同步的呼叫序列仍然是「讀標記 → 讀家庭 → 條件寫入」，
    ///    而且**一個新的 await 都沒有**（每多一個就多一段 `@MainActor` 重入窗口，F15）；
    /// 2. 身分解析留給 `resolveMemberRoute`，只有 `effectiveOn` 為真才會被呼叫；
    /// 3. 開關關閉而且 ext* 沒有異常時，連 log 都不印。
    ///
    /// 實測前必修 A：本機除錯覆寫（§7.3 最後一列）也在這裡讀——`debugOverrideReading()` 只讀 UserDefaults
    /// 與事先讀好的環境／身分，仍然不多任何 await。覆寫同時決定 `effectiveOn` 與建立者要寫的開關／generation。
    /// 讀不到環境或身分（`.notReady`）時回 `overrideNotReady`，`performSync` 整輪不做。
    private func noteFamilySyncGate(serverRecord: FamilyRecordDTO?, code: String) -> FamilySyncGateState {
        let override = debugOverrideReading()
        let decoded = serverRecord.map { FamilyRecordExtras.decode(from: $0) }
        // 同步實驗室的「ext 那一行」（實測前必修第二輪建議三）：這次開 App 最後讀到的記錄與時間。
        // 覆寫還沒就緒、整輪不做的那一輪也更新——記錄已經讀回來了，這一行正是那時候要看的。
        // 只在記憶體；不影響這一輪的任何判斷與寫入。
        lastFamilySwitchReading = FamilySwitchReading(extras: decoded?.extras, readAt: Date())
        guard override != .notReady else { return FamilySyncGateState(overrideNotReady: true) }
        guard let serverRecord, let decoded else { return FamilySyncGateState() }
        let (extras, decodeIssues) = decoded
        let cache = AppConfigCache.load()
        // 雙向開啟 G5：記下這一輪判斷開關用的快取；AppConfig 之後讀回不同的值時補一輪（`requestSyncIfAppConfigChanged`）。
        lastGateAppConfigInputs = AppConfigGateInputs(cache: cache)
        // 實測前必修第三輪（必修一）：重開防護只對建立者裝置生效（`isCreatorDevice`）。成員選強制開啟時照原本的
        // 成員路線走——成員的事件只經過帳本進家庭資料，不會被重複套用。
        let creatorDevice = isCreatorDevice(serverRecord: serverRecord, code: code)
        // 實測前必修第二輪（建議一）：覆寫＝開、記錄上是關、而且關閉之後還沒換過世代 → 這一台（建立者）也當成關閉。
        // 否則覆寫會讓這台照樣走建立者路線，用沒換過的 epoch 把 outbox 裡的舊事件再套一次。
        let overrideBlocked = AppConfigSwitch.overrideReopenBlocked(
            debugOverride: override.overrideValue,
            current: extras.syncState,
            currentEpoch: extras.epoch,
            verifiedConfig: cache?.verifiedConfig,
            lastKnownGeneration: cache?.lastKnownGeneration,
            isCreatorDevice: creatorDevice
        )
        let effectiveOn = AppConfigSwitch.effectiveOn(
            extSyncState: extras.syncState,
            verifiedConfig: cache?.verifiedConfig,
            isFresh: cache?.isFresh() ?? false,
            lastKnownMinBuild: cache?.lastKnownMinBuild,
            thisBuild: AppConfigSwitch.currentBuild,
            debugOverride: overrideBlocked ? false : override.overrideValue,
            appConfigEverRead: cache != nil
        )
        // 1.17 第 6a 個 PR（設計 §7.1 B）：建立者這一輪要不要把 AppConfig 寫進 extSyncState。
        // 純函式、同一份快取、不多一段重入窗口。「記錄上沒有 extSyncState 而 AppConfig 是關閉」→ nil，
        // 所以開關從沒開過的家庭在這裡拿到的仍然是 route＝.legacy、什麼都不寫。
        // 實測前必修 A：有覆寫時開關與 generation 由覆寫決定（覆寫＝關、記錄上沒有 extSyncState → 仍是 nil）；
        // generation 一律不小於記錄上的。
        // 實測前必修第二輪（建議一）：由關轉開時，關閉之後沒換過世代就不寫（`reopenBlocked`，開關維持關閉）。
        let stateDecision = AppConfigSwitch.creatorStateDecision(
            verifiedConfig: cache?.verifiedConfig,
            isFresh: cache?.isFresh() ?? false,
            current: extras.syncState,
            thisBuild: AppConfigSwitch.currentBuild,
            debugOverride: override.overrideValue,
            lastKnownGeneration: cache?.lastKnownGeneration,
            currentEpoch: extras.epoch
        )
        // 同步實驗室的紅字（「先在 Console 把 generation 加 1」）只在建立者裝置出現：成員選強制開啟不會被擋，
        // AppConfig 那一條的「不寫開」本來就只有建立者寫得了開關，成員看到那句話也做不了什麼（必修一）。
        let reopenBlocked = creatorDevice && (stateDecision.reopenBlocked || overrideBlocked)
        if switchReopenBlocked != reopenBlocked { switchReopenBlocked = reopenBlocked }
        let creatorStateWrite = stateDecision.write
        var state = FamilySyncGateState(route: .legacy, extras: extras, effectiveOn: effectiveOn, me: nil,
                                        creatorStateWrite: creatorStateWrite)
        guard effectiveOn || creatorStateWrite != nil || !decodeIssues.isEmpty else { return state }
        state.route = FamilySyncRoute.decide(
            effectiveOn: effectiveOn,
            pinnedCreator: FamilyCreatorPin.pinned(code: code),
            recordCreatorResolved: nil,
            me: nil
        )
        // log 不帶家庭代碼（代碼等於加入家庭的憑證），也不帶任何 Apple ID。
        let issues = decodeIssues.isEmpty ? "" : " issues=[\(decodeIssues.joined(separator: "; "))]"
        print("[FamilySync] effectiveOn=\(effectiveOn) epoch=\(extras.epoch == nil ? "none" : "set")\(issues)")
        return state
    }

    /// 實測前必修第三輪（必修一）：這台是不是建立者裝置——釘住的建立者＝這台，而且記錄的建立者（`__defaultOwner__`
    /// 解析後）＝這台，也就是 `resolveMemberRoute` 的 `isVerifiedCreator`、會走建立者路線的那一種。
    ///
    /// 閘門是同步函式（不多任何非同步等待，F15），身分只能用事先讀好的 `debugOverrideContext.userRecordName`：存過覆寫值
    /// 而且讀齊了才有（覆寫讀到 `.value(true)` 時一定有），打開同步實驗室時也會讀一次。讀不到身分 → false：
    /// 不擋（覆寫的重開防護只對確定是建立者的裝置生效），也不顯示「要先加 generation」的紅字。AppConfig 那一條的
    /// 「不寫開」不靠這個判斷——開關本來就只有建立者寫得了（`creatorStateDecision` 照舊）。
    private func isCreatorDevice(serverRecord: FamilyRecordDTO, code: String) -> Bool {
        guard let me = debugOverrideContext.userRecordName, !me.isEmpty,
              let pinned = FamilyCreatorPin.pinned(code: code), pinned == me else { return false }
        return AppleIDRelation.resolvedName(serverRecord.creatorUserRecordName, currentUserName: me) == me
    }

    /// 只有 `effectiveOn` 為真才會走到這裡：問一次這台的 userRecordName（唯一多出來的
    /// 網路呼叫），把 PR3 寫死的兩個 nil 真的填進 `FamilySyncRoute.decide`。
    private func resolveMemberRoute(_ gate: FamilySyncGateState,
                                    serverRecord: FamilyRecordDTO?,
                                    code: String) async -> FamilySyncGateState {
        var gate = gate
        gate.me = await currentUserRecordName()
        let pinnedCreator = FamilyCreatorPin.pinned(code: code)
        let recordCreator = AppleIDRelation.resolvedName(serverRecord?.creatorUserRecordName,
                                                         currentUserName: gate.me)
        gate.route = FamilySyncRoute.decide(
            effectiveOn: gate.effectiveOn,
            pinnedCreator: pinnedCreator,
            recordCreatorResolved: recordCreator,
            me: gate.me
        )
        // 1.17 第 6a 個 PR：state-only 發布（設計 §7.1 C）看的是「釘住的建立者＝自己而且記錄的
        // 建立者＝自己」，不看 `effectiveOn`——`route == .creator` 多了 `effectiveOn` 這個前提。
        if let me = gate.me, !me.isEmpty, let pinnedCreator, !pinnedCreator.isEmpty {
            gate.isVerifiedCreator = (pinnedCreator == me && recordCreator == me)
        }
        // 開關由 AppConfig 打開、建立家庭的那支手機還沒寫出 extSyncState、這台是成員 → 設定頁要講「等建立家庭的
        // 那支手機」。用的都是上面已經拿到的值，不多任何呼叫；旗標在 `noteTwoWaySyncRoute` 才落地。
        gate.awaitsCreatorSwitchOn = FamilySyncRoute.memberAwaitsCreatorSwitchOn(
            effectiveOn: gate.effectiveOn,
            recordSyncState: gate.extras.syncState,
            stateWrite: gate.creatorStateWrite,
            pinnedCreator: pinnedCreator,
            recordCreatorResolved: recordCreator,
            me: gate.me
        )
        print("[FamilySync] route=\(gate.route.diagnosticName)")
        return gate
    }

    /// `@Observable` 的 setter 一律會通知觀察者（就算值沒變），所以**值真的改變才寫**——
    /// 開關關閉時這一行連一次寫入都不會發生。
    private func noteMemberSyncHalted(_ halted: Bool) {
        if halted {
            if !memberSyncHaltedPinMismatch { memberSyncHaltedPinMismatch = true }
        } else if memberSyncHaltedPinMismatch {
            memberSyncHaltedPinMismatch = false
        }
    }

    /// PR7 驗收（必修 5／6）：這一輪走到哪條路線。雙向路線記下來；回到 1.16 路線（開關關了、
    /// 或釘選不符而暫停）時收掉只屬於雙向路線的畫面狀態；拿不到身分、還沒釘住這類暫時狀態不動
    /// （下一輪就會恢復，中途把畫面收掉會一閃一閃）。
    ///
    /// `memberAwaitsCreatorSwitchOn`（`FamilySyncRoute.memberAwaitsCreatorSwitchOn`）：開關已經由 AppConfig
    /// 打開、建立家庭的那支手機還沒寫出 extSyncState、這台是成員。這時這台走的是 1.16 路線，設定頁的成員
    /// 狀態卡改講「建立家庭的那支手機更新到最新版後，才能開始雙向同步」（`memberWaitingForCreatorUpgrade`），
    /// 不然只剩 1.16 的中性說明、看不出要去更新那支手機。**一定要在 `clearTwoWayRouteStatus` 之後才設**：
    /// 1.16 路線每一輪都會經過它，先設的話同一輪就被清掉。清的那一步也跳過這個旗標，值沒變就不寫。
    /// 開關從沒開過的家庭這個參數恆為 false，和原本逐行相同。
    private func noteTwoWaySyncRoute(_ route: FamilySyncRoute, memberAwaitsCreatorSwitchOn: Bool = false) {
        switch route {
        case .member, .creator:
            if twoWaySyncRoute != route { twoWaySyncRoute = route }
        case .legacy, .haltedPinMismatch:
            if twoWaySyncRoute != nil { twoWaySyncRoute = nil }
            clearTwoWayRouteStatus(keepingMemberWaitingForCreator: memberAwaitsCreatorSwitchOn)
            if memberAwaitsCreatorSwitchOn, !memberWaitingForCreatorUpgrade { memberWaitingForCreatorUpgrade = true }
        case .waitingForIdentity, .waitingForPin:
            break
        }
    }

    /// 回到 1.16 路線時，把**只有雙向路線會設**的畫面狀態收回初始值。
    ///
    /// 這些狀態只有 `performMemberSync`／`performCreatorSync` 會設，而開關關閉時那兩條路線不跑——
    /// 不收的話，畫面會一直停在關閉前那一刻：§6 檢視入口（甚至 ParentTabView 的自動全螢幕）會在
    /// 開關關閉之後讓家長「開始雙向同步」、成員狀態卡還寫著「已送出，等合併」、「家庭成員」入口還在。
    ///
    /// * **只改記憶體**、值沒變就不寫：開關從沒開過的家庭每一個都是初始值，一行都不會寫。
    /// * 不在這裡的：`memberPausedStarEvents`（S12）與 `memberSyncHaltedPinMismatch` 本來就是 1.16
    ///   路線上的提示；刪除相關（延遲清單、刪除紀錄、橫幅、最近刪除）、舊版覆寫與重建卡有自己的
    ///   持久層與既有守門（PR6b／PR7 設計），這裡不改它們的行為。
    /// * `keepingMemberWaitingForCreator`：這一輪成員仍在等建立家庭的那支手機寫出開關（`noteTwoWaySyncRoute`
    ///   接著會設這個旗標），這裡就不清它，免得同一輪先清再設。
    private func clearTwoWayRouteStatus(keepingMemberWaitingForCreator: Bool = false) {
        if memberWaitingForCreatorUpgrade, !keepingMemberWaitingForCreator { memberWaitingForCreatorUpgrade = false }
        if memberRemovedFromFamily { memberRemovedFromFamily = false }
        if memberNeedsActivationReview { memberNeedsActivationReview = false }
        if memberUploadState != .idle { memberUploadState = .idle }
        if memberRosterStatus != nil { memberRosterStatus = nil }
        if memberRecordDiagnostic != nil { memberRecordDiagnostic = nil }
        if memberClockAheadBy != nil { memberClockAheadBy = nil }
        memberLastWrite = nil
        if memberExpiredStarEvents != 0 { memberExpiredStarEvents = 0 }
        if memberCreatorQuiet != nil { memberCreatorQuiet = nil }
        if memberLateBonusEvents != 0 { memberLateBonusEvents = 0 }
        if memberSkippedStarEvents != 0 { memberSkippedStarEvents = 0 }
        if creatorRoster != nil { creatorRoster = nil }
        if creatorMembersNeedingUpgrade != 0 { creatorMembersNeedingUpgrade = 0 }
        if creatorStoppedAbsorbing { creatorStoppedAbsorbing = false }
        if creatorRefusedAtCapacity != 0 { creatorRefusedAtCapacity = 0 }
        if creatorExpiredStarEvents != 0 { creatorExpiredStarEvents = 0 }
        if memberPendingDeletions != 0 { memberPendingDeletions = 0 }
        if !creatorPendingConfirmations.isEmpty { creatorPendingConfirmations = [] }
    }

    /// 一輪同步算出來的分流依據。`me` 只有在 `effectiveOn` 為真（或這一輪有 `creatorStateWrite`）
    /// 時才會被填。
    private struct FamilySyncGateState {
        var route: FamilySyncRoute = .legacy
        var extras = FamilyRecordExtras()
        var effectiveOn = false
        var me: String?
        /// 1.17 第 6a 個 PR（設計 §7.1 B）：這一輪要寫進 extSyncState 的值；nil＝不必改。
        /// 只有釘住的建立者用得到（`isVerifiedCreator`）。
        var creatorStateWrite: ExtSyncState?
        /// 釘住的建立者＝自己而且記錄的建立者＝自己（`resolveMemberRoute` 填）。
        /// 和 `route == .creator` 的差別：後者還要求 `effectiveOn`；state-only 發布（§7.1 C）看這個。
        var isVerifiedCreator = false
        /// 成員在等建立家庭的那支手機寫出開關（`FamilySyncRoute.memberAwaitsCreatorSwitchOn`；
        /// `resolveMemberRoute` 填，只有開關由 AppConfig 打開、記錄上還沒有 extSyncState 時才可能是 true）。
        var awaitsCreatorSwitchOn = false
        /// 實測前必修 A (a)：這台存過本機除錯覆寫，環境或身分卻還沒讀到——這一輪不能判斷開關，整輪不做。
        var overrideNotReady = false
    }

    private var memberStore: MemberRecordStore { MemberRecordStore(gateway: gateway) }

    /// §6 的檢視畫面（`MemberActivationView`）要用的協調器。gateway 仍然關在這個類別裡，
    /// 畫面拿到的只是一個已經接好線的值。
    func makeActivationCoordinator(code: String) -> MemberActivationCoordinator {
        MemberActivationCoordinator(code: code, gateway: gateway, deviceTag: memberDeviceTag)
    }

    /// §3.5 的離開／清除流程。
    /// 1.17.3（P2-1 D4）：outbox 用這個服務正在用的那一份（正式路徑兩者都是 `.default()`；測試注入暫存目錄時，盤點與
    /// 清除才看得到同一份），並帶這台的代號——同一個 Apple ID 還有別台時只摘自己的代號，記錄留給它們。
    func makeDeparture(code: String) -> MemberDeparture {
        MemberDeparture(code: code, gateway: gateway, outbox: starOutbox, deviceTag: memberDeviceTag)
    }

    /// §5.3「最近刪除」的模型：journal／vault／鏡像都是這個服務正在用的那幾份（同一棵目錄樹）。
    func makeRecentDeletionsModel(code: String) -> RecentDeletionsModel {
        RecentDeletionsModel(code: code, deletionStore: deletionStore, creatorStore: creatorStore,
                             device: deviceIdentifier)
    }

    /// 總覽橫幅關閉：這幾筆之後不再顯示（`seenBanners`）。
    func dismissNewDeletionBanner() {
        guard let banner = creatorNewDeletionBanner else { return }
        if let code = familyStatusCode, !code.isEmpty {
            deletionStore.markBannerSeen(banner.keys, code: code)
        }
        creatorNewDeletionBanner = nil
    }

    /// 「最近刪除」的入口要不要顯示：建立者路線跑過至少一輪（`<code>.deletions.json` 存在）。
    /// 純讀檔存在性檢查，開關關閉的家庭永遠是 false。
    func hasRecentDeletionsEntry(code: String) -> Bool {
        deletionStore.exists(code: code)
    }

    /// 1.17 PR7（§3.4／§3.5）：家長在「家庭成員」頁按下決定（允許／不允許／移除／重新允許）。
    /// `proof` 只有通過家長 PIN 才鑄造得出來（`ParentPINProof.verify`）——型別層面擋住
    /// 「忘了驗 PIN 就改名單」。進佇列而不當場改：名單的正本在 `extRosterJSON`，只有
    /// 建立者發布那一次條件寫入改得動（`FamilyRoster.apply` 在 planner 裡跑）。
    /// 呼叫端接著自己 `sync(...)` 讓決定盡快送出。
    func enqueueRosterDecision(_ decision: FamilyRoster.Decision, memberId: String, proof: ParentPINProof) {
        pendingRosterDecisions.append(CreatorRosterChanges.Decision(decision, memberId: memberId, proof: proof))
    }

    /// 這位成員有還沒送出的決定嗎（「家庭成員」列顯示「還沒送出」）。
    func hasPendingRosterDecision(memberId: String) -> Bool {
        pendingRosterDecisions.contains { $0.memberId == memberId }
    }

    /// 1.17 PR7（§3.4 交接項 (1)）：下一輪建立者同步的發現查詢改用這個觸發（不受 10 分鐘節流）。
    /// 只記「最強的一個」：manualSync／memberScreen 蓋過 nil；已經有就不降級。
    /// 開關關閉時呼叫它無害——`performCreatorSync` 沒有呼叫點，觸發永遠不會被消化，
    /// 也不會多打任何一次 CloudKit（呼叫端本來就包在 `creatorRoster != nil` 之內）。
    func requestMemberDiscovery(_ trigger: MemberDiscoveryThrottle.Trigger) {
        guard trigger != .syncRound else { return }
        pendingDiscoveryTrigger = trigger
    }

    // MARK: - PR7 §2 四種確認卡的家長決定

    /// 卡片按鈕共用的「家長選擇轉成 `adj:` 事件」（§4.7、§4.8：走 ledger 的一般套用流程，
    /// 絕不直接改值）。回 false ＝ 沒有記錄成（記錄器未啟用或寫入失敗），**呼叫端不能
    /// 當作成功收尾**（§2.1 不清偵測紀錄、§2.2 不記 decidedAt）。
    ///
    /// 沒有伴隨的 model 改動，所以 record 之後立刻 commit（不等安全網的延遲 commit），
    /// 事件馬上進 committed、下一輪同步就會發布。
    private func recordCardAdjustment(childId: UUID, dCur: Int, dTot: Int) -> Bool {
        let outcome = StarEventRecorder.shared.record { session in
            StarEvent.general(src: StarEventSource.adjustment(), child: childId,
                              dCur: dCur, dTot: dTot, ep: session.epoch, by: session.by)
        }
        guard outcome == .recorded else { return false }
        StarEventRecorder.shared.commit()
        return true
    }

    /// §2.1 舊版覆寫卡：家長對一個小孩做完決定。`keepCurrent` 只清偵測紀錄；
    /// ［改成 N］／［手動輸入］記 `adj:` 事件（差額＝目標值 − 目前 canonical 值），
    /// 記錄失敗時**偵測紀錄保留**（卡片還在，家長可以再按）。呼叫端接著自己 `sync(...)`。
    @discardableResult
    func resolveLegacyOverwrite(childId: UUID, code: String, choice: LegacyOverwriteChoice,
                                proof: ParentPINProof) -> Bool {
        _ = proof   // 型別層面的 PIN 閘：只有 ParentPINGateSheet 鑄造得出來。
        let state = LegacyOverwriteStore.load(code: code)
        guard let entry = state.children[childId.uuidString.uppercased()] else { return false }
        if let delta = choice.adjustment(for: entry) {
            guard recordCardAdjustment(childId: childId, dCur: delta.dCur, dTot: delta.dTot) else {
                return false
            }
        }
        LegacyOverwriteStore.clearChild(childId, code: code)
        return true
    }

    /// §2.2 §4.8 卡［加進家庭］：把**這台交代不出來的那一部分**（本機 − 出處，
    /// `UnexplainedStarCard.addableDelta`）轉成 `adj:` 事件。
    ///
    /// **PR7 驗收必修 1**：金額不是旗標上的「本機 −（canonical＋待套用）」——那個差額會把
    /// 「自己已經被套用過的事件」的殘留一起算進去，照它加就是把已在 A 的事件再加一次。
    /// 算不出安全的金額（沒有出處、差額全是自己的殘留、同 Apple ID 還有會自己送星星的裝置）
    /// 就回 false、什麼都不記（畫面上那張卡本來就只給［以家庭資料為準］）。
    ///
    /// 記成事件之後：
    ///   * 記 `decidedAt`：卡片不再出現、也不能按第二次（每按一次都是一筆新事件＝星星加兩次）；
    ///   * 出處記成現在的本機值（別台的那一份現在也有事件交代了）：下一輪重算看到本機值＝出處，
    ///     直接採用「canonical ＋ 待套用（含這筆 adj）」，自己的殘留一起收掉，旗標照既有規則清。
    ///     **不在這裡改本機值**（「事件還沒套用」的窗口裡覆寫，會把剛決定要加的星星又退掉）。
    @discardableResult
    func addUnexplainedDiffToFamily(childId: UUID, code: String, profiles: [UserProfile],
                                    proof: ParentPINProof) -> Bool {
        _ = proof
        var diffs = UnexplainedStarStore.load(code: code)
        guard var diff = diffs[childId], diff.decidedAt == nil,
              // 1.17.6 C-P1-2：同 id 多列時取目前的那一列，不寫到合併後的孤兒列。
              let child = profiles.filter({ $0.role == .child }).liveRow(id: childId)
        else { return false }
        let local = StarsValue(of: child)
        guard let delta = UnexplainedStarCard.addableDelta(
            local: local, recorded: SelfWrittenStars.load(code: code)[childId],
            siblingWriterKnown: StarSiblingWriters.isKnown(code: code)) else { return false }
        guard recordCardAdjustment(childId: childId, dCur: delta.cur, dTot: delta.tot) else { return false }
        diff.decidedAt = Date()
        diffs[childId] = diff
        UnexplainedStarStore.save(diffs, code: code)
        SelfWrittenStars.record([childId: local], code: code)
        return true
    }

    /// §2.2 §4.8 卡［以家庭資料為準］：把小孩覆寫成 `canonicalPlusPending`（含它的時鐘）
    /// ＋清旗標＋記出處（SelfWritten）。這是規格明文「直接照 §4.3 覆蓋」的唯一直接改值點，
    /// 而且值就是重算值本身。
    @discardableResult
    func adoptCanonicalStars(childId: UUID, code: String, profiles: [UserProfile],
                             context: ModelContext, proof: ParentPINProof) -> Bool {
        _ = proof
        var diffs = UnexplainedStarStore.load(code: code)
        guard let diff = diffs[childId],
              // 1.17.6 C-P1-2：同 id 多列時取目前的那一列，不寫到合併後的孤兒列。
              let child = profiles.filter({ $0.role == .child }).liveRow(id: childId)
        else { return false }
        let target = diff.canonicalPlusPending
        child.currentStars = target.currentStars
        child.totalStarsEarned = target.totalStarsEarned
        child.starsUpdatedAt = target.starsUpdatedAt
        do {
            try context.save()
        } catch {
            context.rollback()
            return false
        }
        // 寫入點 (c)：存檔成功之後才清旗標、記出處。
        diffs[childId] = nil
        UnexplainedStarStore.save(diffs, code: code)
        SelfWrittenStars.record([childId: target], code: code)
        return true
    }

    /// §2.3 舊世代事件卡：家長對一批事件按［套用］／［略過］。決定記在
    /// `CreatorSyncStore`（綁 epoch，再換世代自動作廢）→ 下一輪 `loadApprovals` 進 planner
    /// → applied 走 `approvedOldGenerationIds` 套用、skipped 寫進 `extDecidedStarEvents`。
    /// 呼叫端接著自己 `sync(...)`。
    @discardableResult
    func recordOldGenerationDecision(ids: Set<UUID>, decision: DecidedStarEventSet.Decision,
                                     proof: ParentPINProof) -> Bool {
        _ = proof
        guard !ids.isEmpty, let code = familyStatusCode, !code.isEmpty,
              let epoch = creatorEpoch, !epoch.isEmpty else { return false }
        guard creatorStore.recordDecision(ids, decision: decision, code: code, epoch: epoch) else {
            return false
        }
        // 卡片立即收掉這幾筆；下一輪 planner 讀了決定之後它們也不會再進 needsConfirmation。
        creatorPendingConfirmations.removeAll { ids.contains($0.id) }
        return true
    }

    /// 實測前必修 C＋F30：獎勵管理「待處理兌換請求」那一列的「拒絕」要不要反灰（nil＝可以拒絕）。
    /// 在建立者路線上只看記憶體裡的舊世代卡（和之前相同）；其他時候（開關關閉、釘選不符、這次開 App 還沒跑完
    /// 一輪）加看持久清單 `RedemptionDenyHold`——關閉期間記錄器停著，拒絕的退回不會變成事件（規格 §9 F30）。
    /// 開關從沒開過的家庭兩個來源都是空的，恆為 nil。
    func redemptionDenyBlock(redemptionId: UUID) -> RedemptionDenyGate.Block? {
        let code = UserDefaults.standard.string(forKey: "familyCode") ?? ""
        // 「暫停中」的說明：這次開 App 已經讀過家庭記錄（跑過一輪），而且上一輪不在雙向路線上
        // （開關關閉那一輪、關閉期間、釘選不符）。還沒跑完一輪（冷啟動）就照卡片那一種說明。
        return RedemptionDenyGate.block(redemptionId: redemptionId,
                                        pendingConfirmations: creatorPendingConfirmations,
                                        heldSpendIds: RedemptionDenyHold.load(code: code),
                                        onCreatorRoute: twoWaySyncRoute == .creator,
                                        syncPaused: lastFamilySwitchReading != nil && twoWaySyncRoute == nil)
    }

    /// §4.6 第 1 條資訊卡［知道了］（純告知，不改資料，所以不需要 PIN）。
    func acknowledgeExtrasRebuilt(code: String) {
        SeenExtrasRebuilt.acknowledge(code: code)
        creatorRebuiltNoticeEpoch = SeenExtrasRebuilt.pendingEpoch(code: code)
    }

    /// §2.4 夾到 0 橫幅的關閉（一次性；資訊卡不需要 PIN）。
    func dismissClampAlert(_ entry: DeletionLogEntry) {
        if let code = familyStatusCode, !code.isEmpty {
            deletionStore.markBannerSeen([entry.key], code: code)
        }
        creatorClampAlerts.removeAll { CreatorDeletionStore.bannerKey($0.key) == CreatorDeletionStore.bannerKey(entry.key) }
    }

    /// 這台在成員記錄 `activation.reviewedByDevice` 裡的代號（§6.4）。
    /// internal：§6 的檢視畫面與 `MemberRouteTests` 都要拿它，**不對外暴露 deviceIdentifier 原值**。
    var memberDeviceTag: String { MemberActivation.deviceTag(deviceIdentifier) }

    private static var appVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// 1.17 第 5 個 PR（規格 §3.1；SYNC_PR5_DESIGN.md §3.2）：成員路線。
    ///
    /// **每一條出口都是 `return false`**（§9 F12）：旅行共享的 owner 選舉只看
    /// `syncAndWait` 的回傳值（Services/TravelShare/TravelShareEngine.swift:76），
    /// 成員回 true 就等於把 owner 從建立者手上搶走。這個函式裡不會出現 `saveFamilyRecord`，
    /// 也不會出現 `return true`——`MemberRouteTests` 用原始碼比對把這兩件事釘住。
    private func performMemberSync(family: Family, profiles: [UserProfile], context: ModelContext,
                                   code: String, serverRecord: FamilyRecordDTO?,
                                   gate: FamilySyncGateState) async throws -> Bool {
        guard let record = serverRecord, let me = gate.me, !me.isEmpty else { return false }
        // §4.4 I5（PR7 驗收必修 6）：自己的事件出現在 A 或 extDecidedStarEvents 之後才從 outbox 移除，
        // 被略過的累計成一次性提示「家長略過了 N 筆」（§4.6）。**先移除、再過期**：已經套用或決定過的
        // 事件不會在 90 天後被當成「沒能傳回」。移除不影響這一輪的任何計算——⑥b 的 `mergeEvents`
        // 本來就會把它們濾掉。
        // 1.17.3（H4-4 3c）：本機 store 裡已經不在的小孩，他的事件被略過不算「家長略過了 N 筆」（移除照舊）。
        pruneResolvedMemberOutbox(code: code, extras: gate.extras,
                                  knownChildIds: Set((family.profiles ?? profiles).filter { $0.role == .child }.map(\.id)))
        // 1.17.2 H4-2：熱檔裡 committed 的事件搬進封存檔（每輪一次；加星的成本只看熱檔）。失敗只是下一輪再搬。
        try? starOutbox.consolidate(code: code)
        // 1.17.1 第二輪（D）：成員端**不再**把超過 90 天的自己事件移進 `expired`。它們還沒有結局（年齡由建立者以成員記錄的
        // 伺服器時間判，記錄每 30 天會重寫），照樣送、照樣算進顯示值，不是「沒能傳回」——那個提示換成「建立家庭的裝置已超過
        // N 天沒同步」（`memberCreatorQuiet`）。`expired` 裡舊版留下的事件照舊讀（提示與上傳都還看得到）。
        noteMemberOutboxNotices(code: code, extras: gate.extras)

        // ② 建立者還不是 1.17（沒有 extEpoch 或沒有名單）：不寫記錄、不記事件、不做 §6。
        guard let epoch = gate.extras.epoch, !epoch.isEmpty, let roster = gate.extras.roster else {
            memberWaitingForCreatorUpgrade = true
            StarEventRecorder.shared.deactivate(code: code)
            return false
        }
        memberWaitingForCreatorUpgrade = false

        // 版本閘門與解碼：語意逐字照 1.16 的那一段。
        guard let data = record.dataJSON else { throw SyncError.invalidData }
        if SnapshotVersionProbe.isFromNewerApp(data) {
            syncBlockedNeedsUpgrade = true
            return false
        }
        guard let remote = try? JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data) else {
            syncError = String(localized: "雲端資料無法解析，已暫停同步（版本 \(SnapshotVersionProbe.version(of: data) ?? -1)）")
            return false
        }

        // ④ 名單狀態。名單上沒有自己＝還在等核准（pending）。
        // 1.17.1 第二輪（M3）：**在 ③ 合併 canonical 之前**判斷 removed——以前先合併再判，被移出的
        // 成員每一輪仍單向吸收 canonical（含刪除標記；星星以 LWW 被蓋，記錄器已停、沒有重算保護），
        // 和「已被移出」頁寫的「之後不再和這個家庭同步」不符。
        let mine = roster.members.first { $0.memberId == me }
        let status = mine?.status ?? MemberRosterStatus.pending
        // PR7 §1.2：設定頁的成員狀態卡讀這個（pending＝「等建立者允許」）。只有這條路線會設。
        memberRosterStatus = status
        if status == MemberRosterStatus.removed {
            memberRemovedFromFamily = true
            memberUploadState = .idle
            syncBlockedNeedsUpgrade = false   // 版本閘門已經過了（同以前合併之後才判的狀態）
            // PR7 驗收必修 5：被移出之後不會再走到 ⑤，§6 檢視旗標要在這裡收掉——否則家長按了
            // ［保留離線副本］回到家長分頁，ParentTabView 會用上一輪殘留的旗標自動跳出檢視畫面。
            if memberNeedsActivationReview { memberNeedsActivationReview = false }
            StarEventRecorder.shared.deactivate(code: code)
            await retireMemberRecord(code: code, me: me, reason: .removed)
            return false
        }
        memberRemovedFromFamily = false

        // ③ 合併 canonical（1.16 原樣）；回傳值就是 hasLocalOnlyContent。
        guard Self.mayStillMerge(family: family, code: code) else { return false }
        let hasLocalOnlyContent = try SnapshotMergeService.mergeRemote(remote, into: family, context: context)
        // §4.8 出處寫入點 (e)：合併之後星星群組＝canonical 的小孩（多半是被 canonical 的較新值
        // 蓋掉的），本機值裡沒有別台的東西（merge 內部已存檔）。不記的話，③ 之後、⑥a 之前
        // （中間有 `locateMine` 的 await）家長再加一次星，出處會停在合併前的舊值，
        // ⑥a 就會把「被 canonical 蓋掉的那段差額」當成別台鏡射來的。
        Self.noteStarsMatchingCanonical(local: Self.localStars(of: family.profiles ?? profiles),
                                        canonical: remote, code: code)
        lastDownloadSyncTime = Date()
        syncBlockedNeedsUpgrade = false

        // ⑤ 找自己 Apple ID 的那一筆記錄（§2.4）。
        let store = memberStore
        let location = await store.locateMine(code: code, me: me)
        // F15：await 回來之後再確認一次（代碼沒換、家庭還在、這一輪沒被取消）。
        guard Self.mayStillMerge(family: family, code: code) else { return false }
        let existing: MemberRecordDTO?
        let recordName: String
        switch location {
        case .mine(let dto):
            existing = dto
            recordName = dto.recordName
        case .absent(let preferred):
            existing = nil
            recordName = preferred
        case .undecided(let reason):
            // 查詢失敗／離線：這一輪不寫記錄。**絕不**退回「用亂數後綴建新記錄」。
            memberRecordDiagnostic = reason
            return false
        }
        memberRecordDiagnostic = nil
        // WP-G（F31）：讀回的是這台上一次寫的那一版 → 用伺服器記下的時間再量一次時鐘偏差。
        if let last = memberLastWrite, let existing, existing.recordChangeTag == last.tag {
            memberClockAheadBy = MemberClockSkew.aheadBy(localWriteStartedAt: last.startedAt,
                                                         serverModifiedAt: existing.modificationDate)
        }

        // §6：這個 Apple ID 在目前世代還沒有 activation，或這台還沒完成檢視。
        // 檢視畫面（`MemberActivationView`：ParentTabView 自動跳出的全螢幕、設定頁可重新進入）
        // 完成之前，這台維持 1.16 的單向行為：不記事件、不寫記錄。
        let discarded = DiscardList.decode(existing?.discardedJSON)
        let generation = gate.extras.syncState?.generation ?? 0
        let deviceTag = MemberActivation.deviceTag(deviceIdentifier)
        let activationOnRecord = MemberActivation.decode(existing?.activation)
        // 「要不要檢視」只有一個判定（`MemberActivationPlanner.mode`，回 nil ＝不用）：
        // 同步這一側和畫面那一側各寫一份的話，只要有一邊多一個條件，就會變成
        // 「同步說要檢視、畫面說沒事」的死結——這台從此不寫記錄也不記事件。
        guard let activation = activationOnRecord,
              MemberActivationPlanner.mode(activation: activationOnRecord,
                                           generation: generation,
                                           deviceTag: deviceTag) == nil else {
            memberNeedsActivationReview = true
            memberUploadState = .waitingForReview
            // 1.17.1 第二輪（C）：③ 已經對齊、記錄器以目前世代啟用、只差 ④ 寫記錄時不停（新賺的星星要是事件）。
            if !MemberActivationPlanner.keepsRecordingWhileAwaitingRecord(MemberSyncState.load(code: code),
                                                                          epoch: epoch, generation: generation) {
                StarEventRecorder.shared.deactivate(code: code)
            }
            return false
        }
        memberNeedsActivationReview = false
        // §4.8 卡［加進家庭］的安全閘（`StarSiblingWriters`）：同一個 Apple ID 上還有另一台
        // 完成了 §6 檢視的 1.17——它的星星變動會寫成事件送出，鏡射進這台的那一份不能再加一次。
        if activation.reviewedByDevice.contains(where: { $0 != deviceTag }) {
            StarSiblingWriters.note(code: code)
        }

        // ⑥ 已啟用：記事件、匯出內容。
        StarEventRecorder.shared.activate(
            // §6.3：捨棄清單裡的小孩只在這台，他的星星變動不記事件。
            StarEventRecorder.Session(code: code, epoch: epoch, by: me,
                                      excludedChildIds: discarded.profileIds),
            generation: Int(generation),
            role: FamilySyncRoute.member.diagnosticName
        )
        // 1.17.2 X1（C2）：上傳超過 90 天、記錄上已經沒有、A／已決定也沒有的自己事件＝同一個 Apple ID 的另一台
        // 看過它的結局之後把它從記錄上拿掉（A 之後又修剪了）。不再送出，也不算進顯示值（規格 §4.4 I3）。
        // 走到這裡＝記錄就是自己的（.mine）、這台在目前世代的 activation 裡，兩者是同一條記錄血緣。
        // 記錄上的事件有任何一筆解不開時這一輪不做（不知道記錄上有什麼，寧可多送）。
        // 1.17.3（審查 P3-9）：先把舊版（1.17.0／1.17.1）移進 `expired` 的目前世代事件搬回 committed，記錄上有的以那一版的
        // 伺服器時間補記 upAt——它們從此和一般事件一樣受這條規則保護。只有舊版留下的才有，搬完之後這一步什麼都不做。
        reviveLegacyExpiredMemberEvents(code: code, epoch: epoch, existing: existing)
        pruneSiblingResolvedMemberOutbox(code: code, existing: existing, extras: gate.extras)
        // 1.17.1 第二輪（D）：90 天移進 `expired` 的目前世代事件照樣送、照樣算進顯示值（`expired` 只影響提示）——
        // 年齡由建立者以成員記錄的伺服器時間判，記錄上還帶著它們。1.17.3 起它們在上一步就搬回 committed；這裡照舊併入，
        // 是給「搬的那一次寫檔失敗」留的退路（這一輪照舊送，下一輪再搬）。
        let events = MemberRecordPlanner.mergeEvents(
            recorded: StarEvent.decodeList(existing?.starEventsJSON).events,
            outbox: StarEventRecorder.shared.pendingEvents()
                + starOutbox.expiredEvents(code: code).filter { $0.ep == epoch },
            applied: gate.extras.applied,
            decided: gate.extras.decided
        )

        let now = Date()
        // ⑥a 星星重算（§3.1 步驟 6a、§4.3 第二段、§4.8）。在 ⑥c 匯出之前做，
        // 送出去的快照才帶著重算後的值。
        recalculateLocalStars(family: family, profiles: profiles, context: context,
                              code: code, record: record, epoch: epoch, events: events,
                              extras: gate.extras, discarded: discarded, now: now)
        noteCreatorQuiet(family: family, profiles: profiles, record: record, epoch: epoch, events: events,
                         extras: gate.extras, discarded: discarded, now: now)
        let lateBonus = StarEventLedger.lateBonusEvents(events, now: now).count
        if memberLateBonusEvents != lateBonus { memberLateBonusEvents = lateBonus }

        // ⑥c 三件事，順序固定：剝旅行四欄 → 濾捨棄清單 → 夾時間戳。
        // `hiddenChildIds` 同時擋掉 PendingChildDeletions 與 §6.3 只在這台的小孩（整棵子樹）。
        let hidden = PendingChildDeletions.ids().union(discarded.profileIds)
        let exported = FamilySnapshotData(from: family, profiles: family.profiles ?? profiles,
                                          hiddenChildIds: hidden)
            .strippingTravelShare()
        let filtered = MemberSnapshotCodec.filtered(exported, discarding: discarded)
        let clamped = MemberSnapshotCodec.clampingTimestamps(filtered, to: now.addingTimeInterval(300))
        let payload = try MemberSnapshotCodec.encodedPayload(clamped)
        // ⑥d 排除星星群組與時間戳後和 canonical 的內容差異。canonical 算不出雜湊時
        // 一律當成「有差異」——誤判成有差異只是多寫一次，誤判成沒差異是資料送不出去。
        let canonicalHash = (try? MemberSnapshotCodec.comparableHash(remote.strippingTravelShare())) ?? ""
        let differsFromCanonical = (try MemberSnapshotCodec.comparableHash(clamped)) != canonicalHash
        // 1.17.1 第二輪 L5：名單還在等待允許 → 建立者不合併這台，這台的刪除只在這台生效；狀態卡講出筆數。
        let pendingDeletions = status == MemberRosterStatus.pending
            ? MemberMergeGate.unmergedDeletionCount(member: clamped, canonical: remote) : 0
        if memberPendingDeletions != pendingDeletions { memberPendingDeletions = pendingDeletions }

        // ⑦ 寫入決策（純函式）＋條件寫入。
        let inputs = MemberWriteInputs(
            recordName: recordName, code: code, me: me, existing: existing,
            rosterStatus: status, snapshot: payload, events: events, discarded: discarded,
            activation: activation, epoch: epoch, baseCanonicalAt: record.modificationDate,
            label: MemberRecordLabel.stored(code: code), appVersion: Self.appVersion,
            hasLocalOnlyContent: hasLocalOnlyContent,
            differsFromCanonical: differsFromCanonical,
            absorbedTagMatches: mine?.absorbedTag != nil && mine?.absorbedTag == existing?.recordChangeTag,
            now: now,
            // 1.17.2 H4-1：成員路線套上傳視窗（記錄一定小於 1 MB；沒送出的留在 outbox，下一輪再送）。
            appliesUploadWindow: true
        )
        let plan = MemberRecordPlanner.plan(inputs)
        let applied = gate.extras.applied
        let decided = gate.extras.decided
        let saved: MemberRecordDTO?
        let writeStartedAt = Date()
        do {
            saved = try await store.save(plan: plan, code: code, me: me,
                                         maxRetries: Self.maxConflictRetries) { fresher in
                // serverRecordChanged：重讀之後一定要重算——事件與捨棄清單要和記錄上
                // 較新的那一版取聯集（同一個 Apple ID 的別台可能剛寫過，§2.4）。
                var next = inputs
                next.existing = fresher
                next.recordName = fresher?.recordName ?? recordName
                next.events = MemberRecordPlanner.mergeEvents(
                    recorded: StarEvent.decodeList(fresher?.starEventsJSON).events,
                    outbox: events, applied: applied, decided: decided
                )
                next.discarded = DiscardList.decode(fresher?.discardedJSON).merged(with: discarded)
                // 1.17.3（審查 P2-A）：activation 也照較新的那一版——同一個 Apple ID 的另一台剛摘掉（離開）或剛加進來（§6.4）
                // 的代號都照記錄上的；那一版已經不是這一代、或沒有這台的代號時這一輪不寫（下一輪照記錄重判 §6）。
                next.activation = MemberActivationPlanner.memberRouteActivationForConflictRetry(
                    fresher: MemberActivation.decode(fresher?.activation), generation: generation, deviceTag: deviceTag)
                return MemberRecordPlanner.plan(next)
            }
        } catch let error as FamilyCloudError {
            // §2.10：成員記錄的寫入錯誤不改 1.16 的 syncError 文案，只記診斷代號；設定頁的成員
            // 狀態卡把 too-large／quota 翻成 §3.1 的兩句說明（`MemberRecordProblem`）。權限被拒＝
            // 名字被別的 Apple ID 搶走（F10），下一輪 `locateMine` 會改用查詢找回自己那一筆。
            memberRecordDiagnostic = MemberRecordStore.diagnostic(error)
            return false
        }

        // 和 1.16 的 race guard 同一種檢查：await 期間家庭可能已經被離開／清除／刪除。
        guard UserDefaults.standard.string(forKey: "familyCode") == code else { return false }
        memberUploadNotAllowed = false
        // 寫完之後（沒寫就是記錄上目前那一版）記錄上的事件。上傳狀態與 upAt（下面）用同一份。
        let uploaded = saved ?? existing
        // 1.17.3（P2-1 D5）：這台又在用這筆記錄（寫上去了，或 noChange 而記錄就是自己的）→ 佇列裡同名的項目（同一台離開後
        // 又用同一個代碼加回來時留下的摘代號或刪除）都不該再執行。
        if let uploaded { PendingMemberRecordCleanup.remove(uploaded.recordName) }
        let onRecord = Set(StarEvent.decodeList(uploaded?.starEventsJSON).events.map(\.id))
        // 1.17.3（審查 P3-6）：視窗滿而 noChange 時不再一律說「已是最新」——完整事件裡還有被視窗延後的，就說還有 N 筆在排隊。
        memberUploadState = MemberUploadState.afterMemberWrite(wrote: saved != nil, events: events,
                                                               onRecord: onRecord, at: now)
        // WP-G（F31）：寫入成功就拿伺服器回來的 modificationDate 對本機開始寫入的時間（只提示，不改合併）。
        if let saved, let tag = saved.recordChangeTag {
            memberLastWrite = (tag, writeStartedAt)
            memberClockAheadBy = MemberClockSkew.aheadBy(localWriteStartedAt: writeStartedAt,
                                                         serverModifiedAt: saved.modificationDate)
        }
        // 1.17.2 X1（C2）：記錄上真的有的 outbox 事件記下第一次上傳的時間（伺服器時間）。**一定要在寫入成功的同一輪**：
        // 兄弟裝置情境（X1-b）裡這台上傳完就閒置了，沒有下一輪可以補。沒有寫（內容沒變）時，記錄上既有的事件也算
        // 上傳過，時間取那一版記錄的伺服器時間（只會比真正第一次上傳晚，方向保守）。寫檔失敗只是少一層保護。
        if let uploaded {
            try? starOutbox.markUploaded(ids: onRecord, at: uploaded.modificationDate ?? writeStartedAt, code: code)
        }
        // 1.17.2 H4-1：記錄太大、這一輪內容延後送出（事件照送）。只記診斷代號，不出畫面文字。
        if MemberRecordPlanner.contentDeferred(plan: plan, existing: existing) {
            memberRecordDiagnostic = MemberRecordPlanner.contentDeferredCode
        }
        // ⑧ F12：成員路線的每一條出口都是 false。
        return false
    }

    // MARK: - 1.17 第 6a 個 PR：建立者路線（規格 §3.2；SYNC_PR6A_DESIGN.md §2）

    /// 建立者路線：§3.2 的八個步驟，每一步在程式碼裡都標了 ①–⑧。
    ///
    /// 骨架照 `performMemberSync`（早退、`mayStillMerge`、race guard、診斷欄位），差別在
    /// 「寫的是 family-`<code>`、而且回 true」。四條鐵則在這裡的對應物：
    /// * **開關關閉時不走這裡**：唯一的呼叫點是 `performSync` 的 `case .creator`，而
    ///   `FamilySyncRoute.decide` 的第一行是 `guard effectiveOn else { return .legacy }`。
    /// * **星星基準一律伺服器值**：B 由 `CreatorServerState`（型別層面只吃伺服器記錄）在
    ///   `CreatorPublisher.publish` 的重試迴圈裡重建；這個函式裡**沒有** `ServerBaseline(`。
    /// * **先寫成功再改本機**：這個函式裡**沒有** `saveFamilyRecord`（整條路線唯一的寫入點在
    ///   `CreatorPublisher.publish`），本機 store 的星星只在 `CreatorPublishCommit.commit` 裡改，
    ///   而它只吃寫入成功才做得出來的 `CreatorPublishOutcome`。
    /// * **每一份成員記錄合併前都呼叫 `mayStillMerge`**：`MemberMergeGate.fold` 的迴圈第一行。
    ///
    /// `CreatorRouteTests` 用原始碼比對把這幾件事釘住。
    private func performCreatorSync(family: Family, profiles: [UserProfile], context: ModelContext,
                                    code: String, serverRecord: FamilyRecordDTO?,
                                    gate: FamilySyncGateState) async throws -> Bool {
        // ① 閘門：共用 1.16——`performSync` 開頭的 `FamilySyncGate.allows`、刪除標記、
        //    `cleanUpMemberRecordAfterFamilyDeletion`、`drainMemberRecordCleanupQueue` 都在分流之前
        //    做完了。建立者路線的前提是記錄存在（route 看的 extSyncState 就在記錄上）；記錄不在的
        //    家庭落在 1.16 那一段（那邊才有 `mayCreateFamilyRecord`）。
        guard let record = serverRecord, let me = gate.me, !me.isEmpty else { return false }
        let now = Date()
        let store = creatorStore
        let outbox = starOutbox
        let memberStore = self.memberStore
        // §4.4 I5／§4.5：outbox 裡超過 90 天的事件在回合開頭移進 `expired`（有提示，不是靜默消失）。
        // 建立者自己的事件 `serverSeenAt` 一律是 now，ledger 永遠不會把它們判成過期，所以指到
        // 已永久刪除小孩的 held 事件只有這一條路離開候選。
        expireStaleOutboxEvents(code: code, now: now)
        // 1.17.2 H4-2：熱檔裡 committed 的事件搬進封存檔（每輪一次）。失敗只是下一輪再搬。
        try? outbox.consolidate(code: code)
        // 1.17.1 第二輪 L2：建立者這邊過期的事件（發布一直失敗、或指向已永久刪除的小孩）也要提示，不是靜默消失。
        noteCreatorExpiredStarEvents(code: code, extras: gate.extras)
        // §5.3：vault 檔 30 天壽命，回合開頭修剪一次（和 outbox 的過期同一處）。
        vault.prune(code: code, now: now)
        // §5.4：這一輪的延遲時數，整輪固定（AppConfig 缺欄位＝24、明確 0＝立即；只讀本機快取，
        // 不碰 CloudKit）。到期時間寫在 `HeldTombstone.heldUntil`，之後改時數不影響已經在延遲中的。
        let heldHours = AppConfigSwitch.heldChildDeletionHours(cache: AppConfigCache.load())

        // 設計 §7.2：記錄上已經有 extEpoch 才啟用記錄器，epoch 一律取伺服器上的。第一次啟用
        // （這一輪才建 epoch）要等條件寫入成功之後（⑦）——發布失敗會留下一批 ep
        // 不存在於伺服器的事件，下一輪全部變成「等家長確認」。
        if let epoch = gate.extras.epoch, !epoch.isEmpty {
            activateCreatorRecorder(code: code, epoch: epoch,
                                    generation: gate.extras.syncState?.generation ?? 0)
        }

        // 這一輪從頭到尾不變的輸入（衝突重試之間也不變）：now、要寫的 extSyncState（§7.3）、
        // §4.6 還原用的鏡像（② 讀一次，整輪共用）。
        // 1.17.1 第二輪（E）：星星時鐘前推用伺服器時間的估計（本機 now 扣掉上一次量到的時鐘偏差，F4）。
        // 1.17.4 第 3 項 3a：讀到同一個 Apple ID 上 ≤1.7 寫的 v3 → 記下它的識別碼；這一輪寫的 `deviceName` 沿用它
        // （`LegacyAlertMimic`；同步函式，不多一個 await）。衝突重試讀到的較新記錄若才是 v3，下一輪生效。
        LegacyAlertMimic.learn(from: record, me: me, ownDeviceName: deviceIdentifier, code: code, now: now)
        let publishContext = CreatorPublishContext(
            code: code, deviceIdentifier: deviceIdentifier, writer: creatorWriter, now: now,
            syncStateToWrite: gate.creatorStateWrite, mirror: store.loadMirror(code: code),
            serverNow: CreatorClockSkew.serverNow(localNow: now, code: code),
            recordDeviceName: LegacyAlertMimic.recordDeviceName(code: code, own: deviceIdentifier, now: now))
        // 1.17.3（審查 P3-2）：建立者本機的保留狀態（輪流讀的上次嘗試時間、每位 active 成員的保留記憶、從沒讀到的起算時間），
        // 和鏡像同一處讀一次、整輪共用（衝突重試不重讀）；發布成功才存回（⑦）。
        let pinState = store.loadPins(code: code)

        // ②c 本輪開始前的本機快照：(h) 刪除偵測的比對基準。**在任何合併之前取、衝突重試之間
        //    不重取**（合併過再取就看不到被 canonical 殺掉的實體，成員發起的刪除會被誤判成沒有）。
        let preRound = FamilySnapshotData(from: family, profiles: family.profiles ?? profiles,
                                          hiddenChildIds: PendingChildDeletions.ids())
        // (h) 小孩的 (A) 要和合併規則 2 用同一份日記時鐘（`mergeRemoteChain` 也是這一支），同一刻取。
        let localDiary = SnapshotMergeService.localDiaryActivity(of: family.profiles ?? profiles)

        // ③ 的結果整輪只讀一次：衝突重試沿用讀回來的成員 DTO（設計 §2 步驟 6）。
        var fetched: MemberRecordStore.BatchFetch?
        /// 1.17.3（審查 P3-2）：③a 這一輪真的嘗試讀的名字（和 `fetched` 一樣只在第一次嘗試取，衝突重試沿用）。
        var fetchedTargets: [String] = []
        /// 1.17.3：這一輪 build 算的保留方式與新的本機狀態（發布成功才存；診斷也用這一份，不重算）。
        var lastPinDecision: PinDecision?
        var discovered: [MemberRecordDTO] = []
        var discoveryOutcome: FamilyRoster.DiscoveryOutcome?
        /// PR7：這一輪最後一次嘗試帶出去的家長決定（寫入成功才從佇列移除）。
        var consumedDecisions: [CreatorRosterChanges.Decision] = []
        var lastState: CreatorServerState?
        var lastPlan: MemberMergeGate.MergePlan?
        var lastDetected: [DetectedDeletion] = []
        var deletionStats = CreatorDeletionRoundStats()
        var buildError: Error?
        /// 1.17.1 第二輪 M14：這一輪是「本機 store 空、只讀不發布」的第一輪。
        var readOnlyFirstRound = false

        let outcome: CreatorPublishOutcome
        do {
            // ⑥ 發布：整條路線唯一的條件寫入在 `CreatorPublisher.publish` 裡（V 與 A 同一次寫出，
            //    I2）；serverRecordChanged 用較新的記錄從 ② 重做，最多 2 次。`build` 每一次嘗試都
            //    會被呼叫一次。
            outcome = try await CreatorPublisher(gateway: gateway)
                .publish(serverRecord: record, context: publishContext) { state in
                    // ② 讀記錄 → 版本探測 → `ServerDecodedSnapshot`（合併與基準共用一份）→ B →
                    //    ext 檢查（§4.6 epoch 決策與鏡像還原、§4.7 舊版覆寫偵測、§7.3 extSyncState）：
                    //    全部在 `CreatorServerState`，publisher 在迴圈裡用**這一次要寫的記錄**重建。
                    lastState = state
                    // F15：每個 await 回來都要再確認一次代碼沒換、家庭還在、這一輪沒被取消。
                    guard Self.mayStillMerge(family: family, code: code) else { return nil }
                    // 1.17.1 第二輪 M14：本機 store 是空的（清除後重裝再用代碼加回來）而 canonical 有內容 → 這一輪
                    // 只把 canonical 合併進本機、不讀成員記錄、不發布；接著補一輪，(h) 才有 preRound 可以比對
                    // 成員帶來的刪除標記。同一個代碼這次開 App 只做一次（合併後仍是空的也不會卡住）。
                    if !self.creatorReadOnlyRoundDone.contains(code),
                       CreatorDeletionDetector.readOnlyFirstRound(preRound: preRound, canonical: state.decoded.snapshot) {
                        self.creatorReadOnlyRoundDone.insert(code)
                        do {
                            // 只有 canonical 一份（＝1.16 下載那一折）；成員的東西一筆都沒進來，日誌先於合併的保證不受影響。
                            _ = try SnapshotMergeService.mergeRemote(state.decoded.snapshot, into: family, context: context)
                        } catch {
                            buildError = error
                            return nil
                        }
                        Self.noteStarsMatchingCanonical(local: Self.localStars(of: family.profiles ?? profiles),
                                                        canonical: state.decoded.snapshot, code: code)
                        self.lastDownloadSyncTime = Date()
                        readOnlyFirstRound = true
                        return nil
                    }
                    // §4.8 卡［加進家庭］的安全閘（`StarSiblingWriters`）。
                    // 1.17.1 第二輪 F9：建立者路線**一律**記成「有會自己送星星的兄弟裝置」，§4.8 卡只給［以家庭資料為準］。
                    // 以前只在這一筆 family-<code> 是別台寫的時候才記——同一個 Apple ID 的 A 台校正 +5 後還沒發布就關 App，
                    // 私有庫把 42 鏡射到這台：A 從沒寫過記錄，這台不知道有兄弟 → 卡片給［加進家庭］+5 → A 之後發布又 +5。
                    // 建立者路線上鏡射進來的差異只可能來自同一個 Apple ID 的另一台，而那一台（1.17 發布自己的事件、舊版
                    // 直接寫 family-<code>）一定會自己把星星送進家庭資料，所以這台補加永遠可能重複；真的要補，家長用「校正星星」。
                    StarSiblingWriters.note(code: code)
                    let roster = FamilyRoster(state.extras.roster)
                    // (g) 中和用的本機星星：合併之前取、含 PendingChildDeletions（見 `localStars(of:)`）。
                    // **不是**餵給 ledger 的 knownChildIds——那一份從下面的 `exported`（合併之後、
                    // 不含 PendingChildDeletions）推出，見 `CreatorRoundContent.knownChildIds`。
                    // 1.17.1 第二輪（H2）：本機沒有、但 B／vault 有的小孩（建立者自刪、成員按［保留］寫回）用 B 值中和。
                    let localStars = Self.localStars(of: family.profiles ?? profiles)
                    let vaultedStars = self.vault.canonicalStars(
                        childIds: self.vault.childIds(code: code, now: now).subtracting(localStars.keys), code: code)
                    let ctx = MemberMergeGate.Context(
                        code: code, me: me, epoch: state.epoch, now: now,
                        localStars: MemberMergeGate.neutralizationStars(local: localStars,
                                                                        baseline: state.baseline.values,
                                                                        vaulted: vaultedStars),
                        canonicalTombstones: MemberMergeGate.tombstoneKeys(of: state.decoded.snapshot))

                    // ③ 讀成員記錄（只在第一次嘗試）。
                    if fetched == nil {
                        // ③a 名單上 active／pending 的成員（上限 20）以 recordID 批次讀，每批 5 筆，
                        //     partialFailure 逐筆：unknownItem＝記錄已不在，其他錯誤＝這一位這一輪略過。
                        //     1.17.3（審查 P3-2）：active 依「這台上次嘗試讀他的時間」輪流（active ≤ 40 位兩輪讀遍）。
                        let targets = roster.fetchTargets(lastAttemptedAt: pinState.lastAttemptedAt)
                        let batch = await memberStore.fetchMembers(names: targets)
                        guard Self.mayStillMerge(family: family, code: code) else { return nil }
                        // ③b 需要時跑發現查詢（§3.4，10 分鐘節流；失敗不更新計時，只記診斷）。
                        // PR7 交接項 (1)：手動同步與「家庭成員」頁 onAppear 排進來的觸發不受節流；
                        // 用過（不論查詢成敗）就清掉，失敗時下一輪 .syncRound 仍會再試。
                        let trigger = self.pendingDiscoveryTrigger ?? .syncRound
                        self.pendingDiscoveryTrigger = nil
                        if MemberDiscoveryThrottle.shouldQuery(code: code, trigger: trigger, now: now) {
                            switch await memberStore.discover(code: code) {
                            case .records(let records):
                                discovered = records
                                // 先在名單的副本上算一次結果（純函式）；節流的計時等寫入成功才更新（⑦）。
                                var probe = roster
                                discoveryOutcome = probe.discovered(records, code: code, me: me, now: now)
                            case .failed(let reason):
                                MemberDiscoveryThrottle.noteFailure(code: code, reason: reason)
                            }
                            guard Self.mayStillMerge(family: family, code: code) else { return nil }
                        }
                        fetched = batch
                        fetchedTargets = targets
                    }
                    guard let batch = fetched else { return nil }

                    // ④ 九道關卡：`prepare`（背景解碼＋(a)–(h)，nonisolated）→ `fold`（迴圈第一行是
                    //    mayStillMerge，(i)）→ `mergeRemoteChain` **一次 apply**（canonical 在鏈的第一折）。
                    let evaluations = await MemberMergeGate.prepare(batch.found, roster: roster, in: ctx)
                    let plan = MemberMergeGate.fold(evaluations, canonical: state.decoded.snapshot) {
                        Self.mayStillMerge(family: family, code: code)
                    }
                    guard !plan.stoppedEarly else { return nil }

                    // (h) 刪除偵測：**先算 → 先寫日誌 → 再剝 → 再合併**（F3：日誌先於任何本機改動）。
                    //     ① §6.3 延遲清單以記錄重建（記錄有、本機沒有 → 加；本機有、記錄與 journal 都沒有
                    //        → 別台撤銷或到期了 → 丟，撤銷的補進 decisions；記錄解不開 → 以本機為準）。
                    //     ② 候選＝成員標記 − canonical 標記（`fold` 算好）；新刪除＝真的會殺掉這一輪合併後的
                    //        實體（1.17.2 L4 後半：在 `preRound` ∪ 這一次讀到的 canonical 裡找，時鐘取本機含日記、
                    //        canonical、合併鏈成員快照三者最大值；只在 canonical 有而本機自己的標記就殺得掉的不算）、
                    //        而且不在 journal ∪ 記錄上的紀錄 ∪ 延遲清單 ∪ 已決定（純函式）。vault 切片 preRound
                    //        切不到就從 canonical 切。
                    //     ③ 小孩且時數 > 0 → 延遲（§5.4）；其餘立即。每筆先切一份 vault（失敗只記診斷）。
                    //     ④ journal ＋ 延遲清單 ＋ 補進來的決定**同一次原子寫入**；寫檔失敗 ⇒ 這一輪
                    //        不合併、不發布（回 nil）。
                    //     ⑤ 剝除：延遲中與已決定的標記從成員快照拿掉，到期的合成一折只有標記的快照接在
                    //        鏈尾（重蓋時間戳）。**延遲中的標記從這裡起就進不了 `Family.tombstones`**
                    //        （它會經私有庫鏡射到 1.13 裝置硬刪，§5.5）。
                    //     衝突重試：`known.journal` 已含第一次嘗試寫下的項目 ⇒ 不重複；`preRound` 不重取
                    //     ⇒ 不漏記（canonical 與合併鏈用這一次嘗試讀到的）；到期項目由記錄重建再算一次 ⇒ 同一折照樣接上。
                    let recordHeldUnknown = state.decodeIssues.contains { $0.hasPrefix(FamilyRecordExtras.Key.heldTombstones) }
                    let journalEntries = self.deletionStore.entries(code: code)
                    let heldState = HeldTombstoneFilter.reconcile(
                        record: state.extras.heldTombstones, recordUnknown: recordHeldUnknown,
                        local: self.deletionStore.held(code: code),
                        unpublishedKeys: Set(journalEntries.map(\.key)),
                        decisions: self.deletionStore.decided(code: code),
                        logged: state.extras.deletionLog, now: now)
                    let known = KnownDeletions(journal: journalEntries,
                                               logged: state.extras.deletionLog,
                                               held: heldState.held,
                                               decided: self.deletionStore.decided(code: code) + heldState.newDecisions)
                    // 1.17.2（L4 後半）：實體在 preRound ∪ 這一次讀到的 canonical 裡找，時鐘也計入 canonical 與合併鏈上的
                    // 成員快照（`plan.chain` 第一折就是 canonical）——同一個 Apple ID 的另一台改過或新建、還沒鏡射到這台的
                    // 實體，偵測結果才和合併結果一致（不記假刪除、不漏記只在 canonical 有的真刪除）。
                    let detected = self.deletionDetector.newDeletions(from: plan.candidateTombstones,
                                                                      preRound: preRound,
                                                                      canonical: state.decoded.snapshot,
                                                                      memberSnapshots: Array(plan.chain.dropFirst()),
                                                                      known: known,
                                                                      localActivity: localDiary, now: now)
                    let label: (String) -> String? = { roster.member(memberId: $0)?.label }
                    let split = HeldDeletionPolicy.split(detected, hours: heldHours, now: now, byLabel: label)
                    // 實測前必修 B：vault 那台的名字＝建立者在「這台裝置的名稱」自己取的；沒取＝nil
                    // （讀的那台顯示中性字樣）。不寫真實裝置名（`UIDevice.name` 進 `_world` 可讀的摘要，
                    // iOS 16 起沒有 entitlement 也只回「iPhone」）。`vaultRef` 的比對鍵仍是識別碼。
                    let vaultDeviceName = CreatorDeviceLabel.stored(code: code)
                    let vaultRefs = self.vault.save(detected, from: preRound, fallback: state.decoded.snapshot,
                                                    canonicalStars: state.baseline.values,
                                                    byLabel: label, code: code, device: self.deviceIdentifier,
                                                    vaultDeviceName: vaultDeviceName, now: now)
                    // 1.17.1 第二輪 L4：vault 寫不進去（空間不足、檔案被佔住）＝被刪的資料這台沒有留底，和日誌寫不進去
                    // 同一種處理——這一輪不合併、不發布，提示家長；下一輪重新偵測、重新切 vault（檔名固定，覆寫同一檔）。
                    // 偵測到的實體一定在 preRound 或 canonical 裡（(A) 的前提；1.17.2 起 preRound 切不到就從 canonical 切），
                    // 切片找得到，少一筆 ref 只可能是寫檔失敗。
                    guard vaultRefs.count == detected.count else {
                        self.creatorRoundDiagnostic = "deletion-vault-write-failed"
                        self.syncError = Self.deletionSafetyWriteFailedMessage
                        return nil
                    }
                    let newEntries = detected.map { $0.logEntry(byLabel: label($0.byMemberId), vaultRef: vaultRefs[$0.key],
                                                                vaultDeviceName: vaultRefs[$0.key] == nil ? nil : vaultDeviceName) }
                    guard self.deletionStore.record(newEntries, held: split.held, replacingHeld: heldState.remaining,
                                                    decisions: heldState.newDecisions, code: code) else {
                        self.creatorRoundDiagnostic = "deletion-journal-write-failed"
                        self.syncError = Self.deletionSafetyWriteFailedMessage
                        return nil
                    }
                    // 診斷用：整輪偵測到的（衝突重試的第二次嘗試看到的是已記過的，不會再回報）。
                    for item in detected where !lastDetected.contains(where: { $0.key == item.key }) {
                        lastDetected.append(item)
                    }
                    deletionStats.vaulted += vaultRefs.count
                    deletionStats.due = heldState.due.count
                    let heldNow = heldState.remaining + split.held
                    deletionStats.delayed = heldNow.count
                    let chain = HeldTombstoneFilter.strip(plan.chain,
                                                          heldChildIds: Set((heldState.held + split.held).map(\.childId)),
                                                          decided: known.allDecisions)
                        + (heldState.due.isEmpty ? []
                           : [FamilySnapshotData.tombstonesOnly(HeldTombstoneFilter.restamped(heldState.due, now: now),
                                                                exportedAt: now)])

                    do {
                        try SnapshotMergeService.mergeRemoteChain(chain, into: family, context: context)
                    } catch {
                        // 合併失敗＝這一輪不發布（照 1.16：mergeRemote 丟錯就走一般錯誤處理）。
                        buildError = error
                        return nil
                    }
                    // §4.8 出處寫入點 (e)：合併之後星星群組＝canonical 的小孩（同成員路線 ③）。
                    // 發布的 await 期間家長再加星時，差額才會累加在正確的基準上。
                    Self.noteStarsMatchingCanonical(local: Self.localStars(of: family.profiles ?? profiles),
                                                    canonical: state.decoded.snapshot, code: code)
                    self.lastDownloadSyncTime = Date()
                    lastPlan = plan

                    // ⑤ 的候選：成員事件由 `fold` 產生（`serverSeenAt`＝成員記錄的 modificationDate，
                    //    §4.4 I3），建立者自己的 outbox 由 planner 補 `serverSeenAt = now`。套用本身
                    //    （`StarEventLedger.apply`，base＝② 的 B）在 `CreatorPublishPlanner.plan`，
                    //    只算值、不碰本機 store。
                    var changes = CreatorRosterChanges()
                    changes.discovered = discovered
                    // PR7 §3.4／§3.5：家長在「家庭成員」頁按下的決定，整包帶進這一次嘗試
                    //（衝突重試以較新記錄上的名單為底重套，佇列在 await 期間長進來的也帶上）。
                    // 寫入成功才出清（⑦ 之後），失敗保留、列上顯示「還沒送出」。
                    changes.decisions = self.pendingRosterDecisions
                    consumedDecisions = self.pendingRosterDecisions
                    changes.absorbed = plan.absorbed          // 只有真的合併過內容的 active 成員前進 absorbedTag
                    changes.sighted = plan.sighted
                    changes.missingRecordNames = batch.missing
                    // 1.17.3（審查 P3-8）：重新允許中的成員記錄（家長這一輪按「允許」時，移出之前的舊事件記成已決定）。
                    changes.reallowedRecords = CreatorEventPins.reallowedRecords(roster: roster, batch: batch, plan: plan)
                    // 匯出（合併之後、覆寫星星之前）：剝旅行四欄（F12）、排除 PendingChildDeletions。
                    // 這一份同時決定 ledger 的 knownChildIds（`CreatorRoundContent.knownChildIds`）：
                    // 這一輪被 park 的小孩不在裡面，他的事件留成 held、不進 A，家長按［保留］後才套用。
                    // 被排除的那幾個 id 同時交給 planner 當 `parkedChildIds`：他們在 B 裡的星星群組留在
                    // `extStarsWritten`（基準暫存，設計 §5.5），［保留］那一輪 B 才補得回來。**同一刻取一次**，
                    // 「快照排除誰」和「暫存誰」不可能漂移。6b（P2）：vault 內 30 天的小孩也算 parked——按
                    // ［刪除］之後暫存繼續留 30 天，vault 復原時 B[X] 才不會從 0 起算（F23 的範圍內：只有數字）。
                    let parked = PendingChildDeletions.ids()
                    let exported = FamilySnapshotData(from: family, profiles: family.profiles ?? profiles,
                                                      hiddenChildIds: parked)
                        .strippingTravelShare()
                    // 1.17.2 X1（C1）：修剪 A／已決定時保留還在 active 成員記錄上的 id。1.17.3（審查 P3-2）：這一輪沒讀到的
                    // active 成員用本機記憶補保留集合；從沒讀到過的 30 天內整輪不修剪、之後 lapsed（`CreatorEventPins.decide`）。
                    let pinDecision = CreatorEventPins.decide(roster: roster, targets: fetchedTargets, batch: batch,
                                                              plan: plan, state: pinState, now: now)
                    lastPinDecision = pinDecision
                    return CreatorRoundContent(snapshot: exported,
                                               gate: ctx,
                                               memberCandidates: plan.candidates,
                                               creatorOutbox: outbox.committedEvents(code: code),
                                               approvals: store.loadApprovals(code: code, epoch: state.epoch),
                                               roster: changes,
                                               journal: self.deletionStore.entries(code: code),
                                               heldTombstones: heldNow,
                                               parkedChildIds: parked.union(self.vault.childIds(code: code, now: now)),
                                               eventPinning: pinDecision.pinning,
                                               // 1.17.3 3a：合併鏈上成員快照裡的小孩（成員按過［保留］或還在用的，held 事件不結案）。
                                               memberSnapshotChildIds: Set(plan.chain.dropFirst()
                                                   .flatMap { $0.children.compactMap(\.id) }))
                }
        } catch let error as CreatorPublishError {
            switch error {
            case .needsUpgrade:
                // 語意照 1.16 的版本閘門：不套用、不覆寫，請使用者更新。
                syncBlockedNeedsUpgrade = true
                return false
            case .noBaseline:
                // 語意照 1.16：dataJSON 缺 → invalidData；解不開 → 「雲端資料無法解析」，都不寫。
                guard let data = record.dataJSON else { throw SyncError.invalidData }
                syncError = String(localized: "雲端資料無法解析，已暫停同步（版本 \(SnapshotVersionProbe.version(of: data) ?? -1)）")
                return false
            case .stopped:
                // 代碼換了／家庭沒了／合併失敗：這一輪什麼都沒寫。
                if let buildError { throw buildError }
                // M14：只讀的第一輪（本機剛拿到 canonical）→ 馬上補一輪照常偵測、合併、發布。
                if readOnlyFirstRound { followUpRequested = true }
                return false
            }
        }
        // 其他錯誤（`FamilyCloudError`：重試用盡、離線、被拒…）照 1.16 往外丟，由 performSync 的
        // 一般錯誤處理接（建立者＝釘住的建立者，不可能是「成員寫回被拒」）。

        syncBlockedNeedsUpgrade = false
        // 1.17.1 第二輪（E）：用伺服器記下的寫入時間重量建立者裝置的時鐘偏差，下一輪前推星星時鐘用。這一輪用的偏差比量到的
        // 小超過容忍（第一次量到、或時鐘剛變快）＝剛寫出去的星星時鐘可能在伺服器時間的未來：同一次同步補一輪，用量到的值
        // 把它們拉回（只動時鐘），成員剛加的星才不會在 ③ 被蓋回（F4）。
        let usedSkew = CreatorClockSkew.load(code: code)
        let measuredSkew = CreatorClockSkew.aheadBy(roundStartedAt: outcome.writeStartedAt,
                                                    serverModifiedAt: outcome.savedRecord.modificationDate)
        CreatorClockSkew.note(measuredSkew, code: code)
        if CreatorClockSkew.needsCorrection(used: usedSkew, measured: measuredSkew) { followUpRequested = true }
        // await 回來：家庭可能已經被離開／清除／刪除（和 1.16 的 race guard 同一種檢查）。
        // 伺服器已經寫成功（V 與 A 都在上面）所以回 true；本機這一份沒有東西可改，也不能改
        // （Family 可能已經從 store 刪掉）。
        guard Self.mayStillMerge(family: family, code: code) else { return true }

        // ⑦ 寫入成功之後（順序固定、每一項只有一個呼叫點）：本機星星（含 §4.8 保護）→ 清 outbox
        //    中已進 A／已決定的 → AppliedMirror → PendingPublishJournal → 本機的舊世代決定。
        let report = CreatorPublishCommit.commit(outcome,
                                                 children: family.profiles ?? profiles,
                                                 context: context,
                                                 store: store,
                                                 outbox: outbox,
                                                 journal: deletionStore)
        // 設計 §7.2：這一輪建的（或換的）epoch 現在才算數。
        activateCreatorRecorder(code: code, epoch: outcome.epoch,
                                generation: outcome.extras.syncState?.generation ?? 0)
        // 1.17.3（審查 P3-2）：保留狀態只記成功的那一輪（和鏡像一樣）；發布失敗的那一輪不存，下一輪重讀同一批。
        // 沒變（例如還沒有任何成員）就不重寫檔。
        if let lastPinDecision, lastPinDecision.state != pinState { store.savePins(lastPinDecision.state, code: code) }
        // PR7 §3.4：這一輪真的寫出去的家長決定出清；await 期間才進佇列的留到下一輪。
        if !consumedDecisions.isEmpty {
            pendingRosterDecisions.removeAll { consumedDecisions.contains($0) }
            // 雙向開啟 G5：「允許」這一次才寫進名單，這一輪的合併關卡用的還是舊名單（那台還是 pending）——
            // 補跑一輪，那台的修改馬上合併，不必等下一次同步。
            let written = FamilyRoster(outcome.extras.roster)
            if consumedDecisions.contains(where: {
                $0.decision == .allow && written.status(memberId: $0.memberId) == MemberRosterStatus.active
            }) {
                stateChangeFollowUp = true
            }
        }
        if let discoveryOutcome {
            MemberDiscoveryThrottle.noteSuccess(code: code, outcome: discoveryOutcome, now: now)
        }
        lastSyncTime = Date()
        memberUploadNotAllowed = false
        deletionStats.detected = lastDetected.count
        noteCreatorRound(state: lastState, plan: lastPlan, fetch: fetched, outcome: outcome, report: report,
                         hadMirror: publishContext.mirror != nil, deletions: deletionStats,
                         pins: lastPinDecision?.diagnostic,
                         requestedRedemptionIds: Self.requestedRedemptionIds(of: family.profiles ?? profiles))

        // ⑧ 只有 family-<code> 的條件寫入成功才回 true（`syncAndWait` 的語意不變；旅行共享的
        //    owner 選舉靠它）。
        return true
    }

    /// (h) 這一輪的刪除統計（診斷用）。
    private struct CreatorDeletionRoundStats {
        /// 整輪偵測到的新刪除（衝突重試不重複計）。
        var detected = 0
        /// 這一輪寫出去的延遲清單長度。
        var delayed = 0
        /// 這一輪到期、合成標記併入合併的。
        var due = 0
        /// 這一輪寫成功的 vault 檔數。
        var vaulted = 0
    }

    /// F30（`RedemptionDenyHold`）：本機還在等家長處理的兌換（`requested`）。
    private static func requestedRedemptionIds(of profiles: [UserProfile]) -> [UUID] {
        profiles.filter { $0.role == .child && !$0.isDeleted }
            .flatMap { $0.redemptions ?? [] }
            .filter { !$0.isDeleted && $0.status == .requested }
            .map(\.id)
    }

    /// 建立者這一輪的診斷欄位（設定頁與 PR7 的卡片用）。**不含家庭代碼、不含 Apple ID**。
    private func noteCreatorRound(state: CreatorServerState?, plan: MemberMergeGate.MergePlan?,
                                  fetch: MemberRecordStore.BatchFetch?, outcome: CreatorPublishOutcome,
                                  report: CreatorPublishCommit.Report, hadMirror: Bool,
                                  deletions: CreatorDeletionRoundStats, pins: String?,
                                  requestedRedemptionIds: [UUID]) {
        // §4.6 第 1 條的兩種情況只有鏡像分得出來：這台從沒寫過 ext（沒有鏡像）就是第一次啟用，
        // 不是「被舊版重建」——第一次開啟不該跳「成員需要重新允許」的卡片。
        creatorExtrasRebuilt = (state?.extrasRebuilt ?? false) && hadMirror
        creatorLegacyOverwrite = state?.legacyOverwrite
        // PR7 §4.7／§5.5：偵測是一輪性的（這一輪發布就把 extDataHash 更新成現值，下一輪
        // 偵測消失），卡片與「舊版裝置」警示會閃現即逝——merge 進本機 store 才留得住。
        if let overwrite = state?.legacyOverwrite {
            LegacyOverwriteStore.record(overwrite, code: outcome.code, now: outcome.now)
        }
        // PR7 §4.6 第 1 條：重建卡同理（一輪性偵測 → 持久已讀旗標）；epoch＝這一輪建立的新 epoch。
        if creatorExtrasRebuilt {
            SeenExtrasRebuilt.noteDetected(epoch: outcome.epoch, code: outcome.code)
        }
        creatorRebuiltNoticeEpoch = SeenExtrasRebuilt.pendingEpoch(code: outcome.code)
        // PR7 §4.6 第 2 條：ep ≠ extEpoch、等家長確認的事件（舊世代事件卡；決定綁這個 epoch）。
        // 家長剛決定「略過」的那一輪：planner 在 apply **之後**才把 skipped 記進
        // `extDecidedStarEvents`，所以 result.needsConfirmation 這一輪還帶著它——
        // 以這一輪寫出去的已決定集合再濾一次，決定過的不再出卡（下一輪 ledger 會
        // 自己走 skippedAlreadyDecided）。
        creatorEpoch = outcome.epoch
        creatorPendingConfirmations = outcome.plan.result.needsConfirmation
            .filter { outcome.extras.decided.decision(for: $0.id) == nil }
        // F30（規格 §9、§13 第 7 項）：開關關閉期間也要擋住「拒絕」的兌換，整份換成這一次寫出去之後的狀態
        // （卡片上的扣星、被略過而兌換還在等處理的扣星）。`clearTwoWayRouteStatus` 不清它。
        RedemptionDenyHold.replace(RedemptionDenyHold.held(pendingConfirmations: creatorPendingConfirmations,
                                                           requestedRedemptionIds: requestedRedemptionIds,
                                                           applied: outcome.extras.applied,
                                                           decided: outcome.extras.decided),
                                   code: outcome.code)
        // PR7 §3.4：設定頁「家庭成員」讀的名單＝這一輪成功寫出去的 extRosterJSON。
        creatorRoster = outcome.extras.roster
        creatorMembersNeedingUpgrade = plan?.skipNotes(.needsUpgrade).count ?? 0
        creatorStoppedAbsorbing = outcome.plan.stoppedAbsorbing
        // §2.3（PR7 驗收必修 6）：A 到上限、這一輪沒套用的事件（留在成員記錄與 outbox，設定頁提示）。
        creatorRefusedAtCapacity = outcome.plan.result.refusedAtCapacity.count
        // §5.3／§5.4：最近一次真的寫出去的延遲清單與刪除紀錄（「最近刪除」與總覽橫幅的來源）。
        creatorHeldDeletions = outcome.extras.heldTombstones
        creatorDeletionLog = outcome.extras.deletionLog
        let seenBanners = deletionStore.seenBanners(code: outcome.code)
        creatorNewDeletionBanner = DeletionBanner.build(log: outcome.extras.deletionLog,
                                                        seen: seenBanners,
                                                        now: outcome.now)
        // PR7 §2.4：夾到 0 的一次性橫幅（同一份 seenBanners 機制）。
        creatorClampAlerts = StarsClampedAlert.build(log: outcome.extras.deletionLog,
                                                     seen: seenBanners, now: outcome.now)
        let result = outcome.plan.result
        var parts = [
            "members=\(plan?.mergedCount ?? 0)/\(fetch?.found.count ?? 0)",
            "missing=\(fetch?.missing.count ?? 0)",
            "skipped=\(fetch?.skipped.count ?? 0)",
            "applied=\(result.appliedOrder.count)",
            "confirm=\(result.needsConfirmation.count)",
            // 實測前必修 C：配對規則——跟著略過幾筆（含第二輪的扣星跟著退回、§6.5 捨棄的扣星）／退回等扣星幾筆。
            "paired=\(result.pairSkipped.count)/\(result.waitingForPairedDebit.count)",
            "held=\(result.heldForMissingChild.count)",
            // 1.17.3 3a：指向已永久刪除小孩、這一輪以略過結案的成員事件。
            "heldResolved=\(outcome.plan.heldResolved)",
            "unexplained=\(report.unexplained.count)",
            "deletions=\(deletions.detected)",
            "delayed=\(deletions.delayed)",
            "due=\(deletions.due)",
            "vaulted=\(deletions.vaulted)",
            "attempts=\(outcome.attempts)"
        ]
        if let diagnostic = fetch?.diagnostic { parts.append("fetch=\(diagnostic)") }
        if report.storeSaveFailed { parts.append("store-save-failed") }
        if let plan, !plan.issues.isEmpty { parts.append("issues=\(plan.issues.count)") }
        // 1.17.2 X1（C1）／1.17.3（審查 P3-2）：保留集合怎麼來的——`pins=suspend(unread|no-identity)`（整輪沒修剪）、
        // `pins=memory:<n>`（n 位沒讀到、用記憶保留）、`pins=lapsed:<n>`（n 位 30 天以上讀不到、不再擋）。用這一輪 build 算的
        // 那一份，不重算（重算用的待讀名單會不同）。長期 suspend 時 A 每天多約 20 筆，要查得到。
        if let pins { parts.append(pins) }
        creatorRoundDiagnostic = parts.joined(separator: " ")
    }

    /// 1.16 那一段寫入（`performSync` 的 read-merge-write）要疊上去的 1.17 ext 欄位，與真正要上傳的快照
    /// （`legacyUploadExtras` 的結果）。
    private struct LegacyUploadExtras {
        /// true＝state-only 發布（全部 ext 欄位）；false＝只帶雜湊、星星群組與結算真的改到的欄位。
        let stateOnly: Bool
        let state: CreatorServerState
        let context: CreatorPublishContext
        /// 等家長決定刪除的小孩（含 vault 內 30 天的）：基準暫存照帶（設計 §5.5）。
        let parked: Set<UUID>
        /// 1.16 那一段匯出的快照（已排除 PendingChildDeletions）。
        let exported: FamilySnapshotData
        /// 必修二的結算；nil＝這一次不結算（沒有這台的待結算事件、或照既有行為只寫雜湊）。
        let settlement: LegacyUploadSettlement?

        /// 真正要上傳的快照：結算改寫過星星群組就用改寫後的，否則就是匯出的那一份（一個位元都不變）。
        var snapshot: FamilySnapshotData { settlement?.snapshot ?? exported }

        func fields(dataJSON: Data) -> [String: FamilyFieldValue] {
            stateOnly
                ? CreatorStateOnlyPublish.fields(state: state, dataJSON: dataJSON, snapshot: snapshot,
                                                 parkedChildIds: parked, context: context, settlement: settlement)
                : CreatorStateOnlyPublish.integrityFields(state: state, dataJSON: dataJSON, snapshot: snapshot,
                                                          parkedChildIds: parked, context: context,
                                                          settlement: settlement)
        }
    }

    /// 1.16 那一段寫入要疊上去的 ext 欄位與真正要上傳的快照，三件事一次準備，都經過 `CreatorServerState`
    /// （§4.6 還原、名單退回 pending、epoch 的 create／rotate 判定；不讀成員、不套成員事件）：
    /// 1. **state-only 發布**（設計 §7.1 C）：這一輪有要寫的開關（`stateWrite`，只有驗證過的建立者才有）→ 全部 ext 欄位。
    /// 2. **雜湊與星星群組**（實測前必修 E；§7.3 最後一條、§4.7）：記錄上已經有 extEpoch → `extDataHash` 與
    ///    `extStarsWritten`，下一輪建立者路線才不會把這一次誤判成舊版裝置寫的。
    /// 3. **結算**（實測前必修第三輪，必修二；`LegacyUploadSettlement`）：這台 outbox 裡建立者記的、還沒結局的事件，
    ///    效果已經在這次上傳的星星裡的，同一次寫入記進 A（不帶 δ）；本機含了帳本不會套用的扣退效果的小孩，上傳改成
    ///    帳本的值。
    ///
    /// 回 nil（＝照舊只寫 1.16 的四個 key，上傳的快照不變）：
    /// * 記錄上從來沒有 extEpoch、這一輪也沒有要寫的開關：開關從沒開過的家庭，逐行等於 1.16。
    /// * 建不出 `CreatorServerState`（dataJSON 缺或解不開，1.16 那一段在前面已經先擋掉）。
    /// * **寫完之後記錄仍是「開」、世代也不變**（低於 minBuild、拿不到身分、還沒釘住——記錄器還在記這個家庭也算這一種），
    ///   上傳的星星卻有小孩交代不出來（不論這台有沒有待結算的事件：沒有的話，交代不出來的就是別台鏡射進來、事件還在
    ///   它 outbox 的變動）：下一輪建立者路線會用同一個世代把沒結算的事件再套一次，所以整次不結算、也不替這次寫入更新
    ///   雜湊，留給 §4.7 在下一輪標出來（不讓它無聲通過）。這種情況結算**只認一般假設**，不拿這台自己的舊世代事件去對
    ///   數字（規格 §9 F27 (f)；`LegacyUploadSettlement.settle` 的 `recordStaysOn`）。
    /// * 記錄器還在記這個家庭、這台也沒有待結算的事件：既有行為（實測前必修 E；本機可能含還沒 commit 的變動）。
    ///
    /// 寫完之後記錄是「關」（關閉那一輪、關閉期間），或這一次寫開關（重開這一次一定換過世代，§7.3「由關轉開一定要換過
    /// 世代」）：交代不出來的小孩照 1.16 上傳、不結算，其餘照結算。沒結算的事件之後一定是舊世代：上卡、預設略過（寧可少）。
    private func legacyUploadExtras(record: FamilyRecordDTO, stateWrite: ExtSyncState?,
                                    snapshot: FamilySnapshotData, code: String) -> LegacyUploadExtras? {
        let hasEpoch = !(record.ext[FamilyRecordExtras.Key.epoch]?.stringValue ?? "").isEmpty
        guard stateWrite != nil || hasEpoch else { return nil }
        let publishContext = CreatorPublishContext(
            code: code, deviceIdentifier: deviceIdentifier, writer: creatorWriter, now: Date(),
            syncStateToWrite: stateWrite, mirror: creatorStore.loadMirror(code: code))
        guard let state = try? CreatorServerState(record: record, context: publishContext) else { return nil }
        // 有鏡像才算「被舊版重建」（沒有鏡像＝這台第一次啟用，見 noteCreatorRound）。
        if stateWrite != nil, state.extrasRebuilt, publishContext.mirror != nil { creatorExtrasRebuilt = true }
        let parked = PendingChildDeletions.ids().union(vault.childIds(code: code, now: publishContext.now))
        let recorderActive = StarEventRecorder.shared.session?.code == code
        let recordStaysOn = state.extras.syncState?.on != false
        // 規格 §9 F27 (f)：這一次不寫開關、寫完之後記錄仍是開（或記錄器還在記）＝同一個世代，結算只認一般假設。
        // 和 `writePlan` 的「仍是開」同一個判斷（writesSwitch 為假時的 recorderActive || recordStaysOn）。
        let staysOnAfterWrite = stateWrite == nil && (recorderActive || recordStaysOn)
        let settlement = LegacyUploadSettlement.settle(state: state, snapshot: snapshot,
                                                       ownEvents: starOutbox.committedEvents(code: code),
                                                       recordStaysOn: staysOnAfterWrite,
                                                       now: publishContext.now)
        func extras(stateOnly: Bool, settlement: LegacyUploadSettlement?) -> LegacyUploadExtras {
            LegacyUploadExtras(stateOnly: stateOnly, state: state, context: publishContext, parked: parked,
                               exported: snapshot, settlement: settlement)
        }
        // 寫哪幾個欄位由純函式判斷（性質測試呼叫同一個）。
        switch LegacyUploadSettlement.writePlan(writesSwitch: stateWrite != nil,
                                                recorderActive: recorderActive,
                                                recordStaysOn: recordStaysOn,
                                                settlement: settlement) {
        case .legacyOnly: return nil
        case .stateOnly: return extras(stateOnly: true, settlement: settlement)
        case .integrity: return extras(stateOnly: false, settlement: nil)
        case .integrityWithSettlement: return extras(stateOnly: false, settlement: settlement)
        }
    }

    /// 必修二：1.16 那一段寫入**成功之後**，上傳時星星群組被改成帳本的值的小孩（`LegacyUploadSettlement.rewrites`），
    /// 本機拿掉同一筆差額。本機含了帳本不會套用的扣退效果（例如扣星已被略過的兌換、這台按了拒絕）；不拿掉的話，下一輪
    /// 本機時鐘較新，照 1.16 又把它上傳回去（淨多）。
    /// * 寫入的 await 期間本機沒被改過 → 直接換成上傳的值（連時鐘，和家庭資料一致）。
    /// * 改過（家長又加扣了星）→ 只減掉那一筆差額、保留較新的時鐘，下一輪照 1.16 把新的變動送出去。
    /// 存檔失敗就整批退回：下一輪本機仍含那一筆、扣住的事件也還在 outbox，同一條規則會再改寫一次（收斂）。
    private func finishLegacyRewrites(_ rewrites: [UUID: LegacyUploadSettlement.Rewrite], family: Family,
                                      profiles: [UserProfile], context: ModelContext, code: String) {
        guard Self.mayStillMerge(family: family, code: code) else { return }
        var changed = false
        for child in (family.profiles ?? profiles) where child.role == .child && !child.isDeleted {
            guard let rewrite = rewrites[child.id] else { continue }
            if StarsValue(of: child) == rewrite.uploaded {
                child.currentStars = rewrite.corrected.currentStars
                child.totalStarsEarned = rewrite.corrected.totalStarsEarned
                child.starsUpdatedAt = rewrite.corrected.starsUpdatedAt
            } else {
                child.currentStars = max(0, child.currentStars - rewrite.removedCurrent)
                child.totalStarsEarned = max(0, child.totalStarsEarned - rewrite.removedTotal)
            }
            changed = true
        }
        guard changed else { return }
        do {
            try context.save()
        } catch {
            context.rollback()
        }
    }

    /// 兩條路線的回合開頭各呼叫一次：把 outbox 裡超過 90 天的事件移進 `expired`（§4.4 I5：過期要
    /// 提示，不是靜默消失；成員路線接著由 `noteMemberOutboxNotices` 算出設定頁的提示筆數）。
    /// 寫檔失敗只是這一輪多讀幾筆過期事件，不是資料遺失，所以吞掉錯誤、不影響同步。
    private func expireStaleOutboxEvents(code: String, now: Date) {
        _ = try? starOutbox.expire(now: now, code: code)
    }

    /// §4.4 I5（PR7 驗收必修 6）：成員路線的 outbox 移除點——自己的事件出現在 A 或
    /// extDecidedStarEvents（這一輪讀到的記錄）才移除；被略過的筆數累計進 `SkippedStarEventsNotice`
    /// （§4.6「家長略過了 N 筆」，事件只會被移除一次，所以提示要持久）。寫檔失敗就這一輪不移除、
    /// 也不累計（下一輪再試；那幾筆本來就會被 `mergeEvents` 濾掉，不會被重送或重算）。
    private func pruneResolvedMemberOutbox(code: String, extras: FamilyRecordExtras, knownChildIds: Set<UUID>? = nil) {
        // 1.17.1 第二輪審查（P3-1）：`expired` 裡（舊版留下的）有了結局的也一起清，不然 A 修剪之後會被重送。
        // 1.17.3（H4-4 3c）：`knownChildIds`＝本機 store 裡的小孩；指向已經不在的小孩的略過照樣移除、不累計提示。
        let resolution = MemberOutboxResolution.resolve(
            committed: starOutbox.committedEvents(code: code) + starOutbox.expiredEvents(code: code),
            applied: extras.applied, decided: extras.decided, knownChildIds: knownChildIds)
        guard !resolution.resolvedIds.isEmpty else { return }
        do {
            try starOutbox.remove(ids: resolution.resolvedIds, code: code)
        } catch {
            return
        }
        SkippedStarEventsNotice.add(resolution.skippedIds.count, code: code)
    }

    /// 1.17.2 X1（C2）：`MemberOutboxResolution.resolvedBySibling` 的移除點（成員路線、§6 閘門之後、⑥b 之前）。
    /// 記錄上的事件解不開（整包或單筆）時不做：不知道記錄上有什麼，就不能說「記錄上已經沒有」。
    /// 寫檔失敗就這一輪不移除（下一輪再試；這幾筆照舊送出，建立者端的保留集合仍會擋住已在 A 的）。
    /// 1.17.2 審查 P1-1：**只在記錄是 active 或 idle 時套**。`left`＝同一個 Apple ID 的另一台「離開／只清除這台」時的
    /// 告別寫入（清掉了事件、activation 還在），之後刪除失敗或中途被殺就會留在伺服器上——那時記錄上沒有事件
    /// 不代表有結局，套規則會把還沒套用的事件丟掉（F2）。其他不認得的狀態一樣不套。
    private func pruneSiblingResolvedMemberOutbox(code: String, existing: MemberRecordDTO?, extras: FamilyRecordExtras) {
        guard let existing else { return }
        guard existing.state == MemberRecordState.active || existing.state == MemberRecordState.idle else { return }
        let recorded = StarEvent.decodeList(existing.starEventsJSON)
        guard recorded.issues.isEmpty else { return }
        let resolved = MemberOutboxResolution.resolvedBySibling(
            stored: starOutbox.allEvents(code: code),
            recordedIds: Set(recorded.events.map(\.id)),
            applied: extras.applied, decided: extras.decided, now: Date())
        guard !resolved.isEmpty else { return }
        try? starOutbox.remove(ids: resolved, code: code)
    }

    /// 1.17.3（審查 P3-9）：`StarEventOutbox.reviveExpired` 的呼叫點（成員路線、§6 閘門之後、upAt 規則之前）。
    /// 走到這裡＝記錄就是自己的（.mine 或還沒有）、這台在目前世代的 activation 裡。沒有目前世代的 `expired` 就不解記錄、
    /// 不寫檔。記錄上的事件解不開的那幾筆只是不補 upAt（照樣搬回）。寫檔失敗＝這一輪照舊從 `expired` 送出，下一輪再搬。
    private func reviveLegacyExpiredMemberEvents(code: String, epoch: String, existing: MemberRecordDTO?) {
        guard starOutbox.expiredEvents(code: code).contains(where: { $0.ep == epoch }) else { return }
        let recorded = Set(StarEvent.decodeList(existing?.starEventsJSON).events.map(\.id))
        _ = try? starOutbox.reviveExpired(epoch: epoch, recordedIds: recorded,
                                          recordedAt: existing?.modificationDate, code: code)
    }

    /// 成員狀態卡的兩個一次性提示（過期、被略過）的筆數，值真的變了才寫。
    private func noteMemberOutboxNotices(code: String, extras: FamilyRecordExtras) {
        let expired = SeenExpiredStarEvents.unseen(expired: starOutbox.expiredEvents(code: code),
                                                   seen: SeenExpiredStarEvents.ids(code: code),
                                                   applied: extras.applied, decided: extras.decided).count
        if memberExpiredStarEvents != expired { memberExpiredStarEvents = expired }
        let skipped = SkippedStarEventsNotice.count(code: code)
        if memberSkippedStarEvents != skipped { memberSkippedStarEvents = skipped }
    }

    /// 1.17.1 第二輪 L2：建立者路線的過期提示筆數（沒結局、還沒提示過的），值真的變了才寫。
    private func noteCreatorExpiredStarEvents(code: String, extras: FamilyRecordExtras) {
        let expired = SeenExpiredStarEvents.unseen(expired: starOutbox.expiredEvents(code: code),
                                                   seen: SeenExpiredStarEvents.ids(code: code),
                                                   applied: extras.applied, decided: extras.decided).count
        if creatorExpiredStarEvents != expired { creatorExpiredStarEvents = expired }
    }

    /// 「有 N 筆星星變動超過 90 天沒能傳回」的［知道了］：把目前的過期事件記成已提示
    /// （資訊提示，不改資料，所以不需要 PIN）。建立者版的提示（L2）也用這一個。
    func acknowledgeExpiredStarEvents() {
        guard let code = familyStatusCode, !code.isEmpty else { return }
        SeenExpiredStarEvents.add(Set(starOutbox.expiredEvents(code: code).map(\.id)), code: code)
        memberExpiredStarEvents = 0
        creatorExpiredStarEvents = 0
    }

    /// 「家長略過了 N 筆星星變動」的［知道了］（資訊提示，不需要 PIN）。
    func acknowledgeSkippedStarEvents() {
        if let code = familyStatusCode, !code.isEmpty {
            SkippedStarEventsNotice.clear(code: code)
        }
        memberSkippedStarEvents = 0
    }

    /// `extWriter`：`"<appVersion>(<build>)|<deviceIdentifier>"`（規格 §2.3）。
    private var creatorWriter: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(Self.appVersion ?? "0")(\(build))|\(deviceIdentifier)"
    }

    /// 設計 §7.2：建立者的記錄器啟用。`by` 是 `StarEvent.creatorAuthor`、role 是 creator、
    /// `clearingOutbox` **永遠 false**（換世代時舊事件不清，讓它們走「等確認、預設略過」或 90 天
    /// 過期）。已經是同一個 session、而且狀態也已經存好時不重複 activate——`activate` 會重設
    /// 進行中的交易，同步中途家長剛按的加星若還沒 commit 就會被丟掉。
    private func activateCreatorRecorder(code: String, epoch: String, generation: Int64) {
        let session = StarEventRecorder.Session(code: code, epoch: epoch, by: StarEvent.creatorAuthor)
        let role = FamilySyncRoute.creator.diagnosticName
        if StarEventRecorder.shared.session == session,
           let stored = MemberSyncState.load(code: code),
           stored.activated, stored.role == role, stored.generation == Int(generation) {
            return
        }
        StarEventRecorder.shared.activate(session, generation: Int(generation), role: role)
    }

    /// **只給 (g) 中和用**：建立者本機每個小孩的星星，**含 `PendingChildDeletions` 裡的小孩**
    /// （他們還在 store 裡，只是不顯示、不匯出；中和成本機值，合併時本機那一側才贏）。
    /// 不是 ledger 的 `knownChildIds`：那一份從合併之後的匯出快照推（不含 PendingChildDeletions），
    /// 所以等家長決定刪除的小孩的事件會留成 `heldForMissingChild`、不進 A，而不是套進一個
    /// 沒有落點的 V（推導見 `CreatorRoundContent.knownChildIds`）。
    static func localStars(of profiles: [UserProfile]) -> [UUID: StarsValue] {
        var stars: [UUID: StarsValue] = [:]
        // 1.17.4 審查補修（P3-4）：同 id 多列時取 `ChildSnapCollapse.preferredRow`（和匯出同一列），不是最後一列。
        for child in ChildSnapCollapse.collapseRows(profiles.filter { $0.role == .child }) {
            stars[child.id] = StarsValue(currentStars: child.currentStars,
                                         totalStarsEarned: child.totalStarsEarned,
                                         starsUpdatedAt: child.starsUpdatedAt)
        }
        return stars
    }

    /// §4.8 出處寫入點 (e)（`SelfWrittenStars`）：合併 canonical 之後，本機星星三元組和
    /// canonical **完全相同**的小孩——本機值裡沒有任何別台的東西，記成出處。
    /// 只比三元組全等（含時鐘）：合併只會整組採用 canonical 或整組保留本機，全等就代表
    /// 這一刻本機＝canonical；保留本機的那些（可能混了別台鏡射來的星星）一個都不碰。
    /// 呼叫點只在成員路線 ③ 與建立者路線的合併之後（都在合併存檔成功之後）。
    private static func noteStarsMatchingCanonical(local: [UUID: StarsValue],
                                                   canonical: FamilySnapshotData,
                                                   code: String) {
        var matching: [UUID: StarsValue] = [:]
        for child in canonical.children {
            guard let id = child.id, let value = local[id] else { continue }
            let canonicalValue = StarsValue(currentStars: child.currentStars,
                                            totalStarsEarned: child.totalStarsEarned,
                                            starsUpdatedAt: child.starsUpdatedAt)
            if value == canonicalValue { matching[id] = value }
        }
        SelfWrittenStars.record(matching, code: code)
    }

    /// §3.1 步驟 6a（SYNC_PR5_DESIGN.md:327）：把本機 store 的星星重算成
    /// 「canonical ＋ 這台還沒被套用的事件」，值不同才寫回；§4.8 判定為「無法解釋」的
    /// 小孩跳過不覆蓋，只記下差異與發現時間（寬限期後由 `SyncConfirmationCardsView` 的 §4.8 卡收尾）。
    ///
    /// **沒有這一段，PR6a 上線後必然出現幽靈星星**：建立者把成員的事件判成「等家長確認後
    /// 略過」（`extDecidedStarEvents`）時 canonical 的星星不動，成員本機卻已經加過、
    /// starsUpdatedAt 又比較新，`SnapshotMergeService.swift:678-680` 的最後寫入者勝
    /// 讓本機值一直贏，那幾顆星永遠退不回去。
    ///
    /// 純函式的部分全在 `StarEventLedger`；這裡只負責取值、寫回與持久化 §4.8 的旗標。
    /// 開關關閉時這個函式沒有呼叫點（`performMemberSync` 只在成員路線跑）。
    @discardableResult
    private func recalculateLocalStars(family: Family, profiles: [UserProfile], context: ModelContext,
                                       code: String, record: FamilyRecordDTO, epoch: String,
                                       events: [StarEvent], extras: FamilyRecordExtras,
                                       discarded: DiscardList, now: Date) -> Bool {
        // 基準 B 只能是「伺服器記錄解碼出來、還沒合併」的值（型別層面由 `ServerBaseline`
        // 保證）。解不開就這一輪不動星星——沒有基準就沒有正確答案。
        guard let baseline = ServerBaseline(serverRecord: record) else { return false }

        let hidden = PendingChildDeletions.ids()
        let children = (family.profiles ?? profiles).filter { $0.role == .child }
        // `knownChildIds` **不含** PendingChildDeletions，和建立者路線 `CreatorRoundContent.knownChildIds`
        // 同一條規則：等家長決定刪除的小孩不算「已知」，他的事件留成 `heldForMissingChild`、不算進
        // 顯示值（§4.4 I5）。下面的迴圈本來就跳過 hidden，所以這裡只是讓兩條路線的規則長得一樣；
        // 事件本身留在 outbox 與成員記錄裡，等建立者那邊家長按［保留］後套用，或 90 天過期。
        let known = Set(children.map(\.id)).subtracting(hidden)
        // 成員端沒有「建立者第一次看到這筆事件」的伺服器時間，用事件自己的記錄時間當排序用的時間，
        // 並夾到 now。1.17.1 第二輪（D）：**不拿它計齡**（`ignoresAcceptanceWindow`）——這些都是這台自己還沒有
        // 結局的事件，不管多老都算進顯示值；年齡只由建立者以成員記錄的伺服器時間判（§4.5）。
        let candidates = events.map { DatedStarEvent(event: $0, serverSeenAt: min($0.at, now)) }
        // `events` 已經扣掉 A 與已決定（`MemberRecordPlanner.mergeEvents`）；`applied`
        // 與 `decided` 仍然照傳，讓 ledger 自己再擋一次。
        let expected = StarEventLedger.displayValues(
            StarApplyInput(base: baseline, candidates: candidates,
                           applied: extras.applied, decided: extras.decided,
                           register: extras.dailyBonus, epoch: epoch,
                           now: now, knownChildIds: known, clockPolicy: .keepCanonical,
                           ignoresAcceptanceWindow: true)
        )

        var diffs = UnexplainedStarStore.load(code: code)
        // PR7 §4.8 出處：這台自己最後寫進本機 store 的星星值（寫入點見 `SelfWrittenStars`）。
        let selfWritten = SelfWrittenStars.load(code: code)
        var selfWrittenUpdates: [UUID: StarsValue] = [:]
        var compared: Set<UUID> = []
        var changed = false
        for child in children {
            // canonical 沒有的小孩一律不碰：§6.3「只在這台」的小孩與等家長決定刪除的
            // 小孩都沒有基準，拿 0 當基準等於把他的星星清成 0。
            guard let canonicalValue = baseline.values[child.id],
                  !hidden.contains(child.id),
                  !discarded.profileIds.contains(child.id) else { continue }
            compared.insert(child.id)
            let localValue = StarsValue(currentStars: child.currentStars,
                                        totalStarsEarned: child.totalStarsEarned,
                                        starsUpdatedAt: child.starsUpdatedAt)
            let expectedValue = expected[child.id] ?? canonicalValue

            // §4.8：本機時鐘比 canonical 新、而且值對不起來 → 很可能是同一個 Apple ID
            // 上的另一台（1.16 或還沒發布的 1.17）改的。這一輪不覆蓋——除非出處判定
            // 說這筆較新的本機值是**這台自己寫的**（下一段）。
            if StarEventLedger.isUnexplained(local: localValue, canonical: canonicalValue,
                                             expected: expectedValue) {
                // PR7 §4.8「已知殘留」：本機值和「自己最後寫進 store 的值」三元組全等
                // （含時鐘）＝差異是這台自己造成的殘留，不是別台鏡射來的 → 直接採用
                // 重算值、清旗標、不出卡片。**判定只能靠出處，不能靠「沒有待套用事件」**
                // ——F18（同 Apple ID 的 1.16 加扣星）正好一筆待套用事件都沒有，
                // 用後者會靜默蓋掉 1.16 的星星（§4.8 明文否決）。
                if !SelfWrittenStars.isSelfWritten(local: localValue,
                                                   recorded: selfWritten[child.id]) {
                    if var diff = diffs[child.id] {
                        diff.successfulReadsSince += 1
                        diff.localValue = localValue
                        diff.canonicalPlusPending = expectedValue
                        diffs[child.id] = diff
                    } else {
                        diffs[child.id] = UnexplainedStarDiff(childId: child.id, firstSeenAt: now,
                                                              localValue: localValue,
                                                              canonicalPlusPending: expectedValue)
                    }
                    continue
                }
            }

            // 差異消失（或本來就沒有差異、或是自己寫的殘留）：清掉旗標。清除條件是
            // 「差異消失」或「出處＝自己」，不是「沒有待套用的事件」（§4.8 明寫不採用後者）。
            diffs[child.id] = nil
            guard localValue.currentStars != expectedValue.currentStars
                    || localValue.totalStarsEarned != expectedValue.totalStarsEarned else {
                // 不用改寫：本機值本來就等於「canonical ＋ 自己的待套用事件」，一筆別台的星星都沒有，
                // 照樣記成出處（寫入點 (a)）。**這一條就是 §4.8「已知殘留」的解法**：自己加的星
                // 在這裡被記下來（時鐘是 PointsService 寫的那一刻），之後那筆事件在淨變動 0 的一輪
                // 被套用、canonical 時鐘沒前推，下一輪本機值仍然等於這份出處 → 直接採用重算值，
                // 不再留旗標、不出卡片（PR7 驗收必修 1）。
                selfWrittenUpdates[child.id] = localValue
                continue
            }
            child.currentStars = expectedValue.currentStars
            child.totalStarsEarned = expectedValue.totalStarsEarned
            // 寫回的星星時鐘照 canonical（§4.3）：憑空製造比 canonical 新的時鐘，
            // 下一輪就會把自己判成 §4.8 的無法解釋差異。
            child.starsUpdatedAt = expectedValue.starsUpdatedAt
            selfWrittenUpdates[child.id] = expectedValue
            changed = true
        }
        // 已經不在比對範圍的小孩（刪掉了、或變成只在這台）不留殘留旗標。
        UnexplainedStarStore.save(diffs.filter { compared.contains($0.key) }, code: code)

        if changed {
            do {
                try context.save()
            } catch {
                // 和 `SnapshotMergeService.apply` 同一種處理：存檔失敗就把這一輪的星星改動
                // 全部退回，不要讓半套的值留在 context 裡被畫面與下一輪匯出看見。
                // 出處也一筆都不記：store 裡實際還是舊值，記了會把別台稍後鏡射來的同值誤判成自己寫的。
                context.rollback()
                print("[FamilySync] star recalc save failed")
                return false
            }
        }
        // 寫入點 (a)：存檔成功了（或這一輪根本不用存），這些值從此是「這台交代得出來的」。
        SelfWrittenStars.record(selfWrittenUpdates, code: code)
        return changed
    }

    /// §7.3「開啟變成關閉」（PR7 驗收必修 6 的 S12）：成員第一次看到開關關閉的那一輪，
    /// 把本機星星重算成這一輪讀到的 canonical ＋ 這台自己還沒有結局的事件。
    ///
    /// * 1.17.1 第二輪（B）：**自己記的、尚未 applied／decided 的事件不退**（以前整個退回 canonical，F8）。
    ///   它們留在 outbox 與成員記錄上；開關關著時建立者不會套用，重新開啟一定換世代（§7.3），§6.5 檢視時由淨差額
    ///   （`MemberActivationPlanner.keepLocalStarEvents`）折進一筆新的保留事件——退掉的話，本機值裡就沒有它們，
    ///   §6.5 算不出差額，那些星星第二次消失。
    /// * **只還原這台自己造成的部分**：本機值裡交代不出來的那一份（本機 − 出處，§4.8 的 F18：
    ///   同 Apple ID 的舊版裝置鏡射來的星星）照樣留著，連同它的時鐘——那不是虛的星星，
    ///   還原成 canonical 會經私有庫鏡射回那台舊裝置，等於靜默刪掉（§4.8 明文不允許）。
    ///   沒有出處（交代不出任何部分）就整個還原成 canonical ＋ 自己的事件。
    /// * 等家長決定刪除的小孩、canonical 沒有的小孩（§6.3 只在這台）不碰，和 ⑥a 同一條規則。
    /// * **不刪任何東西**：成員記錄、outbox、ext* 都留著（呼叫端不碰）。§4.8 的旗標清掉：
    ///   關閉期間不跑 §4.8，那張卡的兩顆按鈕在關閉時都不再成立。
    /// * 讀不到基準（記錄不在、dataJSON 解不開）就不動（沒有基準就沒有正確答案），也不重試：
    ///   接著的 deactivate 已經停止記事件，1.16 的合併照常。
    /// * 存檔失敗就 rollback，和 ⑥a 同一種處理。
    private func restoreMemberStarsAfterSwitchOff(family: Family, profiles: [UserProfile],
                                                  context: ModelContext, record: FamilyRecordDTO?,
                                                  code: String) {
        guard let record, let baseline = ServerBaseline(serverRecord: record),
              Self.mayStillMerge(family: family, code: code) else {
            print("[FamilySync] switch-off restore skipped: no baseline")
            return
        }
        let hidden = PendingChildDeletions.ids()
        let anchors = SelfWrittenStars.load(code: code)
        let (extras, _) = FamilyRecordExtras.decode(from: record)
        let own = ownPendingDisplay(baseline: baseline, extras: extras, code: code,
                                    knownChildIds: Set((family.profiles ?? profiles)
                                        .filter { $0.role == .child && !hidden.contains($0.id) }.map(\.id)))
        var changed = false
        for child in (family.profiles ?? profiles) where child.role == .child {
            guard !hidden.contains(child.id), let canonical = baseline.values[child.id] else { continue }
            let local = StarsValue(of: child)
            // canonical ＋ 這台自己還沒有結局的事件（時鐘照 canonical）。
            var target = own[child.id] ?? canonical
            if let foreign = SelfWrittenStars.unaccounted(local: local, recorded: anchors[child.id]),
               foreign.cur != 0 || foreign.tot != 0 {
                target.currentStars = max(0, target.currentStars + foreign.cur)
                target.totalStarsEarned = max(0, target.totalStarsEarned + foreign.tot)
                target.starsUpdatedAt = local.starsUpdatedAt
            }
            guard target != local else { continue }
            child.currentStars = target.currentStars
            child.totalStarsEarned = target.totalStarsEarned
            child.starsUpdatedAt = target.starsUpdatedAt
            changed = true
        }
        UnexplainedStarStore.clear(code: code)
        guard changed else { return }
        do {
            try context.save()
        } catch {
            context.rollback()
            print("[FamilySync] switch-off restore save failed")
        }
    }

    /// 1.17.1 第二輪（B）：這台自己還沒有結局的事件——outbox（committed，以及 90 天移進 expired、仍是目前世代的）
    /// 扣掉這一份記錄的 A 與已決定清單。成員記錄上的那一份和 outbox 是同一批（記錄由 outbox 帶上去）。
    private func ownUnresolvedEvents(code: String, extras: FamilyRecordExtras) -> [StarEvent] {
        let epoch = extras.epoch ?? ""
        let expired = starOutbox.expiredEvents(code: code).filter { !epoch.isEmpty && $0.ep == epoch }
        return MemberOutboxResolution.unresolved(starOutbox.committedEvents(code: code) + expired,
                                                 applied: extras.applied, decided: extras.decided)
    }

    /// 1.17.1 第二輪（B）：canonical ＋ 這台自己還沒有結局的事件（`ownUnresolvedEvents`）的顯示值，和 ⑥a 同一個純函式。
    private func ownPendingDisplay(baseline: ServerBaseline, extras: FamilyRecordExtras, code: String,
                                   knownChildIds: Set<UUID>) -> [UUID: StarsValue] {
        let now = Date()
        let own = ownUnresolvedEvents(code: code, extras: extras)
        guard !own.isEmpty else { return baseline.values }
        return StarEventLedger.displayValues(
            StarApplyInput(base: baseline,
                           candidates: own.map { DatedStarEvent(event: $0, serverSeenAt: min($0.at, now)) },
                           applied: extras.applied, decided: extras.decided, register: extras.dailyBonus,
                           epoch: extras.epoch ?? "", now: now, knownChildIds: knownChildIds,
                           clockPolicy: .keepCanonical, ignoresAcceptanceWindow: true))
    }

    /// 1.17.1 第二輪（D）：「建立家庭的裝置已超過 N 天沒同步，這台的 M 顆星星要等它打開 App 才會進家庭資料」。
    /// N＝family 記錄的伺服器時間（建立者最後一次發布）到現在的天數；M＝這台自己還沒有結局的事件在 canonical 之上
    /// 多出的顆數（每個小孩只算多出來的，和 ⑥a 同一個純函式）。值真的變了才寫。
    private func noteCreatorQuiet(family: Family, profiles: [UserProfile], record: FamilyRecordDTO, epoch: String,
                                  events: [StarEvent], extras: FamilyRecordExtras, discarded: DiscardList, now: Date) {
        var quiet: MemberCreatorQuiet?
        if let baseline = ServerBaseline(serverRecord: record), !events.isEmpty {
            let hidden = PendingChildDeletions.ids()
            let children = (family.profiles ?? profiles).filter {
                $0.role == .child && !hidden.contains($0.id) && !discarded.profileIds.contains($0.id)
            }
            let display = StarEventLedger.displayValues(
                StarApplyInput(base: baseline,
                               candidates: events.map { DatedStarEvent(event: $0, serverSeenAt: min($0.at, now)) },
                               applied: extras.applied, decided: extras.decided, register: extras.dailyBonus,
                               epoch: epoch, now: now, knownChildIds: Set(children.map(\.id)),
                               clockPolicy: .keepCanonical, ignoresAcceptanceWindow: true))
            let stars = children.reduce(0) { sum, child in
                guard let canonical = baseline.values[child.id], let value = display[child.id] else { return sum }
                return sum + max(0, value.currentStars - canonical.currentStars)
            }
            quiet = MemberCreatorQuiet.make(lastPublishedAt: record.modificationDate, now: now, pendingStars: stars)
        }
        if memberCreatorQuiet != quiet { memberCreatorQuiet = quiet }
    }

    /// 1.17.1 第二輪（B）：開關關閉期間「這台還沒傳回的 N 顆星星留在這台」的 N——這台自己還沒有結局的事件
    /// 在 canonical 之上多出的顆數（每個小孩只算多出來的，扣星不抵別的小孩）。讀不到基準就是 0。
    private func pausedKeptStars(family: Family, profiles: [UserProfile], record: FamilyRecordDTO?,
                                 extras: FamilyRecordExtras, code: String) -> Int {
        guard let record, let baseline = ServerBaseline(serverRecord: record) else { return 0 }
        let hidden = PendingChildDeletions.ids()
        let children = (family.profiles ?? profiles).filter { $0.role == .child && !hidden.contains($0.id) }
        let display = ownPendingDisplay(baseline: baseline, extras: extras, code: code,
                                        knownChildIds: Set(children.map(\.id)))
        return children.reduce(0) { sum, child in
            guard let canonical = baseline.values[child.id], let value = display[child.id] else { return sum }
            return sum + max(0, value.currentStars - canonical.currentStars)
        }
    }

    /// §3.1 步驟 4／§3.5／§3.6：把自己的成員記錄收掉。
    /// 三個入口共用 `MemberRecordStore.retireMine`（離線時進重試佇列，不猜記錄名字）。
    private func retireMemberRecord(code: String, me: String, reason: MemberRecordStore.RetireReason) async {
        await memberStore.retireMine(code: code, me: me, reason: reason)
    }

    /// §3.6：整個家庭被刪除時，每台 1.17 成員裝置要自己刪掉自己的成員記錄。
    ///
    /// `MemberSyncState.<code>` 只有 `StarEventRecorder.activate`／`deactivate` 會寫，
    /// 而它們的唯一呼叫點是成員／建立者路線——**開關關閉時這個 key 從來沒被寫過**，
    /// 所以 1.16 行為下這裡只有一次 UserDefaults 讀取，一個網路呼叫都不多打。
    private func cleanUpMemberRecordAfterFamilyDeletion(code: String, status: RemoteDeletionStatus) async {
        guard status.isDeleted else { return }
        guard let state = MemberSyncState.load(code: code) else { return }
        // 1.17 第 6a 個 PR（設計 §2 步驟 1）：建立者**自己**沒有成員記錄——`retireMine` 會先
        // `locateMine`，找不到就進不了刪除，等於白打一次網路呼叫。這台曾經以建立者身分啟用過
        // 記錄器（role＝creator）就直接略過。
        guard state.role != FamilySyncRoute.creator.diagnosticName else { return }
        guard let me = await currentUserRecordName(), !me.isEmpty else { return }
        await retireMemberRecord(code: code, me: me, reason: .leaving)
    }

    /// §3.5 的重試佇列：同步這一輪順手試一次（`performSync` 開頭）。
    /// 佇列空的時候只有一次 UserDefaults 讀取。
    private func drainMemberRecordCleanupQueue() async {
        await retryPendingMemberRecordCleanup()
    }

    /// §3.5 的重試佇列（PR7 驗收必修 2）：**App 冷啟動與每次回前景**各試一次
    /// （`KidHabitTrackerApp.init` 與 `scenePhase == .active`），同步那一輪也會試。
    ///
    /// **不看家庭代碼、不看有沒有家庭**：成員離線時離開家庭，本機代碼已經清掉，`sync()`／`performSync`
    /// 一開頭就 return——只靠同步那一個呼叫點的話，那筆還帶著明文家庭資料的成員記錄會永遠留在
    /// 公開庫（F14）。佇列本身跨家庭保留（`PendingMemberRecordCleanup`，不在 `DeviceLocalWipe` 的清單裡），
    /// 刪除只需要記錄名字，不需要代碼。
    ///
    /// 佇列空的時候只有一次 UserDefaults 讀取、一個網路呼叫都不打——開關從沒開過的家庭永遠是空的
    /// （唯一的寫入點是成員路線與成員的離開流程）。沒登入 iCloud 時不試（`CKContainer` 會 trap）。
    /// 同一時間只跑一趟（冷啟動與第一次回前景幾乎同時觸發）。
    func retryPendingMemberRecordCleanup() async {
        guard !memberRecordCleanupInFlight else { return }
        guard !PendingMemberRecordCleanup.entries().isEmpty, Self.isICloudSignedIn else { return }
        memberRecordCleanupInFlight = true
        defer { memberRecordCleanupInFlight = false }
        // 1.17.3（P2-1 D3）：「離開／只清除這台」的項目要知道這台的代號，才分得出記錄上哪一個是自己的。
        await memberStore.drainCleanupQueue(deviceTag: memberDeviceTag)
    }

    // MARK: - Fetch (join flow)

    /// 1.17.1 第二輪（F6）：「還原這份備份的星星」確認視窗的「家庭資料目前 N 顆」——讀一次 family-<code>，
    /// 回傳 canonical（伺服器 dataJSON，還沒合併）每個小孩的目前星星。沒有代碼、使用者關了 iCloud 同步、
    /// 未登入、離線或解不開一律 nil（畫面就不寫那一行）。唯讀，不改任何東西。
    func canonicalCurrentStars(code: String) async -> [UUID: Int]? {
        guard !code.isEmpty, Self.isICloudSignedIn, FamilySyncGate.publicSyncConsented(),
              let record = try? await gateway.fetchFamilyRecord(name: "family-\(code)"),
              let baseline = ServerBaseline(serverRecord: record) else { return nil }
        return baseline.values.mapValues(\.currentStars)
    }

    /// Fetches and decodes the snapshot stored under `code`.
    /// Throws `SyncError.familyDeleted` if a *verified* deletion tombstone is
    /// present (1.16 R5: ignored legacy/unverified tombstones do not block a
    /// join), `SyncError.needsUpgrade` if the record was written by a newer
    /// app, and `FamilyCloudError` with `code == .unknownItem` if no record
    /// exists. Callers map errors through `FamilyJoinFailure` (R6).
    func fetchSnapshot(code: String) async throws -> FamilySnapshotData {
        // 加入是使用者明確要求的雲端動作：不看「啟用 iCloud 同步」開關（加入後的同步才看）。
        if await performRemoteDeletionCheck(code: code).status.isDeleted {
            throw SyncError.familyDeleted
        }
        let record = try await gateway.fetchFamilyRecord(name: "family-\(code)")
        // WP1：加入時釘住建立者（之後判斷刪除標記、刪除權限都以它為準）。
        await pinCreator(of: record, code: code)
        guard let data = record.dataJSON else { throw SyncError.invalidData }
        if SnapshotVersionProbe.isFromNewerApp(data) {
            throw SyncError.needsUpgrade
        }
        return try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
    }

    /// 1.17.4 第 2 項：加入用的查詢＝`fetchSnapshot` 同一套（刪除標記、釘住建立者、版本閘門、解碼），多回一個
    /// 「記錄的建立者和這台是不是同一個 Apple ID」（`SameAppleIDJoinPolicy` 用）。同一筆記錄算，不多讀一次。
    /// 建立者回 `__defaultOwner__` 直接判成同一人、不問身分；回實名才問一次（同 App 生命週期快取）；拿不到＝unknown。
    /// `fetchSnapshot` 本身不改（設定頁「重新連結」照用它）。
    func lookupFamilyForJoin(code: String) async throws -> (snapshot: FamilySnapshotData, relation: AppleIDRelation) {
        if await performRemoteDeletionCheck(code: code).status.isDeleted {
            throw SyncError.familyDeleted
        }
        let record = try await gateway.fetchFamilyRecord(name: "family-\(code)")
        await pinCreator(of: record, code: code)
        guard let data = record.dataJSON else { throw SyncError.invalidData }
        if SnapshotVersionProbe.isFromNewerApp(data) {
            throw SyncError.needsUpgrade
        }
        let snapshot = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
        let creator = record.creatorUserRecordName
        var me: String?
        if let creator, !creator.isEmpty, creator != CKCurrentUserDefaultName {
            me = await currentUserRecordName()
        }
        return (snapshot, AppleIDRelation.classify(recordCreatorName: creator, currentUserName: me))
    }

    // MARK: - Delete (family-level tombstone record)

    /// 1.16 家庭刪除修正（R4／R7）：只有「刪除整個家庭」會走這裡，而且只給 creator
    /// 與 unknown 角色（member 在 UI 上沒有入口，見 FamilyDeletionOptions）。
    ///
    /// 順序：
    ///   0. 先讀 `family-<code>`（順便釘住建立者），確認這台登入的 Apple ID 就是**釘住的
    ///      建立者**（WP1：FamilyCreatorPin，不是當下記錄的建立者、也不等 permissionFailure——
    ///      公開庫 _icloud＝Write 時別的 Apple ID 也刪得掉資料記錄，權限錯誤不會出現）。
    ///      不是 → `.notPermitted`、**什麼都不寫**；讀不到（離線）或分不出 → `.failed`、
    ///      什麼都不寫。沒有釘住的建立者、資料記錄也不在 → 照常繼續（沒有家庭資料可保護）。
    ///   1. upsert `family-<code>-tombstone`，dataJSON 帶 v2 標記
    ///      `{"v":2,"issuer":…,"deviceId":…,"issuedAt":…}`（既有 BYTES 欄位，
    ///      不改 Production schema）。
    ///   2. 刪 `family-<code>` 資料記錄（unknownItem＝已經不在，算成功）。
    ///   3. 第 2 步失敗 → **回滾**：先確認資料記錄還在（刪除請求其實成功、只是回應沒
    ///      收到時，撤回標記會讓別台以為家庭還在、重建資料記錄），還在才刪掉第 1 步寫的
    ///      標記。不能留下「標記在、資料也在」讓舊版裝置自己把自己清空（事故就是這樣）。
    ///
    /// 別的 Apple ID 已經建過一筆標記（例如 1.13 的成員寫的）：_icloud＝Write 時第 1 步
    /// 改寫成功（lastModifiedUserRecordID 變成建立者 → 其他裝置判 deletedByCreator）；
    /// _icloud＝Create 時拿到 permissionFailure，照樣做第 2 步——資料記錄不在＋不是建立者
    /// 寫的標記＝其他裝置判 deletedUnverified，一樣顯示「這個家庭已被刪除」頁（不自動清）。
    ///
    /// 不在這裡碰私有 zone 與旅行 zone：呼叫端只有在這一步成功後才繼續（R7）。
    func markRemoteAsDeleted(code: String, issuer: FamilyDeletionMarker.Issuer) async -> RemoteFamilyDeleteResult {
        guard !code.isEmpty else { return .deleted }
        // 未登入 iCloud：不碰 CKContainer（init 會 trap）。什麼都沒寫。
        guard Self.isICloudSignedIn else { return .failed(cloudUncertain: false) }
        isSyncing = true
        syncError = nil
        defer { isSyncing = false }

        // 記錄名（1.16 是 CKRecord.ID）。名稱維持 dataID／tombstoneID：
        // FamilyMembershipTests 斷言 rollbackTombstone 的呼叫字面值。
        let dataID = "family-\(code)"
        let tombstoneID = "family-\(code)-tombstone"

        // ---- 0. 權限預檢（寫任何東西之前；WP1：以釘住的建立者為準）------------------
        let familyRecordExists: Bool
        switch await fetchFamilyRecord(code: code) {   // 讀得到就順便釘住建立者
        case .found:
            familyRecordExists = true
        case .missing:
            familyRecordExists = false
        case .failed(let error):
            syncError = String(localized: "刪除雲端資料失敗：\(error.localizedDescription)")
            return .failed(cloudUncertain: false)
        }
        let me = await currentUserRecordName()
        switch FamilyDeletionPolicy.cloudPermission(
            pinnedCreator: FamilyCreatorPin.pinned(code: code),
            currentUserName: me,
            familyRecordExists: familyRecordExists
        ) {
        case .allowed:
            break
        case .notPermitted:
            return .notPermitted
        case .unverifiable:
            syncError = String(localized: "無法確認這台的 iCloud 帳號是否建立了這個家庭")
            return .failed(cloudUncertain: false)
        }

        // ---- 1. 標記 -------------------------------------------------------
        var wroteTombstone = false
        do {
            try await saveOverwritingTombstone(name: tombstoneID, code: code, issuer: issuer)
            wroteTombstone = true
        } catch let error as FamilyCloudError where error.effectiveCode == .permissionFailure {
            // 另一個 Apple ID 建的標記已經在了（_icloud＝Create：改不動也刪不掉），照樣去刪資料記錄。
        } catch {
            // 寫入的回應沒收到＝可能已經寫進去了。
            syncError = String(localized: "刪除雲端資料失敗：\(error.localizedDescription)")
            return .failed(cloudUncertain: true)
        }

        // ---- 2. 資料記錄 -----------------------------------------------------
        do {
            try await gateway.deleteRecord(name: dataID)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            // already gone
        } catch {
            let permissionDenied = (error as? FamilyCloudError)?.effectiveCode == .permissionFailure
            switch await rollbackTombstone(tombstoneID, wroteTombstone: wroteTombstone, dataID: dataID) {
            case .familyRecordGone:
                // 刪除其實成功了（只是回應沒收到）。
                lastSyncTime = Date()
                return .deleted
            case .rolledBack:
                if permissionDenied { return .notPermitted }
                syncError = String(localized: "刪除雲端資料失敗：\(error.localizedDescription)")
                return .failed(cloudUncertain: false)
            case .unverified:
                syncError = String(localized: "刪除雲端資料失敗：\(error.localizedDescription)")
                return .failed(cloudUncertain: true)
            }
        }

        lastSyncTime = Date()
        return .deleted
    }

    private enum TombstoneRollback { case rolledBack, familyRecordGone, unverified }

    private func rollbackTombstone(_ tombstoneID: String, wroteTombstone: Bool, dataID: String) async -> TombstoneRollback {
        do {
            _ = try await gateway.fetchFamilyRecord(name: dataID)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            return .familyRecordGone
        } catch {
            return .unverified
        }
        guard wroteTombstone else { return .rolledBack }
        do {
            try await gateway.deleteRecord(name: tombstoneID)
            return .rolledBack
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            return .rolledBack
        } catch {
            // 標記留著、資料記錄還在：1.16 裝置忽略它（RemoteDeletionStatus 只在資料記錄
            // 不在時才採信）；進行中紀錄保留，設定頁會再請使用者重試或撤回。
            print("[FamilyDelete] tombstone rollback failed: \(error)")
            return .unverified
        }
    }

    /// 1.16（R7）：撤回沒做完的「刪除整個家庭」。先看資料記錄：
    /// * 還在 → 刪掉這台可能留下的標記（別的 Apple ID 建的刪不掉，那不是這次造成的，
    ///   1.16 裝置本來就忽略它）→ `.restored`。
    /// * 不在、但有釘住的建立者（＝這台）寫的標記 → 這次的刪除已生效，無法撤回 → `.alreadyDeleted`
    ///   （第四輪審查：呼叫端讓使用者選保留或刪除這台的資料，不再自動清本機）。
    /// * 不在、標記卻不是釘住的建立者寫的 → 別的裝置刪的 → `.deletedByOther`（呼叫端還原代碼後走建立者修復）。
    /// * 不在、也沒有標記 → 從沒上傳過，沒有東西被刪 → `.restored`。
    /// * 查不到（含拿不到這台的帳號）→ `.failed`。
    func cancelWholeFamilyDeletion(code: String) async -> WholeFamilyDeletionCancelResult {
        guard !code.isEmpty else { return .restored }
        guard Self.isICloudSignedIn else { return .failed }
        let dataName = "family-\(code)"
        let tombstoneName = "family-\(code)-tombstone"
        do {
            _ = try await gateway.fetchFamilyRecord(name: dataName)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            do {
                let tombstone = try await gateway.fetchFamilyRecord(name: tombstoneName)
                guard let me = await currentUserRecordName() else { return .failed }
                let writers = TombstoneLookup.writers(
                    creator: tombstone.creatorUserRecordName,
                    lastModifier: tombstone.lastModifiedUserRecordName,
                    currentUserName: me
                )
                return WholeFamilyDeletionCancelResult.forMissingFamilyRecord(
                    tombstoneWriters: writers,
                    pinnedCreator: FamilyCreatorPin.pinned(code: code)
                )
            } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
                return .restored
            } catch {
                return .failed
            }
        } catch {
            return .failed
        }
        do {
            try await gateway.deleteRecord(name: tombstoneName)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem || error.effectiveCode == .permissionFailure {
            // 沒有標記，或不是這個 Apple ID 建的。
        } catch {
            return .failed
        }
        return .restored
    }

    /// 1.16（R5）：取代 1.13 的 `isRemotelyDeleted -> Bool`。只要狀態的呼叫點（同步閘門）用這個。
    func remoteDeletionStatus(code: String) async -> RemoteDeletionStatus {
        await remoteDeletionCheck(code: code).status
    }

    /// 冷啟動／回前景／同步閘門：先查標記；有標記才查資料記錄，交給
    /// `RemoteDeletionStatus.classify` 決定（矩陣見 FamilyMembership.swift 與 spec §十四）。
    /// 網路錯誤一律 `.checkFailed`（isDeleted＝false，沿用 fail-safe）。
    /// WP1（審查 destructive A10）：使用者親手關掉「啟用 iCloud 同步」時完全不碰雲端；開關是 App
    /// 為了清除這台而關的（第四輪審查），家庭同步照常，刪除檢查也照常。
    func remoteDeletionCheck(code: String) async -> RemoteDeletionCheck {
        guard FamilySyncGate.publicSyncConsented() else { return .notChecked }
        let check = await performRemoteDeletionCheck(code: code)
        // 實測前必修 F（§3.6、F14）：判定出「已刪除」的**每一個**地方都要清自己的成員記錄——冷啟動
        // （`KidHabitTrackerApp` 先查刪除、存下「已被刪除」頁、就不再同步）、回前景的檢查、同步閘門。
        // 以前只有同步閘門那一條會清，冷啟動那一條存了頁面之後 `FamilySyncGate` 就把之後每一輪同步
        // 擋在清理之前，這台的成員記錄（帶明文家庭資料）永遠留在公開庫。
        // 在背景跑、不擋回傳：「已被刪除」頁出現的時機和以前一樣。
        startMemberRecordCleanupAfterFamilyDeletion(code: code, status: check.status)
        return check
    }

    /// 實測前必修 F：開始（或沿用進行中的那一趟）家庭刪除後的成員記錄清理。
    ///
    /// 不是 1.17 成員（`MemberSyncState.<code>` 不在、或角色是建立者）時只有一次 UserDefaults 讀取，
    /// 不開 Task、不打任何網路呼叫——開關從沒開過的家庭，刪除檢查和 1.16 逐字相同。
    /// 清理本身（`cleanUpMemberRecordAfterFamilyDeletion`）是冪等的：記錄已經不在就只是一次查找；
    /// 刪不掉（離線）時內容先清空、名字進 `PendingMemberRecordCleanup`，下一次查到已刪除或回前景再試。
    private func startMemberRecordCleanupAfterFamilyDeletion(code: String, status: RemoteDeletionStatus) {
        guard status.isDeleted, familyDeletionCleanupTask == nil,
              let state = MemberSyncState.load(code: code),
              state.role != FamilySyncRoute.creator.diagnosticName else { return }
        familyDeletionCleanupTask = Task { @MainActor [weak self] in
            await self?.cleanUpMemberRecordAfterFamilyDeletion(code: code, status: status)
            self?.familyDeletionCleanupTask = nil
        }
    }

    /// 加入家庭（使用者明確要求）也走這裡，所以本身不看同步開關。
    private func performRemoteDeletionCheck(code: String) async -> RemoteDeletionCheck {
        // 未登入 iCloud：cold start / 回前景都會經過這裡，守門避免
        // 「加入家庭後登出 iCloud」的裝置一開 app 就 trap。沒查＝notChecked（fail-safe）。
        guard Self.isICloudSignedIn else { return .notChecked }
        guard !code.isEmpty else { return .notDeleted }

        let tombstone: FamilyRecordDTO
        do {
            tombstone = try await gateway.fetchFamilyRecord(name: "family-\(code)-tombstone")
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            return .notDeleted
        } catch {
            return RemoteDeletionCheck(status: .checkFailed, currentUserIsPinnedCreator: false)
        }

        let familyRecord: FamilyRecordLookup
        switch await fetchFamilyRecord(code: code) {   // 讀得到就順便釘住建立者
        case .found: familyRecord = .found
        case .missing: familyRecord = .missing
        case .failed: familyRecord = .failed
        }

        // 標記的身分只看伺服器填的欄位（誰建立、誰最後改寫），客戶端偽造不了。
        let me = await currentUserRecordName()
        let writers = TombstoneLookup.writers(
            creator: tombstone.creatorUserRecordName,
            lastModifier: tombstone.lastModifiedUserRecordName,
            currentUserName: me
        )
        // 第四輪審查：拿不到這台的帳號時當成沒查到（evaluate），不會誤存「已被刪除」頁。
        let check = RemoteDeletionCheck.evaluate(
            tombstone: .found(marker: FamilyDeletionMarker.decode(tombstone.dataJSON), writers: writers),
            familyRecord: familyRecord,
            pinnedCreator: FamilyCreatorPin.pinned(code: code),
            currentUserName: me
        )
        if check.status == .ignoredNotByCreator || check.status == .creatorDeletionPending {
            print("[FamilyDelete] tombstone for \(code) ignored: \(check.status)")
        }
        return check
    }

    /// 資料記錄不在時，這台能不能建新的 `family-<code>`（WP1，審查 snapshot A8）：
    /// * 建立者修復（呼叫端已驗證這台的 Apple ID＝釘住的建立者）→ 可以。
    /// * 釘住的建立者是別的 Apple ID → 不行：建新記錄會讓家庭改掛在這台的 Apple ID 名下。
    /// * 其他（新代碼第一次上傳、舊版升上來還沒釘）→ **重新**查一次標記，沒有標記才建。
    ///   建立者刪除時先寫標記再刪資料記錄，所以在「資料記錄不在」之後再查一定看得到標記，
    ///   不會在建立者刪除的空檔以這台的 Apple ID 讓家庭復活。
    private func mayCreateFamilyRecord(code: String, mode: SyncMode) async -> Bool {
        if mode == .creatorRestore { return true }
        if let pinned = FamilyCreatorPin.pinned(code: code) {
            guard let me = await currentUserRecordName(), me == pinned else { return false }
        }
        return await performRemoteDeletionCheck(code: code).status == .none
    }

    /// WP1 item 3：這台的 Apple ID＝釘住的建立者，遇到不是建立者寫的刪除標記（例如 1.13 的
    /// 成員按了「刪除所有家庭資料」）。
    ///   1. 重新讀標記：已經不在 → 略過；是建立者寫的 → `.deletedByCreator`（照一般已刪除處理）。
    ///   2. 資料記錄不在 → **先**用這台的資料重建（建立者修復，不受標記閘門限制；建新記錄只要 Create）。
    ///   3. 再刪掉標記：_icloud＝Write 成功；Create 時只有寫它的帳號刪得掉 → permissionFailure，
    ///      只在這台忽略（1.16 裝置本來就忽略非建立者的標記，資料記錄在就照常同步）。
    /// 第四輪審查（資料安全 nit）：以前先刪標記、再重建，中間有一兩秒「沒標記、也沒記錄」——1.13／1.16.0 (1)
    /// 的同步遇到 unknownItem 會直接建新記錄、還沒釘住建立者的新版成員重查標記也會放行，記錄就改掛在
    /// 那台的 Apple ID 名下（之後權限退回 Create，建立者反而寫不回、也刪不掉）。先重建就沒有這個空檔：
    /// 重建期間其他裝置看到的是「標記在、記錄不在」（照舊不建），重建後是「標記在、記錄在」（新版忽略標記）。
    /// 任何網路錯誤 → `.failed`：什麼都不清，下次回前景再試。
    func repairForeignDeletion(code: String, family: Family, profiles: [UserProfile], context: ModelContext) async -> ForeignDeletionRepair {
        guard FamilySyncGate.allows(code: code), Self.isICloudSignedIn else { return .failed }
        guard let pinned = FamilyCreatorPin.pinned(code: code),
              let me = await currentUserRecordName(), me == pinned else { return .notCreator }

        let tombstoneName = "family-\(code)-tombstone"
        var tombstonePresent = false
        do {
            let tombstone = try await gateway.fetchFamilyRecord(name: tombstoneName)
            let writers = TombstoneLookup.writers(
                creator: tombstone.creatorUserRecordName,
                lastModifier: tombstone.lastModifiedUserRecordName,
                currentUserName: me
            )
            if writers.contains(pinned) { return .deletedByCreator }
            tombstonePresent = true
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            // 標記已經不在
        } catch {
            print("[FamilyDelete] foreign tombstone repair failed: \(error)")
            return .failed
        }

        var familyRestored = false
        switch await fetchFamilyRecord(code: code) {
        case .found:
            break
        case .failed:
            return .failed
        case .missing:
            while syncInFlight, let running = syncTask {
                _ = await running.value
            }
            let task = startSyncTask(family: family, profiles: profiles, context: context, code: code, mode: .creatorRestore)
            guard await task.value else { return .failed }
            familyRestored = true
        }

        guard tombstonePresent else { return .removed(familyRestored: familyRestored) }
        do {
            try await gateway.deleteRecord(name: tombstoneName)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            // 同時被別台刪掉了
        } catch let error as FamilyCloudError where error.effectiveCode == .permissionFailure {
            return .keptAndIgnored(familyRestored: familyRestored)
        } catch {
            // 記錄已經重建（或本來就在），新版裝置照常同步；標記下次回前景再刪。
            print("[FamilyDelete] foreign tombstone delete failed: \(error)")
            return familyRestored ? .keptAndIgnored(familyRestored: true) : .failed
        }
        return .removed(familyRestored: familyRestored)
    }

    /// 1.16（R1／R3）：這台裝置的 iCloud 帳號是不是這個家庭的建立者。WP1：比對**釘住的
    /// 建立者**（還沒釘就先讀一次 `family-<code>` 釘住）。拿不到 → `.unknown`。只用在說明
    /// 文案與角色推定。
    func creatorRelation(code: String) async -> AppleIDRelation {
        guard Self.isICloudSignedIn, !code.isEmpty else { return .unknown }
        if FamilyCreatorPin.pinned(code: code) == nil {
            _ = await fetchFamilyRecord(code: code)
        }
        let me = await currentUserRecordName()
        return AppleIDRelation.classify(pinnedCreator: FamilyCreatorPin.pinned(code: code), currentUserName: me)
    }

    private enum FamilyRecordFetch {
        case found(FamilyRecordDTO)
        case missing
        case failed(Error)
    }

    /// 讀 `family-<code>`；讀得到就釘住建立者（還沒釘才寫）。
    private func fetchFamilyRecord(code: String) async -> FamilyRecordFetch {
        do {
            let record = try await gateway.fetchFamilyRecord(name: "family-\(code)")
            await pinCreator(of: record, code: code)
            return .found(record)
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            return .missing
        } catch {
            return .failed(error)
        }
    }

    /// WP1：把記錄的建立者釘成這個代碼的建立者（`__defaultOwner__` 換成這台帳號的實名）。
    private func pinCreator(of record: FamilyRecordDTO, code: String) async {
        guard FamilyCreatorPin.pinned(code: code) == nil else { return }
        let raw = record.creatorUserRecordName
        let me = raw == CKCurrentUserDefaultName ? await currentUserRecordName() : nil
        FamilyCreatorPin.pinIfAbsent(AppleIDRelation.resolvedName(raw, currentUserName: me), code: code)
    }

    /// 1.17：換了家庭代碼（或第一次同步）時，把上一個家庭留下的 1.17 狀態清掉。
    private func resetFamilyStatusIfCodeChanged(_ code: String) {
        guard familyStatusCode != code else { return }
        // PR7：決定佇列與發現觸發只在「真的換了家庭」時作廢。程序啟動後的第一輪
        // （nil → code）不可能帶著別的家庭的殘留（都是記憶體狀態），而「先按決定、
        // 立刻同步」的呼叫順序必須成立——第一輪就把剛按的決定清掉會讓它無聲消失。
        let hadPreviousFamily = familyStatusCode != nil
        familyStatusCode = code
        memberUploadNotAllowed = false
        lastDownloadSyncTime = nil
        familyDataSizeWarning = false
        memberSyncHaltedPinMismatch = false
        memberWaitingForCreatorUpgrade = false
        memberRemovedFromFamily = false
        memberNeedsActivationReview = false
        memberUploadState = .idle
        memberPausedStarEvents = nil
        memberRecordDiagnostic = nil
        memberClockAheadBy = nil
        memberLastWrite = nil
        twoWaySyncRoute = nil
        memberExpiredStarEvents = 0
        memberSkippedStarEvents = 0
        creatorExpiredStarEvents = 0
        memberPendingDeletions = 0
        creatorExtrasRebuilt = false
        creatorMembersNeedingUpgrade = 0
        creatorStoppedAbsorbing = false
        creatorRefusedAtCapacity = 0
        creatorLegacyOverwrite = nil
        creatorRoundDiagnostic = nil
        creatorHeldDeletions = []
        creatorDeletionLog = []
        creatorNewDeletionBanner = nil
        creatorRoster = nil
        memberRosterStatus = nil
        creatorPendingConfirmations = []
        creatorClampAlerts = []
        creatorRebuiltNoticeEpoch = nil
        creatorEpoch = nil
        if lastFamilySwitchReading != nil { lastFamilySwitchReading = nil }
        lastGateAppConfigInputs = nil
        if debugOverrideStall != nil { debugOverrideStall = nil }
        if switchReopenBlocked { switchReopenBlocked = false }
        if hadPreviousFamily {
            pendingRosterDecisions = []
            pendingDiscoveryTrigger = nil
        }
    }

    /// 1.17：寫回 family-<code> 的錯誤是不是「成員沒有寫入權限」（純判定在 FamilyUploadRejection）。
    /// 只有權限類錯誤才去問這台的 Apple ID，其他錯誤不多打一次 CloudKit。
    private func isMemberUploadRejection(_ error: FamilyCloudError, code: String) async -> Bool {
        let effective = error.effectiveCode ?? .internalError
        guard effective == .permissionFailure || effective == .serverRejectedRequest else { return false }
        let me = await currentUserRecordName()
        let relation = AppleIDRelation.classify(pinnedCreator: FamilyCreatorPin.pinned(code: code), currentUserName: me)
        return FamilyUploadRejection.isMemberUploadRejection(code: effective, relation: relation)
    }

    /// gateway 內也有同一道 `isICloudSignedIn` 守門；兩邊都留著，注入 Fake 的測試才
    /// 模擬得出「這台沒登入 iCloud」。
    private func currentUserRecordName() async -> String? {
        guard Self.isICloudSignedIn else { return nil }
        return await gateway.currentUserRecordName()
    }

    // MARK: - §7.3 隱藏除錯選單（SYNC_PR7_DESIGN.md §4）

    /// 「同步實驗室」入口的雙閘：環境（sandbox／xcode）＋允許名單。
    /// **只在版本列連點之後呼叫**，絕不在同步路徑上（`AppTransaction.shared` 可能丟錯
    /// 或跳登入框）。App Store 環境在 `DebugSwitchOverride.isAvailable` 的第一道就斷
    /// （fail-closed），連點只是點了版本號、什麼都不發生。
    ///
    /// 實測前必修 A：讀到的環境與身分也存進 `debugOverrideContext`——家長接著在實驗室裡選的覆寫，
    /// 下一輪同步的閘門就讀得到，不必再等一次讀取。
    func syncLabAvailable() async -> Bool {
        let changes = accountChanges
        let environment = await environmentResolver()
        // PR7 驗收建議 10：先判環境再問身分——App Store（production）版連點版本號時，
        // 連 Apple ID 都不必去問（`isAvailable` 第一道就會斷）。
        guard DebugSwitchOverride.isEligibleEnvironment(environment) else {
            noteDebugOverrideContext(environment: environment, userRecordName: nil, accountChangesAtStart: changes)
            return false
        }
        let me = await currentUserRecordName()
        noteDebugOverrideContext(environment: environment, userRecordName: me, accountChangesAtStart: changes)
        return DebugSwitchOverride.isAvailable(environment: environment, userRecordName: me)
    }

    /// §7.3 隱藏選單的［立刻重讀開關］：不看新鮮度的 force 重讀。
    func refreshAppConfigNow() async {
        await appConfigReader.refresh()
        requestSyncIfAppConfigChanged()
    }

    /// 實測前必修第二輪（建議二）：設定頁同步卡的［清除開關覆寫］（家長 PIN 之後才呼叫）。
    ///
    /// 讀不到環境或身分時，同步實驗室的入口（`syncLabAvailable`）也過不了，同步卡是唯一的出口。
    /// 效果＝同步實驗室選回「跟隨遠端開關」：移除這台存的覆寫值，下一輪照 AppConfig 與家庭記錄上的開關走
    /// （AppConfig 新鮮可信而且是 0 → kill switch，建立者把記錄寫成關；快取過期 → 照家庭記錄上的開關）。
    /// 不碰雲端、不動任何資料；呼叫端接著自己 `sync(...)`。
    func clearDebugOverride() {
        DebugSwitchOverride.setStored(nil)
        if debugOverrideStall != nil { debugOverrideStall = nil }
    }

    /// 單筆操作的錯誤有時包在 partialFailure 裡。
    /// internal（非 private）：FamilyUploadStatusTests 驗「先拆 partialFailure 再判斷」。
    /// `nonisolated`：gateway（actor）也用同一份邏輯算 `FamilyCloudError.effectiveCode`。
    nonisolated static func effectiveCode(_ error: CKError) -> CKError.Code {
        if error.code == .partialFailure,
           let inner = error.partialErrorsByItemID?.values.first as? CKError {
            return inner.code
        }
        return error.code
    }

    // MARK: - Private Zone Wipe (deleteAllData)

    /// Removes the SwiftData/NSPersistentCloudKitContainer private zone so
    /// that cross-device image data, PIN hashes, and other personal info
    /// mirrored to CloudKit are actually deleted — not just removed locally.
    /// Must run AFTER `markRemoteAsDeleted` succeeded so the public tombstone
    /// is in place (1.16 R7: the delete-whole-family flow stops before this
    /// when the public deletion fails). Never used by "leave / clear only this
    /// device" — that zone is shared by every device on this Apple ID.
    ///
    /// Called unconditionally by the delete-all flow (even when no family
    /// code was ever shared) — `zoneNotFound` counts as success. Returns
    /// `false` on real failures so the UI can offer retry (S2.1.3).
    @discardableResult
    func wipePrivateZone() async -> Bool {
        guard Self.isICloudSignedIn else { return false }
        do {
            // zoneNotFound 在 gateway 內視為成功（already gone — fine）。
            try await gateway.deletePrivateMirrorZone()
            return true
        } catch {
            syncError = String(localized: "清除雲端私有區失敗：\(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Private Helpers

    /// Force-overwrite save — ONLY for the family-deletion sentinel record,
    /// where clobbering is exactly the intent. Snapshot data uploads go
    /// through the conditional-save path in `performSync` instead.
    private func saveOverwritingTombstone(name: String, code: String, issuer: FamilyDeletionMarker.Issuer) async throws {
        try await gateway.saveOverwritingFamilyRecord(name: name, fields: [
            "familyCode": .string(code),
            "updatedAt":  .date(Date()),
            "deviceName": .string(deviceIdentifier),
            "dataJSON":   .data(FamilyDeletionMarker(issuer: issuer, deviceId: deviceIdentifier).encoded())
        ])
    }

    /// Kept as a nested name for existing call sites; the type itself is
    /// file-scope so nonisolated code (FamilyJoinFailure) can match on it.
    typealias SyncError = FamilySyncError
}

enum FamilySyncError: Error, Sendable {
    case invalidData
    case familyDeleted
    case needsUpgrade
}

#if DEBUG
/// 1.17 第 3 個 PR：`CloudKitSyncService.isICloudSignedIn` 的測試覆寫。
///
/// 測試機（模擬器）永遠沒有登入 iCloud——`FileManager.ubiquityIdentityToken` 恆為 nil，
/// 所以 `sync()`／`syncAndWait`／`performRemoteDeletionCheck` 的第一道守門就返回，
/// 注入 Fake gateway 也跑不到任何一行同步邏輯。規格 §12 第 3 列要的「以 Fake 跑的
/// 第一批行為測試」需要這個縫。
///
/// - 預設 `nil`＝**完全沿用 1.16 的判斷**，正式流程一個字都沒變。
/// - 整個型別包在 `#if DEBUG` 裡，Release 建置根本不存在（`isICloudSignedIn` 的
///   函式本體在 Release 下就是原本那一行）。
/// - `nonisolated(unsafe)`：Swift 6 嚴格併發下可變 static 的唯一寫法。只有測試會寫，
///   而且在 `setUp`／`tearDown` 的 MainActor 上寫，不會和同步流程並行改動。
enum ICloudSignInTestOverride {
    nonisolated(unsafe) static var forced: Bool?
}
#endif

/// `markRemoteAsDeleted` 的結果（1.16 R4）。
enum RemoteFamilyDeleteResult: Equatable, Sendable {
    /// 標記在、資料記錄已刪。
    case deleted
    /// 這個 Apple ID 不是資料記錄的建立者：什麼都沒留下（預檢就擋下，或自己寫的標記已撤回）。
    case notPermitted
    /// 網路／CloudKit 錯誤。`cloudUncertain` false＝確定雲端沒有變動（沒寫東西，或標記
    /// 已確認撤回）；true＝可能留下了標記（寫入或撤回的回應沒收到），要重試或撤回才確定。
    case failed(cloudUncertain: Bool)
}

// MARK: - Keychain helper (device-scoped strings)

/// Minimal generic-password store for small identifier strings. Every item
/// is written with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, so it
/// is readable during background sync after the first unlock but never
/// migrates to another device via backup/restore (S2.2.2).
/// All methods fail soft (nil / false) — callers keep a UserDefaults
/// fallback so a broken Keychain can't take sync down.
enum KeychainStore {
    private static let service = "com.austinweng.KidHabitTracker"

    private static func baseQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }

    static func string(for key: String) -> String? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Upserts `value` under `key`. Returns `false` when the Keychain
    /// rejects both the add and the update path.
    @discardableResult
    static func set(_ value: String, for key: String) -> Bool {
        let data = Data(value.utf8)
        var addQuery = baseQuery(for: key)
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess { return true }
        guard addStatus == errSecDuplicateItem else { return false }
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        return SecItemUpdate(baseQuery(for: key) as CFDictionary, update as CFDictionary) == errSecSuccess
    }
}
