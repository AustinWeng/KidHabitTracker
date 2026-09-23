import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17 第 7 個 PR：「最近刪除」打磨（PR6b 驗收 B5 五項＋ §5.2／§1.6 補強；SYNC_PR7_DESIGN.md §1.4–§1.6）。
///
/// | B5 | 這裡的測試 |
/// |---|---|
/// | B5-1 vault 在別台只顯示**顯示名**、永不顯示識別碼；舊資料退回「另一台家長裝置」 | `testAnotherDeviceRowShowsTheDisplayNameNeverTheIdentifier`、`testVaultOnlyRowCarriesTheDeviceDisplayName` |
/// | B5-1 欄位向後相容：舊 JSON 解出來是 nil | `testDeletionLogEntryVaultDeviceNameSurvivesTheRoundTrip` |
/// | 實測前必修 B：「這台裝置的名稱」存法比照成員暱稱（不自動帶入、修剪、40 字、空白清掉、依代碼） | `testCreatorDeviceLabelIsTrimmedCappedAndNeverAutoFilled` |
/// | B5-3 held 而這台已自刪 → 「這台已刪除」、不給［撤銷］；不知道就不判定 | `testHeldRowBecomesLocallyDeletedOnlyWhenTheChildIsKnownGone` |
/// | B5-4 vault 檔 familyName 空字串 → 復原不改家庭名（釘住 shell 帶原名＋合併規則） | `testVaultRestoreKeepsTheLocalFamilyNameWhenThePayloadNameIsEmpty` |
/// | §5.2 PendingChildDeletionCard 的「由 X 發起」查最近一筆 | `testInitiatorLabelPicksTheLatestProfileEntry` |
/// | §5.5 緩解 2：刪小孩警語只在成員路線追加、1.16 字面不變 | `testDeleteChildMessageAppendsTheLegacyWarningOnlyOnTheMemberRoute` |
/// | §1.6 held 橫幅分鐘級倒數 | `testHeldBannerTitleSwitchesToMinutesUnderAnHour` |
/// | §2.1 前置：LegacyOverwriteStore 生命週期（merge、30 天、識別碼過濾、清除） | `testLegacyOverwriteStoreRecordsPrunesAndFiltersIdentifierNames` |
@MainActor
final class RecentDeletionsPolishTests: XCTestCase {

    private let code = "TESTCODE01"
    private let member = "_member_B"
    private var device: String { CloudKitSyncService.localDeviceIdentifier }

    private var directory: URL!
    private var deletionStore: CreatorDeletionStore!
    private var vault: DeletionVault!
    private var savedDefaults: [String: Any?] = [:]
    private var touchedKeys: [String] {
        ["familyCode",
         PendingChildDeletions.key,
         LegacyOverwriteStore.key(code: code)]
    }

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        savedDefaults = Dictionary(uniqueKeysWithValues: touchedKeys.map { ($0, defaults.object(forKey: $0)) })
        for key in touchedKeys { defaults.removeObject(forKey: key) }
        defaults.set(code, forKey: "familyCode")
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecentDeletionsPolishTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        deletionStore = CreatorDeletionStore(directory: directory)
        vault = DeletionVault.sibling(of: directory)
    }

    override func tearDown() async throws {
        let defaults = UserDefaults.standard
        for (key, value) in savedDefaults {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        savedDefaults = [:]
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - B5-1 顯示名

    func testAnotherDeviceRowShowsTheDisplayNameNeverTheIdentifier() {
        let now = Date()
        func entry(_ name: String?, id: String = UUID().uuidString) -> DeletionLogEntry {
            DeletionLogEntry(kind: "template", entityId: id, deletedAt: now.addingTimeInterval(-3_600),
                             title: "刷牙", byMemberId: member,
                             vaultRef: DeletionVault.ref(device: "OTHER-DEVICE-ID", fileName: "a.json"),
                             vaultDeviceName: name)
        }
        let named = entry("媽媽的 iPhone")
        let unnamed = entry(nil)
        let rows = RecentDeletionRows.build(RecentDeletionRows.Input(
            published: [named, unnamed], device: device, now: now))
        XCTAssertEqual(rows.first { $0.entry.key == named.key }?.state,
                       .onAnotherDevice(name: "媽媽的 iPhone"), "有顯示名就講顯示名")
        XCTAssertEqual(rows.first { $0.entry.key == unnamed.key }?.state,
                       .onAnotherDevice(name: nil), "舊資料退回「另一台家長裝置」，不顯示識別碼")
    }

    /// 冷啟動、紀錄還沒讀到：vault-only 列也帶著顯示名。
    func testVaultOnlyRowCarriesTheDeviceDisplayName() throws {
        let now = Date()
        let file = VaultFile(kind: "template", entityId: UUID().uuidString,
                             deletedAt: now.addingTimeInterval(-3_600), title: "刷牙",
                             byMemberId: member, savedAt: now, device: "OTHER-DEVICE-ID",
                             vaultDeviceName: "爸爸的 iPhone",
                             payload: FamilySnapshotData.tombstonesOnly([], exportedAt: now))
        let rows = RecentDeletionRows.build(RecentDeletionRows.Input(
            vaultOnly: [file], device: device, now: now))
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.entry.vaultDeviceName, "爸爸的 iPhone")
        XCTAssertEqual(row.state, .onAnotherDevice(name: "爸爸的 iPhone"))
    }

    /// 加欄位向後相容：round-trip 保留；舊 JSON（沒有這個欄位）解出來是 nil。
    func testDeletionLogEntryVaultDeviceNameSurvivesTheRoundTrip() throws {
        let entry = DeletionLogEntry(kind: "profile", entityId: UUID().uuidString, deletedAt: Date(),
                                     vaultRef: "dev|f.json", vaultDeviceName: "Austin 的 iPhone")
        let data = try JSONEncoder.snapshotEncoder.encode([entry])
        let decoded = try JSONDecoder.snapshotDecoder.decode([DeletionLogEntry].self, from: data)
        XCTAssertEqual(decoded.first?.vaultDeviceName, "Austin 的 iPhone")

        let legacy = Data("""
        [{"kind":"profile","entityId":"\(entry.entityId)","deletedAt":0}]
        """.utf8)
        let old = try JSONDecoder().decode([DeletionLogEntry].self, from: legacy)
        XCTAssertNil(old.first?.vaultDeviceName, "舊資料解出來是 nil（UI 退回一般形）")
    }

    /// 實測前必修 B：「這台裝置的名稱」的存法比照成員暱稱——沒取＝nil（不自動帶入裝置名稱或 Apple ID 名稱）、
    /// 修剪空白、上限 40 字、空白＝清掉、依家庭代碼區分，而且和成員暱稱是不同的 key。
    func testCreatorDeviceLabelIsTrimmedCappedAndNeverAutoFilled() throws {
        let suite = "RecentDeletionsPolishTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertNil(CreatorDeviceLabel.stored(code: code, in: defaults), "沒取＝nil：不拿裝置名稱或 Apple ID 名稱來填")
        CreatorDeviceLabel.set("  爸爸的 iPad \n", code: code, in: defaults)
        XCTAssertEqual(CreatorDeviceLabel.stored(code: code, in: defaults), "爸爸的 iPad")
        XCTAssertNil(CreatorDeviceLabel.stored(code: "OTHERCODE9", in: defaults), "依家庭代碼區分")
        XCTAssertNil(MemberRecordLabel.stored(code: code, in: defaults), "和成員暱稱分開存")
        XCTAssertNotEqual(CreatorDeviceLabel.key(for: code), MemberRecordLabel.key(for: code))

        CreatorDeviceLabel.set(String(repeating: "長", count: 60), code: code, in: defaults)
        XCTAssertEqual(CreatorDeviceLabel.stored(code: code, in: defaults)?.count, CreatorDeviceLabel.maxLength)
        XCTAssertEqual(CreatorDeviceLabel.maxLength, 40)
        CreatorDeviceLabel.set("   ", code: code, in: defaults)
        XCTAssertNil(CreatorDeviceLabel.stored(code: code, in: defaults), "空白＝清掉")
        CreatorDeviceLabel.set("客廳的 iPad", code: code, in: defaults)
        CreatorDeviceLabel.set(nil, code: code, in: defaults)
        XCTAssertNil(CreatorDeviceLabel.stored(code: code, in: defaults), "nil＝清掉")
        CreatorDeviceLabel.set("x", code: "", in: defaults)
        XCTAssertNil(CreatorDeviceLabel.stored(code: "", in: defaults), "沒有家庭代碼不存")
    }

    // MARK: - B5-3 held 而這台已自刪

    func testHeldRowBecomesLocallyDeletedOnlyWhenTheChildIsKnownGone() {
        let now = Date()
        let kidId = UUID()
        let entry = DeletionLogEntry(kind: "profile", entityId: kidId.uuidString,
                                     deletedAt: now.addingTimeInterval(-3_600), title: "小倢", byMemberId: member)
        let held = HeldTombstone(childId: kidId, tombstoneAt: entry.deletedAt,
                                 heldUntil: now.addingTimeInterval(20 * 3_600))
        func state(localChildIds: Set<UUID>?, parked: Set<UUID> = []) -> RecentDeletionState? {
            RecentDeletionRows.build(RecentDeletionRows.Input(
                published: [entry], held: [held], parked: parked, device: device, now: now,
                localChildIds: localChildIds)).first?.state
        }
        XCTAssertEqual(state(localChildIds: nil), .held(held), "沒提供＝不知道 → 不判定（安全預設）")
        XCTAssertEqual(state(localChildIds: [kidId]), .held(held), "小孩還在 → 照常可撤銷")
        XCTAssertEqual(state(localChildIds: []), .heldLocallyDeleted(held),
                       "held 而小孩已不在本機 → 「這台已刪除」、不給撤銷")
        XCTAssertEqual(state(localChildIds: [], parked: [kidId]), .held(held),
                       "parked（等家長決定）仍算存在，不是這台自刪")
    }

    // MARK: - B5-4 familyName 空字串

    /// vault 檔的 payload.familyName 是空字串時，復原合併後 `family.name` 不變
    /// （釘住：復原殼層帶原名 ＋ SnapshotMergeService「remote 名字空 → 本機贏」）。
    func testVaultRestoreKeepsTheLocalFamilyNameWhenThePayloadNameIsEmpty() throws {
        let world = try makeWorld()
        let template = TaskTemplate(family: world.family, title: "刷牙", iconName: "tooth",
                                    category: .hygiene, difficulty: .easy)
        template.updatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        world.context.insert(template)
        try world.context.save()
        let templateId = template.id

        // 切一份 payload，然後把 familyName 改成空字串（模擬防禦目標：shell 被改壞成寫死空字串）。
        let snapshot = FamilySnapshotData(from: world.family, profiles: world.profiles, hiddenChildIds: [])
        let sliced = try XCTUnwrap(VaultPayloadBuilder.slice(snapshot, kind: .template, entityId: templateId))
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: JSONEncoder.snapshotEncoder.encode(sliced)) as? [String: Any])
        json["familyName"] = ""
        let payload = try JSONDecoder.snapshotDecoder.decode(
            FamilySnapshotData.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(payload.familyName, "", "前提：vault payload 的名字是空字串")

        let deletedAt = Date().addingTimeInterval(-600)
        let file = VaultFile(kind: "template", entityId: templateId.uuidString, deletedAt: deletedAt,
                             title: "刷牙", byMemberId: member, savedAt: Date(), device: device,
                             payload: payload)
        let fileName = try XCTUnwrap(vault.save(file, code: code))

        // 本機的模板已被刪（成員發起的刪除已套用）。
        world.context.delete(template)
        try world.context.save()

        let entry = DeletionLogEntry(kind: "template", entityId: templateId.uuidString,
                                     deletedAt: deletedAt, title: "刷牙", byMemberId: member,
                                     vaultRef: DeletionVault.ref(device: device, fileName: fileName))
        let model = RecentDeletionsModel(code: code, deletionStore: deletionStore, device: device)
        model.reload(published: [entry])
        let row = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(row.state, .restorable)

        let proof = try XCTUnwrap(ParentPINProof.verify(pin: "0000", family: world.family))
        let outcome = try model.restore(row, family: world.family, context: world.context, proof: proof)
        XCTAssertEqual(outcome, .restored)
        XCTAssertEqual(world.family.name, "測試家庭", "空字串的 remote 名字不能把本機家庭名清掉")
        XCTAssertTrue((world.family.taskTemplates ?? []).contains { $0.id == templateId }, "模板復活")
    }

    // MARK: - §5.2 發起者

    func testInitiatorLabelPicksTheLatestProfileEntry() {
        let kidId = UUID()
        let older = DeletionLogEntry(kind: "profile", entityId: kidId.uuidString,
                                     deletedAt: Date(timeIntervalSince1970: 100), byLabel: "舊裝置")
        let newer = DeletionLogEntry(kind: "profile", entityId: kidId.uuidString,
                                     deletedAt: Date(timeIntervalSince1970: 200), byLabel: "媽媽的 iPhone")
        let noise = DeletionLogEntry(kind: "template", entityId: kidId.uuidString,
                                     deletedAt: Date(timeIntervalSince1970: 300), byLabel: "不相干")
        XCTAssertEqual(RecentDeletionRows.initiatorLabel(childId: kidId, in: [older, noise, newer]),
                       "媽媽的 iPhone", "取小孩那一筆、最近的")
        XCTAssertNil(RecentDeletionRows.initiatorLabel(childId: UUID(), in: [older, newer]),
                     "查不到 → nil（卡片維持中性「另一台裝置」）")
    }

    // MARK: - §5.5 緩解 2：刪小孩警語

    func testDeleteChildMessageAppendsTheLegacyWarningOnlyOnTheMemberRoute() {
        let base = SettingsView.deleteChildMessage(name: "小倢", memberRoute: false)
        XCTAssertEqual(base,
                       String(localized: "將會刪除「小倢」的所有任務和記錄；這個小孩的日記（含錄音與照片）也會一併刪除，建議先到「日記備份」匯出。此操作無法復原。"),
                       "開關關閉（非成員路線）時字面與 1.16 完全相同")
        let withWarning = SettingsView.deleteChildMessage(name: "小倢", memberRoute: true)
        XCTAssertTrue(withWarning.hasPrefix(base), "既有句子一字不動，只在後面追加")
        XCTAssertTrue(withWarning.contains("還沒更新到 1.16 以上的裝置"), "成員路線追加舊版裝置警語")
    }

    // MARK: - §1.6 橫幅

    func testHeldBannerTitleSwitchesToMinutesUnderAnHour() {
        let now = Date()
        XCTAssertEqual(DashboardView.heldBannerTitle(name: "沛沛", heldUntil: now.addingTimeInterval(18 * 3_600), now: now),
                       String(localized: "「沛沛」將在 \(18) 小時後從全家刪除"))
        XCTAssertEqual(DashboardView.heldBannerTitle(name: "沛沛", heldUntil: now.addingTimeInterval(25 * 60), now: now),
                       String(localized: "「沛沛」將在 \(25) 分鐘後從全家刪除"))
        XCTAssertEqual(DashboardView.heldBannerTitle(name: "沛沛", heldUntil: now.addingTimeInterval(30), now: now),
                       String(localized: "「沛沛」將在 \(1) 分鐘後從全家刪除"), "至少 1 分鐘，不出現 0")
    }

    // MARK: - §2.1 前置：LegacyOverwriteStore

    func testLegacyOverwriteStoreRecordsPrunesAndFiltersIdentifierNames() {
        let now = Date()
        let kidId = UUID()
        let diff = CreatorLegacyOverwrite.ChildDiff(
            childId: kidId,
            recorded: StarsWrittenEntry(StarsValue(currentStars: 42, totalStarsEarned: 50, starsUpdatedAt: now)),
            current: StarsValue(currentStars: 37, totalStarsEarned: 50, starsUpdatedAt: now))
        LegacyOverwriteStore.record(CreatorLegacyOverwrite(deviceName: "舊 iPad", writtenAt: now, children: [diff]),
                                    code: code, now: now)

        XCTAssertTrue(LegacyOverwriteStore.hasRecentDetection(code: code, now: now))
        XCTAssertEqual(LegacyOverwriteStore.recentWriterName(code: code, now: now), "舊 iPad")
        XCTAssertEqual(LegacyOverwriteStore.load(code: code).children[kidId.uuidString.uppercased()]?.recorded.currentStars, 42)

        // 30 天後：偵測紀錄與 child 條目都修剪掉（record 時順便剪）。
        XCTAssertFalse(LegacyOverwriteStore.hasRecentDetection(code: code, now: now.addingTimeInterval(31 * 86_400)))

        // 1.16 的 deviceName 是 per-install 識別碼（UUID 形狀）——不給人看。
        LegacyOverwriteStore.clear(code: code)
        LegacyOverwriteStore.record(CreatorLegacyOverwrite(deviceName: UUID().uuidString, writtenAt: now, children: []),
                                    code: code, now: now)
        XCTAssertTrue(LegacyOverwriteStore.hasRecentDetection(code: code, now: now), "偵測旗標照記")
        XCTAssertNil(LegacyOverwriteStore.recentWriterName(code: code, now: now), "UUID 形狀的名字不顯示")

        // 家長對這個小孩做完決定 → 只清那一個 child。
        LegacyOverwriteStore.record(CreatorLegacyOverwrite(deviceName: "舊 iPad", writtenAt: now, children: [diff]),
                                    code: code, now: now)
        LegacyOverwriteStore.clearChild(kidId, code: code)
        XCTAssertNil(LegacyOverwriteStore.load(code: code).children[kidId.uuidString.uppercased()])
        XCTAssertTrue(LegacyOverwriteStore.hasRecentDetection(code: code, now: now), "偵測旗標留著（警示 30 天）")
    }

    // MARK: - 測試世界

    private struct World {
        let container: ModelContainer
        let context: ModelContext
        let family: Family
        let profiles: [UserProfile]
    }

    private func makeWorld() throws -> World {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let child = UserProfile(family: family, name: "小倢", role: .child, avatarName: "figure.child")
        context.insert(child)
        try context.save()
        return World(container: container, context: context, family: family, profiles: [child])
    }
}
