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

    /// **M1 的回歸測試，對著正式實作。** 同一筆 `family-<code>` 在一輪同步進行中被別的流程
    /// 再讀一次（`creatorRelation(code:)` 來自設定頁與旅遊分享，剛好對上 `performSync` 在
    /// `pinCreator` 的懸掛點）——第一次那個 token **仍然要寫得進去**。
    ///
    /// 快取一度以 recordName 當 key、每次 fetch 換新 token 並覆蓋同名 entry，於是後來那次
    /// 讀取會把進行中那一輪的 token 淘汰掉，條件寫入直接丟「無法重試」的錯；1.16 這一輪
    /// 本來會寫入成功。`fetches == 2` 這個斷言就是在證明「沒有靠重讀救回來」。
    func testRealGatewayKeepsTheFirstTokenUsableAfterTheSameRecordIsReadAgain() async throws {
        let stub = StubDatabase(server: Self.serverRecord(name: familyName))
        let gateway = CloudKitFamilyCloudGateway(databaseOverride: stub)

        let firstRead = try await gateway.fetchFamilyRecord(name: familyName)
        let secondRead = try await gateway.fetchFamilyRecord(name: familyName)
        XCTAssertNotEqual(firstRead.writeToken, secondRead.writeToken,
                          "每次 fetch 發新 token（Fake 也是同一套語意）")

        // 第一次那個 token 去條件寫入：要成功，而且送出去的必須是伺服器那一個 CKRecord 原件。
        _ = try await gateway.saveFamilyRecord(base: firstRead, name: familyName, fields: [
            "dataJSON": .data(Data("mine".utf8))
        ])

        XCTAssertEqual(stub.fetches, 2, "第一個 token 直接命中快取，不需要重讀伺服器")
        XCTAssertEqual(stub.saved.count, 1)
        let sent = try XCTUnwrap(stub.saved.first)
        XCTAssertTrue(sent === stub.server, "送回去的必須是伺服器回來的那一個原件，不可以重建")
        XCTAssertEqual(sent["extFuture"] as? String, "kept-by-1.16",
                       "這一版不認得的欄位要原封不動留在記錄上")
        XCTAssertEqual(sent["dataJSON"] as? Data, Data("mine".utf8))
    }

    /// §7.1 第一名，**對著正式實作**驗：條件寫入的 `base` 真的不在快取裡時（換 Apple ID 會
    /// 整份清空 `recordCache`，`CKAccountChanged` → `invalidateIdentityCache`），
    /// **絕對不可以用 DTO 重建一筆再存**——重建等於把伺服器上這一版不認得的欄位全部清掉，
    /// 而且 Fake 抓不到（Fake 永遠是疊加）。
    ///
    /// 正確做法是重讀伺服器那一版、放進 `FamilyCloudError.serverRecord` 再丟
    /// `serverRecordChanged`，讓 `performSync` 既有的重試迴圈收掉（行為＝1.16 寫入成功）。
    func testRealGatewayReReadsTheServerCopyWhenTheBaseIsNoLongerCached() async throws {
        let stub = StubDatabase(server: Self.serverRecord(name: familyName))
        let gateway = CloudKitFamilyCloudGateway(databaseOverride: stub)

        let read = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.invalidateIdentityCache()   // ＝換 Apple ID：整份快取被清掉

        let fields: [String: FamilyFieldValue] = ["dataJSON": .data(Data("mine".utf8))]
        var fresher: FamilyRecordDTO?
        do {
            _ = try await gateway.saveFamilyRecord(base: read, name: familyName, fields: fields)
            XCTFail("快取 miss 必須丟錯，不可以靜默重建")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.code, .serverRecordChanged)
            XCTAssertEqual(error.effectiveCode, .serverRecordChanged)
            fresher = try XCTUnwrap(error.serverRecord, "必須回帶伺服器那一版，否則呼叫端重試不了")
        }
        XCTAssertEqual(stub.saved.count, 0, "還沒重試之前一個字都不能寫上去")
        XCTAssertEqual(stub.fetches, 2, "cache miss 要重讀伺服器")

        let retryBase = try XCTUnwrap(fresher)
        XCTAssertNotEqual(retryBase.writeToken, read.writeToken)
        XCTAssertEqual(retryBase.ext["extFuture"], .string("kept-by-1.16"))

        // performSync 的重試迴圈就是這樣接的（serverRecord → 新的 base → 再寫一次）。
        _ = try await gateway.saveFamilyRecord(base: retryBase, name: familyName, fields: fields)
        let sent = try XCTUnwrap(stub.saved.first)
        XCTAssertTrue(sent === stub.server, "重試送出去的一樣是伺服器原件")
        XCTAssertEqual(sent["extFuture"] as? String, "kept-by-1.16")
    }

    /// cache miss 之後連重讀都失敗：回報重讀拿到的錯誤（1.16 在同一個情境下條件寫入也會
    /// 拿到同一類錯誤），而且**一個字都不准寫上去**。
    func testRealGatewayReportsTheReReadFailureAndWritesNothing() async throws {
        let stub = StubDatabase(server: Self.serverRecord(name: familyName))
        let gateway = CloudKitFamilyCloudGateway(databaseOverride: stub)
        let read = try await gateway.fetchFamilyRecord(name: familyName)
        await gateway.invalidateIdentityCache()
        stub.fetchError = CKError(.unknownItem)

        do {
            _ = try await gateway.saveFamilyRecord(base: read, name: familyName, fields: [
                "dataJSON": .data(Data("mine".utf8))
            ])
            XCTFail("重讀失敗就不該寫入")
        } catch let error as FamilyCloudError {
            XCTAssertEqual(error.code, .unknownItem)
            XCTAssertEqual(error.effectiveCode, .unknownItem)
            XCTAssertNil(error.serverRecord)
        }
        XCTAssertEqual(stub.saved.count, 0)
    }

    /// **Fake 與正式實作的 token 語意必須一模一樣。** 上一輪 M1 之所以沒被任何測試抓到，
    /// 就是因為 Fake 把 writeToken 直接當成 changeTag（同一筆讀幾次都是同一個 token），
    /// 正式實作卻是每次 fetch 換新 UUID 並覆蓋同名 entry——Fake 上根本重現不了。
    ///
    /// 這支測試拿同一段腳本跑兩個實作，逐項比對結果；哪天有一邊又漂走，這裡會紅。
    func testFakeAndRealGatewayAgreeOnWriteTokenSemantics() async throws {
        let stub = StubDatabase(server: Self.serverRecord(name: familyName))
        let real = CloudKitFamilyCloudGateway(databaseOverride: stub)

        let fake = FakeFamilyCloudGateway()
        await fake.seedFamilyRecord(name: familyName, fields: [
            "familyCode": .string("ABCDEFGHJK"),
            "dataJSON": .data(Data("server".utf8)),
            "extFuture": .string("kept-by-1.16")
        ])

        let realOutcome = try await Self.tokenSemanticsScript(on: real, name: familyName)
        let fakeOutcome = try await Self.tokenSemanticsScript(on: fake, name: familyName)
        XCTAssertEqual(realOutcome, fakeOutcome, "Fake 與正式實作的 token 語意不一致")
        XCTAssertEqual(realOutcome, TokenSemantics(
            secondReadGetsANewToken: true,
            firstTokenStillWrites: true,
            lostCacheThrowsServerRecordChanged: true,
            lostCacheCarriesTheServerCopy: true,
            retryWithTheCarriedCopyWrites: true
        ))
    }

    struct TokenSemantics: Equatable {
        /// 同一筆讀第二次會拿到新的 token。
        var secondReadGetsANewToken = false
        /// **M1**：被再讀一次之後，第一個 token 照樣寫得進去。
        var firstTokenStillWrites = false
        /// 快取整份被清掉（換 Apple ID）→ serverRecordChanged，不是別的錯。
        var lostCacheThrowsServerRecordChanged = false
        /// 而且帶著伺服器那一版（含可以直接用的新 token）。
        var lostCacheCarriesTheServerCopy = false
        /// 拿它重試就寫得進去＝performSync 的重試迴圈收得掉，行為回到 1.16。
        var retryWithTheCarriedCopyWrites = false
    }

    private static func tokenSemanticsScript(
        on gateway: some FamilyCloudGateway,
        name: String
    ) async throws -> TokenSemantics {
        var result = TokenSemantics()
        let fields: [String: FamilyFieldValue] = ["dataJSON": .data(Data("mine".utf8))]

        let first = try await gateway.fetchFamilyRecord(name: name)
        let second = try await gateway.fetchFamilyRecord(name: name)
        result.secondReadGetsANewToken = first.writeToken != second.writeToken
        result.firstTokenStillWrites =
            (try? await gateway.saveFamilyRecord(base: first, name: name, fields: fields)) != nil

        let stale = try await gateway.fetchFamilyRecord(name: name)
        await gateway.invalidateIdentityCache()
        do {
            _ = try await gateway.saveFamilyRecord(base: stale, name: name, fields: fields)
        } catch let error as FamilyCloudError {
            result.lostCacheThrowsServerRecordChanged = error.code == .serverRecordChanged
            if let carried = error.serverRecord {
                result.lostCacheCarriesTheServerCopy =
                    carried.writeToken != nil && carried.writeToken != stale.writeToken
                result.retryWithTheCarriedCopyWrites =
                    (try? await gateway.saveFamilyRecord(base: carried, name: name, fields: fields)) != nil
            }
        }
        return result
    }

    /// 伺服器上那一筆：四個已知欄位 ＋ 一個這一版不認得的欄位。
    private static func serverRecord(name: String) -> CKRecord {
        let record = CKRecord(recordType: FamilyCloudRecordType.familySync,
                              recordID: CKRecord.ID(recordName: name))
        record["familyCode"] = "ABCDEFGHJK" as NSString
        record["dataJSON"] = Data("server".utf8) as NSData
        record["extFuture"] = "kept-by-1.16" as NSString
        return record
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

// MARK: - 正式 gateway 的假伺服器

/// `CloudKitFamilyCloudGateway` 的單筆讀寫接縫（`FamilyCloudDatabaseOverride`，DEBUG only）。
/// 沒有 iCloud 帳號的模擬器上碰 `CKContainer` 會 trap-assert，正式實作的 CKRecord 快取、
/// token 與條件寫入只能這樣驗。
///
/// `@unchecked Sendable`：`CKRecord` 不是 Sendable，但這裡只有測試那一條執行緒在碰它，
/// 而且每支測試都自己 new 一個。
final class StubDatabase: FamilyCloudDatabaseOverride, @unchecked Sendable {

    /// 伺服器上那一筆原件。每次讀都回**同一個 instance**——真的 CloudKit 會回新的 instance，
    /// 但這裡要驗的正是「gateway 有沒有把讀回來的那一個原件原封不動送回去」，
    /// 用同一個 instance 才能用 `===` 直接斷言（重建的話身分就不一樣了）。
    let server: CKRecord
    /// 設了就讓下一次（以及之後每一次）讀取丟這個錯。
    var fetchError: Error?
    private(set) var fetches = 0
    private(set) var saved: [CKRecord] = []

    init(server: CKRecord) { self.server = server }

    func record(for id: CKRecord.ID) async throws -> CKRecord {
        fetches += 1
        if let fetchError { throw fetchError }
        return server
    }

    func save(_ record: CKRecord) async throws -> CKRecord {
        saved.append(record)
        return record
    }
}
