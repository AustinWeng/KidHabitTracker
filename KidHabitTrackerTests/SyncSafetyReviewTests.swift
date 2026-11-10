import XCTest
import SwiftData
@testable import KidHabitTracker

/// 第四輪審查（WP1–WP3 之後的兩路審查：資料安全 10 條、體驗合規 13 條，FAMILY_DELETE_1.16_SPEC 第十七節）：
///
/// 1. must：清除過的裝置（DeviceLocalWipe.arm 關了開關）重新加入或建立家庭後，家庭快照照常同步，
///    App 也不再叫使用者去打開開關（一打開就把私有庫的舊家庭匯回來）；打開前有確認。
/// 2. must：「這個家庭已被刪除」頁的匯出、離開、清除都要家長 PIN，另有不動資料的「稍後再說」。
/// 3. should：拿不到這台帳號時不下判斷；建立者修復一定先拿掉頁面；同一個 Apple ID 發出的刪除改用
///    sameAppleID 文案與「關閉 iCloud 同步並保留」；取消刪除遇到家庭已被刪不再自動清本機。
/// 4. nit：修復先重建再刪標記、匯出帶上等決定的小孩、文案修正、等待匯入頁有出口。
///
/// 全部不碰真 CloudKit；UserDefaults 用獨立 suite；View 與 CloudKit 的接線以原始碼結構檢查。
@MainActor
final class SyncSafetyReviewTests: XCTestCase {

    nonisolated(unsafe) private var defaults: UserDefaults!
    nonisolated(unsafe) private var suiteName: String!

    private let creatorID = "_1095e3d7creator"
    private let memberID = "_abcdef01member"

    override func setUpWithError() throws {
        suiteName = "SyncSafetyReviewTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - Helpers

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

    private func assertKeyLocalized(_ key: String, in tables: [String: [String: String]],
                                    file: StaticString = #filePath, line: UInt = #line) {
        for lang in Self.languages {
            XCTAssertFalse((tables[lang]?[key] ?? "").isEmpty, "key「\(key)」缺 \(lang)", file: file, line: line)
        }
    }

    /// runtime 值（String(localized:) 的結果）對回 key，再確認三語都有。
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

    private func tombstone(writtenBy writers: Set<String>) -> TombstoneLookup {
        .found(marker: nil, writers: writers)
    }

    // MARK: - 1. must：清除過的裝置重新加入後，家庭照常同步

    func testSyncGateSeparatesTheUsersChoiceFromTheClearFlow() {
        XCTAssertTrue(FamilySyncGate.publicSyncConsented(iCloudSyncEnabled: true, offAfterLeaving: false))
        XCTAssertTrue(FamilySyncGate.publicSyncConsented(iCloudSyncEnabled: false, offAfterLeaving: true),
                      "開關是清除這台時 App 關的：家庭快照（公開庫）照常同步")
        XCTAssertFalse(FamilySyncGate.publicSyncConsented(iCloudSyncEnabled: false, offAfterLeaving: false),
                       "使用者親手關掉＝只存本機（審查 destructive A10 照舊）")
        XCTAssertTrue(FamilySyncGate.allows(code: "K7Q2M9XH4P", iCloudSyncEnabled: false, offAfterLeaving: true, deletedNotice: nil))
        XCTAssertFalse(FamilySyncGate.allows(code: "K7Q2M9XH4P", iCloudSyncEnabled: false, offAfterLeaving: true,
                                             deletedNotice: FamilyDeletedNotice(code: "K7Q2M9XH4P", source: .creator)),
                       "停在「已被刪除」頁時照樣停手")
        XCTAssertFalse(FamilySyncGate.allows(code: "", iCloudSyncEnabled: false, offAfterLeaving: true, deletedNotice: nil))
    }

    func testAClearedDeviceThatRejoinsKeepsSyncingWithoutTurningOnMirroring() throws {
        // 1. 「離開家庭並清除這台裝置」：arm 關開關、記「App 關的」。
        defaults.set("4EE7QP", forKey: "familyCode")
        DeviceLocalWipe.arm(in: defaults)
        XCTAssertEqual(defaults.object(forKey: TravelShareSettings.iCloudSyncKey) as? Bool, false)
        XCTAssertTrue(defaults.bool(forKey: DeviceLocalWipe.iCloudOffNoticeKey))
        // 2. 重新開啟：開資料庫前刪檔。
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SyncSafetyReviewTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = DeviceLocalWipe.performIfPending(
            primaryURL: dir.appendingPathComponent("KidHabitTracker.store"),
            travelURL: dir.appendingPathComponent("Travel.store"),
            defaults: defaults
        )
        XCTAssertEqual(defaults.object(forKey: TravelShareSettings.iCloudSyncKey) as? Bool, false, "主 store 以 .none 開，不匯入舊家庭")
        XCTAssertTrue(defaults.bool(forKey: DeviceLocalWipe.iCloudOffNoticeKey))
        // 3. Onboarding 用同一個代碼加入（或建立新家庭）。
        defaults.set("4EE7QP", forKey: "familyCode")
        XCTAssertTrue(FamilySyncGate.allows(code: "4EE7QP", defaults: defaults),
                      "審查 must：以前這裡是 false——清除過的裝置重新加入後完全不同步")
        // 4. 之後使用者自己打開（設定頁清掉旗標）再親手關掉 → 才是「只存本機」。
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        defaults.set(false, forKey: DeviceLocalWipe.iCloudOffNoticeKey)
        defaults.set(false, forKey: TravelShareSettings.iCloudSyncKey)
        XCTAssertFalse(FamilySyncGate.allows(code: "4EE7QP", defaults: defaults))
    }

    func testNothingTellsAClearedDeviceToTurnOnMirroring() throws {
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        XCTAssertTrue(try section(from: "static var syncPausedMessage", in: sync).contains("FamilySyncGate.publicSyncConsented()"),
                      "開關是 App 關的：設定頁不顯示「iCloud 同步已關閉，這台不會和其他家人同步」")
        XCTAssertTrue(try section(from: "func remoteDeletionCheck(code:", in: sync).contains("guard FamilySyncGate.publicSyncConsented() else { return .notChecked }"))
        let onboarding = try source("KidHabitTracker/Views/Launch/ProfilePickerView.swift")
        XCTAssertTrue(onboarding.contains("@AppStorage(DeviceLocalWipe.iCloudOffNoticeKey) private var iCloudOffAfterLeaving = false"))
        XCTAssertTrue(onboarding.contains("Text(iCloudOffAfterLeaving\n"), "加入分頁：App 關的開關不叫使用者去打開")
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertTrue(try section(from: "private func resolveFamilyRoleIfNeeded(", in: settings).contains("FamilySyncGate.publicSyncConsented()"))
    }

    func testTurningOnICloudSyncAsksFirst() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertTrue(settings.contains("Toggle(isOn: iCloudSyncToggleBinding)"), "稽核 mirror A3 fix (3)")
        let binding = try section(from: "private var iCloudSyncToggleBinding: Binding<Bool> {", in: settings)
        XCTAssertTrue(binding.contains("if newValue && !iCloudSyncEnabled {\n                    showEnableICloudConfirm = true"))
        XCTAssertTrue(settings.contains("Button(\"打開\") { iCloudSyncEnabled = true }"))
        let cleared = SettingsView.enableICloudSyncMessage(offAfterLeaving: true)
        let manual = SettingsView.enableICloudSyncMessage(offAfterLeaving: false)
        XCTAssertNotEqual(cleared, manual)
        XCTAssertTrue(cleared.contains("兩個家庭"), "要說清楚會把舊家庭帶回來")
        XCTAssertTrue(cleared.contains("不需要打開"), "家庭同步不需要這個開關")
        XCTAssertTrue(manual.contains("兩個家庭"))
    }

    // MARK: - 2. must：「這個家庭已被刪除」頁要家長 PIN

    func testDeletedPageActionsRequireTheParentPIN() throws {
        XCTAssertTrue(FamilyDeletedView.Action.clear.requiresFreshPIN, "清除每次都要 PIN（同設定頁）")
        for action in [FamilyDeletedView.Action.exportFamily, .diaryBackup, .keep] {
            XCTAssertFalse(action.requiresFreshPIN, "\(action)")
        }
        XCTAssertEqual(FamilyDeletedView.Action.clear.pinPrompt, SettingsView.pinPrompt(for: .leaveAndClearThisDevice))

        let page = try source("KidHabitTracker/Views/Launch/FamilyDeletedView.swift")
        for action in ["exportFamily", "diaryBackup", "keep", "clear"] {
            XCTAssertTrue(page.contains("request(.\(action))"), "\(action) 走 PIN 閘門")
        }
        let request = try section(from: "private func request(", in: page)
        XCTAssertTrue(request.contains("if parentVerified && !action.requiresFreshPIN {"))
        XCTAssertTrue(request.contains("sheet = .pin(action)"))
        // 1.17.6 D-P1-1：改掛共用的持久化 PIN 閘（守的事不變：每個動作前一定有 PIN 閘）。
        XCTAssertTrue(page.contains("ParentPINGateSheet(family: family, subtitle: action.pinPrompt"))
        XCTAssertFalse(page.contains("VerifyDeletePINView("))
        // 確認框只能從 PIN 之後的 perform 打開。
        let perform = try section(from: "private func perform(", in: page)
        for flag in ["confirmClear = true", "confirmLeave = true", "sheet = .diaryBackup"] {
            XCTAssertEqual(page.components(separatedBy: flag).count - 1, 1, flag)
            XCTAssertTrue(perform.contains(flag), flag)
        }
        XCTAssertTrue(perform.contains("case .exportFamily: exportFamilyData()"))
        XCTAssertEqual(page.components(separatedBy: "exportFamilyData()").count - 1, 2, "只有定義與 perform 兩處")
        // 「稍後再說」不動資料、不需要 PIN。
        let later = try section(from: "private var laterCard: some View {", in: page)
        XCTAssertTrue(later.contains("onLater()"))
        XCTAssertFalse(later.contains("request("))
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertTrue(app.contains("FamilyDeletedView(notice: notice) { deletedPageDeferred = true }"))
        XCTAssertTrue(app.contains("@State private var deletedPageDeferred = false"), "只在這次開啟有效，不寫 UserDefaults")
        XCTAssertTrue(try section(from: "private var blockingDeletedNotice: FamilyDeletedNotice? {", in: app).contains("!deletedPageDeferred"))
    }

    // MARK: - 3. should：判斷與頁面狀態

    func testAnUnknownAccountWithATombstoneIsNotAVerdict() {
        for me in [nil, ""] as [String?] {
            let check = RemoteDeletionCheck.evaluate(
                tombstone: tombstone(writtenBy: [memberID]), familyRecord: .missing, pinnedCreator: creatorID, currentUserName: me
            )
            XCTAssertEqual(check, .notChecked, "userRecordID 暫時拿不到：不判 deletedUnverified、不存頁面")
            XCTAssertEqual(FamilyDeletedPageUpdate.after(check), .keep)
        }
        // 沒有標記時不需要帳號。
        let none = RemoteDeletionCheck.evaluate(tombstone: .missing, familyRecord: nil, pinnedCreator: creatorID, currentUserName: nil)
        XCTAssertEqual(none.status, .none)
        XCTAssertEqual(FamilyDeletedPageUpdate.after(none), .clear)
    }

    func testCreatorRepairAlwaysRetiresTheDeletedPageFirst() throws {
        // 建立者的裝置先前被誤判、存下了頁面；這次判定 repairAsCreator。
        let check = RemoteDeletionCheck.evaluate(
            tombstone: tombstone(writtenBy: [memberID]), familyRecord: .missing, pinnedCreator: creatorID, currentUserName: creatorID
        )
        XCTAssertEqual(check.status, .deletedUnverified)
        XCTAssertTrue(check.currentUserIsPinnedCreator)
        XCTAssertEqual(RemoteDeletionReaction.decide(status: check.status, currentUserIsPinnedCreator: true), .repairAsCreator)
        XCTAssertEqual(FamilyDeletedPageUpdate.after(check), .clear)
        // 頁面在的時候閘門是關的（修復與重建都會被擋）；拿掉之後才開。
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        FamilyDeletedNotice(code: "4EE7QP", source: .unverified).save(in: defaults)
        XCTAssertFalse(FamilySyncGate.allows(code: "4EE7QP", defaults: defaults))
        FamilyDeletedNotice.clear(in: defaults)
        XCTAssertTrue(FamilySyncGate.allows(code: "4EE7QP", defaults: defaults))

        let ignored = RemoteDeletionCheck.evaluate(
            tombstone: tombstone(writtenBy: [memberID]), familyRecord: .found, pinnedCreator: creatorID, currentUserName: creatorID
        )
        XCTAssertEqual(FamilyDeletedPageUpdate.after(ignored), .clear)

        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        let handler = try section(from: "private func handleRemoteDeletion(", in: app)
        let update = try XCTUnwrap(handler.range(of: "switch FamilyDeletedPageUpdate.after(check) {"))
        let repair = try XCTUnwrap(handler.range(of: "repairForeignDeletion(code: code)"))
        XCTAssertLessThan(update.lowerBound, repair.lowerBound, "先拿掉頁面，再修復")
    }

    func testPageUpdateMatrix() {
        let cases: [(RemoteDeletionCheck, FamilyDeletedPageUpdate)] = [
            (.notDeleted, .clear),
            (.notChecked, .keep),
            (RemoteDeletionCheck(status: .creatorDeletionPending, currentUserIsPinnedCreator: false), .clear),
            (RemoteDeletionCheck(status: .ignoredNotByCreator, currentUserIsPinnedCreator: false), .clear),
            (RemoteDeletionCheck(status: .deletedByCreator, currentUserIsPinnedCreator: false), .show(.creator)),
            (RemoteDeletionCheck(status: .deletedByCreator, currentUserIsPinnedCreator: true), .show(.sameAppleID)),
            (RemoteDeletionCheck(status: .deletedUnverified, currentUserIsPinnedCreator: false), .show(.unverified)),
            (RemoteDeletionCheck(status: .deletedUnverified, currentUserIsPinnedCreator: false, writtenByCurrentAppleID: true), .show(.sameAppleID)),
            (RemoteDeletionCheck(status: .deletedUnverified, currentUserIsPinnedCreator: true), .clear),
        ]
        for (check, expected) in cases {
            XCTAssertEqual(FamilyDeletedPageUpdate.after(check), expected, "\(check)")
        }
    }

    func testADeletionFromThisAppleIDUsesTheSameAppleIDPage() {
        // B 的孩子 iPad：和按刪除的 1.13 成員 B 同一個 Apple ID，不是建立者。
        let childPad = RemoteDeletionCheck.evaluate(
            tombstone: tombstone(writtenBy: [memberID]), familyRecord: .missing, pinnedCreator: creatorID, currentUserName: memberID
        )
        XCTAssertEqual(childPad.status, .deletedUnverified)
        XCTAssertTrue(childPad.writtenByCurrentAppleID)
        XCTAssertEqual(FamilyDeletedPageUpdate.after(childPad), .show(.sameAppleID))
        // 事故原型：建立者的第二支手機（同一個 Apple ID）按刪除，主手機看到的。
        let mainPhone = RemoteDeletionCheck.evaluate(
            tombstone: tombstone(writtenBy: [creatorID]), familyRecord: .missing, pinnedCreator: creatorID, currentUserName: creatorID
        )
        XCTAssertEqual(mainPhone.status, .deletedByCreator)
        XCTAssertEqual(FamilyDeletedPageUpdate.after(mainPhone), .show(.sameAppleID))
        // 別的 Apple ID 的家長。
        let otherParent = RemoteDeletionCheck.evaluate(
            tombstone: tombstone(writtenBy: [creatorID]), familyRecord: .missing, pinnedCreator: creatorID, currentUserName: memberID
        )
        XCTAssertFalse(otherParent.writtenByCurrentAppleID)
        XCTAssertEqual(FamilyDeletedPageUpdate.after(otherParent), .show(.creator))

        XCTAssertEqual(FamilyDeletedNotice.source(for: .deletedUnverified, currentUserIsPinnedCreator: false, writtenByCurrentAppleID: true), .sameAppleID)
        XCTAssertEqual(FamilyDeletedNotice.source(for: .deletedByCreator, currentUserIsPinnedCreator: false, writtenByCurrentAppleID: true), .sameAppleID)
        XCTAssertNil(FamilyDeletedNotice.source(for: .ignoredNotByCreator, currentUserIsPinnedCreator: false, writtenByCurrentAppleID: true))
    }

    func testTheSameAppleIDPageNeverClaimsTheDataIsSafe() {
        let reassurance = String(localized: "這台裝置上的資料都還在，App 沒有清除任何東西。你可以先匯出備份，再決定要保留這台的資料，或清除這台裝置。")
        let same = FamilyDeletedNotice(code: "4EE7QP", source: .sameAppleID)
        XCTAssertFalse(same.paragraphs.contains(reassurance), "同一個 Apple ID 的刪除會經鏡射傳過來")
        XCTAssertTrue(same.mayBeClearedByICloud)
        XCTAssertTrue(same.paragraphs.joined().contains(same.keepButtonTitle), "說明裡點名的按鈕要和真的按鈕同名")
        for source in [FamilyDeletedNotice.Source.creator, .unverified] {
            let notice = FamilyDeletedNotice(code: "4EE7QP", source: source)
            XCTAssertEqual(notice.paragraphs.last, reassurance, "\(source)")
            XCTAssertFalse(notice.mayBeClearedByICloud)
            XCTAssertNotEqual(notice.keepButtonTitle, same.keepButtonTitle)
        }
        XCTAssertTrue(FamilyDeletedNotice(code: "4EE7QP", source: .unverified).paragraphs.count == 3,
                      "無法確認是誰刪的：多一段「建立家庭的裝置可能會恢復」")
    }

    func testKeepConfirmationCarriesTheCodeOnlyWhenItStillWorks() {
        let unverified = FamilyDeletedNotice(code: "4EE7QP", source: .unverified).keepConfirmMessage
        XCTAssertTrue(unverified.contains("4EE7QP"), "離開後這台不再保存代碼：要在確認時寫出來")
        let creator = FamilyDeletedNotice(code: "4EE7QP", source: .creator).keepConfirmMessage
        XCTAssertFalse(creator.contains("4EE7QP"), "建立者刪除：原本的代碼已經不能用")
        XCTAssertFalse(creator.contains(String(localized: "輸入原本的家庭代碼")))
        let same = FamilyDeletedNotice(code: "4EE7QP", source: .sameAppleID)
        XCTAssertNotEqual(same.keepConfirmTitle, FamilyDeletedNotice(code: "4EE7QP", source: .creator).keepConfirmTitle)
        XCTAssertNotEqual(same.keepFootnote, FamilyDeletedNotice(code: "4EE7QP", source: .creator).keepFootnote)
    }

    func testKeepAndStopSyncingTurnsOffMirroringButNotTheFamilyConsent() {
        defaults.set("4EE7QP", forKey: "familyCode")
        defaults.set(true, forKey: TravelShareSettings.iCloudSyncKey)
        FamilyRoleStore.set(.member, in: defaults)
        FamilyDeletedNotice(code: "4EE7QP", source: .sameAppleID).save(in: defaults)

        FamilyDetach.keepDataAndStopSyncing(in: defaults)

        XCTAssertNil(defaults.string(forKey: "familyCode"))
        XCTAssertNil(FamilyRoleStore.stored(in: defaults))
        XCTAssertNil(FamilyDeletedNotice.pending(in: defaults))
        XCTAssertEqual(defaults.object(forKey: TravelShareSettings.iCloudSyncKey) as? Bool, false, "下次啟動主 store 以 .none 開，不再匯入刪除")
        XCTAssertTrue(defaults.bool(forKey: DeviceLocalWipe.iCloudOffNoticeKey), "App 關的：之後重新加入時家庭照常同步")
        XCTAssertTrue(FamilySyncGate.publicSyncConsented(defaults: defaults))
        XCTAssertFalse(DeviceLocalWipe.isPending(in: defaults), "保留＝不排清除")
        XCTAssertTrue(FamilyDetach.consumeRelaunchPending(in: defaults))
        XCTAssertFalse(FamilyDetach.consumeRelaunchPending(in: defaults), "旗標只用一次")
    }

    func testKeepAndStopSyncingIsWired() throws {
        let page = try source("KidHabitTracker/Views/Launch/FamilyDeletedView.swift")
        let keep = try section(from: "private func keepDataAndLeave(", in: page)
        XCTAssertTrue(keep.contains("if notice.mayBeClearedByICloud {\n            FamilyDetach.keepDataAndStopSyncing()"))
        XCTAssertFalse(keep.contains("DeviceLocalWipe"), "保留不排清除")
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertTrue(app.contains("} else if detachRelaunchPending {\n                KeepDataRelaunchView()"))
        let factory = try XCTUnwrap(app.range(of: "if FamilyDetach.consumeRelaunchPending() {"))
        let readSwitch = try XCTUnwrap(app.range(of: "let iCloudEnabled = UserDefaults.standard.object(forKey: \"iCloudSyncEnabled\") as? Bool ?? true"))
        XCTAssertLessThan(factory.lowerBound, readSwitch.lowerBound, "在讀開關、建容器之前")
        XCTAssertTrue(try section(from: "private func handleRemoteDeletion(", in: app).contains("!isHaltedForRelaunch"))
    }

    // MARK: - 3. should：取消刪除遇到家庭已被刪

    func testCancelWithTheFamilyGoneClassifiesWhoDeletedIt() {
        XCTAssertEqual(WholeFamilyDeletionCancelResult.forMissingFamilyRecord(tombstoneWriters: [creatorID], pinnedCreator: creatorID),
                       .alreadyDeleted, "這台自己的刪除已生效")
        XCTAssertEqual(WholeFamilyDeletionCancelResult.forMissingFamilyRecord(tombstoneWriters: [memberID], pinnedCreator: creatorID),
                       .deletedByOther, "別的裝置（例如 1.13 的成員）刪的：建立者可以用本機資料重建")
        XCTAssertEqual(WholeFamilyDeletionCancelResult.forMissingFamilyRecord(tombstoneWriters: [memberID], pinnedCreator: nil),
                       .alreadyDeleted, "沒有釘住的建立者可比對：不重建")
        XCTAssertEqual(WholeFamilyDeletionCancelResult.forMissingFamilyRecord(tombstoneWriters: [], pinnedCreator: ""), .alreadyDeleted)
        XCTAssertTrue(WholeFamilyDeletionCancelResult.alreadyDeleted.offersKeepOrDeleteLocal)
        for result in [WholeFamilyDeletionCancelResult.restored, .deletedByOther, .failed] {
            XCTAssertFalse(result.offersKeepOrDeleteLocal, "\(result)")
        }
        let all: [WholeFamilyDeletionCancelResult] = [.restored, .alreadyDeleted, .deletedByOther, .failed]
        XCTAssertEqual(Set(all.map(\.message)).count, 4)
        XCTAssertFalse(WholeFamilyDeletionCancelResult.alreadyDeleted.message.contains("一併清除"), "不再宣告會自動清本機")
    }

    func testCancelNeverDeletesLocalDataOnItsOwn() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertFalse(settings.contains("deletesLocalOnDismiss"))
        let alerts = try section(from: "private var listWithFamilyDeletionAlerts: some View {", in: settings)
        XCTAssertTrue(alerts.contains("Button(\"保留這台的資料\") {"))
        XCTAssertTrue(alerts.contains("Button(\"刪除這台的資料\", role: .destructive) {"))
        XCTAssertTrue(alerts.contains("Button(\"好\", role: .cancel) { wholeFamilyDeletionInfo = nil }"),
                      "只有「好」的提示框按下去不做任何事")
        let keep = try section(from: "private func keepLocalDataAfterCloudDeletion(", in: settings)
        XCTAssertTrue(keep.contains("FamilyDetach.keepDataAndLeave()"))
        for forbidden in ["deleteLocalData", "modelContext.delete", "wipePrivateZone"] {
            XCTAssertFalse(keep.contains(forbidden), forbidden)
        }
        let verify = try section(from: "private func verifyAndCancelWholeFamilyDeletion(", in: settings)
        XCTAssertTrue(verify.contains("case .deletedByOther:"))
        XCTAssertFalse(verify.contains("finishLocalDeletionAfterCloudDeletion"), "撤回的路徑不直接刪本機")
        XCTAssertTrue(try section(from: "private func repairAfterCancelledWholeFamilyDeletion(", in: settings)
            .contains("syncService.repairForeignDeletion("))
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        XCTAssertTrue(try section(from: "func cancelWholeFamilyDeletion(", in: sync)
            .contains("WholeFamilyDeletionCancelResult.forMissingFamilyRecord("))
    }

    // MARK: - 4. nit

    func testRepairRebuildsBeforeDeletingTheTombstone() throws {
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        let repair = try section(from: "func repairForeignDeletion(", in: sync)
        let rebuild = try XCTUnwrap(repair.range(of: "mode: .creatorRestore"))
        // 1.17 第 3 個 PR：CloudKit 讀寫改走 gateway，字面值跟著改；斷言語意不變
        // （刪除標記仍然在 `mode: .creatorRestore` 重建之後，而且整段只有 1 次刪除呼叫）。
        let delete = try XCTUnwrap(repair.range(of: "gateway.deleteRecord(name: tombstoneName)"))
        XCTAssertLessThan(rebuild.lowerBound, delete.lowerBound, "先重建再刪標記：沒有「沒標記也沒記錄」的空檔")
        XCTAssertEqual(repair.components(separatedBy: "deleteRecord(").count - 1, 1)
        XCTAssertTrue(try section(from: "private func performRemoteDeletionCheck(", in: sync).contains("RemoteDeletionCheck.evaluate("))
    }

    func testFamilyExportKeepsChildrenWaitingForADecision() throws {
        let schema = Schema([
            Family.self, UserProfile.self, TaskTemplate.self,
            TaskAssignment.self, TaskInstance.self, Reward.self,
            RewardRedemption.self, StreakRecord.self, Achievement.self,
            LevelDefinition.self, GrowthRecord.self, PenaltyRecord.self,
            DiaryEntry.self,
            TravelTrip.self, TravelPlace.self, TravelPhoto.self,
        ])
        let container = try ModelContainer(for: schema,
                                           configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        let context = container.mainContext
        let family = Family(name: "測試家庭", parentPIN: "0000")
        context.insert(family)
        let elder = UserProfile(family: family, name: "哥哥", role: .child, avatarName: "figure.child")
        let younger = UserProfile(family: family, name: "妹妹", role: .child, avatarName: "figure.child")
        context.insert(elder)
        context.insert(younger)
        try context.save()

        let previous = PendingChildDeletions.ids()
        PendingChildDeletions.replace(with: [elder.id])
        defer { PendingChildDeletions.replace(with: previous) }

        // 上傳到家庭的快照照舊排除（WP2），備份要帶走。
        let upload = FamilySnapshotData(from: family, profiles: [elder, younger])
        XCTAssertEqual(Set(upload.children.compactMap(\.id)), [younger.id])
        let data = try XCTUnwrap(SettingsView.familyExportData(family: family, profiles: [elder, younger]))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(FamilySnapshotData.self, from: data)
        XCTAssertEqual(Set(backup.children.compactMap(\.id)), [elder.id, younger.id], "另一台刪除、等決定的小孩也在備份裡")
    }

    func testCopyFixes() throws {
        // 建立新的家庭代碼：同 Apple ID 的裝置不會「兩邊不互相同步」。
        XCTAssertFalse(SettingsView.newFamilyCodeMessage.contains("兩邊之後不會互相同步"))
        XCTAssertTrue(SettingsView.newFamilyCodeMessage.contains(String(localized: "輸入原本的家庭代碼")))
        // 沒有家庭代碼時的刪除列。
        XCTAssertEqual(SettingsView.deletionTitle(for: .leaveAndClearThisDevice, role: .member, hasFamilyCode: false),
                       String(localized: "清除這台裝置的資料"))
        XCTAssertEqual(SettingsView.deletionTitle(for: .leaveAndClearThisDevice, role: .member),
                       String(localized: "離開家庭並清除這台裝置"))
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertTrue(settings.contains("title: Self.deletionTitle(for: action, role: effectiveRole, hasFamilyCode: hasFamilyCodeForDeletion),"))
        // 旅行共享等待：說清楚誰去哪裡按什麼。
        let waiting = TravelShareUIText.phaseText(.waitingForOwner)
        XCTAssertTrue(waiting.contains(String(localized: "開始共享")) && waiting.contains(String(localized: "旅行回憶")), waiting)
        // 決定卡：不承諾一定恢復到其他裝置。
        let card = try source("KidHabitTracker/Views/Parent/PendingChildDeletionCard.swift")
        XCTAssertFalse(card.contains("會恢復到其他裝置"))
        XCTAssertTrue(card.contains("Label(\"保留\", systemImage: \"arrow.uturn.backward\")"))
        // 刪除整個家庭：舊版裝置可能直接清除。
        let sheet = try source("KidHabitTracker/Views/Parent/DeleteWholeFamilySheet.swift")
        XCTAssertTrue(sheet.contains("還在用舊版的裝置可能會直接清除"))
        // 選人頁：隱藏的小孩有一句說明。
        // 1.17 第 4 批把選人頁拆成 styledContent／legacyContent 兩個 ViewBuilder，
        // 這段的縮排跟著變淺——斷言改成不綁縮排（要的是「有這個條件、有這句話」）。
        let picker = try source("KidHabitTracker/Views/Launch/ProfilePickerView.swift")
        XCTAssertTrue(picker.contains("if hasHiddenChildren {"))
        XCTAssertTrue(picker.contains("Text(\"有小孩等家長在「家長管理」確認\")"))
    }

    func testTravelPageSaysWhenTheTravelStoreIsInMemory() throws {
        let view = try source("KidHabitTracker/Views/Parent/Travel/TravelMemoryView.swift")
        XCTAssertTrue(view.contains("TravelStoreHealth.of(modelContext.container) == .inMemory"))
        XCTAssertTrue(view.contains("if travelStoreUnavailable {"), "頁面本身有提示")
        XCTAssertTrue(view.contains(".disabled(families.isEmpty || travelStoreUnavailable)"), "新增會被擋（新增的也不會保存）")
        XCTAssertTrue(view.contains(".disabled(travelStoreUnavailable)"), "空狀態的新增按鈕也擋")
        assertKeyLocalized("旅行資料暫時無法開啟，這次新增的內容不會保存，請重新開啟 App。", in: try localizationTables())
    }

    func testImportWaitHasAnExit() throws {
        XCTAssertGreaterThanOrEqual(ICloudImportWaitingView.skipDelay, .seconds(5))
        XCTAssertLessThan(ICloudImportWaitingView.skipDelay, .seconds(ICloudImportGate.timeout), "出口要比逾時早出現")
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertTrue(app.contains("ICloudImportWaitingView { importWait = .gaveUp }"), "按下後進 Onboarding 並帶出 gaveUpNote")
    }

    func testImportWaitScreenshotShortcutIsDebugOnly() throws {
        let view = try source("KidHabitTracker/Views/Launch/ICloudImportWaitingView.swift")
        let debugBlock = view.components(separatedBy: "#if DEBUG").dropFirst().first?
            .components(separatedBy: "#else").first ?? ""
        XCTAssertTrue(debugBlock.contains("arguments.contains(\"-screenshotImportWaitSkip\")"))
        XCTAssertTrue(view.contains("#else\n    @State private var showSkip = false\n    #endif"))
        XCTAssertTrue(view.contains("try await Task.sleep(for: Self.skipDelay)"),
                      "正式版仍依正常延遲提供出口")
    }

    // MARK: - 三語

    func testAllFourthRoundCopyExistsInThreeLanguages() throws {
        let tables = try localizationTables()
        var runtime: [String] = [
            WholeFamilyDeletionCancelResult.alreadyDeleted.message,
            WholeFamilyDeletionCancelResult.deletedByOther.message,
            SettingsView.newFamilyCodeMessage,
            SettingsView.enableICloudSyncMessage(offAfterLeaving: true),
            SettingsView.enableICloudSyncMessage(offAfterLeaving: false),
            SettingsView.deletionTitle(for: .leaveAndClearThisDevice, role: .unknown, hasFamilyCode: false),
            TravelShareUIText.phaseText(.waitingForOwner),
            FamilyDeletedView.Action.clear.pinPrompt,
            FamilyDeletedView.Action.keep.pinPrompt,
        ]
        for source in FamilyDeletedNotice.Source.allCases {
            let notice = FamilyDeletedNotice(code: "X", source: source)
            runtime += notice.paragraphs + [notice.keepButtonTitle, notice.keepConfirmTitle, notice.keepFootnote]
            if source != .unverified { runtime.append(notice.keepConfirmMessage) }
        }
        for text in Set(runtime) {
            assertLocalized(text, in: tables)
        }
        let keys = [
            "這台裝置上的資料會留著，但不再和其他家人同步。原本的家庭代碼是 %@，請先記下來：家庭恢復後可以在「設定」輸入它重新連結，也可以建立新的家庭代碼。",
            "關閉同步並保留",
            "稍後再說",
            "先不決定：這台可以照常使用，但不會和其他家人同步；下次開啟 App 時會再顯示這一頁。",
            "先不等了，直接開始",
            "請把點點任務完全關閉，再重新開啟，這台就會停止 iCloud 同步，資料會留在這台裝置。",
            "重新開啟之前，iCloud 仍可能把刪除同步到這台，請盡快重新開啟。",
            "打開 iCloud 同步？",
            "打開",
            "保留這台的資料",
            "刪除這台的資料",
            "離開家庭或清除資料時已關閉這台的 iCloud 同步，避免影響使用同一個 Apple ID 的其他裝置。家庭代碼的同步不受影響，這台照常和其他家人同步，只是這台的資料不會同步到使用同一個 Apple ID 的其他裝置。重新打開 iCloud 同步後，這個 Apple ID 在 iCloud 上原本的資料（可能包含原本家庭的資料）會回到這台。",
            "有小孩等家長在「家長管理」確認",
            "這台在離開家庭時關閉了「啟用 iCloud 同步」。加入後仍會照常和其他家人同步，只是這台的資料不會同步到使用同一個 Apple ID 的其他裝置；不需要為了加入家庭打開它。",
            "刪除的話，這台上「%@」的日記（含錄音與照片）與成長紀錄也會一起刪除；保留的話，「%@」會回到這台的畫面，這台同步上傳後，其他裝置也會跟著恢復。",
            "「%@」會回到這台的畫面；這台同步上傳後，家裡的其他裝置也會跟著恢復。",
            "其他家長已更新到最新版的裝置會看到「這個家庭已被刪除」，由他們決定保留或清除那台裝置上的資料（還在用舊版的裝置可能會直接清除）；存在另一位家長 iCloud 的共享旅行照片，也由對方自行處理。",
            "在電腦上打開這一頁，錄音可以直接播放。在 iPhone、iPad 上請打開 media 資料夾，點錄音檔就能聽（檔名是日期＋日記開頭）。",
            "這個 Apple ID 已在「設定」App 刪除點點任務的 iCloud 資料，旅行共享已暫停，不會自動重新上傳。這台裝置的旅行回憶都還在；要重新開始共享，請按「重新同步」。",
        ]
        for key in keys {
            assertKeyLocalized(key, in: tables)
        }
        // 帶插值的 key：en／ja 都要保留兩個位置參數。
        let twoArgs = "刪除的話，這台上「%@」的日記（含錄音與照片）與成長紀錄也會一起刪除；保留的話，「%@」會回到這台的畫面，這台同步上傳後，其他裝置也會跟著恢復。"
        for lang in ["en", "ja"] {
            let value = tables[lang]?[twoArgs] ?? ""
            XCTAssertTrue(value.contains("%1$@") && value.contains("%2$@"), "\(lang)：\(value)")
        }
        // 口吻：不指向另一位家長。
        for lang in Self.languages {
            for key in keys {
                let value = tables[lang]?[key] ?? ""
                XCTAssertFalse(value.contains("另一位家長刪除") || value.contains("other parent deleted"), value)
            }
        }
    }

    func testRetiredCopyIsGone() throws {
        let zh = try localizationTables()["zh-Hant"] ?? [:]
        for retired in [
            "雲端上的家庭已經刪除，無法取消。這台裝置上的家庭資料也會一併清除。",
            "這台裝置上的資料會留著，但不再和其他家人同步。之後可以在「設定」輸入原本的家庭代碼，或建立新的家庭代碼。",
            "保留（會恢復到其他裝置）",
            "等待另一位家長開啟 App 完成共享",
            "這個 Apple 帳號已在「設定」App 刪除點點任務的 iCloud 資料，旅行共享已暫停，不會自動重新上傳。這台裝置的旅行回憶都還在；要重新開始共享，請按「重新同步」。",
        ] {
            XCTAssertNil(zh[retired], retired)
        }
    }
}
