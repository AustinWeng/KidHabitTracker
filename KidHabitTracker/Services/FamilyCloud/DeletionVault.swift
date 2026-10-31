import Foundation

// MARK: - DeletionVault（SYNC_1.17_SPEC.md §2.6、§5.3；SYNC_PR6B_DESIGN.md §5）
//
// 成員發起的每一筆刪除，在建立者裝置合併之前，把被刪的實體與它的相依資料整份存成**本機**檔案：
//
//   <outbox 目錄>/DeletionVault/<code>/<yyyyMMdd'T'HHmmss'Z'>-<kind>-<entityId>.json
//
// * 只在這台：不上傳、不鏡射、不在 SwiftData store 裡。`extDeletionLogJSON` 上的 `vaultRef`
//   （`"<deviceIdentifier>|<檔名>"`）只告訴別台「完整資料存在哪一台」（隱私取捨：被刪資料的完整內容
//   不放上 `_world` 可讀的記錄）。
// * 壽命 30 天（和摘要同一個保留期）：`prune(code:now:)` 在建立者路線回合開頭跑；過期 ⇒ 檔案刪掉，
//   摘要仍在（由 `DeletionLogEntry.pruned` 收）。
// * 「只清除這台」、離開家庭、刪除整個家庭時整個 `<code>/` 目錄一起清（`MemberDeparture.clearLocalSyncState`）。
// * 小孩的 vault 檔是完整的 `ChildSnap`（指派、成長紀錄）＋ 他的 30 天實例、90 天兌換、約定、徽章；
//   **日記不在快照裡，vault 沒有**（卡片與清單要寫明）。星星三欄改寫成偵測那一輪的 canonical 值
//   （`canonicalStars`＝B[X]），不是本機值——本機值含這台 outbox 裡還沒發布的事件，復原時拿它當種子
//   會重複加星（F1）。
// * 目錄和 outbox 一樣走 `<outbox 目錄>` 這一條推導規則（`sibling(of:)`）：正式路徑
//   `Application Support/SyncOutbox/DeletionVault/`，測試注入暫存目錄時三個本機檔（outbox、
//   `<code>.creator.json`、`<code>.deletions.json`）與 vault 永遠在同一棵樹下，清除路徑不會漏掉誰。
//
// 這個檔案**沒有一行會在開關關閉時被執行**：寫入的呼叫點只有 `performCreatorSync` 與兩段式卡片的
// ［刪除］掛鉤（後者先做 `CreatorDeletionStore.exists(code:)`，檔案只在建立者路線跑過才存在）。

// MARK: - 檔案內容

/// 一個 vault 檔（設計 §5.1）。
struct VaultFile: Codable, Sendable {
    var v: Int = 1
    var kind: String
    /// `UUID.uuidString`（大寫）。
    var entityId: String
    /// 成員標記的時間，**整秒**（和 `DeletionLogEntry` 的鍵同一個單位）。
    var deletedAt: Date
    var title: String?
    var byMemberId: String?
    var byLabel: String?
    var savedAt: Date
    /// 寫這個檔的裝置（`vaultRef` 的前半）。
    var device: String
    /// PR7 B5-1：寫這個檔的裝置**顯示名**（`device` 仍是比對鍵）。實測前必修 B 起是建立者自己取的
    /// 「這台裝置的名稱」（`CreatorDeviceLabel`），沒取就是 nil——不再寫 `UIDevice.name`。
    /// optional：舊檔解出來是 nil；舊檔已寫的名字照常沿用。
    var vaultDeviceName: String?
    /// 小孩：偵測那一輪的 B[X]（伺服器值）；按［刪除］重寫時換成鏡像的 `starsWritten[X]`。
    /// 非小孩實體、或拿不到時 nil。
    var canonicalStars: StarsWrittenEntry?
    /// 只含這個實體與它的相依資料的快照（`VaultPayloadBuilder.slice`）。
    var payload: FamilySnapshotData

    init(kind: String, entityId: String, deletedAt: Date, title: String? = nil,
         byMemberId: String? = nil, byLabel: String? = nil, savedAt: Date, device: String,
         vaultDeviceName: String? = nil, canonicalStars: StarsWrittenEntry? = nil,
         payload: FamilySnapshotData) {
        self.kind = kind
        self.entityId = entityId.uppercased()
        self.deletedAt = DeletionKey.wholeSecond(deletedAt)
        self.title = title
        self.byMemberId = byMemberId
        self.byLabel = byLabel
        self.savedAt = savedAt
        self.device = device
        self.vaultDeviceName = vaultDeviceName
        self.canonicalStars = canonicalStars
        self.payload = payload
    }

    var key: DeletionKey { DeletionKey(entityId: entityId, kind: kind, deletedAt: deletedAt) }
    var fileName: String { DeletionVault.fileName(kind: kind, entityId: entityId, deletedAt: deletedAt) }
}

// MARK: - 這台裝置的名稱（實測前必修 B）

/// 建立者在本機替這台裝置取的名字（設定頁「這台裝置的名稱」，建立者路線才有那一列）。這台偵測到成員的
/// 刪除、存 vault 時，寫進刪除摘要與 vault 檔的 `vaultDeviceName`，同一個 Apple ID 的其他裝置在
/// 「最近刪除」才講得出「完整資料存在『…』」。
///
/// * **不寫真實裝置名**：以前寫 `UIDevice.current.name`——iOS 16 起沒有 entitlement 只回「iPhone」，
///   而且這一欄進 `_world` 可讀的 `extDeletionLogJSON`。現在只寫家長自己取的名字；**沒取就不寫**
///   （nil），讀的那一台顯示中性的「另一台家長裝置」。舊資料已寫的名字照常顯示。
/// * 存法比照成員暱稱（`MemberRecordLabel`）：UserDefaults、依家庭代碼區分、修剪空白、上限 40 字、
///   空白＝清掉；**不自動帶入裝置名稱或 Apple ID 名稱**。
/// * 名字在偵測那一刻寫進摘要：之後改名只影響之後的刪除紀錄（設定頁的說明照實寫）。
enum CreatorDeviceLabel {
    static func key(for code: String) -> String { "creatorDeviceLabel.\(code)" }

    /// 和成員暱稱同一個上限：會進公開庫的刪除摘要，夠認出是哪一台就好，太長截掉。
    static let maxLength = 40

    static func stored(code: String, in defaults: UserDefaults = .standard) -> String? {
        guard !code.isEmpty else { return nil }
        let value = defaults.string(forKey: key(for: code))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty ?? true) ? nil : value
    }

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

// MARK: - 目錄

/// `DeletionVault/<code>/` 的持久層。值型別、`Sendable`、目錄可注入；每個動作都是獨立的檔案操作。
struct DeletionVault: Sendable {

    /// 和摘要同一個保留期（規格 §5.3：保留 30 天）。
    static let retentionDays = DeletionLogEntry.retentionDays

    let directory: URL

    /// 正式位置：`Application Support/SyncOutbox/DeletionVault/`。
    static func `default`() -> DeletionVault {
        sibling(of: StarEventOutbox.default().directory)
    }

    /// 唯一的推導規則：vault 永遠在 outbox 目錄底下的 `DeletionVault/`。
    /// `CloudKitSyncService`、`MemberDeparture`、兩段式卡片的掛鉤都用這一條，清除路徑才不會漏。
    static func sibling(of outboxDirectory: URL) -> DeletionVault {
        DeletionVault(directory: outboxDirectory.appendingPathComponent("DeletionVault", isDirectory: true))
    }

    init(directory: URL) {
        self.directory = directory
    }

    func directory(code: String) -> URL {
        directory.appendingPathComponent(code, isDirectory: true)
    }

    func exists(code: String) -> Bool {
        guard !code.isEmpty else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: directory(code: code).path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    // MARK: 檔名與 vaultRef

    /// `<yyyyMMdd'T'HHmmss'Z'>-<kind>-<entityId>.json`（UTC、整秒）。
    static func fileName(kind: String, entityId: String, deletedAt: Date) -> String {
        "\(stamp(deletedAt))-\(kind)-\(entityId.uppercased()).json"
    }

    /// 規格 §5.3：`vaultRef` 記錄存放完整資料的裝置名稱與檔名。
    static func ref(device: String, fileName: String) -> String {
        "\(device)|\(fileName)"
    }

    static func parse(ref: String) -> (device: String, fileName: String)? {
        guard let bar = ref.lastIndex(of: "|") else { return nil }
        let device = String(ref[..<bar])
        let fileName = String(ref[ref.index(after: bar)...])
        guard !device.isEmpty, !fileName.isEmpty else { return nil }
        return (device, fileName)
    }

    /// 從檔名解出來的索引（不必開檔）。
    struct Entry: Sendable, Equatable {
        var fileName: String
        var kind: String
        var entityId: String
        var deletedAt: Date

        var key: DeletionKey { DeletionKey(entityId: entityId, kind: kind, deletedAt: deletedAt) }

        func isExpired(at now: Date, retentionDays: Int = DeletionVault.retentionDays) -> Bool {
            deletedAt < now.addingTimeInterval(-TimeInterval(retentionDays) * 86_400)
        }
    }

    static func entry(fromFileName name: String) -> Entry? {
        guard name.hasSuffix(".json") else { return nil }
        let stem = String(name.dropLast(5))
        let parts = stem.split(separator: "-", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let deletedAt = date(fromStamp: String(parts[0])),
              !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
        return Entry(fileName: name, kind: String(parts[1]), entityId: String(parts[2]).uppercased(), deletedAt: deletedAt)
    }

    // MARK: 讀

    /// 這個家庭的全部 vault 檔（依 `deletedAt` 由新到舊）。名字解不開的檔案不列。
    func entries(code: String) -> [Entry] {
        guard !code.isEmpty,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory(code: code).path) else { return [] }
        return names.compactMap(Self.entry(fromFileName:))
            .sorted { $0.deletedAt == $1.deletedAt ? $0.fileName < $1.fileName : $0.deletedAt > $1.deletedAt }
    }

    /// 還在壽命內的小孩（設計 §5.3、P2）：`parkedChildIds ＝ PendingChildDeletions ∪ 這一份`，
    /// 按［刪除］之後基準暫存繼續留 30 天，vault 復原時 B[X] 才不會從 0 起算。
    func childIds(code: String, now: Date) -> Set<UUID> {
        Set(entries(code: code)
            .filter { $0.kind == Tombstone.Kind.profile.rawValue && !$0.isExpired(at: now) }
            .compactMap { UUID(uuidString: $0.entityId) })
    }

    /// 1.17.1 第二輪（H2）：這幾個小孩在 vault 裡記的 canonical 星星（最新一份檔；沒有檔或沒記就略過）。
    /// (g) 中和的後備來源（`MemberMergeGate.neutralizationStars`）。
    func canonicalStars(childIds: Set<UUID>, code: String) -> [UUID: StarsValue] {
        var stars: [UUID: StarsValue] = [:]
        for id in childIds {
            guard let entry = latestEntry(kind: Tombstone.Kind.profile.rawValue, entityId: id.uuidString, code: code),
                  let value = load(fileName: entry.fileName, code: code)?.canonicalStars else { continue }
            stars[id] = value.starsValue
        }
        return stars
    }

    /// 同一個實體最新的一筆（按［刪除］重寫時找它，vaultRef 不變）。
    func latestEntry(kind: String, entityId: String, code: String) -> Entry? {
        let id = entityId.uppercased()
        return entries(code: code).first { $0.kind == kind && $0.entityId == id }
    }

    func load(fileName: String, code: String) -> VaultFile? {
        guard !code.isEmpty, !fileName.isEmpty, !fileName.contains("/"),
              let data = try? Data(contentsOf: directory(code: code).appendingPathComponent(fileName)),
              !data.isEmpty else { return nil }
        return try? JSONDecoder.snapshotDecoder.decode(VaultFile.self, from: data)
    }

    /// `vaultRef` 指到這台才讀得到（別台的 ref 只能顯示「完整資料存在『<device>』」）。
    func load(ref: String, code: String, device: String) -> VaultFile? {
        guard let parsed = Self.parse(ref: ref), parsed.device == device else { return nil }
        return load(fileName: parsed.fileName, code: code)
    }

    // MARK: 寫

    /// 寫一個檔（同名覆蓋＝重寫，vaultRef 不變）。回傳檔名；失敗回 nil（呼叫端只記診斷，不擋合併）。
    @discardableResult
    func save(_ file: VaultFile, code: String) -> String? {
        guard !code.isEmpty, let data = try? JSONEncoder.snapshotEncoder.encode(file) else { return nil }
        do {
            try ensureDirectory(code: code)
            try StarEventOutbox.writeAtomicallyWithFsync(data, to: directory(code: code).appendingPathComponent(file.fileName))
            return file.fileName
        } catch {
            return nil
        }
    }

    /// §3.3：偵測那一輪，每筆新刪除從 `preRound` 切一份存起來。回傳每一筆的 `vaultRef`（寫成功的才有）。
    /// - Parameter fallback: 1.17.2（L4 後半）：preRound 切不到時改從這一份切（呼叫端傳這一輪讀到的 canonical）。
    ///   偵測器現在也認「只在 canonical 有」的實體（同一個 Apple ID 的另一台新建、還沒鏡射過來）；沒有這一條，
    ///   那一筆沒有 ref，呼叫端 `vaultRefs.count == detected.count` 不成立 ⇒ 這一輪中止，下一輪偵測到同一筆又中止，
    ///   **每一輪都中止**。兩邊都有時以 preRound 為準。nil＝只切 preRound（舊行為）。
    /// - Parameter canonicalStars: 這一輪的 B（`state.baseline.values`）；小孩的星星三欄改寫成它。
    /// - Parameter vaultDeviceName: 這台的名字（`CreatorDeviceLabel.stored`；沒取＝nil）。
    func save(_ deletions: [DetectedDeletion],
              from preRound: FamilySnapshotData,
              fallback: FamilySnapshotData? = nil,
              canonicalStars: [UUID: StarsValue],
              byLabel: (String) -> String?,
              code: String,
              device: String,
              vaultDeviceName: String? = nil,
              now: Date) -> [DeletionKey: String] {
        var refs: [DeletionKey: String] = [:]
        // 1.17.1 第二輪 M15：成員刪範本會連帶停用它的指派（同一輪 N＋1 筆）。範本的切片一併帶上同一輪被刪的指派，
        // 復原範本時指派跟著回來（不然範本回來了、指派仍是停用；先復原指派又會被 `reconcileAssignments` 再停用）。
        let sameRoundAssignmentIds = Set(deletions.filter { $0.kind == Tombstone.Kind.assignment.rawValue }.map(\.id))
        for deletion in deletions {
            guard let kind = Tombstone.Kind(rawValue: deletion.kind) else { continue }
            let stars = deletion.isChild ? canonicalStars[deletion.id] : nil
            let slice = { (snapshot: FamilySnapshotData) in
                VaultPayloadBuilder.slice(snapshot, kind: kind, entityId: deletion.id, canonicalStars: stars,
                                          sameRoundAssignmentIds: sameRoundAssignmentIds)
            }
            guard let payload = slice(preRound) ?? fallback.flatMap(slice) else { continue }
            let file = VaultFile(kind: deletion.kind, entityId: deletion.id.uuidString,
                                 deletedAt: deletion.candidate.deletedAt, title: deletion.title,
                                 byMemberId: deletion.byMemberId, byLabel: byLabel(deletion.byMemberId),
                                 savedAt: now, device: device, vaultDeviceName: vaultDeviceName,
                                 canonicalStars: stars.map { StarsWrittenEntry($0) }, payload: payload)
            guard let name = save(file, code: code) else { continue }
            refs[deletion.key] = Self.ref(device: device, fileName: name)
        }
        return refs
    }

    // MARK: 壽命與清除

    /// 超過 30 天的檔案刪掉。回傳刪掉的數量。名字解不開的檔案看檔內的 `deletedAt`，再不行看修改時間。
    @discardableResult
    func prune(code: String, now: Date, retentionDays: Int = DeletionVault.retentionDays) -> Int {
        guard !code.isEmpty else { return 0 }
        let folder = directory(code: code)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return 0 }
        let cutoff = now.addingTimeInterval(-TimeInterval(retentionDays) * 86_400)
        var removed = 0
        for name in names {
            let url = folder.appendingPathComponent(name)
            let deletedAt: Date?
            if let entry = Self.entry(fromFileName: name) {
                deletedAt = entry.deletedAt
            } else if let file = load(fileName: name, code: code) {
                deletedAt = file.deletedAt
            } else {
                deletedAt = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            }
            guard let deletedAt, deletedAt < cutoff else { continue }
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    /// 「只清除這台」、離開家庭、刪除整個家庭：整個 `<code>/` 目錄刪掉（§3.5、§3.6）。
    /// 唯一的呼叫點是 `MemberDeparture.clearLocalSyncState`。目錄不在就什麼都不做。
    func clear(code: String) {
        guard !code.isEmpty else { return }
        let folder = directory(code: code)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - 內部

    private static let utc = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }

    static func stamp(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: DeletionKey.wholeSecond(date))
        return String(format: "%04d%02d%02dT%02d%02d%02dZ",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    static func date(fromStamp stamp: String) -> Date? {
        guard stamp.count == 16, stamp.hasSuffix("Z"), stamp.dropFirst(8).first == "T" else { return nil }
        let digits = Array(stamp)
        func int(_ range: Range<Int>) -> Int? { Int(String(digits[range])) }
        guard let year = int(0..<4), let month = int(4..<6), let day = int(6..<8),
              let hour = int(9..<11), let minute = int(11..<13), let second = int(13..<15) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                                  hour: hour, minute: minute, second: second))
    }

    private func ensureDirectory(code: String) throws {
        let folder = directory(code: code)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw StarEventOutboxError.directoryUnavailable(folder.path) }
            return
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // 和 outbox 同一個保護等級：`.complete` 會讓鎖定狀態下的背景寫入失敗。
        for url in [directory, folder] {
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path)
        }
    }
}

// MARK: - 切片（設計 §5.2，純函式）

/// 從一份快照切出「只含這個實體與它的相依資料」的快照。復原時直接當一份 remote 交給
/// `SnapshotMergeService.mergeRemoteChain`：`merge` 對缺席的實體不做任何事（一邊有就保留），
/// 只有這個實體是 remote-only 而被建回來。
enum VaultPayloadBuilder {

    /// 找不到實體 → nil（沒有東西可存）。
    /// - Parameter sameRoundAssignmentIds: 範本專用（M15）：同一輪也被刪的指派 id；指向這個範本的那幾筆
    ///   以殼層小孩一起放進切片（復原時一起回來）。
    static func slice(_ snapshot: FamilySnapshotData,
                      kind: Tombstone.Kind,
                      entityId id: UUID,
                      canonicalStars: StarsValue? = nil,
                      sameRoundAssignmentIds: Set<UUID> = []) -> FamilySnapshotData? {
        switch kind {
        case .template:
            guard let template = snapshot.taskTemplates.first(where: { $0.id == id }) else { return nil }
            let bundled = snapshot.children.compactMap { child -> FamilySnapshotData.ChildSnap? in
                let assignments = child.assignments.filter { assignment in
                    assignment.templateId == id && (assignment.id.map { sameRoundAssignmentIds.contains($0) } ?? false)
                }
                return assignments.isEmpty ? nil : childShell(child, assignments: assignments, growthRecords: nil)
            }
            return shell(snapshot, taskTemplates: [template], children: bundled)
        case .reward:
            guard let reward = snapshot.rewards.first(where: { $0.id == id }) else { return nil }
            return shell(snapshot, rewards: [reward])
        case .level:
            guard let level = snapshot.levelDefinitions.first(where: { $0.id == id }) else { return nil }
            return shell(snapshot, levelDefinitions: [level])
        case .penalty:
            guard let penalty = (snapshot.penalties ?? []).first(where: { $0.id == id }) else { return nil }
            return shell(snapshot, penalties: [penalty])
        case .assignment:
            for child in snapshot.children {
                guard let assignment = child.assignments.first(where: { $0.id == id }) else { continue }
                return shell(snapshot, children: [childShell(child, assignments: [assignment], growthRecords: nil)])
            }
            return nil
        case .growth:
            for child in snapshot.children {
                guard let growth = (child.growthRecords ?? []).first(where: { $0.id == id }) else { continue }
                return shell(snapshot, children: [childShell(child, assignments: [], growthRecords: [growth])])
            }
            return nil
        case .profile:
            guard let child = snapshot.children.first(where: { $0.id == id }) else { return nil }
            let assignmentIds = Set(child.assignments.compactMap(\.id))
            let instances = (snapshot.instances ?? []).filter {
                $0.childId == id || ($0.assignmentId.map { assignmentIds.contains($0) } ?? false)
            }
            return shell(snapshot,
                         children: [replacingStars(child, with: canonicalStars)],
                         instances: instances,
                         redemptions: (snapshot.redemptions ?? []).filter { $0.childId == id },
                         achievements: (snapshot.achievements ?? []).filter { $0.childId == id },
                         penalties: (snapshot.penalties ?? []).filter { $0.childId == id })
        }
    }

    /// 小孩的星星三欄改寫成 canonical 值；拿不到就保留本機值並把 `starsUpdatedAt` 設 `.distantPast`
    /// （復原時輸給任何一邊的時鐘）。
    static func replacingStars(_ child: FamilySnapshotData.ChildSnap,
                               with stars: StarsValue?) -> FamilySnapshotData.ChildSnap {
        FamilySnapshotData.ChildSnap(
            id: child.id, name: child.name, avatarName: child.avatarName,
            currentStars: stars?.currentStars ?? child.currentStars,
            totalStarsEarned: stars?.totalStarsEarned ?? child.totalStarsEarned,
            currentStreak: child.currentStreak, longestStreak: child.longestStreak,
            assignments: child.assignments,
            updatedAt: child.updatedAt, streakUpdatedAt: child.streakUpdatedAt,
            starsUpdatedAt: stars.map { $0.starsUpdatedAt ?? .distantPast } ?? .distantPast,
            lastCompletedDate: child.lastCompletedDate,
            lastDailyBonusDate: child.lastDailyBonusDate,
            lastDailyBonusAmount: child.lastDailyBonusAmount,
            bonusHistory: child.bonusHistory,
            birthDate: child.birthDate, gender: child.gender,
            growthRecords: child.growthRecords)
    }

    /// 指派／成長的殼層小孩：只填 id／name／avatar，其他欄位在合併時全部輸給本機
    /// （`updatedAt=nil`、`starsUpdatedAt=.distantPast`、星星 0），只有那一筆相依資料是 remote-only。
    static func childShell(_ child: FamilySnapshotData.ChildSnap,
                           assignments: [FamilySnapshotData.AssignmentSnap],
                           growthRecords: [FamilySnapshotData.GrowthSnap]?) -> FamilySnapshotData.ChildSnap {
        FamilySnapshotData.ChildSnap(
            id: child.id, name: child.name, avatarName: child.avatarName,
            currentStars: 0, totalStarsEarned: 0, currentStreak: 0, longestStreak: 0,
            assignments: assignments,
            updatedAt: nil, streakUpdatedAt: nil, starsUpdatedAt: .distantPast,
            lastCompletedDate: nil, lastDailyBonusDate: nil, lastDailyBonusAmount: nil,
            bonusHistory: nil, birthDate: nil, gender: nil,
            growthRecords: growthRecords)
    }

    /// 只帶家庭名稱與指定的集合，其餘全空／nil（合併時不影響任何本機實體）。
    static func shell(_ snapshot: FamilySnapshotData,
                      levelDefinitions: [FamilySnapshotData.LevelSnap] = [],
                      taskTemplates: [FamilySnapshotData.TemplateSnap] = [],
                      rewards: [FamilySnapshotData.RewardSnap] = [],
                      children: [FamilySnapshotData.ChildSnap] = [],
                      instances: [FamilySnapshotData.InstanceSnap] = [],
                      redemptions: [FamilySnapshotData.RedemptionSnap] = [],
                      achievements: [FamilySnapshotData.AchievementSnap] = [],
                      penalties: [FamilySnapshotData.PenaltySnap] = []) -> FamilySnapshotData {
        FamilySnapshotData(
            version: FamilySnapshotData.currentVersion,
            exportedAt: snapshot.exportedAt,
            familyName: snapshot.familyName,
            levelDefinitions: levelDefinitions,
            taskTemplates: taskTemplates,
            rewards: rewards,
            children: children,
            tombstones: nil,
            instances: instances.isEmpty ? nil : instances,
            redemptions: redemptions.isEmpty ? nil : redemptions,
            achievements: achievements.isEmpty ? nil : achievements,
            penalties: penalties.isEmpty ? nil : penalties,
            penaltyCapEnabled: nil, penaltyCap: nil, penaltySettingsUpdatedAt: nil,
            travelShareURL: nil, travelShareUpdatedAt: nil, travelShareGeneration: nil, travelOwnerRecordName: nil)
    }
}
