import XCTest
@testable import KidHabitTracker

/// 1.16 PR2：引擎狀態檔——存讀 round-trip（日期精確到 bit）、缺檔回預設、token Data
/// 往返、stamps／pendingDeletes／待下載的 mutating helper、原子寫入與整批清除。
final class TravelShareStateTests: XCTestCase {

    private var directory: URL!
    private var store: TravelShareStateStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TravelShareStateTests-\(UUID().uuidString)", isDirectory: true)
        store = TravelShareStateStore(directory: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testMissingFileLoadsDefaultState() {
        let state = store.load(familyCode: "NOPE")
        XCTAssertEqual(state, TravelShareState())
        XCTAssertEqual(state.role, .none)
        XCTAssertNil(state.zoneID)
        XCTAssertFalse(state.haltedByQuota)
    }

    func testSaveAndLoadRoundTripPreservesEveryFieldAndDatePrecision() throws {
        var state = TravelShareState()
        state.role = .participant
        state.zoneID = TravelShareZoneID(zoneName: "TravelShare-TEST123456", ownerName: "_abc123")
        state.shareURL = "https://www.icloud.com/share/ABC"
        state.dbChangeToken = Data([0x01, 0x02, 0x03])
        state.zoneChangeToken = Data([0x09])
        let stamp = Date()   // 帶小數秒
        state.markPushed(id: "trip-1", type: "TravelTrip", updatedAt: stamp)
        state.markPushed(id: "photo-1", type: "TravelPhoto", updatedAt: stamp.addingTimeInterval(0.123456))
        state.pendingDeletes["place-9"] = "TravelPlace"
        state.enqueueAssetDownloads(["photo-1", "photo-2", "photo-1"])
        state.haltedByQuota = true
        state.lastRunAt = stamp

        try store.save(state, familyCode: "TEST123456")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(familyCode: "TEST123456").path))
        let loaded = store.load(familyCode: "TEST123456")
        XCTAssertEqual(loaded, state)
        // 日期必須 bit 級相等：pushedStamps 是 LWW 時鐘基準，截掉毫秒會每輪重推
        XCTAssertEqual(loaded.pushedStamps["trip-1"], stamp)
        XCTAssertEqual(loaded.pushedStamps["photo-1"]?.timeIntervalSinceReferenceDate, stamp.addingTimeInterval(0.123456).timeIntervalSinceReferenceDate)
        XCTAssertEqual(loaded.pendingAssetDownloads, ["photo-1", "photo-2"], "去重、保序")
        XCTAssertEqual(loaded.recordTypes["photo-1"], "TravelPhoto")
    }

    func testCorruptFileFallsBackToDefault() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("這不是 JSON".utf8).write(to: store.fileURL(familyCode: "BAD"))
        XCTAssertEqual(store.load(familyCode: "BAD"), TravelShareState())
    }

    func testOneFilePerFamilyCodeAndRemoveAll() throws {
        var a = TravelShareState()
        a.role = .owner
        var b = TravelShareState()
        b.role = .participant
        try store.save(a, familyCode: "AAAAAA")
        try store.save(b, familyCode: "BBBBBB")
        XCTAssertEqual(store.load(familyCode: "AAAAAA").role, .owner)
        XCTAssertEqual(store.load(familyCode: "BBBBBB").role, .participant)
        try FileManager.default.createDirectory(at: store.assetsDirectory, withIntermediateDirectories: true)
        try Data([0x00]).write(to: store.assetsDirectory.appendingPathComponent("x.jpg"))

        store.remove(familyCode: "AAAAAA")
        XCTAssertEqual(store.load(familyCode: "AAAAAA"), TravelShareState())
        XCTAssertEqual(store.load(familyCode: "BBBBBB").role, .participant)

        store.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(store.load(familyCode: "BBBBBB"), TravelShareState())
    }

    func testChangeTokenDataHelpers() {
        XCTAssertNil(TravelShareState.tokenData(nil))
        XCTAssertNil(TravelShareState.token(from: nil))
        // 不是 CKServerChangeToken 的 archive → nil（不炸；引擎會當作沒有 token 全量重抓）
        XCTAssertNil(TravelShareState.token(from: Data("garbage".utf8)))
        let archived = try? NSKeyedArchiver.archivedData(withRootObject: "not a token" as NSString, requiringSecureCoding: true)
        XCTAssertNil(TravelShareState.token(from: archived))
    }

    func testMutatingHelpers() {
        var state = TravelShareState()
        let now = Date()
        state.pendingDeletes["a"] = "TravelTrip"
        state.markPushed(id: "a", type: "TravelTrip", updatedAt: now)
        XCTAssertEqual(state.pushedStamps["a"], now)
        XCTAssertEqual(state.recordTypes["a"], "TravelTrip")
        XCTAssertNil(state.pendingDeletes["a"], "重生的記錄不再待刪")

        state.enqueueAssetDownloads(["a"])
        state.markDeleted(id: "a")
        XCTAssertNil(state.pushedStamps["a"])
        XCTAssertNil(state.recordTypes["a"])
        XCTAssertTrue(state.pendingAssetDownloads.isEmpty)

        state.markPushed(id: "b", type: "TravelPlace", updatedAt: now)
        state.dbChangeToken = Data([1])
        state.zoneChangeToken = Data([2])
        state.haltedByQuota = true
        let zone = TravelShareZoneID(zoneName: "z", ownerName: "_o")
        state.resetForNewZone(role: .participant, zoneID: zone, shareURL: "https://x")
        XCTAssertEqual(state.role, .participant)
        XCTAssertEqual(state.zoneID, zone)
        XCTAssertEqual(state.shareURL, "https://x")
        XCTAssertNil(state.dbChangeToken)
        XCTAssertNil(state.zoneChangeToken)
        XCTAssertTrue(state.pushedStamps.isEmpty)
        XCTAssertTrue(state.recordTypes.isEmpty)
        XCTAssertFalse(state.haltedByQuota)
    }
}
