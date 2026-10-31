import SwiftData
import XCTest
@testable import KidHabitTracker

// MARK: - 同一個 Apple ID 的第二台建立者（1.17.2，`DESIGN_sync_followups.md` 第 5 節 G5–G9）
//
// 6b（另一台建立者刪小孩、經私有庫鏡射過來）與 L4 後半（偵測器只看本輪前的本機快照）都要「同一個 Apple ID 的兩台
// 建立者」：同一個 `creatorId`、各自的 store／outbox／`CreatorSyncStore`／刪除目錄／vault，而且**各自的裝置識別碼**
// （vaultRef 的前半就是它；測試行程裡 Keychain 的值整個行程只有一個，見 `CloudKitSyncService.deviceIdentifierOverride`）。
//
//   C1（p.creator，dev-C1） ──發布──► family-<code> ◄──發布── C2（joinSiblingOfCreator，dev-C2）
//            │                                                  ▲
//            └────────── 私有庫鏡射（mirrorChildDeletion：只搬標記、刪列，不跑合併）──┘
//
// 這裡的工具只新增、不改 `TimeTravelSyncHarness` 本體的劇本 API；骨架本體只動了 `switchTo`（設定或清空識別碼覆寫）、
// `makeDevice`（不再 private、多一個 `deviceId`）、`TimeTravelDevice.deviceId`。

@MainActor
extension TimeTravelSyncHarness {

    // MARK: G6：每台各自的裝置識別碼

    /// 測試結束時清掉 `CloudKitSyncService.deviceIdentifierOverride`（登記多次無害）。不清的話，同一個測試行程
    /// 接著跑的其他類別會拿到最後一台的識別碼。
    func clearDeviceIdentifierOverrideOnTeardown() {
        let clear: @MainActor @Sendable () throws -> Void = { CloudKitSyncService.deviceIdentifierOverride = nil }
        addTeardownBlock(clear)
    }

    /// 給某一台自己的裝置識別碼（例如 `bringUp` 之後把 `p.creator` 設成 `"dev-C1"`）。nil＝回到行程共用的那一個。
    /// 這台正在前景就立刻生效，否則下一次 `switchTo` 生效。
    func assignDeviceId(_ id: String?, to device: TimeTravelDevice) {
        device.deviceId = id
        clearDeviceIdentifierOverrideOnTeardown()
        if current === device { CloudKitSyncService.deviceIdentifierOverride = id }
    }

    // MARK: G5：同一個 Apple ID 的第二台建立者

    /// 同一個 Apple ID（`me = creatorId`）的另一台建立者裝置：自己的 store、outbox、`CreatorSyncStore`、刪除目錄、vault，
    /// 自己的裝置識別碼。私有庫已經把家庭鏡射過來——這裡用「canonical 合併進空的本機」代替（和 `joinMember` 同一招）；
    /// 不先合併的話本機 store 是空的，第一輪會被 M14 判成「只讀不發布」。第一輪由劇本自己跑（`round(c2, …)`）。
    func joinSiblingOfCreator(seed: TimeTravelSeed, deviceId: String,
                              label: String = "creator-sibling") async throws -> TimeTravelDevice {
        let sibling = try makeDevice(label, me: creatorId, role: .creator, deviceId: deviceId)
        await switchTo(sibling)
        let canonical = try await serverSnapshot()
        try SnapshotMergeService.mergeRemote(canonical, into: sibling.family, context: sibling.context)
        XCTAssertNotNil(sibling.kid(seed.kidId), "前置：第二台建立者鏡射到小孩")
        return sibling
    }

    /// 這台本機的 `AppliedMirror`（上一次成功發布時寫的；沒有＝nil）。
    func creatorMirror(of device: TimeTravelDevice) -> AppliedMirror? {
        CreatorSyncStore(directory: device.directory).loadMirror(code: code)
    }

    /// 這台的 vault（`DeletionVault.sibling(of:)`，和產品碼同一條推導規則）。
    func vault(of device: TimeTravelDevice) -> DeletionVault {
        DeletionVault.sibling(of: device.directory)
    }

    // MARK: G7：私有庫鏡射的刪除

    /// 同一個 Apple ID 的私有庫把 `source` 刪掉的小孩鏡射到 `target`：`Family.tombstones` 裡這個小孩的標記照原時間
    /// 複製過去，再刪掉 `target` 本機那一列（SwiftData 鏡射的結果）。**不跑合併、不經同步**——`target` 沒有 vault、
    /// 沒有 journal、也沒有 park（PendingChildDeletions 只有合併才會寫）。
    func mirrorChildDeletion(_ kidId: UUID, from source: TimeTravelDevice, to target: TimeTravelDevice) throws {
        let marks = source.family.tombstones.filter { $0.id == kidId && $0.kind == Tombstone.Kind.profile.rawValue }
        XCTAssertFalse(marks.isEmpty, "前置：\(source.label) 有這個小孩的刪除標記")
        for mark in marks {
            target.family.appendTombstone(id: kidId, kind: .profile, deletedAt: mark.deletedAt)
        }
        if let child = target.kid(kidId) {
            target.context.delete(child)
        }
        try target.context.save()
        XCTAssertNil(target.kid(kidId), "前置：\(target.label) 本機這個小孩已經不見")
    }

    // MARK: G9：讀伺服器上的 ext 欄位

    /// 記錄上的 `extStarsWritten`（§4.7；也是 parked 小孩的基準暫存）。沒有這一欄＝空。
    func serverStarsWritten() async throws -> [UUID: StarsWrittenEntry] {
        let fields = await gateway.fields(of: familyName)
        guard let data = fields[FamilyRecordExtras.Key.starsWritten]?.dataValue else { return [:] }
        let byString = try JSONDecoder.snapshotDecoder.decode([String: StarsWrittenEntry].self, from: data)
        return Dictionary(uniqueKeysWithValues: byString.compactMap { key, entry in UUID(uuidString: key).map { ($0, entry) } })
    }

    /// 記錄上的 `extDeletionLogJSON`（§5.3）。沒有這一欄＝空。
    func serverDeletionLog() async throws -> [DeletionLogEntry] {
        let fields = await gateway.fields(of: familyName)
        guard let data = fields[FamilyRecordExtras.Key.deletionLog]?.dataValue else { return [] }
        return try JSONDecoder.snapshotDecoder.decode([DeletionLogEntry].self, from: data)
    }

    /// 記錄上的 A（`extAppliedStarEvents`）。
    func serverApplied() async -> AppliedStarEventSet {
        let fields = await gateway.fields(of: familyName)
        return AppliedStarEventSet.unpack(fields[FamilyRecordExtras.Key.appliedStarEvents]?.dataValue)
    }

    /// 記錄上的已決定集合（`extDecidedStarEvents`）。
    func serverDecided() async -> DecidedStarEventSet {
        let fields = await gateway.fields(of: familyName)
        return DecidedStarEventSet.unpack(fields[FamilyRecordExtras.Key.decidedStarEvents]?.dataValue)
    }

    /// 記錄的 `deviceName`（＝最後寫 family-<code> 那台的裝置識別碼）。
    func serverDeviceName() async -> String? {
        await gateway.fields(of: familyName)["deviceName"]?.stringValue
    }
}
