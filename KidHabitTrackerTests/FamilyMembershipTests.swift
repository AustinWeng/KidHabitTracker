import XCTest
import CloudKit
import SwiftData
@testable import KidHabitTracker

/// 1.16 家庭刪除修正（FAMILY_DELETE_1.16_SPEC）的決策表與清除機制：
///
/// 1. 角色推定（R1）、刪除選項（R1／R2）、刪除代碼確認、互不相干家庭的擋法、清除說明（R3）。
/// 2. 刪除標記 v2 的格式（R4）、驗證矩陣（R5）、建立者對別台刪除的反應、刪除整個家庭的
///    進行中紀錄與未完成選項（R7）。
/// 3. 加入家庭錯誤對照（R6）與所有新文案三語齊全。
/// 4. DeviceLocalWipe（R3）：arm 只改 UserDefaults、容器建立前刪 store 檔——用真的
///    SwiftData store（含 external storage blob）與 1.15 真機 fixture（含 ANSCK* 鏡射
///    metadata 表）驗證整組檔案消失、重開是空的，並驗刪不掉時旗標保留。
/// 5. 呼叫點結構（SettingsView／OnboardingView／ContentView／容器工廠不易單元測試）：
///    讀原始碼確認兩條加入路徑共用 FamilyJoinFailure、刪除狀態的呼叫點、工廠在讀
///    iCloud 開關之前先刪檔、離開路徑不在這次 process 刪任何一列。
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

    func testDifferentAppleIDMakesAMemberForThisSessionOnly() {
        // 審查 DS-8：Apple ID 會變（登出換帳號）。寫回的話，切回建立者的帳號後就永遠
        // 失去刪除入口——只在這次畫面當 member。
        let resolution = FamilyRolePolicy.resolve(stored: nil, hasPendingJoinPINSetup: false, creatorRelation: .differentFromCreator)
        XCTAssertEqual(resolution, .init(role: .member, roleToPersist: nil))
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

    // MARK: - 互不相干的家庭（審查 DS-7）

    func testCopiesOfTheSameFamilyAreNotUnrelated() {
        let child = UUID(), parentA = UUID(), parentB = UUID()
        // 同 Apple ID 用代碼加入：F2 新建後合併快照，孩子 id 沿用 → 同一組。
        XCTAssertFalse(FamilyDeletionPolicy.hasUnrelatedFamilies(memberIDsPerFamily: [[child, parentA], [child, parentB]]))
        XCTAssertFalse(FamilyDeletionPolicy.hasUnrelatedFamilies(memberIDsPerFamily: [[child, parentA]]))
        XCTAssertFalse(FamilyDeletionPolicy.hasUnrelatedFamilies(memberIDsPerFamily: []))
        XCTAssertFalse(FamilyDeletionPolicy.hasUnrelatedFamilies(memberIDsPerFamily: [[child], []]), "沒有成員的空家庭不算")
    }

    func testIndependentFamiliesAreUnrelated() {
        // 離開後自己建新家庭、又打開 iCloud 同步匯入建立者的家庭。
        XCTAssertTrue(FamilyDeletionPolicy.hasUnrelatedFamilies(memberIDsPerFamily: [[UUID(), UUID()], [UUID()]]))
    }

    func testSharedMembersChainIntoOneGroup() {
        let a = UUID(), b = UUID(), c = UUID()
        // A∩B、B∩C 有交集、A∩C 沒有：仍是同一個家庭的三份。
        XCTAssertFalse(FamilyDeletionPolicy.hasUnrelatedFamilies(memberIDsPerFamily: [[a], [c], [a, b], [b, c]]))
        XCTAssertTrue(FamilyDeletionPolicy.hasUnrelatedFamilies(memberIDsPerFamily: [[a], [c], [a, b]]))
    }

    // MARK: - Apple ID 關係與清除說明（R3）

    func testAppleIDRelationClassification() {
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: CKCurrentUserDefaultName, currentUserName: nil), .sameAsCreator,
                       "自己建立的記錄 CloudKit 回 __defaultOwner__")
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: "_1095e3d7", currentUserName: "_1095e3d7"), .sameAsCreator)
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: "_1095e3d7", currentUserName: "_abcdef01"), .differentFromCreator)
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: "_1095e3d7", currentUserName: nil), .unknown)
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: nil, currentUserName: "_1095e3d7"), .unknown)
        XCTAssertEqual(AppleIDRelation.classify(recordCreatorName: "", currentUserName: "_1095e3d7"), .unknown)
    }

    private static let allClearPlans: [DeviceClearPlan] = {
        var plans: [DeviceClearPlan] = []
        for action in [FamilyDeletionAction.clearThisDevice, .leaveAndClearThisDevice] {
            for relation in [AppleIDRelation.sameAsCreator, .differentFromCreator, .unknown] {
                plans.append(DeviceClearPlan(action: action, relation: relation))
            }
        }
        return plans
    }()

    func testEveryDeviceClearPlanTurnsOffSyncAndRelaunches() {
        // 審查 DS-1：不同 Apple ID 也不能在這次 process 裡刪——鏡射會傳到這位家長自己的
        // 其他裝置（例如用同一個 Apple ID 的孩子 iPad）。
        let button = String(localized: "關閉同步並清除")
        for plan in Self.allClearPlans {
            XCTAssertEqual(plan.confirmButtonTitle, button, plan.id)
            XCTAssertFalse(plan.title.isEmpty)
            XCTAssertTrue(plan.message.contains("iCloud"), plan.id)
        }
    }

    func testDeviceClearPlanCopyPerRelation() {
        var messages = Set<String>()
        for plan in Self.allClearPlans { messages.insert(plan.message) }
        // creator 只清這台：一種（不論關係）；離開：同 Apple ID／不同／無法確認三種。
        XCTAssertEqual(messages.count, 4)
        let creatorWarning = String(localized: "清除後這台就不再是建立家庭的裝置，之後無法從這台刪除整個家庭。")
        for relation in [AppleIDRelation.sameAsCreator, .differentFromCreator, .unknown] {
            XCTAssertEqual(DeviceClearPlan(action: .clearThisDevice, relation: relation).paragraphs.last, creatorWarning,
                           "creator 只清這台要提醒之後無法刪除整個家庭")
            XCTAssertFalse(DeviceClearPlan(action: .leaveAndClearThisDevice, relation: relation).message.contains(creatorWarning))
        }
    }

    /// 1.17.1 第二輪（M13）：這台有 §6 啟用前的備份時，清除確認頁最後多一段「也會一起刪除」；沒有就不寫。
    func testDeviceClearPlanSaysTheBackupsAreDeletedToo() {
        for plan in Self.allClearPlans {
            XCTAssertFalse(plan.message.contains(DeviceClearPlan.backupParagraph), plan.id)
            var withBackups = plan
            withBackups.deletesPreActivationBackups = true
            XCTAssertEqual(withBackups.paragraphs.last, DeviceClearPlan.backupParagraph, plan.id)
            XCTAssertEqual(withBackups.paragraphs.count, plan.paragraphs.count + 1)
        }
    }

    /// 1.17.1 第二輪（M13）：「只清除這台」重新開啟後的刪檔也刪啟用前備份的整個資料夾。
    func testWipeAlsoRemovesThePreActivationBackups() throws {
        try makeStoreWithFamily()
        let backups = tempDir.appendingPathComponent("PreActivationBackup", isDirectory: true)
        _ = try PreActivationBackup.write(Data("{}".utf8), code: "4EE7QP", in: backups)
        DeviceLocalWipe.arm(in: defaults)
        guard case .wiped = DeviceLocalWipe.performIfPending(primaryURL: primaryURL, travelURL: travelURL,
                                                              preActivationBackupDirectory: backups,
                                                              defaults: defaults) else {
            return XCTFail("應刪得掉")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: backups.path))
        let app = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("KidHabitTracker/App/KidHabitTrackerApp.swift"),
                             encoding: .utf8)
        XCTAssertTrue(app.contains("preActivationBackupDirectory: PreActivationBackup.defaultDirectory()"),
                      "容器工廠的正式呼叫點要帶備份資料夾")
    }

    func testDifferentAppleIDCopyNoLongerPromisesOtherDevicesAreUntouchedByAnICloudWipe() {
        // 審查 DS-1／UX：舊文案寫「這個 Apple ID 在 iCloud 裡的本 App 資料也會一併刪除……其他
        // 家長與孩子的裝置都不受影響」，實際會清掉同 Apple ID 的其他裝置。
        let other = DeviceClearPlan(action: .leaveAndClearThisDevice, relation: .differentFromCreator)
        XCTAssertEqual(other.paragraphs.count, 2)
        XCTAssertEqual(other.paragraphs[1],
                       String(localized: "這個 Apple ID 在 iCloud 裡的本 App 資料會保留。如果用這個 Apple ID 的裝置都不再使用點點任務，可以到 iOS「設定」>［你的名字］> iCloud >「管理帳號儲存空間」> 點點任務刪除。"))
        let unknown = DeviceClearPlan(action: .leaveAndClearThisDevice, relation: .unknown)
        XCTAssertEqual(unknown.paragraphs.last, String(localized: "這個 Apple ID 在 iCloud 裡的本 App 資料會保留。"),
                       "無法確認時也說清楚 iCloud 裡的資料沒刪（但不教刪——可能是建立者也在用的）")
        let same = DeviceClearPlan(action: .leaveAndClearThisDevice, relation: .sameAsCreator)
        XCTAssertFalse(same.message.contains(String(localized: "這個 Apple ID 在 iCloud 裡的本 App 資料會保留。")),
                       "同 Apple ID 不提 iCloud 刪除方式：那是建立者的資料")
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

    // MARK: - 標記驗證矩陣（R5 → WP1：以釘住的建立者 Apple ID 判斷）

    private let creatorID = "_1095e3d7creator"
    private let memberID = "_abcdef01member"

    private func creatorMarker() -> FamilyDeletionMarker { FamilyDeletionMarker(issuer: .creator, deviceId: "C") }

    private func classify(_ tombstone: TombstoneLookup, _ record: FamilyRecordLookup?, pinned: String?) -> RemoteDeletionStatus {
        RemoteDeletionStatus.classify(tombstone: tombstone, familyRecord: record, pinnedCreator: pinned)
    }

    func testNoTombstoneMeansNotDeleted() {
        XCTAssertEqual(classify(.missing, nil, pinned: creatorID), .none)
        XCTAssertEqual(classify(.missing, .missing, pinned: nil), .none)
        XCTAssertEqual(RemoteDeletionCheck.notDeleted.status, .none)
        XCTAssertFalse(RemoteDeletionCheck.notDeleted.currentUserIsPinnedCreator)
    }

    func testNetworkErrorsAreFailSafe() {
        XCTAssertEqual(classify(.failed, nil, pinned: creatorID), .checkFailed)
        for writers: Set<String> in [[creatorID], [memberID], []] {
            let found = TombstoneLookup.found(marker: nil, writers: writers)
            XCTAssertEqual(classify(found, .failed, pinned: creatorID), .checkFailed)
            XCTAssertEqual(classify(found, nil, pinned: creatorID), .checkFailed)
        }
        XCTAssertFalse(RemoteDeletionStatus.checkFailed.isDeleted)
    }

    func testTombstoneWrittenByThePinnedCreatorWithFamilyRecordGoneIsDeletedByCreator() {
        XCTAssertEqual(classify(.found(marker: nil, writers: [creatorID]), .missing, pinned: creatorID), .deletedByCreator,
                       "1.13 建立者寫的舊版標記也算：看的是伺服器欄位，不是 dataJSON")
        XCTAssertEqual(classify(.found(marker: creatorMarker(), writers: [memberID, creatorID]), .missing, pinned: creatorID),
                       .deletedByCreator, "建立者改寫了別人留下的標記（lastModifiedUserRecordID）")
        XCTAssertTrue(RemoteDeletionStatus.deletedByCreator.isDeleted)
    }

    func testWritePermissionMemberDeletionIsNeverTreatedAsTheCreators() {
        // 審查 snapshot A1／destructive A3／mirror A4／travel A5：_icloud＝Write 時 1.13 成員寫舊版標記、
        // 也刪得掉資料記錄——以前判 deletedLegacy 並清空全家；現在判 deletedUnverified（只擋畫面，不清）。
        XCTAssertEqual(classify(.found(marker: nil, writers: [memberID]), .missing, pinned: creatorID), .deletedUnverified)
        XCTAssertEqual(classify(.found(marker: creatorMarker(), writers: [memberID]), .missing, pinned: creatorID),
                       .deletedUnverified, "dataJSON 的 issuer 任何人都改得了，不能當身分證據")
    }

    func testWithoutAPinnedCreatorNothingCountsAsTheCreators() {
        XCTAssertEqual(classify(.found(marker: creatorMarker(), writers: [creatorID]), .missing, pinned: nil), .deletedUnverified)
        XCTAssertEqual(classify(.found(marker: creatorMarker(), writers: [creatorID]), .found, pinned: nil), .ignoredNotByCreator)
        XCTAssertEqual(classify(.found(marker: nil, writers: []), .missing, pinned: creatorID), .deletedUnverified,
                       "拿不到寫入者＝無法驗證")
        XCTAssertEqual(classify(.found(marker: nil, writers: [""]), .missing, pinned: ""), .deletedUnverified)
    }

    func testAnyTombstoneIsIgnoredWhileFamilyRecordExists() {
        // 審查 DS-2：建立者的標記＋資料記錄還在＝刪除進行中／被打斷／回滾失敗，交給建立者重試或撤回。
        XCTAssertEqual(classify(.found(marker: creatorMarker(), writers: [creatorID]), .found, pinned: creatorID), .creatorDeletionPending)
        XCTAssertEqual(classify(.found(marker: nil, writers: [memberID]), .found, pinned: creatorID), .ignoredNotByCreator)
        XCTAssertFalse(RemoteDeletionStatus.creatorDeletionPending.isDeleted)
        XCTAssertFalse(RemoteDeletionStatus.ignoredNotByCreator.isDeleted)
    }

    func testIncidentTombstoneIsIgnoredWhileFamilyRecordExists() {
        // 2026-09-19 事故：第二支手機寫了舊版標記（沒有 dataJSON），刪 family-4EE7QP 失敗、資料記錄完整留存。
        XCTAssertEqual(classify(.found(marker: nil, writers: [memberID]), .found, pinned: creatorID), .ignoredNotByCreator)
    }

    func testOnlyTwoStatusesCountAsDeleted() {
        XCTAssertEqual(RemoteDeletionStatus.allCases.filter(\.isDeleted), [.deletedByCreator, .deletedUnverified])
        XCTAssertEqual(Set(RemoteDeletionStatus.allCases.map { "\($0)" }).count, 6)
    }

    func testTombstoneWritersAreServerFieldsResolvedToRealNames() {
        XCTAssertEqual(TombstoneLookup.writers(creator: CKCurrentUserDefaultName, lastModifier: nil, currentUserName: creatorID), [creatorID],
                       "自己寫的標記 CloudKit 回 __defaultOwner__")
        XCTAssertEqual(TombstoneLookup.writers(creator: memberID, lastModifier: CKCurrentUserDefaultName, currentUserName: creatorID),
                       [memberID, creatorID])
        XCTAssertEqual(TombstoneLookup.writers(creator: CKCurrentUserDefaultName, lastModifier: memberID, currentUserName: nil), [memberID],
                       "換不了實名的略過")
        XCTAssertEqual(TombstoneLookup.writers(creator: "", lastModifier: nil, currentUserName: creatorID), [])
    }

    // MARK: - 反應（WP1：沒有任何自動清空）

    func testNoReactionEverWipes() {
        for status in RemoteDeletionStatus.allCases {
            for isCreator in [false, true] {
                let reaction = RemoteDeletionReaction.decide(status: status, currentUserIsPinnedCreator: isCreator)
                XCTAssertTrue([RemoteDeletionReaction.none, .showDeletedPage, .repairAsCreator].contains(reaction))
                if !status.isDeleted && status != .ignoredNotByCreator {
                    XCTAssertEqual(reaction, .none, "\(status)")
                }
            }
        }
    }

    func testDeletedFamilyShowsThePageUnlessTheCreatorCanRepairAForeignDeletion() {
        XCTAssertEqual(RemoteDeletionReaction.decide(status: .deletedByCreator, currentUserIsPinnedCreator: false), .showDeletedPage)
        XCTAssertEqual(RemoteDeletionReaction.decide(status: .deletedByCreator, currentUserIsPinnedCreator: true), .showDeletedPage,
                       "同一個 Apple ID 的其他裝置刪的：照樣讓使用者選，不自動恢復")
        XCTAssertEqual(RemoteDeletionReaction.decide(status: .deletedUnverified, currentUserIsPinnedCreator: false), .showDeletedPage)
        XCTAssertEqual(RemoteDeletionReaction.decide(status: .deletedUnverified, currentUserIsPinnedCreator: true), .repairAsCreator)
        XCTAssertEqual(RemoteDeletionReaction.decide(status: .ignoredNotByCreator, currentUserIsPinnedCreator: true), .repairAsCreator,
                       "資料記錄還在也要刪掉非建立者的標記：家裡的 1.13 裝置看到任何標記都會自清")
        XCTAssertEqual(RemoteDeletionReaction.decide(status: .ignoredNotByCreator, currentUserIsPinnedCreator: false), .none)
        for isCreator in [false, true] {
            XCTAssertEqual(RemoteDeletionReaction.decide(status: .creatorDeletionPending, currentUserIsPinnedCreator: isCreator), .none)
        }
    }

    // MARK: - 刪除整個家庭：進行中紀錄與未完成選項（審查 DS-2／DS-3）

    func testJournalRoundTripAndClear() {
        XCTAssertNil(WholeFamilyDeletionJournal.pending(in: defaults))
        WholeFamilyDeletionJournal(code: "4EE7QP", issuer: .creator).save(in: defaults)
        XCTAssertEqual(WholeFamilyDeletionJournal.pending(in: defaults), .init(code: "4EE7QP", issuer: .creator))
        WholeFamilyDeletionJournal(code: "ABCDEFGH23", issuer: .unverified).save(in: defaults)
        XCTAssertEqual(WholeFamilyDeletionJournal.pending(in: defaults)?.issuer, .unverified, "發出者跟著紀錄走，重試不看當下角色")
        WholeFamilyDeletionJournal.clear(in: defaults)
        XCTAssertNil(WholeFamilyDeletionJournal.pending(in: defaults))
        defaults.set(Data("garbage".utf8), forKey: WholeFamilyDeletionJournal.key)
        XCTAssertNil(WholeFamilyDeletionJournal.pending(in: defaults), "壞掉的紀錄當作沒有")
    }

    func testMirroredLocalDeletionIsOnlyOfferedOnceTheFamilyIsGoneFromTheCloud() {
        // 審查 DS-3：家庭還活著時「仍要刪除本機」會經鏡射清掉同 Apple ID 的其他裝置。
        let all: [WholeFamilyDeletionFailure] = [.cloudUnchanged, .cloudUncertain, .familyAlreadyDeleted, .interrupted]
        for failure in all {
            XCTAssertEqual(failure.options.contains(.deleteLocalNow), failure == .familyAlreadyDeleted, "\(failure)")
            XCTAssertTrue(failure.options.contains(.retry), "\(failure)")
        }
        XCTAssertEqual(WholeFamilyDeletionFailure.cloudUnchanged.options, [.retry, .clearThisDeviceOnly, .cancelDeletion],
                       "雲端沒變動：只清這台走重新開啟清除")
        XCTAssertEqual(WholeFamilyDeletionFailure.cloudUncertain.options, [.retry, .cancelDeletion, .later],
                       "雲端不確定：先弄清楚（重試或撤回），不給只清本機")
        XCTAssertEqual(WholeFamilyDeletionFailure.interrupted.options, [.retry, .cancelDeletion, .later])
        XCTAssertEqual(WholeFamilyDeletionFailure.familyAlreadyDeleted.options, [.retry, .deleteLocalNow], "家庭已刪：不能撤回")
    }

    func testCancelChecksTheCloudUnlessNothingChanged() {
        XCTAssertFalse(WholeFamilyDeletionFailure.cloudUnchanged.cancelNeedsCloudCheck)
        XCTAssertTrue(WholeFamilyDeletionFailure.cloudUncertain.cancelNeedsCloudCheck)
        XCTAssertTrue(WholeFamilyDeletionFailure.interrupted.cancelNeedsCloudCheck)
    }

    func testFailureCopyIsDistinctAndCarriesTheDetail() {
        let all: [WholeFamilyDeletionFailure] = [.cloudUnchanged, .cloudUncertain, .familyAlreadyDeleted, .interrupted]
        XCTAssertEqual(Set(all.map(\.title)).count, all.count)
        for failure in [WholeFamilyDeletionFailure.cloudUnchanged, .cloudUncertain, .familyAlreadyDeleted] {
            XCTAssertTrue(failure.message(detail: "DETAIL-42").contains("DETAIL-42"), "\(failure)")
        }
        XCTAssertNotEqual(WholeFamilyDeletionFailure.interrupted.buttonTitle(for: .retry),
                          WholeFamilyDeletionFailure.cloudUnchanged.buttonTitle(for: .retry), "被打斷時叫「繼續刪除」")
        for failure in all {
            let titles = failure.options.map(failure.buttonTitle(for:))
            XCTAssertEqual(Set(titles).count, titles.count, "\(failure)")
        }
        let results: [WholeFamilyDeletionCancelResult] = [.restored, .alreadyDeleted, .failed]
        XCTAssertEqual(Set(results.map(\.message)).count, 3)
    }

    func testButtonRolesKeepDestructiveActionsMarked() {
        XCTAssertEqual(SettingsView.buttonRole(for: .clearThisDeviceOnly, in: .cloudUnchanged), .destructive)
        XCTAssertEqual(SettingsView.buttonRole(for: .deleteLocalNow, in: .familyAlreadyDeleted), .destructive)
        XCTAssertEqual(SettingsView.buttonRole(for: .cancelDeletion, in: .cloudUnchanged), .cancel)
        XCTAssertNil(SettingsView.buttonRole(for: .cancelDeletion, in: .cloudUncertain), "要查雲端的撤回不是單純取消")
        XCTAssertEqual(SettingsView.buttonRole(for: .later, in: .interrupted), .cancel)
        XCTAssertNil(SettingsView.buttonRole(for: .retry, in: .cloudUnchanged))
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
        assertKeyLocalized(key, in: tables, file: file, line: line)
    }

    private func assertKeyLocalized(_ key: String, in tables: [String: [String: String]],
                                    file: StaticString = #filePath, line: UInt = #line) {
        for lang in Self.languages {
            XCTAssertFalse((tables[lang]?[key] ?? "").isEmpty, "key「\(key)」缺 \(lang)", file: file, line: line)
        }
    }

    func testAllNewCopyExistsInThreeLanguages() throws {
        let tables = try localizationTables()
        var strings: [String] = FamilyJoinFailure.allCases.map(\.message)
        for plan in Self.allClearPlans {
            strings += [plan.title, plan.confirmButtonTitle] + plan.paragraphs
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
            strings.append(SettingsView.travelShareFooter(for: role))
        }
        for failure in [WholeFamilyDeletionFailure.cloudUnchanged, .cloudUncertain, .familyAlreadyDeleted, .interrupted] {
            strings.append(failure.title)
            strings += failure.options.map(failure.buttonTitle(for:))
        }
        strings += [WholeFamilyDeletionCancelResult.restored, .alreadyDeleted, .failed].map(\.message)
        strings += [SettingsView.unrelatedFamiliesBlockedMessage, SettingsView.notCreatorAppleIDMessage]
        for text in Set(strings) {
            assertLocalized(text, in: tables)
        }
        // 帶插值的 key 與 View 裡的字面值（LocalizedStringKey）直接查 key。
        let keys = [
            "無法刪除雲端上的家庭資料（%@），雲端上的家庭目前沒有任何變動。你可以重試、取消刪除，或只清除這台裝置：雲端上的家庭資料會保留、其他家人照常使用，而且清除後就無法再從這台刪除整個家庭。",
            "刪除雲端上的家庭資料時連線中斷（%@），目前無法確認雲端的狀態。請連上網路後重試；如果不想刪除了，也可以取消刪除，App 會先確認雲端狀態再把家庭恢復原狀。",
            "雲端上的家庭已經刪除，其他家長的裝置會收到通知；但還有部分雲端資料沒清完（%@）。你可以重試，或先刪除這台裝置的資料，沒刪完的旅行照片會在之後自動再試。",
            "點點任務在刪除整個家庭的途中被關閉了。你可以繼續刪除；如果不想刪除了，也可以取消刪除，App 會先確認雲端狀態再把家庭恢復原狀。",
            "雲端上的家庭資料與這台裝置的資料（包含孩子的日記錄音、照片與旅行照片）都會被清除，而且無法復原；使用同一個 Apple ID 的其他裝置也會一起清除。建議先到「日記備份」匯出。",
            "其他家長已更新到最新版的裝置會看到「這個家庭已被刪除」，由他們決定保留或清除那台裝置上的資料（還在用舊版的裝置可能會直接清除）；存在另一位家長 iCloud 的共享旅行照片，也由對方自行處理。",
            "請輸入下面的家庭代碼確認：",
            "關閉方式：從螢幕底部往上滑並稍微停住，打開 App 切換畫面，再把點點任務往上滑掉。有主畫面按鈕的機型：連按兩下主畫面按鈕，再把點點任務往上滑掉。",
            "離開家庭或清除資料時已關閉這台的 iCloud 同步，避免影響使用同一個 Apple ID 的其他裝置。家庭代碼的同步不受影響，這台照常和其他家人同步，只是這台的資料不會同步到使用同一個 Apple ID 的其他裝置。重新打開 iCloud 同步後，這個 Apple ID 在 iCloud 上原本的資料（可能包含原本家庭的資料）會回到這台。",
            "這台裝置沒有登入 iCloud",
            "無法確認這台的 iCloud 帳號是否建立了這個家庭",
        ]
        for key in keys {
            assertKeyLocalized(key, in: tables)
        }
    }

    func testRetiredCopyIsGone() throws {
        // UX 審查 must：旅行共享卡片說明還指向已經不存在的「刪除所有資料」按鈕。
        let tables = try localizationTables()
        for (_, value) in tables["zh-Hant"] ?? [:] {
            XCTAssertFalse(value.contains("「刪除所有資料」"), value)
        }
        XCTAssertNil(tables["zh-Hant"]?["清除這台裝置"], "立即清除的按鈕已移除")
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
        XCTAssertNotEqual(SettingsView.travelShareFooter(for: .creator), SettingsView.travelShareFooter(for: .member))
        XCTAssertEqual(SettingsView.travelShareFooter(for: .member), SettingsView.travelShareFooter(for: .unknown))
        // UX 審查：unknown 多半是單機的舊版建立者——footer 要把「刪除整個家庭」講清楚，不一律推薦離開。
        let unknownFooter = SettingsView.deletionFooter(for: .unknown)
        XCTAssertTrue(unknownFooter.contains(SettingsView.deletionTitle(for: .deleteWholeFamily, role: .creator)))
        XCTAssertTrue(unknownFooter.contains(SettingsView.deletionTitle(for: .leaveAndClearThisDevice, role: .unknown)))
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

    /// `private func name(` 到下一個 `private func`／型別內 `func`／`static func` 之前的本體。
    private func body(of function: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: "private func \(function)("), function)
        let rest = text[start.upperBound...]
        let ends = ["\n    private func ", "\n    static func ", "\n    func ", "\n    private enum ", "\n    private var "]
            .compactMap { rest.range(of: $0)?.lowerBound }
        let end = ends.min() ?? rest.endIndex
        return String(rest[..<end])
    }

    private func settingsSource() throws -> String { try source("KidHabitTracker/Views/Parent/SettingsView.swift") }

    func testBothJoinPathsShareTheSameErrorMapping() throws {
        let onboarding = try source("KidHabitTracker/Views/Launch/ProfilePickerView.swift")
        let settings = try settingsSource()
        XCTAssertTrue(onboarding.contains("joinError   = FamilyJoinFailure(error).message"))
        XCTAssertTrue(settings.contains("joinErrorAlert = FamilyJoinFailure(error).message"))
        XCTAssertFalse(settings.contains("找不到代碼「"), "SettingsView 不再有自己的「找不到」文案")
        XCTAssertTrue(onboarding.contains("FamilyRoleStore.set(.creator)"), "建立新家庭設 creator")
        XCTAssertTrue(onboarding.contains("FamilyRoleStore.set(.member)"), "onboarding 加入設 member")
        XCTAssertEqual(settings.components(separatedBy: "FamilyRoleStore.set(.member)").count - 1, 0,
                       "WP1：設定頁的加入只剩「輸入原本的家庭代碼」（回到原本的家庭，角色清成 unknown）；"
                       + "刪除被拒（notPermitted）也不寫回（審查 DS-8）")
    }

    func testOnboardingCreateDropsTheStaleFamilyCodeFirst() throws {
        // 審查 DS-6：家庭消失但代碼還在時回到 Onboarding；不清掉的話新家庭會同步進舊代碼的
        // 雲端記錄，這台還變成那個家庭的 creator。
        let onboarding = try source("KidHabitTracker/Views/Launch/ProfilePickerView.swift")
        let clearCode = try XCTUnwrap(onboarding.range(of: "UserDefaults.standard.removeObject(forKey: \"familyCode\")"))
        let seed = try XCTUnwrap(onboarding.range(of: "DataSeeder.seedInitialData("))
        let creator = try XCTUnwrap(onboarding.range(of: "FamilyRoleStore.set(.creator)"))
        XCTAssertLessThan(clearCode.lowerBound, seed.lowerBound)
        XCTAssertLessThan(clearCode.lowerBound, creator.lowerBound)
        XCTAssertEqual(onboarding.components(separatedBy: "WholeFamilyDeletionJournal.clear()").count - 1, 2,
                       "建立與加入都作廢舊家庭沒做完的刪除紀錄")
    }

    func testEveryRemoteDeletionCheckUsesTheVerifiedStatus() throws {
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        XCTAssertFalse(app.contains("isRemotelyDeleted("))
        XCTAssertFalse(sync.contains("isRemotelyDeleted(code"))
        XCTAssertEqual(app.components(separatedBy: "remoteDeletionCheck(code: code)").count - 1, 3,
                       "冷啟動＋回前景＋建立者修復時發現其實是建立者的刪除")
        XCTAssertEqual(app.components(separatedBy: "handleRemoteDeletion(check, code: code)").count - 1, 3)
        XCTAssertTrue(app.contains("RemoteDeletionReaction.decide("))
        XCTAssertTrue(sync.contains("if await performRemoteDeletionCheck(code: code).status.isDeleted {\n            throw SyncError.familyDeleted"),
                      "加入家庭")
        // 1.17 第 5 個 PR：這兩行之間插了 §3.6 的「先刪掉自己的成員記錄」（實測前必修 F 起：清理在
        // `remoteDeletionCheck` 判定出已刪除時開始，這裡等它做完），所以不再相鄰。斷言拆成兩條，語意不變：
        // 同步閘門用的仍然是 verified status，而且判定為已刪除就 return false。
        XCTAssertTrue(sync.contains("let deletionStatus = await remoteDeletionStatus(code: code)"), "同步閘門")
        XCTAssertTrue(sync.contains("if deletionStatus.isDeleted { return false }"), "同步閘門：已刪除就不上傳")
        XCTAssertEqual(sync.components(separatedBy: "remoteDeletionStatus(code: code)").count - 1, 1,
                       "同步閘門只查一次")
        XCTAssertTrue(sync.contains("guard await mayCreateFamilyRecord(code: code, mode: mode) else {"),
                      "資料記錄不見時先確認才建新記錄（不讓家庭以這台的 Apple ID 復活）")
    }

    func testMarkerIsOnlyWrittenAfterThePermissionPreCheck() throws {
        // 審查 DS-4：不同 Apple ID 的裝置不能寫出標記（1.13 裝置看到任何標記就自清）。
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        let fn = try XCTUnwrap(sync.range(of: "func markRemoteAsDeleted("))
        let rest = sync[fn.upperBound...]
        let preCheck = try XCTUnwrap(rest.range(of: "FamilyDeletionPolicy.cloudPermission("))
        // 1.17 第 3 個 PR：標記的強制覆寫搬進 gateway，字面值跟著改；斷言語意不變
        // （權限預檢的三段仍然全部在寫出標記之前）。
        let save = try XCTUnwrap(rest.range(of: "try await saveOverwritingTombstone("))
        XCTAssertLessThan(preCheck.lowerBound, save.lowerBound)
        let notPermitted = try XCTUnwrap(rest.range(of: "case .notPermitted:\n            return .notPermitted"))
        XCTAssertLessThan(notPermitted.lowerBound, save.lowerBound)
        let pinned = try XCTUnwrap(rest.range(of: "pinnedCreator: FamilyCreatorPin.pinned(code: code)"),
                                   "WP1：以釘住的建立者為準，不再看當下記錄的建立者")
        XCTAssertLessThan(pinned.lowerBound, save.lowerBound)
        XCTAssertTrue(sync.contains("rollbackTombstone(tombstoneID, wroteTombstone: wroteTombstone, dataID: dataID)"),
                      "刪資料記錄失敗先確認記錄還在再撤標記")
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

    func testLeavePathsNeverDeleteRowsInThisProcess() throws {
        let settings = try settingsSource()
        XCTAssertFalse(settings.contains("clearThisDeviceImmediately"), "審查 DS-1：不同 Apple ID 的立即清除已移除")
        for function in ["armDeferredDeviceWipe", "performDeviceClear"] {
            let text = try body(of: function, in: settings)
            XCTAssertFalse(text.contains("markRemoteAsDeleted"), "\(function) 不寫刪除標記")
            XCTAssertFalse(text.contains("wipeSharedZoneIfOwner"), "\(function) 不刪旅行共享 zone")
            XCTAssertFalse(text.contains("modelContext.delete"), "\(function)：這次 process 不刪任何一列")
            XCTAssertFalse(text.contains("wipePrivateZone"), "\(function)：私有 zone 是同 Apple ID 所有裝置共用的")
            XCTAssertFalse(text.contains("deleteLocalData"), function)
        }
        XCTAssertTrue(try body(of: "performDeviceClear", in: settings).contains("armDeferredDeviceWipe()"))
    }

    func testLocalOnlyClearAfterACloudFailureNeverMirrors() throws {
        // 審查 DS-3：雲端家庭還在時「只清除這台」走重新開啟清除；經鏡射的本機刪除只在
        // 家庭已從雲端刪除後才做。
        let settings = try settingsSource()
        let handler = try body(of: "handleWholeFamilyDeletionOption", in: settings)
        let clearOnly = try XCTUnwrap(handler.range(of: "case .clearThisDeviceOnly:"))
        let deleteNow = try XCTUnwrap(handler.range(of: "case .deleteLocalNow:"))
        let clearOnlyBody = String(handler[clearOnly.upperBound..<deleteNow.lowerBound])
        XCTAssertTrue(clearOnlyBody.contains("armDeferredDeviceWipe()"))
        XCTAssertFalse(clearOnlyBody.contains("deleteLocalData"))
        XCTAssertTrue(handler[deleteNow.upperBound...].contains("finishLocalDeletionAfterCloudDeletion()"))
    }

    func testWholeFamilyDeletionIsJournaledBeforeTheCodeIsCleared() throws {
        // 審查 DS-2：代碼先清掉（擋同步復活家庭），但要先把代碼與發出者記下來，App 被殺也接得回去。
        let settings = try settingsSource()
        let deleteAll = try body(of: "deleteAllData", in: settings)
        let journal = try XCTUnwrap(deleteAll.range(of: "WholeFamilyDeletionJournal(code: familyCode, issuer: issuer).save()"))
        let clear = try XCTUnwrap(deleteAll.range(of: "familyCode = \"\""))
        XCTAssertLessThan(journal.lowerBound, clear.lowerBound)
        XCTAssertTrue(deleteAll.contains("wholeFamilyDeletionBlocker"), "互不相干的家庭擋下（審查 DS-7）")
        let cloud = try body(of: "runCloudDeletionThenLocal", in: settings)
        XCTAssertTrue(cloud.contains("WholeFamilyDeletionJournal.pending()"), "代碼與發出者從紀錄讀，不靠 @State")
        let onAppear = try body(of: "handleOnAppear", in: settings)
        XCTAssertFalse(onAppear.contains("generateFamilyCode"), "WP1：設定頁不再自動產生家庭代碼（刪除進行中也不會）")
        XCTAssertTrue(onAppear.contains("wholeFamilyDeletionFailure = .interrupted"), "開設定頁時接回沒做完的刪除")
        let join = try body(of: "performJoin", in: settings)
        XCTAssertTrue(join.contains("WholeFamilyDeletionJournal.pending() != nil"), "刪除沒做完前不能加入別的家庭")
        XCTAssertTrue(try body(of: "deleteLocalData", in: settings).contains("WholeFamilyDeletionJournal.clear()"))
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
