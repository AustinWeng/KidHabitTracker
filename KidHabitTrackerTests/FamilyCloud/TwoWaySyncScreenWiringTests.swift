import XCTest
@testable import KidHabitTracker

/// 1.17 PR7 驗收（必修 3／4／5／6、指示 5、建議 1／2／7／9）：「服務層做好了、畫面呼叫點是 0」的接線。
///
/// PR7_VERDICT 的核心發現是「零件全綠卻沒有接到畫面」——所以這裡除了純函式，還用原始碼比對把
/// **呼叫點本身**釘住（沿用 `SyncSafetyReviewTests`／`MemberDepartureTests` 的做法）：拿掉任何一個
/// 呼叫點都會翻紅。行為（同步那一側）在 `MemberRouteTests` 5f 與 `FamilyMembersFlowTests` 4b。
///
/// | 判定項 | 這裡的測試 |
/// |---|---|
/// | 必修 3 暱稱：設定頁列＋§6 畫面都呼叫 `MemberRecordLabel.set` | `testNicknameHasTwoScreenCallSites` |
/// | 實測前必修 B：這台裝置的名稱（建立者路線的列、兩個寫入點讀同一個 key、不寫真實裝置名、路徑三語一致） | `testCreatorDeviceNameRowIsWiredAndTheSystemNameIsNeverWritten` |
/// | 必修 4 備份：`PreActivationBackup.files` 有畫面呼叫點、§6 寫的路徑＝設定頁實際的列 | `testPreActivationBackupsAreReachableAtThePathTheReviewScreenNames` |
/// | 必修 5 §6 自動跳出（ParentTabView）、設定頁共用同一個呈現者、過時註解更新 | `testActivationReviewIsPresentedByParentTabViewNotTheAppBranchTree` |
/// | 必修 6 表格每一列都有畫面 | `testEveryNoticeInTheVerdictTableIsRenderedBySettings` |
/// | 指示 5 已被移出頁跟著風格走 | `testRemovedFromFamilyPageFollowsTheVisualStyle` |
/// | 建議 1 手動同步多跑的那一輪只在雙向路線 | `testManualCheckOnlySyncsOnATwoWayRoute` |
/// | 建議 2 footer、建議 9 §3.6 那一句 | `testFooterAndDeletionSheetOnlyChangeWhenTwoWaySyncIsOn` |
/// | 建議 7 VoiceOver | `testVoiceOverFixesAreInPlace` |
/// | 新文案三語齊全 | `testNewStringsAreLocalizedInEnglishAndJapanese` |
@MainActor
final class TwoWaySyncScreenWiringTests: XCTestCase {

    // MARK: - 必修 3：暱稱

    func testNicknameHasTwoScreenCallSites() throws {
        let views = try source("KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift")
        let row = try body(of: "struct MemberNicknameRow: View {", in: views, until: "\n}\n")
        XCTAssertTrue(row.contains("MemberRecordLabel.set(draft, code: code)"), "設定頁那一列存暱稱")
        XCTAssertTrue(row.contains("draft = stored ?? \"\""), "預設空白：不自動帶入裝置名稱或 Apple ID 名稱（§2.4）")
        XCTAssertFalse(row.contains("UIDevice"), "§2.4：不拿裝置名稱來填")

        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertTrue(settings.contains("if syncService.twoWaySyncRoute == .member, !syncService.memberRemovedFromFamily {\n                MemberNicknameRow(code: familyCode, onSaved: syncAfterEdit)"),
                      "成員路線才有、存好就同步一輪")

        let review = try source("KidHabitTracker/Views/Parent/MemberActivationView.swift")
        XCTAssertTrue(review.contains("MemberRecordLabel.set(trimmed, code: coordinator.code)"), "§6 畫面也能取")
        // 雙向開啟 WP-Q：按鈕拆進 struct（512 KB 堆疊），動作留在父層的 `startTwoWaySync`。
        let start = try XCTUnwrap(review.range(of: "saveNicknameIfChanged()\n        Task { await coordinator.activate("),
                                  "開始之前先存：④ 寫記錄時就帶上")
        XCTAssertNotNil(start)
        XCTAssertTrue(review.contains("onStart: startTwoWaySync,"), "「我知道了，開始雙向同步」接的是同一個動作")
        XCTAssertFalse(review.contains("UIDevice"))

        // 規格 §2.4 的服務層：寫記錄時讀的就是這一個 key。
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        XCTAssertTrue(sync.contains("label: MemberRecordLabel.stored(code: code)"))
    }

    // MARK: - 實測前必修 B：這台裝置的名稱（建立者路線）

    /// 「完整資料存在『X』」的 X 只來自建立者自己取的名字：設定頁那一列（建立者路線才有）存、兩個寫
    /// `vaultDeviceName` 的地方（偵測那一輪、［刪除］掛鉤）讀同一個 key；真實裝置名一行都不寫。
    /// 「最近刪除」頁尾與隱私頁講的路徑＝設定頁實際的區塊與列（三語都成立）。
    func testCreatorDeviceNameRowIsWiredAndTheSystemNameIsNeverWritten() throws {
        let views = try source("KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift")
        let row = try body(of: "struct CreatorDeviceNameRow: View {", in: views, until: "\n}\n")
        XCTAssertTrue(row.contains("CreatorDeviceLabel.set(draft, code: code)"), "設定頁那一列存名字")
        XCTAssertTrue(row.contains("draft = stored ?? \"\""), "預設空白：不自動帶入裝置名稱或 Apple ID 名稱")
        XCTAssertTrue(row.contains("title: CreatorDeviceNameText.title,"))
        XCTAssertFalse(row.contains("UIDevice"), "不拿裝置名稱來填")

        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertTrue(settings.contains("if syncService.twoWaySyncRoute == .creator {\n                CreatorDeviceNameRow(code: familyCode)"),
                      "建立者路線才有（開關關閉時 twoWaySyncRoute 永遠 nil → 一行都不長）")
        XCTAssertEqual(settings.components(separatedBy: "CreatorDeviceNameRow(").count - 1, 1, "只有一個入口")
        let parent = try body(of: "private var parentSection: some View {", in: settings, until: "\n    }\n")
        XCTAssertTrue(parent.contains("CreatorDeviceNameRow(code: familyCode)"), "在「家長帳號共享」區")
        XCTAssertTrue(parent.contains("DoodleSectionHeader(text: String(localized: \"家長帳號共享\"))"))

        // 服務層：兩個寫 vaultDeviceName 的地方都讀這一個 key；非註解的程式碼裡沒有 `UIDevice.current.name`。
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        XCTAssertTrue(sync.contains("let vaultDeviceName = CreatorDeviceLabel.stored(code: code)"))
        XCTAssertTrue(sync.contains("vaultDeviceName: vaultDeviceName, now: now)"))
        let hooks = try source("KidHabitTracker/Services/PendingChildDeletion.swift")
        XCTAssertTrue(hooks.contains("CreatorDeviceLabel.stored(code: code, in: defaults)"))
        for (name, text) in [("CloudKitSyncService", sync), ("PendingChildDeletion", hooks),
                             ("DeletionVault", try source("KidHabitTracker/Services/FamilyCloud/DeletionVault.swift"))] {
            let codeLines = text.components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            XCTAssertFalse(codeLines.contains { $0.contains("UIDevice.current.name") }, "\(name)：不寫真實裝置名")
        }

        // 「最近刪除」頁尾接上提示；隱私頁換成新的說法、舊的那句拿掉。
        let recent = try source("KidHabitTracker/Views/Parent/RecentDeletionsView.swift")
        XCTAssertTrue(recent.contains("Text(CreatorDeviceNameText.recentDeletionsHint)"))
        let privacy = try source("KidHabitTracker/Views/Parent/FamilySyncPrivacyView.swift")
        XCTAssertFalse(privacy.contains("執行偵測的裝置名稱"), "舊說法（寫的是偵測那台的裝置名稱）拿掉")
        XCTAssertTrue(privacy.contains("「這台裝置的名稱」"))

        // 路徑一致：提示與隱私頁提到的名稱＝設定頁實際的區塊與列（zh-Hant 原文與 en／ja 翻譯都成立）。
        let hintKey = "在建立家庭的 Apple ID 上的每台裝置，到「設定 → 家長帳號共享 → 這台裝置的名稱」取個名字，之後的刪除紀錄就會寫明完整資料存在哪一台。"
        let privacyKey = "刪除紀錄會包含你替存有完整資料的那台裝置取的名字（「這台裝置的名稱」，沒取就不寫），方便你找到那台裝置；不會寫入裝置本身的名稱或 Apple ID 名稱。"
        XCTAssertEqual(CreatorDeviceNameText.recentDeletionsHint, String(localized: String.LocalizationValue(hintKey)))
        for lproj in ["en", "ja"] {
            let bundle = try XCTUnwrap(Bundle(path: try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"))))
            func text(_ key: String) -> String { bundle.localizedString(forKey: key, value: "MISSING", table: nil) }
            let title = text("這台裝置的名稱")
            XCTAssertNotEqual(title, "MISSING", lproj)
            for part in [text("設定"), text("家長帳號共享"), title] {
                XCTAssertTrue(text(hintKey).contains(part), "\(lproj) 頁尾路徑缺「\(part)」：\(text(hintKey))")
            }
            XCTAssertTrue(text(privacyKey).contains(title), "\(lproj) 隱私頁的名稱和列標題一致")
            XCTAssertEqual(text("刪除紀錄會包含執行偵測的裝置名稱，方便你找到存有完整資料的那台裝置。"), "MISSING",
                           "\(lproj)：舊的隱私句已沒有呼叫點，catalog 也拿掉（不留孤兒 key）")
        }
        for part in ["設定", "家長帳號共享", "這台裝置的名稱"] {
            XCTAssertTrue(hintKey.contains(part), part)
        }
        XCTAssertTrue(privacyKey.contains("這台裝置的名稱"))
    }

    // MARK: - 必修 4：§6 的備份檔

    func testPreActivationBackupsAreReachableAtThePathTheReviewScreenNames() throws {
        // §6 畫面寫的路徑＝設定頁實際的那一列（同一組字串，任何一個語言都成立）。
        XCTAssertTrue(MemberActivationView.backupHint.contains(PreActivationBackupsView.title))
        XCTAssertTrue(MemberActivationView.backupHint.contains(String(localized: "設定")))
        XCTAssertTrue(MemberActivationView.backupHint.contains(String(localized: "資料管理")),
                      "列在「資料管理」區")
        XCTAssertFalse(MemberActivationView.backupHint.contains(String(localized: "匯出家庭資料")),
                       "舊路徑（那一列匯出的是現在的資料，不是備份）不能再出現")

        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let data = try body(of: "private var dataSection: some View {", in: settings, until: "\n    // MARK: ")
        XCTAssertTrue(data.contains("if !preActivationBackups.isEmpty {\n                preActivationBackupsRow"))
        XCTAssertTrue(data.contains("DoodleSectionHeader(text: String(localized: \"資料管理\"))"))
        XCTAssertTrue(settings.contains("title: PreActivationBackupsView.title,"), "列標題共用同一個字串")
        XCTAssertTrue(settings.contains("PreActivationBackupsView(entries: preActivationBackups)"))
        XCTAssertTrue(settings.contains("preActivationBackups = PreActivationBackupEntry.load()"),
                      "事件驅動讀目錄（不在 body 裡碰檔案）")
        let views = try source("KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift")
        XCTAssertTrue(views.contains("PreActivationBackup.files(in: directory)"), "PreActivationBackup.files 有畫面呼叫點")
        XCTAssertTrue(views.contains("ShareLink(item: entry.url)"), "§6.2：設定頁可以分享這個檔案")
    }

    /// 讀目錄的那一層：新的排前面、只收 .json。
    func testBackupEntriesAreListedNewestFirst() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TwoWaySyncScreenWiringTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(PreActivationBackupEntry.load(in: directory).isEmpty, "沒啟用過＝一份都沒有＝設定頁不長那一列")

        let older = try PreActivationBackup.write(Data("{}".utf8), code: "TESTCODE01",
                                                  now: Date(timeIntervalSince1970: 1_800_000_000), in: directory)
        let newer = try PreActivationBackup.write(Data("{\"a\":1}".utf8), code: "TESTCODE01",
                                                  now: Date(timeIntervalSince1970: 1_800_086_400), in: directory)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000)],
                                              ofItemAtPath: older.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_086_400)],
                                              ofItemAtPath: newer.path)
        try Data().write(to: directory.appendingPathComponent("note.txt"))

        let entries = PreActivationBackupEntry.load(in: directory)
        XCTAssertEqual(entries.map(\.url.lastPathComponent), [newer.lastPathComponent, older.lastPathComponent])
        XCTAssertEqual(entries.first?.byteCount, 7)
    }

    // MARK: - 必修 5：§6 自動跳出

    func testActivationReviewIsPresentedByParentTabViewNotTheAppBranchTree() throws {
        let tabs = try source("KidHabitTracker/Views/Parent/ParentTabView.swift")
        XCTAssertTrue(tabs.contains(".fullScreenCover(isPresented: $appState.showMemberActivationReview,"),
                      "ParentTabView 呈現（不擋小孩端）")
        XCTAssertTrue(tabs.contains("MemberActivationView(family: family, profiles: allProfiles,"))
        XCTAssertTrue(tabs.contains(".onChange(of: syncService.memberNeedsActivationReview) { _, needsReview in\n            if needsReview { presentMemberActivationReviewIfNeeded() }"),
                      "旗標翻成 true 的那一刻自動跳出")
        let present = try body(of: "private func presentMemberActivationReviewIfNeeded() {", in: tabs, until: "\n    }\n")
        for gate in ["syncService.memberNeedsActivationReview,",
                     "!syncService.memberRemovedFromFamily,",
                     "!appState.memberActivationReviewDismissedThisSession,",
                     "!showForcedPINSetup,"] {
            XCTAssertTrue(present.contains(gate), gate)
        }
        let finish = try body(of: "private func finishMemberActivationReview() {", in: tabs, until: "\n    }\n")
        XCTAssertTrue(finish.contains("appState.memberActivationReviewDismissedThisSession = true"),
                      "關過一次這次開 App 就不再自動跳（R7）")

        // 設定頁共用同一個呈現者，不再自己掛一個 cover（兩個 cover 會疊在一起）。
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertFalse(settings.contains("MemberActivationView("), "設定頁只切旗標")
        XCTAssertFalse(settings.contains("showActivationReview"))
        XCTAssertEqual(settings.components(separatedBy: "openActivationReview()").count - 1, 3,
                       "定義一處＋「開始檢視」鈕＋常駐列")
        XCTAssertFalse(settings.contains("正式全螢幕接線在後續"), "過時註解（SettingsView:1019）")

        // App 分支樹只剩 DEBUG 截圖入口；正式的呈現不在這裡。
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        XCTAssertFalse(app.contains("接線在第 7 個 PR"), "過時註解（KidHabitTrackerApp:386）")
        let hook = try body(of: "private var memberActivationScreenshotFamily: Family? {", in: app, until: "\n    }\n")
        XCTAssertTrue(hook.contains("#if DEBUG"), "App 分支樹的入口只在 DEBUG")

        // 被移出的那一輪要把旗標收掉（否則保留離線副本後回到家長分頁會自動跳出）。
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        let removed = try XCTUnwrap(sync.range(of: "if status == MemberRosterStatus.removed {"))
        let clear = try XCTUnwrap(sync.range(of: "if memberNeedsActivationReview { memberNeedsActivationReview = false }",
                                             range: removed.upperBound..<sync.endIndex))
        let retire = try XCTUnwrap(sync.range(of: "await retireMemberRecord(code: code, me: me, reason: .removed)",
                                              range: removed.upperBound..<sync.endIndex))
        XCTAssertLessThan(clear.lowerBound, retire.lowerBound)
    }

    // MARK: - 1.17.1 第二輪（M1）：小孩端入口

    /// 純邏輯：旗標為真、沒有被移出、有家庭與代碼 → 小孩端總覽要顯示橫幅；任一條件不成立就不顯示
    /// （開關關閉時旗標恆為 false，橫幅一次都不會出現）。
    func testChildHomeShowsTheActivationBannerWhenThisDeviceNeedsTheReview() {
        XCTAssertTrue(ChildActivationBannerModel.shouldShow(needsReview: true, removedFromFamily: false,
                                                            hasFamily: true, familyCode: "ABC123"))
        XCTAssertFalse(ChildActivationBannerModel.shouldShow(needsReview: false, removedFromFamily: false,
                                                             hasFamily: true, familyCode: "ABC123"),
                       "不需要檢視（含開關關閉）不顯示")
        XCTAssertFalse(ChildActivationBannerModel.shouldShow(needsReview: true, removedFromFamily: true,
                                                             hasFamily: true, familyCode: "ABC123"),
                       "被移出另有全螢幕頁")
        XCTAssertFalse(ChildActivationBannerModel.shouldShow(needsReview: true, removedFromFamily: false,
                                                             hasFamily: false, familyCode: "ABC123"))
        XCTAssertFalse(ChildActivationBannerModel.shouldShow(needsReview: true, removedFromFamily: false,
                                                             hasFamily: true, familyCode: ""))
    }

    /// 接線：小孩端總覽掛入口；入口讀服務的旗標、先過家長 PIN、再開**同一個** `MemberActivationView`，
    /// 收起時同步一輪並記「這次開 App 關過」（家長區不再重複自動跳出）。
    func testChildHomeBannerLeadsThroughThePINToTheSameReviewScreen() throws {
        let today = try source("KidHabitTracker/Views/Child/TodayView.swift")
        XCTAssertTrue(today.contains(".modifier(ChildActivationEntry())"), "小孩端總覽頂部有入口")
        let review = try source("KidHabitTracker/Views/Parent/MemberActivationView.swift")
        let entry = try body(of: "struct ChildActivationEntry: ViewModifier {", in: review, until: "\n}\n")
        XCTAssertTrue(entry.contains("needsReview: syncService.memberNeedsActivationReview,"))
        XCTAssertTrue(entry.contains("ParentPINGateSheet("), "先過家長 PIN")
        XCTAssertTrue(entry.contains("MemberActivationView(family: family, profiles: allProfiles,"), "沿用家長端同一個檢視")
        XCTAssertTrue(entry.contains("@Environment(\\.doodleTheme) private var theme"), "配色跟著 doodleTheme")
        XCTAssertTrue(entry.contains("appState.memberActivationReviewDismissedThisSession = true"))
        XCTAssertTrue(entry.contains("syncService.sync("), "收起後同步一輪")
    }

    // MARK: - 必修 6：判定表格每一列

    func testEveryNoticeInTheVerdictTableIsRenderedBySettings() throws {
        let views = try source("KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift")
        let notices = try body(of: "struct TwoWaySyncNoticesView: View {", in: views, until: "\n}\n")
        // 1.17.1 第二輪（D）：「超過 90 天沒能傳回」換成「建立家庭的裝置已超過 N 天沒同步」（那些事件仍會送出）；
        // （L2）建立者 outbox 過期也在同步卡提示。
        for property in ["memberRecordDiagnostic", "memberCreatorQuiet", "memberSkippedStarEvents",
                         "creatorMembersNeedingUpgrade", "creatorStoppedAbsorbing", "creatorRefusedAtCapacity",
                         "creatorExpiredStarEvents"] {
            XCTAssertTrue(notices.contains("syncService.\(property)"), property)
        }
        XCTAssertFalse(notices.contains("syncService.memberExpiredStarEvents"), "假警報不再出現（F2）")
        XCTAssertTrue(notices.contains("syncService.acknowledgeSkippedStarEvents()"))
        // 1.17.1 第二輪（審查 P3-9）：建立者 L2 的「outbox 過期」那一列仍用［知道了］→ acknowledgeExpiredStarEvents()
        // （040aff0 合併時連同成員那一列的斷言一起被拿掉了）。
        let expiredRow = try XCTUnwrap(notices.range(of: "if syncService.creatorExpiredStarEvents > 0 {"))
        let acknowledge = try XCTUnwrap(notices.range(of: "syncService.acknowledgeExpiredStarEvents()",
                                                      range: expiredRow.upperBound..<notices.endIndex))
        let nextRow = notices.range(of: "\n            if ", range: expiredRow.upperBound..<notices.endIndex)
        XCTAssertLessThan(acknowledge.lowerBound, nextRow?.lowerBound ?? notices.endIndex,
                          "［知道了］就在建立者過期那一列")

        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let card = try body(of: "private var syncStatusCard: some View {", in: settings, until: "\n    }\n")
        XCTAssertTrue(card.contains("if TwoWaySyncNoticesView.hasAny(syncService) {\n                TwoWaySyncNoticesView()"),
                      "同步狀態卡下方")
        // §7.3 S12（上一輪已接）：「雙向同步暫停中」仍在第一順位。
        XCTAssertTrue(settings.contains("if let onHold = syncService.memberPausedStarEvents {"))
        // §4.7 最後一條：舊版裝置清單（建立者路線才有）。
        XCTAssertTrue(settings.contains("if syncService.twoWaySyncRoute == .creator, !legacyWriters.isEmpty {\n                LegacyWritersCard(writers: legacyWriters)"))
        XCTAssertTrue(settings.contains("legacyWriters = familyCode.isEmpty ? [] : LegacyOverwriteStore.recentWriters(code: familyCode)"))
        // §3.2 (b) 也出現在「家庭成員」頁。
        let members = try source("KidHabitTracker/Views/Parent/FamilyMembersView.swift")
        XCTAssertTrue(members.contains("TwoWaySyncNoticeText.membersNeedUpgrade(syncService.creatorMembersNeedingUpgrade)"))
        // 服務層的來源都有人寫。
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        XCTAssertTrue(sync.contains("creatorRefusedAtCapacity = outcome.plan.result.refusedAtCapacity.count"))
        // 1.17.3（H4-4 3c）：呼叫多帶第三個參數 `knownChildIds`（本機的小孩），只比對前段。
        XCTAssertTrue(sync.contains("pruneResolvedMemberOutbox(code: code, extras: gate.extras,"))
        XCTAssertTrue(sync.contains("noteMemberOutboxNotices(code: code, extras: gate.extras)"))
    }

    /// 新服務一輪都沒跑（或開關關閉）＝一句提示都沒有，同步狀態卡連間距都不多。
    func testNoticesAreEmptyForAFreshServiceAndTextsAreStable() {
        let service = CloudKitSyncService(gateway: FakeFamilyCloudGateway())
        XCTAssertFalse(TwoWaySyncNoticesView.hasAny(service))
        XCTAssertNil(service.twoWaySyncRoute)
        service.creatorStoppedAbsorbing = true
        XCTAssertTrue(TwoWaySyncNoticesView.hasAny(service))
        service.creatorStoppedAbsorbing = false
        service.creatorMembersNeedingUpgrade = 2
        XCTAssertTrue(TwoWaySyncNoticesView.hasAny(service))
        XCTAssertEqual(TwoWaySyncNoticeText.membersNeedUpgrade(2),
                       String(localized: "有 2 位家長用的點點任務比這台新，要把這台更新到最新版，才能合併他們的修改。"))
        XCTAssertEqual(TwoWaySyncNoticeText.appliedSetFull(3),
                       String(localized: "已套用的星星變動紀錄到達上限，有 3 筆新的星星變動暫停套用（仍保留在各裝置上，不會遺失）。"))
    }

    // MARK: - 指示 5：已被移出頁跟著風格

    func testRemovedFromFamilyPageFollowsTheVisualStyle() throws {
        let page = try source("KidHabitTracker/Views/Launch/RemovedFromFamilyView.swift")
        XCTAssertTrue(page.contains("@Environment(\\.visualStyle) private var visualStyle"))
        XCTAssertTrue(page.contains(".environment(\\.parentUIStyle, visualStyle.parentUIStyle)"),
                      "不在 ParentTabView 裡：自己注入，經典簡約才會走原生")
        XCTAssertTrue(page.contains(".background { DoodlePaperBackground() }"))
        XCTAssertFalse(page.contains("Color.appBackground"), "固定底色會讓三種風格長得一樣")
        XCTAssertFalse(page.contains(".font(.title2.bold())"))
        XCTAssertFalse(page.contains(".font(.body)"))
        XCTAssertFalse(page.contains(".font(.footnote)"))
        // 經典簡約注入的就是原生分支；手繪塗鴉和 B／C 一樣注入 `.doodle`，走 1.16 手繪路。
        XCTAssertEqual(VisualStyle.classic.parentUIStyle, .classic)
        XCTAssertEqual(VisualStyle.candy.parentUIStyle, .doodle)
        XCTAssertEqual(VisualStyle.doodle.parentUIStyle, .doodle)

        let review = try source("KidHabitTracker/Views/Parent/MemberActivationView.swift")
        XCTAssertTrue(review.contains(".environment(\\.parentUIStyle, visualStyle.parentUIStyle)"), "建議 3：§6 畫面同款")
        XCTAssertFalse(review.contains("Color.appBackground"))
        XCTAssertFalse(review.contains(".font(.title2.bold())"))
    }

    // MARK: - 建議 1／2／9：開關關閉時與 1.16 一字不差

    func testManualCheckOnlySyncsOnATwoWayRoute() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let check = try body(of: "private func runSyncCheck() {", in: settings, until: "\n    }\n")
        XCTAssertTrue(check.contains("if syncService.twoWaySyncRoute != nil, let family = families.primary {\n            syncService.sync("),
                      "1.16 的「立即同步並檢查狀態」只 flush＋抓診斷；多跑的那一輪只在雙向路線")
        XCTAssertEqual(check.components(separatedBy: "syncService.sync(").count - 1, 1)
    }

    func testFooterAndDeletionSheetOnlyChangeWhenTwoWaySyncIsOn() throws {
        XCTAssertEqual(SettingsView.parentSectionFooter(twoWaySyncActive: false),
                       String(localized: "將「家庭代碼」傳給另一位家長，對方在 App 中輸入代碼即可加入。建立家庭的裝置所做的變更會自動同步給其他家長；用代碼加入的家長所做的修改，目前只保存在自己的裝置。"),
                       "開關關閉：1.16 的原句")
        let on = SettingsView.parentSectionFooter(twoWaySyncActive: true)
        XCTAssertNotEqual(on, SettingsView.parentSectionFooter(twoWaySyncActive: false))
        XCTAssertFalse(on.contains("即時"), "鐵則 3：不寫即時")

        // 成員還在等建立者更新、或還沒做 §6 時，「修改只保存在自己的裝置」仍是事實：照舊 1.16 原句。
        let page = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertTrue(page.contains("DoodleSectionFooter(text: Self.parentSectionFooter(twoWaySyncActive: twoWayFooterActive))"))
        let footerGate = try body(of: "private var twoWayFooterActive: Bool {", in: page, until: "\n    }\n")
        for condition in ["case .creator?:", "!syncService.memberWaitingForCreatorUpgrade",
                          "!syncService.memberNeedsActivationReview", "!syncService.memberRemovedFromFamily"] {
            XCTAssertTrue(footerGate.contains(condition), condition)
        }

        let sheet = try source("KidHabitTracker/Views/Parent/DeleteWholeFamilySheet.swift")
        XCTAssertTrue(sheet.contains("var twoWaySyncActive: Bool = false"))
        XCTAssertTrue(sheet.contains("if twoWaySyncActive {\n                        Text(\"其他家長手機上的點點任務下次開啟時，會刪除他們留在雲端的同步資料。\")"))
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        XCTAssertTrue(settings.contains("twoWaySyncActive: syncService.twoWaySyncRoute == .creator"))
    }

    // MARK: - 建議 7：VoiceOver

    func testVoiceOverFixesAreInPlace() throws {
        let members = try source("KidHabitTracker/Views/Parent/FamilyMembersView.swift")
        let active = try body(of: "private func activeCard(_ member: FamilyRosterPayload.Member) -> some View {",
                              in: members, until: "\n    }\n")
        XCTAssertTrue(active.contains(".accessibilityValue(displayLabel(member))"), "［移除］念出是移除誰")
        XCTAssertFalse(active.hasSuffix(".accessibilityElement(children: .combine)"),
                       "整張卡不再合併（［移除］按鈕會被吃掉）")
        XCTAssertFalse(active.contains(".doodleShadowOffsetPadding()\n        .accessibilityElement(children: .combine)"))

        let cards = try source("KidHabitTracker/Views/Parent/SyncConfirmationCardsView.swift")
        XCTAssertTrue(cards.contains(".accessibilityLabel(String(localized: \"略過「\\(name)」的 \\(group.events.count) 筆\"))"))
        XCTAssertTrue(cards.contains(".accessibilityLabel(String(localized: \"套用「\\(name)」的 \\(group.events.count) 筆\"))"))
        let header = try body(of: "private func cardHeader(icon: String, fill: Color, title: String) -> some View {",
                              in: cards, until: "\n    }\n")
        XCTAssertTrue(header.contains(".accessibilityHidden(true)"), "標頭不先念 SF Symbol 名稱")
    }

    // MARK: - 實測前必修第二輪（建議二、三）：覆寫卡住的提示、ext 那一行

    /// 同步卡：存了覆寫、閘門判斷不了開關時顯示原因與［清除開關覆寫］（家長 PIN 之後才清）；
    /// 同步實驗室：舊的 `record:` 那一行換成 ext 那一行（含讀取時間），重開被擋下時有說明。
    /// 新服務（一輪都沒跑）三個狀態都是初始值——開關從沒開過、也沒存覆寫的裝置，同步卡一格都不多。
    func testOverrideStallAndExtLineAreWired() throws {
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let card = try body(of: "private var syncStatusCard: some View {", in: settings, until: "\n    }\n")
        XCTAssertTrue(card.contains("if let stall = syncService.debugOverrideStall {"))
        XCTAssertTrue(card.contains("showClearOverridePIN = true"))
        // 實測前必修第三輪：清除之前先講後果（建立者裝置會把記錄寫成關、之後要先加 generation 才能再強制開啟）。
        XCTAssertTrue(card.contains("Text(Self.clearOverrideReopenNote)"))
        let noteAt = try XCTUnwrap(card.range(of: "Text(Self.clearOverrideReopenNote)")).lowerBound
        let buttonAt = try XCTUnwrap(card.range(of: "showClearOverridePIN = true")).lowerBound
        XCTAssertLessThan(noteAt, buttonAt, "說明在［清除開關覆寫］按鈕之前")
        XCTAssertTrue(SettingsView.clearOverrideReopenNote.contains("generation"))
        XCTAssertTrue(settings.contains("syncService.clearDebugOverride()"))
        XCTAssertTrue(settings.contains("subtitle: String(localized: \"清除開關覆寫需要家長同意，請輸入家長 PIN。\")"))
        let lab = try source("KidHabitTracker/Views/Parent/SyncLabView.swift")
        XCTAssertTrue(lab.contains("diagnosticRow(Self.extLine(syncService.lastFamilySwitchReading))"))
        XCTAssertTrue(lab.contains("if syncService.switchReopenBlocked {"))
        XCTAssertFalse(lab.contains("diagnosticRow(\"record: "), "舊格式 `record:` 已換成 ext 那一行")
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        XCTAssertTrue(sync.contains("let stall = debugOverrideContext.stall()"))

        let fresh = CloudKitSyncService(gateway: FakeFamilyCloudGateway())
        XCTAssertNil(fresh.debugOverrideStall)
        XCTAssertFalse(fresh.switchReopenBlocked)
        XCTAssertNil(fresh.lastFamilySwitchReading)
    }

    // MARK: - 新文案三語

    func testNewStringsAreLocalizedInEnglishAndJapanese() throws {
        let keys = [
            "資料太大，無法傳回。這台的修改仍保留在這台裝置。",
            "雲端暫時無法接收，已保留在這台，之後會再試。",
            "這台的暱稱",
            "給這台取個暱稱",
            "建立家庭的手機上的家長會用這個名字認出這台，例如「媽媽的 iPhone」。不會自動帶入裝置名稱或 Apple ID 名稱。",
            "例如：媽媽的 iPhone",
            "有 %lld 位家長用的點點任務比這台新，要把這台更新到最新版，才能合併他們的修改。",
            "家庭資料快要超過雲端單筆記錄的上限，暫停合併其他家長的修改（修改仍保留在他們的裝置上，不會遺失）。",
            "已套用的星星變動紀錄到達上限，有 %lld 筆新的星星變動暫停套用（仍保留在各裝置上，不會遺失）。",
            "家裡有裝置還在使用舊版的點點任務",
            "建立家庭的 Apple ID 上，最近 30 天有舊版裝置寫過家庭資料。舊版寫回時可能蓋掉剛套用的星星變動；收到小孩的刪除時，也會立刻永久刪除，包括日記。",
            "舊版裝置",
            "請把家裡所有裝置更新到最新版。",
            "雙向同步前的備份",
            "移除前會自動存一份備份檔，可以在「設定 → 資料管理 → 雙向同步前的備份」找到。",
            "開始雙向同步之前，這台自動存下的完整家庭資料。可以分享給自己保存；要把被移除的修改拿回來，用「匯入家庭資料」選這個檔案（匯入是合併，較新的變更為準，不會整批覆蓋）。",
            "目前沒有備份檔。",
            "分享",
            "%lld 份",
            "將「家庭代碼」傳給另一位家長，對方在 App 中輸入代碼即可加入。雙向同步開啟時，用代碼加入的家長所做的修改，會在建立家庭的那支手機合併後同步給全家，通常需要幾分鐘到幾小時。",
            "略過「%@」的 %lld 筆",
            "套用「%@」的 %lld 筆",
            "其他家長手機上的點點任務下次開啟時，會刪除他們留在雲端的同步資料。",
            // 上一輪已進 catalog、這一輪才接上畫面的三條（判定：「已經翻譯好的字串沒有任何呼叫點」）。
            "有 %lld 筆星星變動超過 90 天沒能傳回，已不再嘗試。",
            "家長略過了 %lld 筆星星變動，這些星星不會加進家庭資料。",
            "最後寫入：%@",
            // 實測前必修 B：這台裝置的名稱（設定頁列、輸入框、「最近刪除」頁尾、隱私頁）。
            "這台裝置的名稱",
            "同一個 Apple ID 的其他裝置會在「最近刪除」用這個名字，告訴你完整資料存在哪一台。名字會寫進之後的刪除紀錄、存放在雲端；不會自動帶入裝置名稱或 Apple ID 名稱。",
            "例如：爸爸的 iPad",
            "在建立家庭的 Apple ID 上的每台裝置，到「設定 → 家長帳號共享 → 這台裝置的名稱」取個名字，之後的刪除紀錄就會寫明完整資料存在哪一台。",
            "刪除紀錄會包含你替存有完整資料的那台裝置取的名字（「這台裝置的名稱」，沒取就不寫），方便你找到那台裝置；不會寫入裝置本身的名稱或 Apple ID 名稱。",
            // 實測前必修第二輪：覆寫卡住的提示（同步卡）、重開被擋下與 ext 那一行（同步實驗室）。
            "清除開關覆寫",
            "清除開關覆寫需要家長同意，請輸入家長 PIN。",
            "這台設定了同步實驗室的開關覆寫，但讀不到 App 的安裝資訊（TestFlight 或 Xcode），無法判斷開關，這台的家庭同步已暫停。請確認網路正常後重新開啟 App；一直這樣的話，按「清除開關覆寫」恢復一般同步。",
            "這台設定了同步實驗室的開關覆寫，但讀不到這台的 Apple ID，無法判斷開關，這台的家庭同步已暫停。請確認已登入 iCloud、網路正常後重新開啟 App；一直這樣的話，按「清除開關覆寫」恢復一般同步。",
            "家庭記錄在開關關閉之後還沒換過世代，開關不會重新打開。要重新打開，先在 CloudKit Console 把 appconfig-v1 的 generation 加 1，再按「立刻重讀開關」。",
            "ext：這次開 App 還沒讀到家庭記錄",
            "ext：雲端沒有這個家庭的記錄",
            "ext：記錄上沒有擴充欄位（開關從沒開過）",
            "讀取時間：%@",
            // 實測前必修第三輪：［清除開關覆寫］的後果（同步卡）。
            "清除之後，如果這台是建立家庭的裝置、而遠端開關是關，家庭記錄會被寫成關；之後要再「強制開啟」，必須先在 CloudKit Console 把 appconfig-v1 的 generation 加 1。",
        ]
        for lproj in ["en", "ja"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"), lproj)
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
                XCTAssertNotEqual(value, "MISSING", "\(lproj) 缺：\(key)")
                XCTAssertNotEqual(value, key, "\(lproj) 還是中文原文：\(key)")
            }
        }
        // 舊的 §6 路徑已經沒有呼叫點，catalog 也拿掉了（不留會誤導翻譯的孤兒 key）。
        let en = try XCTUnwrap(Bundle(path: try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))))
        let old = "移除前會自動存一份備份檔，可以在「設定 → 匯出家庭資料」找到。"
        XCTAssertEqual(en.localizedString(forKey: old, value: "MISSING", table: nil), "MISSING")
    }

    // MARK: - 雙向開啟 G1：總覽「有裝置想同步修改」橫幅

    /// 名單上等待允許、家長還沒在「家庭成員」頁按過決定的成員才算；一台寫暱稱（沒取就是「未命名的裝置」，
    /// 和核准卡同一句）、兩台以上寫台數。開關關閉（`creatorRoster` 是 nil）或沒有人在等 → nil（一格都不長）。
    ///
    /// 負向對照：`MemberJoinRequestSummary.pending` 不扣掉決定佇列裡的成員 → 這一支必紅（按了允許、還沒送出的那台
    /// 仍然出現在橫幅上）。
    func testMemberRequestSummaryCountsPendingMembersWithoutAQueuedDecision() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func member(_ id: String, _ status: String, label: String? = nil) -> FamilyRosterPayload.Member {
            FamilyRosterPayload.Member(memberId: id, recordName: "family-X-m-\(id)", label: label,
                                       status: status, firstSeenAt: now)
        }
        XCTAssertNil(MemberJoinRequestSummary.pending(in: nil, queuedMemberIds: []), "開關關閉：沒有名單")
        XCTAssertNil(MemberJoinRequestSummary.pending(
            in: FamilyRosterPayload(members: [member("a", MemberRosterStatus.active, label: "iPad")]),
            queuedMemberIds: []), "沒有人在等")

        let one = MemberJoinRequestSummary.pending(
            in: FamilyRosterPayload(members: [member("a", MemberRosterStatus.pending, label: "小倢的 iPad"),
                                              member("b", MemberRosterStatus.active, label: "iPhone")]),
            queuedMemberIds: [])
        XCTAssertEqual(one, MemberJoinRequestSummary(count: 1, singleLabel: "小倢的 iPad"))
        XCTAssertEqual(one?.title, String(localized: "「\("小倢的 iPad")」想同步修改"))
        let unnamed = MemberJoinRequestSummary.pending(
            in: FamilyRosterPayload(members: [member("a", MemberRosterStatus.pending, label: "")]), queuedMemberIds: [])
        XCTAssertEqual(unnamed?.title, String(localized: "「\(String(localized: "未命名的裝置"))」想同步修改"))

        let two = FamilyRosterPayload(members: [member("a", MemberRosterStatus.pending, label: "iPad"),
                                                member("c", MemberRosterStatus.pending),
                                                member("d", MemberRosterStatus.removed)])
        XCTAssertEqual(MemberJoinRequestSummary.pending(in: two, queuedMemberIds: []),
                       MemberJoinRequestSummary(count: 2, singleLabel: nil))
        XCTAssertEqual(MemberJoinRequestSummary(count: 2, singleLabel: nil).title,
                       String(localized: "有 \(2) 台裝置想同步修改"))
        XCTAssertEqual(MemberJoinRequestSummary.pending(in: two, queuedMemberIds: ["c"]),
                       MemberJoinRequestSummary(count: 1, singleLabel: "iPad"), "按了允許、還沒送出的不算")
        XCTAssertNil(MemberJoinRequestSummary.pending(in: two, queuedMemberIds: ["a", "c"]))
    }

    /// 接線：總覽 VStack 裡有橫幅（獨立 struct，走 `DashboardBannerContent` 的四種風格畫法）；點了切到「設定」分頁、
    /// 由 `SettingsView` 推「家庭成員」（`pendingFamilyMembersPush`，設定頁建好沒建好都接得到）；新文案三語齊全。
    func testMemberRequestBannerOpensFamilyMembersFromTheDashboard() throws {
        let dashboard = try source("KidHabitTracker/Views/Parent/DashboardView.swift")
        XCTAssertTrue(dashboard.contains("if let request = MemberJoinRequestSummary.pending(\n                        in: syncService.creatorRoster,"),
                      "資料來源是建立者路線寫的名單（開關關閉時是 nil）")
        XCTAssertTrue(dashboard.contains("MemberJoinRequestBanner(request: request)"))
        let banner = try body(of: "private struct MemberJoinRequestBanner: View {", in: dashboard, until: "\n}\n")
        XCTAssertTrue(banner.contains("DashboardBannerContent("), "四種風格共用總覽橫幅的畫法")
        XCTAssertTrue(banner.contains("Self.open(appState)"))
        XCTAssertTrue(banner.contains("appState.pendingFamilyMembersPush = true"))
        XCTAssertTrue(banner.contains("appState.selectedParentTab = 4"), "切到「設定」分頁")
        let settings = try source("KidHabitTracker/Views/Parent/SettingsView.swift")
        let push = try body(of: ".onChange(of: appState.pendingFamilyMembersPush, initial: true)", in: settings,
                            until: "showFamilyMembers = true\n")
        XCTAssertTrue(push.contains("appState.pendingFamilyMembersPush = false"))
        XCTAssertTrue(push.contains("showFamilyMembers = true"), "推的是設定頁原本的「家庭成員」")
        let appState = try source("KidHabitTracker/App/AppState.swift")
        XCTAssertTrue(appState.contains("var pendingFamilyMembersPush = false"))
        XCTAssertTrue(try body(of: "func logout() {", in: appState, until: "\n    }\n").contains("pendingFamilyMembersPush = false"),
                      "離開家長區時收掉")

        let catalog = try JSONSerialization.jsonObject(
            with: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("KidHabitTracker/Resources/Localizable.xcstrings")))
            as? [String: Any]
        let strings = catalog?["strings"] as? [String: Any]
        for key in ["有 %lld 台裝置想同步修改", "在「家庭成員」允許之後，才會合併那邊的修改", "去查看", "「%@」想同步修改"] {
            let localizations = (strings?[key] as? [String: Any])?["localizations"] as? [String: Any]
            for language in ["en", "ja", "zh-Hant"] {
                let entry = localizations?[language] as? [String: Any]
                let translated = (entry?["stringUnit"] as? [String: Any])?["state"] as? String == "translated"
                    || entry?["variations"] != nil
                XCTAssertTrue(translated, "\(language)：\(key)")
            }
        }
        for lproj in ["en", "ja"] {
            let bundle = try XCTUnwrap(Bundle(path: try XCTUnwrap(Bundle.main.path(forResource: lproj, ofType: "lproj"))))
            let subtitle = bundle.localizedString(forKey: "在「家庭成員」允許之後，才會合併那邊的修改", value: "MISSING", table: nil)
            XCTAssertTrue(subtitle.contains(bundle.localizedString(forKey: "家庭成員", value: "MISSING", table: nil)),
                          "\(lproj)：副標講的頁面名稱＝設定頁那一列")
        }
    }

    // MARK: - 雙向開啟 G5：AppConfig 讀回來之後補一輪同步

    /// 服務拿不到 family／context：沒有同步在跑時由 App 的根畫面排一輪（`appConfigSyncRequests`）。
    /// 讀取時機（冷啟動、回前景、同步實驗室的重讀）都經過 `requestSyncIfAppConfigChanged`。
    func testAppConfigFollowUpSyncIsWiredToTheRootView() throws {
        let app = try source("KidHabitTracker/App/KidHabitTrackerApp.swift")
        let root = try body(of: "struct ContentView: View {", in: app, until: "\n}\n")
        XCTAssertTrue(root.contains(".modifier(AppConfigFollowUpSync(halted: isHaltedForRelaunch, family: families.primary, profiles: allProfiles))"),
                      "根畫面掛上（不論現在是哪一頁）")
        let hook = try body(of: "private struct AppConfigFollowUpSync: ViewModifier {", in: app, until: "\n}\n")
        XCTAssertTrue(hook.contains(".onChange(of: CloudKitSyncService.shared.appConfigSyncRequests)"))
        XCTAssertTrue(hook.contains("CloudKitSyncService.shared.sync(family: family, profiles: profiles, context: modelContext)"))
        XCTAssertTrue(hook.contains("guard !halted"))
        let sync = try source("KidHabitTracker/Services/CloudKitSyncService.swift")
        for marker in ["func refreshAppConfigIfStale() async {", "func refreshAppConfigNow() async {"] {
            XCTAssertTrue(try body(of: marker, in: sync, until: "\n    }\n").contains("requestSyncIfAppConfigChanged()"), marker)
        }
        let gate = try body(of: "private func noteFamilySyncGate(", in: sync, until: "\n    }\n")
        XCTAssertTrue(gate.contains("lastGateAppConfigInputs = AppConfigGateInputs(cache: cache)"), "閘門記下這一輪用的快取")
        XCTAssertFalse(gate.contains("await"), "閘門仍是同步函式（F15）")
    }

    // MARK: - 原始碼比對輔助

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

    /// 從 `marker` 起、到第一個 `until` 為止的片段（含 marker）。
    private func body(of marker: String, in text: String, until end: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: marker), marker)
        let rest = text[start.lowerBound...]
        guard let stop = rest.range(of: end, range: rest.index(start.lowerBound, offsetBy: marker.count)..<rest.endIndex) else {
            return String(rest)
        }
        return String(rest[..<stop.upperBound])
    }
}
