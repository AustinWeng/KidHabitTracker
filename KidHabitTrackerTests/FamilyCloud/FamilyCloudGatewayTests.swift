import CloudKit
import XCTest
@testable import KidHabitTracker

/// 1.17 第 3 個 PR：`FamilyCloudGateway` 的語意測試。
///
/// 這個 PR 的鐵則是「開關關閉時行為和 1.16 完全相同」，而最容易破壞 1.16 又**沒有任何
/// 既有測試抓得到**的三件事是：
///   1. 條件寫入沒有沿用伺服器讀回來的那一筆記錄（未知欄位被清掉）；
///   2. CKError 的語意被攤平（原始 code 與拆掉 partialFailure 的 code 混用）；
///   3. 設定頁的錯誤文案不再是原始錯誤的原文。
/// 下面每一組測試各自釘住其中一條。
final class FamilyCloudGatewayTests: XCTestCase {

    private let familyName = "family-ABCDEFGHJK"

    // MARK: - 1. 欄位保留與條件寫入

    /// 伺服器上有這一版不認得的欄位（未來的 ext*、別版寫的欄位）——條件寫入只覆寫
    /// 傳進去的四個 key，其餘一個都不能動。這正是規格 §2.7 的唯一依據。
    func testSaveOnlyOverwritesTheKeysItWasGiven() async throws {
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: [
            "familyCode": .string("ABCDEFGHJK"),
            "dataJSON": .data(Data("old".utf8)),
            "extEpoch": .string("epoch-1"),
            "extAppliedStarEvents": .data(Data([1, 2, 3])),
            "futureFieldNobodyKnows": .int64(42)
        ])

        let base = try await gateway.fetchFamilyRecord(name: familyName)
        _ = try await gateway.saveFamilyRecord(base: base, name: familyName, fields: [
            "familyCode": .string("ABCDEFGHJK"),
            "dataJSON": .data(Data("new".utf8)),
            "updatedAt": .date(Date()),
            "deviceName": .string("device-1")
        ])

        let fields = await gateway.fields(of: familyName)
        XCTAssertEqual(fields["dataJSON"], .data(Data("new".utf8)), "四個 key 有寫進去")
        XCTAssertEqual(fields["extEpoch"], .string("epoch-1"), "1.17 擴充欄位不能被清掉")
        XCTAssertEqual(fields["extAppliedStarEvents"], .data(Data([1, 2, 3])))
        XCTAssertEqual(fields["futureFieldNobodyKnows"], .int64(42), "這一版不認得的欄位也不能被清掉")
    }

    /// 讀回來的 DTO 要把未知欄位原樣帶出來（PR6a 的 FamilyRecordExtras 解碼靠它），
    /// 而且不能混進 1.16 認得的四個 key。
    func testUnknownFieldsSurfaceAsExt() async throws {
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: [
            "familyCode": .string("ABCDEFGHJK"),
            "dataJSON": .data(Data("x".utf8)),
            "deviceName": .string("device-1"),
            "extEpoch": .string("epoch-1")
        ])
        let dto = try await gateway.fetchFamilyRecord(name: familyName)
        XCTAssertEqual(dto.familyCode, "ABCDEFGHJK")
        XCTAssertEqual(dto.dataJSON, Data("x".utf8))
        XCTAssertEqual(dto.deviceName, "device-1")
        XCTAssertEqual(dto.ext, ["extEpoch": .string("epoch-1")])
        XCTAssertNil(dto.ext["dataJSON"], "1.16 的四個 key 不進 ext")
    }

    /// `base: nil`＝1.16 的 `isNewRecord`：記錄不存在時建新的。
    func testSaveWithoutABaseCreatesTheRecord() async throws {
        let gateway = FakeFamilyCloudGateway()
        let saved = try await gateway.saveFamilyRecord(base: nil, name: familyName, fields: [
            "familyCode": .string("ABCDEFGHJK"),
            "dataJSON": .data(Data("first".utf8))
        ])
        XCTAssertEqual(saved.familyCode, "ABCDEFGHJK")
        let exists = await gateway.exists(familyName)
        let baseTokens = await gateway.saveBaseTokens
        XCTAssertTrue(exists)
        XCTAssertEqual(baseTokens, [nil], "新建時 base 必須是 nil")
    }

    /// 讀完之後別台寫過了 → 條件寫入被拒，而且錯誤要帶回**較新的那一版**
    /// （1.16 `ckError.serverRecord`），呼叫端才重試得了。
    func testStaleBaseIsRejectedAndCarriesTheFresherRecord() async throws {
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, fields: ["dataJSON": .data(Data("v1".utf8))])
        let stale = try await gateway.fetchFamilyRecord(name: familyName)

        // 別台在這中間寫了一版。
        await gateway.setConflicts(1, serverFields: ["dataJSON": .data(Data("v2".utf8))])

        do {
            _ = try await gateway.saveFamilyRecord(base: stale, name: familyName, fields: [
                "dataJSON": .data(Data("mine".utf8))
            ])
            XCTFail("條件寫入應該被拒")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.code, .serverRecordChanged)
            let fresher = try XCTUnwrap(error.serverRecord)
            XCTAssertEqual(fresher.dataJSON, Data("v2".utf8))
            XCTAssertNotEqual(fresher.writeToken, stale.writeToken, "較新的那一版要有自己的 token")

            // 用較新的那一版重試就會成功（＝1.16 的 read-merge-write 重試）。
            _ = try await gateway.saveFamilyRecord(base: fresher, name: familyName, fields: [
                "dataJSON": .data(Data("merged".utf8))
            ])
            let merged = await gateway.fields(of: familyName)["dataJSON"]
            XCTAssertEqual(merged, .data(Data("merged".utf8)))
        }
    }

    /// performSync 的重試上限是 `maxConflictRetries == 2`：連續衝突兩次會成功，
    /// 第三次就往外丟。這裡用同一個迴圈形狀驗 gateway 撐得住。
    func testConflictRetryLoopMatchesPerformSyncBounds() async throws {
        for (conflicts, expectSuccess) in [(2, true), (3, false)] {
            let gateway = FakeFamilyCloudGateway()
            await gateway.seedFamilyRecord(name: familyName, fields: ["dataJSON": .data(Data("v0".utf8))])
            await gateway.setConflicts(conflicts, serverFields: ["dataJSON": .data(Data("theirs".utf8))])

            var base: FamilyRecordDTO? = try await gateway.fetchFamilyRecord(name: familyName)
            var attempt = 0
            var uploaded = false
            while true {
                do {
                    _ = try await gateway.saveFamilyRecord(base: base, name: familyName, fields: [
                        "dataJSON": .data(Data("mine".utf8))
                    ])
                    uploaded = true
                    break
                } catch let error as FamilyCloudError where error.code == .serverRecordChanged {
                    attempt += 1
                    guard attempt <= 2, let fresher = error.serverRecord else { break }
                    base = fresher
                    continue
                }
            }
            XCTAssertEqual(uploaded, expectSuccess, "\(conflicts) 次衝突")
        }
    }

    // MARK: - 2. 錯誤語意：原始 code、effectiveCode、原文

    /// 成員（用代碼加入、和建立者不同 Apple ID）寫回被拒：gateway 要把
    /// `permissionFailure` 原樣交出來，`FamilyUploadRejection` 才判得出「不是錯誤」。
    /// 判錯就會把 3d55e5b 修好的紅字打回去。
    func testMemberUploadRejectionKeepsThePermissionFailureCode() async throws {
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName)
        await gateway.rejectWrites(with: .permissionFailure)
        let base = try await gateway.fetchFamilyRecord(name: familyName)

        do {
            _ = try await gateway.saveFamilyRecord(base: base, name: familyName, fields: [:])
            XCTFail("應該被拒")
        } catch let error as FamilyCloudError {
            let effective = try XCTUnwrap(error.effectiveCode)
            XCTAssertEqual(effective, .permissionFailure)
            XCTAssertTrue(FamilyUploadRejection.isMemberUploadRejection(code: effective, relation: .differentFromCreator),
                          "成員寫回被拒＝中性說明，不是紅字")
            XCTAssertFalse(FamilyUploadRejection.isMemberUploadRejection(code: effective, relation: .sameAsCreator),
                           "建立者被拒仍然是錯誤")
        }
    }

    /// partialFailure 包起來時，原始 code 與 effectiveCode 的答案不同——兩個都要帶。
    /// `CloudKitSyncService` 有 5 處看原始 code、7 處看 effectiveCode。
    func testPartialFailureKeepsBothCodes() async throws {
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName)
        await gateway.rejectWrites(with: .permissionFailure, wrappedInPartialFailure: true)
        let base = try await gateway.fetchFamilyRecord(name: familyName)

        do {
            _ = try await gateway.saveFamilyRecord(base: base, name: familyName, fields: [:])
            XCTFail("應該被拒")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.code, .partialFailure, "原始 code")
            XCTAssertEqual(error.effectiveCode, .permissionFailure, "拆掉 partialFailure 之後的 code")
        }
    }

    /// 真的 CKError 進來時，`code` / `effectiveCode` / `message` 三者的對照。
    /// `message` 就是 1.16 顯示在設定頁的那一串。
    func testCKErrorMappingKeepsCodesAndTheOriginalText() throws {
        let wrapped = CKError(.partialFailure, userInfo: [
            CKPartialErrorsByItemIDKey: [CKRecord.ID(recordName: "family-X"): CKError(.permissionFailure)],
        ])
        let mapped = FamilyCloudError(wrapped, effectiveCode: CloudKitSyncService.effectiveCode(wrapped), serverRecord: nil)
        XCTAssertEqual(mapped.code, .partialFailure)
        XCTAssertEqual(mapped.effectiveCode, .permissionFailure)
        XCTAssertEqual(mapped.message, wrapped.localizedDescription)

        let plain = CKError(.networkUnavailable)
        let mappedPlain = FamilyCloudError(plain, effectiveCode: CloudKitSyncService.effectiveCode(plain), serverRecord: nil)
        XCTAssertEqual(mappedPlain.code, .networkUnavailable)
        XCTAssertEqual(mappedPlain.effectiveCode, .networkUnavailable)
    }

    /// 設定頁的「同步失敗：…」「刪除雲端資料失敗：…」直接吃 `error.localizedDescription`。
    /// `FamilyCloudError` 是 `LocalizedError`，所以那些 catch 一個字都不必改，文案仍是原文。
    func testLocalizedDescriptionIsTheOriginalMessage() {
        let error = FamilyCloudError(code: .networkUnavailable, message: "The Internet connection appears to be offline.")
        XCTAssertEqual((error as Error).localizedDescription, "The Internet connection appears to be offline.")

        let ckError = CKError(.serviceUnavailable)
        let mapped = FamilyCloudError(ckError, effectiveCode: .serviceUnavailable, serverRecord: nil)
        XCTAssertEqual((mapped as Error).localizedDescription, ckError.localizedDescription,
                       "1.16 的文案是原始 CKError 的原文，一字不差")

        let other = FamilyCloudError(other: URLError(.notConnectedToInternet))
        XCTAssertNil(other.code, "不是 CKError 時兩個 code 都是 nil")
        XCTAssertNil(other.effectiveCode)
        XCTAssertEqual((other as Error).localizedDescription, URLError(.notConnectedToInternet).localizedDescription)
    }

    /// 加入家庭的錯誤分類：改走 gateway 之後仍然是「找不到此家庭代碼」而不是「連線失敗」。
    func testJoinFailureClassificationSurvivesTheGateway() {
        XCTAssertEqual(FamilyJoinFailure(FamilyCloudError(code: .unknownItem)), .notFound)
        XCTAssertEqual(FamilyJoinFailure(FamilyCloudError(code: .serverRejectedRequest)), .serviceNotReady)
        XCTAssertEqual(FamilyJoinFailure(FamilyCloudError(code: .notAuthenticated)), .notSignedIn)
        XCTAssertEqual(FamilyJoinFailure(FamilyCloudError(code: .networkUnavailable)), .connection)
        XCTAssertEqual(FamilyJoinFailure(FamilyCloudError(code: .partialFailure, effectiveCode: .unknownItem)), .notFound,
                       "partialFailure 包著 unknownItem 也是「找不到」")
        XCTAssertEqual(FamilyJoinFailure(FamilyCloudError(other: URLError(.timedOut))), .connection)
    }

    // MARK: - 3. unknownItem 與刪除標記流程

    func testMissingRecordThrowsUnknownItem() async {
        let gateway = FakeFamilyCloudGateway()
        do {
            _ = try await gateway.fetchFamilyRecord(name: familyName)
            XCTFail("不存在的記錄應該丟 unknownItem")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.code, .unknownItem, "performSync 看的是原始 code")
            XCTAssertEqual(error.effectiveCode, .unknownItem, "刪除路徑看的是 effectiveCode")
        } catch {
            XCTFail("錯誤型別不對：\(error)")
        }
    }

    func testMissingAppConfigThrowsUnknownItem() async {
        let gateway = FakeFamilyCloudGateway()
        do {
            _ = try await gateway.fetchAppConfig(name: "appconfig-v1")
            XCTFail("appconfig-v1 還沒建立時應該丟 unknownItem")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.code, .unknownItem)
        } catch {
            XCTFail("錯誤型別不對：\(error)")
        }
    }

    /// 刪除整個家庭：先強制覆寫寫出標記，再刪資料記錄；資料記錄已經不在時是
    /// unknownItem（呼叫端當成「already gone」）。
    func testTombstoneThenDeleteFlow() async throws {
        let gateway = FakeFamilyCloudGateway()
        let tombstoneName = "\(familyName)-tombstone"
        await gateway.seedFamilyRecord(name: familyName, fields: ["dataJSON": .data(Data("snapshot".utf8))])
        // 別的 Apple ID 已經留了一筆標記：強制覆寫不看 change tag，照樣寫得進去。
        await gateway.seedFamilyRecord(name: tombstoneName, fields: ["dataJSON": .data(Data("old-marker".utf8))],
                                       creator: "_someone_else")

        try await gateway.saveOverwritingFamilyRecord(name: tombstoneName, fields: [
            "familyCode": .string("ABCDEFGHJK"),
            "dataJSON": .data(Data("new-marker".utf8))
        ])
        let marker = await gateway.fields(of: tombstoneName)["dataJSON"]
        XCTAssertEqual(marker, .data(Data("new-marker".utf8)))

        try await gateway.deleteRecord(name: familyName)
        let stillThere = await gateway.exists(familyName)
        XCTAssertFalse(stillThere)

        do {
            try await gateway.deleteRecord(name: familyName)
            XCTFail("第二次刪除應該丟 unknownItem")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.effectiveCode, .unknownItem, "呼叫端把它當成 already gone")
        }
        let deleted = await gateway.deletedNames
        XCTAssertEqual(deleted, [familyName, familyName])
    }

    /// 標記被 `_icloud = Create` 擋下（別的 Apple ID 建的）→ permissionFailure，
    /// 呼叫端照樣去刪資料記錄。
    func testTombstoneWriteRejectedKeepsThePermissionCode() async {
        let gateway = FakeFamilyCloudGateway()
        await gateway.rejectWrites(with: .permissionFailure)
        do {
            try await gateway.saveOverwritingFamilyRecord(name: "\(familyName)-tombstone", fields: [:])
            XCTFail("應該被拒")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.effectiveCode, .permissionFailure)
        } catch {
            XCTFail("錯誤型別不對：\(error)")
        }
    }

    // MARK: - 4. 身分

    func testIdentityFailsClosedAndDoesNotCacheNil() async {
        let gateway = FakeFamilyCloudGateway()
        await gateway.setIdentityFailures(1)
        let first = await gateway.currentUserRecordName()
        let second = await gateway.currentUserRecordName()
        XCTAssertNil(first, "拿不到 Apple ID 時回 nil（fail-closed）")
        XCTAssertEqual(second, "_member_A", "失敗不會被記住：下一次還是要再問一次")
    }

    /// `__defaultOwner__` 必須原樣帶出 DTO，解析交給 `AppleIDRelation.resolvedName`
    /// （和 pinCreator 同一套），gateway 不可以自己先解掉。
    func testDefaultOwnerIsSurfacedUnresolved() async throws {
        let gateway = FakeFamilyCloudGateway()
        await gateway.seedFamilyRecord(name: familyName, creator: CKCurrentUserDefaultName)
        let dto = try await gateway.fetchFamilyRecord(name: familyName)
        XCTAssertEqual(dto.creatorUserRecordName, CKCurrentUserDefaultName)
        XCTAssertEqual(AppleIDRelation.resolvedName(dto.creatorUserRecordName, currentUserName: "_me"), "_me")
    }

    // MARK: - 5. 正式實作不可以在 init 碰 CloudKit

    /// 沒有 iCloud 帳號的模擬器上 `CKContainer(identifier:)` 會在 init 就 trap-assert，
    /// 而 `CloudKitSyncService.shared` 是 static let——gateway 的 init 必須只設空狀態。
    /// 這支測試跑得完（測試機沒有 iCloud 帳號）就代表 init 沒有建 container。
    func testRealGatewayInitDoesNotTouchCloudKit() {
        _ = CloudKitFamilyCloudGateway()
        // 直接看 token（不看 isICloudSignedIn）：行為測試會暫時覆寫那個旗標，
        // 這裡要的是「這台真的沒有 iCloud 帳號」這個前提本身。
        XCTAssertNil(FileManager.default.ubiquityIdentityToken,
                     "前提：測試機沒有登入 iCloud（若這裡有 token，這支測試就證明不了什麼）")
    }

    /// §7.1 第一名，**對著正式實作**驗：條件寫入的 `base` 找不到對應的 CKRecord 原件時，
    /// 一定要丟 `serverRecordChanged`，**絕對不可以用 DTO 重建一筆再存**——重建等於把
    /// 伺服器上這一版不認得的欄位全部清掉，而且 Fake 抓不到（Fake 永遠是疊加）。
    ///
    /// 這支測試同時證明那條路徑在碰 `publicDB` 之前就返回了：真的走到 `publicDB`，
    /// 沒有 iCloud 帳號的模擬器會在 `CKContainer(identifier:)` trap-assert，測試直接崩。
    func testRealGatewayNeverRebuildsARecordItDidNotRead() async {
        let gateway = CloudKitFamilyCloudGateway()
        var base = FamilyRecordDTO(recordName: familyName)
        base.writeToken = "a-token-this-gateway-never-issued"
        do {
            _ = try await gateway.saveFamilyRecord(base: base, name: familyName, fields: [
                "dataJSON": .data(Data("mine".utf8))
            ])
            XCTFail("快取 miss 必須丟錯，不可以靜默重建")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.code, .serverRecordChanged)
            XCTAssertEqual(error.effectiveCode, .serverRecordChanged)
        } catch {
            XCTFail("錯誤型別不對：\(error)")
        }
    }

    /// 正式實作的 CKRecord → DTO 對照（靜態函式，不碰 container）：
    /// 四個已知欄位照抄、不認得的欄位進 `ext`、整數與浮點數不可以混在一起
    /// （`FamilyRecordExtras` 之後要靠 `int64Value` 讀 extSyncState）。
    func testRealGatewayDTOMappingSeparatesKnownFieldsExtrasAndNumberTypes() {
        let record = CKRecord(recordType: FamilyCloudRecordType.familySync,
                              recordID: CKRecord.ID(recordName: familyName))
        record["familyCode"] = "ABCDEFGHJK" as NSString
        record["dataJSON"] = Data("snapshot".utf8) as NSData
        record["deviceName"] = "_device" as NSString
        record["extEpoch"] = "epoch-1" as NSString
        record["extSyncState"] = 2 as NSNumber
        record["extRatio"] = 1.5 as NSNumber

        let dto = CloudKitFamilyCloudGateway.familyDTO(from: record, writeToken: "t")
        XCTAssertEqual(dto.familyCode, "ABCDEFGHJK")
        XCTAssertEqual(dto.dataJSON, Data("snapshot".utf8))
        XCTAssertEqual(dto.deviceName, "_device")
        XCTAssertEqual(dto.writeToken, "t")
        XCTAssertEqual(Set(dto.ext.keys), ["extEpoch", "extSyncState", "extRatio"],
                       "已知的四個 key 不進 ext，其餘都要進")
        XCTAssertEqual(dto.ext["extEpoch"], .string("epoch-1"))
        XCTAssertEqual(dto.ext["extSyncState"], .int64(2))
        XCTAssertEqual(dto.ext["extRatio"], .double(1.5))
        XCTAssertNil(dto.ext["extSyncState"]?.doubleValue, "整數不可以被當成浮點數讀走")
    }

    // MARK: - 6. 守門：CloudKitSyncService 不可以再直接碰 CloudKit

    /// 這個 PR 的目的就是把 CloudKit 關進 gateway。註解可以提到 CKRecord／CKContainer，
    /// 但**程式碼**不行；唯一保留的是 `effectiveCode(_:)`（FamilyUploadStatusTests 直接測它）。
    func testFamilySyncOnlyTouchesCloudKitThroughTheGateway() throws {
        let code = try codeLines("KidHabitTracker/Services/CloudKitSyncService.swift")
        for forbidden in ["publicDB", "CKContainer(", "CKRecord(", "CKRecord.ID(", "CKRecordZone", "CKDatabase"] {
            XCTAssertFalse(code.contains(forbidden), forbidden)
        }
        // 只剩 effectiveCode(_:) 這一支純函式，它自己佔 3 次：
        // 簽名的 `_ error: CKError` 與 `-> CKError.Code`，加上函式內的 `as? CKError`。
        XCTAssertEqual(code.components(separatedBy: "CKError").count - 1, 3,
                       "只剩 effectiveCode(_ error: CKError) -> CKError.Code 與它內部的 as? CKError")
        // 強制覆寫只給刪除標記用：快照上傳走條件寫入，否則 ext* 會被清掉。
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        let performSync = try section(from: "private func performSync(", in: sync)
        XCTAssertFalse(performSync.contains("saveOverwriting"), "performSync 絕不呼叫強制覆寫")
        XCTAssertTrue(performSync.contains("gateway.saveFamilyRecord(base: serverRecord, name: recordName, fields: fields)"),
                      "條件寫入一定要帶這一輪讀回來的那一筆（§2.2）")
    }

    // MARK: - 原始碼比對輔助（和 SyncSafetyReviewTests 同一套）

    /// 這個檔案在 `KidHabitTrackerTests/FamilyCloud/`，比 SyncSafetyReviewTests 深一層，
    /// 所以往上三層才是 repo 根目錄。
    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    /// 去掉單行註解之後的程式碼（`//` 開頭的行）。
    private func codeLines(_ relativePath: String) throws -> String {
        try source(relativePath)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    private func section(from marker: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: marker), marker)
        let rest = text[start.upperBound...]
        let ends = ["\n    private func ", "\n    static func ", "\n    func ", "\n    private enum ", "\n    private var ",
                    "\n    @MainActor\n", "\n    // MARK: ", "\n    #if DEBUG\n"]
            .compactMap { rest.range(of: $0)?.lowerBound }
        return String(rest[..<(ends.min() ?? rest.endIndex)])
    }
}
