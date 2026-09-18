import XCTest
import CloudKit
import SwiftData
@testable import KidHabitTracker

/// 1.16 家庭刪除修正（FAMILY_DELETE_1.16_SPEC）的決策表與清除機制：
///
/// 1. 角色推定（R1）、刪除選項（R1／R2）、刪除代碼確認、清除做法（R3）。
/// 2. 刪除標記 v2 的格式（R4）與驗證矩陣（R5）。
/// 3. 加入家庭錯誤對照（R6）與所有新文案三語齊全。
/// 4. DeviceLocalWipe（R3）：arm 只改 UserDefaults、容器建立前刪 store 檔——用真的
///    SwiftData store（含 external storage blob）與 1.15 真機 fixture（含 ANSCK* 鏡射
///    metadata 表）驗證整組檔案消失、重開是空的，並驗刪不掉時旗標保留。
/// 5. 呼叫點結構（SettingsView／OnboardingView／ContentView／容器工廠不易單元測試）：
///    讀原始碼確認兩條加入路徑共用 FamilyJoinFailure、三處都用新的刪除狀態、工廠在讀
///    iCloud 開關之前先刪檔。
///
/// 全部 `cloudKitDatabase: .none`、不碰真 CloudKit；UserDefaults 用獨立 suite。
@MainActor
final class FamilyMembershipTests: XCTestCase {

    nonisolated(unsafe) private var tempDir: URL!
    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName: String!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FamilyMembershipTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "FamilyMembershipTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        // 失敗路徑的測試會把目錄改成唯讀；還原後再刪。
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDir.path)
        try? FileManager.default.removeItem(at: tempDir)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private var primaryURL: URL { tempDir.appendingPathComponent("KidHabitTracker.store") }
    private var travelURL: URL { tempDir.appendingPathComponent("Travel.store") }

    // MARK: - 1. 角色推定（R1）

    func testStoredRoleWinsAndIsNotRewritten() {
        for relation in [AppleIDRelation?.none, .sameAsCreator, .differentFromCreator, .unknown] {
            let creator = FamilyRolePolicy.resolve(stored: .creator, hasPendingJoinPINSetup: true, creatorRelation: relation)
            XCTAssertEqual(creator, .init(role: .creator, roleToPersist: nil), "標記 creator 不因任何推定改變（\(String(describing: relation))）")
            let member = FamilyRolePolicy.resolve(stored: .member, hasPendingJoinPINSetup: false, creatorRelation: relation)
            XCTAssertEqual(member, .init(role: .member, roleToPersist: nil))
        }
    }

    func testLegacyDeviceWithPendingJoinPINSetupIsMember() {
        let resolution = FamilyRolePolicy.resolve(stored: nil, hasPendingJoinPINSetup: true, creatorRelation: nil)
        XCTAssertEqual(resolution, .init(role: .member, roleToPersist: .member))
    }

    func testLegacyDeviceOnDifferentAppleIDThanRecordCreatorIsMember() {
        let resolution = FamilyRolePolicy.resolve(stored: nil, hasPendingJoinPINSetup: false, creatorRelation: .differentFromCreator)
        XCTAssertEqual(resolution, .init(role: .member, roleToPersist: .member))
    }

    func testLegacyDeviceWithoutEvidenceStaysUnknown() {
        // 同 Apple ID 分不出哪一台建立的（事故正是這種）；查不到也一樣。
        for relation in [AppleIDRelation?.none, .sameAsCreator, .unknown] {
            let resolution = FamilyRolePolicy.resolve(stored: nil, hasPendingJoinPINSetup: false, creatorRelation: relation)
            XCTAssertEqual(resolution, .init(role: .unknown, roleToPersist: nil), "\(String(describing: relation))")
        }
    }

    func testRoleStoreRoundTripAndClear() {
        XCTAssertNil(FamilyRoleStore.stored(in: defaults))
        FamilyRoleStore.set(.creator, in: defaults)
        XCTAssertEqual(FamilyRoleStore.stored(in: defaults), .creator)
        XCTAssertEqual(defaults.string(forKey: "familyRole"), "creator", "UserDefaults key 與值是契約（spec R1）")
        FamilyRoleStore.set(.member, in: defaults)
        XCTAssertEqual(defaults.string(forKey: "familyRole"), "member")
        FamilyRoleStore.clear(in: defaults)
        XCTAssertNil(FamilyRoleStore.stored(in: defaults))
        defaults.set("owner", forKey: "familyRole")
        XCTAssertNil(FamilyRoleStore.stored(in: defaults), "不認得的值當作沒有標記（unknown）")
    }

    // MARK: - 刪除選項（R1／R2）

    func testDeletionOptionsPerRole() {
        XCTAssertEqual(FamilyDeletionOptions.forRole(.creator),
                       .init(primary: .deleteWholeFamily, secondary: .clearThisDevice))
        XCTAssertEqual(FamilyDeletionOptions.forRole(.member),
                       .init(primary: .leaveAndClearThisDevice, secondary: nil))
        XCTAssertEqual(FamilyDeletionOptions.forRole(.unknown),
                       .init(primary: .leaveAndClearThisDevice, secondary: .deleteWholeFamily))
    }

    func testMemberHasNoWholeFamilyEntryAnywhere() {
        let member = FamilyDeletionOptions.forRole(.member)
        XCTAssertFalse(member.allowsWholeFamilyDeletion)
        XCTAssertFalse(member.actions.contains(.deleteWholeFamily))
        XCTAssertNil(FamilyDeletionPolicy.markerIssuer(for: .member), "member 連標記發出者都沒有")
        XCTAssertTrue(FamilyDeletionOptions.forRole(.creator).allowsWholeFamilyDeletion)
        XCTAssertTrue(FamilyDeletionOptions.forRole(.unknown).allowsWholeFamilyDeletion, "舊版建立者仍要能依 5.1.1(v) 刪除")
    }

    func testMarkerIssuerPerRole() {
        XCTAssertEqual(FamilyDeletionPolicy.markerIssuer(for: .creator), .creator)
        XCTAssertEqual(FamilyDeletionPolicy.markerIssuer(for: .unknown), .unverified)
    }

    func testDeleteConfirmationRequiresExactFamilyCode() {
        XCTAssertTrue(FamilyDeletionPolicy.confirmationCodeMatches(typed: "4EE7QP", familyCode: "4EE7QP"))
        XCTAssertTrue(FamilyDeletionPolicy.confirmationCodeMatches(typed: " 4ee7qp ", familyCode: "4EE7QP"), "去空白、不分大小寫")
        XCTAssertTrue(FamilyDeletionPolicy.confirmationCodeMatches(typed: "ABCD EFGH23", familyCode: "ABCDEFGH23"))
        XCTAssertFalse(FamilyDeletionPolicy.confirmationCodeMatches(typed: "4EE7Q", familyCode: "4EE7QP"))
        XCTAssertFalse(FamilyDeletionPolicy.confirmationCodeMatches(typed: "4EE7QPX", familyCode: "4EE7QP"))
        XCTAssertFalse(FamilyDeletionPolicy.confirmationCodeMatches(typed: "", familyCode: "4EE7QP"))
        XCTAssertFalse(FamilyDeletionPolicy.confirmationCodeMatches(typed: "", familyCode: ""), "沒有代碼時不能確認")
    }

    // MARK: - Apple ID 關係與清除做法（R3）

    func testAppleIDRelationClassification() {
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: CKCurrentUserDefaultName, currentUserName: nil), .sameAsCreator,
                       "自己建立的記錄 CloudKit 回 __defaultOwner__")
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: "_1095e3d7", currentUserName: "_1095e3d7"), .sameAsCreator)
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: "_1095e3d7", currentUserName: "_abcdef01"), .differentFromCreator)
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: "_1095e3d7", currentUserName: nil), .unknown)
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: nil, currentUserName: "_1095e3d7"), .unknown)
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: "", currentUserName: "_1095e3d7"), .unknown)
    }

    func testClearMethodOnlyImmediateForProvenDifferentAppleID() {
        XCTAssertEqual(FamilyDeletionPolicy.clearMethod(for: .differentFromCreator), .immediate)
        XCTAssertEqual(FamilyDeletionPolicy.clearMethod(for: .sameAsCreator), .afterRelaunch)
        XCTAssertEqual(FamilyDeletionPolicy.clearMethod(for: .unknown), .afterRelaunch, "拿不到就當同 Apple ID")
    }

    func testDeviceClearPlanCopyFollowsMethod() {
        let actions: [FamilyDeletionAction] = [.clearThisDevice, .leaveAndClearThisDevice]
        let relations: [AppleIDRelation] = [.sameAsCreator, .differentFromCreator, .unknown]
        var messages = Set<String>()
        for action in actions {
            for relation in relations {
                let plan = DeviceClearPlan(action: action, relation: relation)
                XCTAssertEqual(plan.method, FamilyDeletionPolicy.clearMethod(for: relation))
                XCTAssertFalse(plan.title.isEmpty)
                XCTAssertFalse(plan.message.isEmpty)
                XCTAssertNotEqual(plan.confirmButtonTitle,
                                  DeviceClearPlan(action: action, relation: relation == .differentFromCreator ? .unknown : .differentFromCreator).confirmButtonTitle,
                                  "立即清除與重新開啟清除的按鈕要說清楚不同")
                messages.insert(plan.message)
            }
        }
        // creator：立即／重新開啟 2 種；member：立即／同 Apple ID／無法確認 3 種。
        XCTAssertEqual(messages.count, 5)
        let creatorPlan = DeviceClearPlan(action: .clearThisDevice, relation: .sameAsCreator)
        let memberPlan = DeviceClearPlan(action: .leaveAndClearThisDevice, relation: .sameAsCreator)
        let warning = String(localized: "清除後這台就不再是建立家庭的裝置，之後無法從這台刪除整個家庭。")
        XCTAssertTrue(creatorPlan.message.hasSuffix(warning), "creator 只清這台要提醒之後無法刪除整個家庭")
        XCTAssertFalse(memberPlan.message.contains(warning))
    }

    // MARK: - 2. 刪除標記 v2（R4）

    func testMarkerEncodesTheAgreedJSONShape() throws {
        let issuedAt = Date(timeIntervalSince1970: 1_789_837_448) // 2026-09-19 17:04:08 UTC
        let data = FamilyDeletionMarker(issuer: .creator, deviceId: "DEVICE-1", issuedAt: issuedAt).encoded()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["v", "issuer", "deviceId", "issuedAt"])
        XCTAssertEqual(object["v"] as? Int, 2)
        XCTAssertEqual(object["issuer"] as? String, "creator")
        XCTAssertEqual(object["deviceId"] as? String, "DEVICE-1")
        XCTAssertEqual(object["issuedAt"] as? String, "2026-09-19T17:04:08Z")
        let decoded = try XCTUnwrap(FamilyDeletionMarker.decode(data))
        XCTAssertTrue(decoded.isCreatorIssued)
        XCTAssertEqual(decoded.deviceId, "DEVICE-1")
        XCTAssertEqual(decoded.issuedAt, issuedAt)
    }

    func testUnverifiedMarkerIsNotCreatorIssued() throws {
        let data = FamilyDeletionMarker(issuer: .unverified, deviceId: "D").encoded()
        let decoded = try XCTUnwrap(FamilyDeletionMarker.decode(data))
        XCTAssertFalse(decoded.isCreatorIssued)
    }

    func testLegacyOrForeignPayloadsDecodeAsLegacy() {
        XCTAssertNil(FamilyDeletionMarker.decode(nil), "1.13–1.16.0 (1) 的標記沒有 dataJSON")
        XCTAssertNil(FamilyDeletionMarker.decode(Data()))
        XCTAssertNil(FamilyDeletionMarker.decode(Data("not json".utf8)))
        XCTAssertNil(FamilyDeletionMarker.decode(Data(#"{"version":4,"familyName":"x"}"#.utf8)), "快照格式不是標記")
        XCTAssertNil(FamilyDeletionMarker.decode(Data(#"{"v":1,"issuer":"creator","deviceId":"D","issuedAt":"2026-09-19T17:04:08Z"}"#.utf8)),
                     "v < 2 不算")
        let future = FamilyDeletionMarker.decode(Data(#"{"v":3,"issuer":"admin","deviceId":"D","issuedAt":"2026-09-19T17:04:08Z"}"#.utf8))
        XCTAssertNotNil(future, "較新版本的標記仍解得出來")
        XCTAssertEqual(future?.isCreatorIssued, false, "不認得的 issuer 不當 creator")
    }

    // MARK: - 標記驗證矩陣（R5）

    private func creatorMarker() -> FamilyDeletionMarker { FamilyDeletionMarker(issuer: .creator, deviceId: "C") }
    private func unverifiedMarker() -> FamilyDeletionMarker { FamilyDeletionMarker(issuer: .unverified, deviceId: "U") }

    func testNoTombstoneMeansNotDeleted() {
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: .missing, familyRecord: nil), .none)
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: .missing, familyRecord: .missing), .none)
    }

    func testNetworkErrorsAreFailSafe() {
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: .failed, familyRecord: nil), .checkFailed)
        let found = TombstoneLookup.found(marker: creatorMarker(), creatorName: CKCurrentUserDefaultName)
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: found, familyRecord: .failed), .checkFailed)
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: found, familyRecord: nil), .checkFailed)
        XCTAssertFalse(RemoteDeletionStatus.checkFailed.isDeleted)
    }

    func testCreatorMarkerWithFamilyRecordGoneIsDeleted() {
        let found = TombstoneLookup.found(marker: creatorMarker(), creatorName: "_creator")
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: found, familyRecord: .missing), .deletedByCreator)
        XCTAssertTrue(RemoteDeletionStatus.deletedByCreator.isDeleted)
    }

    func testCreatorMarkerFromSameAppleIDAsFamilyRecordIsDeleted() {
        // R4 的寫標記→刪資料記錄之間，或回滾失敗時：兩筆出自同一個 Apple ID 才採信。
        let found = TombstoneLookup.found(marker: creatorMarker(), creatorName: "_creator")
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: found, familyRecord: .found(creatorName: "_creator")), .deletedByCreator)
        let own = TombstoneLookup.found(marker: creatorMarker(), creatorName: CKCurrentUserDefaultName)
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: own, familyRecord: .found(creatorName: CKCurrentUserDefaultName)), .deletedByCreator)
    }

    func testCreatorMarkerFromAnotherAppleIDIsIgnoredWhileFamilyRecordExists() {
        let forged = TombstoneLookup.found(marker: creatorMarker(), creatorName: "_joiner")
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: forged, familyRecord: .found(creatorName: "_creator")), .ignoredUnverified)
        let unknownCreator = TombstoneLookup.found(marker: creatorMarker(), creatorName: nil)
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: unknownCreator, familyRecord: .found(creatorName: nil)), .ignoredUnverified,
                       "對不上就不採信")
        XCTAssertFalse(RemoteDeletionStatus.ignoredUnverified.isDeleted)
    }

    func testIncidentLegacyTombstoneIsIgnoredWhileFamilyRecordExists() {
        // 2026-09-19 事故：第二支手機（1.16.0 (1)，舊寫法沒有 dataJSON）寫了標記，
        // 刪 family-4EE7QP 失敗、資料記錄完整留存。
        let legacy = TombstoneLookup.found(marker: nil, creatorName: "_1095e3d7")
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: legacy, familyRecord: .found(creatorName: "_1095e3d7")), .ignoredLegacy)
        XCTAssertFalse(RemoteDeletionStatus.ignoredLegacy.isDeleted)
    }

    func testLegacyTombstoneWithFamilyRecordGoneIsDeleted() {
        // 只有建立者的 Apple ID 刪得掉資料記錄：1.13 建立者刪家庭仍要生效。
        let legacy = TombstoneLookup.found(marker: nil, creatorName: "_x")
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: legacy, familyRecord: .missing), .deletedLegacy)
        XCTAssertTrue(RemoteDeletionStatus.deletedLegacy.isDeleted)
    }

    func testUnverifiedMarkerFollowsLegacyRule() {
        let unverified = TombstoneLookup.found(marker: unverifiedMarker(), creatorName: "_x")
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: unverified, familyRecord: .missing), .deletedLegacy)
        XCTAssertEqual(RemoteDeletionStatus.classify(tombstone: unverified, familyRecord: .found(creatorName: "_x")), .ignoredUnverified,
                       "unknown 角色寫的標記：資料記錄還在就不採信，即使同一個 Apple ID")
    }

    func testOnlyTwoStatusesTriggerAWipe() {
        let all: [RemoteDeletionStatus] = [.none, .checkFailed, .deletedByCreator, .deletedLegacy, .ignoredLegacy, .ignoredUnverified]
        XCTAssertEqual(all.filter(\.isDeleted), [.deletedByCreator, .deletedLegacy])
    }

    // MARK: - 3. 加入家庭錯誤對照（R6）

    func testJoinFailureClassification() {
        XCTAssertEqual(FamilyJoinFailure(FamilySyncError.familyDeleted), .familyDeleted)
        XCTAssertEqual(FamilyJoinFailure(CloudKitSyncService.SyncError.familyDeleted), .familyDeleted, "舊的巢狀名稱仍指向同一個型別")
        XCTAssertEqual(FamilyJoinFailure(FamilySyncError.needsUpgrade), .needsUpgrade)
        XCTAssertEqual(FamilyJoinFailure(FamilySyncError.invalidData), .unreadable)
        XCTAssertEqual(FamilyJoinFailure(CKError(.unknownItem)), .notFound)
        XCTAssertEqual(FamilyJoinFailure(CKError(.serverRejectedRequest)), .serviceNotReady)
        XCTAssertEqual(FamilyJoinFailure(CKError(.notAuthenticated)), .notSignedIn)
        for code: CKError.Code in [.networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy, .internalError] {
            XCTAssertEqual(FamilyJoinFailure(CKError(code)), .connection, "\(code.rawValue)")
        }
        XCTAssertEqual(FamilyJoinFailure(URLError(.notConnectedToInternet)), .connection)
        XCTAssertEqual(FamilyJoinFailure(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x"))), .unreadable)
        let partialNotFound = CKError(.partialFailure, userInfo: [
            CKPartialErrorsByItemIDKey: [CKRecord.ID(recordName: "family-X"): CKError(.unknownItem)],
        ])
        XCTAssertEqual(FamilyJoinFailure(partialNotFound), .notFound)
    }

    func testOnlyUnknownItemSaysNotFound() {
        let notFound = FamilyJoinFailure.notFound.message
        for failure in FamilyJoinFailure.allCases where failure != .notFound {
            XCTAssertNotEqual(failure.message, notFound, "\(failure) 不能再顯示「找不到此家庭代碼」")
        }
        XCTAssertEqual(Set(FamilyJoinFailure.allCases.map(\.message)).count, FamilyJoinFailure.allCases.count)
    }

    // MARK: - 三語文案

    private static let languages = ["zh-Hant", "en", "ja"]

    private func localizationTables() throws -> [String: [String: String]] {
        var tables: [String: [String: String]] = [:]
        for lang in Self.languages {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj missing")
            let bundle = try XCTUnwrap(Bundle(path: path))
            let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings"))
            tables[lang] = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
        }
        return tables
    }

    /// 執行期字串（任一語言）→ catalog key，再驗三語都有非空值。
    private func assertLocalized(_ runtime: String, in tables: [String: [String: String]],
                                 file: StaticString = #filePath, line: UInt = #line) {
        var matchedKey: String?
        outer: for lang in Self.languages {
            for (key, value) in tables[lang] ?? [:] where value == runtime {
                matchedKey = key
                break outer
            }
        }
        guard let key = matchedKey else {
            XCTFail("「\(runtime)」不在任何一語的 Localizable.strings", file: file, line: line)
            return
        }
        for lang in Self.languages {
            XCTAssertFalse((tables[lang]?[key] ?? "").isEmpty, "key「\(key)」缺 \(lang)", file: file, line: line)
        }
    }

    func testAllNewCopyExistsInThreeLanguages() throws {
        let tables = try localizationTables()
        var strings: [String] = FamilyJoinFailure.allCases.map(\.message)
        for action in [FamilyDeletionAction.clearThisDevice, .leaveAndClearThisDevice] {
            for relation in [AppleIDRelation.sameAsCreator, .differentFromCreator, .unknown] {
                let plan = DeviceClearPlan(action: action, relation: relation)
                strings += [plan.title, plan.confirmButtonTitle]
                strings += plan.message.components(separatedBy: "\n\n")
            }
        }
        for action in [FamilyDeletionAction.deleteWholeFamily, .clearThisDevice, .leaveAndClearThisDevice] {
            for role in [EffectiveFamilyRole.creator, .member, .unknown] {
                strings.append(SettingsView.deletionTitle(for: action, role: role))
            }
            strings.append(SettingsView.deletionSubtitle(for: action))
            strings.append(SettingsView.pinPrompt(for: action))
        }
        for role in [EffectiveFamilyRole.creator, .member, .unknown] {
            strings.append(SettingsView.deletionFooter(for: role))
        }
        for text in Set(strings) {
            assertLocalized(text, in: tables)
        }
    }

    func testSettingsCopyDistinguishesTheActions() {
        let titles = [
            SettingsView.deletionTitle(for: .deleteWholeFamily, role: .creator),
            SettingsView.deletionTitle(for: .deleteWholeFamily, role: .unknown),
            SettingsView.deletionTitle(for: .clearThisDevice, role: .creator),
            SettingsView.deletionTitle(for: .leaveAndClearThisDevice, role: .member),
        ]
        XCTAssertEqual(Set(titles).count, titles.count)
        let footers = [EffectiveFamilyRole.creator, .member, .unknown].map(SettingsView.deletionFooter(for:))
        XCTAssertEqual(Set(footers).count, 3)
        XCTAssertNotEqual(SettingsView.pinPrompt(for: .deleteWholeFamily), SettingsView.pinPrompt(for: .leaveAndClearThisDevice))
    }

    // MARK: - 4. DeviceLocalWipe（R3）

    func testArmOnlyTouchesUserDefaults() {
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        defaults.set("4EE7QP", forKey: "familyCode")
        FamilyRoleStore.set(.member, in: defaults)
        defaults.set(true, forKey: FamilyRoleStore.needsPINSetupAfterJoinKey)
        defaults.set("old error", forKey: DeviceLocalWipe.lastErrorKey)

        DeviceLocalWipe.arm(in: defaults)

        XCTAssertEqual(defaults.object(forKey: TravelShareSettings.iCloudSyncKey) as? Bool, false,
                       "容器工廠讀這個 key 決定 .automatic／.none")
        XCTAssertTrue(DeviceLocalWipe.isPending(in: defaults))
        XCTAssertTrue(defaults.bool(forKey: DeviceLocalWipe.iCloudOffNoticeKey))
        XCTAssertNil(defaults.string(forKey: "familyCode"), "清代碼：在跑的同步不會再上傳")
        XCTAssertNil(FamilyRoleStore.stored(in: defaults))
        XCTAssertNil(defaults.object(forKey: FamilyRoleStore.needsPINSetupAfterJoinKey))
        XCTAssertNil(DeviceLocalWipe.lastError(in: defaults))
    }

    func testPendingWipeAlsoClearsFamilyIdentityEvenIfArmWasPartial() throws {
        // 只有旗標（例如 arm 途中被殺、其他 key 沒落盤）：刪檔時仍要關同步、清代碼與角色，
        // 否則清完回到 Onboarding 還帶著舊代碼，新家庭會同步進舊家庭的雲端記錄。
        defaults.set(true, forKey: DeviceLocalWipe.pendingKey)
        defaults.set("4EE7QP", forKey: "familyCode")
        FamilyRoleStore.set(.member, in: defaults)
        defaults.set(true, forKey: FamilyRoleStore.needsPINSetupAfterJoinKey)
        _ = DeviceLocalWipe.performIfPending(primaryURL: primaryURL, travelURL: travelURL, defaults: defaults)
        XCTAssertEqual(defaults.object(forKey: TravelShareSettings.iCloudSyncKey) as? Bool, false)
        XCTAssertNil(defaults.string(forKey: "familyCode"))
        XCTAssertNil(FamilyRoleStore.stored(in: defaults))
        XCTAssertNil(defaults.object(forKey: FamilyRoleStore.needsPINSetupAfterJoinKey))
        XCTAssertFalse(DeviceLocalWipe.isPending(in: defaults))
    }

    func testNotPendingIsANoOp() throws {
        try makeStoreWithFamily()
        XCTAssertEqual(DeviceLocalWipe.performIfPending(primaryURL: primaryURL, travelURL: travelURL, defaults: defaults), .notPending)
        XCTAssertTrue(FileManager.default.fileExists(atPath: primaryURL.path))
        XCTAssertEqual(try familyCount(), 1)
    }

    func testStoreArtifactNames() {
        let names = DeviceLocalWipe.storeArtifacts(for: primaryURL).map(\.lastPathComponent)
        XCTAssertEqual(names, ["KidHabitTracker.store-wal", "KidHabitTracker.store-shm", "KidHabitTracker.store", ".KidHabitTracker_SUPPORT"])
        XCTAssertEqual(DeviceLocalWipe.storeArtifacts(for: travelURL).last?.lastPathComponent, ".Travel_SUPPORT")
        XCTAssertTrue(DeviceLocalWipe.storeArtifacts(for: primaryURL).allSatisfy { $0.deletingLastPathComponent() == tempDir })
    }

    func testWipeRemovesEveryStoreFileBeforeTheContainerOpens() throws {
        try makeStoreWithFamily(externalBlob: true)
        let support = tempDir.appendingPathComponent(".KidHabitTracker_SUPPORT")
        XCTAssertTrue(FileManager.default.fileExists(atPath: support.path), "頭像走 external storage，blob 在 _SUPPORT 資料夾")
        XCTAssertTrue(FileManager.default.fileExists(atPath: travelURL.path))
        let ckAssets = DeviceLocalWipe.mirrorAssetDirectory(besidePrimary: primaryURL)
        try FileManager.default.createDirectory(at: ckAssets, withIntermediateDirectories: true)
        try Data("asset".utf8).write(to: ckAssets.appendingPathComponent("tmp.asset"))

        DeviceLocalWipe.arm(in: defaults)
        let outcome = DeviceLocalWipe.performIfPending(primaryURL: primaryURL, travelURL: travelURL, defaults: defaults)

        guard case .wiped(let removed) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertGreaterThanOrEqual(removed, 4)
        for url in DeviceLocalWipe.storeArtifacts(for: primaryURL) + DeviceLocalWipe.storeArtifacts(for: travelURL) + [ckAssets] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent) 應已刪除")
        }
        XCTAssertFalse(DeviceLocalWipe.isPending(in: defaults))
        XCTAssertEqual(defaults.object(forKey: TravelShareSettings.iCloudSyncKey) as? Bool, false, "重開仍是 .none")
        // 工廠接著在同一路徑開容器：全新的空 store。
        XCTAssertEqual(try familyCount(), 0)
        XCTAssertEqual(try tripCount(), 0)
    }

    func testWipeRemovesRealMirroredStoreFixtureIncludingCloudKitMetadata() throws {
        // 1.15.0 (2) 以 .automatic 建的真 store（含 18 張 ANSCK* 鏡射 metadata 表），與
        // TestFlight 實機主 store 同一種版圖。
        let bundle = Bundle(for: FamilyMembershipTests.self)
        let fixture = try XCTUnwrap(bundle.url(forResource: "KidHabitTracker-1.15", withExtension: "store"))
        try FileManager.default.copyItem(at: fixture, to: primaryURL)
        XCTAssertTrue(try SQLiteTestInspector.tableNames(in: primaryURL).contains("ANSCKRECORDMETADATA"))
        XCTAssertTrue(try SQLiteTestInspector.tableNames(in: primaryURL).contains("ATRANSACTION"),
                      "persistent history 表就在 store 檔裡，檔案刪了它就沒了")

        DeviceLocalWipe.arm(in: defaults)
        guard case .wiped = DeviceLocalWipe.performIfPending(primaryURL: primaryURL, travelURL: travelURL, defaults: defaults) else {
            return XCTFail("fixture 應刪得掉")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: primaryURL.path))
        XCTAssertEqual(try familyCount(), 0, "重開是空的：沒有舊家庭、沒有鏡射 metadata")
        XCTAssertFalse(try SQLiteTestInspector.tableNames(in: primaryURL).contains("ANSCKRECORDMETADATA"),
                       ".none 開的新 store 沒有鏡射 metadata 表")
    }

    func testWipeFailureKeepsThePendingFlagForNextLaunch() throws {
        try makeStoreWithFamily()
        DeviceLocalWipe.arm(in: defaults)
        // 目錄唯讀＝裡面的檔案刪不掉（unlink 需要目錄寫入權限）。
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tempDir.path)
        let outcome = DeviceLocalWipe.performIfPending(primaryURL: primaryURL, travelURL: travelURL, defaults: defaults)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDir.path)

        guard case .failed(let message) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(message.isEmpty)
        XCTAssertTrue(DeviceLocalWipe.isPending(in: defaults), "下次啟動再試，畫面停在「請重新開啟」")
        XCTAssertEqual(DeviceLocalWipe.lastError(in: defaults), message)
        XCTAssertEqual(defaults.object(forKey: TravelShareSettings.iCloudSyncKey) as? Bool, false,
                       "刪不掉時舊檔以 .none 開，鏡射仍不會匯出任何東西")
        // 下一次成功後清掉錯誤與旗標。
        guard case .wiped = DeviceLocalWipe.performIfPending(primaryURL: primaryURL, travelURL: travelURL, defaults: defaults) else {
            return XCTFail("權限恢復後應刪得掉")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: primaryURL.path))
        XCTAssertNil(DeviceLocalWipe.lastError(in: defaults))
        XCTAssertFalse(DeviceLocalWipe.isPending(in: defaults))
    }

    func testProductionFactoryDeletesTheFilesItOpens() {
        // 工廠用 .none 版 configuration 算刪檔路徑；它必須和真正開 .automatic 的那個一樣。
        let none = ModelStoreLayout.primaryConfiguration(cloudKitDatabase: .none).url
        let automatic = ModelStoreLayout.primaryConfiguration(cloudKitDatabase: .automatic).url
        XCTAssertEqual(none, automatic)
        XCTAssertEqual(none.lastPathComponent, "KidHabitTracker.store")
        let travel = ModelStoreLayout.travelConfiguration().url
        XCTAssertEqual(travel.lastPathComponent, "Travel.store")
        XCTAssertEqual(travel.deletingLastPathComponent(), none.deletingLastPathComponent())
        XCTAssertFalse(DeviceLocalWipe.isEnabledForThisProcess, "測試進程不在啟動時刪正式 store")
    }

    // MARK: - 5. 呼叫點結構（View 不易單元測試的部分）

    private func source(_ relativePath: String) throws -> String {
        // 模擬器進程讀得到主機檔案系統；在沒有原始碼的環境就略過。
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent(relativePath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    func testBothJoinPathsShareTheSameErrorMapping() throws {
        let onboarding = try source("KidHabitTracker/Views/Launch/ProfilePickerView.swift")
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertTrue(onboarding.contains("joinError   = FamilyJoinFailure(error).message"))
        XCTAssertTrue(settings.contains("joinErrorAlert = FamilyJoinFailure(error).message"))
        XCTAssertFalse(settings.contains("找不到代碼「"), "SettingsView 不再有自己的「找不到」文案")
        XCTAssertTrue(onboarding.contains("FamilyRoleStore.set(.creator)"), "建立新家庭設 creator")
        XCTAssertTrue(onboarding.contains("FamilyRoleStore.set(.member)"), "onboarding 加入設 member")
        XCTAssertTrue(settings.contains("FamilyRoleStore.set(.member)"), "設定頁加入設 member")
    }

    func testEveryRemoteDeletionCheckUsesTheVerifiedStatus() throws {
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        XCTAssertFalse(app.contains("isRemotelyDeleted("))
        XCTAssertFalse(sync.contains("isRemotelyDeleted(code"))
        XCTAssertEqual(app.components(separatedBy: "remoteDeletionStatus(code: code).isDeleted").count - 1, 2, "冷啟動＋回前景")
        XCTAssertEqual(sync.components(separatedBy: "remoteDeletionStatus(code: code).isDeleted").count - 1, 1, "加入家庭")
        XCTAssertTrue(sync.contains("let deletionStatus = await remoteDeletionStatus(code: code)\n        if deletionStatus.isDeleted { return false }"),
                      "同步閘門")
        XCTAssertTrue(sync.contains("guard deletionStatus == .none else { return false }"),
                      "有標記時資料記錄不見不能建新記錄（不讓家庭以這台的 Apple ID 復活）")
    }

    func testFactoryWipesBeforeReadingTheICloudSwitch() throws {
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        let wipe = try XCTUnwrap(app.range(of: "DeviceLocalWipe.performIfPending("))
        let readSwitch = try XCTUnwrap(app.range(of: "let iCloudEnabled = UserDefaults.standard.object(forKey: \"iCloudSyncEnabled\")"))
        let legacyProbe = try XCTUnwrap(app.range(of: "LegacyTravelMigration.noteLegacyRowsAtLaunch("))
        let firstContainer = try XCTUnwrap(app.range(of: "try ModelContainer(for: schema"))
        XCTAssertLessThan(wipe.lowerBound, readSwitch.lowerBound)
        XCTAssertLessThan(wipe.lowerBound, legacyProbe.lowerBound)
        XCTAssertLessThan(wipe.lowerBound, firstContainer.lowerBound)
    }

    func testLeavePathsNeverWriteATombstone() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        func body(of function: String) throws -> String {
            let start = try XCTUnwrap(settings.range(of: "private func \(function)("), function)
            let rest = settings[start.upperBound...]
            let end = rest.range(of: "\n    private func ") ?? rest.range(of: "\n    }\n")!
            return String(rest[..<end.lowerBound])
        }
        for function in ["clearThisDeviceImmediately", "armDeferredDeviceWipe", "performDeviceClear", "deleteLocalData"] {
            let text = try body(of: function)
            XCTAssertFalse(text.contains("markRemoteAsDeleted"), "\(function) 不寫刪除標記")
            XCTAssertFalse(text.contains("wipeSharedZoneIfOwner"), "\(function) 不刪旅行共享 zone")
        }
        let deferred = try body(of: "armDeferredDeviceWipe")
        XCTAssertFalse(deferred.contains("modelContext.delete"), "同 Apple ID：這次 process 不刪任何一列")
        XCTAssertFalse(deferred.contains("wipePrivateZone"), "同 Apple ID：私有 zone 是建立者也在用的")
        XCTAssertFalse(deferred.contains("deleteLocalData"))
    }

    // MARK: - helpers

    private func makeContainer() throws -> ModelContainer {
        try ModelStoreLayout.makeContainer(
            primary: ModelStoreLayout.primaryConfiguration(url: primaryURL),
            travel: ModelStoreLayout.travelConfiguration(url: travelURL)
        )
    }

    private func makeStoreWithFamily(externalBlob: Bool = false) throws {
        let container = try makeContainer()
        try withExtendedLifetime(container) {
            let context = container.mainContext
            let family = Family(name: "測試家庭", parentPIN: "0000")
            context.insert(family)
            let child = UserProfile(family: family, name: "阿倢", role: .child, avatarName: "face.smiling")
            if externalBlob {
                // 超過 external storage 門檻（約 100 KB），確定落在 .KidHabitTracker_SUPPORT。
                child.avatarImageData = Data(repeating: 0xAB, count: 512 * 1024)
            }
            context.insert(child)
            context.insert(TravelTrip(
                familyId: family.id, title: "沖繩", startDate: Date(), endDate: Date(), participantIds: [child.id]
            ))
            try context.save()
        }
    }

    /// 容器要留在區域變數裡：ModelContext 不持有容器，暫時物件一釋放就崩。
    private func familyCount() throws -> Int {
        let container = try makeContainer()
        return try withExtendedLifetime(container) {
            try container.mainContext.fetchCount(FetchDescriptor<Family>())
        }
    }

    private func tripCount() throws -> Int {
        let container = try makeContainer()
        return try withExtendedLifetime(container) {
            try container.mainContext.fetchCount(FetchDescriptor<TravelTrip>())
        }
    }
}
