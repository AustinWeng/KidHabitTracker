import CloudKit
import SwiftData
import XCTest
@testable import KidHabitTracker

/// 1.17.4 第 3 項 3a：殘留 1.7 裝置的保護（`DESIGN_dup_children_guard.md` 第 3 節）。
///
/// 1.7 只在記錄的 `deviceName` 和自己不同時跳「收到同步資料」（按［套用］就整份覆蓋本機，經私有庫鏡射刪掉
/// 範圍外的歷史與 parked 小孩的日記）。學到同一個 Apple ID 上 ≤1.7 的識別碼之後，1.17 寫 family-<code> 時
/// `deviceName` 改寫成它——1.7 就不會再跳，也就沒有［套用］。
///
/// | 測試 | 劇本 |
/// |---|---|
/// | 骨架自測（G20、G22） | 1.7 盲寫 v3：ext 欄位全在、version 3、最後寫入者可指定；建立者下一輪 §4.7 偵測得到 |
/// | `testCreatorWritesLegacyDeviceNameAfterV3Write` | 同 Apple ID 的 1.7 寫 v3 → 建立者一輪 → 記錄的 `deviceName`＝1.7 的識別碼，1.7 不跳提示 |
/// | `testNoMimicForV4WriterOrOtherAppleID` | 別的 Apple ID 寫 v3、同 Apple ID 的 1.16 寫 v4 → 照舊寫自己的識別碼 |
/// | `testLegacyRouteAlsoMimics` | 開關關閉（1.16 路線）一樣沿用（指揮官決定：兩條路線都做） |
/// | `testVaultRefAndWriterKeepRealIdentifier` | 沿用之後 `extWriter` 與刪除紀錄的 vaultRef 仍是這台真正的識別碼 |
/// | 3b 文案 | 舊版裝置清單與 §4.7 卡的「請按［略過］」三語都有 |
/// | 單元 | 學的條件（v3、同 Apple ID、識別碼非空且不是自己）、只留最新一台、180 天沒再看到就忘掉 |
@MainActor
final class LegacyAlertMimicTests: TimeTravelSyncHarness {

    /// 學到的舊版識別碼是這台的本機狀態（per-device），切裝置時要整組換掉。
    override var perDeviceKeys: [String] {
        super.perDeviceKeys + [LegacyAlertMimic.key(code: code)]
    }

    private let legacyName = "legacy-17"

    // MARK: - 骨架自測（G20、G22）

    func testHarness_legacyV3WriteKeepsExt() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        let before = await gateway.fields(of: familyName)
        let extBefore = before.filter { $0.key.hasPrefix("ext") }
        XCTAssertFalse(extBefore.isEmpty, "前置：建立者寫過 ext 欄位")

        let written = try await writeLegacyV3(from: p.creator, deviceName: legacyName, asUser: CKCurrentUserDefaultName)
        XCTAssertEqual(written.version, 3)
        XCTAssertTrue(written.children.contains { $0.id == kid })

        let after = await gateway.fields(of: familyName)
        for (key, value) in extBefore {
            XCTAssertEqual(after[key], value, "1.7 的盲寫保留 \(key)")
        }
        let data = try XCTUnwrap(after["dataJSON"]?.dataValue)
        XCTAssertEqual(SnapshotVersionProbe.version(of: data), 3, "v3 快照")
        XCTAssertEqual(after["deviceName"]?.stringValue, legacyName)
        let record = await gateway.records[familyName]
        XCTAssertEqual(record?.lastModifier, CKCurrentUserDefaultName, "G22：最後寫入者可指定")
        XCTAssertEqual(record?.creator, creatorId, "建立者不變")
        let fake = try await serverSnapshotAs17()
        XCTAssertEqual(fake.children.first { $0.id == kid }?.currentStars, 10, "1.7 讀得懂")
        let alertOn17 = await l17ShowsSyncAlert(ownDeviceName: legacyName)
        XCTAssertFalse(alertOn17, "自己剛寫的不跳")

        try await creatorRound(p, "骨架 建立者讀到 1.7 的寫入")
        XCTAssertNotNil(p.creator.service.creatorLegacyOverwrite, "§4.7 偵測得到舊版寫入")

        // apply17：1.7 在自己那份（這裡借成員的 store）按［套用］，小孩以 id 認領、星星照寫。
        let snapshot = try await serverSnapshotAs17()
        try apply17(snapshot, on: p.member, family: p.member.family)
        XCTAssertEqual(p.member.stars(kid), snapshot.children.first { $0.id == kid }?.currentStars)
        XCTAssertEqual(p.member.profiles.filter { $0.role == .child }.count, 1, "id 認領，不新建")
    }

    // MARK: - 3a

    /// 同一個 Apple ID 的 1.7 寫了 v3 → 建立者下一輪（之後每一輪）寫的 `deviceName`＝1.7 的識別碼，1.7 冷啟動不再跳
    /// 「收到同步資料」。修法前：寫的是 `dev-C1`，1.7 一開就跳。
    func testCreatorWritesLegacyDeviceNameAfterV3Write() async throws {
        let p = try await bringUp(kidStars: 10)
        assignDeviceId("dev-C1", to: p.creator)
        try await creatorRound(p, "3a-0 建立者一輪")
        let own = await serverDeviceName()
        XCTAssertEqual(own, "dev-C1", "前置：沒有舊版時寫自己的識別碼")

        try await writeLegacyV3(from: p.creator, deviceName: legacyName, asUser: CKCurrentUserDefaultName)
        try await creatorRound(p, "3a-1 建立者讀到 1.7 的 v3")
        let mimicked = await serverDeviceName()
        XCTAssertEqual(mimicked, legacyName, "建立者沿用 1.7 的識別碼")
        let alert = await l17ShowsSyncAlert(ownDeviceName: legacyName)
        XCTAssertFalse(alert, "1.7 不跳「收到同步資料」")

        try await creatorRound(p, "3a-2 建立者再一輪（記錄已是 v4）")
        let still = await serverDeviceName()
        XCTAssertEqual(still, legacyName, "學到的值留著，之後每一輪都沿用")
        XCTAssertNil(p.creator.service.syncError, p.creator.service.syncError ?? "")
    }

    /// 不學的兩種：v3 但最後寫入者不是自己的 Apple ID；自己的 Apple ID 但寫的是 v4（1.8 以後不讀 `deviceName`）。
    func testNoMimicForV4WriterOrOtherAppleID() async throws {
        let p = try await bringUp(kidStars: 10)
        assignDeviceId("dev-C1", to: p.creator)

        try await writeLegacyV3(from: p.creator, deviceName: legacyName, asUser: "_someone_else")
        try await creatorRound(p, "別的 Apple ID 寫 v3")
        let afterOther = await serverDeviceName()
        XCTAssertEqual(afterOther, "dev-C1", "不同 Apple ID 的寫入不學")

        let recordFields = await gateway.fields(of: familyName)
        let canonical = try XCTUnwrap(recordFields["dataJSON"]?.dataValue)
        XCTAssertEqual(SnapshotVersionProbe.version(of: canonical), FamilySnapshotData.currentVersion)
        await gateway.setMe(creatorId)
        try await gateway.saveOverwritingFamilyRecord(name: familyName, fields: [
            "dataJSON": .data(canonical), "updatedAt": .date(Date()), "deviceName": .string("legacy-16")
        ], lastModifier: CKCurrentUserDefaultName)
        try await creatorRound(p, "同 Apple ID 的 1.16 寫 v4")
        let afterV4 = await serverDeviceName()
        XCTAssertEqual(afterV4, "dev-C1", "v4 的寫入者不讀 deviceName，不學")
    }

    /// 開關關閉（1.16 路線）：事故家庭可能從沒開過雙向，這條路線最需要保護（指揮官決定：兩條路線都做）。
    func testLegacyRouteAlsoMimics() async throws {
        let p = try await bringUp(kidStars: 10)
        assignDeviceId("dev-C1", to: p.creator)
        setConfig(on: false, generation: 2)
        try await creatorRound(p, "關閉-1 建立者寫關")
        try await creatorRound(p, "關閉-2 建立者 1.16 路線")
        XCTAssertNil(p.creator.service.twoWaySyncRoute, "前置：1.16 路線")
        let own = await serverDeviceName()
        XCTAssertEqual(own, "dev-C1")

        try await writeLegacyV3(from: p.creator, deviceName: legacyName, asUser: CKCurrentUserDefaultName)
        try await creatorRound(p, "關閉-3 1.16 路線讀到 1.7 的 v3")
        XCTAssertNil(p.creator.service.twoWaySyncRoute, "仍是 1.16 路線")
        let mimicked = await serverDeviceName()
        XCTAssertEqual(mimicked, legacyName, "1.16 路線也沿用 1.7 的識別碼")
        let alert = await l17ShowsSyncAlert(ownDeviceName: legacyName)
        XCTAssertFalse(alert, "1.7 不跳「收到同步資料」")
    }

    /// 沿用的只有 `deviceName`：`extWriter`、刪除紀錄的 vaultRef 照舊是這台真正的識別碼（診斷、vault 歸屬不受影響）。
    func testVaultRefAndWriterKeepRealIdentifier() async throws {
        let p = try await bringUp(kidStars: 10)
        let kid = p.seed.kidId
        assignDeviceId("dev-C1", to: p.creator)
        try await writeLegacyV3(from: p.creator, deviceName: legacyName, asUser: CKCurrentUserDefaultName)
        try await creatorRound(p, "沿用-1 建立者讀到 1.7 的 v3")
        try await deleteChildOnCreator(kid, on: p.creator)
        try await creatorRound(p, "沿用-2 建立者發布刪除")

        let mimicked = await serverDeviceName()
        XCTAssertEqual(mimicked, legacyName, "deviceName 沿用 1.7 的識別碼")
        let writer = await gateway.fields(of: familyName)[FamilyRecordExtras.Key.writer]?.stringValue
        XCTAssertEqual(writer.map { $0.hasSuffix("|dev-C1") }, true, "extWriter 是真正的識別碼（\(writer ?? "nil")）")
        let log = try await serverDeletionLog()
        let entry = try XCTUnwrap(log.first { $0.entityId == kid.uuidString }, "刪除紀錄發布了")
        let ref = try XCTUnwrap(entry.vaultRef.flatMap { DeletionVault.parse(ref: $0) }, "有 vaultRef")
        XCTAssertEqual(ref.device, "dev-C1", "vaultRef 指向這台真正的識別碼")
    }

    // MARK: - 單元：學與用的規則（純函式＋獨立的 UserDefaults）

    private func record(version: Int, deviceName: String?, lastModifier: String?) throws -> FamilyRecordDTO {
        var dto = FamilyRecordDTO(recordName: "family-X")
        dto.dataJSON = try JSONSerialization.data(withJSONObject: ["version": version])
        dto.deviceName = deviceName
        dto.lastModifiedUserRecordName = lastModifier
        return dto
    }

    func testLearnRequiresV3SameAppleIDAndForeignName() throws {
        let own = "dev-own"
        let me = "_me"
        let cases: [(Int, String?, String?, String?, String?, String)] = [
            (3, "legacy", CKCurrentUserDefaultName, nil, "legacy", "__defaultOwner__ 不必問身分"),
            (3, "legacy", me, me, "legacy", "實名＝這台"),
            (2, "legacy", CKCurrentUserDefaultName, nil, "legacy", "更早的版本也是 ≤1.7"),
            (3, "legacy", me, nil, nil, "實名但拿不到這台的身分：不學"),
            (3, "legacy", "_other", me, nil, "別的 Apple ID"),
            (3, "legacy", nil, me, nil, "沒有最後寫入者"),
            (4, "legacy", CKCurrentUserDefaultName, me, nil, "v4 不讀 deviceName"),
            (3, own, CKCurrentUserDefaultName, me, nil, "這台自己的識別碼"),
            (3, "", CKCurrentUserDefaultName, me, nil, "空的識別碼"),
            (3, nil, CKCurrentUserDefaultName, me, nil, "沒有識別碼"),
        ]
        for (version, name, modifier, knownMe, expected, label) in cases {
            let dto = try record(version: version, deviceName: name, lastModifier: modifier)
            XCTAssertEqual(LegacyAlertMimic.legacyWriter(of: dto, me: knownMe, ownDeviceName: own), expected, label)
        }
    }

    func testKeepsLatestWriterAndForgetsAfter180Days() throws {
        let suite = "LegacyAlertMimicTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let code = "MIMIC00001"
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(LegacyAlertMimic.recordDeviceName(code: code, own: "own", now: t0, in: defaults), "own", "沒學到")

        let first = try record(version: 3, deviceName: "legacy-A", lastModifier: CKCurrentUserDefaultName)
        LegacyAlertMimic.learn(from: first, me: nil, ownDeviceName: "own", code: code, now: t0, in: defaults)
        XCTAssertEqual(LegacyAlertMimic.recordDeviceName(code: code, own: "own", now: t0, in: defaults), "legacy-A")

        // 同一台再看到：只更新 lastSeenAt，learnedAt 不動。
        let later = t0.addingTimeInterval(100 * 86_400)
        LegacyAlertMimic.learn(from: first, me: nil, ownDeviceName: "own", code: code, now: later, in: defaults)
        XCTAssertEqual(LegacyAlertMimic.load(code: code, in: defaults)?.learnedAt, t0)
        XCTAssertEqual(LegacyAlertMimic.load(code: code, in: defaults)?.lastSeenAt, later)

        // 換一台：只留最新一台。
        let second = try record(version: 3, deviceName: "legacy-B", lastModifier: CKCurrentUserDefaultName)
        LegacyAlertMimic.learn(from: second, me: nil, ownDeviceName: "own", code: code, now: later, in: defaults)
        XCTAssertEqual(LegacyAlertMimic.recordDeviceName(code: code, own: "own", now: later, in: defaults), "legacy-B")

        // 審查 P3-6：只開來看、不編輯的 1.7 不會寫 v3。讀到的記錄上還掛著學到的名字（這台或兄弟裝置沿用寫出去的 v4）
        // 也算「還看得到」，lastSeenAt 更新——否則 180 天後忘掉，它冷啟動又會跳「收到同步資料」。
        let mimicked = try record(version: 4, deviceName: "legacy-B", lastModifier: CKCurrentUserDefaultName)
        let seenAgain = later.addingTimeInterval(170 * 86_400)
        LegacyAlertMimic.learn(from: mimicked, me: nil, ownDeviceName: "own", code: code, now: seenAgain, in: defaults)
        XCTAssertEqual(LegacyAlertMimic.load(code: code, in: defaults)?.lastSeenAt, seenAgain, "記錄上還是它的名字")
        XCTAssertEqual(LegacyAlertMimic.recordDeviceName(code: code, own: "own",
                                                         now: later.addingTimeInterval(181 * 86_400), in: defaults),
                       "legacy-B", "從 v3 算已超過 180 天，但記錄上一直是它的名字：不忘")

        // 記錄上換成別的名字（例如沒學到的兄弟建立者寫了自己的識別碼）不更新；之後 180 天都沒在記錄上看到它才忘。
        let otherName = try record(version: 4, deviceName: "dev-X", lastModifier: CKCurrentUserDefaultName)
        LegacyAlertMimic.learn(from: otherName, me: nil, ownDeviceName: "own", code: code,
                               now: seenAgain.addingTimeInterval(100 * 86_400), in: defaults)
        XCTAssertEqual(LegacyAlertMimic.load(code: code, in: defaults)?.lastSeenAt, seenAgain, "別的名字不算")
        XCTAssertEqual(LegacyAlertMimic.recordDeviceName(code: code, own: "own",
                                                         now: seenAgain.addingTimeInterval(180 * 86_400), in: defaults),
                       "legacy-B", "180 天內")
        XCTAssertEqual(LegacyAlertMimic.recordDeviceName(code: code, own: "own",
                                                         now: seenAgain.addingTimeInterval(181 * 86_400), in: defaults),
                       "own", "超過 180 天沒在記錄上看到它就忘掉")
        XCTAssertNil(LegacyAlertMimic.load(code: code, in: defaults), "忘掉＝清掉本機狀態")
        XCTAssertNil(defaults.object(forKey: LegacyAlertMimic.key(code: "OTHER00001")), "只寫這個代碼的 key")
    }

    // MARK: - 3b：提示文案三語

    func testSkipLegacyApplyHintInThreeLanguages() throws {
        let key = "舊版裝置若跳出「收到同步資料」，請按［略過］、不要按［套用］，並盡快更新到最新版。"
        for lang in ["zh-Hant", "en", "ja"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj")
            let bundle = try XCTUnwrap(Bundle(path: path))
            let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings"))
            let table = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
            XCTAssertFalse((table[key] ?? "").isEmpty, "\(lang) 有這句")
        }
    }
}
