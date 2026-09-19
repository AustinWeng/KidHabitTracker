import XCTest
import CloudKit
@testable import KidHabitTracker

/// 1.16 PR2 修正：真 gateway 裡可以離線驗的純函數——
/// * `modifyResult`：逐筆結果（＋整批 partialFailure 的 partialErrorsByItemID 後備）→
///   saved／deleted／conflicts／failures／change tag；unknownItem 的刪除視為成功。
/// * `map` 的 partialFailure 分支：依嚴重度挑代表，不看字典順序。
/// * Codec 帶 systemFields 的 encode：記錄以 server change tag 起頭、對不上就退回新建。
/// * `isMissingEncryptedPayload`、`schemaSeedRecords` 覆蓋全部欄位。
/// CKRecord／CKError 都能本機建構，不碰 CKContainer。
final class TravelShareGatewayTests: XCTestCase {

    private let zoneID = CKRecordZone.ID(zoneName: "TravelShare-TEST123456", ownerName: CKCurrentUserDefaultName)
    private let base = Date(timeIntervalSinceReferenceDate: 780_000_000)

    private func trip(_ id: String, updatedAt: Date? = nil) -> TravelTripDTO {
        TravelTripDTO(
            id: id, familyCode: "TEST123456", title: "旅行", startDate: base, endDate: base, note: "",
            participantIds: "", coverPhotoId: nil, createdAt: base, updatedAt: updatedAt ?? base, schemaVersion: TravelShareSchema.version
        )
    }

    private func recordID(_ id: String) -> CKRecord.ID {
        TravelShareCodec.recordID(id, zoneID: zoneID)
    }

    private func partialFailure(_ items: [CKRecord.ID: Error]) -> Error {
        NSError(domain: CKErrorDomain, code: CKError.Code.partialFailure.rawValue,
                userInfo: [CKPartialErrorsByItemIDKey: items])
    }

    // MARK: modifyResult

    func testModifyResultSplitsSavesIntoSavedConflictsAndFailures() throws {
        let ok = recordID("ok"), conflict = recordID("conflict"), quota = recordID("quota")
        let okRecord = TravelShareCodec.encode(.trip(trip("ok")), zoneID: zoneID)
        let serverRecord = TravelShareCodec.encode(.trip(trip("conflict", updatedAt: base.addingTimeInterval(9))), zoneID: zoneID)
        let saveResults: [CKRecord.ID: Result<CKRecord, Error>] = [
            ok: .success(okRecord),
            conflict: .failure(CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: serverRecord])),
            quota: .failure(CKError(.quotaExceeded)),
        ]
        let result = CloudKitTravelShareGateway.modifyResult(
            saveIDs: [ok, conflict, quota], deleteIDs: [],
            saveResults: saveResults, deleteResults: [:], operationError: partialFailure([:])
        )
        XCTAssertEqual(result.saved, ["ok"])
        XCTAssertNotNil(result.systemFields["ok"], "存成功的記錄帶 change tag")
        guard case .trip(let server)? = result.conflicts["conflict"] else { return XCTFail("serverRecordChanged 要進 conflicts") }
        XCTAssertEqual(server.updatedAt, base.addingTimeInterval(9))
        XCTAssertNotNil(result.systemFields["conflict"], "server 版本的 change tag 也存（覆寫時用）")
        XCTAssertEqual(result.failures["quota"], .quotaExceeded)
        XCTAssertNil(result.failures["conflict"])
    }

    func testModifyResultFallsBackToPartialErrorsAndTreatsSilentItemsAsCommitted() {
        let a = recordID("a"), b = recordID("b"), d1 = recordID("d1"), d2 = recordID("d2"), d3 = recordID("d3")
        // 逐筆 block 沒被叫到的項目：partialErrorsByItemID 有錯就用它，沒有＝非 atomic 已提交
        let operationError = partialFailure([
            b: CKError(.permissionFailure),
            d2: CKError(.unknownItem),
            d3: CKError(.networkFailure),
        ])
        let result = CloudKitTravelShareGateway.modifyResult(
            saveIDs: [a, b], deleteIDs: [d1, d2, d3],
            saveResults: [:], deleteResults: [:], operationError: operationError
        )
        XCTAssertEqual(result.saved, ["a"], "字典裡沒有的 save 視為成功")
        XCTAssertEqual(result.failures["b"], .permissionFailure)
        XCTAssertEqual(Set(result.deleted), ["d1", "d2"], "沒回報的刪除與 unknownItem（早已不在）都算成功")
        XCTAssertEqual(result.failures["d3"], .network)
    }

    func testModifyResultDeleteUnknownItemFromPerRecordBlockIsSuccess() {
        let d = recordID("d")
        let result = CloudKitTravelShareGateway.modifyResult(
            saveIDs: [], deleteIDs: [d], saveResults: [:],
            deleteResults: [d: .failure(CKError(.unknownItem))], operationError: nil
        )
        XCTAssertEqual(result.deleted, ["d"])
        XCTAssertTrue(result.failures.isEmpty)
    }

    // MARK: map

    func testPartialFailureMapsToMostSevereChildRegardlessOfDictionaryOrder() {
        let items: [CKRecord.ID: Error] = [
            recordID("1"): CKError(.networkFailure),
            recordID("2"): CKError(.unknownItem),
            recordID("3"): CKError(.quotaExceeded),
            recordID("4"): CKError(.serverRecordChanged),
        ]
        XCTAssertEqual(CloudKitTravelShareGateway.map(partialFailure(items)), .quotaExceeded)
        let noQuota: [CKRecord.ID: Error] = [
            recordID("1"): CKError(.unknownItem),
            recordID("2"): CKError(.permissionFailure),
            recordID("3"): CKError(.networkUnavailable),
        ]
        XCTAssertEqual(CloudKitTravelShareGateway.map(partialFailure(noQuota)), .permissionFailure)
        let networkOnly: [CKRecord.ID: Error] = [recordID("1"): CKError(.unknownItem), recordID("2"): CKError(.zoneBusy)]
        XCTAssertEqual(CloudKitTravelShareGateway.map(partialFailure(networkOnly)), .network)
        if case .other = CloudKitTravelShareGateway.map(partialFailure([recordID("1"): CKError(.serverRecordChanged)])) {} else {
            XCTFail("只剩對照不到的子錯誤 → other")
        }
    }

    func testContainerProblemsMapToContainerUnavailableNotServerRejected() {
        XCTAssertEqual(CloudKitTravelShareGateway.map(CKError(.badContainer)), .containerUnavailable)
        XCTAssertEqual(CloudKitTravelShareGateway.map(CKError(.missingEntitlement)), .containerUnavailable)
        if case .serverRejected = CloudKitTravelShareGateway.map(CKError(.serverRejectedRequest)) {} else {
            XCTFail("schema 未部署仍是 serverRejected")
        }
        // WP3（稽核 travel A9）：使用者在「設定」App 刪掉的 zone 單獨對應（不再併進 zoneNotFound 自動重建）
        XCTAssertEqual(CloudKitTravelShareGateway.map(CKError(.userDeletedZone)), .userDeletedZone)
        XCTAssertEqual(CloudKitTravelShareGateway.map(CKError(.zoneNotFound)), .zoneNotFound)
        XCTAssertEqual(CloudKitTravelShareGateway.map(CKError(.requestRateLimited)), .network)
    }

    // MARK: Codec：change tag

    func testEncodeWithSystemFieldsRestoresServerRecordAndFallsBackWhenMismatched() throws {
        let dto = trip("t1")
        let first = TravelShareCodec.encode(.trip(dto), zoneID: zoneID)
        let tag = TravelShareCodec.systemFieldsData(of: first)
        let restored = try XCTUnwrap(TravelShareCodec.restoreRecord(from: tag))
        XCTAssertEqual(restored.recordID, first.recordID)
        XCTAssertEqual(restored.recordType, "TravelTrip")
        XCTAssertNil(restored["title"], "systemFields 只有 metadata、沒有欄位值")

        var edited = dto
        edited.title = "改過"
        let again = TravelShareCodec.encode(.trip(edited), zoneID: zoneID, systemFields: tag)
        XCTAssertEqual(again.recordID, first.recordID)
        XCTAssertEqual(again.encryptedValues["title"] as? String, "改過")
        XCTAssertEqual(TravelShareCodec.decode(again), .trip(edited))

        // 對不上的 tag（換 zone 後殘留／不同 id）→ 退回新建，不會把 A 的 tag 套到 B
        let other = TravelShareCodec.encode(.trip(trip("t2")), zoneID: zoneID, systemFields: tag)
        XCTAssertEqual(other.recordID.recordName, "t2")
        let garbage = TravelShareCodec.encode(.trip(dto), zoneID: zoneID, systemFields: Data([1, 2, 3]))
        XCTAssertEqual(garbage.recordID, first.recordID)
        XCTAssertEqual(TravelShareCodec.decode(garbage), .trip(dto))
    }

    // MARK: Codec：加密欄位保險／schema 種子

    func testMissingEncryptedPayloadDetection() {
        let full = TravelShareCodec.encode(.trip(trip("t")), zoneID: zoneID)
        XCTAssertFalse(TravelShareCodec.isMissingEncryptedPayload(full))
        let bare = CKRecord(recordType: TravelShareCodec.tripType, recordID: recordID("bare"))
        bare["updatedAt"] = base as NSDate
        XCTAssertTrue(TravelShareCodec.isMissingEncryptedPayload(bare), "有加密欄位的型別卻一個加密 key 都沒有")
        let unknown = CKRecord(recordType: "Something", recordID: recordID("x"))
        XCTAssertFalse(TravelShareCodec.isMissingEncryptedPayload(unknown))
    }

    func testSchemaSeedRecordsCoverEveryFieldIncludingAssetAndEncrypted() throws {
        let asset = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8]).write(to: asset)
        defer { try? FileManager.default.removeItem(at: asset) }
        let records = TravelShareCodec.schemaSeedRecords(zoneID: zoneID, assetFileURL: asset)
        XCTAssertEqual(records.map(\.recordType), [TravelShareCodec.tripType, TravelShareCodec.placeType, TravelShareCodec.photoType])

        var plainKeys = Set<String>()
        var encrypted = Set<String>()
        for record in records {
            plainKeys.formUnion(record.allKeys())
            encrypted.formUnion(record.encryptedValues.allKeys())
            for (type, keys) in TravelShareCodec.encryptedKeys where type == record.recordType {
                XCTAssertEqual(Set(record.encryptedValues.allKeys()), keys, "\(type) 的加密欄位要全部非 nil")
            }
        }
        // desiredKeysWithoutAsset 裡的每個 key（明文或加密）都出現過，外加 image asset
        for key in TravelShareCodec.desiredKeysWithoutAsset {
            XCTAssertTrue(plainKeys.contains(key) || encrypted.contains(key), "缺欄位 \(key)")
        }
        XCTAssertTrue(plainKeys.contains(TravelShareCodec.assetKey))
        XCTAssertNotNil(records[2][TravelShareCodec.assetKey] as? CKAsset)
        XCTAssertNotNil(records[0]["coverPhotoId"], "可選欄位也要有值")
        XCTAssertNotNil(records[2].encryptedValues["takenAt"])
    }

    // MARK: canUseCloudKit 真值表（1.16 審查修正）
    //
    // computed property 版在測試進程裡一定回 false（isRunningUnitTests 恆真），
    // 所以驗的是同名的純函式。重點是「截圖模式一律 false，且不依賴 iCloud 登入
    // 狀態」——舊排序把 -screenshotMode 放在 guard 之後，沒登入 iCloud 的模擬器
    // 根本走不到那一行。

    /// 全綠（真機、已登入、容器 provision、非測試）= 唯一回 true 的組合。
    private func canUse(
        screenshot: Bool = false, syncEnabled: Bool = true, signedIn: Bool = true,
        provisioned: Bool = true, unitTests: Bool = false,
        simulator: Bool = false, force: Bool = false
    ) -> Bool {
        TravelShareEnvironment.canUseCloudKit(
            isScreenshotMode: screenshot, isICloudSyncEnabled: syncEnabled, isICloudSignedIn: signedIn,
            isContainerProvisioned: provisioned, isRunningUnitTests: unitTests,
            isSimulator: simulator, forcesCloudKitOnSimulator: force
        )
    }

    func testCanUseCloudKitAllGreenOnDevice() {
        XCTAssertTrue(canUse())
    }

    func testScreenshotModeBlocksEvenWhenEverythingElseIsGreen() {
        // 這一條就是舊排序驗不到的：已登入 iCloud 的真機跑截圖模式也必須零 CloudKit。
        XCTAssertFalse(canUse(screenshot: true))
        XCTAssertFalse(canUse(screenshot: true, simulator: true, force: true))
    }

    func testScreenshotModeBlocksIndependentlyOfICloudSignIn() {
        // 沒登入時也回 false，但那是 guard 的功勞；兩種登入狀態都 false 才代表
        // 截圖模式這道守門本身有效。
        XCTAssertFalse(canUse(screenshot: true, signedIn: false))
        XCTAssertFalse(canUse(screenshot: true, signedIn: true))
    }

    func testEachGuardConditionBlocksOnItsOwn() {
        XCTAssertFalse(canUse(syncEnabled: false), "主開關關 → 不碰雲端")
        XCTAssertFalse(canUse(signedIn: false), "沒登入 iCloud → 不碰雲端")
        XCTAssertFalse(canUse(provisioned: false), "容器沒 provision → 不建 gateway")
        XCTAssertFalse(canUse(unitTests: true), "單元測試 → 不碰雲端")
    }

    func testSimulatorNeedsForceFlag() {
        XCTAssertFalse(canUse(simulator: true), "模擬器預設不碰真 CloudKit")
        XCTAssertTrue(canUse(simulator: true, force: true), "-forceCloudKitOnSimulator 才放行")
    }

    func testForceFlagDoesNotBypassTheOtherGates() {
        XCTAssertFalse(canUse(signedIn: false, simulator: true, force: true))
        XCTAssertFalse(canUse(provisioned: false, simulator: true, force: true))
        XCTAssertFalse(canUse(unitTests: true, simulator: true, force: true))
    }
}
