import XCTest
import CloudKit
import CoreData
@testable import KidHabitTracker

/// WP1「家庭生命週期與遠端刪除」（FAMILY_DELETE_1.16_SPEC §十四）的決策與接線：
///
/// 1. 釘住的家庭建立者（FamilyCreatorPin）與以它為準的 Apple ID 關係、刪除權限預檢。
/// 2. 「這個家庭已被刪除」頁的狀態（FamilyDeletedNotice）、同步閘門（FamilySyncGate）、
///    保留資料離開（FamilyDetach）、清除時頁面狀態作廢。
/// 3. 建立者處理非建立者刪除的提示（ForeignDeletionRepair）、輸入原本代碼的同一家庭判斷、
///    沒有家庭代碼時的刪除選項、首次啟動等 iCloud 匯入（ICloudImportGate）。
/// 4. 所有新文案三語齊全；呼叫點結構（View 與 CloudKit 接線不易單元測試）。
///
/// 全部不碰真 CloudKit；UserDefaults 用獨立 suite。公開庫權限 _icloud＝Write 與 Create 兩種
/// 情境都以「伺服器欄位」的形狀表達（寫過標記的 Apple ID 集合），不依賴 permissionFailure。
@MainActor
final class FamilyLifecycleTests: XCTestCase {

    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName: String!

    private let creatorID = "_1095e3d7creator"
    private let memberID = "_abcdef01member"

    override func setUpWithError() throws {
        suiteName = "FamilyLifecycleTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - 1. 釘住的建立者

    func testPinIsWrittenOnceAndNeverOverwritten() {
        XCTAssertNil(FamilyCreatorPin.pinned(code: "ABCDEFGH23", in: defaults))
        XCTAssertEqual(FamilyCreatorPin.pinIfAbsent(creatorID, code: "ABCDEFGH23", in: defaults), creatorID)
        // _icloud＝Write：成員刪掉資料記錄再由自己的同步重建，記錄的建立者換人——釘住的不跟著變。
        XCTAssertEqual(FamilyCreatorPin.pinIfAbsent(memberID, code: "ABCDEFGH23", in: defaults), creatorID)
        XCTAssertEqual(FamilyCreatorPin.pinned(code: "ABCDEFGH23", in: defaults), creatorID)
        XCTAssertEqual(defaults.string(forKey: "familyCreator.ABCDEFGH23"), creatorID, "UserDefaults key 是契約")
    }

    func testPinRejectsPlaceholdersAndBlankCodes() {
        XCTAssertNil(FamilyCreatorPin.pinIfAbsent(CKCurrentUserDefaultName, code: "ABCDEFGH23", in: defaults),
                     "__defaultOwner__ 不是實名，要先換成 userRecordID")
        XCTAssertNil(FamilyCreatorPin.pinIfAbsent("", code: "ABCDEFGH23", in: defaults))
        XCTAssertNil(FamilyCreatorPin.pinIfAbsent(nil, code: "ABCDEFGH23", in: defaults))
        XCTAssertNil(FamilyCreatorPin.pinIfAbsent(creatorID, code: "  ", in: defaults))
        XCTAssertNil(FamilyCreatorPin.pinned(code: "ABCDEFGH23", in: defaults))
    }

    func testPinIsPerCodeAndNormalized() {
        FamilyCreatorPin.pinIfAbsent(creatorID, code: "4ee7qp", in: defaults)
        XCTAssertEqual(FamilyCreatorPin.pinned(code: "4EE7QP", in: defaults), creatorID)
        XCTAssertNil(FamilyCreatorPin.pinned(code: "ABCDEFGH23", in: defaults), "每個家庭代碼各自釘")
    }

    func testAppleIDRelationUsesThePinnedCreator() {
        XCTAssertEqual(AppleIDRelation.classify(pinnedCreator: creatorID, currentUserName: creatorID), .sameAsCreator)
        XCTAssertEqual(AppleIDRelation.classify(pinnedCreator: creatorID, currentUserName: memberID), .differentFromCreator)
        XCTAssertEqual(AppleIDRelation.classify(pinnedCreator: nil, currentUserName: creatorID), .unknown)
        XCTAssertEqual(AppleIDRelation.classify(pinnedCreator: creatorID, currentUserName: nil), .unknown)
        XCTAssertEqual(AppleIDRelation.classify(pinnedCreator: "", currentUserName: ""), .unknown)
        XCTAssertEqual(AppleIDRelation.resolvedName(CKCurrentUserDefaultName, currentUserName: creatorID), creatorID)
        XCTAssertNil(AppleIDRelation.resolvedName(CKCurrentUserDefaultName, currentUserName: nil))
        XCTAssertEqual(AppleIDRelation.resolvedName(memberID, currentUserName: creatorID), memberID)
        XCTAssertNil(AppleIDRelation.resolvedName("", currentUserName: creatorID))
    }

    func testCloudDeletionPermissionFollowsThePinNotPermissionErrors() {
        // 審查 destructive A3 (2)(4)：_icloud＝Write 時別的 Apple ID 也刪得掉資料記錄，permissionFailure
        // 不會再出現——unknown 角色的次要入口要在寫任何東西之前就被釘住的建立者擋下。
        typealias P = FamilyDeletionPolicy
        XCTAssertEqual(P.cloudPermission(pinnedCreator: creatorID, currentUserName: creatorID, familyRecordExists: true), .allowed)
        XCTAssertEqual(P.cloudPermission(pinnedCreator: creatorID, currentUserName: memberID, familyRecordExists: true), .notPermitted)
        XCTAssertEqual(P.cloudPermission(pinnedCreator: creatorID, currentUserName: memberID, familyRecordExists: false), .notPermitted,
                       "資料記錄不在也不讓非建立者寫標記")
        XCTAssertEqual(P.cloudPermission(pinnedCreator: nil, currentUserName: memberID, familyRecordExists: true), .unverifiable)
        XCTAssertEqual(P.cloudPermission(pinnedCreator: nil, currentUserName: memberID, familyRecordExists: false), .allowed,
                       "從沒上傳過：沒有家庭資料可保護")
        XCTAssertEqual(P.cloudPermission(pinnedCreator: creatorID, currentUserName: nil, familyRecordExists: true), .unverifiable)
    }

    // MARK: - 2. 「這個家庭已被刪除」頁、同步閘門、保留資料離開

    func testDeletedNoticeSourceFollowsTheVerification() {
        XCTAssertEqual(FamilyDeletedNotice.source(for: .deletedByCreator, currentUserIsPinnedCreator: false), .creator)
        XCTAssertEqual(FamilyDeletedNotice.source(for: .deletedByCreator, currentUserIsPinnedCreator: true), .sameAppleID)
        XCTAssertEqual(FamilyDeletedNotice.source(for: .deletedUnverified, currentUserIsPinnedCreator: false), .unverified)
        XCTAssertEqual(FamilyDeletedNotice.source(for: .deletedUnverified, currentUserIsPinnedCreator: true), .unverified)
        for status in RemoteDeletionStatus.allCases where !status.isDeleted {
            XCTAssertNil(FamilyDeletedNotice.source(for: status, currentUserIsPinnedCreator: false), "\(status)")
        }
    }

    func testDeletedNoticeRoundTripAndBlocksOnlyItsOwnCode() {
        XCTAssertNil(FamilyDeletedNotice.pending(in: defaults))
        XCTAssertFalse(FamilyDeletedNotice.isBlocking(code: "4EE7QP", in: defaults))
        FamilyDeletedNotice(code: "4EE7QP", source: .unverified).save(in: defaults)
        XCTAssertEqual(FamilyDeletedNotice.pending(in: defaults), .init(code: "4EE7QP", source: .unverified))
        XCTAssertTrue(FamilyDeletedNotice.isBlocking(code: "4EE7QP", in: defaults))
        XCTAssertFalse(FamilyDeletedNotice.isBlocking(code: "ABCDEFGH23", in: defaults), "換了代碼（加入別的家庭）就不擋")
        XCTAssertFalse(FamilyDeletedNotice.isBlocking(code: "", in: defaults))
        FamilyDeletedNotice.clear(in: defaults)
        XCTAssertNil(FamilyDeletedNotice.pending(in: defaults))
        defaults.set(Data("garbage".utf8), forKey: FamilyDeletedNotice.key)
        XCTAssertNil(FamilyDeletedNotice.pending(in: defaults), "壞掉的狀態當作沒有")
    }

    func testDeletedNoticeOnlyNamesTheCreatorWhenVerified() {
        let creatorSentence = String(localized: "建立這個家庭的家長已刪除整個家庭，雲端上已經沒有這個家庭的資料。")
        XCTAssertEqual(FamilyDeletedNotice(code: "X", source: .creator).paragraphs.first, creatorSentence)
        for source in [FamilyDeletedNotice.Source.sameAppleID, .unverified] {
            let text = FamilyDeletedNotice(code: "X", source: source).paragraphs.joined()
            XCTAssertFalse(text.contains(creatorSentence), "\(source) 不能說是建立者刪的")
            XCTAssertFalse(text.contains("建立這個家庭的家長"), "\(source) 不能說是建立者刪的")
        }
        // 別的 Apple ID 發出的刪除：說清楚「App 沒有清除任何東西」。同一個 Apple ID 發出的刪除會經鏡射
        // 傳到這台（第四輪審查），不能這樣說——見 SyncSafetyReviewTests。
        let reassurance = String(localized: "這台裝置上的資料都還在，App 沒有清除任何東西。你可以先匯出備份，再決定要保留這台的資料，或清除這台裝置。")
        for source in [FamilyDeletedNotice.Source.creator, .unverified] {
            XCTAssertEqual(FamilyDeletedNotice(code: "X", source: source).paragraphs.last, reassurance)
        }
        XCTAssertFalse(FamilyDeletedNotice(code: "X", source: .sameAppleID).paragraphs.contains(reassurance))
        XCTAssertEqual(Set(FamilyDeletedNotice.Source.allCases.map { FamilyDeletedNotice(code: "X", source: $0).paragraphs[0] }).count, 3)
    }

    func testSyncGateHonorsTheICloudSwitchAndTheDeletedPage() {
        let notice = FamilyDeletedNotice(code: "4EE7QP", source: .creator)
        XCTAssertTrue(FamilySyncGate.allows(code: "4EE7QP", iCloudSyncEnabled: true, deletedNotice: nil))
        XCTAssertFalse(FamilySyncGate.allows(code: "4EE7QP", iCloudSyncEnabled: false, deletedNotice: nil),
                       "審查 destructive A10：開關關掉＝資料只存本機，家庭快照也不上傳")
        XCTAssertFalse(FamilySyncGate.allows(code: "4EE7QP", iCloudSyncEnabled: true, deletedNotice: notice),
                       "停在「這個家庭已被刪除」頁時家庭同步停手")
        XCTAssertTrue(FamilySyncGate.allows(code: "ABCDEFGH23", iCloudSyncEnabled: true, deletedNotice: notice))
        XCTAssertFalse(FamilySyncGate.allows(code: "", iCloudSyncEnabled: true, deletedNotice: nil))

        XCTAssertTrue(FamilySyncGate.allows(code: "4EE7QP", defaults: defaults), "開關沒設過＝預設開")
        defaults.set(false, forKey: TravelShareSettings.iCloudSyncKey)
        XCTAssertFalse(FamilySyncGate.allows(code: "4EE7QP", defaults: defaults))
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        notice.save(in: defaults)
        XCTAssertFalse(FamilySyncGate.allows(code: "4EE7QP", defaults: defaults))
    }

    func testKeepDataAndLeaveOnlyDropsTheFamilyIdentity() {
        defaults.set("4EE7QP", forKey: "familyCode")
        FamilyRoleStore.set(.member, in: defaults)
        FamilyDeletedNotice(code: "4EE7QP", source: .unverified).save(in: defaults)
        WholeFamilyDeletionJournal(code: "OLD123", issuer: .creator).save(in: defaults)
        defaults.set(true, forKey: FamilyRoleStore.needsPINSetupAfterJoinKey)
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)

        FamilyDetach.keepDataAndLeave(in: defaults)

        XCTAssertNil(defaults.string(forKey: "familyCode"), "沒有代碼＝不同步；設定頁顯示「家庭代碼遺失」卡")
        XCTAssertNil(FamilyRoleStore.stored(in: defaults))
        XCTAssertNil(FamilyDeletedNotice.pending(in: defaults))
        XCTAssertNil(WholeFamilyDeletionJournal.pending(in: defaults))
        XCTAssertTrue(defaults.bool(forKey: FamilyRoleStore.needsPINSetupAfterJoinKey), "家庭還在預設 PIN 時仍要設定")
        XCTAssertEqual(defaults.object(forKey: TravelShareSettings.iCloudSyncKey) as? Bool, true, "不動 iCloud 開關")
        XCTAssertFalse(DeviceLocalWipe.isPending(in: defaults), "保留資料＝不排清除")
    }

    func testClearingThisDeviceRetiresTheDeletedPage() {
        FamilyDeletedNotice(code: "4EE7QP", source: .creator).save(in: defaults)
        DeviceLocalWipe.arm(in: defaults)
        XCTAssertNil(FamilyDeletedNotice.pending(in: defaults), "arm 之後換成「還差一步就完成」畫面")
        FamilyDeletedNotice(code: "4EE7QP", source: .creator).save(in: defaults)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FamilyLifecycleTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = DeviceLocalWipe.performIfPending(
            primaryURL: dir.appendingPathComponent("KidHabitTracker.store"),
            travelURL: dir.appendingPathComponent("Travel.store"),
            defaults: defaults
        )
        XCTAssertNil(FamilyDeletedNotice.pending(in: defaults), "重新開啟刪檔後不會帶著舊頁面回到 Onboarding")
    }

    // MARK: - 3. 建立者修復提示、同一家庭判斷、沒有代碼的刪除選項、等 iCloud 匯入

    func testForeignRepairNotices() {
        XCTAssertNotNil(ForeignDeletionRepair.removed(familyRestored: true).notice(alreadyToldAboutIgnoring: true),
                        "恢復了家庭一定要說")
        XCTAssertNotNil(ForeignDeletionRepair.keptAndIgnored(familyRestored: true).notice(alreadyToldAboutIgnoring: true))
        XCTAssertNotNil(ForeignDeletionRepair.keptAndIgnored(familyRestored: false).notice(alreadyToldAboutIgnoring: false))
        XCTAssertNil(ForeignDeletionRepair.keptAndIgnored(familyRestored: false).notice(alreadyToldAboutIgnoring: true),
                     "_icloud＝Create 下標記刪不掉：每個代碼只提示一次")
        for quiet in [ForeignDeletionRepair.removed(familyRestored: false), .notCreator, .deletedByCreator, .failed] {
            XCTAssertNil(quiet.notice(alreadyToldAboutIgnoring: false), "\(quiet)")
        }
        let messages = [
            ForeignDeletionRepair.removed(familyRestored: true),
            .keptAndIgnored(familyRestored: true),
            .keptAndIgnored(familyRestored: false),
        ].compactMap { $0.notice(alreadyToldAboutIgnoring: false)?.message }
        XCTAssertEqual(Set(messages).count, 3)
        for message in messages {
            XCTAssertFalse(message.contains("另一位家長刪除"), "不指責另一位家長")
        }
        XCTAssertFalse(ForeignDeletionRepair.hasToldAboutIgnoring(code: "4EE7QP", in: defaults))
        ForeignDeletionRepair.markToldAboutIgnoring(code: "4EE7QP", in: defaults)
        XCTAssertTrue(ForeignDeletionRepair.hasToldAboutIgnoring(code: "4EE7QP", in: defaults))
        XCTAssertFalse(ForeignDeletionRepair.hasToldAboutIgnoring(code: "ABCDEFGH23", in: defaults))
    }

    func testRejoinOnlyMergesTheSameFamily() {
        let shared = UUID(), mine = UUID(), theirs = UUID()
        XCTAssertTrue(FamilyRejoinPolicy.looksLikeSameFamily(localChildIDs: [shared, mine], remoteChildIDs: [shared, theirs]))
        XCTAssertFalse(FamilyRejoinPolicy.looksLikeSameFamily(localChildIDs: [mine], remoteChildIDs: [theirs]),
                       "審查 snapshot A11：不相干的家庭不能合併（同名的孩子會被併成一位）")
        XCTAssertTrue(FamilyRejoinPolicy.looksLikeSameFamily(localChildIDs: [], remoteChildIDs: [theirs]))
        XCTAssertTrue(FamilyRejoinPolicy.looksLikeSameFamily(localChildIDs: [mine], remoteChildIDs: []))
    }

    func testANotPerformedCheckNeitherShowsNorRetiresTheDeletedPage() throws {
        // 開關關掉、未登入時沒有查雲端：狀態是 checkFailed（不是 none），ContentView 不會因此拿掉頁面。
        XCTAssertEqual(RemoteDeletionCheck.notChecked.status, .checkFailed)
        XCTAssertFalse(RemoteDeletionCheck.notChecked.currentUserIsPinnedCreator)
        for isCreator in [false, true] {
            XCTAssertEqual(RemoteDeletionReaction.decide(status: .checkFailed, currentUserIsPinnedCreator: isCreator), .none)
        }
        XCTAssertEqual(FamilyDeletedPageUpdate.after(.notChecked), .keep, "沒查＝維持原狀")
        XCTAssertEqual(FamilyDeletedPageUpdate.after(.notDeleted), .clear, "查到沒有標記＝家庭回來了")
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertTrue(try section(from: "private func handleRemoteDeletion(", in: app)
            .contains("switch FamilyDeletedPageUpdate.after(check) {\n        case .keep:\n            break"))
    }

    func testWithoutAFamilyCodeOnlyThisDeviceCanBeCleared() {
        for role in [EffectiveFamilyRole.creator, .member, .unknown] {
            let options = FamilyDeletionOptions.forRole(role, hasFamilyCode: false)
            XCTAssertEqual(options, .init(primary: .leaveAndClearThisDevice, secondary: nil), "\(role)")
            XCTAssertFalse(options.allowsWholeFamilyDeletion)
            XCTAssertEqual(FamilyDeletionOptions.forRole(role, hasFamilyCode: true), FamilyDeletionOptions.forRole(role))
        }
    }

    func testImportWaitOnlyWhenAnEmptyMirroredStoreCouldStillReceiveData() {
        XCTAssertTrue(ICloudImportGate.shouldWait(storeIsEmpty: true, mirroringActive: true, isICloudSignedIn: true,
                                                  iCloudSyncEnabled: true, isScreenshotOrTest: false))
        let offs: [(Bool, Bool, Bool, Bool, Bool)] = [
            (false, true, true, true, false),
            (true, false, true, true, false),
            (true, true, false, true, false),
            (true, true, true, false, false),
            (true, true, true, true, true),
        ]
        for (empty, mirroring, signedIn, enabled, testing) in offs {
            XCTAssertFalse(ICloudImportGate.shouldWait(storeIsEmpty: empty, mirroringActive: mirroring, isICloudSignedIn: signedIn,
                                                       iCloudSyncEnabled: enabled, isScreenshotOrTest: testing))
        }
        XCTAssertGreaterThanOrEqual(ICloudImportGate.timeout, 30)
        XCTAssertLessThanOrEqual(ICloudImportGate.timeout, 60)
    }

    func testImportWaitEndsOnTheFirstFinishedImportOrAFailedSetup() {
        typealias G = ICloudImportGate
        XCTAssertEqual(G.phaseAfter(event: .importing, finished: true, succeeded: true), .importFinished)
        XCTAssertEqual(G.phaseAfter(event: .importing, finished: true, succeeded: false), .gaveUp)
        XCTAssertNil(G.phaseAfter(event: .importing, finished: false, succeeded: false), "開始事件不算")
        XCTAssertEqual(G.phaseAfter(event: .setup, finished: true, succeeded: false), .gaveUp)
        XCTAssertNil(G.phaseAfter(event: .setup, finished: true, succeeded: true), "設定成功後還要等匯入")
        XCTAssertNil(G.phaseAfter(event: .export, finished: true, succeeded: true))
        XCTAssertEqual(G.EventKind(NSPersistentCloudKitContainer.EventType.import), .importing)
        XCTAssertEqual(G.EventKind(NSPersistentCloudKitContainer.EventType.setup), .setup)
        XCTAssertEqual(G.EventKind(NSPersistentCloudKitContainer.EventType.export), .export)
    }

    func testJoinErrorForADeletedFamilyIsNeutral() {
        // 加入時沒有釘住的建立者可比對，分不出是誰刪的。
        XCTAssertFalse(FamilyJoinFailure.familyDeleted.message.contains("建立者"))
        XCTAssertEqual(FamilyJoinFailure.familyDeleted.message,
                       String(localized: "這個家庭已被刪除。可以建立新的家庭，或請家人提供新的家庭代碼。"))
    }

    // MARK: - 4. 三語文案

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

    func testAllWP1CopyExistsInThreeLanguages() throws {
        let tables = try localizationTables()
        var strings: [String] = []
        for source in FamilyDeletedNotice.Source.allCases {
            let notice = FamilyDeletedNotice(code: "X", source: source)
            strings += [notice.title] + notice.paragraphs
        }
        for repair in [ForeignDeletionRepair.removed(familyRestored: true), .keptAndIgnored(familyRestored: true),
                       .keptAndIgnored(familyRestored: false)] {
            if let notice = repair.notice(alreadyToldAboutIgnoring: false) {
                strings += [notice.title, notice.message]
            }
        }
        strings += [
            ICloudImportGate.gaveUpNote,
            FamilyJoinFailure.familyDeleted.message,
            SettingsView.familyCodeMissingMessage,
            SettingsView.newFamilyCodeMessage,
            SettingsView.rejoinDifferentFamilyMessage,
            SettingsView.deletionSubtitle(for: .deleteWholeFamily),
            SettingsView.deletionFooter(for: .creator),
            SettingsView.deletionFooter(for: .unknown, hasFamilyCode: false),
            WholeFamilyDeletionFailure.familyAlreadyDeleted.message(detail: "DETAIL"),
        ]
        for role in [EffectiveFamilyRole.creator, .member, .unknown] {
            // 插值 key（離開按鈕名稱）：runtime 值比不到 key，改查 key＋確認名稱真的帶進去。
            let message = SettingsView.leaveFirstMessage(for: role)
            let leave: FamilyDeletionAction = role == .creator ? .clearThisDevice : .leaveAndClearThisDevice
            XCTAssertTrue(message.contains(SettingsView.deletionTitle(for: leave, role: role)), "\(role)")
        }
        for text in Set(strings) where !text.contains("DETAIL") {
            assertLocalized(text, in: tables)
        }
        // View 裡的字面值（LocalizedStringKey）與帶插值的 key 直接查。
        let keys = [
            "這個家庭已被刪除",
            "原本的家庭代碼：",
            "先匯出備份（建議）",
            "孩子的日記錄音與照片不在家庭資料裡，請用「日記備份」另外匯出。",
            "保留這台的資料並離開這個家庭",
            "保留這台的資料並離開這個家庭？",
            "資料會留在這台裝置，但不再和其他家人同步。",
            "離開家庭",
            "清除這台裝置的資料",
            "清除這台裝置的資料？",
            "只清除這台裝置，完成後需要重新開啟 App；其他裝置不受影響。",
            "這台會先關閉 iCloud 同步，再清除這台裝置上的資料（包含孩子的日記錄音、照片與旅行照片），完成後需要重新開啟 App。其他裝置不受影響。清除後無法復原，建議先匯出備份。",
            "無法匯出",
            "這台裝置上沒有可以匯出的家庭資料。",
            "正在從 iCloud 載入你的資料…",
            "如果你在其他裝置用過點點任務，資料會自動出現，通常不用一分鐘。",
            "這台裝置的「啟用 iCloud 同步」目前是關閉的。加入後請到「設定」打開，才會和其他家人同步。",
            "iCloud 同步已關閉，這台不會和其他家人同步。",
            "暫時找不到家庭的雲端資料，已暫停上傳。建立家庭的裝置開啟點點任務後就會恢復。",
            "家庭代碼遺失",
            "輸入原本的家庭代碼",
            "輸入這個家庭原本的家庭代碼（6–12 碼，可以在其他家人點點任務的「設定」裡找到），這台會和原本的家庭重新連結。",
            "重新連結",
            "重新連結原本的家庭",
            "將這台裝置上的家庭和「%@」（家庭代碼 %@）重新連結：兩邊的任務、星星與獎勵會合併，以較新的變更為準，之後照常和其他家人同步。",
            "要先離開目前的家庭",
            "加入另一個家庭時，對方的資料會和這台裝置上的家庭合併：名字相同的孩子可能被當成同一位，兩個家庭的資料也會混在一起。請先用下方的「%@」離開目前的家庭，重新開啟 App 後再輸入家庭代碼加入。",
            "建立新的家庭代碼",
            "建立新的家庭代碼？",
            "雲端上的家庭已經刪除，其他家長的裝置會收到通知；但還有部分雲端資料沒清完（%@）。你可以重試，或先刪除這台裝置的資料，沒刪完的旅行照片會在之後自動再試。",
        ]
        for key in keys {
            assertKeyLocalized(key, in: tables)
        }
    }

    func testRetiredAutoWipeCopyIsGone() throws {
        let tables = try localizationTables()
        let zh = tables["zh-Hant"] ?? [:]
        for retired in [
            "建立這個家庭的家長已刪除整個家庭，這台裝置上的家庭資料也一併清除了。",
            "這個家庭已被刪除，這台裝置上的家庭資料也一併清除了。",
            "保留並使用新代碼",
            "生成中…",
            "雲端與所有家人裝置上的這個家庭都會清除",
        ] {
            XCTAssertNil(zh[retired], retired)
        }
        for (_, value) in zh {
            XCTAssertFalse(value.contains("會在那台裝置下次開啟點點任務時刪除"), "WP1：遠端觸發的流程不再刪別人的旅行照片")
            XCTAssertFalse(value.contains("其他家人的裝置也會自動清除"), "WP1：其他家長的裝置不再自動清空")
        }
    }

    // MARK: - 5. 呼叫點結構

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
            throw XCTSkip("讀不到原始碼 \(relativePath)")
        }
        return text
    }

    /// `marker` 到下一個同層宣告之前的原始碼。
    private func section(from marker: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: marker), marker)
        let rest = text[start.upperBound...]
        let ends = ["\n    private func ", "\n    static func ", "\n    func ", "\n    private enum ", "\n    private var ",
                    "\n    @MainActor\n", "\n    // MARK: ", "\n    #if DEBUG\n"]
            .compactMap { rest.range(of: $0)?.lowerBound }
        return String(rest[..<(ends.min() ?? rest.endIndex)])
    }

    func testRemoteDeletionNeverWipesAutomatically() throws {
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertFalse(app.contains("wipeAllLocalDataDueToRemoteDelete"), "WP1 item 1：沒有無聲的自動清空")
        XCTAssertFalse(app.contains("modelContext.delete("), "ContentView 不刪任何一列")
        XCTAssertFalse(app.contains("deleteAllTravelData"))
        XCTAssertFalse(app.contains("wipeSharedZoneIfOwner"), "遠端觸發的流程一律不刪旅行共享 zone")
        XCTAssertTrue(app.contains("FamilyDeletedView(notice: notice)"))
        let handler = try section(from: "private func handleRemoteDeletion(", in: app)
        XCTAssertTrue(handler.contains("FamilyDeletedNotice(code: code, source: source).save()"))
        XCTAssertFalse(handler.contains("DeviceLocalWipe"), "清除只由使用者在頁面上選")

        let page = try source("KidHabitTracker/Views/Launch/FamilyDeletedView.swift")
        for forbidden in ["modelContext.delete", "wipePrivateZone", "wipeSharedZoneIfOwner", "markRemoteAsDeleted", "deleteAllTravelData"] {
            XCTAssertFalse(page.contains(forbidden), forbidden)
        }
        XCTAssertTrue(try section(from: "private func clearThisDevice(", in: page).contains("DeviceLocalWipe.armClearingLocalState()"),
                      "清除這台走重新開啟刪檔，不經鏡射傳出")
        XCTAssertTrue(try section(from: "private func keepDataAndLeave(", in: page).contains("FamilyDetach.keepDataAndLeave()"))
        XCTAssertTrue(page.contains("SettingsView.familyExportData("), "沿用設定頁的 JSON 匯出")
        XCTAssertTrue(page.contains("DiaryExportView()"), "日記備份入口")
    }

    func testFamilyCodeIsOnlyCreatedByAnExplicitAction() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertFalse(try section(from: "private func handleOnAppear(", in: settings).contains("generateFamilyCode"),
                       "WP1 item 4：設定頁不再自動產生家庭代碼")
        XCTAssertEqual(settings.components(separatedBy: "generateFamilyCode()").count - 1, 1)
        XCTAssertTrue(try section(from: "private func createNewFamilyCode(", in: settings).contains("syncService.generateFamilyCode()"),
                      "只有「建立新的家庭代碼」（確認後）會產生")
        let onboarding = try source("KidHabitTracker/Views/Launch/ProfilePickerView.swift")
        let seed = try XCTUnwrap(onboarding.range(of: "DataSeeder.seedInitialData("))
        let code = try XCTUnwrap(onboarding.range(of: "UserDefaults.standard.set(CloudKitSyncService.shared.generateFamilyCode(), forKey: \"familyCode\")"),
                                 "onboarding 建立家庭時就產生代碼")
        XCTAssertLessThan(seed.lowerBound, code.lowerBound)
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertFalse(app.contains("generateFamilyCode"), "遠端刪除後不再自動換新代碼")
    }

    func testFamilySyncAndTravelEngineHonorTheGate() throws {
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        XCTAssertTrue(try section(from: "func sync(family:", in: sync).contains("FamilySyncGate.allows(code: code)"))
        XCTAssertTrue(try section(from: "func syncAndWait(", in: sync).contains("FamilySyncGate.allows(code: code)"))
        XCTAssertTrue(try section(from: "private func performSync(", in: sync).contains("FamilySyncGate.allows(code: code)"))
        XCTAssertTrue(try section(from: "func remoteDeletionCheck(code:", in: sync).contains("guard FamilySyncGate.publicSyncConsented() else { return .notChecked }"),
                      "使用者親手關掉開關時連刪除檢查都不碰雲端；回「沒查」而不是「沒有標記」，才不會拿掉「已被刪除」頁")
        XCTAssertTrue(try section(from: "private func performRemoteDeletionCheck(", in: sync).contains("guard Self.isICloudSignedIn else { return .notChecked }"))
        let engine = try source("KidHabitTracker/Services/TravelShare/TravelShareEngine.swift")
        XCTAssertTrue(try section(from: "private func performCycle(", in: engine).contains("FamilyDeletedNotice.isBlocking(code: code)"))
        XCTAssertTrue(try section(from: "private func performCycle(", in: engine).contains("TravelShareSettings.isICloudSyncEnabled"))
    }

    func testRecordRecreationIsGuardedByThePinAndAFreshTombstoneCheck() throws {
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        let body = try section(from: "private func mayCreateFamilyRecord(", in: sync)
        XCTAssertTrue(body.contains("FamilyCreatorPin.pinned(code: code)"), "釘住的建立者是別人就不重建（審查 snapshot A8）")
        XCTAssertTrue(body.contains("performRemoteDeletionCheck(code: code).status == .none"), "資料記錄不在之後再查一次標記")
        let repair = try section(from: "func repairForeignDeletion(", in: sync)
        XCTAssertTrue(repair.contains("if writers.contains(pinned) { return .deletedByCreator }"), "建立者寫的標記不刪")
        XCTAssertTrue(repair.contains("me == pinned"), "只有釘住的建立者 Apple ID 能修復")
        XCTAssertFalse(repair.contains("wipe"), "修復不清任何資料")
    }

    func testSettingsJoinRequiresLeavingFirst() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let joinRows = try section(from: "private var inviteAndJoinRows: some View {", in: settings)
        XCTAssertTrue(joinRows.contains("showLeaveFirstAlert = true"))
        XCTAssertFalse(joinRows.contains("showJoinAlert = true"), "WP1 item 6：已有家庭時不能直接加入別的家庭")
        let join = try section(from: "private func performJoin(", in: settings)
        XCTAssertTrue(join.contains("guard familyCode.isEmpty else {"))
        XCTAssertTrue(join.contains("FamilyRejoinPolicy.looksLikeSameFamily("), "只能重新連結同一個家庭")
    }
}
