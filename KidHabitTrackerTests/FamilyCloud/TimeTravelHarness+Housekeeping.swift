import SwiftData
import XCTest
@testable import KidHabitTracker

// MARK: - 1.17.3 實作者 B 的骨架工具（DESIGN_sync_followups_2.md 第 5 節 G13–G15）
//
// 建立者端的「家務」情境要的三樣能力：
//   G13 `addKid`              建立者用產品碼的資料面（`SettingsView` 的新增小孩）加一個小孩並跑一輪。
//   G14 `ageChildDeletion`    只把**這一個小孩**的刪除時間往回推（墓碑、刪除紀錄、延遲清單、vault、本機刪除檔），
//                             其他實體一律不動。骨架的 `advance` 刻意不推這些時間（見 `TimeTravelHarness.swift` 檔頭與
//                             `ageServer` 的說明），3a 的「墓碑滿 90 天」只能針對單一小孩補。
//   G15 `seedActiveMembers`   直接在伺服器上種 N 位 active 成員（記錄＋名單），不經 §6 與核准畫面。
//
// 這裡的工具只新增、不改 `TimeTravelSyncHarness` 本體的劇本 API（G16 在 `TimeTravelAdapter.ageMirror`）。
// 讀伺服器的工具一律 `housekeeping` 開頭，和 A 的 `bulk`、6b 的 `server*` 不撞名。

@MainActor
extension TimeTravelSyncHarness {

    // MARK: - G13：建立者加一個小孩

    /// `SettingsView` 新增小孩（`AddChildView.addChild()`）的資料面：小孩＋連續紀錄＋內建任務的指派、排程今天的實例；
    /// `stars` > 0 時直接寫進星星三欄（和 `seedCreatorWorld` 同一招，不經事件——還沒進 canonical 的小孩不在 B 裡，
    /// 第一輪照匯出值上傳）。加完在這台跑一輪同步。回傳小孩 id。
    @discardableResult
    func addKid(on device: TimeTravelDevice, stars: Int = 0, name: String = "沛沛") async throws -> UUID {
        await switchTo(device)
        let family = device.family
        let context = device.context
        let child = UserProfile(family: family, name: name, role: .child, avatarName: "star.circle.fill", birthDate: nil)
        context.insert(child)
        context.insert(StreakRecord(child: child))
        for key in DataSeeder.defaultChildTaskKeys {
            if let template = (family.taskTemplates ?? []).first(where: { $0.builtinKey == key }) {
                context.insert(TaskAssignment(template: template, assignedTo: child, recurrenceRule: .daily))
            }
        }
        if stars > 0 {
            child.currentStars = stars
            child.totalStarsEarned = stars
            child.starsUpdatedAt = Date()
        }
        try context.save()
        TaskSchedulerService.reconcileAssignments(in: context, for: family)
        TaskSchedulerService.generateTodaysTasks(in: context, for: family)
        try context.save()
        try await round(device, "G13 \(device.label) 新增小孩「\(name)」後同步")
        return child.id
    }

    // MARK: - G14：只推一個小孩的刪除時間

    /// 把小孩 `kidId` 的刪除往回推 `days` 天：
    /// * 伺服器 family-<code> 的 dataJSON 裡他的 profile 墓碑（推完重算 `extDataHash`，否則 §4.7 會當成舊版覆寫）、
    ///   `extDeletionLogJSON` 裡 entityId 是他的紀錄（`deletedAt`／`publishedAt`，vaultRef 跟著改名）、`extHeldTombstonesJSON`；
    /// * 每一筆成員記錄 dataJSON 裡他的 profile 墓碑（`contentHash` 一起重算，`recordChangeTag` 不動＝建立者不會因此重讀內容）；
    /// * 每台本機 `Family.tombstones` 裡他的那一筆；
    /// * 每台 `<code>.deletions.json`（journal、decisions、held）與 vault 裡他的項目（vault 的 `deletedAt` 在檔名裡 → 改名）；
    /// * （1.17.3 審查 P3-2）指向他的**事件**的 `at`：每台 outbox（熱檔、封存檔的 events 與 expired）與每筆成員記錄上的事件
    ///   （`TimeTravelAdapter.aged`，全勤 src 的日期一起推；`upAt` 不動）。這些事件都是刪除之前記的，`at` 一定早於墓碑——只推墓碑
    ///   不推它們，就會造出假的「刪除之後還有人替他記星星」，3a 的第 7 條會因此不結案。
    ///
    /// **只能推已經從所有 store 消失的小孩**：store 裡還有他時把墓碑推舊，下一次合併會照「刪除之後又被編輯」讓他復活。
    /// 前置不成立就 XCTFail、什麼都不動。
    func ageChildDeletion(_ kidId: UUID, byDays days: Double) async throws {
        let seconds = days * 86_400
        guard seconds > 0 else { return }
        for device in devices where device.kid(kidId) != nil {
            return XCTFail("G14 前置：\(device.label) 的 store 還有這個小孩，不能推他的刪除時間")
        }
        if try await serverSnapshot().children.contains(where: { $0.id == kidId }) {
            return XCTFail("G14 前置：canonical 還有這個小孩")
        }
        for (name, dto) in await gateway.memberRecords {
            guard let data = dto.dataJSON,
                  let snapshot = try? MemberRecordCoder.decoder.decode(FamilySnapshotData.self, from: data) else { continue }
            if snapshot.children.contains(where: { $0.id == kidId }) {
                return XCTFail("G14 前置：成員記錄 \(name) 的內容還有這個小孩")
            }
        }

        let entityId = kidId.uuidString.uppercased()
        var renamedVaultFiles: [String: String] = [:]

        // 每台：vault 改名（檔名帶 deletedAt）、本機刪除檔、本機墓碑。
        for device in devices {
            let vault = DeletionVault.sibling(of: device.directory)
            for entry in vault.entries(code: code)
            where entry.kind == Tombstone.Kind.profile.rawValue && entry.entityId == entityId {
                guard var file = vault.load(fileName: entry.fileName, code: code) else { continue }
                file.deletedAt = file.deletedAt.addingTimeInterval(-seconds)
                file.savedAt = file.savedAt.addingTimeInterval(-seconds)
                let folder = vault.directory(code: code)
                try FileManager.default.removeItem(at: folder.appendingPathComponent(entry.fileName))
                let saved = try XCTUnwrap(vault.save(file, code: code), "G14：vault 改名寫回")
                renamedVaultFiles[entry.fileName] = saved
            }
            try housekeepingAgeDeletionStore(in: device.directory, entityId: entityId, kidId: kidId,
                                             by: seconds, renamed: renamedVaultFiles)
            let aged = device.family.tombstones.map { mark -> Tombstone in
                guard mark.id == kidId, mark.kind == Tombstone.Kind.profile.rawValue else { return mark }
                return Tombstone(id: mark.id, kind: mark.kind, deletedAt: mark.deletedAt.addingTimeInterval(-seconds))
            }
            device.family.setTombstones(aged)
            try device.context.save()
        }
        // vault 改名之後才改刪除檔／紀錄裡的 vaultRef（不同裝置的 vault 檔名不會撞）。第二趟補上第一趟還沒改到的參照。
        for device in devices {
            try housekeepingAgeDeletionStore(in: device.directory, entityId: entityId, kidId: kidId,
                                             by: 0, renamed: renamedVaultFiles)
        }

        // 伺服器：family-<code>。
        guard var record = await gateway.records[familyName] else { return XCTFail("G14 前置：家庭記錄不在") }
        if let data = record.fields["dataJSON"]?.dataValue {
            let hashMatched = record.fields[FamilyRecordExtras.Key.dataHash]?.stringValue
                == FamilyRecordExtras.hash(ofDataJSON: data)
            let snapshot = try JSONDecoder.snapshotDecoder.decode(FamilySnapshotData.self, from: data)
            let encoded = try JSONEncoder.snapshotEncoder.encode(Self.agingTombstone(of: kidId, in: snapshot, by: seconds))
            record.fields["dataJSON"] = .data(encoded)
            // 原本對得上才重算：原本就對不上（舊版覆寫）的狀態要原樣保留。
            if hashMatched {
                record.fields[FamilyRecordExtras.Key.dataHash] = .string(FamilyRecordExtras.hash(ofDataJSON: encoded))
            }
        }
        if let data = record.fields[FamilyRecordExtras.Key.deletionLog]?.dataValue {
            let log = try JSONDecoder.snapshotDecoder.decode([DeletionLogEntry].self, from: data)
            let aged = log.map { Self.agingLogEntry($0, entityId: entityId, by: seconds, renamed: renamedVaultFiles) }
            record.fields[FamilyRecordExtras.Key.deletionLog] = .data(try JSONEncoder.snapshotEncoder.encode(aged))
        }
        if let data = record.fields[FamilyRecordExtras.Key.heldTombstones]?.dataValue {
            let held = try JSONDecoder.snapshotDecoder.decode([HeldTombstone].self, from: data)
            let aged = held.map { item -> HeldTombstone in
                guard item.childId == kidId else { return item }
                var copy = item
                copy.tombstoneAt = item.tombstoneAt.addingTimeInterval(-seconds)
                copy.heldUntil = item.heldUntil.addingTimeInterval(-seconds)
                return copy
            }
            record.fields[FamilyRecordExtras.Key.heldTombstones] = .data(try JSONEncoder.snapshotEncoder.encode(aged))
        }
        await gateway.setRecord(familyName, record)

        // 伺服器：每一筆成員記錄的內容。
        for (_, var dto) in await gateway.memberRecords {
            guard let data = dto.dataJSON,
                  let snapshot = try? MemberRecordCoder.decoder.decode(FamilySnapshotData.self, from: data),
                  snapshot.tombstones?.contains(where: { $0.id == kidId }) == true else { continue }
            let aged = Self.agingTombstone(of: kidId, in: snapshot, by: seconds)
            dto.dataJSON = try MemberSnapshotCodec.payload(aged)
            dto.contentHash = try MemberSnapshotCodec.contentHash(aged)
            await gateway.setMemberRecord(dto)
        }

        // 指向他的事件的 `at`：伺服器上每一筆成員記錄、每台 outbox 的兩個檔。
        for (_, var dto) in await gateway.memberRecords {
            let events = StarEvent.decodeList(dto.starEventsJSON).events
            guard events.contains(where: { $0.child == kidId }) else { continue }
            let aged = events.map { $0.child == kidId ? TimeTravelAdapter.aged($0, by: seconds) : $0 }
            dto.starEventsJSON = StarEvent.encodeList(aged, encoder: MemberRecordCoder.encoder)
            await gateway.setMemberRecord(dto)
        }
        for device in devices {
            let outbox = device.outbox
            for (url, loaded) in [(outbox.fileURL(code: code), outbox.loadHot(code: code)),
                                  (outbox.archiveURL(code: code), outbox.loadArchive(code: code))] {
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                var file = loaded.file
                guard file.events.contains(where: { $0.event.child == kidId })
                        || file.expired.contains(where: { $0.child == kidId }) else { continue }
                file.events = file.events.map { stored in
                    guard stored.event.child == kidId else { return stored }
                    return StoredStarEvent(event: TimeTravelAdapter.aged(stored.event, by: seconds), st: stored.st,
                                           upAt: stored.upAt)
                }
                file.expired = file.expired.map { $0.child == kidId ? TimeTravelAdapter.aged($0, by: seconds) : $0 }
                try StarEventOutbox.writeAtomicallyWithFsync(try StarEventOutbox.encoder.encode(file), to: url)
            }
        }
    }

    /// 快照裡 `kidId` 的 profile 墓碑往回推（其他實體的墓碑原樣）。
    static func agingTombstone(of kidId: UUID, in snapshot: FamilySnapshotData,
                               by seconds: TimeInterval) -> FamilySnapshotData {
        guard let tombstones = snapshot.tombstones else { return snapshot }
        return snapshot.replacingTombstones(tombstones.map { mark in
            guard mark.id == kidId, mark.kind == Tombstone.Kind.profile.rawValue else { return mark }
            return FamilySnapshotData.TombstoneSnap(id: mark.id, kind: mark.kind,
                                                    deletedAt: mark.deletedAt.addingTimeInterval(-seconds))
        })
    }

    /// 刪除紀錄裡 entityId 是這個小孩的那幾筆（profile 與 starsClamped 都算「他的紀錄」）往回推；vaultRef 指到改名過的
    /// vault 檔就換成新檔名。
    static func agingLogEntry(_ entry: DeletionLogEntry, entityId: String, by seconds: TimeInterval,
                              renamed: [String: String]) -> DeletionLogEntry {
        guard entry.entityId.uppercased() == entityId else { return entry }
        var copy = entry
        copy.deletedAt = entry.deletedAt.addingTimeInterval(-seconds)
        copy.publishedAt = entry.publishedAt?.addingTimeInterval(-seconds)
        if let ref = entry.vaultRef, let parsed = DeletionVault.parse(ref: ref), let newName = renamed[parsed.fileName] {
            copy.vaultRef = DeletionVault.ref(device: parsed.device, fileName: newName)
        }
        return copy
    }

    /// `<code>.deletions.json` 的檔案格式（產品碼的 `StoredFile` 是 private；欄位名照抄，全部 optional＝原樣往返）。
    private struct HousekeepingDeletionStoreFile: Codable {
        var v: Int?
        var journal: [DeletionLogEntry]?
        var decisions: [DecidedDeletion]?
        var held: [HeldTombstone]?
        var seenBanners: [String]?
    }

    /// 這台的 `<code>.deletions.json` 裡這個小孩的項目往回推 `seconds`（0＝只換 vaultRef）。檔案不在就不做。
    private func housekeepingAgeDeletionStore(in directory: URL, entityId: String, kidId: UUID,
                                              by seconds: TimeInterval, renamed: [String: String]) throws {
        let url = CreatorDeletionStore(directory: directory).fileURL(code: code)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return }
        var file = try JSONDecoder.snapshotDecoder.decode(HousekeepingDeletionStoreFile.self, from: data)
        file.journal = file.journal?.map { Self.agingLogEntry($0, entityId: entityId, by: seconds, renamed: renamed) }
        file.decisions = file.decisions?.map { decision in
            guard decision.entityId.uppercased() == entityId, seconds > 0 else { return decision }
            var copy = decision
            copy.deletedAt = decision.deletedAt.addingTimeInterval(-seconds)
            copy.decidedAt = decision.decidedAt.addingTimeInterval(-seconds)
            return copy
        }
        file.held = file.held?.map { item in
            guard item.childId == kidId, seconds > 0 else { return item }
            var copy = item
            copy.tombstoneAt = item.tombstoneAt.addingTimeInterval(-seconds)
            copy.heldUntil = item.heldUntil.addingTimeInterval(-seconds)
            return copy
        }
        try StarEventOutbox.writeAtomicallyWithFsync(try JSONEncoder.snapshotEncoder.encode(file), to: url)
    }

    // MARK: - G15：直接種 active 成員

    /// 種進伺服器的一位成員。
    struct HousekeepingSeededMember: Sendable, Equatable {
        let memberId: String
        let recordName: String
    }

    /// 直接在伺服器上種 `count` 位 active 成員，不經 §6 與核准畫面：
    /// * 成員記錄：身分三者一致（recordName `family-<code>-m-<memberId>`、`memberId`、`creatorUserRecordName`）、
    ///   `familyCode`、state＝active、epoch＝伺服器上的、`schemaV`＝這一版、沒有 dataJSON（idle 縮減之後的樣子）、
    ///   `modificationDate`＝`idle` 時 200 天前（`modifiedDaysAgo` 可另外指定）、`events[i]` 是第 i 位記錄上的事件；
    ///   `activation` 不寫（建立者路線不讀它，只有成員自己的 §6 用）。
    /// * 名單：每一位加成 active（`lastSeenAt`＝記錄的修改時間，和 M12 之後的產品碼一致），family-<code> 換一個 changeTag
    ///   （手上還拿著舊 token 的寫入一律衝突重讀，不會把這次種的名單蓋回去）。
    /// `idPrefix` 讓同一支劇本種好幾批（memberId＝`<idPrefix><兩位數序號>`，不要和既有的撞名）。回傳各成員的 memberId 與記錄名。
    @discardableResult
    func seedActiveMembers(count: Int, idle: Bool = true, modifiedDaysAgo: Double? = nil,
                           events: [Int: [StarEvent]] = [:],
                           idPrefix: String = "_seed") async throws -> [HousekeepingSeededMember] {
        let epoch = try await serverEpoch()
        let modified = Date().addingTimeInterval(-(modifiedDaysAgo ?? (idle ? 200 : 0)) * 86_400)
        var seeded: [HousekeepingSeededMember] = []
        for index in 0..<count {
            let memberId = idPrefix + String(format: "%02d", index)
            let recordName = "family-\(code)-m-\(memberId)"
            var dto = MemberRecordDTO(recordName: recordName)
            dto.creatorUserRecordName = memberId
            dto.memberId = memberId
            dto.familyCode = code
            dto.state = MemberRecordState.active
            dto.epoch = epoch
            dto.schemaV = MemberRecordPlanner.schemaVersion
            dto.label = memberId
            dto.appVersion = "1.17.3"
            dto.modificationDate = modified
            dto.updatedAt = modified
            dto.recordChangeTag = UUID().uuidString
            if let list = events[index], !list.isEmpty {
                dto.starEventsJSON = StarEvent.encodeList(list, encoder: MemberRecordCoder.encoder)
            }
            await gateway.setMemberRecord(dto)
            seeded.append(HousekeepingSeededMember(memberId: memberId, recordName: recordName))
        }

        guard var record = await gateway.records[familyName] else {
            XCTFail("G15 前置：家庭記錄不在")
            return seeded
        }
        var payload = FamilyRosterPayload()
        if let data = record.fields[FamilyRecordExtras.Key.roster]?.dataValue {
            payload = try JSONDecoder.snapshotDecoder.decode(FamilyRosterPayload.self, from: data)
        }
        for member in seeded where !payload.members.contains(where: { $0.memberId == member.memberId }) {
            payload.members.append(FamilyRosterPayload.Member(
                memberId: member.memberId, recordName: member.recordName, label: member.memberId,
                status: MemberRosterStatus.active, firstSeenAt: modified, decidedAt: modified, lastSeenAt: modified))
        }
        record.fields[FamilyRecordExtras.Key.roster] = .data(try JSONEncoder.snapshotEncoder.encode(payload))
        record.changeTag = UUID().uuidString
        await gateway.setRecord(familyName, record)
        return seeded
    }

    /// 成員記錄「被那台裝置重寫了一次」：內容與事件不動，只把伺服器時間與 changeTag 換成現在（閒置裝置回來、強制重寫）。
    func housekeepingTouchMemberRecord(_ recordName: String) async {
        guard var dto = await gateway.memberRecords[recordName] else { return XCTFail("前置：\(recordName) 不在") }
        dto.modificationDate = Date()
        dto.updatedAt = Date()
        dto.recordChangeTag = UUID().uuidString
        await gateway.setMemberRecord(dto)
    }

    // MARK: - 讀（G14 自測與 3a 情境用）

    /// 伺服器 dataJSON 裡的 profile 墓碑（小孩 id → deletedAt）。
    func housekeepingServerProfileTombstones() async throws -> [UUID: Date] {
        let snapshot = try await serverSnapshot()
        var marks: [UUID: Date] = [:]
        for mark in snapshot.tombstones ?? [] where mark.kind == Tombstone.Kind.profile.rawValue {
            marks[mark.id] = max(marks[mark.id] ?? .distantPast, mark.deletedAt)
        }
        return marks
    }

    /// 伺服器 dataJSON 裡全部墓碑（`kind|id` → deletedAt），比對「其他實體不變」用。
    func housekeepingServerTombstones() async throws -> [String: Date] {
        let snapshot = try await serverSnapshot()
        var marks: [String: Date] = [:]
        for mark in snapshot.tombstones ?? [] { marks["\(mark.kind)|\(mark.id.uuidString)"] = mark.deletedAt }
        return marks
    }

    /// family-<code> 的 `extDataHash` 和 dataJSON 對得上嗎。
    func housekeepingDataHashMatches() async -> Bool {
        let fields = await gateway.fields(of: familyName)
        guard let data = fields["dataJSON"]?.dataValue,
              let recorded = fields[FamilyRecordExtras.Key.dataHash]?.stringValue else { return false }
        return FamilyRecordExtras.hash(ofDataJSON: data) == recorded
    }
}
