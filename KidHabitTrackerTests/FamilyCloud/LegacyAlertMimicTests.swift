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
@MainActor
final class LegacyAlertMimicTests: TimeTravelSyncHarness {

    /// 學到的舊版識別碼是這台的本機狀態（per-device），切裝置時要整組換掉。
    override var perDeviceKeys: [String] {
        super.perDeviceKeys + ["LegacyAlertMimic.\(code)"]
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
}
