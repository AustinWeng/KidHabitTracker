import CloudKit
import CryptoKit
import Foundation

// MARK: - 成員記錄（SYNC_1.17_SPEC.md §2.4、§3.1、§3.5；SYNC_PR5_DESIGN.md §2）
//
// 切法和 PR3／PR4 一樣：**薄殼做 I/O、純函式做決策**。
//
//   MemberRecordStore      ← 只有這一層碰 gateway（三支方法：locateMine／save／retire）
//   MemberRecordPlanner    ← 全部 nonisolated 純函式，沒有 gateway、沒有持久狀態
//   MemberSnapshotCodec    ← 快照正規化、過濾、夾限、編碼與 SHA-256
//
// `CloudKitSyncService` 整個類別是 `@MainActor`，每多一個 await 就多一段重入窗口（F15），
// 所以「要不要寫、要寫什麼」全部做成可以單獨測的純值運算，服務那一側只剩控制流。
//
// **這個檔案裡沒有任何一行會在開關關閉時被執行**：唯一的呼叫端是 `performMemberSync`，
// 而它只在 `FamilySyncRoute.decide` 回 `.member` 時才被呼叫，`decide` 的第一行是
// `guard effectiveOn else { return .legacy }`。

// MARK: - 記錄名稱（§2.4）

/// `family-<code>-m-<userRecordName>`，被搶名時是 `…-<8 碼亂數>`。
///
/// **亂數後綴不存 UserDefaults**：記錄名字本身就是權威，下一輪一樣靠
/// 「預設名字讀 → 撞名就查詢」找回來，所以同一個 Apple ID 的其他裝置天然一致（§2.4）。
enum MemberRecordName {

    /// 和 `generateFamilyCode()` 同一組字母表（去掉 I／O／0／1）。
    static let suffixAlphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    static let suffixLength = 8

    static func prefix(code: String) -> String { "family-\(code)-m-" }

    static func preferred(code: String, me: String) -> String { prefix(code: code) + me }

    static func randomSuffix() -> String {
        String((0..<suffixLength).map { _ in suffixAlphabet.randomElement() ?? "A" })
    }

    static func suffixed(code: String, me: String, suffix: String = randomSuffix()) -> String {
        preferred(code: code, me: me) + "-" + suffix
    }

    /// 1.17.3（P2-1 D3）：記錄名裡的家庭代碼（清佇列時本機代碼可能已經清掉，從名字拿）。家庭代碼的字母表沒有 `-`，
    /// 所以第一個 `-m-` 之前就是代碼；拿到之後再用 `parse` 驗一次形狀。
    static func familyCode(of recordName: String) -> String? {
        let head = "family-"
        guard recordName.hasPrefix(head) else { return nil }
        let rest = recordName.dropFirst(head.count)
        guard let marker = rest.range(of: "-m-") else { return nil }
        let code = String(rest[..<marker.lowerBound])
        guard !code.isEmpty, parse(recordName, code: code) != nil else { return nil }
        return code
    }

    struct Parsed: Sendable, Equatable {
        var memberId: String
        /// nil＝用的是預設名字。
        var suffix: String?
    }

    /// recordName → (memberId, 亂數後綴)。形狀不對回 nil。
    ///
    /// 「最後一個 `-` 之後剛好是 8 個字母表裡的字元就視為亂數後綴」這條規則之所以安全：
    /// `userRecordName` 是 `_` 開頭的 32 位元組十六進位字串（不含 `-`），家庭代碼的字母表
    /// 也不含 `-`。小寫十六進位字元（a–f）不在 `suffixAlphabet` 裡，所以 userRecordName
    /// 的尾巴不會被誤判成後綴。
    static func parse(_ recordName: String, code: String) -> Parsed? {
        let prefix = prefix(code: code)
        guard recordName.hasPrefix(prefix) else { return nil }
        let tail = String(recordName.dropFirst(prefix.count))
        guard !tail.isEmpty else { return nil }
        guard let dash = tail.lastIndex(of: "-") else { return Parsed(memberId: tail, suffix: nil) }
        let candidate = String(tail[tail.index(after: dash)...])
        let head = String(tail[..<dash])
        guard !head.isEmpty,
              candidate.count == suffixLength,
              candidate.allSatisfy({ suffixAlphabet.contains($0) })
        else { return Parsed(memberId: tail, suffix: nil) }
        return Parsed(memberId: head, suffix: candidate)
    }
}

// MARK: - 三者一致驗證（§2.4「讀取時的驗證」）

/// 診斷字串**只帶代號**：recordName 含家庭代碼（＝加入家庭的憑證），memberId 是 Apple ID
/// 的 userRecordName（個資）。比照 PR3 的 `AppConfigSwitch.redacted`，兩者都不進 log。
enum MemberIdentityVerdict: Sendable, Equatable {
    case ok(memberId: String)
    /// 整筆忽略，只記 `reason` 代號。
    case mismatch(reason: String)
    /// 拿不到這台的 userRecordName → 這一輪略過自己的記錄。
    case unknownSelf
}

// MARK: - 決定性編碼（成員記錄的所有 JSON 欄位共用）

/// **`JSONEncoder` 的 key 順序不穩定。** 沒有 `.sortedKeys` 時，鍵的順序來自雜湊種子，
/// 同一個 process 裡編碼兩次就可能給出不同的位元組（實測：`activation` 兩輪同步之間
/// 欄位順序就換了）。成員記錄靠「和記錄上目前的值比」決定要不要寫，位元組不穩定＝
/// 每一輪都重寫記錄，§3.1 步驟 7 的節流整個廢掉。
///
/// 所以成員記錄上的每一個 JSON 欄位（`dataJSON`、`activation`、`discardedJSON`）
/// 一律走這個 encoder。`JSONEncoder.snapshotEncoder` 是全 App 共用的，不動它。
enum MemberRecordCoder {

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    static var decoder: JSONDecoder { .snapshotDecoder }
}

// MARK: - 捨棄清單（§6.2、§6.4）

/// 被 §6 捨棄的那一版。`discardedVersion` 是捨棄當下的 `updatedAt`——清單只擋那一版，
/// 之後家長又改過的新版本照常送出（F20 的解法）。
struct DiscardedEntry: Codable, Sendable, Equatable, Hashable {

    /// `Tombstone.Kind` 的字串，外加 `instance` 與 `redemption`（這兩種沒有 tombstone kind）。
    enum Kind {
        static let template = "template"
        static let reward = "reward"
        static let profile = "profile"
        static let assignment = "assignment"
        static let level = "level"
        static let growth = "growth"
        static let penalty = "penalty"
        static let redemption = "redemption"
        static let instance = "instance"
    }

    var id: UUID
    var kind: String
    var discardedVersion: Date

    init(id: UUID, kind: String, discardedVersion: Date) {
        self.id = id
        self.kind = kind
        self.discardedVersion = discardedVersion
    }

    /// §6.3：只在這台的小孩永久排除，不套用 `updatedAt` 放行規則——`ChildSnap` 巢狀包著
    /// 指派與成長紀錄，放行一次就整棵子樹送出去。
    var isPermanent: Bool { kind == Kind.profile }
}

struct DiscardList: Codable, Sendable, Equatable {

    static let currentVersion = 1
    /// 超過這個數量在診斷 log 警告一次（不阻擋）。
    static let warningCount = 500

    var v: Int
    var entries: [DiscardedEntry]

    init(v: Int = DiscardList.currentVersion, entries: [DiscardedEntry] = []) {
        self.v = v
        self.entries = entries
    }

    var isEmpty: Bool { entries.isEmpty }

    /// §6.3 的小孩：匯出時直接進 `hiddenChildIds`，整棵子樹一起不匯出。
    var profileIds: Set<UUID> {
        Set(entries.filter { $0.kind == DiscardedEntry.Kind.profile }.map(\.id))
    }

    /// 同 `(id, kind)` 取 `discardedVersion` **較新**的那一筆（§2.7）：版本越新擋得越多，
    /// 而且第二台（§6.4）若又捨棄了更新的一版，那一版本來就不該送出。
    func merged(with other: DiscardList) -> DiscardList {
        var byKey: [Key: DiscardedEntry] = [:]
        for entry in entries + other.entries {
            let key = Key(id: entry.id, kind: entry.kind)
            if let existing = byKey[key], existing.discardedVersion >= entry.discardedVersion { continue }
            byKey[key] = entry
        }
        let sorted = byKey.values.sorted {
            $0.id.uuidString == $1.id.uuidString ? $0.kind < $1.kind : $0.id.uuidString < $1.id.uuidString
        }
        return DiscardList(v: Self.currentVersion, entries: sorted)
    }

    /// 這個實體的**目前這一版**要不要擋下來。
    func blocks(id: UUID, kind: String, updatedAt: Date?) -> Bool {
        guard let entry = entries.first(where: { $0.id == id && $0.kind == kind }) else { return false }
        if entry.isPermanent { return true }
        return (updatedAt ?? .distantPast) <= entry.discardedVersion
    }

    static func decode(_ data: Data?) -> DiscardList {
        guard let data, let list = try? MemberRecordCoder.decoder.decode(DiscardList.self, from: data) else {
            return DiscardList()
        }
        return list
    }

    func encoded() -> Data? { try? MemberRecordCoder.encoder.encode(self) }

    private struct Key: Hashable { var id: UUID; var kind: String }
}

// MARK: - 啟用狀態（§2.4 的 `activation` 欄位、§6.4、§6.5）

/// **權威值在記錄上**；本機 `MemberSyncState.<code>`（PR4）只是快取，不一致時以記錄為準。
struct MemberActivation: Codable, Sendable, Equatable {

    var activatedAt: Date
    var generation: Int64
    /// `deviceIdentifier` 的 SHA-256 前 8 碼——這筆記錄在公開庫、`_icloud` 讀得到，不放原值。
    var reviewedByDevice: [String]

    init(activatedAt: Date, generation: Int64, reviewedByDevice: [String] = []) {
        self.activatedAt = activatedAt
        self.generation = generation
        self.reviewedByDevice = reviewedByDevice
    }

    static func deviceTag(_ deviceIdentifier: String) -> String {
        let digest = SHA256.hash(data: Data(deviceIdentifier.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(8))
    }

    func hasReviewed(deviceTag: String) -> Bool { reviewedByDevice.contains(deviceTag) }

    func reviewed(adding deviceTag: String) -> MemberActivation {
        guard !reviewedByDevice.contains(deviceTag) else { return self }
        return MemberActivation(activatedAt: activatedAt,
                                generation: generation,
                                reviewedByDevice: (reviewedByDevice + [deviceTag]).sorted())
    }

    static func decode(_ data: Data?) -> MemberActivation? {
        guard let data else { return nil }
        return try? MemberRecordCoder.decoder.decode(MemberActivation.self, from: data)
    }

    func encoded() -> Data? { try? MemberRecordCoder.encoder.encode(self) }
}

// MARK: - 成員記錄的狀態字串（§2.4）

enum MemberRecordState {
    static let active = "active"
    static let idle = "idle"
    static let left = "left"
}

/// 名單（`extRosterJSON`）裡的 status。
enum MemberRosterStatus {
    static let pending = "pending"
    static let active = "active"
    static let removed = "removed"
}

/// §3.1 步驟 8：「已送出，等建立家庭的手機合併」。
///
/// **獨立於 `syncError` 與 `memberUploadNotAllowed`，而且不從 `syncAndWait` 的回傳值推斷**
/// ——成員路線一律回 false（F12），從回傳值推斷永遠會得到「失敗」。
enum MemberUploadState: Sendable, Equatable {
    case idle
    /// 還沒完成 §6 的舊修改檢視，這台維持 1.16 的單向行為。
    case waitingForReview
    /// 這一輪寫上去了，等建立者合併。
    case submittedWaitingForMerge(at: Date)
    /// 內容、事件、捨棄清單都和記錄上目前的值相同，這一輪不需要寫。
    case upToDate(at: Date)
    /// 1.17.3（審查 P3-6）：記錄上的那一批已經送出（這一輪寫的，或之前寫的），但還有 `waiting` 筆事件被上傳視窗
    /// （1.17.2 H4-1）延後、只在這台的 outbox——建立者合併掉記錄上那一批、記錄變小之後，下一輪才送得出去。
    /// 以前視窗滿而 noChange 時一律說「已是最新」，可是 outbox 裡還有沒送出的事件。
    case submittedWithBacklog(at: Date, waiting: Int)

    /// 成員路線 ⑦ 寫入（或沒寫）之後的狀態。純函式。
    /// - Parameters:
    ///   - wrote: 這一輪有沒有寫入（`saved != nil`）。
    ///   - events: 這一輪的完整事件（記錄上的 ∪ outbox − A − 已決定；視窗之前的那一份）。
    ///   - onRecord: 寫完之後（沒寫就是記錄上目前那一版）記錄上的事件 id。
    /// 完整事件裡有 id 不在記錄上＝被視窗延後 → `.submittedWithBacklog`；沒有延後的才照舊分「已送出」與「已是最新」。
    static func afterMemberWrite(wrote: Bool, events: [StarEvent], onRecord: Set<UUID>, at: Date) -> MemberUploadState {
        let waiting = events.reduce(into: 0) { count, event in if !onRecord.contains(event.id) { count += 1 } }
        if waiting > 0 { return .submittedWithBacklog(at: at, waiting: waiting) }
        return wrote ? .submittedWaitingForMerge(at: at) : .upToDate(at: at)
    }
}

// MARK: - 快照正規化與編碼（§2.4 的 `dataJSON`／`contentHash`）

/// 規格只說「dataJSON 去掉 `exportedAt` 之後的 SHA-256」，照字面做會壞：
/// `JSONEncoder.snapshotEncoder`（Models/Family.swift:275）沒有 `.sortedKeys`，
/// 而 `FamilySnapshotData(from:)` 的陣列多數直接來自 SwiftData 關聯，順序不保證跨 fetch 穩定。
/// 內容沒變、位元組卻變 → 成員每一輪都重寫記錄，§3.1 步驟 7 的節流整個廢掉。
/// 所以這裡先正規化（依 id 排序）再編碼，`payload` 與 `contentHash` 用同一份排序，
/// 只差 `exportedAt` 一個欄位，兩者永遠對得起來。
enum MemberSnapshotCodec {

    /// 算 hash 時 `exportedAt` 換成的固定值。
    static let hashExportedAt = Date(timeIntervalSince1970: 0)

    /// **只給成員記錄用**：`JSONEncoder.snapshotEncoder` 是全 App 共用的，不要動它。
    static var canonicalEncoder: JSONEncoder { MemberRecordCoder.encoder }

    /// 星星群組要不要換掉、換成什麼（`rebuilt` 的唯一入口參數；三欄一起換）。
    ///
    /// **`.forHashing` 與 `.replacing` 不可互換**：前者是 `comparableHash` 專用，
    /// 寫的是 `starsUpdatedAt = nil`；後者是 §3.2 (g) 建立者合併專用，寫的是
    /// `.distantPast`。把 (g) 誤接到 `.forHashing` ＝ 成員那一側的星星時鐘退回
    /// `updatedAt`（通常是幾分鐘前）→ 比建立者本機的舊時鐘新 → `starsWinner` 取成員
    /// → 中和後的 0 或舊值整組贏 ＝ 全家星星歸零或倒退（設計 §4.3）。
    enum StarNeutralization: Sendable {
        /// 原樣保留（時鐘照樣走 `clock`）。
        case keep
        /// `comparableHash` 專用：0／0／**nil**。
        case forHashing
        /// §3.2 (g)：建立者本機有這個小孩就換成本機值、沒有就 0，
        /// `starsUpdatedAt` **一律 `.distantPast`**（連傳進來的 `StarsValue` 自己的時鐘都不採用）。
        case replacing([UUID: StarsValue])
        /// §3.2 步驟 6：覆寫成這一輪算出來的 V（**含 V 自己的 `starsUpdatedAt`**）。
        ///
        /// 和 `.replacing` 的差別正好相反：那一條是「把成員送來的星星洗掉」，
        /// 這一條是「把算出來的答案寫上去」。字典裡**沒有**的小孩一律保留匯出值，
        /// 不寫 0——V 是從 B 長出來的，canonical 還沒有的小孩（建立者剛建、vault 剛復原）
        /// 不會出現在裡面，照「缺就是 0」寫就是第一次上傳把他的星星洗成 0（F2）。
        case overwriting([UUID: StarsValue])

        func group(for child: FamilySnapshotData.ChildSnap,
                   clockedStarsUpdatedAt: Date?) -> StarsValue {
            switch self {
            case .keep:
                return StarsValue(currentStars: child.currentStars,
                                  totalStarsEarned: child.totalStarsEarned,
                                  starsUpdatedAt: clockedStarsUpdatedAt)
            case .forHashing:
                return StarsValue(currentStars: 0, totalStarsEarned: 0, starsUpdatedAt: nil)
            case .replacing(let local):
                // id 缺（v2／v3 快照的小孩）＝ 建立者這邊對不上，一律從 0 起算。
                let value = child.id.flatMap { local[$0] }
                return StarsValue(currentStars: value?.currentStars ?? 0,
                                  totalStarsEarned: value?.totalStarsEarned ?? 0,
                                  starsUpdatedAt: .distantPast)
            case .overwriting(let values):
                // 算出來的 V 三欄一起寫；**字典裡沒有的小孩保留匯出值**（F2）。
                guard let value = child.id.flatMap({ values[$0] }) else {
                    return StarsValue(currentStars: child.currentStars,
                                      totalStarsEarned: child.totalStarsEarned,
                                      starsUpdatedAt: clockedStarsUpdatedAt)
                }
                return value
            }
        }
    }

    /// 每個陣列依 id（或 (日期, id)）排序，巢狀的 `assignments`／`growthRecords` 一起排。
    static func canonicalized(_ snapshot: FamilySnapshotData) -> FamilySnapshotData {
        rebuilt(snapshot, sortArrays: true, exportedAt: nil, clock: { $0 }, stars: .keep)
    }

    /// 真正上傳的 dataJSON（帶真實 `exportedAt`）。
    static func payload(_ snapshot: FamilySnapshotData) throws -> Data {
        try canonicalEncoder.encode(canonicalized(snapshot))
    }

    /// `exportedAt` 換成固定值之後的 SHA-256，小寫 hex（和 `FamilyRecordExtras.hash` 同格式）。
    static func contentHash(_ snapshot: FamilySnapshotData) throws -> String {
        let normalized = canonicalized(snapshot).withExportedAt(hashExportedAt)
        let data = try canonicalEncoder.encode(normalized)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// dataJSON ＋ contentHash 一起算好，讓 planner 保持純值運算。
    static func encodedPayload(_ snapshot: FamilySnapshotData) throws -> MemberSnapshotPayload {
        MemberSnapshotPayload(dataJSON: try payload(snapshot), contentHash: try contentHash(snapshot))
    }

    /// §3.1 步驟 6d 的「排除星星群組與時間戳後的內容差異」：把所有時鐘欄位與星星群組
    /// 中和掉之後再算一次 hash，兩邊相同＝沒有內容差異。
    ///
    /// 方向是刻意的：**寧可誤判成「有差異」**（多寫一次記錄），也不要誤判成「沒差異」
    /// （這台的修改永遠送不出去）。
    static func comparableHash(_ snapshot: FamilySnapshotData) throws -> String {
        let neutral = rebuilt(snapshot, sortArrays: true, exportedAt: hashExportedAt,
                              clock: { _ in hashExportedAt }, stars: .forHashing)
        let data = try canonicalEncoder.encode(neutral)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// §3.1 步驟 6c：時間戳夾到 `limit`（now＋5 分鐘），擋住時鐘調快的裝置（F6）。
    ///
    /// 只夾「時鐘」欄位（updatedAt、starsUpdatedAt、submittedAt、reviewedAt、deletedAt…）。
    /// **語意日期不夾**：實例的 `date`、成長紀錄的 `date`、生日、`lastCompletedDate`、
    /// `lastDailyBonusDate`——夾它們等於竄改資料本身。
    static func clampingTimestamps(_ snapshot: FamilySnapshotData, to limit: Date) -> FamilySnapshotData {
        rebuilt(snapshot, sortArrays: false, exportedAt: min(snapshot.exportedAt, limit),
                clock: { min($0, limit) }, stars: .keep)
    }

    /// §3.2 (g) 星星群組中和：**這是整個建立者路線最容易把星星洗掉的一個呼叫**。
    ///
    /// 建立者本機有這個小孩（`local` 要含 `PendingChildDeletions` 裡的）→ 換成本機的值；
    /// 沒有（成員新建的小孩）→ 0／0。兩種情況的 `starsUpdatedAt` 都是 `.distantPast`，
    /// 所以 `mergeChild` 的 `starsWinner`（`SnapshotMergeService.swift:942-944`）一定
    /// 保留本機值 ＝ 星星只由 §4 的事件決定，成員記錄帶來的星星值一格都進不來（F1）。
    ///
    /// **不要改用 `comparableHash` 那條路**（`StarNeutralization.forHashing`）：它寫的是
    /// `starsUpdatedAt = nil`，會退回成員那一側的 `updatedAt`（通常是幾分鐘前）而贏過建立者。
    static func neutralizingStars(_ snapshot: FamilySnapshotData,
                                  to local: [UUID: StarsValue]) -> FamilySnapshotData {
        rebuilt(snapshot, sortArrays: false, exportedAt: nil, clock: { $0 }, stars: .replacing(local))
    }

    /// §3.2 步驟 6：把要上傳的快照裡每個小孩的星星群組覆寫成這一輪算出來的 V。
    ///
    /// 和 `neutralizingStars` 共用同一份重建程式碼（`FamilySnapshotData` 全是 `let`，
    /// 約 20 個 Date 欄位只能整份重建），差別只在星星那一組怎麼換。
    /// 對外的入口是 `CreatorPublishPlanner.overwritingStars`。
    static func overwritingStars(_ snapshot: FamilySnapshotData,
                                 with values: [UUID: StarsValue]) -> FamilySnapshotData {
        rebuilt(snapshot, sortArrays: false, exportedAt: nil, clock: { $0 }, stars: .overwriting(values))
    }

    /// 依捨棄清單排除被捨棄的那一版（§6.2）。
    ///
    /// 小孩（`kind == "profile"`）在匯出時就該走 `hiddenChildIds`（整棵子樹一起不匯出），
    /// 這裡再擋一次當安全網——就算呼叫端忘了傳，小孩也不會漏出去。
    static func filtered(_ snapshot: FamilySnapshotData, discarding list: DiscardList) -> FamilySnapshotData {
        guard !list.isEmpty else { return snapshot }
        let hiddenChildren = Set(snapshot.children.compactMap(\.id).filter {
            list.blocks(id: $0, kind: DiscardedEntry.Kind.profile, updatedAt: nil)
        })
        return FamilySnapshotData(
            version: snapshot.version,
            exportedAt: snapshot.exportedAt,
            familyName: snapshot.familyName,
            levelDefinitions: snapshot.levelDefinitions.filter {
                guard let id = $0.id else { return true }
                return !list.blocks(id: id, kind: DiscardedEntry.Kind.level, updatedAt: $0.updatedAt)
            },
            taskTemplates: snapshot.taskTemplates.filter {
                guard let id = $0.id else { return true }
                return !list.blocks(id: id, kind: DiscardedEntry.Kind.template, updatedAt: $0.updatedAt)
            },
            rewards: snapshot.rewards.filter {
                guard let id = $0.id else { return true }
                return !list.blocks(id: id, kind: DiscardedEntry.Kind.reward, updatedAt: $0.updatedAt)
            },
            children: snapshot.children.compactMap { child in
                if let id = child.id, hiddenChildren.contains(id) { return nil }
                return replacing(
                    child,
                    assignments: child.assignments.filter {
                        guard let id = $0.id else { return true }
                        return !list.blocks(id: id, kind: DiscardedEntry.Kind.assignment, updatedAt: $0.updatedAt)
                    },
                    growthRecords: child.growthRecords.map { records in
                        records.filter { !list.blocks(id: $0.id, kind: DiscardedEntry.Kind.growth, updatedAt: $0.updatedAt) }
                    }
                )
            },
            tombstones: snapshot.tombstones,
            instances: snapshot.instances.map { instances in
                instances.filter { instance in
                    if let childId = instance.childId, hiddenChildren.contains(childId) { return false }
                    return !list.blocks(id: instance.id, kind: DiscardedEntry.Kind.instance, updatedAt: instance.updatedAt)
                }
            },
            redemptions: snapshot.redemptions.map { redemptions in
                redemptions.filter { redemption in
                    if let childId = redemption.childId, hiddenChildren.contains(childId) { return false }
                    return !list.blocks(id: redemption.id, kind: DiscardedEntry.Kind.redemption, updatedAt: redemption.updatedAt)
                }
            },
            achievements: snapshot.achievements.map { achievements in
                achievements.filter { !($0.childId.map { hiddenChildren.contains($0) } ?? false) }
            },
            penalties: snapshot.penalties.map { penalties in
                penalties.filter { penalty in
                    if let childId = penalty.childId, hiddenChildren.contains(childId) { return false }
                    return !list.blocks(id: penalty.id, kind: DiscardedEntry.Kind.penalty, updatedAt: penalty.updatedAt)
                }
            },
            penaltyCapEnabled: snapshot.penaltyCapEnabled,
            penaltyCap: snapshot.penaltyCap,
            penaltySettingsUpdatedAt: snapshot.penaltySettingsUpdatedAt,
            travelShareURL: snapshot.travelShareURL,
            travelShareUpdatedAt: snapshot.travelShareUpdatedAt,
            travelShareGeneration: snapshot.travelShareGeneration,
            travelOwnerRecordName: snapshot.travelOwnerRecordName
        )
    }

    /// `ChildSnap` 全是 `let`，換兩個陣列只能整份重建（同 `strippingTravelShare()` 的寫法）。
    private static func replacing(_ child: FamilySnapshotData.ChildSnap,
                                  assignments: [FamilySnapshotData.AssignmentSnap],
                                  growthRecords: [FamilySnapshotData.GrowthSnap]?) -> FamilySnapshotData.ChildSnap {
        FamilySnapshotData.ChildSnap(
            id: child.id, name: child.name, avatarName: child.avatarName,
            currentStars: child.currentStars, totalStarsEarned: child.totalStarsEarned,
            currentStreak: child.currentStreak, longestStreak: child.longestStreak,
            assignments: assignments,
            updatedAt: child.updatedAt, streakUpdatedAt: child.streakUpdatedAt,
            starsUpdatedAt: child.starsUpdatedAt,
            lastCompletedDate: child.lastCompletedDate,
            lastDailyBonusDate: child.lastDailyBonusDate,
            lastDailyBonusAmount: child.lastDailyBonusAmount,
            bonusHistory: child.bonusHistory,
            birthDate: child.birthDate, gender: child.gender,
            growthRecords: growthRecords
        )
    }

    // MARK: 內部：整份重建（`FamilySnapshotData` 全是 `let`，只能重建）

    private static func rebuilt(_ s: FamilySnapshotData,
                                sortArrays: Bool,
                                exportedAt: Date?,
                                clock: (Date) -> Date,
                                stars: StarNeutralization) -> FamilySnapshotData {
        func clocked(_ date: Date?) -> Date? { date.map(clock) }

        var levels = s.levelDefinitions.map {
            FamilySnapshotData.LevelSnap(id: $0.id, order: $0.order, name: $0.name,
                                         requiredStars: $0.requiredStars, iconName: $0.iconName,
                                         updatedAt: clocked($0.updatedAt), builtinKey: $0.builtinKey)
        }
        var templates = s.taskTemplates.map {
            FamilySnapshotData.TemplateSnap(id: $0.id, title: $0.title, taskDescription: $0.taskDescription,
                                            iconName: $0.iconName, category: $0.category, difficulty: $0.difficulty,
                                            pointValue: $0.pointValue, requiresProof: $0.requiresProof,
                                            sortOrder: $0.sortOrder, updatedAt: clocked($0.updatedAt),
                                            builtinKey: $0.builtinKey)
        }
        var rewards = s.rewards.map {
            FamilySnapshotData.RewardSnap(id: $0.id, title: $0.title, iconName: $0.iconName, cost: $0.cost,
                                          tier: $0.tier, rewardDescription: $0.rewardDescription,
                                          sortOrder: $0.sortOrder, updatedAt: clocked($0.updatedAt),
                                          builtinKey: $0.builtinKey)
        }
        var children = s.children.map { child -> FamilySnapshotData.ChildSnap in
            var assignments = child.assignments.map {
                FamilySnapshotData.AssignmentSnap(id: $0.id, templateId: $0.templateId,
                                                  templateTitle: $0.templateTitle,
                                                  recurrenceRule: $0.recurrenceRule, isActive: $0.isActive,
                                                  updatedAt: clocked($0.updatedAt))
            }
            var growth = child.growthRecords?.map {
                FamilySnapshotData.GrowthSnap(id: $0.id, date: $0.date, heightCm: $0.heightCm,
                                              weightKg: $0.weightKg, note: $0.note,
                                              updatedAt: clocked($0.updatedAt))
            }
            if sortArrays {
                assignments.sort { key($0.id, $0.templateTitle) < key($1.id, $1.templateTitle) }
                growth?.sort { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
            }
            // 星星群組永遠一起換（三欄是同一個仲裁群組，`SnapshotMergeService.swift:942-944`）。
            let starGroup = stars.group(for: child, clockedStarsUpdatedAt: clocked(child.starsUpdatedAt))
            return FamilySnapshotData.ChildSnap(
                id: child.id, name: child.name, avatarName: child.avatarName,
                currentStars: starGroup.currentStars,
                totalStarsEarned: starGroup.totalStarsEarned,
                currentStreak: child.currentStreak, longestStreak: child.longestStreak,
                assignments: assignments,
                updatedAt: clocked(child.updatedAt),
                streakUpdatedAt: clocked(child.streakUpdatedAt),
                starsUpdatedAt: starGroup.starsUpdatedAt,
                lastCompletedDate: child.lastCompletedDate,
                lastDailyBonusDate: child.lastDailyBonusDate,
                lastDailyBonusAmount: child.lastDailyBonusAmount,
                bonusHistory: child.bonusHistory,
                birthDate: child.birthDate,
                gender: child.gender,
                growthRecords: growth
            )
        }
        var tombstones = s.tombstones?.map {
            FamilySnapshotData.TombstoneSnap(id: $0.id, kind: $0.kind, deletedAt: clock($0.deletedAt))
        }
        var instances = s.instances?.map {
            FamilySnapshotData.InstanceSnap(id: $0.id, assignmentId: $0.assignmentId, date: $0.date,
                                            status: $0.status, pointsAwarded: $0.pointsAwarded,
                                            submittedAt: clocked($0.submittedAt),
                                            reviewedAt: clocked($0.reviewedAt),
                                            updatedAt: clocked($0.updatedAt),
                                            isMakeup: $0.isMakeup, makeupTitle: $0.makeupTitle,
                                            makeupPointValue: $0.makeupPointValue, childId: $0.childId,
                                            rejectionReason: $0.rejectionReason)
        }
        var redemptions = s.redemptions?.map {
            FamilySnapshotData.RedemptionSnap(id: $0.id, childId: $0.childId, rewardId: $0.rewardId,
                                              rewardTitle: $0.rewardTitle, pointsSpent: $0.pointsSpent,
                                              status: $0.status, requestedAt: clock($0.requestedAt),
                                              decidedAt: clocked($0.decidedAt),
                                              updatedAt: clocked($0.updatedAt))
        }
        var achievements = s.achievements?.map {
            FamilySnapshotData.AchievementSnap(id: $0.id, childId: $0.childId, badgeId: $0.badgeId,
                                               earnedAt: clock($0.earnedAt))
        }
        var penalties = s.penalties?.map {
            FamilySnapshotData.PenaltySnap(id: $0.id, childId: $0.childId, reason: $0.reason,
                                           stars: $0.stars, redeemedStars: $0.redeemedStars,
                                           makeupInstanceId: $0.makeupInstanceId, makeupTitle: $0.makeupTitle,
                                           status: $0.status, createdAt: clock($0.createdAt),
                                           updatedAt: clocked($0.updatedAt))
        }
        if sortArrays {
            levels.sort { key($0.id, $0.name) < key($1.id, $1.name) }
            templates.sort { key($0.id, $0.title) < key($1.id, $1.title) }
            rewards.sort { key($0.id, $0.title) < key($1.id, $1.title) }
            children.sort { key($0.id, $0.name) < key($1.id, $1.name) }
            tombstones?.sort { ($0.id.uuidString, $0.kind) < ($1.id.uuidString, $1.kind) }
            instances?.sort { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
            redemptions?.sort { ($0.requestedAt, $0.id.uuidString) < ($1.requestedAt, $1.id.uuidString) }
            achievements?.sort { $0.id.uuidString < $1.id.uuidString }
            penalties?.sort { $0.id.uuidString < $1.id.uuidString }
        }
        return FamilySnapshotData(
            version: s.version,
            exportedAt: exportedAt ?? s.exportedAt,
            familyName: s.familyName,
            levelDefinitions: levels,
            taskTemplates: templates,
            rewards: rewards,
            children: children,
            tombstones: tombstones,
            instances: instances,
            redemptions: redemptions,
            achievements: achievements,
            penalties: penalties,
            penaltyCapEnabled: s.penaltyCapEnabled,
            penaltyCap: s.penaltyCap,
            penaltySettingsUpdatedAt: clocked(s.penaltySettingsUpdatedAt),
            travelShareURL: s.travelShareURL,
            travelShareUpdatedAt: s.travelShareUpdatedAt,
            travelShareGeneration: s.travelShareGeneration,
            travelOwnerRecordName: s.travelOwnerRecordName
        )
    }

    /// 沒有 id 的舊快照（v2／v3）用名稱當排序鍵，排序才是全序。
    private static func key(_ id: UUID?, _ fallback: String) -> String {
        id.map(\.uuidString) ?? "~" + fallback
    }
}

/// dataJSON 與它的 hash 一起傳，避免 planner 重算一次。
struct MemberSnapshotPayload: Sendable, Equatable {
    var dataJSON: Data
    var contentHash: String
}

// MARK: - 寫入決策（§3.1 步驟 6-7）

struct MemberWriteInputs: Sendable {

    var recordName: String
    var code: String
    var me: String
    /// **記錄上目前的值**（不是這台上次寫的值）。§2.4：成員和記錄上的值比。
    var existing: MemberRecordDTO?
    /// 名單裡自己的 status；nil＝名單上沒有自己（當成 pending）。
    var rosterStatus: String?
    /// 已剝旅行四欄、已濾捨棄、已排除 PendingChildDeletions 的小孩、已夾時間戳。
    var snapshot: MemberSnapshotPayload?
    /// 記錄上的事件 ∪ 本機 outbox − A − 已決定。
    var events: [StarEvent]
    var discarded: DiscardList
    var activation: MemberActivation?
    var epoch: String
    var baseCanonicalAt: Date?
    var label: String?
    var appVersion: String?
    /// `mergeRemote` 的回傳值。
    var hasLocalOnlyContent: Bool
    /// 排除星星群組與時間戳後和 canonical 有內容差異。
    var differsFromCanonical: Bool
    /// 名單上自己的 `absorbedTag` ==  記錄目前的 `recordChangeTag`（建立者已吸收完）。
    var absorbedTagMatches: Bool
    var now: Date
    /// 1.17.2 H4-1：要不要套上傳視窗（`MemberRecordPlanner.uploadWindow`）。成員路線（⑦）與 1.17.3（審查 P3-1）起的
    /// §6 啟用（`MemberActivationPlanner.writeInputs`）都打開。§6 以前不套：它拿「寫上記錄的事件」反推要從 outbox 移除
    /// 哪些，套了視窗會把沒送出的事件當成捨棄刪掉（F2）；1.17.3 起它改用「寫上去的 ∪ outbox」重算出的完整集合扣，和視窗
    /// 無關。不打開＝整批寫（記錄大小交給 CloudKit 判），只剩測試在用。
    var appliesUploadWindow: Bool
    /// 1.17.3（審查 P3-1）：視窗裡和「記錄上已有的」一樣一律帶上（配對同進）的事件 id。§6 用它帶上「帶捨棄標記的舊世代
    /// 扣星」——outbox 裡那一份沒有標記（標記是 `activationEvents` 當場加的），被視窗延後的話，之後成員路線會以沒標記的
    /// 舊世代扣星送出，建立者改成上卡等確認。成員路線不用（空集合）。
    var forcedEventIds: Set<UUID>

    init(recordName: String, code: String, me: String, existing: MemberRecordDTO?,
         rosterStatus: String?, snapshot: MemberSnapshotPayload?, events: [StarEvent],
         discarded: DiscardList, activation: MemberActivation?, epoch: String,
         baseCanonicalAt: Date? = nil, label: String? = nil, appVersion: String? = nil,
         hasLocalOnlyContent: Bool, differsFromCanonical: Bool, absorbedTagMatches: Bool,
         now: Date = .now, appliesUploadWindow: Bool = false, forcedEventIds: Set<UUID> = []) {
        self.recordName = recordName
        self.code = code
        self.me = me
        self.existing = existing
        self.rosterStatus = rosterStatus
        self.snapshot = snapshot
        self.events = events
        self.discarded = discarded
        self.activation = activation
        self.epoch = epoch
        self.baseCanonicalAt = baseCanonicalAt
        self.label = label
        self.appVersion = appVersion
        self.hasLocalOnlyContent = hasLocalOnlyContent
        self.differsFromCanonical = differsFromCanonical
        self.absorbedTagMatches = absorbedTagMatches
        self.now = now
        self.appliesUploadWindow = appliesUploadWindow
        self.forcedEventIds = forcedEventIds
    }
}

enum MemberWriteSkipReason: String, Sendable, Equatable {
    /// 被建立者移除：呼叫端改走刪除，**絕不再寫入**。
    case removed
    /// 還沒完成 §6 檢視。
    case notActivated
    /// 內容、事件、捨棄清單、啟用狀態全都和記錄上目前的值相同。
    case noChange
}

enum MemberWritePlan: Sendable, Equatable {
    case skip(reason: MemberWriteSkipReason)
    case write(MemberRecordDTO, base: MemberRecordDTO?)
}

/// 全部 `nonisolated` 純函式，**沒有任何持久狀態**——所以「和自己上次寫的值比」這個
/// 誤用在型別層面就做不出來（和 PR4 用 `ServerDecodedSnapshot` 擋住基準誤用同一招）。
enum MemberRecordPlanner {

    /// 記錄超過這麼久沒更新 → 原樣重寫一次（只更新 updatedAt／修改時間），
    /// 避免被建立者端的 60 天時效（§3.2 (d)）擋掉。30 天的安全邊界和
    /// `AppliedStarEventSet.acceptanceMargin` 同一個用意。
    /// 1.17.1 第二輪（審查 P2-4）：**不論有沒有未決事件**都重寫——建立者名單的「久未同步」與 60 天標示看的是
    /// 這筆記錄的修改時間（M12），天天開 App、只是沒有修改的成員裝置不重寫的話，標示永遠不會消失。
    static let forcedRewriteDays = 30

    static let schemaVersion: Int64 = 1

    // MARK: 三者一致驗證（§2.4）

    static func verifyIdentity(record: MemberRecordDTO, code: String, me: String?) -> MemberIdentityVerdict {
        guard let me, !me.isEmpty else { return .unknownSelf }
        guard let creator = AppleIDRelation.resolvedName(record.creatorUserRecordName, currentUserName: me),
              !creator.isEmpty else { return .mismatch(reason: "creator-unresolved") }
        guard let parsed = MemberRecordName.parse(record.recordName, code: code) else {
            return .mismatch(reason: "name-shape")
        }
        guard let memberId = record.memberId, !memberId.isEmpty else { return .mismatch(reason: "memberid-missing") }
        guard creator == memberId else { return .mismatch(reason: "creator-vs-memberid") }
        guard memberId == parsed.memberId else { return .mismatch(reason: "memberid-vs-name") }
        if let familyCode = record.familyCode, familyCode != code { return .mismatch(reason: "family-code") }
        return .ok(memberId: memberId)
    }

    /// 三者一致**而且**就是這台的 Apple ID。
    static func isMine(_ record: MemberRecordDTO, code: String, me: String) -> Bool {
        verifyIdentity(record: record, code: code, me: me) == .ok(memberId: me)
    }

    // MARK: 事件聯集（§2.4「同一個 Apple ID 的多台裝置寫同一筆記錄，以事件 id 取聯集」）

    static func mergeEvents(recorded: [StarEvent],
                            outbox: [StarEvent],
                            applied: AppliedStarEventSet,
                            decided: DecidedStarEventSet) -> [StarEvent] {
        var seen: Set<UUID> = []
        var merged: [StarEvent] = []
        for event in recorded + outbox {
            guard !seen.contains(event.id) else { continue }
            guard !applied.contains(event.id) else { continue }
            guard decided.decision(for: event.id) == nil else { continue }
            seen.insert(event.id)
            merged.append(event)
        }
        return merged.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    // MARK: 寫入決策

    static func plan(_ inputs: MemberWriteInputs) -> MemberWritePlan {
        // 1. 被移除：呼叫端改走刪除。
        if inputs.rosterStatus == MemberRosterStatus.removed { return .skip(reason: .removed) }
        // 2. 還沒完成 §6 檢視：不記事件、不寫記錄。
        guard let activation = inputs.activation else { return .skip(reason: .notActivated) }

        // 3. idle 縮減（§2.4、F14）：建立者已經吸收完，這筆記錄不必再帶內容。
        //    `absorbedTag` 由建立者在 §3.2 步驟 6 寫；他還沒合併過這一位時是 nil，
        //    `absorbedTagMatches` 為假，永遠不會誤判成 idle。
        let idle = !inputs.hasLocalOnlyContent
            && !inputs.differsFromCanonical
            && inputs.events.isEmpty
            && inputs.absorbedTagMatches
        let state = idle ? MemberRecordState.idle : MemberRecordState.active

        var dto = MemberRecordDTO(recordName: inputs.recordName)
        dto.familyCode = inputs.code
        dto.memberId = inputs.me
        dto.state = state
        dto.epoch = inputs.epoch
        dto.activation = activation.encoded()
        dto.discardedJSON = inputs.discarded.isEmpty ? nil : inputs.discarded.encoded()
        dto.baseCanonicalAt = inputs.baseCanonicalAt
        dto.label = inputs.label
        dto.appVersion = inputs.appVersion
        dto.schemaV = schemaVersion
        dto.updatedAt = inputs.now
        // 4. 1.17.2 H4-1：上傳視窗。記錄上已有的事件一律帶上，新的依 at 由舊到新補到預算為止（配對同進）；
        //    光是內容加上記錄上已有的事件就超過整筆預算時，內容延後送出（記錄縮小之後再送）。idle 判定（上面）看的是
        //    **完整的** `inputs.events`；`unchanged`（下面）比的是視窗之後的 id 集合——視窗滿了、又沒有新的結局時是 noChange。
        //    視窗在成員路線與 §6 啟用都打開（`appliesUploadWindow`，理由見那個欄位）；沒打開＝和 1.17.1 一樣整批寫。
        //    1.17.3（P3-1）：`forcedEventIds` 和記錄上已有的走同一條「一律帶上、配對同進」規則。
        let window = inputs.appliesUploadWindow && !idle
            ? uploadWindow(events: inputs.events,
                           recordedIds: Set(StarEvent.decodeList(inputs.existing?.starEventsJSON).events.map(\.id))
                               .union(inputs.forcedEventIds),
                           dataBytes: inputs.snapshot?.dataJSON.count ?? 0,
                           otherBytes: otherFieldBytes(dto) + (inputs.snapshot?.contentHash.utf8.count ?? 0))
            : UploadWindow(events: inputs.events, deferContent: false)
        dto.starEventsJSON = window.events.isEmpty ? nil : StarEvent.encodeList(window.events, encoder: MemberRecordCoder.encoder)
        let snapshot = window.deferContent ? nil : inputs.snapshot
        if idle {
            // idle／left 一定要**真的清掉**伺服器上的欄位，不是「不寫」——`memberFields`
            // 只覆寫非 nil 的 key，不清的話 200–300 KB 的家庭資料會留在公開庫（F14）。
            dto.clearedFields = [MemberRecordDTO.Field.dataJSON, MemberRecordDTO.Field.contentHash]
        } else {
            dto.dataJSON = snapshot?.dataJSON
            dto.contentHash = snapshot?.contentHash
            if snapshot == nil {
                dto.clearedFields = [MemberRecordDTO.Field.dataJSON, MemberRecordDTO.Field.contentHash]
            }
        }
        if window.events.isEmpty { dto.clearedFields.insert(MemberRecordDTO.Field.starEventsJSON) }
        if inputs.discarded.isEmpty { dto.clearedFields.insert(MemberRecordDTO.Field.discardedJSON) }
        // PR7 驗收必修 3：沒有暱稱（從沒取過、或家長清空了）＝伺服器上也不留，下一輪比對才會相等。
        if inputs.label == nil { dto.clearedFields.insert(MemberRecordDTO.Field.label) }

        // 5. 和**記錄上目前的值**比（不是和這台上次寫的值比）。
        if let existing = inputs.existing, unchanged(dto, comparedTo: existing) {
            // 1.17.1 第二輪（審查 P2-4）：記錄的修改時間（伺服器時間；缺才看 updatedAt）超過 30 天 → 原樣重寫一次，
            // 有沒有事件都一樣。內容一個位元都不動：dataJSON／contentHash／starEventsJSON 沿用記錄上的那一份
            // （快照裡的時鐘不變，不影響最後寫入者勝），只更新 updatedAt 與伺服器的修改時間。
            let lastWrite = existing.modificationDate ?? existing.updatedAt ?? .distantPast
            let stale = inputs.now.timeIntervalSince(lastWrite) > Double(forcedRewriteDays) * 86_400
            guard stale else { return .skip(reason: .noChange) }
            var refreshed = dto
            refreshed.dataJSON = existing.dataJSON
            refreshed.contentHash = existing.contentHash
            refreshed.starEventsJSON = existing.starEventsJSON
            return .write(refreshed, base: existing)
        }
        return .write(dto, base: inputs.existing)
    }

    // MARK: 上傳視窗（1.17.2 H4-1，設計 DESIGN_sync_followups.md 第 2 節 (c)）

    /// 事件 JSON 的上限。實測（`MemberRecordUploadWindowTests.testPrintsTheRealEncodedBytesOfEachEventKind`，memberId 用
    /// 真的 userRecordName 形狀）一筆 273–298 B、1,000 筆混合平均 282 B；這個上限約可送 1,700–1,800 筆，
    /// 建立者每一輪消化一窗。比 CloudKit 1 MB 低很多，是為了給 dataJSON（成員的家庭快照 200–300 KB）留位置。
    static let uploadEventBytesCap = 512_000
    /// 整筆記錄（dataJSON＋事件＋其他欄位＋額外開銷）的目標上限：和建立者記錄縮減門檻（§2.3）同一個 900 KB，
    /// 比 CloudKit 單筆 1 MB（`FamilySnapshotSizeCheck.recordLimitBytes`）留 100 KB 餘裕。
    static let uploadRecordBytesTarget = 900_000
    /// 字串欄位（recordName、familyCode、memberId、state、epoch、label、appVersion…）與 CloudKit 記錄本身的開銷。
    static let uploadRecordOverheadBytes = 8_192
    /// 1.17.3（H4-4 3b，審查 P3-4）：記錄上已有的事件（一律全帶）吃掉事件預算時，新事件仍保留的預算（約 110 筆）。
    /// 記錄上永遠沒有結局的事件（例如指向已永久刪除小孩、建立者一直 held 的）佔滿 512 KB 時，同一個 Apple ID 的新星星
    /// 才不會永遠送不出去。代價：視窗滿而建立者還沒來消化時，每一輪再多送最多這麼多，直到整筆 `uploadRecordBytesTarget`。
    static let uploadNewEventReserveBytes = 32_000
    /// 保留預算那一段新事件（超過 `uploadEventBytesCap` 的部分）在內容還放得下時，整筆照「帶內容」算、再留這麼多空間給
    /// 下一輪的第一組新事件——不讓保留預算自己把內容擠成延後送出（見 `uploadWindow`）。一組（含配對）通常 < 1 KB。
    static let uploadReserveSlackBytes = 4_096

    struct UploadWindow: Sendable, Equatable {
        /// 這一輪寫上記錄的事件（順序照 `events` 原樣）。
        var events: [StarEvent]
        /// 光是內容加上記錄上已有的事件就超過整筆預算 → 這一輪不送內容（dataJSON／contentHash 清掉）。
        var deferContent: Bool
    }

    /// 成員記錄這一輪要帶的事件。規則（設計 H4-1）：
    /// - 「已在記錄上」（id 屬於 `recordedIds`）的**一律帶上，永遠不丟**——X1 C2 規則成立的前提：記錄上的事件
    ///   只會因為有了結局而消失。它們在 `events` 裡的配對（§4.9）也一起帶上。
    /// - 其餘依 `at` 由舊到新（同時間比 id）逐筆加入；`StarEventSource.pairedDebit(of:)`／`pairedCredits(of:)`
    ///   對得上、也在 `events` 裡的配對那一筆同進。
    /// - 停止條件：事件 JSON 累計超過 `eventBytesCap`，或整筆（dataJSON＋事件＋`otherBytes`＋開銷）超過
    ///   `recordBytesTarget`——放不下的那一組和之後的都留到下一窗（不跳過去塞比較小的，保持由舊到新）。
    ///   1.17.3（H4-4 3b）：事件上限取 `max(eventBytesCap, 記錄上已有的＋newEventReserveBytes)`——記錄上已有的吃滿預算時，
    ///   新事件至少還能送 `newEventReserveBytes`；記錄上已有的不到「預算 − 保留」時就是原本的預算，結果逐位元組相同。
    ///   保留預算那一段（超過 `eventBytesCap` 的新事件）另有一條：內容沒有延後時，整筆照「帶內容」算、再留
    ///   `uploadReserveSlackBytes` 給下一輪的第一組——建立者久未開時，視窗滿的成員每一輪都會用到保留預算，不擋的話幾輪之後
    ///   記錄長到 900 KB，下一輪的 `deferContent` 就會因為保留預算自己長出來的事件而把內容延後到建立者消化完。
    /// - 光是 dataJSON 加上已在記錄上的事件（還有新事件時，再加最舊的那一組）就超過 `recordBytesTarget` →
    ///   `deferContent`，之後的計算不算 dataJSON。多算「最舊的那一組」是為了保證每一輪至少送得出一組：內容剛好卡在
    ///   預算邊緣時，不延後內容的話新事件會永遠送不出去。
    static func uploadWindow(events: [StarEvent],
                             recordedIds: Set<UUID>,
                             dataBytes: Int,
                             otherBytes: Int,
                             eventBytesCap: Int = uploadEventBytesCap,
                             recordBytesTarget: Int = uploadRecordBytesTarget,
                             newEventReserveBytes: Int = uploadNewEventReserveBytes) -> UploadWindow {
        guard !events.isEmpty else { return UploadWindow(events: [], deferContent: false) }
        let encoder = MemberRecordCoder.encoder
        var sizes: [UUID: Int] = [:]
        func size(_ event: StarEvent) -> Int {
            if let known = sizes[event.id] { return known }
            // ＋1：陣列裡的逗號。編不出來（理論上不會）就當成 1 KB，寧可少送。
            let bytes = ((try? encoder.encode(event))?.count ?? 1_024) + 1
            sizes[event.id] = bytes
            return bytes
        }
        let byId = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func group(of event: StarEvent) -> [StarEvent] {
            var sources = StarEventSource.pairedCredits(of: event.src)
            if let debit = StarEventSource.pairedDebit(of: event.src) { sources.append(debit) }
            return [event] + sources.compactMap { byId[StarEventLedger.eventId(src: $0)] }.filter { $0.id != event.id }
        }
        var included: Set<UUID> = []
        var eventBytes = 2   // []
        func take(_ members: [StarEvent]) {
            for member in members where included.insert(member.id).inserted { eventBytes += size(member) }
        }

        for event in events where recordedIds.contains(event.id) { take(group(of: event)) }
        // 1.17.3（H4-4 3b）：記錄上已有的照樣全帶，新事件的上限至少比它們多一份保留預算。整筆上限與 deferContent 不變。
        let effectiveCap = max(eventBytesCap, eventBytes + newEventReserveBytes)
        let fixedBytes = otherBytes + uploadRecordOverheadBytes
        let fresh = events.filter { !included.contains($0.id) }
            .sorted { ($0.at, $0.id.uuidString) < ($1.at, $1.id.uuidString) }
        // 內容要讓得出至少一組新事件的位置：不然內容剛好卡在預算邊緣時，新事件會永遠送不出去。
        let firstGroupBytes = fresh.first.map { group(of: $0).filter { !included.contains($0.id) }
            .reduce(0) { $0 + size($1) } } ?? 0
        let deferContent = dataBytes + eventBytes + firstGroupBytes + fixedBytes > recordBytesTarget
        let contentBytes = deferContent ? 0 : dataBytes

        for event in fresh where !included.contains(event.id) {
            let members = group(of: event).filter { !included.contains($0.id) }
            let groupBytes = members.reduce(0) { $0 + size($1) }
            let after = eventBytes + groupBytes
            // 3b 保留預算那一段：內容還在這一筆上時，不讓它把內容擠成下一輪延後送出（見上面的說明）。
            let reserveFits = after <= eventBytesCap || deferContent
                || dataBytes + after + fixedBytes + uploadReserveSlackBytes <= recordBytesTarget
            guard after <= effectiveCap, reserveFits,
                  contentBytes + after + fixedBytes <= recordBytesTarget else { break }
            take(members)
        }
        return UploadWindow(events: events.filter { included.contains($0.id) }, deferContent: deferContent)
    }

    /// 視窗以外、會上記錄的欄位大小（activation、捨棄清單、暱稱、版本…）。
    private static func otherFieldBytes(_ dto: MemberRecordDTO) -> Int {
        (dto.activation?.count ?? 0) + (dto.discardedJSON?.count ?? 0)
            + (dto.label?.utf8.count ?? 0) + (dto.appVersion?.utf8.count ?? 0) + (dto.epoch?.utf8.count ?? 0)
    }

    /// 1.17.2 H4-1 的診斷代號（只進同步實驗室，不出畫面文字）。
    static let contentDeferredCode = "content-deferred"

    /// 這一輪要寫的（或沒有寫時記錄上目前的）是不是「內容延後送出」：狀態是 active、卻沒有 dataJSON。
    /// 成員路線每一輪都帶內容，active 卻沒有內容只可能是視窗延後了它。
    static func contentDeferred(plan: MemberWritePlan, existing: MemberRecordDTO?) -> Bool {
        switch plan {
        case .write(let dto, _):
            return dto.state == MemberRecordState.active && dto.dataJSON == nil
        case .skip(.noChange):
            return existing?.state == MemberRecordState.active && existing?.dataJSON == nil
        case .skip:
            return false
        }
    }

    /// 要寫的內容和記錄上目前的值是不是逐欄相同。
    ///
    /// JSON 欄位一律比**解出來的值**，不比位元組：記錄可能是別的版本（或別台、別的
    /// encoder 設定）寫的，位元組不同但語意相同時重寫一次記錄毫無意義，而且會變成
    /// 「每一輪都重寫」的迴圈。
    static func unchanged(_ dto: MemberRecordDTO, comparedTo existing: MemberRecordDTO) -> Bool {
        dto.state == existing.state
            && dto.contentHash == existing.contentHash
            && dto.epoch == existing.epoch
            && MemberActivation.decode(dto.activation) == MemberActivation.decode(existing.activation)
            && DiscardList.decode(dto.discardedJSON) == DiscardList.decode(existing.discardedJSON)
            && eventIds(dto.starEventsJSON) == eventIds(existing.starEventsJSON)
            && dto.label == existing.label
    }

    private static func eventIds(_ data: Data?) -> Set<UUID> {
        Set(StarEvent.decodeList(data).events.map(\.id))
    }

    // MARK: 離開（1.17.3 審查 P2-1，設計 DESIGN_sync_followups_2.md 第 1 節 D1）

    /// 「離開家庭／只清除這台」要怎麼收自己 Apple ID 的那一筆記錄。
    ///
    /// 同一個 Apple ID 的所有成員裝置共用一筆記錄（§2.4）。以前任何一台離開都整筆告別＋刪除：還在用的兄弟裝置
    /// （例如閒置的 iPad）回來時記錄不見了，被迫重走 §6 第一次啟用（啟用後的修改被當成「單向期間的修改」捨棄），
    /// outbox 裡已套用、A 又修剪掉的事件被寫回、建立者再套用一次（P2-1）。
    enum DepartureDecision: Sendable, Equatable {
        /// 同一個 Apple ID 還有別台在用：只摘掉這台的代號、清掉 dataJSON／contentHash，記錄留給那幾台。
        case detach(MemberRecordDTO)
        /// 這台是最後一台（或記錄上根本沒有啟用狀態）：照 §3.5 告別寫入（state＝left、清內容與事件）再刪除。
        case retireWhole
    }

    /// 純函式。`existing` 是剛讀到、身分驗證過的「自己的那一筆」；`deviceTag` 是這台的代號（`MemberActivation.deviceTag`）。
    ///
    /// * `activation` 沒有值、`reviewedByDevice` 是空的、或只剩自己 → `.retireWhole`。
    /// * `activation` 有值但解不開（比這台新的格式）→ `.detach`，但**不寫 activation**：看不懂的不刪。
    /// * 其餘 → `.detach`：同一個 `activatedAt`／`generation`，`reviewedByDevice` 去掉自己（自己本來就不在也照樣 detach）。
    ///
    /// detach 的 `clearedFields` **剛好是** dataJSON、contentHash：兄弟還在的話，它下一輪必然重寫自己的內容（`unchanged`
    /// 比 contentHash）；兄弟其實已經不在的話，留下的只剩 idle 等級的欄位（F14 既有的接受範圍）。**不設 state**（left 會讓
    /// 兄弟的 upAt 規則停用，idle 有被建立者整筆跳過的風險）、**不碰** starEventsJSON（多清就是 F2：這台已送出、建立者還沒
    /// 套用的事件跟著不見）、discardedJSON、label、epoch——`memberFields` 不寫 nil 欄位，它們原樣留著。
    static func departure(existing: MemberRecordDTO, deviceTag: String, now: Date) -> DepartureDecision {
        guard let data = existing.activation else { return .retireWhole }
        var dto = MemberRecordDTO(recordName: existing.recordName)
        dto.familyCode = existing.familyCode
        dto.memberId = existing.memberId
        dto.updatedAt = now
        dto.clearedFields = [MemberRecordDTO.Field.dataJSON, MemberRecordDTO.Field.contentHash]
        guard let activation = MemberActivation.decode(data) else { return .detach(dto) }
        let others = activation.reviewedByDevice.filter { $0 != deviceTag }
        guard !others.isEmpty else { return .retireWhole }
        dto.activation = MemberActivation(activatedAt: activation.activatedAt,
                                          generation: activation.generation,
                                          reviewedByDevice: others).encoded()
        return .detach(dto)
    }
}

// MARK: - 薄殼：唯一碰 gateway 的一層

/// `locateMine` 的結果。
///
/// **`.undecided` 不等於 `.absent`**：查詢失敗（F9 沒索引、離線）時絕對不能退回
/// 「用亂數後綴建一筆新的」——那會在每次離線之後多留一筆帶著完整家庭資料的孤兒記錄（F14）。
enum MemberRecordLocation: Sendable, Equatable {
    case mine(MemberRecordDTO)
    case absent(preferredName: String)
    case undecided(reason: String)
}

struct MemberRecordStore: Sendable {

    /// 發現查詢的筆數上限（§3.4）。
    static let queryLimit = 20

    let gateway: FamilyCloudGateway

    init(gateway: FamilyCloudGateway) { self.gateway = gateway }

    // MARK: 找到「自己的那一筆」（§2.4）

    func locateMine(code: String, me: String) async -> MemberRecordLocation {
        let preferred = MemberRecordName.preferred(code: code, me: me)
        let fetched: [MemberRecordFetch]
        do {
            fetched = try await gateway.fetchMemberRecords(names: [preferred])
        } catch let error as FamilyCloudError {
            return .undecided(reason: Self.diagnostic(error))
        } catch {
            return .undecided(reason: "fetch-failed")
        }
        guard let first = fetched.first else { return .undecided(reason: "no-result") }
        switch first {
        case .found(let dto):
            switch MemberRecordPlanner.verifyIdentity(record: dto, code: code, me: me) {
            case .ok:
                return .mine(dto)
            case .unknownSelf:
                return .undecided(reason: "identity-unknown")
            case .mismatch:
                break   // 名字被別的 Apple ID 搶走了（F10）→ 查詢找自己那一筆
            }
        case .missing:
            return .absent(preferredName: preferred)
        case .failed(_, let error):
            return .undecided(reason: Self.diagnostic(error))
        }

        // 撞名才查詢：不受 §3.4「10 分鐘一次」的節流限制（那是建立者的發現查詢），
        // 撞名是極少數情況（F10），不會變成每輪查一次。
        do {
            let matches = try await gateway.queryMemberRecords(familyCode: code, limit: Self.queryLimit)
            let mine = matches
                .filter { MemberRecordPlanner.isMine($0, code: code, me: me) }
                .sorted { ($0.modificationDate ?? .distantPast) < ($1.modificationDate ?? .distantPast) }
            if let newest = mine.last { return .mine(newest) }
            return .absent(preferredName: MemberRecordName.suffixed(code: code, me: me))
        } catch let error as FamilyCloudError {
            return .undecided(reason: Self.diagnostic(error))
        } catch {
            return .undecided(reason: "query-failed")
        }
    }

    // MARK: 寫入

    @discardableResult
    func save(_ dto: MemberRecordDTO, base: MemberRecordDTO?) async throws -> MemberRecordDTO {
        try await gateway.saveMemberRecord(base: base, dto: dto)
    }

    /// `serverRecordChanged` 時重讀自己的記錄、重算 plan、重寫，最多 `maxRetries` 次
    /// （沿用 `CloudKitSyncService.maxConflictRetries`）。
    ///
    /// `replan` 是純函式（`MemberRecordPlanner.plan`）的包裝：重讀之後**一定要重算**，
    /// 因為事件與捨棄清單要和記錄上較新的那一版取聯集。
    func save(plan: MemberWritePlan,
              code: String,
              me: String,
              maxRetries: Int = 2,
              replan: @Sendable (MemberRecordDTO?) -> MemberWritePlan) async throws -> MemberRecordDTO? {
        var current = plan
        var attempt = 0
        while true {
            guard case .write(let dto, let base) = current else { return nil }
            do {
                return try await save(dto, base: base)
            } catch let error as FamilyCloudError where error.effectiveCode == .serverRecordChanged {
                attempt += 1
                guard attempt <= maxRetries else { throw error }
                // 成員記錄的較新版本不會跟著錯誤回來（`FamilyCloudError.serverRecord` 是
                // FamilySync 的型別），所以重讀一次自己的記錄。
                let fresher: MemberRecordDTO?
                switch await locateMine(code: code, me: me) {
                case .mine(let dto): fresher = dto
                case .absent: fresher = nil
                case .undecided: throw error
                }
                current = replan(fresher)
            }
        }
    }

    // MARK: 離開與清理（§3.5、§3.6）

    enum RetireReason: String, Sendable, Equatable {
        /// 被建立者移除：規格說「停止寫入，刪自己的記錄」——**一個欄位都不再寫**。
        case removed
        /// 整個家庭被刪除（§3.6）：先把內容清空再刪，刪不掉也不會把 200–300 KB 的家庭資料留在公開庫（F14）。
        /// 那是整個 Apple ID 的事，每台都會自己刪，所以不看同一個 Apple ID 的其他裝置。
        case leaving
        /// 1.17.3（審查 P2-1）：這台自己「離開家庭／只清除這台」。記錄上的 activation 還有同一個 Apple ID 其他裝置的代號
        /// → 只摘掉這台的代號、清掉 dataJSON（`MemberRecordPlanner.departure`），記錄留給那幾台；這台是最後一台才照
        /// `.leaving` 告別＋刪除。`MemberDeparture.retire()` 的預設。
        case detaching
    }

    /// 回傳 true＝這台在伺服器上的部分已經收乾淨：記錄刪掉了（或本來就沒有），或是（`.detaching`）只摘掉了這台的代號、
    /// 記錄留給同一個 Apple ID 的其他裝置。false＝沒做完，已經排進重試佇列（或身分不明、不排）。
    ///
    /// `deviceTag`：這台的代號，只有 `.detaching` 用得到（nil 當成空字串＝不摘任何代號）。
    @discardableResult
    func retire(recordName: String,
                base: MemberRecordDTO?,
                code: String,
                me: String,
                reason: RetireReason,
                now: Date = .now,
                defaults: UserDefaults = .standard,
                deviceTag: String? = nil) async -> Bool {
        if reason == .detaching {
            return await detach(recordName: recordName, base: base, code: code, me: me, now: now,
                                defaults: defaults, deviceTag: deviceTag ?? "")
        }
        return await retireWhole(recordName: recordName, base: base, code: code, me: me, reason: reason,
                                 now: now, defaults: defaults, queueMode: nil)
    }

    /// §3.5 的告別寫入＋刪除（`.leaving`、`.removed`，以及 `.detaching` 判定為最後一台時）。
    /// `queueMode`：刪不掉時佇列項目記哪一種（`.detaching` 記 detach：清佇列時重讀記錄、照 `departure` 再判一次，
    /// 這段期間同一個 Apple ID 又有別台加入的話，就只摘代號、不刪掉它正在用的記錄）。
    private func retireWhole(recordName: String,
                             base: MemberRecordDTO?,
                             code: String,
                             me: String,
                             reason: RetireReason,
                             now: Date,
                             defaults: UserDefaults,
                             queueMode: String?) async -> Bool {
        if reason != .removed, let base, base.dataJSON != nil || base.state != MemberRecordState.left {
            var farewell = MemberRecordDTO(recordName: recordName)
            farewell.familyCode = code
            farewell.memberId = me
            farewell.state = MemberRecordState.left
            farewell.updatedAt = now
            farewell.clearedFields = [MemberRecordDTO.Field.dataJSON,
                                      MemberRecordDTO.Field.contentHash,
                                      MemberRecordDTO.Field.starEventsJSON]
            _ = try? await save(farewell, base: base)
        }
        do {
            try await gateway.deleteRecord(name: recordName)
            PendingMemberRecordCleanup.remove(recordName, in: defaults)
            return true
        } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
            PendingMemberRecordCleanup.remove(recordName, in: defaults)
            return true
        } catch {
            PendingMemberRecordCleanup.enqueue(recordName, mode: queueMode, now: now, in: defaults)
            return false
        }
    }

    /// 1.17.3（P2-1 D2）：`.detaching`。`departure` 說還有別台 → 條件寫入「少一個代號的 activation＋清掉 dataJSON」，
    /// **不刪、不進佇列**；`serverRecordChanged`（同一個 Apple ID 的另一台剛寫過）→ 以記錄名重讀、重算，最多
    /// `maxRetries` 次（同 `save(plan:…)`）；寫入失敗（離線、重試用盡）→ 佇列記 detach。說是最後一台 → `retireWhole`。
    private func detach(recordName: String,
                        base: MemberRecordDTO?,
                        code: String,
                        me: String,
                        now: Date,
                        defaults: UserDefaults,
                        deviceTag: String,
                        maxRetries: Int = 2) async -> Bool {
        var current = base
        var attempt = 0
        while true {
            if current == nil {
                switch await refetchMine(recordName: recordName, code: code, me: me) {
                case .mine(let dto):
                    current = dto
                case .missing:
                    PendingMemberRecordCleanup.remove(recordName, in: defaults)
                    return true
                case .undecided:
                    PendingMemberRecordCleanup.enqueue(recordName, mode: PendingMemberRecordCleanup.Mode.detach,
                                                       now: now, in: defaults)
                    return false
                }
            }
            guard let record = current else { return false }
            switch MemberRecordPlanner.departure(existing: record, deviceTag: deviceTag, now: now) {
            case .retireWhole:
                return await retireWhole(recordName: record.recordName, base: record, code: code, me: me,
                                         reason: .detaching, now: now, defaults: defaults,
                                         queueMode: PendingMemberRecordCleanup.Mode.detach)
            case .detach(let dto):
                do {
                    _ = try await save(dto, base: record)
                    PendingMemberRecordCleanup.remove(record.recordName, in: defaults)
                    return true
                } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
                    // 記錄在這段期間被刪掉了（例如最後一台舊版兄弟離開）：沒有東西要收。
                    PendingMemberRecordCleanup.remove(record.recordName, in: defaults)
                    return true
                } catch let error as FamilyCloudError where error.effectiveCode == .serverRecordChanged
                            && attempt < maxRetries {
                    attempt += 1
                    current = nil
                } catch {
                    PendingMemberRecordCleanup.enqueue(record.recordName, mode: PendingMemberRecordCleanup.Mode.detach,
                                                       now: now, in: defaults)
                    return false
                }
            }
        }
    }

    /// 以記錄名重讀自己的那一筆（離開的衝突重試與清佇列用：名字已知，不必像 `locateMine` 從預設名字找起）。
    /// 讀回來要通過三者一致而且就是這台的 Apple ID 才算數——不是自己的（換了 Apple ID、名字被搶）就不碰。
    private enum Refetch { case mine(MemberRecordDTO), missing, undecided }

    private func refetchMine(recordName: String, code: String, me: String) async -> Refetch {
        guard let fetched = try? await gateway.fetchMemberRecords(names: [recordName]), let first = fetched.first else {
            return .undecided
        }
        switch first {
        case .found(let dto):
            return MemberRecordPlanner.isMine(dto, code: code, me: me) ? .mine(dto) : .undecided
        case .missing:
            return .missing
        case .failed:
            return .undecided
        }
    }

    /// 「找到自己的那一筆 → 收掉」——§3.1 步驟 4（被移除）、§3.5（離開／清除這台）、
    /// §3.6（整個家庭被刪除）三個入口共用，差別只有 `reason`。
    ///
    /// `.undecided`（離線、查詢失敗）時**不猜**：記下預設名字進重試佇列，下次開 App、
    /// iCloud 可用時再刪。絕不用亂數後綴建新記錄，也不當成「本來就沒有」。
    /// 1.17.3（P2-1）：`.detaching` 記成 detach（清佇列時重讀記錄、照 `departure` 決定），不是刪除。
    @discardableResult
    func retireMine(code: String, me: String, reason: RetireReason,
                    now: Date = .now, defaults: UserDefaults = .standard,
                    deviceTag: String? = nil) async -> Bool {
        switch await locateMine(code: code, me: me) {
        case .mine(let dto):
            return await retire(recordName: dto.recordName, base: dto, code: code, me: me,
                                reason: reason, now: now, defaults: defaults, deviceTag: deviceTag)
        case .absent:
            return true   // 伺服器上沒有這一筆，沒有東西要收
        case .undecided:
            PendingMemberRecordCleanup.enqueue(MemberRecordName.preferred(code: code, me: me),
                                               mode: reason == .detaching ? PendingMemberRecordCleanup.Mode.detach : nil,
                                               now: now, in: defaults)
            return false
        }
    }

    /// App 啟動與回前景時各試一次（`isICloudSignedIn` 為真才呼叫）。
    /// 回傳這一輪成功清掉的筆數。
    ///
    /// 1.17.3（P2-1 D3）：
    /// * mode＝nil（1.17.0–1.17.2 留下的、被移出、家庭被刪除）→ 照舊直接刪。
    /// * mode＝detach（「離開／只清除這台」）→ 記錄名屬於這台**目前的**家庭代碼＝這台又加入同一個家庭、正在用這筆記錄
    ///   → 跳過（成員路線 ⑦ 寫入成功時撤掉）；否則以記錄名重讀：自己的 → 照 `departure` 只摘代號或告別＋刪除；
    ///   不在 → 移除項目；其他錯誤、身分不明 → 留著下次再試。不認得的 mode 一律當 detach（只摘代號不會毀掉別人的資料）。
    /// * 代碼在**這裡**讀，不在 `CloudKitSyncService.retryPendingMemberRecordCleanup`：那邊用原始碼比對釘住「重試不看家庭
    ///   代碼」（離開之後代碼已清，只靠這份佇列）。`deviceTag` 是清理當下這台的代號（裝置識別碼在 App 重裝、只清除這台之後
    ///   不變），不存進佇列。
    @discardableResult
    func drainCleanupQueue(now: Date = .now, defaults: UserDefaults = .standard,
                           deviceTag: String? = nil) async -> Int {
        let pending = PendingMemberRecordCleanup.entries(now: now, in: defaults)
        guard !pending.isEmpty else { return 0 }
        let currentCode = defaults.string(forKey: "familyCode") ?? ""
        let runnable = pending.filter { entry in
            guard entry.mode != nil, !currentCode.isEmpty else { return true }
            return MemberRecordName.parse(entry.recordName, code: currentCode) == nil
        }
        var removed = 0
        for entry in runnable.prefix(PendingMemberRecordCleanup.maxPerAttempt) {
            if entry.mode != nil {
                if await drainDetaching(entry, now: now, defaults: defaults, deviceTag: deviceTag) { removed += 1 }
                continue
            }
            do {
                try await gateway.deleteRecord(name: entry.recordName)
                PendingMemberRecordCleanup.remove(entry.recordName, in: defaults)
                removed += 1
            } catch let error as FamilyCloudError where error.effectiveCode == .unknownItem {
                PendingMemberRecordCleanup.remove(entry.recordName, in: defaults)
                removed += 1
            } catch {
                // 其他錯誤留著，下次再試。
            }
        }
        return removed
    }

    /// D3 的 detach 項目。家庭代碼從記錄名拿（本機代碼可能已經清掉）。拿不到這台的代號或身分就留著下次再試——
    /// 不知道自己是誰，就分不出哪一個代號是自己的。
    private func drainDetaching(_ entry: PendingMemberRecordCleanup.Entry, now: Date, defaults: UserDefaults,
                                deviceTag: String?) async -> Bool {
        guard let deviceTag, !deviceTag.isEmpty,
              let code = MemberRecordName.familyCode(of: entry.recordName),
              let me = await gateway.currentUserRecordName(), !me.isEmpty else { return false }
        switch await refetchMine(recordName: entry.recordName, code: code, me: me) {
        case .missing:
            PendingMemberRecordCleanup.remove(entry.recordName, in: defaults)
            return true
        case .undecided:
            return false
        case .mine(let dto):
            return await retire(recordName: dto.recordName, base: dto, code: code, me: me, reason: .detaching,
                                now: now, defaults: defaults, deviceTag: deviceTag)
        }
    }

    /// 診斷代號——**不含 recordName、不含 Apple ID、不含家庭代碼**（PR3 的規則）。
    static func diagnostic(_ error: FamilyCloudError) -> String {
        guard let code = error.effectiveCode else { return "error" }
        switch code {
        case .networkUnavailable, .networkFailure: return "offline"
        case .serverRejectedRequest: return "no-index"
        case .notAuthenticated: return "not-signed-in"
        case .permissionFailure: return "permission"
        case .quotaExceeded: return "quota"
        case .limitExceeded: return "too-large"
        case .requestRateLimited, .zoneBusy, .serviceUnavailable: return "busy"
        default: return "error-\(code.rawValue)"
        }
    }
}

// MARK: - 清理佇列（§2.6、§3.5）

/// 還沒刪掉的「自己的成員記錄」recordName。
///
/// **跨家庭保留**：這個 key 絕對不能進 `DeviceLocalWipe.arm()` 的清除清單——離開家庭時
/// 本機代碼會先被清掉，佇列若跟著清掉，那筆帶著完整家庭資料的記錄就永遠留在公開庫（F14）。
/// `FamilyMembershipTests` 有一條測試把這件事釘住。
enum PendingMemberRecordCleanup {

    static let key = "pendingMemberRecordCleanup"
    /// 對齊 tombstone 的保留期（`Family.swift:223`）。超過就放棄，避免換了 Apple ID 之後
    /// 每次開 App 都打一次 CloudKit。
    static let retentionDays = 180
    static let maxPerAttempt = 5

    /// 1.17.3（P2-1 D3）：佇列項目的 `mode`。
    enum Mode {
        /// 「離開／只清除這台」：清理時重讀記錄，照 `MemberRecordPlanner.departure` 只摘代號或告別＋刪除。
        static let detach = "detach"
    }

    struct Entry: Codable, Sendable, Equatable {
        var recordName: String
        var queuedAt: Date
        /// 1.17.3（P2-1 D3）：nil＝刪除（1.17.0–1.17.2 留下的項目、被移出、家庭被刪除）；`Mode.detach`＝離開／只清除這台。
        /// optional key：舊 build 解碼時忽略、重寫時丟掉（只有降版才遇到，那一筆就照舊刪除）。
        var mode: String? = nil
    }

    static func entries(now: Date = .now, in defaults: UserDefaults = .standard) -> [Entry] {
        let stored = decode(defaults.data(forKey: key))
        let kept = pruned(stored, now: now)
        if kept.count != stored.count { write(kept, in: defaults) }
        return kept
    }

    /// 同名的項目已經在佇列裡就不動（保留先排進去的那一筆與它的 mode）。
    static func enqueue(_ recordName: String, mode: String? = nil, now: Date = .now,
                        in defaults: UserDefaults = .standard) {
        guard !recordName.isEmpty else { return }
        var current = entries(now: now, in: defaults)
        guard !current.contains(where: { $0.recordName == recordName }) else { return }
        current.append(Entry(recordName: recordName, queuedAt: now, mode: mode))
        write(current, in: defaults)
    }

    static func remove(_ recordName: String, in defaults: UserDefaults = .standard) {
        let current = decode(defaults.data(forKey: key))
        let kept = current.filter { $0.recordName != recordName }
        guard kept.count != current.count else { return }
        write(kept, in: defaults)
    }

    static func pruned(_ entries: [Entry], now: Date) -> [Entry] {
        entries.filter { now.timeIntervalSince($0.queuedAt) <= Double(retentionDays) * 86_400 }
    }

    private static func decode(_ data: Data?) -> [Entry] {
        guard let data, let list = try? JSONDecoder.snapshotDecoder.decode([Entry].self, from: data) else { return [] }
        return list
    }

    private static func write(_ entries: [Entry], in defaults: UserDefaults) {
        if entries.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder.snapshotEncoder.encode(entries) {
            defaults.set(data, forKey: key)
        }
    }
}

// MARK: - 成員暱稱（§2.4 的 `label`）

/// 成員自己取的暱稱，例如「媽媽的 iPhone」。
/// **不自動帶入裝置名稱或 Apple ID 名稱**（規格明文）；沒設就是 nil。
/// 畫面（PR7 驗收必修 3）：設定頁成員路線的「這台的暱稱」列（`MemberNicknameRow`），以及
/// §6 檢視畫面的暱稱欄（開始雙向同步前、啟用完成卡）。改了之後下一輪成員同步就會重寫記錄
/// （`MemberRecordPlanner.unchanged` 有比 label），建立者的名單在 sighted／absorbed 時更新。
enum MemberRecordLabel {
    static func key(for code: String) -> String { "memberRecordLabel.\(code)" }

    static func stored(code: String, in defaults: UserDefaults = .standard) -> String? {
        guard !code.isEmpty else { return nil }
        let value = defaults.string(forKey: key(for: code))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty ?? true) ? nil : value
    }

    /// 暱稱會進公開庫的成員記錄、顯示在建立者的名單與核准卡上：夠認出是誰就好，太長截掉。
    static let maxLength = 40

    static func set(_ label: String?, code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            defaults.set(String(trimmed.prefix(maxLength)), forKey: key(for: code))
        } else {
            defaults.removeObject(forKey: key(for: code))
        }
    }
}

// MARK: - 建立者路線的讀取（§3.2 步驟 3、§3.4；SYNC_PR6A_DESIGN.md §3）

/// 批次讀與發現查詢一樣只走這一層薄殼——`FamilyRoster` 那一側是純值運算，
/// 一行 I/O 都沒有，所以「哪一位這一輪要讀、讀到之後名單怎麼動」全部可以單獨測。
extension MemberRecordStore {

    /// 一批最多 5 筆（§3.2「單次操作上限 400 個 item 與 2 MB，成員記錄每筆約 300 KB」）。
    static let fetchBatchSize = 5

    /// 這一輪略過的一位成員（**只帶診斷代號**，不帶錯誤原文：recordName 含家庭代碼、
    /// memberId 是 Apple ID，兩者都不進 log，比照 PR3 的規則）。
    struct SkippedMember: Sendable, Equatable {
        var recordName: String
        var reason: String
    }

    /// 批次讀的結果。三個桶子是互斥的，而且**加起來一定等於傳進去的 names**
    /// ——「這一位這一輪到底怎麼了」不能有第四種答案（漏掉一位＝他的星星事件永遠讀不到）。
    struct BatchFetch: Sendable, Equatable {
        /// 讀回來的記錄，順序照 `names`。
        var found: [MemberRecordDTO] = []
        /// unknownItem：記錄不在（成員離開或換了 Apple ID）。
        var missing: [String] = []
        /// 其他錯誤：這一位這一輪略過，下一輪再讀。
        var skipped: [SkippedMember] = []
        /// 整批失敗時的診斷代號（離線、未登入…）。
        var diagnostic: String?
        /// 真的送出去的批次數（測試斷言「每批最多 5 筆」用）。
        var batchCount = 0

        /// 一次讀取的逐筆結果歸進三個桶子。
        mutating func sort(_ fetched: [MemberRecordFetch]) {
            for result in fetched {
                switch result {
                case .found(let dto): found.append(dto)
                case .missing(let name): missing.append(name)
                case .failed(let name, let error):
                    skipped.append(SkippedMember(recordName: name, reason: MemberRecordStore.diagnostic(error)))
                }
            }
        }

        /// 逐筆結果（`FamilyRoster.noteFetch` 吃這個）。
        var results: [MemberRecordFetch] {
            found.map { .found($0) }
                + missing.map { .missing(recordName: $0) }
                + skipped.map { .failed(recordName: $0.recordName,
                                        FamilyCloudError(code: nil, message: $0.reason)) }
        }
    }

    /// 以 recordID 批次讀已知成員（強一致）。
    ///
    /// **partialFailure 逐筆處理**（規格 §3.2）：`unknownItem` ＝ 記錄不在，
    /// 其他錯誤 ＝ 這位成員這一輪略過。逐筆的拆解在 gateway 裡（`fetchMemberRecords`
    /// 回 `[MemberRecordFetch]`，不整批丟錯）。
    ///
    /// **整批丟錯**（離線、未登入、限流）時停掉剩下的批次：這種錯誤是帳號或網路層級的，
    /// 下一批一定也會失敗，多打 N 次網路只是多耗電。剩下的名字照樣算「這一輪略過」，
    /// 一個都不會被誤判成「記錄不在」——那會讓名單標成久未同步、家長誤以為成員離開了。
    ///
    /// 1.17.2 H4-3：整批丟 `limitExceeded`（成員記錄長大之後，5 筆一批可能超過單次 2 MB）而且這一批不只一筆
    /// → 同一批改成一筆一筆讀，結果照樣歸進三個桶子。一筆一筆讀時單筆又是 `limitExceeded` 只略過那一位；
    /// 其他錯誤照舊停掉剩下的（這一批剩下的與之後的批次都算這一輪略過）。
    func fetchMembers(names: [String], batchSize: Int = fetchBatchSize) async -> BatchFetch {
        var outcome = BatchFetch()
        var seen: Set<String> = []
        let targets = names.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !targets.isEmpty else { return outcome }

        let size = max(1, min(batchSize, Self.fetchBatchSize))
        var index = 0
        while index < targets.count {
            let batch = Array(targets[index..<min(index + size, targets.count)])
            index += batch.count
            do {
                let fetched = try await gateway.fetchMemberRecords(names: batch)
                outcome.batchCount += 1
                outcome.sort(fetched)
            } catch {
                outcome.batchCount += 1
                if batch.count > 1, Self.isTooLarge(error) {
                    for (offset, name) in batch.enumerated() {
                        do {
                            let single = try await gateway.fetchMemberRecords(names: [name])
                            outcome.batchCount += 1
                            outcome.sort(single)
                        } catch {
                            outcome.batchCount += 1
                            let reason = Self.reason(error)
                            if Self.isTooLarge(error) {
                                outcome.skipped.append(SkippedMember(recordName: name, reason: reason))
                                continue
                            }
                            outcome.diagnostic = reason
                            for rest in Array(batch[offset...]) + Array(targets[index...]) {
                                outcome.skipped.append(SkippedMember(recordName: rest, reason: reason))
                            }
                            return outcome
                        }
                    }
                    continue
                }
                let reason = Self.reason(error)
                outcome.diagnostic = reason
                // 這一批與還沒送出的批次都算「這一輪略過」。
                for name in targets[(index - batch.count)...] {
                    outcome.skipped.append(SkippedMember(recordName: name, reason: reason))
                }
                return outcome
            }
        }
        return outcome
    }

    private static func reason(_ error: Error) -> String {
        (error as? FamilyCloudError).map { diagnostic($0) } ?? "fetch-failed"
    }

    private static func isTooLarge(_ error: Error) -> Bool {
        (error as? FamilyCloudError)?.effectiveCode == .limitExceeded
    }

    /// §3.4 的發現查詢。呼叫端要先問過 `MemberDiscoveryThrottle.shouldQuery`。
    ///
    /// 失敗**不是**「沒有新成員」：`serverRejectedRequest`（F9 索引沒部署）與離線都回
    /// `.failed`，讓呼叫端不要更新節流的計時（不然索引壞掉會每 10 分鐘安靜失敗一次）。
    enum DiscoveryFetch: Sendable, Equatable {
        case records([MemberRecordDTO])
        case failed(reason: String)
    }

    func discover(code: String, limit: Int = queryLimit) async -> DiscoveryFetch {
        guard !code.isEmpty else { return .failed(reason: "no-code") }
        do {
            return .records(try await gateway.queryMemberRecords(familyCode: code, limit: limit))
        } catch let error as FamilyCloudError {
            return .failed(reason: Self.diagnostic(error))
        } catch {
            return .failed(reason: "query-failed")
        }
    }
}

// MARK: - 1.17.0 WP-G：成員裝置時鐘偏快提示（規格 §9 F31）

/// 成員裝置的時鐘比伺服器快多少（只做提示，**不改任何合併規則**；正式修法排 1.17.1）。
///
/// 建立者把成員快照的時間戳夾到 `modificationDate＋300`（`MemberMergeGate.clockSkewAllowance`，含
/// `submittedAt`），成員本機留著沒夾的 `submittedAt`；快超過這個門檻時，`SnapshotMergeService` 會把家長的
/// 「退回」判成「退回後重新提交」，退回的任務跑回待審核。這裡只量「本機開始寫成員記錄的時間」和
/// 「伺服器記下的 `modificationDate`」差多少：資料來源是既有同步流程拿得到的伺服器時間，不另外打網路。
/// 開始寫入的時間一定早於伺服器收到的時間，所以網路延遲只會讓估計**偏小**（寧可漏報、不誤報）。
enum MemberClockSkew {
    /// 門檻＝建立者的夾限（快到這個程度以上，退回才可能彈回）。
    static var threshold: TimeInterval { MemberMergeGate.clockSkewAllowance }

    /// 快超過門檻時回快了幾秒；沒超過、或伺服器沒給時間時回 nil。
    static func aheadBy(localWriteStartedAt: Date, serverModifiedAt: Date?) -> TimeInterval? {
        guard let serverModifiedAt else { return nil }
        let ahead = localWriteStartedAt.timeIntervalSince(serverModifiedAt)
        return ahead > threshold ? ahead : nil
    }

    /// 提示裡的「約 N 分鐘」（四捨五入，至少 1）。
    static func minutes(_ ahead: TimeInterval) -> Int { max(1, Int((ahead / 60).rounded())) }
}
