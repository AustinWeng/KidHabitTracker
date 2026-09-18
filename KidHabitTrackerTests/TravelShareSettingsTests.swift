import XCTest
@testable import KidHabitTracker

/// 1.16 PR2-U 旅行回憶家庭共享 — 設定（TravelShareSettings）與首次說明卡旗標
/// （TravelShareIntro）：UserDefaults 缺值時的預設、setter 落盤、key 名稱與契約一致。
/// 只碰 UserDefaults.standard，測前後都清乾淨。
final class TravelShareSettingsTests: XCTestCase {

    private let keys = [
        TravelShareSettings.enabledKey,
        TravelShareSettings.allowsCellularKey,
        TravelShareIntro.shownKey,
        TravelShareSettings.iCloudSyncKey,
        TravelShareSettings.pendingZoneWipesKey,
    ]

    override func setUp() {
        super.setUp()
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
    }

    override func tearDown() {
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        super.tearDown()
    }

    // MARK: key 名稱（兩人契約）

    func testKeysMatchContract() {
        XCTAssertEqual(TravelShareSettings.enabledKey, "travelShareEnabled")
        XCTAssertEqual(TravelShareSettings.allowsCellularKey, "travelShareAllowsCellular")
        // 主開關 key 與 KidHabitTrackerApp／SettingsView 的 @AppStorage 同一個字串
        XCTAssertEqual(TravelShareSettings.iCloudSyncKey, "iCloudSyncEnabled")
        // 說明卡旗標：Views 層的 TravelShareIntro 只是 Services 層 key 的門面
        XCTAssertEqual(TravelShareSettings.introShownKey, "travelShareIntroShown")
        XCTAssertEqual(TravelShareIntro.shownKey, TravelShareSettings.introShownKey)
        XCTAssertEqual(TravelShareSettings.pendingZoneWipesKey, "travelSharePendingZoneWipes")
    }

    /// 遠端刪除沒刪成的 owner zone 待清單：JSON 往返、同代碼去重、清空就移除 key。
    func testPendingZoneWipesRoundTripAndDedupeByFamilyCode() {
        XCTAssertTrue(TravelShareSettings.pendingZoneWipes.isEmpty, "缺值＝空清單")
        let a = TravelSharePendingZoneWipe(familyCode: "AAAA", zoneID: TravelShareZoneID(zoneName: "TravelShare-AAAA", ownerName: "_a"))
        let b = TravelSharePendingZoneWipe(familyCode: "BBBB", zoneID: TravelShareZoneID(zoneName: "TravelShare-BBBB", ownerName: "_b"))
        TravelShareSettings.enqueuePendingZoneWipe(a)
        TravelShareSettings.enqueuePendingZoneWipe(b)
        TravelShareSettings.enqueuePendingZoneWipe(a)
        XCTAssertEqual(TravelShareSettings.pendingZoneWipes, [b, a], "同代碼只留最新一筆")
        XCTAssertNotNil(UserDefaults.standard.data(forKey: TravelShareSettings.pendingZoneWipesKey))

        TravelShareSettings.removePendingZoneWipe(familyCode: "BBBB")
        XCTAssertEqual(TravelShareSettings.pendingZoneWipes, [a])
        TravelShareSettings.removePendingZoneWipe(familyCode: "ZZZZ")
        XCTAssertEqual(TravelShareSettings.pendingZoneWipes, [a], "沒有的代碼不動")
        TravelShareSettings.removePendingZoneWipe(familyCode: "AAAA")
        XCTAssertNil(UserDefaults.standard.object(forKey: TravelShareSettings.pendingZoneWipesKey), "清空就移除 key")
    }

    /// 引擎守門用的三合一：主開關、子開關、說明卡都要成立。
    func testFeatureArmedRequiresAllThreeFlags() {
        XCTAssertFalse(TravelShareSettings.isFeatureArmed, "說明卡未確認（預設 false）→ 未武裝")
        TravelShareIntro.hasShown = true
        XCTAssertTrue(TravelShareSettings.isFeatureArmed, "主開關／子開關缺值＝開")
        TravelShareSettings.isICloudSyncEnabled = false
        XCTAssertFalse(TravelShareSettings.isFeatureArmed)
        TravelShareSettings.isICloudSyncEnabled = true
        TravelShareSettings.isEnabled = false
        XCTAssertFalse(TravelShareSettings.isFeatureArmed)
        TravelShareSettings.isEnabled = true
        XCTAssertTrue(TravelShareSettings.isFeatureArmed)
        // TravelShareIntro 與 TravelShareSettings.hasConfirmedIntro 是同一個旗標
        TravelShareSettings.hasConfirmedIntro = false
        XCTAssertFalse(TravelShareIntro.hasShown)
    }

    // MARK: 預設值

    func testEnabledDefaultsToTrueWhenKeyAbsent() {
        XCTAssertNil(UserDefaults.standard.object(forKey: TravelShareSettings.enabledKey))
        XCTAssertTrue(TravelShareSettings.isEnabled)
    }

    func testAllowsCellularDefaultsToFalseWhenKeyAbsent() {
        XCTAssertNil(UserDefaults.standard.object(forKey: TravelShareSettings.allowsCellularKey))
        XCTAssertFalse(TravelShareSettings.allowsCellular)
    }

    // MARK: setter 落盤

    func testEnabledSetterPersistsAndReadsBack() {
        TravelShareSettings.isEnabled = false
        XCTAssertEqual(UserDefaults.standard.object(forKey: TravelShareSettings.enabledKey) as? Bool, false)
        XCTAssertFalse(TravelShareSettings.isEnabled)

        TravelShareSettings.isEnabled = true
        XCTAssertEqual(UserDefaults.standard.object(forKey: TravelShareSettings.enabledKey) as? Bool, true)
        XCTAssertTrue(TravelShareSettings.isEnabled)
    }

    func testAllowsCellularSetterPersistsAndReadsBack() {
        TravelShareSettings.allowsCellular = true
        XCTAssertEqual(UserDefaults.standard.object(forKey: TravelShareSettings.allowsCellularKey) as? Bool, true)
        XCTAssertTrue(TravelShareSettings.allowsCellular)

        TravelShareSettings.allowsCellular = false
        XCTAssertEqual(UserDefaults.standard.object(forKey: TravelShareSettings.allowsCellularKey) as? Bool, false)
        XCTAssertFalse(TravelShareSettings.allowsCellular)
    }

    /// 設定頁的 @AppStorage 與 TravelShareSettings 共用同一個 key／預設：
    /// 一邊寫、另一邊讀得到（@AppStorage 直接讀 UserDefaults.standard）。
    func testSettingsAndAppStorageShareTheSameStore() {
        UserDefaults.standard.set(false, forKey: TravelShareSettings.enabledKey)
        XCTAssertFalse(TravelShareSettings.isEnabled)
        UserDefaults.standard.set(true, forKey: TravelShareSettings.allowsCellularKey)
        XCTAssertTrue(TravelShareSettings.allowsCellular)
    }

    // MARK: 首次說明卡旗標（UI 端，合併後保留）

    func testIntroShownDefaultsToFalseAndPersists() {
        XCTAssertFalse(TravelShareIntro.hasShown)
        TravelShareIntro.hasShown = true
        XCTAssertTrue(UserDefaults.standard.bool(forKey: TravelShareIntro.shownKey))
        XCTAssertTrue(TravelShareIntro.hasShown)
        TravelShareIntro.hasShown = false
        XCTAssertFalse(TravelShareIntro.hasShown)
    }

    // MARK: 「第 k／n 張」計數（UI 端）

    func testProgressCounterTracksPendingAsPhotoIndex() {
        var counter = TravelShareProgressCounter()
        counter.update(phase: .idle, pendingUpload: 0, pendingDownload: 0)
        XCTAssertEqual(counter.total, 0)
        XCTAssertEqual(counter.current, 0)

        // 進入 syncing：待處理 4＋3＝7 張 → 第 1／7 張
        counter.update(phase: .syncing(progress: nil), pendingUpload: 4, pendingDownload: 3)
        XCTAssertEqual(counter.total, 7)
        XCTAssertEqual(counter.current, 1)

        // 完成 5 張 → 第 6／7 張
        counter.update(phase: .syncing(progress: 0.7), pendingUpload: 0, pendingDownload: 2)
        XCTAssertEqual(counter.current, 6)

        // 中途發現更多工作：總數抬高、不回頭
        counter.update(phase: .syncing(progress: nil), pendingUpload: 0, pendingDownload: 9)
        XCTAssertEqual(counter.total, 9)
        XCTAssertEqual(counter.current, 1)

        // 最後一張：第 9／9 張（不會超過總數）
        counter.update(phase: .syncing(progress: 0.99), pendingUpload: 0, pendingDownload: 0)
        XCTAssertEqual(counter.current, 9)

        // 離開 syncing 歸零
        counter.update(phase: .idle, pendingUpload: 0, pendingDownload: 0)
        XCTAssertEqual(counter.total, 0)
    }

    func testMegabytesRounding() {
        XCTAssertEqual(TravelShareUIText.megabytes(fromBytes: 0), 0)
        XCTAssertEqual(TravelShareUIText.megabytes(fromBytes: 10), 1)          // 有資料就至少 1 MB
        XCTAssertEqual(TravelShareUIText.megabytes(fromBytes: 1_048_576), 1)
        XCTAssertEqual(TravelShareUIText.megabytes(fromBytes: 6 * 1_048_576 + 600_000), 7)
    }
}
